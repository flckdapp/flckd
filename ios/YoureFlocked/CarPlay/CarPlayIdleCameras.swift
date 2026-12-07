import CoreLocation
import MapKit

/// The cameras the car's map shows while no guidance runs: the phone map's
/// cameras, from the same camera store and through the same camera-type
/// filter, drawn with the same markers by `NavigationMapController`. The
/// car's maps add the route's cameras to these during guidance, and the
/// phone's driving screen uses it the same way (`DrivingMapCameras`).
///
/// The phone's map culls to its visible region and so does the car's map
/// controller (`NavigationMapController`, which draws what is in view), so
/// this hands over the whole filtered set.
///
/// It runs on every fix, so it does no per-fix work over the camera set. The
/// store's array is compared with the last one first, which is a buffer
/// identity check while the store hasn't changed; only a fetch (or a filter
/// change) refilters. Handing back the same array lets the map controller's
/// own comparison take the same shortcut.
///
/// It also keeps the area around the car loaded as it moves, as the phone's
/// map does for its visible region: every kilometre it asks the store for
/// the cells within the store's fetch radius. The store fetches whole-degree
/// grid cells it hasn't loaded and does nothing for the rest; nothing in a
/// request is derived from the position (PRIVACY.md). Proximity detection
/// asks for the same cells on every fix, so this mostly finds them loaded;
/// it keeps the map's coverage from depending on that.
///
/// It also loads what the driver looks at, as the phone's map does: each
/// time the car map's markers are reconciled for a new region it asks for
/// the region's coverage area (`CameraMapContent.coverageArea`, scaled with
/// the span and capped at 40 km), the same whole-degree-cell request.
/// One request at a time; a newer region waits for it and replaces any
/// older waiting one, and an area left unloaded is asked for again after
/// `retryDelay`.
@MainActor
final class CarPlayIdleCameras {

    /// How far the car moves between coverage requests.
    static let coverageStep: CLLocationDistance = 1000
    /// How long to wait after a request that left cells unloaded (the
    /// store's five-second floor dropped it, or the network failed) before
    /// asking again from wherever the car is. Longer than the floor, so the
    /// retry isn't dropped too, and slow enough not to hammer a server
    /// that is down; the store retries a failed fetch on its own as well.
    static let retryDelay: TimeInterval = 10

    private let source: @MainActor () -> [SurveillanceCamera]
    private let filter: @MainActor () -> CameraTypeFilter
    private let cover: (@MainActor (CLLocationCoordinate2D) async -> Bool)?
    private let coverArea: (@MainActor (BoundingBox) async -> Bool)?
    private let minimumRadiusKm: @MainActor () -> Double
    private let now: @MainActor () -> Date
    private var waitingRegion: MKCoordinateRegion?
    private var coveringRegion: Task<Void, Never>?

    private var lastSource: [SurveillanceCamera] = []
    private var lastFilter: CameraTypeFilter?
    private var selection: [SurveillanceCamera] = []
    private var coverageAnchor: CLLocationCoordinate2D?
    private var retryAt: Date?
    private var covering: Task<Void, Never>?

    /// - Parameters:
    ///   - source: every camera loaded. Read inside the map feed's
    ///     observation, so a fetch rebuilds the car's snapshot.
    ///   - filter: the user's camera-type filter.
    ///   - cover: loads the cells around a coordinate and says whether
    ///     they are all loaded now; nil to load nothing.
    ///   - coverArea: loads the cells an area touches and says whether they
    ///     are all loaded now; nil to load nothing for the visible region.
    ///   - minimumRadiusKm: the smallest coverage radius (the store's
    ///     fetch radius).
    init(
        source: @escaping @MainActor () -> [SurveillanceCamera],
        filter: @escaping @MainActor () -> CameraTypeFilter = { CameraTypeFilter.fromDefaults() },
        cover: (@MainActor (CLLocationCoordinate2D) async -> Bool)? = nil,
        coverArea: (@MainActor (BoundingBox) async -> Bool)? = nil,
        minimumRadiusKm: @escaping @MainActor () -> Double = { 5 },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.source = source
        self.filter = filter
        self.cover = cover
        self.coverArea = coverArea
        self.minimumRadiusKm = minimumRadiusKm
        self.now = now
    }

    /// Over the app's camera store.
    convenience init(cameraStore: CameraStore) {
        func load(_ area: BoundingBox) async -> Bool {
            await cameraStore.fetchCameras(covering: area)
            return cameraStore.cellsNeedingFetch(GridCell.covering(area)).isEmpty
        }
        self.init(source: { cameraStore.cameras },
                  cover: { coordinate in await load(BoundingBox.around(center: coordinate, radiusKm: cameraStore.fetchRadiusKm)) },
                  coverArea: { area in await load(area) },
                  minimumRadiusKm: { cameraStore.fetchRadiusKm })
    }

    func cameras(near location: CLLocation?) -> [SurveillanceCamera] {
        let all = source()
        let currentFilter = filter()
        if currentFilter != lastFilter || all != lastSource {
            lastSource = all
            lastFilter = currentFilter
            selection = all.filter(currentFilter.allows)
        }
        if let location { coverIfNeeded(location.coordinate) }
        return selection
    }

    /// Stops asking for coverage.
    func stop() {
        covering?.cancel()
        covering = nil
        coveringRegion?.cancel()
        coveringRegion = nil
        waitingRegion = nil
    }

    /// Loads the cameras for what the car map shows.
    func cover(visible region: MKCoordinateRegion) {
        waitingRegion = region
        coverWaitingRegion()
    }

    private func coverWaitingRegion() {
        guard let coverArea, coveringRegion == nil, let region = waitingRegion else { return }
        waitingRegion = nil
        let area = CameraMapContent.coverageArea(for: region, minimumRadiusKm: minimumRadiusKm())
        coveringRegion = Task { @MainActor [weak self] in
            let loaded = await coverArea(area)
            guard let self, !Task.isCancelled else { return }
            if !loaded {
                do { try await Task.sleep(for: .seconds(Self.retryDelay)) } catch { return }
                guard !Task.isCancelled else { return }
                if self.waitingRegion == nil { self.waitingRegion = region }
            }
            self.coveringRegion = nil
            self.coverWaitingRegion()
        }
    }

    static func needsCoverage(from anchor: CLLocationCoordinate2D?, to here: CLLocationCoordinate2D) -> Bool {
        guard let anchor else { return true }
        return NavigationMotion.distance(anchor, here) >= coverageStep
    }

    /// The anchor moves only once the area around it is loaded. A request
    /// that left cells unloaded is retried from the car's position after
    /// `retryDelay`, not a kilometre later.
    private func coverIfNeeded(_ here: CLLocationCoordinate2D) {
        guard let cover, covering == nil, Self.needsCoverage(from: coverageAnchor, to: here) else { return }
        if let retryAt, now() < retryAt { return }
        retryAt = nil
        covering = Task { @MainActor [weak self] in
            let loaded = await cover(here)
            guard let self, !Task.isCancelled else { return }
            self.covering = nil
            if loaded {
                self.coverageAnchor = here
            } else {
                self.retryAt = self.now().addingTimeInterval(Self.retryDelay)
            }
        }
    }
}
