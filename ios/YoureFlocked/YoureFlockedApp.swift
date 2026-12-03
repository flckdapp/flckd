import SwiftUI
import SwiftData
import ActivityKit
import UIKit

// MARK: - App Delegate

final class AppDelegate: NSObject, UIApplicationDelegate {

    func applicationWillResignActive(_ application: UIApplication) {
        SpeechLoadAuthorization.shared.transition(active: false)
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        SpeechLoadAuthorization.shared.transition(active: false)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // SwiftUI's scenePhase can precede UIKit's authoritative active state.
        PhononSpeechService.shared.setForeground(true)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        #if DEBUG
        // Installed here too in case CarPlay launches the app without the
        // SwiftUI App being built; a second call does nothing.
        CarPlayLaunchLog.installObservers()
        CarPlayLaunchLog.event("didFinishLaunching")
        #endif
        // A relaunch by significantLocationChanges after termination needs no
        // handling here: LocationManager re-registers when AppServices builds it and
        // locationManagerDidChangeAuthorization → startTracking().
        // Pack removal may traverse a large old download. Never do that in
        // didFinishLaunching on the main thread.
        VoiceMigration.migratePreferences()
        Task.detached(priority: .utility) {
            do { try VoiceMigration.removeLegacyPack() } catch { NSLog("Legacy voice cleanup could not finish") }
        }
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        let semaphore = DispatchSemaphore(value: 0)

        // `Activity` is not `Sendable`, so the activities are fetched and ended
        // entirely inside the detached task. Nothing crosses an actor boundary,
        // and the work runs off the main thread, so the wait cannot deadlock.
        Task.detached {
            await LiveActivityManager.endAllActivities()
            semaphore.signal()
        }

        _ = semaphore.wait(timeout: .now() + 3)
    }
}

// MARK: - App Entry Point

@main
struct YoureFlockedApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var showSplash = true
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw: String = AppAppearance.system.rawValue

    /// Owned by `AppServices`, not this struct, so other scenes reach the same
    /// instances. Only the phone's window is injected from here.
    private let services = AppServices.shared
    private var locationManager: LocationManager { services.locationManager }
    private var liveActivityManager: LiveActivityManager { services.liveActivityManager }

    init() {
        #if DEBUG
        // `services` is initialised above, so "AppServices.init" logs first
        // when the App builds the graph.
        CarPlayLaunchLog.early("App.init")
        CarPlayLaunchLog.installObservers()
        #endif
    }

    /// The phone's window: the tabs, with the splash over them at launch.
    private var phoneRoot: some View {
        ZStack {
            ContentView()
                .environment(services.locationManager)
                .environment(services.cameraStore)
                .environment(services.notificationManager)
                .environment(services.liveActivityManager)
                .environment(services.proximityEngine)
                .environment(services.navigationController)
                .environment(services.offlineUpdater)
                .environment(services.proximityMonitor)
                .environment(services.tripPlanner)

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .preferredColorScheme(AppAppearance.stored(appearanceRaw).colorScheme)
        .task { @MainActor in
            await services.handleLaunchLiveActivity()
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.4)) {
                showSplash = false
            }
        }
        .onChange(of: locationManager.isTracking) { _, isTracking in
            if isTracking {
                liveActivityManager.startActivity(alertRadius: locationManager.alertRadius)
            } else {
                Task { await liveActivityManager.endActivity() }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if CarPlayPreview.isRequested {
                CarPlayPreviewView().ignoresSafeArea()
            } else {
                phoneRoot
            }
            #else
            phoneRoot
            #endif
        }
        .modelContainer(for: [CachedCamera.self])
    }
}
