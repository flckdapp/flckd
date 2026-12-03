import CoreGraphics
import CoreLocation
import UIKit
import XCTest
@testable import YoureFlocked

final class NavigationCameraControlsTests: XCTestCase {

    private let visible = CGSize(width: 400, height: 800)

    func testAPanStepIsAQuarterOfTheVisibleSizeTowardsWhatComesIntoView() {
        XCTAssertEqual(NavigationCameraControls.panVector(.up, visibleSize: visible), CGVector(dx: 0, dy: -200))
        XCTAssertEqual(NavigationCameraControls.panVector(.down, visibleSize: visible), CGVector(dx: 0, dy: 200))
        XCTAssertEqual(NavigationCameraControls.panVector(.left, visibleSize: visible), CGVector(dx: -100, dy: 0))
        XCTAssertEqual(NavigationCameraControls.panVector(.right, visibleSize: visible), CGVector(dx: 100, dy: 0))
        for direction in NavigationPanDirection.allCases {
            XCTAssertEqual(NavigationCameraControls.panVector(direction, visibleSize: .zero), .zero)
        }
    }

    /// Screen up is the way the camera faces; screen right a quarter turn on.
    func testScreenMovesBecomeGroundMovesAlongTheCamerasHeading() {
        let up = NavigationCameraControls.groundOffset(CGVector(dx: 0, dy: -10), heading: 0, metersPerPoint: 2)
        XCTAssertEqual(up.north, 20, accuracy: 1e-9); XCTAssertEqual(up.east, 0, accuracy: 1e-9)
        let right = NavigationCameraControls.groundOffset(CGVector(dx: 10, dy: 0), heading: 0, metersPerPoint: 2)
        XCTAssertEqual(right.north, 0, accuracy: 1e-9); XCTAssertEqual(right.east, 20, accuracy: 1e-9)
        let facingEast = NavigationCameraControls.groundOffset(CGVector(dx: 0, dy: -10), heading: 90, metersPerPoint: 1)
        XCTAssertEqual(facingEast.north, 0, accuracy: 1e-9); XCTAssertEqual(facingEast.east, 10, accuracy: 1e-9)
        let rightFacingEast = NavigationCameraControls.groundOffset(CGVector(dx: 10, dy: 0), heading: 90, metersPerPoint: 1)
        XCTAssertEqual(rightFacingEast.north, -10, accuracy: 1e-9); XCTAssertEqual(rightFacingEast.east, 0, accuracy: 1e-9)
    }

    /// The owner's report: two lefts then two rights (or ups then downs)
    /// didn't come back. Every heading and either order must.
    func testOpposingPanStepsReturnExactlyToTheStart() {
        let start = CLLocationCoordinate2D(latitude: 0.004, longitude: 0.003)
        let size = CGSize(width: 336, height: 255)
        let pairs: [(NavigationPanDirection, NavigationPanDirection)] = [(.left, .right), (.up, .down), (.right, .left), (.down, .up)]
        for heading in [0.0, 37, 90, 211, 359] {
            for (there, back) in pairs {
                var here = start
                for direction in [there, there, back, back] {
                    let vector = NavigationCameraControls.panVector(direction, visibleSize: size)
                    here = NavigationCameraControls.moved(here, by: NavigationCameraControls.groundOffset(vector, heading: heading, metersPerPoint: 1.3))
                }
                XCTAssertEqual(here.latitude, start.latitude, accuracy: 1e-12, "\(there) heading \(heading)")
                XCTAssertEqual(here.longitude, start.longitude, accuracy: 1e-12, "\(there) heading \(heading)")
            }
        }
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

    func testGesturesTurnTiltAndGlideWithinLimits() {
        // Fingers turning clockwise a quarter turn turn the camera back 90.
        XCTAssertEqual(NavigationCameraControls.rotatedHeading(30, byRadians: .pi / 2), 300, accuracy: 1e-9)
        XCTAssertEqual(NavigationCameraControls.rotatedHeading(350, byRadians: -.pi / 9), 10, accuracy: 1e-9)
        XCTAssertEqual(NavigationCameraControls.pitched(45, fingersMovedUpBy: 20), 51, accuracy: 1e-9)
        XCTAssertEqual(NavigationCameraControls.pitched(45, fingersMovedUpBy: 500), NavigationCameraControls.maximumPitch)
        XCTAssertEqual(NavigationCameraControls.pitched(45, fingersMovedUpBy: -500), 0)
        XCTAssertEqual(NavigationCameraControls.glide(velocity: CGPoint(x: 100, y: -50), visibleSize: visible), CGVector(dx: -20, dy: 10))
        XCTAssertEqual(NavigationCameraControls.glide(velocity: CGPoint(x: 1e6, y: 0), visibleSize: visible), CGVector(dx: -200, dy: 0))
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

    func testMapFillsTheViewWhenNothingIsCovered() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertEqual(NavigationCameraControls.mapFrame(in: bounds, obscured: .zero), bounds)
    }

    func testMapCentresOnTheUncoveredPartAndStillCoversTheView() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let frame = NavigationCameraControls.mapFrame(in: bounds, obscured: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 200))
        // Uncovered: x 0...600, centre 300. The map grows leftwards.
        XCTAssertEqual(frame.midX, 300)
        XCTAssertEqual(frame.midY, 200)
        XCTAssertEqual(frame, CGRect(x: -200, y: 0, width: 1000, height: 400))
        XCTAssertTrue(frame.contains(bounds))

