import CoreGraphics
import CoreLocation
import UIKit
import XCTest
@testable import YoureFlocked

final class NavigationCameraControlsTests: XCTestCase {


    func testAnArrowStepIsHalfTheSmallerVisibleSide() {
        XCTAssertEqual(NavigationCameraControls.arrowStepPoints(visibleSize: CGSize(width: 336, height: 255)), 127.5)
        XCTAssertEqual(NavigationCameraControls.arrowStepPoints(visibleSize: CGSize(width: 300, height: 400)), 150)
        XCTAssertEqual(NavigationCameraControls.arrowStepPoints(visibleSize: .zero), 0)
    }

    /// Up is the way the camera faces; right a quarter turn clockwise.
    func testArrowsMoveAlongTheCamerasHeading() {
        XCTAssertEqual(NavigationCameraControls.arrowBearing(.up, heading: 30), 30)
        XCTAssertEqual(NavigationCameraControls.arrowBearing(.right, heading: 30), 120)
        XCTAssertEqual(NavigationCameraControls.arrowBearing(.down, heading: 30), 210)
        XCTAssertEqual(NavigationCameraControls.arrowBearing(.left, heading: 30), 300)
        XCTAssertEqual(NavigationCameraControls.arrowBearing(.left, heading: 300), 210)
        XCTAssertEqual(NavigationCameraControls.arrowBearing(.up, heading: -10), 350)
        // Facing north, right moves east.
        let start = CLLocationCoordinate2D(latitude: 0.004, longitude: 0.003)
        let east = NavigationCameraControls.moved(start, meters: 100, bearing: NavigationCameraControls.arrowBearing(.right, heading: 0))
        XCTAssertEqual(east.latitude, start.latitude, accuracy: 1e-12)
        XCTAssertGreaterThan(east.longitude, start.longitude)
    }

    /// The owner's report: arrows that didn't come back. Equal steps along
    /// opposite bearings must, at any heading.
    func testOpposingArrowStepsReturnExactlyToTheStart() {
        let start = CLLocationCoordinate2D(latitude: 0.004, longitude: 0.003)
        let pairs: [(NavigationPanDirection, NavigationPanDirection)] = [(.left, .right), (.up, .down), (.right, .left), (.down, .up)]
        for heading in [0.0, 37, 90, 211, 359] {
            for (there, back) in pairs {
                var here = start
                for direction in [there, there, there, back, back, back] {
                    here = NavigationCameraControls.moved(here, meters: 180,
                                                          bearing: NavigationCameraControls.arrowBearing(direction, heading: heading))
                }
                XCTAssertEqual(here.latitude, start.latitude, accuracy: 1e-12, "\(there) heading \(heading)")
                XCTAssertEqual(here.longitude, start.longitude, accuracy: 1e-12, "\(there) heading \(heading)")
            }
        }
    }

    /// A drag step moves the centre by the difference between the ground
    /// under the middle and under the middle minus the finger's movement.
    func testADragStepShiftsTheCentreByTheGroundDifference() {
        let center = CLLocationCoordinate2D(latitude: 0.004, longitude: 0.003)
        let from = CLLocationCoordinate2D(latitude: 0.0041, longitude: 0.0031)
        let to = CLLocationCoordinate2D(latitude: 0.0042, longitude: 0.0029)
        let moved = NavigationCameraControls.dragged(center, from: from, to: to)
        XCTAssertEqual(moved.latitude, 0.0041, accuracy: 1e-12)
        XCTAssertEqual(moved.longitude, 0.0028, accuracy: 1e-12)
        XCTAssertEqual(NavigationCameraControls.dragged(center, from: from, to: from).latitude, center.latitude)
    }

    func testGroundScaleFollowsDistanceOverViewHeight() {
        XCTAssertEqual(NavigationCameraControls.metersPerPoint(distance: 450, viewHeight: 240), 1.0118, accuracy: 0.001)
        XCTAssertEqual(NavigationCameraControls.metersPerPoint(distance: 450, viewHeight: 800), 0.3035, accuracy: 0.001)
        XCTAssertEqual(NavigationCameraControls.metersPerPoint(distance: .nan, viewHeight: 240), 1)
    }

