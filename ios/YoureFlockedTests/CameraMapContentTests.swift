import CoreLocation
import MapKit
import XCTest
@testable import YoureFlocked

/// The marker and coverage rules the phone's main map and the CarPlay map
/// share. Positions are synthetic, near null island.
final class CameraMapContentTests: XCTestCase {

    private static func camera(_ id: Int64, _ latitude: Double, _ longitude: Double) -> SurveillanceCamera {
        SurveillanceCamera(osmID: id, latitude: latitude, longitude: longitude, tags: ["surveillance:type": "ALPR"])
    }

    /// 0.1 degrees each way around null island.
    private static let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                                                   span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1))

    func testOnlyCamerasInThePaddedRegionAreDrawn() {
        let inside = Self.camera(1, 0.02, 0.02)
        let inMargin = Self.camera(2, 0.06, 0)     // past the half span 0.05, inside 0.065
        let outside = Self.camera(3, 0.07, 0)
        let content = CameraMapContent.content(cameras: [inside, inMargin, outside], region: Self.region)
        XCTAssertEqual(content.cameras.map(\.id), [inside.id, inMargin.id])
        XCTAssertTrue(content.clusters.isEmpty)
        XCTAssertTrue(CameraMapContent.contains(Self.region, padded: inMargin.coordinate))
        XCTAssertFalse(CameraMapContent.contains(Self.region, padded: outside.coordinate))
    }

    /// Suspected locations follow the cameras' padded region, and past the
    /// limit the ones nearest the centre are kept.
    func testSuspectedLocationsAreCulledToTheRegionAndCapped() {
        func location(_ id: Int, _ latitude: Double, _ longitude: Double) -> SuspectedLocation {
            SuspectedLocation(ticketNo: "T\(id)", latitude: latitude, longitude: longitude, workDoneFor: nil, address: nil)
        }
        let all = [location(1, 0.02, 0), location(2, 0.06, 0), location(3, 0.07, 0), location(4, 0, 0.001)]
        XCTAssertEqual(CameraMapContent.suspected(all, region: Self.region).map(\.id), ["T1", "T2", "T4"])
        XCTAssertEqual(CameraMapContent.suspected(all, region: Self.region, limit: 2).map(\.id), ["T4", "T1"],
                       "nearest the centre first")
        XCTAssertEqual(CameraMapContent.suspectedLimit, 300)
    }

    func testPastTheThresholdTheRegionIsClustered() {
        let many = (0..<20).map { Self.camera(Int64($0), 0.001 * Double($0 % 5), 0.001 * Double($0 / 5)) }
        let individual = CameraMapContent.content(cameras: many, region: Self.region, threshold: 20)
        XCTAssertEqual(individual.cameras.count, 20, "at the threshold, still individual")

        let clustered = CameraMapContent.content(cameras: many, region: Self.region, threshold: 19)
        XCTAssertTrue(clustered.cameras.isEmpty)
        XCTAssertFalse(clustered.clusters.isEmpty)
        XCTAssertEqual(clustered.clusters.map(\.count).reduce(0, +), 20, "every camera is in one cluster")
        XCTAssertLessThanOrEqual(clustered.clusters.count,
                                 Int(CameraMapContent.clusterColumns * CameraMapContent.clusterRows))
        XCTAssertEqual(CameraMapContent.clusterThreshold, 600, "the phone's threshold")
    }

    func testWithNoRegionTheFirstCamerasUpToTheThreshold() {
        let many = (0..<5).map { Self.camera(Int64($0), Double($0), 0) }
        XCTAssertEqual(CameraMapContent.content(cameras: many, region: nil, threshold: 3).cameras.map(\.id), [0, 1, 2])
    }

    func testCoverageFollowsTheSpanBetweenTheFetchRadiusAndTheCap() {
        func radiusKm(_ box: BoundingBox) -> Double { (box.north - box.south) / 2 * 111 }
        let close = MKCoordinateRegion(center: .init(latitude: 0, longitude: 0),
                                       span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))
        XCTAssertEqual(radiusKm(CameraMapContent.coverageArea(for: close, minimumRadiusKm: 5)), 5, accuracy: 0.01,
                       "never less than the store's fetch radius")

        let wide = MKCoordinateRegion(center: .init(latitude: 0, longitude: 0),
                                      span: MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5))
        XCTAssertEqual(radiusKm(CameraMapContent.coverageArea(for: wide, minimumRadiusKm: 5)), 0.5 * 111 * 0.6, accuracy: 0.1)

        let continent = MKCoordinateRegion(center: .init(latitude: 0, longitude: 0),
                                           span: MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 30))
        let capped = CameraMapContent.coverageArea(for: continent, minimumRadiusKm: 5)
        XCTAssertEqual(radiusKm(capped), CameraMapContent.maximumCoverageRadiusKm, accuracy: 0.01)
        XCTAssertLessThanOrEqual(GridCell.covering(capped).count, 4, "at most four whole-degree cells")
    }

    func testMarkersAreRedrawnOnlyOnceTheRegionLeavesWhatWasDrawn() {
        let base = Self.region
        func moved(_ latitude: Double, span: Double = 0.1) -> MKCoordinateRegion {
            MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: latitude, longitude: 0),
                               span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span))
        }
        XCTAssertTrue(CameraMapContent.needsRecull(from: nil, to: base))
        XCTAssertFalse(CameraMapContent.needsRecull(from: base, to: moved(0.005)), "a small move stays inside the margin")
        XCTAssertTrue(CameraMapContent.needsRecull(from: base, to: moved(0.01)), "past half the margin")
        XCTAssertFalse(CameraMapContent.needsRecull(from: base, to: moved(0, span: 0.11)))
        XCTAssertTrue(CameraMapContent.needsRecull(from: base, to: moved(0, span: 0.13)), "zoomed out")
        XCTAssertTrue(CameraMapContent.needsRecull(from: base, to: moved(0, span: 0.08)), "zoomed in")
    }

    /// The car's feed joins the loaded cameras with a route's, once each,
    /// and hands back the same array while neither changes.
    @MainActor func testTheFeedsCameraUnionIsStableAndHasNoDuplicates() {
        var union = CarPlayMapFeed.CameraUnion()
        let loaded = [Self.camera(1, 0, 0), Self.camera(2, 0.01, 0)]
        let route = [Self.camera(2, 0.01, 0), Self.camera(3, 0.5, 0)]
        let first = union.of(loaded, route)
        XCTAssertEqual(first.map(\.id), [1, 2, 3])
        let again = union.of(loaded, route)
        first.withUnsafeBufferPointer { a in
            again.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }
        XCTAssertEqual(union.of(loaded, []).map(\.id), [1, 2])
    }

    // MARK: - The car map's markers

    @MainActor private static func carMap() -> NavigationMapController {
        let map = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        map.loadViewIfNeeded()
        map.view.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        map.view.layoutIfNeeded()
        map.show(region: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0.5, longitude: 0.5),
                                            span: MKCoordinateSpan(latitudeDelta: 2, longitudeDelta: 2)))
        return map
    }

    /// The car map draws the cameras in view, not only those within 5 km of
    /// the car.
    @MainActor func testTheCarMapDrawsCamerasFarFromTheCar() async throws {
        let map = Self.carMap()
        defer { map.stop() }
        let far = [Self.camera(1, 0, 0), Self.camera(2, 0.2, 0), Self.camera(3, 0, 0.3)]   // 22 and 33 km apart
        map.update(NavigationSnapshot.idle(location: CLLocation(latitude: 0, longitude: 0), cameras: far))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(map.shownCameraMarkers.cameras, 3)
        XCTAssertEqual(map.shownCameraMarkers.clusters, 0)
    }

    @MainActor func testTheCarMapClustersPastTheThreshold() async throws {
        let map = Self.carMap()
        defer { map.stop() }
        let many = (0..<(CameraMapContent.clusterThreshold + 50)).map {
            Self.camera(Int64($0), Double($0 % 40) * 0.05, Double($0 / 40) * 0.05)
        }
        map.update(NavigationSnapshot.idle(location: CLLocation(latitude: 0, longitude: 0), cameras: many))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(map.shownCameraMarkers.cameras, 0)
        XCTAssertGreaterThan(map.shownCameraMarkers.clusters, 0)
        XCTAssertLessThanOrEqual(map.shownCameraMarkers.clusters,
                                 Int(CameraMapContent.clusterColumns * CameraMapContent.clusterRows))
    }

    /// The phone's driving map draws every camera in view too: it no
    /// longer keeps a 5 km-from-the-car rule, under which cameras further
    /// along the route were missing until they popped in.
    @MainActor func testThePhonesDrivingMapDrawsCamerasFarFromTheCar() async throws {
        let map = NavigationMapController()
        map.loadViewIfNeeded()
        defer { map.stop() }
        map.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        map.view.layoutIfNeeded()
        map.show(region: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0.1, longitude: 0.1),
                                            span: MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5)))
        map.update(NavigationSnapshot.idle(location: CLLocation(latitude: 0, longitude: 0),
                                           cameras: [Self.camera(1, 0.01, 0), Self.camera(2, 0.2, 0), Self.camera(3, 5, 5)]))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(map.shownCameraMarkers.cameras, 2, "22 km from the car and in view; not the one far out of view")
    }
}
