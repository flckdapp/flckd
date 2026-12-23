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
    @AppStorage(OnboardingProgress.storageKey) private var onboardingProgressRaw: Int = OnboardingProgress.notStarted.rawValue

    /// Owned by `AppServices`, not this struct, so other scenes reach the same
    /// instances. Only the phone's window is injected from here.
    private let services = AppServices.shared

    init() {
        // Decided once per launch, before any window is drawn, from the
        // permission iOS reports now: someone who granted location on an
        // earlier build never sees the first-run screen (`OnboardingGate`).
        let defaults = UserDefaults.standard
        let stored = OnboardingProgress.stored(defaults.integer(forKey: OnboardingProgress.storageKey))
        let decision = OnboardingGate.decide(
            stored: stored, authorization: services.locationManager.authorizationStatus)
        if decision.progress != stored {
            defaults.set(decision.progress.rawValue, forKey: OnboardingProgress.storageKey)
        }
        #if DEBUG
        // `services` is initialised above, so "AppServices.init" logs first
        // when the App builds the graph.
        CarPlayLaunchLog.early("App.init")
        CarPlayLaunchLog.installObservers()
        #endif
    }

    /// True from first launch until the first-run screen's last button.
    private var showsOnboarding: Bool {
        OnboardingProgress.stored(onboardingProgressRaw) == .started
    }

    /// The phone's window: the tabs, or the first-run screen in their place
    /// until it is finished, with the splash over either at launch.
    ///
    /// The tabs are not built under the first-run screen. They are what ask
    /// for location and notifications and load the map, and none of that
    /// may happen before the screen has explained it.
    private var phoneRoot: some View {
        ZStack {
            if showsOnboarding {
                OnboardingView(
                    locationManager: services.locationManager,
                    notificationManager: services.notificationManager
                ) {
                    onboardingProgressRaw = OnboardingProgress.finished.rawValue
                }
                .environment(services.locationManager)
                .environment(services.cameraStore)
                .environment(services.offlineUpdater)
                .transition(.opacity)
            } else {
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
                    .transition(.opacity)
            }

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.35), value: showsOnboarding)
        // The first-run screen is slate whatever the Theme setting says.
        .preferredColorScheme(showsOnboarding ? .dark : AppAppearance.stored(appearanceRaw).colorScheme)
        // The camera cache is `AppServices`', so a CarPlay launch can load
        // it without this window.
        .modifier(CameraCacheContainer(container: services.cameraCache))
        .task { @MainActor in
            // Launch work, and the Live Activity following tracking, run in
            // `AppServices` once per process, for this window or CarPlay.
            await services.startLaunchWork()
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.4)) {
                showSplash = false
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
    }
}

/// Gives the phone's views the app's camera cache, or a container of their
/// own if SwiftData couldn't open one at all.
private struct CameraCacheContainer: ViewModifier {
    let container: ModelContainer?

    func body(content: Content) -> some View {
        if let container {
            content.modelContainer(container)
        } else {
            content.modelContainer(for: [CachedCamera.self])
        }
    }
}
