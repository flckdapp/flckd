import CarPlay
import os
import UIKit

/// The CarPlay scene: a map in the car's window and a `CPMapTemplate` over it.
///
/// Named in Info.plist's scene manifest under
/// `CPTemplateApplicationSceneSessionRoleApplication`. SwiftUI keeps the
/// phone's window; this class only ever sees the car.
///
/// Everything it shows comes from `AppServices.shared`, the same instances the
/// phone uses, so guidance started on the phone appears here, and the scene
/// works when CarPlay launches the app with the phone's window never opened.
///
/// Guidance runs through `CarPlayGuidanceSession`; this class owns the bar
/// and map buttons for each state and forwards the template's guidance
/// callbacks. Destination entry and trip previews run through
/// `CarPlayTripFlow`; this class forwards the template's trip callbacks and
/// merges the flow's bar buttons with its own.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPMapTemplateDelegate {

    nonisolated private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")

    private var interfaceController: CPInterfaceController?
    private var carWindow: CPWindow?
    private var mapViewController: CarPlayMapViewController?
    private var mapTemplate: CPMapTemplate?
    private var buttons: [CarPlayMapButton: CPMapButton] = [:]
    private var isPanning = false
    private var isDragging = false
    private var guidance: CarPlayGuidanceSession?
    private var cameraAlerts: CarPlayCameraAlerts?
    private var navigationAlerts: CarPlayNavigationAlerts?
    private var tripFlow: CarPlayTripFlow?
    /// Detailed or overview, while guidance runs.
    private var framing = NavigationMapFraming.detailed
    #if DEBUG
    private var simulateMenu: CarPlaySimulateMenu?
    #endif

    private var isNavigating: Bool { guidance?.isNavigating ?? false }
    /// Guidance's map buttons and framing apply to a previewed route too.
    private var showsRoute: Bool { isNavigating || (tripFlow?.showsRoute ?? false) }

    // MARK: - Scene

    /// Apple's documentation of this method requires the window's root view
    /// controller and the root template to be set before it returns.
    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        #if DEBUG
        CarPlayLaunchLog.carPlayConnected(templateApplicationScene, window: window)
        #endif
        // A CarPlay-only launch never builds the phone's window, which used
        // to do this: cached cameras, location request, Live Activity.
        Task { await AppServices.shared.startLaunchWork() }
        AppServices.shared.locationManager.carScreen(.main, connected: true)
        // Shared with the Dashboard's map, which draws the preview too.
        let previewRoute = CarPlayPreviewRoute.shared
        let map = CarPlayMapViewController(feed: CarPlayMapFeed(services: AppServices.shared, preview: previewRoute))
        map.apply(contentStyle: templateApplicationScene.contentStyle)
        map.map.orientation = NavigationMapOrientation.stored()
        map.map.onFollowingChange = { [weak self] _ in self?.refreshButtons() }
        window.rootViewController = map

        let template = CPMapTemplate()
        template.mapDelegate = self
        // CPMapTemplate.h: both default to YES, which hides the map buttons
        // with the (otherwise empty) navigation bar after a few idle seconds.
        template.hidesButtonsWithNavigationBar = false
        buttons = Dictionary(uniqueKeysWithValues: CarPlayMapButton.allCases.map { ($0, makeButton($0)) })

        self.interfaceController = interfaceController
        carWindow = window
        mapViewController = map
        mapTemplate = template
        isPanning = false
        framing = .detailed
        applyGuidanceAppearance(templateApplicationScene.contentStyle)

        // One owner for the template's navigation alerts: the arrival and
        // camera warnings take turns through it.
        let navigationAlerts = CarPlayNavigationAlerts(presenter: template)
        self.navigationAlerts = navigationAlerts
        let guidance = CarPlayGuidanceSession(
            session: AppServices.shared.navigationController,
            mapTemplate: template,
            alerts: navigationAlerts,
            displayScale: { [weak interfaceController] in interfaceController?.carTraitCollection.displayScale ?? 2 }
        )
        guidance.onNavigatingChange = { [weak self] navigating in self?.navigatingChanged(navigating) }
        guidance.onVoiceChange = { [weak self] in self?.refreshNavigationBar() }
        self.guidance = guidance
        let tripFlow = CarPlayTripFlow(
            planner: AppServices.shared.tripPlanner,
            session: AppServices.shared.navigationController,
            mapTemplate: template,
            interfaceController: interfaceController,
            previewRoute: previewRoute,
            location: { AppServices.shared.locationManager.currentLocation }
        )
        tripFlow.onChange = { [weak self] in self?.tripChanged() }
        self.tripFlow = tripFlow
        refreshButtons()
        refreshNavigationBar()

        interfaceController.setRootTemplate(template, animated: false) { @Sendable success, error in
            // CPInterfaceController.h: without a completion, a failed
            // presentation throws an exception.
            if !success {
                Self.log.error("CarPlay root template not shown: \(error.map { String(describing: type(of: $0)) } ?? "no error", privacy: .public)")
            }
        }
        // After the root template, so guidance already running on the phone
        // starts its car session on a template that is on screen.
        guidance.start()
        let cameraAlerts = CarPlayCameraAlerts(services: AppServices.shared, alerts: navigationAlerts)
        self.cameraAlerts = cameraAlerts
        cameraAlerts.start()
        tripFlow.start()
        // A Dashboard shortcut may be what brought this scene up.
        CarPlayShortcutRequests.shared.perform = { [weak self] shortcut in self?.performShortcut(shortcut) }
        CarPlayShortcutRequests.shared.deliver()
        #if DEBUG
        installButtonScriptTrigger()
        #endif
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        #if DEBUG
        CarPlayLaunchLog.carPlayDisconnected(templateApplicationScene, window: window)
        #endif
        #if DEBUG
        removeButtonScriptTrigger()
        #endif
        CarPlayShortcutRequests.shared.perform = nil
        guidance?.onNavigatingChange = nil
        guidance?.onVoiceChange = nil
        guidance?.stop()
        guidance = nil
        cameraAlerts?.stop()
        cameraAlerts = nil
        navigationAlerts?.stop()
        navigationAlerts = nil
        tripFlow?.onChange = nil
        tripFlow?.stop()
        tripFlow = nil
        #if DEBUG
        simulateMenu?.stop()
        simulateMenu = nil
        #endif
        AppServices.shared.locationManager.carScreen(.main, connected: false)
        mapViewController?.map.onFollowingChange = nil
        mapViewController?.stop()
        window.rootViewController = nil
        mapTemplate?.mapDelegate = nil
        mapTemplate = nil
        mapViewController = nil
        carWindow = nil
        self.interfaceController = nil
        buttons = [:]
        isPanning = false
        isDragging = false
        AppServices.shared.sceneActivityChanged(.carPlay, active: false)
    }

    // MARK: - Scene Activity

    // While the car's screen shows the app it is in the foreground, phone
    // locked or not, so live speech may load and render as it does on the
    // phone. These come from UIKit for the scene itself, in whatever order
    // relative to `didConnect` (sceneWillEnterForeground can come first).

    func sceneDidBecomeActive(_ scene: UIScene) {
        AppServices.shared.sceneActivityChanged(.carPlay, active: true)
        CarPlayShortcutRequests.shared.deliver()
    }

    // MARK: - Dashboard Shortcuts

    /// The URL a Dashboard shortcut opens to bring this screen forward
    /// (`CarPlayShortcutRequests`). The press itself waits in memory.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard URLContexts.contains(where: { CarPlayShortcutRequests.isShortcutURL($0.url) }) else { return }
        CarPlayShortcutRequests.shared.deliver()
    }

    /// The Dashboard hides its buttons during guidance; a press that raced
    /// guidance starting is dropped.
    private func performShortcut(_ shortcut: CarPlayDashboardShortcut) {
        guard !isNavigating else { return }
        if isPanning { endPanning() }
        tripFlow?.perform(shortcut)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        AppServices.shared.sceneActivityChanged(.carPlay, active: false)
    }

    func contentStyleDidChange(_ contentStyle: UIUserInterfaceStyle) {
        mapViewController?.apply(contentStyle: contentStyle)
        applyGuidanceAppearance(contentStyle)
    }

    /// The guidance card and trip estimates follow the car's light or dark
    /// setting, not the phone's.
    private func applyGuidanceAppearance(_ contentStyle: UIUserInterfaceStyle) {
        mapTemplate?.guidanceBackgroundColor = CarPlayGuidanceAppearance.backgroundColor(for: contentStyle)
        mapTemplate?.tripEstimateStyle = CarPlayGuidanceAppearance.tripEstimateStyle(for: contentStyle)
    }

    // MARK: - Guidance

    /// Guidance started or ended on the car. Starting shows the detailed,
    /// heading-up following view, closes any pushed list and leaves panning;
    /// ending goes back to the browsing buttons and the saved orientation.
    private func navigatingChanged(_ navigating: Bool) {
        guard let map = mapViewController?.map else { return }
        framing = .detailed
        map.framing = .detailed
        if navigating {
            if isPanning { endPanning() }
            if (interfaceController?.templates.count ?? 0) > 1 {
                interfaceController?.popToRootTemplate(animated: true) { @Sendable _, _ in }
            }
            map.orientation = .headingUp
            map.recenter()
        } else {
            map.orientation = NavigationMapOrientation.stored()
        }
        refreshButtons()
        refreshNavigationBar()
    }

    // MARK: - Trip Preview

    /// A trip preview shows its route in the overview, north-up and framing
    /// the whole route, with guidance's detailed/overview button; back to
    /// browsing returns to the detailed view.
    private func tripChanged() {
        if !isNavigating, let map = mapViewController?.map {
            let wanted: NavigationMapFraming = showsRoute ? .overview : .detailed
            if framing != wanted || map.framing != wanted {
                framing = wanted
                map.framing = wanted
                if wanted == .overview { map.recenter() }
            }
        }
        refreshButtons()
        refreshNavigationBar()
    }

    // Every `CPMapTemplateDelegate` method is `nonisolated`. The protocol is
    // declared main-actor, but CarPlay asks `shouldShowNotificationFor` from
    // a background XPC queue when a trip starts while this scene is in the
    // background (the Dashboard in front), and Swift's main-actor check
    // stopped the app there (CarPlay Simulator, iOS 27.2). The questions
    // answer from their arguments alone; the rest run through `CarPlayMain`,
    // which is immediate on the main thread.

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice) {
        // CarPlay hands these over and keeps no use for them; they cross to
        // the main actor and are only read there.
        nonisolated(unsafe) let trip = trip, routeChoice = routeChoice
        CarPlayMain.run { [weak self] in self?.tripFlow?.selectedPreview(for: trip, using: routeChoice) }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        nonisolated(unsafe) let trip = trip, routeChoice = routeChoice
        CarPlayMain.run { [weak self] in self?.tripFlow?.startedTrip(trip, using: routeChoice) }
    }

    nonisolated func mapTemplateShouldProvideNavigationMetadata(_ mapTemplate: CPMapTemplate) -> Bool {
        true
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, displayStyleFor maneuver: CPManeuver) -> CPManeuverDisplayStyle {
        CarPlayGuidanceSession.displayStyle(for: maneuver)
    }

    /// With another app on the car's screen, CarPlay shows the next
    /// maneuver as a banner, and updates its distance there (Apple's guide,
    /// "shouldShowNotificationFor").
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, shouldShowNotificationFor maneuver: CPManeuver) -> Bool {
        CarPlayGuidanceSession.showsNotification(for: maneuver)
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, shouldUpdateNotificationFor maneuver: CPManeuver,
                                 with travelEstimates: CPTravelEstimates) -> Bool {
        CarPlayGuidanceSession.showsNotification(for: maneuver)
    }

    /// With another app on the car's screen, every navigation alert shows as
    /// a banner: the arrival, and camera warnings (`CarPlayCameraAlerts`).
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, shouldShowNotificationFor navigationAlert: CPNavigationAlert) -> Bool {
        true
    }

    nonisolated func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in self?.guidance?.systemCancelled() }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didDismiss navigationAlert: CPNavigationAlert,
                                 dismissalContext: CPNavigationAlert.DismissalContext) {
        CarPlayMain.run { [weak self] in self?.navigationAlerts?.didDismiss(navigationAlert) }
    }

    // MARK: - Map Buttons

    private func makeButton(_ kind: CarPlayMapButton) -> CPMapButton {
        CPMapButton { @Sendable [weak self] _ in CarPlayMain.run { self?.pressed(kind) } }
    }

    private func pressed(_ kind: CarPlayMapButton) {
        guard let map = mapViewController?.map else { return }
        switch kind {
        case .zoomIn: map.zoomIn()
        case .zoomOut: map.zoomOut()
        case .orientation:
            let orientation = map.orientation.toggled
            orientation.store()
            map.orientation = orientation
            refreshButtons()
        case .framing:
            framing = framing.toggled
            map.framing = framing
            refreshButtons()
        case .recenter:
            // During guidance Resume goes back to the detailed view.
            if isNavigating {
                framing = .detailed
                map.framing = .detailed
            }
            map.recenter()
        case .pan:
            // The Done button goes up with the request rather than waiting
            // for the delegate, so panning is never shown without a way out.
            setPanning(true)
            mapTemplate?.showPanningInterface(animated: true)
        }
    }

    /// Sets the template's buttons for the current state. The template shows
    /// the first four of the array whether hidden or not, so the array itself
    /// changes rather than each button's `isHidden`.
    private func refreshButtons() {
        guard let mapTemplate, let map = mapViewController?.map else { return }
        for kind in CarPlayMapButton.allCases {
            buttons[kind]?.image = kind.image(orientation: map.orientation, framing: framing)
        }
        mapTemplate.mapButtons = CarPlayMapButton.visible(following: map.isFollowing, panning: isPanning, navigating: showsRoute)
            .compactMap { buttons[$0] }
    }

    // MARK: - Navigation Bar

    private func setPanning(_ panning: Bool) {
        guard panning != isPanning else { return }
        isPanning = panning
        refreshButtons()
        refreshNavigationBar()
    }

    private func refreshNavigationBar() {
        guard let mapTemplate else { return }
        mapTemplate.automaticallyHidesNavigationBar = CarPlayNavigationBar.automaticallyHides(panning: isPanning, dragging: isDragging)
        let scene = (leading: CarPlayNavigationBar.leadingButtons(panning: isPanning, navigating: isNavigating).map(barButton),
                     trailing: CarPlayNavigationBar.trailingButtons(panning: isPanning, navigating: isNavigating).map(barButton))
        let bar = CarPlayTripBar.merge(trip: tripFlow?.barButtons() ?? ([], []), scene: scene, navigating: isNavigating)
        mapTemplate.leadingNavigationBarButtons = bar.leading
        mapTemplate.trailingNavigationBarButtons = bar.trailing
    }

    private func barButton(_ kind: CarPlayNavigationBar.Button) -> CPBarButton {
        if kind == .voice {
            let voice = guidance?.voiceState ?? .init(mode: .all, enabled: true)
            let image = UIImage(systemName: CarPlayVoiceButton.symbolName(mode: voice.mode, voiceEnabled: voice.enabled),
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
            if let image {
                let button = CPBarButton(image: image.withRenderingMode(.alwaysTemplate)) { @Sendable [weak self] _ in
                    CarPlayMain.run { self?.pressed(kind) }
                }
                button.isEnabled = CarPlayVoiceButton.isEnabled(voiceEnabled: voice.enabled)
                return button
            }
        }
        return CPBarButton(title: kind.title) { @Sendable [weak self] _ in CarPlayMain.run { self?.pressed(kind) } }
    }

    private func pressed(_ kind: CarPlayNavigationBar.Button) {
        switch kind {
        case .done: endPanning()
        case .voice: guidance?.toggleVoice()
        case .end: guidance?.endFromCar()
        #if DEBUG
        case .simulate: showSimulateMenu()
        #endif
        }
    }

    #if DEBUG
    private func showSimulateMenu() {
        guard let interfaceController else { return }
        let menu = simulateMenu ?? CarPlaySimulateMenu(session: AppServices.shared.navigationController)
        simulateMenu = menu
        menu.show(on: interfaceController)
    }
    #endif

    private func endPanning() {
        mapTemplate?.dismissPanningInterface(animated: true)
        setPanning(false)
    }

    // MARK: - Panning

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            guard let map = mapViewController?.map else { return }
            for step in CarPlayMapControls.panDirections(direction) { map.pan(step) }
        }
    }

    /// An arrow held down: the map moves steadily until it is released.
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, panBeganWith direction: CPMapTemplate.PanDirection) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.beginContinuousPan(CarPlayMapControls.panDirections(direction))
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, panEndedWith direction: CPMapTemplate.PanDirection) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.endContinuousPan()
        }
    }

    nonisolated func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            setPanning(true)
        }
    }

    nonisolated func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.endContinuousPan()
            setPanning(false)
        }
    }

    // MARK: - Touch Gestures

    // Cars with a touchscreen report drags, and from iOS 26 pinches, turns
    // and two-finger slides, through the template; the window itself gets
    // no touches. Apple allows them only for moving the map.

    nonisolated func mapTemplateDidBeginPanGesture(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            isDragging = true
            refreshNavigationBar()
            mapViewController?.map.beginDrag()
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity: CGPoint) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            #if DEBUG
            CarPlayLaunchLog.carPlayGesture("drag translation=\(translation) velocity=\(velocity)")
            #endif
            mapViewController?.map.drag(translation: translation)
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didEndPanGestureWithVelocity velocity: CGPoint) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.endDrag()
            isDragging = false
            refreshNavigationBar()
        }
    }

    nonisolated func mapTemplateDidBeginZoomGesture(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.beginPinch()
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdateZoomGestureWithCenter center: CGPoint, scale: CGFloat, velocity: CGFloat) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            #if DEBUG
            CarPlayLaunchLog.carPlayGesture("zoom center=\(center) scale=\(scale)")
            #endif
            mapViewController?.map.pinch(scale: scale, center: center)
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didEndZoomGestureWithVelocity velocity: CGFloat) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.endGesture()
        }
    }

    /// In north-up, a turn leaves following like every other gesture and
    /// turns the map freely; recenter goes back to north-up. Ignoring it
    /// would make the touchscreen feel broken.
    nonisolated func mapTemplateDidBeginRotationGesture(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.beginRotation()
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didRotateWithCenter center: CGPoint, rotation: CGFloat, velocity: CGFloat) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            #if DEBUG
            CarPlayLaunchLog.carPlayGesture("rotate rotation=\(rotation)")
            #endif
            mapViewController?.map.rotate(by: rotation)
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, rotationDidEndWithVelocity velocity: CGFloat) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.endGesture()
        }
    }

    nonisolated func mapTemplateDidBeginPitchGesture(_ mapTemplate: CPMapTemplate) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.beginPitch()
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, pitchWithCenter center: CGPoint) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            #if DEBUG
            CarPlayLaunchLog.carPlayGesture("pitch center=\(center)")
            #endif
            mapViewController?.map.pitch(center: center)
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, pitchEndedWithCenter center: CGPoint) {
        CarPlayMain.run { [weak self] in
            guard let self else { return }
            mapViewController?.map.pitch(center: center)
            mapViewController?.map.endGesture()
        }
    }

    // MARK: - Debug Button Script

    #if DEBUG
    private var buttonScript: Task<Void, Never>?
    private var buttonScriptObserver: NSObjectProtocol?
    private var debugObservers: [NSObjectProtocol] = []

    /// Debug only. Posting the Darwin notification
    /// `CarPlayLaunchLog.buttonScriptDarwinName` to the phone presses the map
    /// and navigation-bar buttons on a timer, so layout and centring can be
    /// checked from car-screen captures without touching the car. Each step is
    /// logged as `carplay.script`.
    private func installButtonScriptTrigger() {
        CarPlayLaunchLog.installButtonScriptTrigger()
        guard buttonScriptObserver == nil else { return }
        buttonScriptObserver = NotificationCenter.default.addObserver(
            forName: CarPlayLaunchLog.buttonScriptRequested, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.runButtonScript() }
        }
        let commands: [(String, @MainActor (CarPlaySceneDelegate) -> Void)] = [
            (CarPlayLaunchLog.startDriveDarwinName, { _ in
                CarPlayLaunchLog.event("carplay.script", "step=startDrive")
                Task { @MainActor in await CarPlayDebugDrive.start(services: AppServices.shared) }
            }),
            (CarPlayLaunchLog.guidanceScriptDarwinName, { $0.runGuidanceScript() }),
            (CarPlayLaunchLog.endGuidanceDarwinName, { delegate in
                CarPlayLaunchLog.event("carplay.script", "step=end navigating=\(delegate.isNavigating)")
                delegate.pressed(CarPlayNavigationBar.Button.end)
            }),
            (CarPlayLaunchLog.simulateScriptDarwinName, { $0.runSimulateScript() }),
        ]
        for (name, command) in commands {
            debugObservers.append(NotificationCenter.default.addObserver(
                forName: CarPlayLaunchLog.requested(name), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    command(self)
                }
            })
        }
    }

    private func removeButtonScriptTrigger() {
        buttonScript?.cancel()
        buttonScript = nil
        scriptOrigin = nil
        if let buttonScriptObserver { NotificationCenter.default.removeObserver(buttonScriptObserver) }
        buttonScriptObserver = nil
        for observer in debugObservers { NotificationCenter.default.removeObserver(observer) }
        debugObservers = []
    }

    /// Runs `steps` six seconds apart, logging each with the camera.
    private func runScript(_ steps: [ScriptStep]) {
        buttonScript?.cancel()
        scriptOrigin = nil
        buttonScript = Task { @MainActor [weak self] in
            do {
                for step in steps {
                    guard let self else { return }
                    let started = ContinuousClock.now
                    CarPlayLaunchLog.event("carplay.script", "step=\(step.name) \(self.cameraSummary()) \(self.guidanceSummary())")
                    try await step.run(self)
                    CarPlayLaunchLog.event("carplay.script", "after=\(step.name) \(self.cameraSummary()) \(self.guidanceSummary())")
                    try await Task.sleep(until: started + .seconds(6))
                }
                CarPlayLaunchLog.event("carplay.script", "step=finished")
            } catch {
                return
            }
        }
    }

    /// The guidance controls, for captures six seconds apart: the voice
    /// button through its three states, the overview and back, two arrows
    /// (the map stops following and Resume appears), then Resume.
    private func runGuidanceScript() {
        runScript([
            ("voiceCamerasOnly", { $0.pressed(CarPlayNavigationBar.Button.voice) }),
            ("voiceMuted", { $0.pressed(CarPlayNavigationBar.Button.voice) }),
            ("voiceAll", { $0.pressed(CarPlayNavigationBar.Button.voice) }),
            ("overview", { $0.pressed(CarPlayMapButton.framing) }),
            ("detailed", { $0.pressed(CarPlayMapButton.framing) }),
            ("arrows", { delegate in
                for _ in 0..<2 {
                    if let template = delegate.mapTemplate { delegate.mapTemplate(template, panWith: .right) }
                    try await Task.sleep(for: .milliseconds(700))
                }
            }),
            ("resume", { $0.pressed(CarPlayMapButton.recenter) }),
        ])
    }

    /// Opens the Simulate list, presses its switch, and closes it again.
    private func runSimulateScript() {
        runScript([
            ("simulateOpen", { $0.pressed(CarPlayNavigationBar.Button.simulate) }),
            ("simulateToggle", { $0.simulateMenu?.press(.toggle) }),
            ("simulateClose", { delegate in delegate.interfaceController?.popToRootTemplate(animated: true) { @Sendable _, _ in } }),
        ])
    }

    /// What the script log needs about guidance: no text, no place.
    private func guidanceSummary() -> String {
        let session = AppServices.shared.navigationController
        return "navigating=\(isNavigating) active=\(session.isActive) voice=\(session.voiceMode) simulate=\(session.simulateDrive) "
            + "framing=\(framing == .overview ? "overview" : "detailed") panning=\(isPanning)"
    }

    private typealias ScriptStep = (name: String, run: @MainActor (CarPlaySceneDelegate) async throws -> Void)

    /// Six seconds apart, so a car-screen capture four seconds after each
    /// step sees it settled.
    private func runButtonScript() {
        buttonScript?.cancel()
        scriptOrigin = nil
        func arrows(_ direction: CPMapTemplate.PanDirection, _ count: Int) -> @MainActor (CarPlaySceneDelegate) async throws -> Void {
            { delegate in
                for _ in 0..<count {
                    if let template = delegate.mapTemplate { delegate.mapTemplate(template, panWith: direction) }
                    try await Task.sleep(for: .milliseconds(700))
                }
            }
        }
        let steps: [ScriptStep] = [
            ("orientationNorthUp", { $0.pressed(CarPlayMapButton.orientation) }),
            ("zoomOut", { $0.pressed(CarPlayMapButton.zoomOut) }),
            ("recenterNorthUp", { $0.pressed(CarPlayMapButton.recenter) }),
            ("right3", arrows(.right, 3)),
            ("left3", arrows(.left, 3)),
            ("up3", arrows(.up, 3)),
            ("down3", arrows(.down, 3)),
            ("drag", { delegate in
                guard let template = delegate.mapTemplate else { return }
                delegate.mapTemplateDidBeginPanGesture(template)
                for _ in 0..<30 {
                    delegate.mapTemplate(template, didUpdatePanGestureWithTranslation: CGPoint(x: 4, y: 0), velocity: CGPoint(x: 120, y: 0))
                    try await Task.sleep(for: .milliseconds(33))
                }
                delegate.mapTemplate(template, didEndPanGestureWithVelocity: .zero)
            }),
            ("holdRight", { delegate in
                guard let template = delegate.mapTemplate else { return }
                delegate.mapTemplate(template, panBeganWith: .right)
                try await Task.sleep(for: .milliseconds(1500))
                delegate.mapTemplate(template, panEndedWith: .right)
            }),
            ("recenter", { $0.pressed(CarPlayMapButton.recenter) }),
            ("orientationHeadingUp", { $0.pressed(CarPlayMapButton.orientation) }),
        ]
        buttonScript = Task { @MainActor [weak self] in
            do {
                for step in steps {
                    guard let self else { return }
                    let started = ContinuousClock.now
                    CarPlayLaunchLog.event("carplay.script", "step=\(step.name) \(self.cameraSummary())")
                    try await step.run(self)
                    CarPlayLaunchLog.event("carplay.script", "after=\(step.name) \(self.cameraSummary())")
                    try await Task.sleep(until: started + .seconds(6))
                }
                CarPlayLaunchLog.event("carplay.script", "step=finished")
            } catch {
                return
            }
        }
    }

    /// The camera as offsets in metres from where the script started, so the
    /// log names no place.
    private var scriptOrigin: CLLocationCoordinate2D?

    private func cameraSummary() -> String {
        guard let map = mapViewController?.map else { return "" }
        let camera = map.cameraTarget
        let origin = scriptOrigin ?? camera.centerCoordinate
        scriptOrigin = origin
        let north = (camera.centerCoordinate.latitude - origin.latitude) * 111_320
        let east = (camera.centerCoordinate.longitude - origin.longitude) * 111_320 * cos(origin.latitude * .pi / 180)
        return String(format: "following=%@ orientation=%@ n=%.1f e=%.1f d=%.0f p=%.1f h=%.1f",
                      map.isFollowing ? "yes" : "no", map.orientation.rawValue, north, east,
                      camera.centerCoordinateDistance, camera.pitch, camera.heading)
    }
    #endif
}
