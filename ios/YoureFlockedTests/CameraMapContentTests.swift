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
}
