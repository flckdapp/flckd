import MapKit
import XCTest
@testable import YoureFlocked

/// The route line is drawn at MapKit's above-roads level, below labels, so
/// street names stay readable over it, and it stays one whole line through
/// a turn and a step advance.
@MainActor
final class NavigationMapRouteLineTests: XCTestCase {

    // Synthetic geometry near null island: north to a corner, then left.
    private let corner = CLLocationCoordinate2D(latitude: 0.002, longitude: 0.001)
    private var approach: [CLLocationCoordinate2D] {
        [CLLocationCoordinate2D(latitude: 0, longitude: 0.001),
         CLLocationCoordinate2D(latitude: 0.001, longitude: 0.001),
         corner]
    }
    private var turn: [CLLocationCoordinate2D] {
        [corner,
         CLLocationCoordinate2D(latitude: 0.002, longitude: 0),
         CLLocationCoordinate2D(latitude: 0.002, longitude: -0.001)]
    }

    private func guided(_ geometry: [CLLocationCoordinate2D], car: CLLocationCoordinate2D) -> NavigationSnapshot {
        var snapshot = NavigationSnapshot.idle(location: CLLocation(latitude: car.latitude, longitude: car.longitude))
        snapshot.remainingGeometry = geometry
        snapshot.motionGeometry = geometry
        snapshot.isOnRoute = true
        return snapshot
    }

    /// Approaching the corner, then just past it once the step advances, the
    /// line and its casing stay below labels. Ending guidance removes them.
    func testRouteLineIsDrawnBelowLabelsThroughATurn() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertEqual(NavigationMapController.routeOverlayLevel, .aboveRoads)

