import CoreLocation
import MapKit
import XCTest
@testable import YoureFlocked

/// The puck drawn by the running display link, in a window, points the way
/// the car is going on screen: up on a heading-up map, along the course on a
/// north-up map, and along the course against a map the driver has turned.
/// The rotation is the course less MapKit's own camera heading, read back
/// after the camera is set, so a heading MapKit adjusted would show here.
///
/// Synthetic positions a few metres from null island; no real places.
@MainActor
final class NavigationPuckRotationTests: XCTestCase {

    private var controller: NavigationMapController!
    private var window: UIWindow!
    private var clock = 0.0

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
    }

    override func tearDown() async throws {
        controller.stop()
        window.isHidden = true
        window.rootViewController = nil
        controller = nil
        window = nil
    }

    /// Drives along `course` for a few fixes, then waits for the motion and
    /// camera to settle.
    private func drive(course: Double) async throws {
        for _ in 0..<3 {
            clock += 1
            let radians = course * .pi / 180
            let fix = CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: clock * 0.0001 * cos(radians), longitude: clock * 0.0001 * sin(radians)),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: course, courseAccuracy: 5,
                speed: 12, speedAccuracy: 0.5, timestamp: Date(timeIntervalSince1970: clock))
            controller.update(.idle(location: fix))
            try await Task.sleep(for: .milliseconds(300))
        }
        try await Task.sleep(for: .seconds(2.5))
    }

    private func assertAngle(_ angle: Double, _ expected: Double, file: StaticString = #filePath, line: UInt = #line) {
        var delta = abs(angle - expected).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta = 360 - delta }
        XCTAssertLessThan(delta, 1, "puck drawn at \(angle), should be \(expected)", file: file, line: line)
    }

    func testHeadingUpTurnsTheMapAndKeepsThePuckPointingUp() async throws {
        try await drive(course: 300)
        XCTAssertTrue(controller.isDisplayLinkRunning)
        assertAngle(controller.shownCamera.heading, 300)
        assertAngle(controller.puckScreenAngle, 0)
    }

    func testNorthUpTurnsThePuck() async throws {
        controller.orientation = .northUp
        try await drive(course: 135)
        assertAngle(controller.shownCamera.heading, 0)
        assertAngle(controller.puckScreenAngle, 135)
    }

    /// After the driver turns the map, the puck still points along the course
    /// on screen.
    func testATurnedMapStillShowsTheCourse() async throws {
        try await drive(course: 90)
        controller.beginRotation()
        controller.rotate(by: 40 * .pi / 180)
        controller.endGesture()
        try await drive(course: 90)
        XCTAssertFalse(controller.isFollowing)
        assertAngle(controller.puckScreenAngle, 90 - controller.shownCamera.heading)
    }
}
