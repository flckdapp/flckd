import MapKit
import XCTest
@testable import YoureFlocked

/// A camera marker's wedge is drawn at its compass direction and the marker
/// view is turned against the map's heading. The turn was applied only when
/// the heading changed, to markers already on screen, so a marker MapKit
/// made while the heading held steady (a straight road, heading-up) was drawn
/// as if the map were north-up, off by the whole heading, until the heading
/// next moved and it swung round to the right direction.
@MainActor
final class NavigationCameraMarkerHeadingTests: XCTestCase {

    /// A camera facing south, a little north of null island.
    private static let southFacing = SurveillanceCamera(
        osmID: 1, latitude: 0.001, longitude: 0, tags: ["surveillance:type": "ALPR", "direction": "180"])
    private static let westFacing = SurveillanceCamera(
        osmID: 2, latitude: 0.0012, longitude: 0.0004, tags: ["surveillance:type": "ALPR", "direction": "270"])

    /// The car map, in a window so MapKit makes marker views, turned to a
    /// heading of 293 degrees and left there. No fix arrives, so the display
    /// link never touches the markers: the heading is steady, as on a
    /// straight road.
    private func turnedCarMap() throws -> (NavigationMapController, UIWindow) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false, camerasInView: true))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        controller.show(region: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0.001, longitude: 0),
                                                   span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        controller.beginRotation()
        controller.rotate(by: 67 * .pi / 180)
        controller.endGesture()
        XCTAssertEqual(controller.shownCamera.heading, 293, accuracy: 0.5)
        return (controller, window)
    }

    /// The wedge's angle on screen for a compass `direction` on a map turned
    /// to `heading`.
    private static func expected(_ direction: Double, heading: Double) -> Double {
        ((direction - heading).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    private func waitForMarkers(_ controller: NavigationMapController, ids: Set<Int64>) async throws {
        for _ in 0..<40 where !ids.isSubset(of: Set(controller.cameraWedgeScreenAngles.keys)) {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ids.isSubset(of: Set(controller.cameraWedgeScreenAngles.keys)),
                      "MapKit made no view for \(ids.subtracting(controller.cameraWedgeScreenAngles.keys))")
    }

    private func assertAngle(_ controller: NavigationMapController, _ camera: SurveillanceCamera,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let angle = try XCTUnwrap(controller.cameraWedgeScreenAngles[camera.id], file: file, line: line)
        let want = Self.expected(try XCTUnwrap(camera.direction), heading: controller.shownCamera.heading)
        var delta = abs(angle - want).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta = 360 - delta }
        XCTAssertLessThan(delta, 1, "camera \(camera.id) drawn at \(angle), should be \(want)", file: file, line: line)
    }

    /// A marker made on an already turned map points the right way, both
    /// for the first cameras and for one that arrives later.
    func testMarkersMadeOnATurnedMapPointTheRightWay() async throws {
        let (controller, window) = try turnedCarMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }

        controller.update(.idle(location: nil, cameras: [Self.southFacing]))
        try await waitForMarkers(controller, ids: [Self.southFacing.id])
        try assertAngle(controller, Self.southFacing)

        controller.update(.idle(location: nil, cameras: [Self.southFacing, Self.westFacing]))
        try await waitForMarkers(controller, ids: [Self.southFacing.id, Self.westFacing.id])
        try assertAngle(controller, Self.southFacing)
        try assertAngle(controller, Self.westFacing)
    }

    /// A marker the car map takes off as it scrolls out of view and puts
    /// back as it returns gets a new view, which must be turned too.
    func testAMarkerPutBackAfterLeavingTheViewPointsTheRightWay() async throws {
        let (controller, window) = try turnedCarMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        let region = controller.shownRegion

        controller.update(.idle(location: nil, cameras: [Self.southFacing]))
        try await waitForMarkers(controller, ids: [Self.southFacing.id])

        // Far enough that the camera leaves the drawn margin.
        var away = region
        away.center.latitude += 0.05
        controller.show(region: away)
        for _ in 0..<40 where controller.shownCameraMarkers.cameras > 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(controller.shownCameraMarkers.cameras, 0)

        // `show(region:)` turns the map north-up; turn it back before the
        // markers are reconciled.
        controller.show(region: region)
        controller.beginRotation()
        controller.rotate(by: 67 * .pi / 180)
        controller.endGesture()
        XCTAssertEqual(controller.shownCamera.heading, 293, accuracy: 0.5)
        try await waitForMarkers(controller, ids: [Self.southFacing.id])
        try assertAngle(controller, Self.southFacing)
    }
}
