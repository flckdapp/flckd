import CoreGraphics
import CoreLocation
import UIKit
import XCTest
@testable import YoureFlocked

final class NavigationCameraControlsTests: XCTestCase {

    private let center = CGPoint(x: 200, y: 450)
    private let visible = CGSize(width: 400, height: 800)

    func testPanMovesAQuarterOfTheVisibleSizeInEachDirection() {
        XCTAssertEqual(NavigationCameraControls.panTarget(.up, center: center, visibleSize: visible), CGPoint(x: 200, y: 250))
        XCTAssertEqual(NavigationCameraControls.panTarget(.down, center: center, visibleSize: visible), CGPoint(x: 200, y: 650))
        XCTAssertEqual(NavigationCameraControls.panTarget(.left, center: center, visibleSize: visible), CGPoint(x: 100, y: 450))
        XCTAssertEqual(NavigationCameraControls.panTarget(.right, center: center, visibleSize: visible), CGPoint(x: 300, y: 450))
    }

    func testPanOnAnEmptyViewStaysPut() {
        for direction in NavigationPanDirection.allCases {
            XCTAssertEqual(NavigationCameraControls.panTarget(direction, center: .zero, visibleSize: .zero), .zero)
        }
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
