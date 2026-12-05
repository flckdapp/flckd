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

    /// As Apple Maps and Google Maps: zoom, compass, pan while following;
    /// recenter in the compass's place once the map has moved; only zoom in
    /// panning mode, where Done is the way out.
    func testTheButtonSetFollowsTheState() {
        XCTAssertEqual(CarPlayMapButton.visible(following: true, panning: false), [.zoomIn, .zoomOut, .orientation, .pan])
        XCTAssertEqual(CarPlayMapButton.visible(following: false, panning: false), [.zoomIn, .zoomOut, .recenter, .pan])
        XCTAssertEqual(CarPlayMapButton.visible(following: true, panning: true), [.zoomIn, .zoomOut])
        XCTAssertEqual(CarPlayMapButton.visible(following: false, panning: true), [.zoomIn, .zoomOut])
        for following in [true, false] {
            for panning in [true, false] {
                XCTAssertLessThanOrEqual(CarPlayMapButton.visible(following: following, panning: panning).count, panning ? 2 : 4)
            }
        }
    }

    // MARK: - Navigation Bar

    func testDoneIsTheWayOutOfPanningAndTheBarStaysWhileItIsNeeded() {
        XCTAssertEqual(CarPlayNavigationBar.trailingButtons(panning: true), [.done])
        XCTAssertEqual(CarPlayNavigationBar.trailingButtons(panning: false), [])
        XCTAssertEqual(CarPlayNavigationBar.Button.done.title, "Done")
        XCTAssertFalse(CarPlayNavigationBar.automaticallyHides(panning: true))
        XCTAssertTrue(CarPlayNavigationBar.automaticallyHides(panning: false))
        // Mapbox keeps the bar up while the map is being dragged.
        XCTAssertFalse(CarPlayNavigationBar.automaticallyHides(panning: false, dragging: true))
    }

    func testEveryButtonHasASystemSymbolAndTheCompassShowsTheMode() {
        for orientation in NavigationMapOrientation.allCases {
            for button in CarPlayMapButton.allCases {
                let name = button.symbolName(orientation: orientation)
                XCTAssertNotNil(UIImage(systemName: name), name)
                XCTAssertEqual(button.image(orientation: orientation)?.renderingMode, .alwaysTemplate, name)
            }
        }
        XCTAssertEqual(CarPlayMapButton.orientation.symbolName(orientation: .northUp), "location.north.line.fill")
        XCTAssertEqual(CarPlayMapButton.orientation.symbolName(orientation: .headingUp), "safari")
    }

    // MARK: - Orientation

    func testOrientationTogglesAndIsRemembered() throws {
        let suite = "CarPlayOrientation-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(NavigationMapOrientation.stored(defaults), .headingUp)
        NavigationMapOrientation.headingUp.toggled.store(defaults)
        XCTAssertEqual(NavigationMapOrientation.stored(defaults), .northUp)
        XCTAssertEqual(defaults.string(forKey: NavigationMapOrientation.storageKey), "northUp")
        NavigationMapOrientation.northUp.toggled.store(defaults)
        XCTAssertEqual(NavigationMapOrientation.stored(defaults), .headingUp)
        defaults.set("sideways", forKey: NavigationMapOrientation.storageKey)
        XCTAssertEqual(NavigationMapOrientation.stored(defaults), .headingUp)
    }

    func testHeadingUpTurnsWithTheCarAndNorthUpIsFlatAndStill() {
        XCTAssertEqual(NavigationMapOrientation.headingUp.followPitch, 45)
        XCTAssertEqual(NavigationMapOrientation.headingUp.followHeading(course: 123), 123)
        XCTAssertEqual(NavigationMapOrientation.northUp.followPitch, 0)
        XCTAssertEqual(NavigationMapOrientation.northUp.followHeading(course: 123), 0)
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

    /// Apple's CarPlay Simulator presets, in points, with the dock where
    /// CarPlay puts it. Standard's window is what CarPlay Simulator reported
    /// (425 x 255, dock 49); the others are the preset sizes at their scale.
    private static let presets: [(name: String, size: CGSize, dock: UIEdgeInsets)] = [
        ("Minimum 748x456@2x", CGSize(width: 374, height: 228), UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 0)),
        ("Standard (measured)", CGSize(width: 425, height: 255), UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 0)),
        ("Widescreen 1920x720@3x", CGSize(width: 640, height: 240), UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 0)),
        ("Portrait 900x1200@3x", CGSize(width: 300, height: 400), UIEdgeInsets(top: 0, left: 0, bottom: 49, right: 0)),
    ]

    /// Measured: the column runs 40 points in from the right edge.
    private static let column: CGFloat = 40

    /// What CarPlay Simulator reported as the bar and buttons came and went,
    /// in order: the guide before layout, then a strip above three, four and
    /// two buttons, with the safe area switching between the column on the
    /// right (bar hidden) and the bar on top (bar showing).
    private static func states(in bounds: CGRect, dock: UIEdgeInsets) -> [(safe: UIEdgeInsets, guide: CGRect?)] {
        let hidden = UIEdgeInsets(top: dock.top, left: dock.left, bottom: dock.bottom, right: column)
        let showing = UIEdgeInsets(top: 44, left: dock.left, bottom: dock.bottom, right: 0)
        let strip = { (top: CGFloat, height: CGFloat) -> CGRect in
            CGRect(x: bounds.maxX - column, y: top, width: column - 4, height: height)
        }
        return [
            (.zero, CGRect(x: 0, y: 0, width: bounds.width - 4, height: 0)),
            (.zero, strip(0, 83)),
            (hidden, strip(0, 83)),
            (hidden, strip(0, 127)),
            (UIEdgeInsets(top: 44, left: dock.left, bottom: dock.bottom, right: column), strip(44, 127)),
            (showing, strip(44, 87.5)),
            (showing, strip(0, 127)),
            (hidden, strip(0, 83)),
            (hidden, nil),
        ]
    }

    func testInsetsHoldStillWhileTheBarAndButtonsComeAndGoAtEveryPreset() {
        for preset in Self.presets {
            let bounds = CGRect(origin: .zero, size: preset.size)
            var insets = CarPlayMapInsets()
            let results = Self.states(in: bounds, dock: preset.dock).map {
                insets.insets(bounds: bounds, safeArea: $0.safe, buttonGuide: $0.guide, rightToLeft: false)
            }
            // The first layout, before the dock arrives, is the only other value.
            let settled = results.dropFirst(2)
            XCTAssertEqual(Set(settled.map { "\($0)" }).count, 1, preset.name)
            XCTAssertEqual(settled.first, UIEdgeInsets(top: 0, left: preset.dock.left, bottom: preset.dock.bottom, right: Self.column),
                           preset.name)
            XCTAssertEqual(insets.columnWidth, Self.column, preset.name)
            XCTAssertEqual(insets.columnOnLeft, false, preset.name)
        }
    }

    /// The car sits in the middle of the uncovered part, clear of the dock
    /// and the button column by more than the 34-point puck.
    func testTheCarIsCentredBetweenTheDockAndTheButtonsAtEveryPreset() {
        for preset in Self.presets {
            let bounds = CGRect(origin: .zero, size: preset.size)
            var insets = CarPlayMapInsets()
            for state in Self.states(in: bounds, dock: preset.dock).dropFirst(2) {
                let obscured = insets.insets(bounds: bounds, safeArea: state.safe, buttonGuide: state.guide, rightToLeft: false)
                let focus = NavigationCameraControls.focus(in: bounds, margins: obscured)
                XCTAssertEqual(focus.x, (preset.dock.left + bounds.maxX - Self.column) / 2, accuracy: 0.5, preset.name)
                XCTAssertEqual(focus.y, (bounds.maxY - preset.dock.bottom) / 2, accuracy: 0.5, preset.name)
                XCTAssertLessThanOrEqual(focus.x + 17, bounds.maxX - Self.column, preset.name)
                XCTAssertGreaterThanOrEqual(focus.x - 17, preset.dock.left, preset.name)
                // Below the 44-point navigation bar when it shows.
                XCTAssertGreaterThanOrEqual(focus.y - 17, 44, preset.name)
            }
        }
    }

    func testBeforeMeasuringTheFallbackColumnIsUsed() {
        let bounds = CGRect(x: 0, y: 0, width: 425, height: 255)
        var insets = CarPlayMapInsets()
        XCTAssertEqual(insets.insets(bounds: bounds, safeArea: UIEdgeInsets(top: 44, left: 49, bottom: 0, right: 0),
                                     buttonGuide: nil, rightToLeft: false),
                       UIEdgeInsets(top: 0, left: 49, bottom: 0, right: CarPlayMapInsets.fallbackColumnWidth))
        // The free-area reading of a guide is too wide to be a column.
        let freeArea = CGRect(x: 49, y: 0, width: 336, height: 255)
        _ = insets.insets(bounds: bounds, safeArea: .zero, buttonGuide: freeArea, rightToLeft: false)
        XCTAssertNil(insets.columnWidth)
    }

    func testTheDockAndGuidanceCardsAreFollowedAndANewSizeMeasuresAgain() {
        var insets = CarPlayMapInsets()
        let bounds = CGRect(x: 0, y: 0, width: 425, height: 255)
        let strip = CGRect(x: 385, y: 0, width: 36, height: 83)
        _ = insets.insets(bounds: bounds, safeArea: UIEdgeInsets(top: 0, left: 49, bottom: 0, right: 40),
                          buttonGuide: strip, rightToLeft: false)
        // Guidance cards on the leading side arrive as safe area.
        let carded = insets.insets(bounds: bounds, safeArea: UIEdgeInsets(top: 0, left: 180, bottom: 0, right: 40),
                                   buttonGuide: nil, rightToLeft: false)
        XCTAssertEqual(carded, UIEdgeInsets(top: 0, left: 180, bottom: 0, right: 40))

        let wide = CGRect(x: 0, y: 0, width: 640, height: 240)
        let wideStrip = CGRect(x: 590, y: 0, width: 46, height: 100)
        XCTAssertEqual(insets.insets(bounds: wide, safeArea: .zero, buttonGuide: wideStrip, rightToLeft: false).right, 50)
    }

    /// A dock on the column's side, wider than the column, still counts.
    func testADockOnTheButtonSideWins() {
        var insets = CarPlayMapInsets()
        let bounds = CGRect(x: 0, y: 0, width: 425, height: 255)
        let strip = CGRect(x: 385, y: 0, width: 36, height: 83)
        XCTAssertEqual(insets.insets(bounds: bounds, safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 90),
                                     buttonGuide: strip, rightToLeft: false).right, 90)
    }

    /// The guide says which side the buttons are on; the layout direction is
    /// only the guess before it does.
    func testAColumnOnTheLeftIsFoundFromTheGuide() {
        var insets = CarPlayMapInsets()
        let bounds = CGRect(x: 0, y: 0, width: 425, height: 255)
        XCTAssertEqual(insets.insets(bounds: bounds, safeArea: .zero, buttonGuide: nil, rightToLeft: true).left,
                       CarPlayMapInsets.fallbackColumnWidth)
        let strip = CGRect(x: 4, y: 0, width: 36, height: 83)
        let result = insets.insets(bounds: bounds, safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 49),
                                   buttonGuide: strip, rightToLeft: false)
        XCTAssertEqual(result, UIEdgeInsets(top: 0, left: 40, bottom: 0, right: 49))
        XCTAssertEqual(insets.columnOnLeft, true)
    }

    func testImpossibleValuesAreIgnored() {
        let bounds = CGRect(x: 0, y: 0, width: 425, height: 255)
        var insets = CarPlayMapInsets()
        let safe = UIEdgeInsets(top: -5, left: .nan, bottom: .infinity, right: 0)
        XCTAssertEqual(insets.insets(bounds: bounds, safeArea: safe, buttonGuide: .null, rightToLeft: false),
                       UIEdgeInsets(top: 0, left: 0, bottom: 0, right: CarPlayMapInsets.fallbackColumnWidth))
        XCTAssertNil(CarPlayMapInsets.column(bounds: bounds, guide: .infinite))
        XCTAssertNil(CarPlayMapInsets.column(bounds: .zero, guide: CGRect(x: 0, y: 0, width: 1, height: 1)))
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

    /// The Dashboard: declared supported, and its entry naming a class that
    /// exists and is a Dashboard scene delegate. Without both, CarPlay puts
    /// another navigation app's map on the Dashboard.
    func testSceneManifestDeclaresTheDashboardScene() throws {
        let manifest = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
        XCTAssertEqual(manifest["CPSupportsDashboardNavigationScene"] as? Bool, true)
        let configurations = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: [[String: String]]])
        let dashboard = try XCTUnwrap(configurations["CPTemplateApplicationDashboardSceneSessionRoleApplication"]?.first)
        XCTAssertEqual(dashboard["UISceneClassName"], "CPTemplateApplicationDashboardScene")
        let delegateName = try XCTUnwrap(dashboard["UISceneDelegateClassName"])
        let delegateClass: AnyClass = try XCTUnwrap(NSClassFromString(delegateName), delegateName)
        XCTAssertTrue(delegateClass === CarPlayDashboardSceneDelegate.self)
        XCTAssertTrue(delegateClass.conforms(to: CPTemplateApplicationDashboardSceneDelegate.self))
    }

    /// The scheme a Dashboard shortcut opens is the app's own.
    func testTheShortcutURLSchemeIsRegistered() throws {
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertEqual(schemes, [CarPlayShortcutRequests.scheme])
        let url = try XCTUnwrap(CarPlayShortcutRequests.url)
        XCTAssertTrue(CarPlayShortcutRequests.isShortcutURL(url))
    }

    func testDashboardMapAlwaysFollowsHeadingUpWithoutChromeAndStops() {
        let feed = makeIdleFeed(FixSource())
        let controller = CarPlayDashboardMapViewController(feed: feed, scene: nil)
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(feed.isRunning)
        XCTAssertFalse(controller.map.configuration.showsCompass)
        XCTAssertFalse(controller.map.configuration.observesTouches)
        XCTAssertTrue(controller.map.configuration.camerasInView, "the main car map's camera rule")
        XCTAssertTrue(controller.map.isFollowing)
        XCTAssertEqual(controller.map.orientation, .headingUp)
        XCTAssertEqual(controller.map.framing, .detailed)
        // Nothing of its own covers the map; MapKit follows the safe area.
        XCTAssertEqual(controller.map.obscuredInsets, .zero)
        XCTAssertEqual(controller.overrideUserInterfaceStyle, .unspecified)

        controller.stop()
        XCTAssertFalse(feed.isRunning)
        XCTAssertFalse(controller.map.isDisplayLinkRunning)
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
        // Not in a CarPlay window: no guide, so only the fallback button column.
        XCTAssertEqual(controller.map.obscuredInsets,
                       UIEdgeInsets(top: 0, left: 0, bottom: 0, right: CarPlayMapInsets.fallbackColumnWidth))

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
