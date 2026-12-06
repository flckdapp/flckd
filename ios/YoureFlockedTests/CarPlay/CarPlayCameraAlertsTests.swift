import CarPlay
import CoreLocation
import XCTest
@testable import YoureFlocked

final class CarPlayCameraAlertTextTests: XCTestCase {

    private func camera(_ tags: [String: String]) -> SurveillanceCamera {
        SurveillanceCamera(osmID: 1, latitude: 0, longitude: 0, tags: tags)
    }

    func testTitleNamesTheCameraAndWhereItIs() {
        let flock = camera(["surveillance:type": "ALPR", "manufacturer": "Flock Safety"])
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .ahead), ["Flock camera ahead", "Flock camera"])
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .right).first, "Flock camera on the right")
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .left).first, "Flock camera on the left")
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .nearby).first, "Flock camera nearby")
        XCTAssertEqual(CarPlayCameraAlertText.kind(of: camera(["surveillance:type": "ALPR"])), "Plate reader")
        XCTAssertEqual(CarPlayCameraAlertText.kind(of: camera(["surveillance:type": "camera"])), "Camera")
    }

    func testSubtitleIsTheDistanceRoundedLikeTheTurnCardPlusOthersNearby() {
        XCTAssertEqual(CarPlayCameraAlertText.subtitleVariants(distance: 137, nearbyCount: 0, units: .imperial), ["450 ft away"])
        XCTAssertEqual(CarPlayCameraAlertText.subtitleVariants(distance: 137, nearbyCount: 2, units: .imperial),
                       ["450 ft away \u{00B7} 2 more nearby", "450 ft away"])
        XCTAssertEqual(CarPlayCameraAlertText.distance(180, units: .metric), "200 m")
        XCTAssertEqual(CarPlayCameraAlertText.distance(482, units: .imperial), "0.3 mi")
    }

    /// Apple's guideline 2: state the condition, never ask the driver to
    /// use the phone or open Settings.
    func testNothingTheCarShowsTellsTheDriverToUseThePhone() {
        let flock = camera(["surveillance:type": "ALPR", "manufacturer": "Flock Safety"])
        var strings = CarPlayCameraAlertText.locationOffTitles + CarPlayCameraAlertText.locationOffSubtitles + [CarPlayCameraAlertText.dismiss]
        for direction in RelativeDirection.allCases {
            strings += CarPlayCameraAlertText.titleVariants(camera: flock, direction: direction)
        }
        strings += CarPlayCameraAlertText.subtitleVariants(distance: 100, nearbyCount: 3, units: .imperial)
        for text in strings {
            for banned in ["iPhone", "phone", "Settings", "open", "Open", "tap", "Tap"] {
                XCTAssertFalse(text.contains(banned), "\(text) contains \(banned)")
            }
        }
    }

    func testLocationIsOffOnlyWhenDeniedOrRestricted() {
        XCTAssertTrue(CarPlayCameraAlertText.locationIsOff(.denied))
        XCTAssertTrue(CarPlayCameraAlertText.locationIsOff(.restricted))
        XCTAssertFalse(CarPlayCameraAlertText.locationIsOff(.notDetermined))
        XCTAssertFalse(CarPlayCameraAlertText.locationIsOff(.authorizedWhenInUse))
        XCTAssertFalse(CarPlayCameraAlertText.locationIsOff(.authorizedAlways))
    }
}

final class CarPlayCameraAlertPolicyTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_000)

    func testTheMinuteStartsWhenTheWarningIsShown() {
        var policy = CarPlayCameraAlertPolicy()
        XCTAssertTrue(policy.shouldWarn(cameraID: 1, alertsEnabled: true, now: start))
        // Not shown yet (waiting behind a dismissal): still allowed.
        XCTAssertTrue(policy.shouldWarn(cameraID: 1, alertsEnabled: true, now: start + 30))
        policy.recordShown(cameraID: 1, now: start + 30)
        XCTAssertFalse(policy.shouldWarn(cameraID: 1, alertsEnabled: true, now: start + 89))
        XCTAssertTrue(policy.shouldWarn(cameraID: 1, alertsEnabled: true, now: start + 90))
        XCTAssertTrue(policy.shouldWarn(cameraID: 2, alertsEnabled: true, now: start + 31))
    }

    func testEnableAlertsOffSilencesIt() {
        let policy = CarPlayCameraAlertPolicy()
        XCTAssertFalse(policy.shouldWarn(cameraID: 1, alertsEnabled: false, now: start))
    }
}

