import CoreLocation
@preconcurrency import FerrostarCoreFFI
import XCTest
@testable import YoureFlocked

/// The car map's arrow points along the direction of travel only when Core
/// Location vouches for it. The idle map (CarPlay's main map and Dashboard
/// with no trip) used every raw course, whatever its stated accuracy or the
/// car's speed, and pointed north until the first one arrived: at the start
/// of a drive, or with GPS weakened (phone in a pocket), the arrow and the
/// heading-up map turned to directions the car wasn't going.
///
/// Synthetic positions a few metres from null island; no real places.
@MainActor
final class NavigationPuckHeadingTests: XCTestCase {

    private var controller: NavigationMapController!
    private var clock = 0.0

    override func setUp() async throws {
        controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        controller.loadViewIfNeeded()
    }

    override func tearDown() async throws {
        controller.stop()
        controller = nil
    }

    /// A raw fix, as Core Location reports it. Negative values are Core
    /// Location's "invalid".
    private func fix(course: Double, courseAccuracy: Double, speed: Double) -> CLLocation {
        clock += 1
        return CLLocation(coordinate: CLLocationCoordinate2D(latitude: clock * 0.0001, longitude: 0),
                          altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                          course: course, courseAccuracy: courseAccuracy,
                          speed: speed, speedAccuracy: speed >= 0 ? 0.5 : -1,
                          timestamp: Date(timeIntervalSince1970: clock))
    }

    /// Feeds the idle snapshot, after the presentation buffer's duplicate
    /// window so every fix counts.
    private func idle(_ location: CLLocation) async throws {
        try await Task.sleep(for: .milliseconds(60))
        controller.update(.idle(location: location))
    }

    private func direction(file: StaticString = #filePath, line: UInt = #line) throws -> (heading: Double, shown: Bool) {
        try XCTUnwrap(controller.puckDirection, file: file, line: line)
    }

    func testAnUncertainCourseDoesNotTurnTheArrow() async throws {
        try await idle(fix(course: 90, courseAccuracy: 5, speed: 12))
        XCTAssertEqual(try direction().heading, 90, accuracy: 0.5)
        // ±120 degrees says nothing about which way the car is going.
        try await idle(fix(course: 200, courseAccuracy: 120, speed: 12))
        XCTAssertEqual(try direction().heading, 90, accuracy: 0.5)
        XCTAssertTrue(try direction().shown)
    }

    func testACourseWhileCreepingDoesNotTurnTheArrow() async throws {
        try await idle(fix(course: 90, courseAccuracy: 5, speed: 12))
        try await idle(fix(course: 270, courseAccuracy: 10, speed: 0.5))
        XCTAssertEqual(try direction().heading, 90, accuracy: 0.5)
    }

    func testAnInvalidCourseKeepsTheLastGoodOne() async throws {
        try await idle(fix(course: 135, courseAccuracy: 8, speed: 9))
        try await idle(fix(course: -1, courseAccuracy: -1, speed: -1))
        XCTAssertEqual(try direction().heading, 135, accuracy: 0.5)
        XCTAssertTrue(try direction().shown)
    }

    /// Before any trustworthy course the puck shows no direction, rather than
    /// pointing north.
    func testNoDirectionUntilATrustworthyCourse() async throws {
        try await idle(fix(course: -1, courseAccuracy: -1, speed: -1))
        XCTAssertFalse(try direction().shown)
        try await idle(fix(course: 45, courseAccuracy: 90, speed: 6))
        XCTAssertFalse(try direction().shown)
        try await idle(fix(course: 45, courseAccuracy: 10, speed: 6))
        XCTAssertTrue(try direction().shown)
        XCTAssertEqual(try direction().heading, 45, accuracy: 0.5)
    }

    func testAGoodCourseTurnsTheArrow() async throws {
        try await idle(fix(course: 10, courseAccuracy: 5, speed: 15))
        try await idle(fix(course: 350, courseAccuracy: 12, speed: 15))
        XCTAssertEqual(try direction().heading, 350, accuracy: 0.5)
    }

    /// On the route the course is the route's bearing at the snapped point
    /// (Ferrostar's `snapToRoute`, which reports no accuracy), right even when
    /// stopped at a light.
    func testTheRouteCourseCountsWhenStoppedOnTheRoute() async throws {
        let snapped = UserLocation(
            coordinates: GeographicCoordinate(lat: 0.0001, lng: 0), horizontalAccuracy: 5,
            courseOverGround: CourseOverGround(degrees: 180, accuracy: nil),
            timestamp: Date(timeIntervalSince1970: 1), speed: Speed(value: 0, accuracy: nil))
        try await Task.sleep(for: .milliseconds(60))
        controller.update(NavigationSnapshot(userLocation: snapped, isOnRoute: true))
        XCTAssertEqual(try direction().heading, 180, accuracy: 0.5)
        XCTAssertTrue(try direction().shown)
    }
}

/// The rule itself, on Ferrostar's location type.
final class PuckHeadingTests: XCTestCase {

    private func location(course: UInt16?, accuracy: UInt16?, speed: Double?) -> UserLocation {
        UserLocation(coordinates: GeographicCoordinate(lat: 0, lng: 0), horizontalAccuracy: 5,
                     courseOverGround: course.map { CourseOverGround(degrees: $0, accuracy: accuracy) },
                     timestamp: Date(timeIntervalSince1970: 0), speed: speed.map { Speed(value: $0, accuracy: nil) })
    }

    func testRawCourseNeedsAccuracyAndSpeed() {
        XCTAssertEqual(PuckHeading.course(of: location(course: 90, accuracy: 30, speed: 2), onRoute: false), 90)
        XCTAssertNil(PuckHeading.course(of: location(course: 90, accuracy: 31, speed: 20), onRoute: false))
        XCTAssertNil(PuckHeading.course(of: location(course: 90, accuracy: 5, speed: 1.9), onRoute: false))
        XCTAssertNil(PuckHeading.course(of: location(course: 90, accuracy: nil, speed: 20), onRoute: false))
        XCTAssertNil(PuckHeading.course(of: location(course: nil, accuracy: nil, speed: 20), onRoute: false))
    }

    /// No speed (Core Location's invalid speed) leaves the accuracy to decide.
    func testRawCourseWithoutASpeed() {
        XCTAssertEqual(PuckHeading.course(of: location(course: 270, accuracy: 10, speed: nil), onRoute: false), 270)
    }

    func testRouteCourseCountsStopped() {
        XCTAssertEqual(PuckHeading.course(of: location(course: 180, accuracy: nil, speed: 0), onRoute: true), 180)
    }

    /// Ferrostar falls back to the raw course when it can't snap one; that
    /// is judged as raw.
    func testARawCourseOnTheRouteIsJudgedAsRaw() {
        XCTAssertNil(PuckHeading.course(of: location(course: 180, accuracy: 90, speed: 10), onRoute: true))
        XCTAssertEqual(PuckHeading.course(of: location(course: 180, accuracy: 10, speed: 10), onRoute: true), 180)
    }
}
