import CoreLocation
import MapKit
import Observation

/// Builds the CarPlay map's snapshots from the same objects the phone's
/// driving screen reads, and hands over a new one whenever something it read
/// changes.
///
/// SwiftUI does this for the phone. Outside SwiftUI it is
/// `withObservationTracking`: building the snapshot inside the tracking
/// closure registers exactly the properties the snapshot read, and the first
/// change to any of them schedules one rebuild on the main actor, which
/// registers again. Changes made in the same main-actor turn, such as the
/// several properties one Ferrostar update sets, produce one rebuild, so the
/// car's map is fed no more often than the phone's, which SwiftUI rebuilds
/// once per update for the same changes.
///
/// While guidance runs, the snapshot is `NavigationSnapshot(session:…)`.
/// Otherwise it is the idle snapshot: the latest fix from the location
/// manager, plus the route of a trip preview while one is shown
/// (`CarPlayPreviewRoute`).
///
/// The cameras follow one rule: the map draws whatever is in view
/// (`NavigationMapController` with `camerasInView`) out of the loaded
/// cameras the phone's map shows (`CarPlayIdleCameras`), and while a route
/// is previewed or guided, every camera fetched along that route as well,
/// so the whole route's cameras appear when it is in view. The combined
/// array is rebuilt only when either part changes, so the map's comparison
/// stays a buffer check between fetches.
@MainActor
final class CarPlayMapFeed {

    private let session: NavigationSessionController
    private let location: @MainActor () -> CLLocation?
    private let cameras: @MainActor () -> [SurveillanceCamera]
    private let idleCameras: @MainActor (CLLocation?) -> [SurveillanceCamera]
    private let stopIdleCameras: @MainActor () -> Void
    private let coverRegion: @MainActor (MKCoordinateRegion) -> Void
    private let suspected: @MainActor () -> [SuspectedLocation]
    private var combined = CameraUnion()
    private let voiceEnabled: @MainActor () -> Bool
    private let rerouteNoticeSeconds: Double
    /// A trip preview's route, drawn while no guidance runs.
    private let preview: CarPlayPreviewRoute?

    private var apply: ((NavigationSnapshot) -> Void)?
    /// Each rebuild bumps this. A registration from an earlier rebuild, such
    /// as the one outstanding when the reroute notice times out, is ignored
    /// when it fires, so registrations never pile up.
    private var generation = 0
    private var lastRerouteDate: Date?
    private var showsRerouteResult = false
    private var rerouteTimer: Task<Void, Never>?

    /// - Parameters:
    ///   - location: the latest fix, for the idle snapshot. Read inside
    ///     observation like `cameras`.
    ///   - cameras: read inside observation, so reading an observable
    ///     property here (the route planner's cameras) rebuilds on change.
    ///   - voiceEnabled: the master Voice setting.
    ///   - idleCameras: the cameras for the idle snapshot near a fix, also
    ///     read inside observation.
    ///   - stopIdleCameras: called by `stop()`.
    ///   - suspected: the suspected locations to draw, read inside
    ///     observation; empty while the setting is off.
    ///   - rerouteNoticeSeconds: how long a reroute result counts as shown.
    init(
        session: NavigationSessionController,
        location: @escaping @MainActor () -> CLLocation?,
        cameras: @escaping @MainActor () -> [SurveillanceCamera],
        voiceEnabled: @escaping @MainActor () -> Bool,
        idleCameras: @escaping @MainActor (CLLocation?) -> [SurveillanceCamera] = { _ in [] },
        stopIdleCameras: @escaping @MainActor () -> Void = {},
        coverRegion: @escaping @MainActor (MKCoordinateRegion) -> Void = { _ in },
        suspected: @escaping @MainActor () -> [SuspectedLocation] = { [] },
        rerouteNoticeSeconds: Double = NavigationView.rerouteToastSeconds,
        preview: CarPlayPreviewRoute? = nil
    ) {
        self.session = session
        self.location = location
        self.cameras = cameras
        self.idleCameras = idleCameras
        self.stopIdleCameras = stopIdleCameras
        self.coverRegion = coverRegion
        self.suspected = suspected
        self.voiceEnabled = voiceEnabled
        self.rerouteNoticeSeconds = rerouteNoticeSeconds
        self.preview = preview
    }

