import Foundation
import Observation
import SwiftData

/// What the app does once per process at launch, whichever scene connects
/// first: the phone's window or CarPlay's.
///
/// It used to live in the phone's views (`YoureFlockedApp`'s `.task` and
/// `.onChange(of: isTracking)`, `ContentView`'s `.task`, `CameraMapView`'s
/// `.task`). CarPlay can launch the app with the phone locked and its window
/// never connected, and then none of it ran: no cached cameras, so nothing
/// to warn about until the network answered; no Live Activity;
/// notifications never authorised in memory. Location permission is not
/// asked for here: prompts wait for the phone's window
/// (`LocationManager.allowPrompts()`); an existing grant starts tracking as
/// soon as `AppServices` builds the location manager.
///
/// `start()` runs the steps the first time it is called and does nothing
/// the next time; awaiting it waits for the Live Activity step only, as the
/// phone's splash always has. The camera cache and notification status load
/// beside it, so a slow cache never holds the splash up.
@MainActor
final class AppLaunchWork {

    struct Steps {
        /// Loads the SwiftData camera cache into the camera store and turns
        /// on write-through.
        var loadCameraCache: @MainActor () async -> Void
        /// Reads, never requests, notification authorisation, so a launch
        /// from the car can send camera notifications without a prompt.
        var refreshNotificationAuthorization: @MainActor () async -> Void
        /// Ends activities left by an earlier process, then starts this
        /// one's if tracking is on.
        var liveActivityOnLaunch: @MainActor () async -> Void
        /// From then on, starts and ends the activity with tracking.
        var followTracking: @MainActor () -> Void
    }

    private let steps: Steps
    private(set) var started = false
    private var liveActivity: Task<Void, Never>?
    private var cameras: Task<Void, Never>?

    init(steps: Steps) {
        self.steps = steps
    }

    func start() async {
        if !started {
            started = true
            let steps = steps
            cameras = Task { @MainActor in
                await steps.loadCameraCache()
                await steps.refreshNotificationAuthorization()
            }
            liveActivity = Task { @MainActor in
                await steps.liveActivityOnLaunch()
                steps.followTracking()
            }
        }
        await liveActivity?.value
    }

    /// For tests: waits for every step.
    func finished() async {
        await liveActivity?.value
        await cameras?.value
    }
}

/// Calls `changed` with the new value whenever `value` changes, outside
/// SwiftUI. Used for the Live Activity's `isTracking`, which the phone's
/// `WindowGroup` used to watch with `.onChange`.
@MainActor
final class ObservedValue<Value: Equatable & Sendable> {

    private let value: @MainActor () -> Value
    private let changed: @MainActor (Value) -> Void
    private var last: Value?
    private var generation = 0

    init(_ value: @escaping @MainActor () -> Value, changed: @escaping @MainActor (Value) -> Void) {
        self.value = value
        self.changed = changed
    }

    /// Starts watching from the current value, which is not reported.
    func start() {
        generation += 1
        let current = generation
        let now = withObservationTracking {
            value()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.start()
            }
        }
        if let last, last != now { changed(now) }
        last = now
    }

    func stop() {
        generation += 1
    }
}

/// Whether live speech counts as in the foreground: while the phone's
/// window, the car's screen or the car's Dashboard map is active.
///
/// `PhononSpeechService.setForeground` used to follow the phone's
/// `scenePhase` alone. With the car's scene in the foreground and the phone
/// locked, the phone reported background and switched speech to its
/// background mode (no model load, renders only if already loaded) although
/// the app was in the foreground on the car. The Dashboard counts too: iOS
/// makes the app active while the Dashboard shows its map, phone locked or
/// not (measured on CarPlay Simulator, iOS 27.2).
struct SpeechForeground {

    enum Scene: Hashable {
        case phone, carPlay, carPlayDashboard
    }

    private var active = Set<Scene>()
    private var reported: Bool?

    /// Records a scene's state. Returns the value to hand to speech when it
    /// differs from the last one handed over, or on the first report.
    mutating func set(_ scene: Scene, active isActive: Bool) -> Bool? {
        if isActive { active.insert(scene) } else { active.remove(scene) }
        let foreground = !active.isEmpty
        guard foreground != reported else { return nil }
        reported = foreground
        return foreground
    }
}

/// The SwiftData store for cached cameras, owned by `AppServices` so a
/// CarPlay launch can load it with no phone window. The phone's window is
/// given the same container.
enum CameraCache {
    static func make() -> ModelContainer? {
        do {
            return try ModelContainer(for: CachedCamera.self)
        } catch {
            NSLog("Camera cache unavailable; keeping cameras in memory only")
            return try? ModelContainer(for: CachedCamera.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
    }
}
