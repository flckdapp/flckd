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
/// Not built yet: the turn-by-turn templates (`CPNavigationSession`,
/// maneuvers, estimates), destination search and trip previews.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPMapTemplateDelegate {

    private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")

    private var interfaceController: CPInterfaceController?
    private var carWindow: CPWindow?
    private var mapViewController: CarPlayMapViewController?
    private var mapTemplate: CPMapTemplate?
    private var buttons: [CarPlayMapButton: CPMapButton] = [:]
    private var isPanning = false
    private var isDragging = false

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
        let map = CarPlayMapViewController(feed: CarPlayMapFeed(services: AppServices.shared))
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
        refreshButtons()
        refreshNavigationBar()

        interfaceController.setRootTemplate(template, animated: false) { success, error in
            // CPInterfaceController.h: without a completion, a failed
            // presentation throws an exception.
            if !success {
                Self.log.error("CarPlay root template not shown: \(error.map { String(describing: type(of: $0)) } ?? "no error", privacy: .public)")
            }
        }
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
    }

    func contentStyleDidChange(_ contentStyle: UIUserInterfaceStyle) {
        mapViewController?.apply(contentStyle: contentStyle)
    }

    // MARK: - Map Buttons

    private func makeButton(_ kind: CarPlayMapButton) -> CPMapButton {
        CPMapButton { [weak self] _ in self?.pressed(kind) }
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
        case .recenter: map.recenter()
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
        buttons[.orientation]?.image = CarPlayMapButton.orientation.image(orientation: map.orientation)
        for kind in CarPlayMapButton.allCases where kind != .orientation {
            buttons[kind]?.image = kind.image(orientation: map.orientation)
        }
        mapTemplate.mapButtons = CarPlayMapButton.visible(following: map.isFollowing, panning: isPanning).compactMap { buttons[$0] }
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
        mapTemplate.trailingNavigationBarButtons = CarPlayNavigationBar.trailingButtons(panning: isPanning).map { kind in
            CPBarButton(title: kind.title) { [weak self] _ in self?.pressed(kind) }
        }
    }

    private func pressed(_ kind: CarPlayNavigationBar.Button) {
        switch kind {
        case .done: endPanning()
        }
    }

    private func endPanning() {
        mapTemplate?.dismissPanningInterface(animated: true)
        setPanning(false)
    }

    // MARK: - Panning

    func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        guard let map = mapViewController?.map else { return }
        for step in CarPlayMapControls.panDirections(direction) { map.pan(step) }
    }

    /// An arrow held down: the map moves steadily until it is released.
    func mapTemplate(_ mapTemplate: CPMapTemplate, panBeganWith direction: CPMapTemplate.PanDirection) {
        mapViewController?.map.beginContinuousPan(CarPlayMapControls.panDirections(direction))
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, panEndedWith direction: CPMapTemplate.PanDirection) {
        mapViewController?.map.endContinuousPan()
    }

    func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
        setPanning(true)
    }

    func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
        mapViewController?.map.endContinuousPan()
        setPanning(false)
    }

    // MARK: - Touch Gestures

    // Cars with a touchscreen report drags, and from iOS 26 pinches, turns
    // and two-finger slides, through the template; the window itself gets
    // no touches. Apple allows them only for moving the map.

    func mapTemplateDidBeginPanGesture(_ mapTemplate: CPMapTemplate) {
        isDragging = true
        refreshNavigationBar()
        mapViewController?.map.beginDrag()
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity: CGPoint) {
        #if DEBUG
        CarPlayLaunchLog.carPlayGesture("drag translation=\(translation) velocity=\(velocity)")
        #endif
        mapViewController?.map.drag(translation: translation)
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didEndPanGestureWithVelocity velocity: CGPoint) {
        mapViewController?.map.endDrag()
        isDragging = false
        refreshNavigationBar()
    }

    func mapTemplateDidBeginZoomGesture(_ mapTemplate: CPMapTemplate) {
        mapViewController?.map.beginPinch()
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdateZoomGestureWithCenter center: CGPoint, scale: CGFloat, velocity: CGFloat) {
        #if DEBUG
        CarPlayLaunchLog.carPlayGesture("zoom center=\(center) scale=\(scale)")
        #endif
        mapViewController?.map.pinch(scale: scale, center: center)
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didEndZoomGestureWithVelocity velocity: CGFloat) {
        mapViewController?.map.endGesture()
    }

    /// In north-up, a turn leaves following like every other gesture and
    /// turns the map freely; recenter goes back to north-up. Ignoring it
    /// would make the touchscreen feel broken.
    func mapTemplateDidBeginRotationGesture(_ mapTemplate: CPMapTemplate) {
        mapViewController?.map.beginRotation()
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didRotateWithCenter center: CGPoint, rotation: CGFloat, velocity: CGFloat) {
        #if DEBUG
        CarPlayLaunchLog.carPlayGesture("rotate rotation=\(rotation)")
        #endif
        mapViewController?.map.rotate(by: rotation)
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, rotationDidEndWithVelocity velocity: CGFloat) {
        mapViewController?.map.endGesture()
    }

    func mapTemplateDidBeginPitchGesture(_ mapTemplate: CPMapTemplate) {
        mapViewController?.map.beginPitch()
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, pitchWithCenter center: CGPoint) {
        #if DEBUG
        CarPlayLaunchLog.carPlayGesture("pitch center=\(center)")
        #endif
        mapViewController?.map.pitch(center: center)
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, pitchEndedWithCenter center: CGPoint) {
        mapViewController?.map.pitch(center: center)
        mapViewController?.map.endGesture()
    }

    // MARK: - Debug Button Script

    #if DEBUG
    private var buttonScript: Task<Void, Never>?
    private var buttonScriptObserver: NSObjectProtocol?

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
    }

    private func removeButtonScriptTrigger() {
        buttonScript?.cancel()
        buttonScript = nil
        scriptOrigin = nil
        if let buttonScriptObserver { NotificationCenter.default.removeObserver(buttonScriptObserver) }
        buttonScriptObserver = nil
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
