import CoreLocation
import XCTest
@testable import YoureFlocked

final class NavigationMotionTests: XCTestCase {
    private let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    private let b = CLLocationCoordinate2D(latitude: 0, longitude: 0.001)
    private let c = CLLocationCoordinate2D(latitude: 0.001, longitude: 0.001)

    func testIntervalTracksWallArrivalNotSimulatedTimestamp() throws {
        var motion = NavigationMotion()
        motion.receive(.init(coordinate: a, heading: 0), at: 0, route: [], onRoute: false)
        motion.receive(.init(coordinate: b, heading: 90), at: 1, route: [], onRoute: false)
        XCTAssertEqual(motion.interval, 1)
        let middle = try XCTUnwrap(motion.sample(at: 2))
        XCTAssertEqual(middle.coordinate.longitude, 0.000375, accuracy: 0.00001)
        XCTAssertEqual(middle.heading, 33.75, accuracy: 0.001)
        let before = try XCTUnwrap(motion.sample(at: 1.75))
        motion.receive(.init(coordinate: c, heading: 90), at: 1.75, route: [], onRoute: false)
        XCTAssertEqual(motion.interval, 0.95, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(motion.sample(at: 1.75)).coordinate.longitude,
                       before.coordinate.longitude)
        motion.receive(.init(coordinate: a, heading: 0), at: 20, route: [], onRoute: false)
        XCTAssertEqual(try XCTUnwrap(motion.sample(at: 20)).coordinate.latitude, a.latitude)
    }

    func testInterpolationFollowsCornerRatherThanCuttingAcrossIt() throws {
        var motion = NavigationMotion()
        motion.receive(.init(coordinate: a, heading: 90), at: 0, route: [a, b, c], onRoute: true)
        motion.receive(.init(coordinate: c, heading: 0), at: 1, route: [a, b, c], onRoute: true)
        let middle = try XCTUnwrap(motion.sample(at: 2))
        XCTAssertGreaterThan(middle.coordinate.longitude, 0.0007)
        XCTAssertEqual(middle.coordinate.latitude, b.latitude, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(motion.sample(at: 3)).coordinate.latitude, c.latitude, accuracy: 0.00001)
    }

    func testHeadingTakesShortestArcAcrossNorth() {
        XCTAssertEqual(NavigationMotion.heading(from: 350, to: 10, fraction: 0.5), 0)
        XCTAssertEqual(NavigationMotion.heading(from: 10, to: 350, fraction: 0.5), 0)
        XCTAssertEqual(NavigationMotion.heading(from: 90, to: 180, fraction: 0.5), 135)
    }

    func testOffRouteUsesRawFixesAndDuplicateDeliveryDoesNotChangeInterval() throws {
        var motion = NavigationMotion()
        motion.receive(.init(coordinate: a, heading: 90), at: 0, route: [a, b, c], onRoute: false)
        motion.receive(.init(coordinate: c, heading: 90), at: 1, route: [a, b, c], onRoute: false)
        let middle = try XCTUnwrap(motion.sample(at: 2))
        XCTAssertEqual(middle.coordinate.latitude, 0.000375, accuracy: 0.00001)
        XCTAssertEqual(middle.coordinate.longitude, 0.000375, accuracy: 0.00001)
        motion.receive(.init(coordinate: c, heading: 90), at: 1.01, route: [a, b, c], onRoute: false)
        XCTAssertEqual(motion.interval, 1)
    }

    func testReportedSpeedBrakingIsSmoothedRatherThanJumpingZoom() {
        var zoom = NavigationZoom()
        for time in 0...30 { _ = zoom.update(speed: 31.3, at: Double(time)) }
        let highway = zoom.distance
        _ = zoom.update(speed: 0, at: 31)
        XCTAssertGreaterThan(zoom.distance, highway - 300)
        _ = zoom.update(speed: 0, at: 32)
        XCTAssertGreaterThan(zoom.distance, 700)
        for time in 33...65 { _ = zoom.update(speed: 0, at: Double(time)) }
        XCTAssertLessThan(zoom.distance, 525)
    }

    func testSwitchingToRawOffRouteDoesNotInventAnOnRoadPath() throws {
        var motion = NavigationMotion()
        motion.receive(.init(coordinate: a, heading: 90), at: 0, route: [a, b, c], onRoute: true)
        motion.receive(.init(coordinate: b, heading: 90), at: 1, route: [a, b, c], onRoute: true)
        let raw = CLLocationCoordinate2D(latitude: 0.0005, longitude: 0.0005)
        motion.receive(.init(coordinate: raw, heading: 90), at: 2, route: [a, b, c], onRoute: false)
        XCTAssertEqual(try XCTUnwrap(motion.sample(at: 2)).coordinate.latitude, raw.latitude, accuracy: 0.00001)
    }

    func testCameraDistanceCurveAndSteadyHighway() {
        func speed(_ mph: Double) -> Double { mph * 1609.344 / 3600 }
        XCTAssertEqual(NavigationZoom.distance(for: speed(0)), 450)
        XCTAssertEqual(NavigationZoom.distance(for: speed(35)), 562.5, accuracy: 0.001)
        XCTAssertEqual(NavigationZoom.distance(for: speed(45)), 762.5, accuracy: 0.001)
        XCTAssertEqual(NavigationZoom.distance(for: speed(70)), 1700)
        var zoom = NavigationZoom()
        for time in 0...60 { _ = zoom.update(speed: speed(70), at: Double(time)) }
        XCTAssertEqual(zoom.distance, 1700, accuracy: 75)
        let previous = zoom.distance
        _ = zoom.update(speed: -1, at: 61)
        _ = zoom.update(speed: .nan, at: 62)
        XCTAssertEqual(zoom.distance, previous, accuracy: 75)
    }

