import CarPlay
import CoreLocation
import Observation
import UIKit
import XCTest
@testable import YoureFlocked

/// The CarPlay map's pure pieces, its feed, and the scene manifest. Positions
/// are synthetic, a few hundred metres from null island.
final class CarPlayMapControlsTests: XCTestCase {

    // MARK: - Buttons

    func testButtonsKeepZoomFirstSoItSurvivesPanningMode() {
        XCTAssertEqual(CarPlayMapButton.allCases, [.zoomIn, .zoomOut, .recenter, .pan])
    }

    func testRecenterShowsOnlyWhenNotFollowingAndPanHidesWhilePanning() {
        for following in [true, false] {
            for panning in [true, false] {
                XCTAssertFalse(CarPlayMapButton.zoomIn.isHidden(following: following, panning: panning))
                XCTAssertFalse(CarPlayMapButton.zoomOut.isHidden(following: following, panning: panning))
                XCTAssertEqual(CarPlayMapButton.recenter.isHidden(following: following, panning: panning), following)
                XCTAssertEqual(CarPlayMapButton.pan.isHidden(following: following, panning: panning), panning)
            }
        }
    }

    func testEveryButtonHasASystemSymbol() {
        for button in CarPlayMapButton.allCases {
            XCTAssertNotNil(UIImage(systemName: button.symbolName), button.symbolName)
            XCTAssertEqual(button.image?.renderingMode, .alwaysTemplate, button.symbolName)
        }
    }

    // MARK: - Panning

    func testPanArrowsMapToOneMapStepEach() {
        XCTAssertEqual(CarPlayMapControls.panDirections(.up), [.up])
        XCTAssertEqual(CarPlayMapControls.panDirections(.down), [.down])
        XCTAssertEqual(CarPlayMapControls.panDirections(.left), [.left])
        XCTAssertEqual(CarPlayMapControls.panDirections(.right), [.right])
    }

    func testDiagonalPanIsTwoStepsAndNoneIsNothing() {
        XCTAssertEqual(CarPlayMapControls.panDirections([.up, .left]), [.up, .left])
        XCTAssertEqual(CarPlayMapControls.panDirections([.down, .right]), [.down, .right])
        XCTAssertEqual(CarPlayMapControls.panDirections([]), [])
    }

    // MARK: - Light And Dark

    func testContentStyleFollowsTheCar() {
        XCTAssertEqual(CarPlayMapControls.interfaceStyle(for: .dark), .dark)
        XCTAssertEqual(CarPlayMapControls.interfaceStyle(for: .light), .light)
        XCTAssertEqual(CarPlayMapControls.interfaceStyle(for: .unspecified), .unspecified)
    }

    // MARK: - Insets

    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 480)

    func testWithoutTheButtonGuideOnlyTheSafeAreaCounts() {
        let safe = UIEdgeInsets(top: 10, left: 120, bottom: 0, right: 0)
        XCTAssertEqual(CarPlayMapControls.obscuredInsets(bounds: bounds, safeArea: safe, unobscured: nil), safe)
    }

    func testMapButtonsCoverTheTrailingColumn() {
        let clear = CGRect(x: 0, y: 0, width: 720, height: 480)
        let insets = CarPlayMapControls.obscuredInsets(bounds: bounds, safeArea: .zero, unobscured: clear)
        XCTAssertEqual(insets, UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 80))
    }

    func testEachEdgeTakesWhicheverCoversMore() {
        let safe = UIEdgeInsets(top: 40, left: 120, bottom: 0, right: 0)
        let clear = CGRect(x: 100, y: 20, width: 620, height: 440)
        let insets = CarPlayMapControls.obscuredInsets(bounds: bounds, safeArea: safe, unobscured: clear)
        XCTAssertEqual(insets, UIEdgeInsets(top: 40, left: 120, bottom: 20, right: 80))
    }

    func testImpossibleValuesAreIgnored() {
        let safe = UIEdgeInsets(top: -5, left: .nan, bottom: .infinity, right: 0)
        XCTAssertEqual(CarPlayMapControls.obscuredInsets(bounds: bounds, safeArea: safe, unobscured: .zero), .zero)
        XCTAssertEqual(CarPlayMapControls.obscuredInsets(bounds: bounds, safeArea: .zero, unobscured: .null), .zero)
        // A guide wider than the view doesn't produce negative insets.
        let wide = CGRect(x: -10, y: -10, width: 900, height: 600)
        XCTAssertEqual(CarPlayMapControls.obscuredInsets(bounds: bounds, safeArea: .zero, unobscured: wide), .zero)
    }
}

