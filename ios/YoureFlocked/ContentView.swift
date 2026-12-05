import SwiftUI

struct ContentView: View {
    @Environment(LocationManager.self) private var locationManager
    @Environment(CameraStore.self) private var cameraStore
    @Environment(LiveActivityManager.self) private var liveActivityManager
    @Environment(ProximityAlertEngine.self) private var proximityEngine
    @Environment(NavigationSessionController.self) private var navigationController
    @Environment(OfflineDataUpdater.self) private var offlineUpdater
    @Environment(ProximityMonitor.self) private var proximityMonitor
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Tab = .map
    @AppStorage("keepScreenAwake") private var keepScreenAwake: Bool = true
    @AppStorage(DistanceUnits.storageKey) private var useMetric = false
    @AppStorage(CameraTypeFilter.alprOnlyKey) private var alprOnly = false
    @AppStorage(CameraTypeFilter.speedKey) private var showSpeed = true
    @AppStorage(CameraTypeFilter.genericKey) private var showGeneric = true

    #if DEBUG
    /// Held in `@State` rather than read through `RerouteProbe.shared` inline.
    /// Observation of a bare singleton touched in `body` is easy to get wrong,
    /// and if it silently fails the screen sleeps mid-drive and every reroute
    /// after that measures a cold engine rebuild instead of a reroute.
    @State private var probe = RerouteProbe.shared

    private var diagnosticsHoldingScreen: Bool { probe.isRunning }
    #else
    private var diagnosticsHoldingScreen: Bool { false }
    #endif

    enum Tab: String, CaseIterable {
        case map = "Map"
        case route = "Route"
        case settings = "Settings"

        var icon: String {
            switch self {
            case .map: return "map.fill"
            case .route: return "point.topleft.down.to.point.bottomright.curvepath.fill"
            case .settings: return "gear"
            }
        }

