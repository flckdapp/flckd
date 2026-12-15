import CarPlay
import Observation
import os
import UIKit

/// The CarPlay Dashboard scene: the app's map in the Dashboard's map card,
/// and two shortcut buttons while no guidance runs.
///
/// Named in Info.plist's scene manifest under
/// `CPTemplateApplicationDashboardSceneSessionRoleApplication`, with
/// `CPSupportsDashboardNavigationScene` set. Without them CarPlay fills the
/// Dashboard's map card with another navigation app's map and shows this
/// app's guidance only as a notification banner.
///
/// Apple's guide: the window draws only the map; when guidance runs through
/// `CPNavigationSession` (`CarPlayGuidanceSession`, on the main scene)
/// CarPlay draws the maneuvers on the card itself, and the buttons sit where
/// the guidance goes while the app isn't navigating.
///
/// It connects and disconnects independently of the main CarPlay scene, in
/// either order, and may be the only scene: CarPlay can launch the app for
/// the Dashboard alone, with the phone locked. So it asks for the launch work
/// itself, and builds its own map controller and feed over
/// `AppServices.shared`, with its own display link on the car's screen.
@MainActor
final class CarPlayDashboardSceneDelegate: UIResponder, CPTemplateApplicationDashboardSceneDelegate {

    nonisolated private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")

    private var mapViewController: CarPlayDashboardMapViewController?
    private weak var dashboardScene: CPTemplateApplicationDashboardScene?
    private weak var dashboardController: CPDashboardController?
    private var cardFeed: CarPlayDashboardCardFeed?

    // MARK: - Scene

    func templateApplicationDashboardScene(
        _ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
        didConnect dashboardController: CPDashboardController,
        to window: UIWindow
    ) {
        #if DEBUG
        CarPlayLaunchLog.dashboardConnected(templateApplicationDashboardScene, window: window)
        #endif
        // The Dashboard can be all of CarPlay the app is asked for.
        Task { await AppServices.shared.startLaunchWork() }
        AppServices.shared.locationManager.carScreen(.dashboard, connected: true)
        let map = CarPlayDashboardMapViewController(
            feed: CarPlayMapFeed(services: AppServices.shared, preview: .shared), scene: templateApplicationDashboardScene)
        window.rootViewController = map
        mapViewController = map
        dashboardScene = templateApplicationDashboardScene
        self.dashboardController = dashboardController
        AppServices.shared.tripPlanner.reloadRecents()
        let feed = Self.makeCardFeed(services: AppServices.shared)
        cardFeed = feed
        feed.start { [weak self] card in self?.show(card) }
    }

    func templateApplicationDashboardScene(
        _ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
        didDisconnect dashboardController: CPDashboardController,
        from window: UIWindow
    ) {
        #if DEBUG
        CarPlayLaunchLog.event("carplay.dashboard.didDisconnect")
        #endif
        cardFeed?.stop()
        cardFeed = nil
        dashboardController.shortcutButtons = []
        AppServices.shared.locationManager.carScreen(.dashboard, connected: false)
        mapViewController?.stop()
        mapViewController = nil
        window.rootViewController = nil
        self.dashboardController = nil
        dashboardScene = nil
        AppServices.shared.sceneActivityChanged(.carPlayDashboard, active: false)
    }

    // MARK: - Scene Activity

    /// iOS makes the app active while the Dashboard shows its map, so live
    /// speech may load as it does with the car's main screen showing it
    /// (`SpeechForeground`).
    func sceneDidBecomeActive(_ scene: UIScene) {
        AppServices.shared.sceneActivityChanged(.carPlayDashboard, active: true)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        AppServices.shared.sceneActivityChanged(.carPlayDashboard, active: false)
    }