    /// Metres on a sphere: within one percent of the ellipsoid, which is
    /// plenty for a map step; what matters is that steps reverse exactly.
    func testMovesAreInMetres() {
        let start = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let moved = NavigationCameraControls.moved(start, by: (north: 100, east: 100))
        XCTAssertEqual(NavigationMotion.distance(start, CLLocationCoordinate2D(latitude: moved.latitude, longitude: 0)), 100, accuracy: 1)
        XCTAssertEqual(NavigationMotion.distance(start, CLLocationCoordinate2D(latitude: 0, longitude: moved.longitude)), 100, accuracy: 1)
    }

    func testGesturesTurnAndTiltWithinLimits() {
        // Fingers turning clockwise a quarter turn turn the camera back 90.
        XCTAssertEqual(NavigationCameraControls.rotatedHeading(30, byRadians: .pi / 2), 300, accuracy: 1e-9)
        XCTAssertEqual(NavigationCameraControls.rotatedHeading(350, byRadians: -.pi / 9), 10, accuracy: 1e-9)
        XCTAssertEqual(NavigationCameraControls.pitched(45, fingersMovedUpBy: 20), 51, accuracy: 1e-9)
        XCTAssertEqual(NavigationCameraControls.pitched(45, fingersMovedUpBy: 500), NavigationCameraControls.maximumPitch)
        XCTAssertEqual(NavigationCameraControls.pitched(45, fingersMovedUpBy: -500), 0)
        XCTAssertEqual(NavigationCameraControls.clampedDistance(10), NavigationCameraControls.minimumDistance)
        XCTAssertEqual(NavigationCameraControls.clampedDistance(.nan), NavigationCameraControls.minimumDistance)
        XCTAssertEqual(NavigationCameraControls.clampedDistance(900), 900)
    }

    func testZoomHalvesAndDoublesWithinLimits() {
        XCTAssertEqual(NavigationCameraControls.zoomedDistance(800, zoomingIn: true), 400)
        XCTAssertEqual(NavigationCameraControls.zoomedDistance(800, zoomingIn: false), 1600)
        XCTAssertEqual(NavigationCameraControls.zoomedDistance(200, zoomingIn: true), NavigationCameraControls.minimumDistance)
        XCTAssertEqual(NavigationCameraControls.zoomedDistance(150_000, zoomingIn: false), NavigationCameraControls.maximumDistance)
        XCTAssertTrue(NavigationCameraControls.zoomedDistance(.nan, zoomingIn: true).isNaN)
        XCTAssertEqual(NavigationCameraControls.zoomedDistance(0, zoomingIn: false), 0)
    }

    func testThe450MetreFollowCameraCanAlwaysZoomInOnce() {
        XCTAssertLessThan(NavigationCameraControls.zoomedDistance(450, zoomingIn: true), 450)
    }

    func testTheFocusIsTheMiddleOfWhatTheMarginsLeave() {
        let bounds = CGRect(x: 0, y: 0, width: 425, height: 255)
        XCTAssertEqual(NavigationCameraControls.focus(in: bounds, margins: .zero), CGPoint(x: 212.5, y: 127.5))
        // CarPlay at Standard: dock 49 on the left, buttons 40 on the right.
        XCTAssertEqual(NavigationCameraControls.focus(in: bounds, margins: UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 40)),
                       CGPoint(x: 217, y: 127.5))
        // MapKit measured on iOS 27.2: a 60-point left margin draws the centre 30 right.
        XCTAssertEqual(NavigationCameraControls.focus(in: bounds, margins: UIEdgeInsets(top: 40, left: 60, bottom: 0, right: 0)),
                       CGPoint(x: 242.5, y: 147.5))
    }

    func testTheFocusIgnoresNegativeAndImpossibleMargins() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertEqual(NavigationCameraControls.focus(in: bounds, margins: UIEdgeInsets(top: -20, left: -5, bottom: .nan, right: .infinity)),
                       CGPoint(x: 200, y: 400))
        XCTAssertEqual(NavigationCameraControls.focus(in: bounds, margins: UIEdgeInsets(top: 500, left: 300, bottom: 500, right: 300)),
                       CGPoint(x: 200, y: 400))
    }
}