/// Stands in for the map template: records what was presented and lets a
/// test finish dismissals when it chooses, as CarPlay does asynchronously.
@MainActor
private final class FakeAlertTemplate: CarPlayNavigationAlertPresenting {
    var currentNavigationAlert: CPNavigationAlert?
    var presented: [CPNavigationAlert] = []
    var dismissCalls = 0
    var pendingDismissal: (@MainActor () -> Void)?
    /// What the delegate is told when a dismissal finishes.
    var onDismissed: ((CPNavigationAlert) -> Void)?

    func present(_ alert: CPNavigationAlert) {
        guard currentNavigationAlert == nil else { return }  // CarPlay ignores it
        currentNavigationAlert = alert
        presented.append(alert)
    }

    func dismissCurrent(completion: @escaping @MainActor () -> Void) {
        dismissCalls += 1
        pendingDismissal = completion
    }

    /// CarPlay finishes the app's dismissal: delegate first, then completion.
    func finishDismissal() {
        guard let completion = pendingDismissal else { return }
        pendingDismissal = nil
        if let alert = currentNavigationAlert {
            currentNavigationAlert = nil
            onDismissed?(alert)
        }
        completion()
    }

    /// The driver pressed the button, or the alert timed out.
    func driverDismisses() {
        guard let alert = currentNavigationAlert else { return }
        currentNavigationAlert = nil
        onDismissed?(alert)
    }
}

@MainActor
final class CarPlayNavigationAlertsTests: XCTestCase {

    private var template: FakeAlertTemplate!
    private var alerts: CarPlayNavigationAlerts!
    private var cameraShown: [Int64] = []

    override func setUp() async throws {
        template = FakeAlertTemplate()
        alerts = CarPlayNavigationAlerts(presenter: template, timeout: .milliseconds(200))
        template.onDismissed = { [weak self] alert in self?.alerts.didDismiss(alert) }
        cameraShown = []
        alerts.onCameraShown = { [weak self] id in self?.cameraShown.append(id) }
    }

    override func tearDown() async throws {
        alerts.stop()
        alerts = nil
        template = nil
    }

    private func camera(_ title: String) -> CarPlayNavigationAlerts.Content {
        .init(titles: [title], subtitles: ["450 ft away"], action: "Dismiss", duration: 8)
    }

    private let arrival = CarPlayGuidanceSession.arrivalContent(
        destinationName: "Test Destination",
        summary: .init(duration: 600, distanceMeters: 8_000, camerasEncountered: 2, camerasAvoided: 5, alprCount: 2, speedCount: 0,
                       otherCount: 0, rerouteCount: 1))
    private let locationOff = CarPlayCameraAlerts.locationOffContent

    func testACameraWarningIsPresentedAndReported() {
        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        XCTAssertEqual(template.presented.count, 1)
        XCTAssertEqual(template.presented[0].titleVariants, ["Flock camera ahead"])
        XCTAssertEqual(template.presented[0].duration, 8)
        XCTAssertEqual(alerts.showingKind, .camera)
        XCTAssertEqual(cameraShown, [1])
    }

    func testANewerCameraUpdatesTheWarningInPlace() {
        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        let shown = template.presented[0]
        alerts.showCamera(camera("Speed camera on the right"), cameraID: 2)
        XCTAssertEqual(template.presented.count, 1, "no second alert")
        XCTAssertEqual(template.dismissCalls, 0, "no dismissal")
        XCTAssertEqual(shown.titleVariants, ["Speed camera on the right"])
        XCTAssertEqual(cameraShown, [1, 2])
    }

