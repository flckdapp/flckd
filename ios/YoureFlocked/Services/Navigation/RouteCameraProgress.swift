import CoreLocation
import Foundation
import Observation

/// The cameras on a route and how far along it the car is past them.
///
/// The cameras are the ones the route card and CarPlay's route choices
/// count (`RouteCameraCount`: within 35 m of the route, inside the camera's
/// view), after the user's camera-type filter, each with the stretches of
/// the route it can see, in metres along the route. A camera is passed once
/// the car is beyond the end of its last stretch; until then it is ahead,
/// including while the car is inside one of its stretches.
///
/// Building it walks every camera near the route against the route's
/// geometry, so it is done off the main actor, once per route and again when
/// the camera set changes. `advance(to:)` runs on every fix and only moves an
/// index forward over the cameras sorted by where their stretches end, so it
/// never rescans the route or the cameras.
struct RouteCameraProgress: Sendable, Equatable {

    struct Camera: Sendable, Equatable {
        let id: Int64
        /// Where on the route the camera can see the car, in order. Never empty.
        let stretches: [RouteCameraCount.Stretch]
        var entry: Double { stretches[0].start }
        var exit: Double { stretches[stretches.count - 1].end }
    }

    /// Sorted by `exit`, then by ID.
    let cameras: [Camera]
    let ids: Set<Int64>
    /// The smallest `entry` of `cameras[i...]`, for the next camera ahead
    /// without a scan.
    private let laterEntries: [Double]
    /// How far along the route the car is, in metres. Only grows.
    private(set) var traveled = 0.0
    /// How many of `cameras` the car has passed: the first `passedCount`.
    private(set) var passedCount = 0

    init(cameras: [Camera]) {
        let sorted = cameras.filter { !$0.stretches.isEmpty }.sorted { $0.exit == $1.exit ? $0.id < $1.id : $0.exit < $1.exit }
        self.cameras = sorted
        ids = Set(sorted.map(\.id))
        var entries = Array(repeating: Double.infinity, count: sorted.count + 1)
        for index in sorted.indices.reversed() { entries[index] = min(sorted[index].entry, entries[index + 1]) }
        laterEntries = entries
    }

    /// The cameras on `path` by the route-count rule, through `filter`.
    /// Cameras far from the route are dropped by a bounding box first, so a
    /// camera store of thousands costs little. Checks for cancellation
    /// between cameras and returns an empty value when cancelled.
    static func build(path: [CLLocationCoordinate2D], cameras: [SurveillanceCamera],
                      filter: CameraTypeFilter = .all) -> RouteCameraProgress {
        guard path.count > 1, let first = path.first else { return RouteCameraProgress(cameras: []) }
        var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
        for point in path {
            south = min(south, point.latitude); north = max(north, point.latitude)
            west = min(west, point.longitude); east = max(east, point.longitude)
        }
        let latitudeMargin = RouteCameraCount.radiusMeters / 110_000
        let longitudeMargin = latitudeMargin / max(0.01, cos(max(abs(south), abs(north)) * .pi / 180))
        var seen = Set<Int64>()
        var found: [Camera] = []
        for camera in cameras where filter.allows(camera) && seen.insert(camera.id).inserted {
            if Task.isCancelled { return RouteCameraProgress(cameras: []) }
            guard camera.latitude >= south - latitudeMargin, camera.latitude <= north + latitudeMargin,
                  camera.longitude >= west - longitudeMargin, camera.longitude <= east + longitudeMargin else { continue }
            let stretches = RouteCameraCount.stretches(camera, path: path)
            if !stretches.isEmpty { found.append(Camera(id: camera.id, stretches: stretches)) }
        }
        return RouteCameraProgress(cameras: found)
    }

    /// Moves the car to `traveled` metres along the route. Never moves back:
    /// a fix that projects a little behind the last one doesn't un-pass a
    /// camera.
    mutating func advance(to traveled: Double) {
        guard traveled.isFinite, traveled > self.traveled else { return }
        self.traveled = traveled
        while passedCount < cameras.count, cameras[passedCount].exit < traveled { passedCount += 1 }
    }

    var aheadCount: Int { cameras.count - passedCount }