        // Ferrostar's remaining steps, joined: the corner appears twice.
        let approaching = CLLocationCoordinate2D(latitude: 0.0017, longitude: 0.001)
        controller.update(guided(approach + turn, car: approaching))
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 2)

        // The step advanced: the remaining route now starts at the corner.
        let pastCorner = CLLocationCoordinate2D(latitude: 0.002, longitude: 0.0009)
        controller.update(guided(turn, car: pastCorner))
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 2)

        controller.update(.idle(location: CLLocation(latitude: pastCorner.latitude, longitude: pastCorner.longitude)))
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 0)
    }

    /// A trip preview's route (CarPlay) goes through the same path.
    func testPreviewRouteIsDrawnBelowLabels() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 480)
        var preview = NavigationSnapshot.idle(location: nil)
        preview.remainingGeometry = approach + turn.dropFirst()
        controller.update(preview)
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 2)
    }

    // MARK: - Near-straight bends

    /// Metres east and north of the corner, near null island.
    private func at(east: Double, north: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: corner.latitude + north / 111_132, longitude: corner.longitude + east / 111_320)
    }

    private func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (Double, Double) {
        ((b.longitude - a.longitude) * 111_320, (b.latitude - a.latitude) * 111_132)
    }

    /// Metres from `point` to the nearest segment of `line`.
    private func distance(_ point: CLLocationCoordinate2D, to line: [CLLocationCoordinate2D]) -> Double {
        zip(line, line.dropFirst()).map { a, b in
            RouteLineShape.distance(from: metres(corner, point), toSegment: metres(corner, a), metres(corner, b))
        }.min() ?? .infinity
    }

    /// A left turn shaped like a Valhalla route: the corner repeated where
    /// two steps meet, then a straight street whose first shape point sits
    /// about a metre off the line. MapKit can drop the segments either side
    /// of such a vertex in the far half of a tilted map, which left the turn
    /// unpainted from the corner to the next shape point.
    private var valhallaTurn: [CLLocationCoordinate2D] {
        [at(east: 0, north: -600), at(east: 0, north: -300), at(east: 0.4, north: -30), corner,
         corner, at(east: -60, north: 1.0), at(east: -110, north: 0), at(east: -190, north: -1.4), at(east: -600, north: -2.6)]
    }

    /// The line handed to MapKit keeps the corner, follows every route point
    /// to within the tolerance (no shortcut across a block), repeats no
    /// point, and has no vertex bent by less than the tolerance.
    func testRouteLineHasNoNearStraightBendsAndStillFollowsTheRoad() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let route = valhallaTurn
        controller.update(guided(route, car: at(east: 0, north: -320)))

        let lines = controller.routeOverlayCoordinates(title: nil)
        XCTAssertEqual(lines.count, 1)
        let line = lines.first ?? []
        let casing = controller.routeOverlayCoordinates(title: "route-casing").first ?? []
        XCTAssertEqual(line.count, casing.count, "the casing is drawn from the same points")
        // MapKit stores map points, so coordinates come back within a hair.
        func gap(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double { hypot(metres(a, b).0, metres(a, b).1) }
        XCTAssertTrue(line.contains { gap($0, corner) < 0.01 }, "the corner is kept")
        XCTAssertLessThan(gap(line.first ?? corner, route[0]), 0.01)
        XCTAssertLessThan(gap(line.last ?? corner, route[route.count - 1]), 0.01)
        for (a, b) in zip(line, line.dropFirst()) {
            XCTAssertGreaterThan(gap(a, b), 0.01, "no repeated point")
        }
        for index in line.indices.dropFirst().dropLast() {
            let bend = RouteLineShape.distance(from: metres(corner, line[index]),
                                               toSegment: metres(corner, line[index - 1]), metres(corner, line[index + 1]))
            XCTAssertGreaterThan(bend, RouteLineShape.tolerance, "vertex \(index) bends the line by only \(bend) m")
        }
        for point in route {
            XCTAssertLessThanOrEqual(distance(point, to: line), RouteLineShape.tolerance + 0.01, "the drawn line stays on the road")
        }
    }

    /// Real corners and curves stay: a quarter circle of 25 m radius keeps
    /// its intermediate points.
    func testRouteLineShapeKeepsCornersAndCurves() {
        let curve = (0...9).map { i -> CLLocationCoordinate2D in
            let angle = Double(i) / 9 * .pi / 2
            return at(east: 25 * cos(angle), north: 25 * sin(angle))
        }
        let shaped = RouteLineShape.drawable([at(east: 0, north: -300)] + [corner] + [at(east: 300, north: 0)])
        XCTAssertEqual(shaped.count, 3)
        XCTAssertGreaterThanOrEqual(RouteLineShape.drawable(curve).count, 4)
        for point in curve { XCTAssertLessThanOrEqual(distance(point, to: RouteLineShape.drawable(curve)), RouteLineShape.tolerance + 0.01) }
    }

    /// The camera stretches drawn over the line get the same shaping.
    func testCameraStretchesAreShapedLikeTheLine() async throws {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        var snapshot = guided(valhallaTurn, car: at(east: 0, north: -320))
        let stretch = Array(valhallaTurn[3...7])
        // A stretch is drawn with its camera's marker, so the camera is on
        // the map, in view.
        let watcher = valhallaTurn[5]
        controller.view.layoutIfNeeded()
        controller.show(region: MKCoordinateRegion(center: watcher, latitudinalMeters: 2_000, longitudinalMeters: 2_000))
        snapshot.cameras = [SurveillanceCamera(osmID: 1, latitude: watcher.latitude, longitude: watcher.longitude,
                                               tags: ["surveillance:type": "ALPR"])]
        snapshot.cameraStretches = RouteCameraStretches(segments: [.init(cameraID: 1, line: stretch)])
        controller.update(snapshot)
        for _ in 0..<40 where controller.routeOverlayCoordinates(title: NavigationMapController.cameraStretchTitle).isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        let drawn = controller.routeOverlayCoordinates(title: NavigationMapController.cameraStretchTitle)
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual(drawn.first?.count, RouteLineShape.drawable(stretch).count)
    }
}
