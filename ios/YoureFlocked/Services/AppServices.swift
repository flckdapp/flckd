import Foundation
import SwiftData

/// The app's long-lived services, built once per process.
///
/// They used to be `@State` on the SwiftUI `App`, where only the phone's
/// window could reach them. A CarPlay scene delegate needs the same
/// instances, and CarPlay can launch the app with the phone locked and the
/// phone's window never connected, so the graph lives here and nothing in it
/// depends on a view being alive.
///
/// Reached through `shared` rather than owned by `AppDelegate`. Whichever runs
/// first, the `App` or a scene delegate, gets the same instance, and a scene
/// delegate doesn't have to dig the adaptor-made delegate out of
/// `UIApplication.shared.delegate`. Swift initialises a static `let` lazily
/// and exactly once, so there is one location manager, one guidance session
/// controller and one routing service per process. The test target runs
/// inside the app as host, so `shared` exists there too; tests build their
/// own instances instead of reaching for it.
@MainActor
final class AppServices {

    static let shared = AppServices()

    let notificationManager: NotificationManager
    let offlineUpdater: OfflineDataUpdater
    let locationManager: LocationManager
    let cameraStore: CameraStore
    let liveActivityManager: LiveActivityManager
    let proximityEngine: ProximityAlertEngine
    /// The one routing service: route planning, and guidance's re-issue and
    /// reroutes.
    let routingService: ValhallaRoutingService
    let navigationController: NavigationSessionController
    let proximityMonitor: ProximityMonitor
    /// Destination search, recents and route planning, for any scene.
    let tripPlanner: TripPlanner
    /// The cached-camera store. Nil only if SwiftData could open neither the
    /// store on disk nor one in memory.
    let cameraCache: ModelContainer?
    /// Tells the location manager when the phone is plugged in, for its
    /// accuracy (`LocationAccuracyPolicy`).
    private var chargingMonitor: ChargingMonitor?

    /// Built in the order the `App` used to build them.
    private init() {
        #if DEBUG
        CarPlayLaunchLog.early("AppServices.init")
        #endif
        notificationManager = NotificationManager()
        offlineUpdater = OfflineDataUpdater()
        locationManager = LocationManager()
        cameraStore = CameraStore()
        #if DEBUG
        // The test action owns this explicit flag. A test host must not create
        // persistent OS activities that can relaunch it during the next install.
        liveActivityManager = LiveActivityManager(
            activityRequestsEnabled: ProcessInfo.processInfo.environment["FLCKD_TEST_DISABLE_ACTIVITY_REQUESTS"] != "1")
        #else
        liveActivityManager = LiveActivityManager()
        #endif
        proximityEngine = ProximityAlertEngine()
        routingService = ValhallaRoutingService()
        navigationController = NavigationSessionController(
            locationManager: locationManager,
            cameraStore: cameraStore,
            proximityEngine: proximityEngine,
            liveActivityManager: liveActivityManager,
            routingService: routingService
        )
        proximityMonitor = ProximityMonitor(
            locationManager: locationManager,
            cameraStore: cameraStore,
            notificationManager: notificationManager,
            liveActivityManager: liveActivityManager,
            proximityEngine: proximityEngine
        )
        tripPlanner = TripPlanner(
            locationManager: locationManager,
            cameraStore: cameraStore,
            navigationController: navigationController,
            routingService: routingService
        )
        cameraCache = CameraCache.make()
        chargingMonitor = ChargingMonitor { [locationManager] pluggedIn in locationManager.setCharging(pluggedIn) }
    }

    // MARK: - Launch

    private lazy var launchWork = AppLaunchWork(steps: launchSteps())
    private var trackingFollower: ObservedValue<Bool>?
    private var speechForeground = SpeechForeground()

    /// The launch work every scene needs, once per process (`AppLaunchWork`).
    /// The phone's window calls this when it appears and the CarPlay scene
    /// when it connects; whichever comes first does the work. Awaiting it
    /// waits for the Live Activity step.
    ///
    /// The Live Activity step was the first to be made once per process: the
    /// app supports several scenes so CarPlay can have one, which also lets
    /// iPad (and any iPhone that offers a second window) open a second phone
    /// window. Run per window, the second window's cleanup would end the
    /// activity the first had started while `LiveActivityManager` still
    /// believed it was running, and the lock screen would lose it for the
    /// rest of the trip.
    func startLaunchWork() async {
        await launchWork.start()
    }

    private func launchSteps() -> AppLaunchWork.Steps {
        let locationManager = locationManager
        let cameraStore = cameraStore
        let cameraCache = cameraCache
        let notificationManager = notificationManager
        let liveActivityManager = liveActivityManager
        return AppLaunchWork.Steps(
            loadCameraCache: {
                guard let cameraCache else { return }
                await cameraStore.loadFromCache(container: cameraCache)
                // Write-through: successful fetches persist so the next
                // launch has cameras even if the network is down.
                cameraStore.cacheContainer = cameraCache
            },
            refreshNotificationAuthorization: { await notificationManager.refreshAuthorizationStatus() },
            liveActivityOnLaunch: {
                await LiveActivityManager.endOrphanedActivitiesOnLaunch()
                if locationManager.isTracking {
                    liveActivityManager.startActivity(alertRadius: locationManager.alertRadius)
                }
            },
            followTracking: { [weak self] in
                let follower = ObservedValue({ locationManager.isTracking }) { isTracking in
                    if isTracking {
                        liveActivityManager.startActivity(alertRadius: locationManager.alertRadius)
                    } else {
                        Task { await liveActivityManager.endActivity() }
                    }
                }
                self?.trackingFollower = follower
                follower.start()
            }
        )
    }

    // MARK: - Scene Activity

    /// A scene that can play speech became active or stopped being active.
    /// Live speech counts as foreground while either is (`SpeechForeground`).
    func sceneActivityChanged(_ scene: SpeechForeground.Scene, active: Bool) {
        guard let foreground = speechForeground.set(scene, active: active) else { return }
        PhononSpeechService.shared.setForeground(foreground)
    }
}
