import CoreLocation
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
/// While guidance runs, the snapshot is `NavigationSnapshot(session:…)` with
/// the route planner's cameras, as on the phone. Otherwise it is the idle
/// snapshot: the latest fix from the location manager and nothing else.
@MainActor
final class CarPlayMapFeed {

    private let session: NavigationSessionController
    private let location: @MainActor () -> CLLocation?
    private let cameras: @MainActor () -> [SurveillanceCamera]
    private let voiceEnabled: @MainActor () -> Bool
    private let rerouteNoticeSeconds: Double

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
    ///   - rerouteNoticeSeconds: how long a reroute result counts as shown.
    init(
        session: NavigationSessionController,
        location: @escaping @MainActor () -> CLLocation?,
        cameras: @escaping @MainActor () -> [SurveillanceCamera],
        voiceEnabled: @escaping @MainActor () -> Bool,
        rerouteNoticeSeconds: Double = NavigationView.rerouteToastSeconds
    ) {
        self.session = session
        self.location = location
        self.cameras = cameras
        self.voiceEnabled = voiceEnabled
        self.rerouteNoticeSeconds = rerouteNoticeSeconds
    }

    /// The feed the CarPlay scene uses, over the app's shared services. The
    /// cameras are the ones the phone draws: the route planner's, after the
    /// user's camera-type filter.
    convenience init(services: AppServices) {
        let planner = services.tripPlanner
        let locationManager = services.locationManager
        self.init(
            session: services.navigationController,
            location: { locationManager.currentLocation },
            cameras: { planner.routeCameras.filter(CameraTypeFilter.fromDefaults().allows) },
            voiceEnabled: { VoiceSettings.fromDefaults().master }
        )
    }

    var isRunning: Bool { apply != nil }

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
            return .idle(location: location())
        }
        noteReroute(session.lastReroute?.date)
        return NavigationSnapshot(
            session: session,
            cameras: cameras(),
            voiceEnabled: voiceEnabled(),
            showsRerouteResult: showsRerouteResult
        )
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
