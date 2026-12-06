import MapKit
import XCTest
@testable import YoureFlocked

/// The parts of the route a camera can see are drawn over the route line,
/// at its level, on top of it, as sub-polylines of the route; they follow
/// the route when it is replaced and change on their own when a camera is
/// passed. Synthetic geometry on null island.
@MainActor
final class NavigationMapCameraStretchTests: XCTestCase {

    private static func point(east: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: 0, longitude: east / 111_320)
    }

    private let route = stride(from: 0.0, through: 2_000, by: 100).map { point(east: $0) }

    private var twoStretches: RouteCameraStretches {
        RouteCameraStretches.make(geometry: RouteGeometry(route), stretches: [.init(start: 250, end: 350), .init(start: 920, end: 980)])
    }

    private func snapshot(_ geometry: [CLLocationCoordinate2D], stretches: RouteCameraStretches?) -> NavigationSnapshot {
        var snapshot = NavigationSnapshot.idle(location: nil)
        snapshot.remainingGeometry = geometry
        snapshot.cameraStretches = stretches
        return snapshot
    }

    private func controller() -> NavigationMapController {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false, camerasInView: true))
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 480)
        return controller
    }

    func testStretchesDrawOnTopOfTheLineAtItsLevel() {
        let map = controller()
        defer { map.stop() }
        map.update(snapshot(route, stretches: twoStretches))
        XCTAssertEqual(map.routeOverlayCounts.aboveLabels, 0, "street names stay above everything")
        XCTAssertEqual(map.routeOverlays.map(\.title), ["route-casing", nil, NavigationMapController.cameraStretchTitle,
                                                       NavigationMapController.cameraStretchTitle],
                       "casing, line, then the stretches on top")
        // 250-350 m crosses the 300 m vertex, which lies on a straight
        // road, so the drawn stretch keeps only its ends (`RouteLineShape`).
        XCTAssertEqual(map.routeOverlays[2].points, 2)
        XCTAssertEqual(map.routeOverlays[3].points, 2)
    }

    /// A camera passed: only the stretch overlays change; the line and its
    /// casing are the same objects.
    func testAPassedCameraReplacesOnlyTheStretches() {
        let map = controller()
        defer { map.stop() }
        map.update(snapshot(route, stretches: twoStretches))
        let line = map.routeOverlays.prefix(2).map(\.id)

        let fewer = RouteCameraStretches.make(geometry: RouteGeometry(route), stretches: [.init(start: 920, end: 980)])
        map.update(snapshot(route, stretches: fewer))
        XCTAssertEqual(map.routeOverlays.count, 3)
        XCTAssertEqual(map.routeOverlays.prefix(2).map(\.id), line, "line and casing untouched")
        XCTAssertEqual(map.routeOverlays.last?.title, NavigationMapController.cameraStretchTitle)

        // The same stretches again change nothing.
        let ids = map.routeOverlays.map(\.id)
        map.update(snapshot(route, stretches: fewer))
        XCTAssertEqual(map.routeOverlays.map(\.id), ids)

        map.update(snapshot(route, stretches: nil))
        XCTAssertEqual(map.routeOverlays.map(\.title), ["route-casing", nil])
    }

    /// A step advance or reroute replaces the route overlays; the stretches
    /// come back on top of the new line. No route, no stretches.
    func testStretchesFollowANewRouteLineAndGoWithIt() {
        let map = controller()
        defer { map.stop() }
        map.update(snapshot(route, stretches: twoStretches))
        map.update(snapshot(Array(route.dropFirst(5)), stretches: twoStretches))
        XCTAssertEqual(map.routeOverlays.map(\.title), ["route-casing", nil, NavigationMapController.cameraStretchTitle,
                                                       NavigationMapController.cameraStretchTitle])
        map.update(snapshot([], stretches: twoStretches))
        XCTAssertEqual(map.routeOverlayCounts.aboveRoads, 0, "no line, nothing to draw on")
    }

    func testTheWarningColourDiffersInLightAndDark() {
        let light = NavigationMapController.cameraStretchColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let dark = NavigationMapController.cameraStretchColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        XCTAssertNotEqual(light, dark)
        XCTAssertNotEqual(light, UIColor(NavigationPalette.accent))
    }
}

@MainActor
final class CarPlayPreviewStretchTests: XCTestCase {

    /// A preview's stretches arrive after its drawing and are dropped if
    /// another choice was drawn meanwhile; the snapshot carries them.
    func testPreviewStretchesBelongToTheirDrawing() {
        let preview = CarPlayPreviewRoute()
        let route = [CLLocationCoordinate2D(latitude: 0, longitude: 0), CLLocationCoordinate2D(latitude: 0, longitude: 0.01)]
        let drawing = CarPlayPreviewRoute.Drawing(coordinates: route, destination: nil, destinationName: "Test", cameras: [])
        let stretches = RouteCameraStretches.make(geometry: RouteGeometry(route), stretches: [.init(start: 100, end: 200)])

        preview.show(drawing)
        let first = preview.generation
        preview.show(drawing)
        preview.showStretches(stretches, generation: first)
        XCTAssertNil(preview.stretches, "for an earlier drawing")

        preview.showStretches(stretches, generation: preview.generation)
        var snapshot = NavigationSnapshot.idle(location: nil)
        preview.apply(to: &snapshot)
        XCTAssertEqual(snapshot.cameraStretches, stretches)

        preview.show(nil)
        XCTAssertNil(preview.stretches)
    }
}
