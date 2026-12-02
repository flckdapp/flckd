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

    // MARK: - Scene

    /// Apple requires the window's root view controller and the root template
    /// to be set before this returns.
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
        map.map.onFollowingChange = { [weak self] _ in self?.refreshButtons() }
        window.rootViewController = map

        let template = CPMapTemplate()
        template.mapDelegate = self
        buttons = Dictionary(uniqueKeysWithValues: CarPlayMapButton.allCases.map { ($0, makeButton($0)) })
        template.mapButtons = CarPlayMapButton.allCases.compactMap { buttons[$0] }

        self.interfaceController = interfaceController
        carWindow = window
        mapViewController = map
        mapTemplate = template
        isPanning = false
        refreshButtons()

        interfaceController.setRootTemplate(template, animated: false) { success, error in
            // Without a completion, a failed presentation throws an exception.
            if !success {
                Self.log.error("CarPlay root template not shown: \(error.map { String(describing: type(of: $0)) } ?? "no error", privacy: .public)")
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        #if DEBUG
        CarPlayLaunchLog.carPlayDisconnected(templateApplicationScene, window: window)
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
    }

    func contentStyleDidChange(_ contentStyle: UIUserInterfaceStyle) {
        mapViewController?.apply(contentStyle: contentStyle)
    }

    // MARK: - Map Buttons

    private func makeButton(_ kind: CarPlayMapButton) -> CPMapButton {
        let button = CPMapButton { [weak self] _ in self?.pressed(kind) }
        button.image = kind.image
        return button
    }

    private func pressed(_ kind: CarPlayMapButton) {
        guard let map = mapViewController?.map else { return }
        switch kind {
        case .zoomIn: map.zoomIn()
        case .zoomOut: map.zoomOut()
        case .recenter:
            if mapTemplate?.isPanningInterfaceVisible == true { mapTemplate?.dismissPanningInterface(animated: true) }
            map.recenter()
        case .pan: mapTemplate?.showPanningInterface(animated: true)
        }
    }

    private func refreshButtons() {
        let following = mapViewController?.map.isFollowing ?? true
        for (kind, button) in buttons {
            button.isHidden = kind.isHidden(following: following, panning: isPanning)
        }
    }

    // MARK: - Panning

    func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        guard let map = mapViewController?.map else { return }
        for step in CarPlayMapControls.panDirections(direction) { map.pan(step) }
    }

    func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
        isPanning = true
        refreshButtons()
    }

    func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
        isPanning = false
        refreshButtons()
    }
}