    func testSubsecondFixesRemainContinuousAtHandoff() throws {
        var motion = NavigationMotion()
        motion.receive(.init(coordinate: a, heading: 350), at: 0, route: [], onRoute: false)
        for index in 1...8 {
            let now = Double(index) / 4
            let before = try XCTUnwrap(motion.sample(at: now))
            let point = CLLocationCoordinate2D(latitude: 0, longitude: Double(index) * 0.0001)
            motion.receive(.init(coordinate: point, heading: 10), at: now, route: [], onRoute: false)
            let after = try XCTUnwrap(motion.sample(at: now))
            XCTAssertEqual(after.coordinate.longitude, before.coordinate.longitude, accuracy: 1e-9)
            XCTAssertEqual(after.heading, before.heading, accuracy: 0.001)
            XCTAssertEqual(motion.interval, 0.25)
        }
    }

    func testWalkingFixesRespectTenMeterLocationFilter() throws {
        var motion = NavigationMotion()
        motion.receive(.init(coordinate: a, heading: 0), at: 0, route: [], onRoute: false)
        motion.receive(.init(coordinate: b, heading: 0), at: 3, route: [], onRoute: false)
        XCTAssertEqual(motion.interval, 3)
        XCTAssertTrue(motion.isMoving(at: 5.9))
        let nearEnd = try XCTUnwrap(motion.sample(at: 5.9))
        XCTAssertLessThan(nearEnd.coordinate.longitude, b.longitude)
    }

    func testStopGoDoesNotPumpAndRampOpensGradually() {
        var zoom = NavigationZoom()
        for time in 0...30 {
            _ = zoom.update(speed: time % 2 == 0 ? 0 : 8, at: Double(time))
            XCTAssertEqual(zoom.distance, 450)
        }
        var last = zoom.distance
        for time in 31...60 {
            let current = zoom.update(speed: 31.3, at: Double(time))
            XCTAssertGreaterThanOrEqual(current, last)
            XCTAssertLessThan(current - last, 300)
            last = current
        }
        XCTAssertGreaterThan(last, 1500)
    }

    /// The puck never runs past the latest fix: not round a corner when the
    /// next fix is late, and not past a fix that arrives just after a fast
    /// one (the carried-over speed is highest then).
    func testThePuckNeverPassesTheLatestFix() throws {
        var motion = NavigationMotion()
        let route = [a, b, c]
        let nearCorner = CLLocationCoordinate2D(latitude: 0, longitude: 0.0009)
        motion.receive(.init(coordinate: a, heading: 90), at: 0, route: route, onRoute: true)
        motion.receive(.init(coordinate: nearCorner, heading: 90), at: 1, route: route, onRoute: true)
        // Late: nothing more for nine seconds.
        for frame in 0...540 {
            let pose = try XCTUnwrap(motion.sample(at: 1 + Double(frame) / 60))
            XCTAssertLessThanOrEqual(pose.coordinate.longitude, nearCorner.longitude + 1e-12)
            XCTAssertEqual(pose.coordinate.latitude, 0, accuracy: 1e-12)
        }

        var braking = NavigationMotion()
        let start = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let fast = CLLocationCoordinate2D(latitude: 0, longitude: 0.0005)
        let stop = CLLocationCoordinate2D(latitude: 0, longitude: 0.00052)
        braking.receive(.init(coordinate: start, heading: 90), at: 0, route: [], onRoute: false)
        braking.receive(.init(coordinate: fast, heading: 90), at: 1, route: [], onRoute: false)
        braking.receive(.init(coordinate: stop, heading: 90), at: 2, route: [], onRoute: false)
        for frame in 0...300 {
            let pose = try XCTUnwrap(braking.sample(at: 2 + Double(frame) / 60))
            XCTAssertLessThanOrEqual(pose.coordinate.longitude, stop.longitude + 1e-12)
        }
    }

    func testJitteredFixDeliveryDoesNotStopOrSpikeSteadyMotion() throws {
        let arrivals = [0.0, 1.08, 1.95, 3.08, 3.96, 5.09, 5.95, 7.08, 7.96, 9.08, 9.95, 11.08]
        var motion = NavigationMotion()
        var fix = 0
        var positions: [Double] = []
        for frame in 0...690 {
            let now = Double(frame) / 60
            if fix < arrivals.count, now >= arrivals[fix] {
                // Equally spaced source fixes at 31 m/s, delivered early/late.
                let point = CLLocationCoordinate2D(latitude: 0, longitude: Double(fix) * 31 / 111_319.49)
                motion.receive(.init(coordinate: point, heading: 90), at: arrivals[fix], route: [], onRoute: false)
                fix += 1
            }
            let pose = try XCTUnwrap(motion.sample(at: now))
            positions.append(pose.coordinate.longitude * 111_319.49)
        }
        let speeds = zip(positions, positions.dropFirst()).map { ($1 - $0) * 60 }
        for speed in speeds.dropFirst(240) {
            XCTAssertGreaterThan(speed, 15, "delivery jitter must not stop presentation between fixes")
            XCTAssertLessThan(speed, 40, "delivery jitter must not create a catch-up burst")
        }
        for (a, b) in zip(speeds.dropFirst(240), speeds.dropFirst(241)) {
            XCTAssertLessThan(abs(b - a) * 60, 15, "velocity must hand off continuously")
        }
    }
}