    /// Metres to where the next camera ahead can first see the car; zero
    /// while one can see it now. Nil with none ahead.
    var distanceToNext: Double? {
        guard passedCount < cameras.count else { return nil }
        return max(0, laterEntries[passedCount] - traveled)
    }

    var passedIDs: Set<Int64> { Set(cameras.prefix(passedCount).map(\.id)) }

    /// The stretches still to drive past, by camera: those of the cameras
    /// not yet passed that end ahead of the car. A passed camera's
    /// stretches drop out.
    var stretchesAhead: [(id: Int64, stretches: [RouteCameraCount.Stretch])] {
        cameras.dropFirst(passedCount).compactMap { camera in
            let ahead = camera.stretches.filter { $0.end >= traveled }
            return ahead.isEmpty ? nil : (camera.id, ahead)
        }
    }

    var marks: RouteCameraMarks { RouteCameraMarks(route: ids, passed: passedIDs) }
}

/// A route's geometry with the distance along it to each vertex, measured
/// as `RouteCameraCount` measures it, to cut stretches out of.
struct RouteGeometry: Sendable {
    let path: [CLLocationCoordinate2D]
    /// Metres from the start to each vertex.
    let cumulative: [Double]

    init(_ path: [CLLocationCoordinate2D]) {
        self.path = path
        var cumulative = path.isEmpty ? [] : [0.0]
        for (a, b) in zip(path, path.dropFirst()) {
            cumulative.append(cumulative[cumulative.count - 1] + CameraExposureGeometry.distance(a, b))
        }
        self.cumulative = cumulative
    }

    var length: Double { cumulative.last ?? 0 }

    /// The route from `start` to `end` metres along it: the points at both
    /// ends, interpolated on their segments the way the stretches were
    /// sampled, and every vertex between, so the line follows the road
    /// exactly. Empty for an empty range or a route with fewer than two
    /// points.
    func slice(from start: Double, to end: Double) -> [CLLocationCoordinate2D] {
        guard path.count > 1, start.isFinite, end.isFinite else { return [] }
        let lower = min(max(0, start), length), upper = min(max(0, end), length)
        guard upper > lower else { return [] }
        let first = segment(containing: lower), last = segment(containing: upper)
        var line = [point(on: first, at: lower)]
        if last > first { line += path[(first + 1)...last] }
        let tail = point(on: last, at: upper)
        if let previous = line.last, previous.latitude != tail.latitude || previous.longitude != tail.longitude {
            line.append(tail)
        }
        return line
    }

