import CoreLocation
import XCTest
@testable import YoureFlocked

/// Which candidate routes are offered side by side. Geometry is synthetic, in
/// metres from null island.
final class RouteChoicesTests: XCTestCase {

    private static func point(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: north / 110_540, longitude: east / 111_320)
    }

    private static let origin = point(0, 0)
    /// 2 km east.
    private static let straight = [point(0, 0), point(1000, 0), point(2000, 0)]
    /// The same road drawn with different points and 10 m to one side.
    private static let sameRoad = [point(0, 10), point(400, 10), point(1300, 10), point(2000, 10)]
    /// The same road with a 60 m jog for 100 m: more than 90% shared both ways.
    private static let jog = [point(0, 0), point(900, 0), point(900, 60), point(1000, 60), point(1000, 0), point(2000, 0)]
    /// A parallel road 300 m north.
    private static let parallel = [point(0, 0), point(0, 300), point(2000, 300), point(2000, 0)]
    /// The first quarter of `straight`.
    private static let quarter = [point(0, 0), point(500, 0)]

    private static func footprint(_ path: [CLLocationCoordinate2D]) -> RouteChoices.Footprint {
        RouteChoices.footprint(path, origin: origin)
    }

    // MARK: - Same route

    func testTheSameRoadDrawnDifferentlyIsTheSameRoute() {
        XCTAssertTrue(RouteChoices.isSameRoute(Self.footprint(Self.straight), Self.footprint(Self.straight)))
        XCTAssertTrue(RouteChoices.isSameRoute(Self.footprint(Self.straight), Self.footprint(Self.sameRoad)))
        XCTAssertTrue(RouteChoices.isSameRoute(Self.footprint(Self.straight), Self.footprint(Self.jog)),
                      "a one-block jog is not a different route")
    }

    func testADifferentRoadOrAPartOfTheRouteIsNotTheSameRoute() {
        XCTAssertFalse(RouteChoices.isSameRoute(Self.footprint(Self.straight), Self.footprint(Self.parallel)))
        let part = Self.footprint(Self.quarter), whole = Self.footprint(Self.straight)
        XCTAssertEqual(RouteChoices.overlap(part, on: whole), 1, accuracy: 0.001)
        XCTAssertLessThan(RouteChoices.overlap(whole, on: part), 0.5)
        XCTAssertFalse(RouteChoices.isSameRoute(part, whole), "a short route inside a long one is a different trip")
    }

    func testAFootprintSamplesLongSegmentsWithoutGaps() {
        let footprint = Self.footprint([Self.point(0, 0), Self.point(1000, 0)])
        // 1000 m at 25 m cells: 40 or 41 cells, every one visited.
        XCTAssertGreaterThanOrEqual(footprint.cells.count, 40)
        XCTAssertLessThanOrEqual(footprint.cells.count, 42)
        XCTAssertTrue(Self.footprint([]).samples.isEmpty)
    }

    // MARK: - Distinct

    func testDistinctKeepsTheFirstOfEachRoadInOrder() {
        let items = [("a", Self.straight), ("a-again", Self.sameRoad), ("b", Self.parallel), ("a-jog", Self.jog)]
        XCTAssertEqual(RouteChoices.distinct(items, limit: 5) { $0.1 }.map(\.0), ["a", "b"])
        XCTAssertEqual(RouteChoices.distinct(items, limit: 1) { $0.1 }.map(\.0), ["a"])
        XCTAssertEqual(RouteChoices.distinct(items, limit: 0) { $0.1 }.map(\.0), [])
        XCTAssertEqual(RouteChoices.distinct([(String, [CLLocationCoordinate2D])](), limit: 3) { $0.1 }.count, 0)
    }

    // MARK: - Select

    private static func score(_ cameras: Int, _ seconds: Double) -> RouteChoices.Score {
        RouteChoices.Score(cameras: cameras, seconds: seconds)
    }

    func testThePlannersPickAlwaysComesFirst() {
        XCTAssertEqual(RouteChoices.select([Self.score(5, 900)]), [0])
        XCTAssertEqual(RouteChoices.select([]), [])
        // Even when an alternative is better on both counts after recounting.
        XCTAssertEqual(RouteChoices.select([Self.score(3, 900), Self.score(1, 600)]), [0, 1])
    }

    func testOnlyRoutesThatOfferSomethingAreShown() {
        let scores = [
            Self.score(0, 900),  // planner's pick: no cameras
            Self.score(0, 950),  // slower, no fewer cameras: no choice
            Self.score(2, 870),  // 30 s faster for two cameras: not worth showing
            Self.score(2, 600),  // five minutes faster for two cameras
        ]
        XCTAssertEqual(RouteChoices.select(scores), [0, 3])
    }

    func testTheFastestIsConsideredFirstThenFewestCameras() {
        let scores = [
            Self.score(1, 1200),
            Self.score(4, 700),   // fastest
            Self.score(3, 1000),  // considered after the next, having more cameras
            Self.score(2, 1100),  // fewer cameras than the fastest, faster than the pick
        ]
        XCTAssertEqual(RouteChoices.select(scores, limit: 3), [0, 1, 3])
        XCTAssertEqual(RouteChoices.select(scores, limit: 2), [0, 1], "the fastest wins the one slot left")
        XCTAssertEqual(RouteChoices.select(scores, limit: 4), [0, 1, 3, 2], "100 s faster than the third")
        // A route no better than one already shown stays out.
        XCTAssertEqual(RouteChoices.select([Self.score(1, 1200), Self.score(4, 700), Self.score(4, 690)], limit: 3), [0, 2])
        XCTAssertEqual(RouteChoices.select(scores, limit: 0), [])
    }

    func testCarPlaysLimitIsThree() {
        XCTAssertEqual(RouteChoices.previewLimit, 3)
        // Each faster route has one more camera: every one is a real choice.
        let many = (0..<10).map { Self.score($0, 2000 - Double($0) * 120) }
        XCTAssertEqual(RouteChoices.select(many).count, 3)
    }
}
