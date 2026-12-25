import MapKit
import XCTest
@testable import YoureFlocked

/// The parts of the route a camera can see are drawn over the route line,
/// at its level, on top of it, as sub-polylines of the route; they follow
/// the route when it is replaced, change on their own when a camera is
/// passed, and are drawn only while their camera's marker is. Synthetic
/// geometry on null island.
@MainActor
final class NavigationMapCameraStretchTests: XCTestCase {

    private static func point(east: Double, north: Double = 0) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: north / 111_320, longitude: east / 111_320)
    }

    private static func camera(_ id: Int64, east: Double) -> SurveillanceCamera {
        SurveillanceCamera(osmID: id, latitude: 10 / 111_320, longitude: east / 111_320, tags: ["surveillance:type": "ALPR"])
    }

    private let route = stride(from: 0.0, through: 2_000, by: 100).map { point(east: $0) }
    private let near = camera(1, east: 300)
    private let further = camera(2, east: 950)

    private func stretches(_ ranges: [(Int64, Double, Double)]) -> RouteCameraStretches {
        RouteCameraStretches.make(geometry: RouteGeometry(route),
                                  stretches: ranges.map { (id: $0.0, stretches: [.init(start: $0.1, end: $0.2)]) })
    }

    private var twoStretches: RouteCameraStretches { stretches([(1, 250, 350), (2, 920, 980)]) }

    private func snapshot(_ geometry: [CLLocationCoordinate2D], stretches: RouteCameraStretches?,
                          cameras: [SurveillanceCamera]? = nil) -> NavigationSnapshot {
        var snapshot = NavigationSnapshot.idle(location: CLLocation(latitude: 0, longitude: 0), cameras: cameras ?? [near, further])
        snapshot.remainingGeometry = geometry
        snapshot.cameraStretches = stretches
        return snapshot
    }

    /// A map in a window showing the whole route, so every route camera is
    /// in view and MapKit reports region changes.
    private func controller() throws -> (NavigationMapController, UIWindow) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 480)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        controller.show(region: MKCoordinateRegion(center: Self.point(east: 1_000),
                                                   span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)))
        return (controller, window)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func stretchCount(_ map: NavigationMapController) -> Int {
        map.routeOverlays.filter { $0.title == NavigationMapController.cameraStretchTitle }.count
    }

    func testStretchesDrawOnTopOfTheLineAtItsLevel() async throws {
        let (map, window) = try controller()
        defer { map.stop(); window.isHidden = true; window.rootViewController = nil }
        map.update(snapshot(route, stretches: twoStretches))
        try await waitFor { stretchCount(map) == 2 }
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
    func testAPassedCameraReplacesOnlyTheStretches() async throws {
        let (map, window) = try controller()
        defer { map.stop(); window.isHidden = true; window.rootViewController = nil }
        map.update(snapshot(route, stretches: twoStretches))
        try await waitFor { stretchCount(map) == 2 }
        let line = map.routeOverlays.prefix(2).map(\.id)

        let fewer = stretches([(2, 920, 980)])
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
    func testStretchesFollowANewRouteLineAndGoWithIt() async throws {
        let (map, window) = try controller()
        defer { map.stop(); window.isHidden = true; window.rootViewController = nil }
        map.update(snapshot(route, stretches: twoStretches))
        try await waitFor { stretchCount(map) == 2 }
        map.update(snapshot(Array(route.dropFirst(2)), stretches: twoStretches))
        XCTAssertEqual(map.routeOverlays.map(\.title), ["route-casing", nil, NavigationMapController.cameraStretchTitle,
                                                       NavigationMapController.cameraStretchTitle])
        map.update(snapshot([], stretches: twoStretches))
        XCTAssertEqual(map.routeOverlayCounts.aboveRoads, 0, "no line, nothing to draw on")
    }

    /// The owner's report: an orange dash with no camera near it. A stretch
    /// is drawn only while its camera has a marker on the map: not for a
    /// camera the map wasn't given, and not while its marker is culled; it
    /// appears with the marker.
    func testAStretchIsDrawnOnlyWithItsCamerasMarker() async throws {
        let (map, window) = try controller()
        defer { map.stop(); window.isHidden = true; window.rootViewController = nil }
        // Camera 2's stretch, but the map draws only camera 1.
        map.update(snapshot(route, stretches: twoStretches, cameras: [near]))
        try await waitFor { map.shownCameraMarkers.cameras == 1 }
        XCTAssertEqual(stretchCount(map), 1, "no stretch without its camera")

        // Camera 2 joins the map: its marker and its stretch appear.
        map.update(snapshot(route, stretches: twoStretches, cameras: [near, further]))
        try await waitFor { stretchCount(map) == 2 }
        XCTAssertEqual(map.shownCameraMarkers.cameras, 2)
        XCTAssertEqual(stretchCount(map), 2)

        // Panned far away: both markers culled, both stretches go.
        var away = map.shownRegion
        away.center.latitude += 0.2
        map.show(region: away)
        try await waitFor { map.shownCameraMarkers.cameras == 0 }
        try await waitFor { stretchCount(map) == 0 }
        XCTAssertEqual(stretchCount(map), 0)
    }

    func testTheWarningColourDiffersInLightAndDark() {
        let light = NavigationMapController.cameraStretchColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let dark = NavigationMapController.cameraStretchColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        XCTAssertNotEqual(light, dark)
        XCTAssertNotEqual(light, UIColor(NavigationPalette.accent))
    }
}

/// The phone's driving map: every camera in view gets its marker, however
/// far from the car, and its stretch with it; the cameras it draws are the
/// loaded ones plus the route's (`DrivingMapCameras`).
@MainActor
final class PhoneDrivingMapStretchTests: XCTestCase {

    private static func camera(_ id: Int64, east: Double) -> SurveillanceCamera {
        SurveillanceCamera(osmID: id, latitude: 10 / 111_320, longitude: east / 111_320, tags: ["surveillance:type": "ALPR"])
    }

    func testAFarCameraInViewHasItsMarkerAndItsStretch() async throws {
        let route = stride(from: 0.0, through: 9_000, by: 500).map {
            CLLocationCoordinate2D(latitude: 0, longitude: $0 / 111_320)
        }
        let close = Self.camera(1, east: 300), far = Self.camera(2, east: 8_000)
        let stretches = RouteCameraStretches.make(geometry: RouteGeometry(route), stretches: [
            (id: 1, stretches: [.init(start: 270, end: 330)]), (id: 2, stretches: [.init(start: 7_970, end: 8_030)]),
        ])
        let map = NavigationMapController()
        defer { map.stop() }
        map.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        map.view.layoutIfNeeded()
        // Panned along the route, far from the car.
        map.show(region: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0, longitude: 8_000 / 111_320),
                                            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)))
        var snapshot = NavigationSnapshot.idle(location: CLLocation(latitude: 0, longitude: 0), cameras: [close, far])
        snapshot.remainingGeometry = route
        snapshot.cameraStretches = stretches
        map.update(snapshot)
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while map.shownCameraMarkers.cameras == 0, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(map.shownCameraMarkers.cameras, 1, "the far camera, in view; the one by the car is out of view")
        let drawn = map.routeOverlayCoordinates(title: NavigationMapController.cameraStretchTitle)
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual((drawn.first?.first?.longitude ?? 0) * 111_320, 7_970, accuracy: 1, "the far camera's stretch")
    }

    private final class Loaded {
        var cameras: [SurveillanceCamera] = []
        var covered = 0
    }

    /// The loaded cameras and the route's, once each; the same array while
    /// neither changes; the visible region is loaded through the source.
    func testTheDrivingScreenDrawsLoadedAndRouteCameras() async {
        let store = CameraStore()
        let loaded = Loaded()
        loaded.cameras = [Self.camera(1, east: 0), Self.camera(2, east: 100)]
        let asked = XCTestExpectation(description: "visible region loaded")
        let cameras = DrivingMapCameras { _ in
            CarPlayIdleCameras(source: { loaded.cameras }, filter: { .all }, coverArea: { _ in
                loaded.covered += 1
                asked.fulfill()
                return true
            })
        }
        let route = [Self.camera(2, east: 100), Self.camera(3, east: 9_000)]
        let first = cameras.cameras(store: store, route: route, location: nil)
        XCTAssertEqual(first.map(\.id), [1, 2, 3])
        let again = cameras.cameras(store: store, route: route, location: nil)
        first.withUnsafeBufferPointer { a in again.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) } }
        loaded.cameras.append(Self.camera(4, east: 200))
        XCTAssertEqual(cameras.cameras(store: store, route: route, location: nil).map(\.id), [1, 2, 4, 3], "a fetch shows")

        cameras.visibleRegionChanged(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                                                        span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)))
        await fulfillment(of: [asked], timeout: 5)
        XCTAssertEqual(loaded.covered, 1)
        cameras.stop()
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
        let stretches = RouteCameraStretches.make(geometry: RouteGeometry(route), stretches: [(id: 1, stretches: [.init(start: 100, end: 200)])])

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
