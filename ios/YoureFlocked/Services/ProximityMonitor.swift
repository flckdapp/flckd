import CoreLocation
import Foundation
import Observation

/// Runs camera proximity detection on every fix `LocationManager` publishes.
///
/// Detection used to hang off `ContentView`'s `.onChange(of:
/// currentLocation)`, so it ran only while the phone's window was alive.
/// CarPlay can launch the app with the phone locked and that window never
/// connected, and warning about cameras is the app's primary job, so the
/// trigger is a direct hook from `LocationManager` instead of a view.
///
/// The hook fires synchronously where `currentLocation` is set: real fixes,
/// simulated-drive fixes in Debug builds, and the real fix restored when a
/// simulated drive ends. That is the same set of changes the view used to
/// observe, one detection pass each. Settings are read at call time from the
/// keys the Settings screen writes, so a change applies on the next fix.
///
/// Observable only so SwiftUI can inject it; it has no observable state.
@Observable @MainActor
final class ProximityMonitor {

    /// The keys Settings' `@AppStorage` switches write.
    nonisolated static let alertModeKey = "alertMode"
    nonisolated static let enableHapticsKey = "enableHaptics"

    private let locationManager: LocationManager
    private let cameraStore: CameraStore
    private let notificationManager: any ProximityNotifying
    private let liveActivityManager: LiveActivityManager?
    private let proximityEngine: ProximityAlertEngine
    private let defaults: UserDefaults

    init(
        locationManager: LocationManager,
        cameraStore: CameraStore,
        notificationManager: any ProximityNotifying,
        liveActivityManager: LiveActivityManager?,
        proximityEngine: ProximityAlertEngine,
        defaults: UserDefaults = .standard
    ) {
        self.locationManager = locationManager
        self.cameraStore = cameraStore
        self.notificationManager = notificationManager
        self.liveActivityManager = liveActivityManager
        self.proximityEngine = proximityEngine
        self.defaults = defaults
        locationManager.proximitySink = { [weak self] location in
            self?.detect(at: location)
        }
    }

    /// Runs detection again on the current fix, for when a setting that
    /// changes which cameras count has just changed.
    func refresh() {
        guard let location = locationManager.currentLocation else { return }
        detect(at: location)
    }

    private func detect(at location: CLLocation) {
        proximityEngine.handleLocationUpdate(
            location: location,
            heading: locationManager.heading,
            cameraStore: cameraStore,
            notificationManager: notificationManager,
            liveActivityManager: liveActivityManager,
            alertRadius: locationManager.alertRadius,
            alertMode: AlertMode(rawValue: defaults.string(forKey: Self.alertModeKey) ?? "") ?? .nearCamera,
            enableHaptics: defaults.object(forKey: Self.enableHapticsKey) as? Bool ?? true,
            filter: .fromDefaults(defaults)
        )
    }
}