    /// A camera interrupts the arrival; when the warning goes, the arrival
    /// comes back.
    func testTheArrivalComesBackAfterACameraWarning() {
        alerts.showArrival(arrival)
        XCTAssertEqual(template.presented.last?.titleVariants, ["Arrived at Test Destination", "Arrived"])
        XCTAssertEqual(template.presented.last?.subtitleVariants.last, "2 cameras could see you")
        XCTAssertEqual(template.presented.last?.duration, 0)

        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        XCTAssertEqual(template.dismissCalls, 1)
        XCTAssertEqual(template.presented.count, 1, "nothing presented until the arrival is gone")
        // A second camera while the dismissal is under way starts nothing new.
        alerts.showCamera(camera("Camera on the left"), cameraID: 2)
        XCTAssertEqual(template.dismissCalls, 1)

        template.finishDismissal()
        XCTAssertEqual(template.presented.count, 2)
        XCTAssertEqual(template.presented.last?.titleVariants, ["Camera on the left"], "the latest camera")
        XCTAssertEqual(cameraShown, [2])

        template.driverDismisses()   // or it timed out
        XCTAssertEqual(template.presented.count, 3)
        XCTAssertEqual(template.presented.last?.titleVariants, ["Arrived at Test Destination", "Arrived"])
        XCTAssertEqual(template.presented.last?.subtitleVariants, arrival.subtitles, "with its summary")
        XCTAssertEqual(alerts.showingKind, .arrival)
    }

    func testDoneOnTheArrivalEndsItAndClearingItDismissesIt() {
        alerts.showArrival(arrival)
        template.driverDismisses()
        XCTAssertNil(alerts.showingKind)
        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        template.driverDismisses()
        XCTAssertEqual(template.presented.count, 2, "Done means it doesn't come back")

        alerts.showArrival(arrival)
        alerts.clearArrival()   // a new trip, or the summary dismissed
        XCTAssertEqual(template.dismissCalls, 1)
        template.finishDismissal()
        XCTAssertNil(alerts.showingKind)
        XCTAssertNil(template.currentNavigationAlert)
    }

    /// Location-off waits for a clear map and gives way to anything else.
    func testLocationOffHasTheLowestPriorityAndWaitsItsTurn() {
        alerts.showArrival(arrival)
        alerts.setLocationOff(locationOff)
        XCTAssertEqual(alerts.showingKind, .arrival)
        XCTAssertEqual(template.presented.count, 1)

        template.driverDismisses()
        XCTAssertEqual(alerts.showingKind, .locationOff)
        XCTAssertEqual(template.presented.last?.titleVariants, CarPlayCameraAlertText.locationOffTitles)

        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        template.finishDismissal()
        XCTAssertEqual(alerts.showingKind, .camera)
        template.driverDismisses()
        XCTAssertEqual(alerts.showingKind, .locationOff, "interrupted, so still wanted")
        template.driverDismisses()
        XCTAssertNil(alerts.showingKind, "shown and dismissed: once is enough")

        alerts.setLocationOff(nil)
        XCTAssertEqual(template.presented.filter { $0.titleVariants == CarPlayCameraAlertText.locationOffTitles }.count, 2)
    }

    /// If CarPlay never confirms a dismissal, the owner stops waiting.
    func testAMissingDismissalCompletionTimesOut() async throws {
        alerts.showArrival(arrival)
        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        XCTAssertEqual(template.dismissCalls, 1)
        // The alert does go, but neither the delegate nor the completion says so.
        template.currentNavigationAlert = nil
        template.pendingDismissal = nil
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(template.presented.last?.titleVariants, ["Flock camera ahead"])
        XCTAssertEqual(alerts.showingKind, .camera)
    }

    func testAlertsItDidNotPutUpAreNotPresentedOver() {
        template.currentNavigationAlert = CPNavigationAlert(
            titleVariants: ["Other"], subtitleVariants: [], image: nil,
            primaryAction: CPAlertAction(title: "OK", style: .cancel) { _ in }, secondaryAction: nil, duration: 0)
        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        XCTAssertTrue(template.presented.isEmpty)
        XCTAssertTrue(cameraShown.isEmpty, "not shown, so the cooldown doesn't start")
    }

    /// Disconnect: every want goes and late callbacks do nothing.
    func testStopForgetsEverythingAndIgnoresLateCallbacks() {
        alerts.showArrival(arrival)
        alerts.showCamera(camera("Flock camera ahead"), cameraID: 1)
        alerts.stop()
        template.finishDismissal()
        XCTAssertEqual(template.presented.count, 1, "nothing presented after stop")
        alerts.showCamera(camera("Camera ahead"), cameraID: 2)
        XCTAssertEqual(template.presented.count, 1)
        XCTAssertNil(alerts.showingKind)
        XCTAssertNil(alerts.wantedCameraID)
    }
}
