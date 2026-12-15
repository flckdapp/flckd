import XCTest
@preconcurrency import FerrostarCoreFFI
@testable import YoureFlocked

/// Synthetic positions near null island; no real places.
final class PuckPositionTests: XCTestCase {
    private let metersPerDegree = 111_320.0

    private func fix(north: Double, east: Double, course: UInt16?, speed: Double?, accuracy: Double = 5) -> UserLocation {
        UserLocation(
            coordinates: GeographicCoordinate(lat: north / metersPerDegree, lng: east / metersPerDegree),
            horizontalAccuracy: accuracy,
            courseOverGround: course.map { CourseOverGround(degrees: $0, accuracy: 10) },
            timestamp: Date(timeIntervalSince1970: 0),
            speed: speed.map { Speed(value: $0, accuracy: nil) }
        )
    }

    /// The route turns right (east) at the junction; the car carries straight
    /// on (north). The snapped fix is still near the junction, heading east.
    func testGoingStraightThroughARouteTurnShowsTheRawFix() {
        let raw = fix(north: 20, east: 0, course: 0, speed: 8)
        let snapped = fix(north: 0, east: 4, course: 90, speed: 8)
        let choice = PuckPosition.choose(raw: raw, snapped: snapped, deviated: false)
        XCTAssertEqual(choice.location.coordinates.lat, raw.coordinates.lat)
        XCTAssertFalse(choice.followsRoute)
    }

    func testCourseDisagreementCountsOnceThePositionsSeparate() {
        let raw = fix(north: 10, east: 0, course: 0, speed: 8)
        let snapped = fix(north: 0, east: 3, course: 90, speed: 8)
        XCTAssertFalse(PuckPosition.choose(raw: raw, snapped: snapped, deviated: false).followsRoute)
    }

    func testOnRouteDrivingStaysSnapped() {
        let raw = fix(north: 100, east: 3, course: 2, speed: 15)
        let snapped = fix(north: 100, east: 0, course: 0, speed: 15)
        let choice = PuckPosition.choose(raw: raw, snapped: snapped, deviated: false)
        XCTAssertEqual(choice.location.coordinates.lng, snapped.coordinates.lng)
        XCTAssertTrue(choice.followsRoute)
    }

    func testStoppedAtALightStaysSnappedEvenWithGPSDrift() {
        let raw = fix(north: 0, east: 25, course: 180, speed: 0)
        let snapped = fix(north: 0, east: 0, course: 0, speed: 0)
        XCTAssertTrue(PuckPosition.choose(raw: raw, snapped: snapped, deviated: false).followsRoute)
    }

    func testPoorAccuracyCannotOverruleTheSnap() {
        let raw = fix(north: 40, east: 0, course: 0, speed: 10, accuracy: 45)
        let snapped = fix(north: 0, east: 0, course: 90, speed: 10)
        XCTAssertTrue(PuckPosition.choose(raw: raw, snapped: snapped, deviated: false).followsRoute)
    }

    func testFerrostarDeviationAlwaysUsesTheRawFix() {
        let raw = fix(north: 0, east: 0, course: 0, speed: 0)
        let snapped = fix(north: 0, east: 0, course: 0, speed: 0)
        XCTAssertFalse(PuckPosition.choose(raw: raw, snapped: snapped, deviated: true).followsRoute)
    }

    /// Fixes either side of the 15 m limit, as GPS noise gives on a road
    /// beside the route line, used to swap the puck between the snapped
    /// point and the raw fix on every fix. The map moves straight to the new
    /// position on each swap, so the puck hopped about 15 m back and forth.
    func testNoiseAroundTheLimitDoesNotSwapThePuckEveryFix() {
        var tracker = PuckPosition.Tracker()
        let snapped = fix(north: 100, east: 0, course: 0, speed: 12)
        let choices = [16.0, 14, 16, 14, 13].map { east in
            tracker.choose(raw: fix(north: 100, east: east, course: 0, speed: 12), snapped: snapped, deviated: false).followsRoute
        }
        XCTAssertEqual(choices, [false, false, false, false, false])
    }

    func testThePuckReturnsToTheRouteOnceTheFixIsBackOnIt() {
        var tracker = PuckPosition.Tracker()
        let snapped = fix(north: 100, east: 0, course: 0, speed: 12)
        func follows(_ east: Double) -> Bool {
            tracker.choose(raw: fix(north: 100, east: east, course: 0, speed: 12), snapped: snapped, deviated: false).followsRoute
        }
        XCTAssertFalse(follows(16))
        XCTAssertTrue(follows(9))
        // Back on the route, the usual limit applies again.
        XCTAssertTrue(follows(14))
    }

    func testAfterADeviationACloseFixReturnsToTheRoute() {
        var tracker = PuckPosition.Tracker()
        let snapped = fix(north: 100, east: 0, course: 0, speed: 12)
        XCTAssertFalse(tracker.choose(raw: fix(north: 100, east: 60, course: 0, speed: 12), snapped: snapped, deviated: true).followsRoute)
        XCTAssertTrue(tracker.choose(raw: fix(north: 100, east: 3, course: 0, speed: 12), snapped: snapped, deviated: false).followsRoute)
    }

    /// Stopped, drift still never overrules the snap (as without a tracker).
    func testStoppingNearTheRouteStillSnaps() {
        var tracker = PuckPosition.Tracker()
        let snapped = fix(north: 100, east: 0, course: 0, speed: 12)
        XCTAssertFalse(tracker.choose(raw: fix(north: 100, east: 16, course: 0, speed: 12), snapped: snapped, deviated: false).followsRoute)
        XCTAssertTrue(tracker.choose(raw: fix(north: 100, east: 14, course: 0, speed: 0), snapped: snapped, deviated: false).followsRoute)
    }

    func testAngleWrapsAroundNorth() {
        XCTAssertEqual(PuckPosition.angle(350, 10), 20)
        XCTAssertEqual(PuckPosition.angle(0, 180), 180)
    }
}