final class IdleNavigationSnapshotTests: XCTestCase {

    func testIdleSnapshotIsThePuckAtTheFixAndNothingElse() throws {
        let fix = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 0.002, longitude: 0.001),
            altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1,
            course: 90, courseAccuracy: 5, speed: 12, speedAccuracy: 1,
            timestamp: Date(timeIntervalSince1970: 1_000)
        )
        let snapshot = NavigationSnapshot.idle(location: fix)
        let location = try XCTUnwrap(snapshot.userLocation)
        XCTAssertEqual(location.coordinates.lat, 0.002, accuracy: 1e-12)
        XCTAssertEqual(location.coordinates.lng, 0.001, accuracy: 1e-12)
        XCTAssertEqual(location.speed?.value, 12)
        XCTAssertEqual(location.courseOverGround?.degrees, 90)
        XCTAssertEqual(location.timestamp, fix.timestamp)
        XCTAssertFalse(snapshot.isOnRoute)
        XCTAssertTrue(snapshot.remainingGeometry.isEmpty)
        XCTAssertTrue(snapshot.motionGeometry.isEmpty)
        XCTAssertNil(snapshot.destinationCoordinate)
        XCTAssertTrue(snapshot.cameras.isEmpty)
        XCTAssertNil(snapshot.instruction)
        XCTAssertNil(snapshot.progress)
        XCTAssertEqual(snapshot.status, .quiet)
    }

    func testInvalidSpeedAndCourseAreDropped() throws {
        let fix = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 0.002, longitude: 0.001),
            altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1,
            course: -1, courseAccuracy: -1, speed: -1, speedAccuracy: -1,
            timestamp: Date()
        )
        let location = try XCTUnwrap(NavigationSnapshot.idle(location: fix).userLocation)
        XCTAssertNil(location.speed)
        XCTAssertNil(location.courseOverGround)
    }

    func testNoFixMeansNoPuck() {
        XCTAssertNil(NavigationSnapshot.idle(location: nil).userLocation)
    }
}

/// Stands in for the location manager's observed fix, so a real fix from
/// the simulator can't add snapshots mid-test.
@Observable @MainActor
private final class FixSource {
    var currentLocation: CLLocation?
}

@MainActor
private func makeIdleFeed(_ source: FixSource) -> CarPlayMapFeed {
    let session = NavigationSessionController(
        locationManager: LocationManager(),
        cameraStore: CameraStore(),
        proximityEngine: ProximityAlertEngine(),
        liveActivityManager: LiveActivityManager(activityRequestsEnabled: false),
        routingService: ValhallaRoutingService()
    )
    return CarPlayMapFeed(session: session, location: { source.currentLocation },
                          cameras: { [] }, voiceEnabled: { true })
}

@MainActor
final class CarPlayMapFeedTests: XCTestCase {

    private func fix(_ north: Double) -> CLLocation {
        CLLocation(latitude: north / 111_320, longitude: 0)
    }