    /// The feed the CarPlay scene uses, over the app's shared services. The
    /// cameras are the ones the phone draws: during guidance the route
    /// planner's, otherwise the camera store's, both after the user's
    /// camera-type filter.
    convenience init(services: AppServices, preview: CarPlayPreviewRoute? = nil) {
        let planner = services.tripPlanner
        let locationManager = services.locationManager
        let idle = CarPlayIdleCameras(cameraStore: services.cameraStore)
        let suspected = CarPlaySuspectedLocations.shared
        suspected.activate()
        self.init(
            session: services.navigationController,
            location: { locationManager.currentLocation },
            cameras: { planner.routeCameras.filter(CameraTypeFilter.fromDefaults().allows) },
            voiceEnabled: { VoiceSettings.fromDefaults().master },
            idleCameras: { idle.cameras(near: $0) },
            stopIdleCameras: { idle.stop() },
            coverRegion: { idle.cover(visible: $0) },
            suspected: { suspected.visible },
            preview: preview
        )
    }

    var isRunning: Bool { apply != nil }

    /// The car map now shows `region`: load the cameras for it.
    func visibleRegionChanged(_ region: MKCoordinateRegion) {
        coverRegion(region)
    }

    /// Calls `apply` now with the current snapshot, then after every change.
    func start(_ apply: @escaping (NavigationSnapshot) -> Void) {
        self.apply = apply
        refresh()
    }

    /// Stops feeding. A registration still outstanding fires once more and
    /// does nothing.
    func stop() {
        apply = nil
        generation += 1
        rerouteTimer?.cancel()
        rerouteTimer = nil
        stopIdleCameras()
    }

    private func refresh() {
        guard let apply else { return }
        generation += 1
        let current = generation
        let snapshot = withObservationTracking {
            makeSnapshot()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.refresh()
            }
        }
        apply(snapshot)
    }

    private func makeSnapshot() -> NavigationSnapshot {
        guard session.isActive else {
            noteReroute(nil)
            let fix = location()
            let route = preview?.drawing?.cameras ?? []
            var snapshot = NavigationSnapshot.idle(location: fix, cameras: combined.of(idleCameras(fix), route))
            preview?.apply(to: &snapshot)
            snapshot.suspectedLocations = suspected()
            return snapshot
        }
        noteReroute(session.lastReroute?.date)
        let fix = location()
        var snapshot = NavigationSnapshot(
            session: session,
            cameras: combined.of(idleCameras(fix), cameras()),
            voiceEnabled: voiceEnabled(),
            showsRerouteResult: showsRerouteResult
        )
        snapshot.suspectedLocations = suspected()
        return snapshot
    }

    /// Two camera lists as one, without duplicates, rebuilt only when either
    /// list changes. The same inputs hand back the same array.
    struct CameraUnion {
        private var inputs: ([SurveillanceCamera], [SurveillanceCamera])?
        private var output: [SurveillanceCamera] = []

        mutating func of(_ first: [SurveillanceCamera], _ second: [SurveillanceCamera]) -> [SurveillanceCamera] {
            if let inputs, inputs.0 == first, inputs.1 == second { return output }
            inputs = (first, second)
            if second.isEmpty {
                output = first
            } else {
                let known = Set(first.map(\.id))
                output = first + second.filter { !known.contains($0.id) }
            }
            return output
        }
    }

    /// The phone shows a reroute's result for a few seconds after each
    /// reroute; this keeps the same flag for the car's snapshot.
    private func noteReroute(_ date: Date?) {
        guard date != lastRerouteDate else { return }
        lastRerouteDate = date
        rerouteTimer?.cancel()
        rerouteTimer = nil
        showsRerouteResult = date != nil
        guard date != nil else { return }
        let seconds = rerouteNoticeSeconds
        rerouteTimer = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
            guard let self else { return }
            self.showsRerouteResult = false
            self.refresh()
        }
    }
}