        /// Screens a driver looks at without touching the phone, so the idle
        /// timer would black them out mid-journey.
        var watchedWhileDriving: Bool {
            switch self {
            case .map, .route: return true
            case .settings: return false
            }
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(Tab.allCases, id: \.self) { tab in
                tabContent(for: tab)
                    // Inside the tab's content, not over the TabView: the tab
                    // bar is part of the content's safe area, so this lands
                    // above it instead of across the Route tab.
                    .safeAreaInset(edge: .bottom, spacing: 0) { navigatingStrip }
                    .tabItem {
                        Label(tab.rawValue, systemImage: tab.icon)
                    }
                    .tag(tab)
            }
        }
        // A sleeping screen backgrounds the app, and LocalValhallaEngine tears
        // down on didEnterBackground, so every probe reroute after that would
        // pay a cold rebuild and the drive would measure cold starts instead
        // of reroutes. One flag, one owner: fold the probe into the same
        // condition rather than applying a second modifier that fights it.
        //
        // Guidance overrides the setting and the tab: a driver following
        // turn-by-turn directions is looking at the screen, and a blacked-out
        // one means a missed turn.
        .keepScreenAwake(
            (keepScreenAwake && selectedTab.watchedWhileDriving)
                || navigationController.isActive
                || diagnosticsHoldingScreen
        )
        // This sits above the TabView on purpose. Proximity warning is what
        // the app is for, so the banner may not depend on which tab is
        // showing, or on the map having been opened. Detection itself runs in
        // ProximityMonitor, on every fix, with or without this view.
        .overlay(alignment: .top) { proximityBanner }
        .onChange(of: [alprOnly, showSpeed, showGeneric]) { _, _ in proximityMonitor.refresh() }
        .onChange(of: useMetric) { _, _ in
            VoicePromptPlayer.shared.cancel(.guidance)
            VoicePromptPlayer.shared.cancel(.camera)
            VoicePromptPlayer.shared.cancel(.sample)
            Task { await liveActivityManager.unitsDidChange() }
        }
        .task {
            locationManager.allowPrompts()
            locationManager.requestAuthorizationIfNeeded()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // With the car's screen also counted: speech is in the
            // foreground while either is active.
            AppServices.shared.sceneActivityChanged(.phone, active: phase == .active)
            guard phase == .active else { return }
            Task { await offlineUpdater.checkIfDue(cameraStore: cameraStore) }
        }
        .task(id: offlineUpdater.notice) {
            guard case .downloaded = offlineUpdater.notice else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            offlineUpdater.dismissNotice()
        }
        #if DEBUG
        .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("-phononEvaluation"))) {
            NavigationStack { PhononEvaluationView() }
        }
        #endif
    }

    @ViewBuilder
    private var proximityBanner: some View {
        VStack {
            if let alert = proximityEngine.activeAlert {
                ProximityBannerView(alert: alert, tripStats: proximityEngine.tripStats)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        )
                    )
                    .padding(.top, 8)
            }
            if let notice = offlineUpdater.notice {
                OfflineUpdateBanner(
                    notice: notice,
                    isUpdating: offlineUpdater.isUpdating,
                    onUpdate: { Task { await offlineUpdater.installPending(cameraStore: cameraStore) } },
                    onDismiss: { offlineUpdater.dismissNotice() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                .padding(.top, 8)
            }
            Spacer()
        }
        .animation(.easeOut(duration: 0.25), value: proximityEngine.activeAlert != nil)
        .animation(.easeOut(duration: 0.25), value: offlineUpdater.notice)
    }

    /// The driving screen lives in the Route tab, so wandering off it looks
    /// like guidance stopped. This is the way back.
    @ViewBuilder
    private var navigatingStrip: some View {
        if navigationController.isActive, selectedTab != .route {
            Button {
                selectedTab = .route
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "location.north.fill")
                        .font(.caption.weight(.bold))
                    Text("Navigating")
                        .font(.subheadline.weight(.semibold))
                    Text("\u{00B7} tap to return")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityLabel("Return to navigation")
        }
    }

    @ViewBuilder
    private func tabContent(for tab: Tab) -> some View {
        switch tab {
        case .map:
            NavigationStack {
                CameraMapView()
                    .navigationTitle("You're Flocked")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        // Serif wordmark (New York), matching the splash
                        // screen and the tile-server landing page.
                        ToolbarItem(placement: .principal) {
                            Text("You're Flocked")
                                .font(.system(size: 17, weight: .semibold, design: .serif))
                        }
                    }
            }
        case .route:
            NavigationStack {
                RouteView()
                    .navigationTitle("Route Planner")
                    .navigationBarTitleDisplayMode(.inline)
            }
        case .settings:
            NavigationStack {
                SettingsView()
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}

#Preview {
    let locationManager = LocationManager()
    let cameraStore = CameraStore()
    let liveActivityManager = LiveActivityManager()
    let proximityEngine = ProximityAlertEngine()
    let notificationManager = NotificationManager()
    let routingService = ValhallaRoutingService()
    let navigationController = NavigationSessionController(
        locationManager: locationManager,
        cameraStore: cameraStore,
        proximityEngine: proximityEngine,
        liveActivityManager: liveActivityManager,
        routingService: routingService
    )

    ContentView()
        .environment(locationManager)
        .environment(cameraStore)
        .environment(notificationManager)
        .environment(liveActivityManager)
        .environment(proximityEngine)
        .environment(navigationController)
        .environment(OfflineDataUpdater())
        .environment(ProximityMonitor(
            locationManager: locationManager,
            cameraStore: cameraStore,
            notificationManager: notificationManager,
            liveActivityManager: liveActivityManager,
            proximityEngine: proximityEngine
        ))
        .environment(TripPlanner(
            locationManager: locationManager,
            cameraStore: cameraStore,
            navigationController: navigationController,
            routingService: routingService
        ))
}