    func testWithoutGuidanceItFeedsEveryNewFixAndStopsWhenStopped() async {
        let locationManager = FixSource()
        locationManager.currentLocation = fix(0)
        let feed = makeIdleFeed(locationManager)
        var received: [CLLocationDegrees?] = []
        var expectation = XCTestExpectation(description: "first change")
        feed.start { snapshot in
            received.append(snapshot.userLocation?.coordinates.lat)
            expectation.fulfill()
        }
        // Applied at once on start.
        XCTAssertEqual(received.count, 1)
        XCTAssertTrue(feed.isRunning)

        expectation = XCTestExpectation(description: "second fix")
        locationManager.currentLocation = fix(100)
        await fulfillment(of: [expectation], timeout: 5)

        // Registration is renewed after each change.
        expectation = XCTestExpectation(description: "third fix")
        locationManager.currentLocation = fix(200)
        await fulfillment(of: [expectation], timeout: 5)

        XCTAssertEqual(received.count, 3)
        XCTAssertEqual(received.last??.rounded(toPlaces: 9), fix(200).coordinate.latitude.rounded(toPlaces: 9))

        feed.stop()
        XCTAssertFalse(feed.isRunning)
        let after = XCTestExpectation(description: "nothing after stop")
        after.isInverted = true
        expectation = after
        locationManager.currentLocation = fix(300)
        await fulfillment(of: [after], timeout: 0.5)
        XCTAssertEqual(received.count, 3)
    }

    func testChangesInOneTurnProduceOneSnapshot() async {
        let locationManager = FixSource()
        let feed = makeIdleFeed(locationManager)
        var count = 0
        var settled = XCTestExpectation(description: "rebuild")
        feed.start { _ in
            count += 1
            settled.fulfill()
        }
        XCTAssertEqual(count, 1)
        settled = XCTestExpectation(description: "one rebuild for three fixes")
        locationManager.currentLocation = fix(100)
        locationManager.currentLocation = fix(200)
        locationManager.currentLocation = fix(300)
        await fulfillment(of: [settled], timeout: 5)
        let extra = XCTestExpectation(description: "no second rebuild")
        extra.isInverted = true
        settled = extra
        await fulfillment(of: [extra], timeout: 0.5)
        XCTAssertEqual(count, 2)
        feed.stop()
    }
}

@MainActor
final class CarPlaySceneSetupTests: XCTestCase {

    /// The manifest the app ships: several scenes allowed, a phone entry with
    /// no delegate (SwiftUI's), and the CarPlay entry naming a class that
    /// exists and is a CarPlay scene delegate.
    func testSceneManifestDeclaresThePhoneAndCarPlayScenes() throws {
        let manifest = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
        XCTAssertEqual(manifest["UIApplicationSupportsMultipleScenes"] as? Bool, true)
        let configurations = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: [[String: String]]])

        let phone = try XCTUnwrap(configurations["UIWindowSceneSessionRoleApplication"]?.first)
        XCTAssertEqual(phone["UISceneClassName"], "UIWindowScene")
        XCTAssertNil(phone["UISceneDelegateClassName"])

        let car = try XCTUnwrap(configurations["CPTemplateApplicationSceneSessionRoleApplication"]?.first)
        XCTAssertEqual(car["UISceneClassName"], "CPTemplateApplicationScene")
        let delegateName = try XCTUnwrap(car["UISceneDelegateClassName"])
        let delegateClass: AnyClass = try XCTUnwrap(NSClassFromString(delegateName), delegateName)
        XCTAssertTrue(delegateClass === CarPlaySceneDelegate.self)
        XCTAssertTrue(delegateClass.conforms(to: CPTemplateApplicationSceneDelegate.self))
        XCTAssertTrue(delegateClass.conforms(to: CPMapTemplateDelegate.self))
    }

    func testCarPlayMapFollowsTheCarsContentStyleAndHostsAMapWithoutChrome() {
        let feed = makeIdleFeed(FixSource())
        let controller = CarPlayMapViewController(feed: feed)
        defer { controller.stop() }
        controller.apply(contentStyle: .dark)
        XCTAssertEqual(controller.overrideUserInterfaceStyle, .dark)
        controller.apply(contentStyle: .light)
        XCTAssertEqual(controller.overrideUserInterfaceStyle, .light)

        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 480)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(feed.isRunning)
        XCTAssertFalse(controller.map.configuration.showsCompass)
        XCTAssertFalse(controller.map.configuration.observesTouches)
        // Not in a CarPlay window: no guide, no safe area, nothing covered.
        XCTAssertEqual(controller.map.obscuredInsets, .zero)

        controller.stop()
        XCTAssertFalse(feed.isRunning)
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