@MainActor
final class NavigationMapControllerTests: XCTestCase {

    func testMapButtonsLeaveFollowModeAndRecenterResumesIt() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        controller.view.layoutIfNeeded()
        var reported: [Bool] = []
        controller.onFollowingChange = { reported.append($0) }

        XCTAssertTrue(controller.isFollowing)
        controller.zoomIn()
        XCTAssertFalse(controller.isFollowing)
        controller.zoomOut()
        controller.pan(.left)
        XCTAssertFalse(controller.isFollowing)
        controller.recenter()
        XCTAssertTrue(controller.isFollowing)
        controller.pan(.up)
        XCTAssertFalse(controller.isFollowing)
        controller.recenter()
        controller.stopFollowing()
        XCTAssertFalse(controller.isFollowing)

        // One report per change, none for presses that change nothing.
        XCTAssertEqual(reported, [false, true, false, true, false])
    }

    /// The display link is made when the map enters a window and paused with
    /// that window's scene, not the app.
    func testDisplayLinkFollowsTheHostingWindowAndItsScene() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController()
        defer { controller.stop() }
        XCTAssertFalse(controller.isDisplayLinkRunning)

        // A small window: this only needs the view to enter a window, and a
        // full-screen map makes the CI runner's paravirtual GPU render a whole
        // screen of tiles while the test holds the main thread.
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 120, height: 120)
        defer { window.rootViewController = nil; window.isHidden = true }
        window.rootViewController = controller
        window.isHidden = false
        XCTAssertEqual(controller.isDisplayLinkRunning, scene.activationState != .background)

        window.rootViewController = nil
        window.isHidden = true
        XCTAssertNil(controller.view.window)
        XCTAssertFalse(controller.isDisplayLinkRunning)

        controller.stop()
        XCTAssertFalse(controller.isDisplayLinkRunning)
    }

    /// CarPlay keeps one map across trips, so ending guidance must take the
    /// destination pin away. The phone makes a new map per trip.
    func testIdleSnapshotRemovesTheDestinationPin() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let here = CLLocation(latitude: 0.001, longitude: 0.001)
        var guided = NavigationSnapshot.idle(location: here)
        guided.destinationCoordinate = CLLocationCoordinate2D(latitude: 0.005, longitude: 0.001)
        guided.remainingGeometry = [here.coordinate, CLLocationCoordinate2D(latitude: 0.005, longitude: 0.001)]

        controller.update(guided)
        XCTAssertTrue(controller.showsDestination)
        controller.update(.idle(location: here))
        XCTAssertFalse(controller.showsDestination)
        controller.update(.idle(location: nil))
        XCTAssertFalse(controller.showsDestination)
    }

    /// MapKit's logo and Legal link sit in the map's bottom-leading corner,
    /// inside its layout margins. On CarPlay those are the covered edges, so
    /// they stay on screen and clear of the dock. Looks the labels up by
    /// class name, for inspection only.
    func testLogoAndLegalStayClearOfTheDock() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.obscuredInsets = UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 40)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.mapViewFrame, controller.view.bounds)
        XCTAssertEqual(controller.focusOnMap, CGPoint(x: 217, y: 127.5))
        // The test window sits in the phone's scene, whose safe area is
        // uneven top and bottom; MapKit must still draw the camera's centre
        // on the focus, where the following puck is pinned. (A camera set
        // before the margins changed keeps its old place until the next one.)
        controller.beginPinch()
        controller.pinch(scale: 1, center: CGPoint(x: 217, y: 127.5))
        controller.endGesture()
        let drawn = controller.pointOnMap(of: controller.shownCamera.centerCoordinate)
        XCTAssertEqual(drawn.x, 217, accuracy: 0.5)
        XCTAssertEqual(drawn.y, 127.5, accuracy: 0.5)

        func find(_ view: UIView, _ fragment: String) -> UIView? {
            if String(describing: type(of: view)).contains(fragment) { return view }
            for sub in view.subviews { if let hit = find(sub, fragment) { return hit } }
            return nil
        }
        var checked = 0
        for fragment in ["Attribution", "AppleLogo"] {
            guard let label = find(controller.view, fragment), !label.isHidden else { continue }
            label.superview?.layoutIfNeeded()
            let frame = label.convert(label.bounds, to: controller.view)
            let bounds = controller.view.bounds
            // MapKit's own logo view hangs a few points of padding below the
            // map even with no overhang, so the vertical check is its middle.
            XCTAssertGreaterThanOrEqual(frame.minX, bounds.minX + 49, "\(fragment) at \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, bounds.maxX, "\(fragment) at \(frame)")
            XCTAssertTrue(bounds.minY...bounds.maxY ~= frame.midY, "\(fragment) at \(frame)")
            checked += 1
        }
        if checked == 0 { throw XCTSkip("MapKit's attribution views weren't found by name") }
    }

    /// A car-sized map, closed in, tilted to 45 degrees and turned, like the
    /// heading-up follow camera, with the dock and button column covered.
    private func tiltedMap() throws -> (NavigationMapController, UIWindow) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        controller.obscuredInsets = UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 40)
        controller.view.layoutIfNeeded()
        controller.update(.idle(location: CLLocation(latitude: 0.004, longitude: 0.003)))
        controller.beginPinch()
        controller.pinch(scale: 1e6, center: CGPoint(x: 236, y: 127))
        controller.endGesture()
        controller.zoomOut()
        controller.zoomOut()
        controller.beginPitch()
        controller.pitch(center: CGPoint(x: 200, y: 200))
        controller.pitch(center: CGPoint(x: 200, y: 50))
        controller.beginRotation()
        controller.rotate(by: 0.6)
        controller.endGesture()
        XCTAssertEqual(controller.cameraTarget.pitch, 45, accuracy: 0.5)
        return (controller, window)
    }

    /// Three rights then three lefts, and three ups then three downs, end on
    /// the same camera, and every arrow covers the same ground, on a tilted,
    /// turned map. Quick presses add up from the camera an animation is
    /// heading for.
    func testArrowPressesAreEvenAndReversibleOnATiltedTurnedMap() throws {
        let (controller, window) = try tiltedMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        let start = controller.cameraTarget
        var steps: [Double] = []
        for sequence in [[NavigationPanDirection.right, .right, .right, .left, .left, .left],
                         [.up, .up, .up, .down, .down, .down]] {
            for direction in sequence {
                let before = controller.cameraTarget.centerCoordinate
                controller.pan(direction)
                steps.append(NavigationMotion.distance(before, controller.cameraTarget.centerCoordinate))
            }
            let end = controller.cameraTarget
            XCTAssertLessThan(NavigationMotion.distance(end.centerCoordinate, start.centerCoordinate), 0.05, "\(sequence)")
            XCTAssertEqual(end.centerCoordinateDistance, start.centerCoordinateDistance, accuracy: 0.01)
            XCTAssertEqual(end.heading, start.heading, accuracy: 0.01)
        }
        let first = try XCTUnwrap(steps.first)
        XCTAssertGreaterThan(first, 10)
        for step in steps { XCTAssertEqual(step, first, accuracy: first * 0.01) }
        XCTAssertFalse(controller.isFollowing)
    }

    /// CarPlay sends each drag update as the movement since the last. The
    /// ground under the middle ends up under the finger, tilted and turned,
    /// and small back-and-forth updates that cancel leave the map close to
    /// where it was instead of jiggling around a fixed start.
    func testDragUpdatesAreStepsAndTheMapFollowsTheFinger() throws {
        let (controller, window) = try tiltedMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        let start = controller.cameraTarget
        let middle = controller.focusOnMap
        controller.beginDrag()
        XCTAssertFalse(controller.isFollowing)
        // Three equal steps right: the centre keeps moving, it doesn't snap back.
        var previous = start.centerCoordinate
        var moves: [Double] = []
        for _ in 0..<3 {
            controller.drag(translation: CGPoint(x: 10, y: 0))
            moves.append(NavigationMotion.distance(previous, controller.cameraTarget.centerCoordinate))
            previous = controller.cameraTarget.centerCoordinate
        }
        for move in moves { XCTAssertGreaterThan(move, 1); XCTAssertEqual(move, moves[0], accuracy: moves[0] * 0.05) }
        XCTAssertEqual(NavigationMotion.distance(start.centerCoordinate, previous), moves.reduce(0, +), accuracy: moves[0] * 0.1)
        // The start centre now sits 30 points right of the focus.
        let shown = controller.pointOnMap(of: start.centerCoordinate)
        XCTAssertEqual(shown.x, middle.x + 30, accuracy: 1)
        XCTAssertEqual(shown.y, middle.y, accuracy: 1)
        // The owner's logged drag: small updates that change sign.
        for step in [CGPoint(x: -30, y: 0), CGPoint(x: 8.5, y: 0), CGPoint(x: -4, y: 0), CGPoint(x: -0.5, y: 0),
                     CGPoint(x: 1, y: -0.5), CGPoint(x: -5, y: 0.5)] {
            controller.drag(translation: step)
        }
        controller.endDrag()
        XCTAssertLessThan(NavigationMotion.distance(start.centerCoordinate, controller.cameraTarget.centerCoordinate), 1)
        XCTAssertEqual(controller.cameraTarget.centerCoordinateDistance, start.centerCoordinateDistance, accuracy: 0.01)
    }

    func testAPinchScalesFromWhereItBegan() throws {
        let (controller, window) = try tiltedMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        let start = controller.cameraTarget
        controller.beginPinch()
        controller.pinch(scale: 1.5, center: CGPoint(x: 236, y: 127))
        controller.pinch(scale: 2, center: CGPoint(x: 236, y: 127))
        XCTAssertEqual(controller.cameraTarget.centerCoordinateDistance,
                       NavigationCameraControls.clampedDistance(start.centerCoordinateDistance / 2), accuracy: 1)
        controller.endGesture()
    }

    /// North-up is flat and faces north while following; heading-up comes
    /// back to the tilt. Turning the map in north-up leaves following.
    func testNorthUpFollowsFlatAndRecenterReturnsToIt() throws {
        let (controller, window) = try tiltedMap()
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        XCTAssertEqual(controller.orientation, .headingUp)
        // Not following: changing orientation turns the view in place.
        controller.orientation = .northUp
        XCTAssertEqual(controller.cameraTarget.pitch, 0, accuracy: 0.01)
        XCTAssertEqual(controller.cameraTarget.heading, 0, accuracy: 0.01)
        controller.recenter()
        XCTAssertTrue(controller.isFollowing)
        controller.beginRotation()
        XCTAssertFalse(controller.isFollowing)
        controller.endGesture()
        controller.orientation = .headingUp
        XCTAssertEqual(controller.cameraTarget.pitch, 45, accuracy: 0.5)
    }

    func testRecenterAndStopReportOnlyRealChanges() {
        let controller = NavigationMapController()
        defer { controller.stop() }
        var reported: [Bool] = []
        controller.onFollowingChange = { reported.append($0) }
        controller.recenter()
        controller.stopFollowing()
        controller.stopFollowing()
        controller.recenter()
        XCTAssertEqual(reported, [false, true])
    }
}