    /// The last segment starting at or before `distance`.
    private func segment(containing distance: Double) -> Int {
        var low = 0, high = path.count - 2
        while low < high {
            let middle = (low + high + 1) / 2
            if cumulative[middle] <= distance { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private func point(on segment: Int, at distance: Double) -> CLLocationCoordinate2D {
        let a = path[segment], b = path[segment + 1]
        let length = cumulative[segment + 1] - cumulative[segment]
        let fraction = length > 0 ? min(1, max(0, (distance - cumulative[segment]) / length)) : 0
        return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                                      longitude: a.longitude + (b.longitude - a.longitude) * fraction)
    }
}

/// The parts of a route the cameras can see, as lines a map draws over its
/// route line: sub-polylines of the route's own geometry, each tagged with
/// the camera that sees it, with no connector between them. A map draws a
/// camera's lines only while it draws that camera's marker, so no stretch is
/// ever on screen without the camera it belongs to; that is why they are
/// kept per camera rather than joined across cameras (they are opaque, so
/// overlapping ones look the same).
struct RouteCameraStretches: Equatable, Sendable {
    /// A stretch shorter than this (a single sample inside a narrow wedge)
    /// is widened to it around its middle, so it shows as a dash rather
    /// than a dot.
    static let minimumLength = 6.0

    struct Segment: Sendable {
        let cameraID: Int64
        let line: [CLLocationCoordinate2D]
    }

    var segments: [Segment]

    var lines: [[CLLocationCoordinate2D]] { segments.map(\.line) }

    /// The lines of the cameras in `shown`.
    func lines(for shown: Set<Int64>) -> [[CLLocationCoordinate2D]] {
        segments.filter { shown.contains($0.cameraID) }.map(\.line)
    }

    /// Each camera's stretches, widened where short and joined where they
    /// touch, cut out of `geometry`, in order along the route.
    static func make(geometry: RouteGeometry,
                     stretches: [(id: Int64, stretches: [RouteCameraCount.Stretch])]) -> Self {
        let segments = stretches.flatMap { camera in
            RouteCameraCount.joined(camera.stretches.map(widened)).map { stretch in
                (start: stretch.start, segment: Segment(cameraID: camera.id, line: geometry.slice(from: stretch.start, to: stretch.end)))
            }
        }
        return Self(segments: segments.filter { $0.segment.line.count > 1 }
            .sorted { $0.start == $1.start ? $0.segment.cameraID < $1.segment.cameraID : $0.start < $1.start }
            .map(\.segment))
    }

    private static func widened(_ stretch: RouteCameraCount.Stretch) -> RouteCameraCount.Stretch {
        guard stretch.end - stretch.start < minimumLength else { return stretch }
        let middle = (stretch.start + stretch.end) / 2
        return .init(start: middle - minimumLength / 2, end: middle + minimumLength / 2)
    }

    /// Every stretch of `path` that `cameras` can see, for a route nobody
    /// is driving yet (a trip preview). The cameras should already be
    /// filtered. Off the main actor: it walks the cameras against the route.
    static func forRoute(path: [CLLocationCoordinate2D], cameras: [SurveillanceCamera]) -> Self {
        let progress = RouteCameraProgress.build(path: path, cameras: cameras)
        return make(geometry: RouteGeometry(path), stretches: progress.stretchesAhead)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.segments.count == rhs.segments.count && zip(lhs.segments, rhs.segments).allSatisfy { a, b in
            a.cameraID == b.cameraID && a.line.count == b.line.count
                && zip(a.line, b.line).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
        }
    }
}

/// Which cameras a map should draw as on the route shown, and which of
/// those the car has passed. Nil on a map with no route.
struct RouteCameraMarks: Equatable, Sendable {
    var route: Set<Int64>
    var passed: Set<Int64> = []

    func relevance(of id: Int64) -> CameraMarkerRelevance {
        if passed.contains(id) { return .passed }
        return route.contains(id) ? .onRoute : .offRoute
    }
}

/// How prominent a camera marker is. With no route every marker is
/// `.normal`, the map's usual style; with one, the route's cameras keep that
/// style, others are smaller and dimmer, and those the car has passed fade.
enum CameraMarkerRelevance: Equatable, Sendable {
    case normal, onRoute, offRoute, passed

    static func of(_ id: Int64, marks: RouteCameraMarks?) -> CameraMarkerRelevance {
        marks?.relevance(of: id) ?? .normal
    }

    var alpha: Double {
        switch self {
        case .normal, .onRoute: 1
        case .offRoute: 0.45
        case .passed: 0.3
        }
    }

    var scale: Double {
        switch self {
        case .normal, .onRoute: 1
        case .offRoute: 0.7
        case .passed: 0.85
        }
    }

    /// MapKit's z priority (0...1000; 500 is its default): the route's
    /// cameras draw above the others where they overlap.
    var zPriority: Float {
        switch self {
        case .normal: 500
        case .onRoute: 750
        case .offRoute, .passed: 250
        }
    }
}

/// The active route's cameras for the screens that show them: CarPlay's
/// trip estimates count `camerasAhead`, and the maps style markers by
/// `marks`. Owned by `NavigationSessionController`, which sets the route at
/// start and on every accepted reroute and reports progress on every fix.
///
/// Building runs off the main actor; a newer route or camera set makes an
/// older build stale. The camera set is the cameras the trip was planned
/// against plus the camera store's, as camera speech uses, through the
/// user's camera filter. A store fetch or filter change is noticed on the
/// next fix by comparing the store's array, which is a buffer identity
/// check while nothing was fetched, and the cameras are rebuilt.
///
/// `marks`, `camerasAhead` and `stretches` change only when the route's
/// cameras are known or the car passes one, so observers rebuild then and
/// not per fix.
@Observable @MainActor
final class RouteCameraTracker {

    /// The route's cameras and those passed; nil with no route, or until
    /// the trip's first build is done. After a reroute, the previous route's
    /// until the new route's build is done.
    private(set) var marks: RouteCameraMarks?
    /// Cameras still ahead on the route; nil until known, and the previous
    /// route's count while a reroute's build runs.
    private(set) var camerasAhead: Int?
    /// The stretches of the route the cameras ahead can see, for the map to
    /// draw on its route line. Unlike the marks, a new route clears them at
    /// once: they lie on the old route's road.
    private(set) var stretches: RouteCameraStretches?

    @ObservationIgnored private let storeCameras: @MainActor () -> [SurveillanceCamera]
    @ObservationIgnored private let filter: @MainActor () -> CameraTypeFilter
    @ObservationIgnored private var progress: RouteCameraProgress?
    @ObservationIgnored private var path: [CLLocationCoordinate2D]?
    @ObservationIgnored private var geometry: RouteGeometry?
    @ObservationIgnored private var seed: [SurveillanceCamera] = []
    @ObservationIgnored private var builtStore: [SurveillanceCamera] = []
    @ObservationIgnored private var builtFilter: CameraTypeFilter?
    @ObservationIgnored private var traveled = 0.0
    @ObservationIgnored private var build: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stale = false

    init(storeCameras: @escaping @MainActor () -> [SurveillanceCamera],
         filter: @escaping @MainActor () -> CameraTypeFilter = { CameraTypeFilter.fromDefaults() }) {
        self.storeCameras = storeCameras
        self.filter = filter
    }

    /// Metres to where the next camera ahead can first see the car.
    var distanceToNext: Double? { progress?.distanceToNext }

    /// A new route, or nil when guidance ends. `seed` is the cameras the
    /// trip was planned against.
    func setRoute(_ path: [CLLocationCoordinate2D]?, seed: [SurveillanceCamera] = []) {
        generation += 1
        build?.cancel()
        build = nil
        stale = false
        self.path = path
        self.seed = seed
        progress = nil
        geometry = nil
        traveled = 0
        if stretches != nil { stretches = nil }
        // A new route keeps the last route's marks and count until its own
        // build lands, so the markers and the car's camera detail don't
        // blink out on every reroute.
        guard path != nil else {
            publish()
            return
        }
        rebuild()
    }

    /// The car is `traveled` metres along the route. Off the route,
    /// Ferrostar's distance is measured from a projection onto a road the car
    /// has left, so nothing is passed until it is back on it.
    func update(traveled: Double, onRoute: Bool) {
        guard path != nil else { return }
        if storeCameras() != builtStore || filter() != builtFilter { rebuild() }
        guard onRoute, traveled.isFinite else { return }
        self.traveled = max(self.traveled, traveled)
        guard var progress else { return }
        let before = progress.passedCount
        progress.advance(to: self.traveled)
        self.progress = progress
        if progress.passedCount != before { publish() }
    }

    /// Waits for the build in flight, if any. For tests.
    func waitForBuild() async {
        while let build {
            await build.value
            if self.build == build { return }
        }
    }

    private func rebuild() {
        guard let path else { return }
        if build != nil {
            // One build at a time; the newest inputs follow when it ends.
            stale = true
            return
        }
        let store = storeCameras()
        let filter = filter()
        builtStore = store
        builtFilter = filter
        let seed = seed
        let current = generation
        build = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                (RouteCameraProgress.build(path: path, cameras: seed + store, filter: filter), RouteGeometry(path))
            }
            let (built, geometry) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.generation == current else { return }
            var progress = built
            progress.advance(to: self.traveled)
            self.progress = progress
            self.geometry = geometry
            self.build = nil
            self.publish()
            if self.stale {
                self.stale = false
                self.rebuild()
            }
        }
    }

    private func publish() {
        let nextMarks = progress?.marks
        if nextMarks != marks { marks = nextMarks }
        let ahead = progress?.aheadCount
        if ahead != camerasAhead { camerasAhead = ahead }
        var nextStretches: RouteCameraStretches?
        if let progress, let geometry {
            nextStretches = RouteCameraStretches.make(geometry: geometry, stretches: progress.stretchesAhead)
        }
        if nextStretches != stretches { stretches = nextStretches }
    }
}