    /// Where the Dashboard's own URL lands, if CarPlay delivers it here
    /// rather than to the main scene: the press is handed to the main scene
    /// either way.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard URLContexts.contains(where: { CarPlayShortcutRequests.isShortcutURL($0.url) }) else { return }
        CarPlayShortcutRequests.shared.deliver()
    }

    // MARK: - Shortcut Buttons

    /// The card from the shared services: recents, tracking, the latest fix
    /// and the proximity engine's cameras in range (`CarPlayDashboardCard`).
    private static func makeCardFeed(services: AppServices) -> CarPlayDashboardCardFeed {
        let planner = services.tripPlanner
        let locationManager = services.locationManager
        let cameraStore = services.cameraStore
        return CarPlayDashboardCardFeed {
            CarPlayDashboardCard.make(recents: planner.recents, isTracking: locationManager.isTracking,
                                      location: locationManager.currentLocation,
                                      nearby: cameraStore.nearbyCameras.map(\.camera),
                                      alertRadius: locationManager.alertRadius, units: .selected())
        }
    }

    /// Replaces the buttons with `card`'s. `CarPlayDashboardCardFeed` calls
    /// this only when the card has changed, and not often.
    private func show(_ card: CarPlayDashboardCard) {
        let scale = dashboardScene?.dashboardWindow.screen.scale ?? 2
        dashboardController?.shortcutButtons = card.shortcuts.compactMap { button(for: $0, card: card, scale: scale) }
        #if DEBUG
        CarPlayLaunchLog.event("carplay.dashboard.card", "buttons=\(card.shortcuts.count) cameras=\(card.cameras.logName)")
        #endif
    }

    /// `CPDashboardButton.h`: a button with no image or an empty title isn't
    /// shown.
    private func button(for shortcut: CarPlayDashboardShortcut, card: CarPlayDashboardCard,
                        scale: CGFloat) -> CPDashboardButton? {
        let marker = shortcut == .destinations ? card.cameras.markerType : nil
        let titles = card.titleVariants(for: shortcut)
        guard let image = CarPlayManeuverImages.dashboardButton(shortcut.symbolName, marker: marker, scale: scale),
              titles.contains(where: { !$0.isEmpty }) else { return nil }
        return CPDashboardButton(titleVariants: titles, subtitleVariants: card.subtitleVariants(for: shortcut),
                                 image: image) { @Sendable [weak self] _ in
            // `CPDashboardButton` has no actor annotation; CarPlay names no
            // thread for the handler.
            CarPlayMain.run { self?.pressed(shortcut) }
        }
    }

    /// Records the press for the main scene, then asks CarPlay to bring the
    /// main scene forward.
    private func pressed(_ shortcut: CarPlayDashboardShortcut) {
        #if DEBUG
        CarPlayLaunchLog.event("carplay.dashboard.shortcut", "kind=\(shortcut.logName)")
        #endif
        let requests = CarPlayShortcutRequests.shared
        guard let scene = dashboardScene, let url = CarPlayShortcutRequests.url else { return }
        requests.request(shortcut)
        // `UIScene.h` names no thread for this completion.
        scene.open(url, options: nil) { @Sendable opened in
            CarPlayMain.run {
                if opened {
                    // If the main scene is already in front, nothing else
                    // will prompt it.
                    requests.deliver()
                } else {
                    Self.log.error("carplay dashboard shortcut: main scene not opened")
                    requests.cancel()
                }
            }
        }
    }
}

#if DEBUG
private extension CarPlayCameraStatus {
    /// For the launch log: the status and count only, never a place.
    var logName: String {
        switch self {
        case .unknown: return "unknown"
        case .paused: return "paused"
        case .nearby(let count, _, _): return "\(count)"
        }
    }
}

private extension CarPlayDashboardShortcut {
    /// For the launch log: the kind only, never a destination.
    var logName: String {
        switch self {
        case .destinations: return "destinations"
        case .recent: return "recent"
        }
    }
}
#endif

/// The Dashboard window's root view controller: the driving map and nothing
/// else, like `CarPlayMapViewController` but with no buttons to keep clear
/// of and no way to move it, so it always follows the car, heading-up, in
/// the detailed view (Apple's guide asks the same of the instrument
/// cluster's map: minimal, detailed, heading up).
///
/// Its feed reads the same trip preview route as the main car map
/// (`CarPlayPreviewRoute.shared`), so a previewed route shows here too.
///
/// Measured on CarPlay Simulator, the window is the whole map card with no
/// safe-area insets: CarPlay draws the guidance and the shortcut buttons in
/// a separate card beside it. MapKit centres the car in the safe area all
/// the same, so an inset some other car reports would still be kept clear.
/// Light and dark come from the window's traits: unlike the main scene, the
/// Dashboard scene reports no content style.
///
/// Call `stop()` when the scene disconnects: the map's display link retains
/// the map controller.
@MainActor
final class CarPlayDashboardMapViewController: UIViewController {

    /// The driving map's camera rule: whatever is in
    /// view, clustered, loaded for the region shown.
    let map = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
    private let feed: CarPlayMapFeed

    /// - Parameter scene: the Dashboard scene, whose activation pauses and
    ///   resumes the map's display link (its window can't name it).
    init(feed: CarPlayMapFeed, scene: UIScene?) {
        self.feed = feed
        super.init(nibName: nil, bundle: nil)
        map.hostingScene = scene
        map.orientation = .headingUp
        map.framing = .detailed
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(map)
        map.view.frame = view.bounds
        map.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(map.view)
        map.didMove(toParent: self)
        map.onVisibleRegionChange = { [weak self] region in self?.feed.visibleRegionChanged(region) }
        feed.start { [weak self] snapshot in self?.map.update(snapshot) }
    }

    /// Stops the feed and the map's display link. The controller can't be
    /// shown again after this.
    func stop() {
        feed.stop()
        map.stop()
    }

    #if DEBUG
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let style = view.traitCollection.userInterfaceStyle
        CarPlayLaunchLog.dashboardLayout(
            "bounds=\(view.bounds) viewSafe=\(view.safeAreaInsets) window=\(view.window?.bounds ?? .zero) "
            + "style=\(style == .dark ? "dark" : style == .light ? "light" : "unspecified") "
            + "focus=\(map.focusOnMap) mapFrame=\(map.mapViewFrame)")
    }
    #endif
}