        let top = NavigationCameraControls.mapFrame(in: bounds, obscured: UIEdgeInsets(top: 100, left: 0, bottom: 0, right: 0))
        XCTAssertEqual(top.midY, 250)
        XCTAssertTrue(top.contains(bounds))
    }

    func testOverhangIsHowFarTheMapExtendsPastTheView() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 240)
        let frame = NavigationCameraControls.mapFrame(in: bounds, obscured: UIEdgeInsets(top: 0, left: 80, bottom: 0, right: 60))
        // Uncovered: x 80...340, centre 210. The map grows rightwards by 20.
        XCTAssertEqual(NavigationCameraControls.overhang(of: frame, in: bounds), UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 20))
        let leftward = NavigationCameraControls.mapFrame(in: bounds, obscured: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 60))
        XCTAssertEqual(NavigationCameraControls.overhang(of: leftward, in: bounds), UIEdgeInsets(top: 0, left: 60, bottom: 0, right: 0))
        XCTAssertEqual(NavigationCameraControls.overhang(of: bounds, in: bounds), .zero)
        XCTAssertEqual(NavigationCameraControls.adding(UIEdgeInsets(top: 1, left: 2, bottom: 3, right: 4),
                                                       to: UIEdgeInsets(top: 10, left: 20, bottom: 30, right: 40)),
                       UIEdgeInsets(top: 11, left: 22, bottom: 33, right: 44))
    }

    func testMapIgnoresNegativeAndImpossibleInsets() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertEqual(NavigationCameraControls.mapFrame(in: bounds, obscured: UIEdgeInsets(top: -20, left: -5, bottom: .nan, right: .infinity)), bounds)
        let covered = NavigationCameraControls.mapFrame(in: bounds, obscured: UIEdgeInsets(top: 500, left: 300, bottom: 500, right: 300))
        XCTAssertEqual(covered, bounds)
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

        let window = UIWindow(windowScene: scene)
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

    /// MapKit's logo and Legal link sit in the map's bottom-leading corner.
    /// When the map overhangs the view on that side they must still land in
    /// the view, not in the clipped overhang. Looks the labels up by class
    /// name, for inspection only.
    func testLogoAndLegalStayInsideTheViewWhenTheMapOverhangs() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 240)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        // A covered trailing column makes the map overhang the leading edge.
        controller.obscuredInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 60)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        XCTAssertLessThan(controller.mapViewFrame.minX, 0)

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
            XCTAssertGreaterThanOrEqual(frame.minX, bounds.minX, "\(fragment) at \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, bounds.maxX, "\(fragment) at \(frame)")
            XCTAssertTrue(bounds.minY...bounds.maxY ~= frame.midY, "\(fragment) at \(frame)")
            checked += 1
        }
        if checked == 0 { throw XCTSkip("MapKit's attribution views weren't found by name") }
    }

    /// Pitched and turned like the follow camera, two left presses and two
    /// right presses, and two up and two down, end on the same camera; quick
    /// presses add up from the camera an animation is heading for.
    func testPanPressesAreReversibleOnAPitchedTurnedMap() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.obscuredInsets = UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 40)
        controller.view.layoutIfNeeded()
        controller.update(.idle(location: CLLocation(latitude: 0.004, longitude: 0.003)))
        // Close in, then tilt to 45 degrees and turn, like the follow camera.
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
        let start = controller.cameraTarget
        XCTAssertEqual(start.pitch, 45, accuracy: 0.5)
        for sequence in [[NavigationPanDirection.left, .left, .right, .right], [.up, .up, .down, .down]] {
            var moved = false
            for direction in sequence {
                controller.pan(direction)
                moved = moved || controller.cameraTarget.centerCoordinate.latitude != start.centerCoordinate.latitude
                    || controller.cameraTarget.centerCoordinate.longitude != start.centerCoordinate.longitude
            }
            XCTAssertTrue(moved)
            let end = controller.cameraTarget
            XCTAssertLessThan(NavigationMotion.distance(end.centerCoordinate, start.centerCoordinate), 0.01, "\(sequence)")
            XCTAssertEqual(end.centerCoordinateDistance, start.centerCoordinateDistance, accuracy: 0.01)
        }
    }

    /// CarPlay reports a drag's translation since it began: going back to
    /// zero puts the map back.
    func testADragThatReturnsToItsStartLeavesTheMapWhereItWas() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()
        let start = controller.cameraTarget
        controller.beginDrag()
        XCTAssertFalse(controller.isFollowing)
        controller.drag(translation: CGPoint(x: 40, y: -25))
        XCTAssertGreaterThan(NavigationMotion.distance(controller.cameraTarget.centerCoordinate, start.centerCoordinate), 1)
        controller.drag(translation: .zero)
        XCTAssertLessThan(NavigationMotion.distance(controller.cameraTarget.centerCoordinate, start.centerCoordinate), 0.01)
        controller.beginPinch()
        controller.pinch(scale: 2, center: CGPoint(x: 212, y: 127))
        XCTAssertEqual(controller.cameraTarget.centerCoordinateDistance,
                       NavigationCameraControls.clampedDistance(start.centerCoordinateDistance / 2), accuracy: 1)
        controller.endGesture()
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
