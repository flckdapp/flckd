import MapKit
import XCTest
@testable import YoureFlocked

/// Markers are styled by relevance to the route shown: the route's cameras
/// in the usual style, others smaller and dimmer, passed ones faded. A
/// change restyles the existing views in place; no marker is rebuilt.
@MainActor
final class NavigationCameraRelevanceTests: XCTestCase {

    private static func camera(_ id: Int64, north: Double, direction: Int? = nil) -> SurveillanceCamera {
        var tags = ["surveillance:type": "ALPR"]
        if let direction { tags["direction"] = "\(direction)" }
        return SurveillanceCamera(osmID: id, latitude: north / 111_320, longitude: 0, tags: tags)
    }

    private let cameras = [camera(1, north: 50, direction: 180), camera(2, north: 100), camera(3, north: 150, direction: 90)]

    private func carMap() throws -> (NavigationMapController, UIWindow) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false, camerasInView: true))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        controller.show(region: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 100 / 111_320, longitude: 0),
                                                   span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        return (controller, window)
    }

    private func snapshot(_ marks: RouteCameraMarks?) -> NavigationSnapshot {
        var snapshot = NavigationSnapshot.idle(location: nil, cameras: cameras)
        snapshot.cameraMarks = marks
        return snapshot
    }

    private func waitForMarkers(_ controller: NavigationMapController) async throws {
        for _ in 0..<40 where controller.cameraMarkerAppearance.count < cameras.count {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(controller.cameraMarkerAppearance.count, cameras.count)
    }

    /// To two places: UIKit keeps opacity as a float.
    private func alphas(_ controller: NavigationMapController) -> [Int64: Double] {
        controller.cameraMarkerAppearance.mapValues { ($0.alpha * 100).rounded() / 100 }
    }

    func testMarkersFollowTheRouteAndThePassedSetInPlace() async throws {
        let (controller, window) = try carMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }

        controller.update(snapshot(RouteCameraMarks(route: [1, 2])))
        try await waitForMarkers(controller)
        XCTAssertEqual(alphas(controller), [1: 1, 2: 1, 3: CameraMarkerRelevance.offRoute.alpha], "styled when made")
        XCTAssertEqual(controller.cameraMarkerAppearance[3]?.scale ?? 0, CameraMarkerRelevance.offRoute.scale, accuracy: 0.001)
        let views = controller.cameraMarkerAppearance.mapValues(\.view)

        controller.update(snapshot(RouteCameraMarks(route: [1, 2], passed: [1])))
        XCTAssertEqual(alphas(controller), [1: CameraMarkerRelevance.passed.alpha, 2: 1, 3: CameraMarkerRelevance.offRoute.alpha])
        XCTAssertEqual(controller.cameraMarkerAppearance.mapValues(\.view), views, "restyled, not rebuilt")

        controller.update(snapshot(nil))
        XCTAssertEqual(alphas(controller), [1: 1, 2: 1, 3: 1], "no route: the usual style")
        XCTAssertEqual(controller.cameraMarkerAppearance.mapValues(\.view), views)
        XCTAssertEqual(controller.shownCameraMarkers.cameras, cameras.count)
    }

    /// Restyling scales the drawing inside the marker, leaving the marker
    /// view's turn against the map's heading alone.
    func testRestylingKeepsTheWedgeTurnedToTheMap() async throws {
        let (controller, window) = try carMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        controller.beginRotation()
        controller.rotate(by: 67 * .pi / 180)
        controller.endGesture()
        controller.update(snapshot(RouteCameraMarks(route: [2])))
        try await waitForMarkers(controller)
        let before = controller.cameraWedgeScreenAngles
        XCTAssertEqual(before.count, 2)
        controller.update(snapshot(RouteCameraMarks(route: [2], passed: [2])))
        for (id, angle) in controller.cameraWedgeScreenAngles {
            XCTAssertEqual(angle, try XCTUnwrap(before[id]), accuracy: 0.5)
        }
    }
}
