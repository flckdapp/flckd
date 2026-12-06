import XCTest
@testable import YoureFlocked

/// `LiveActivityManager` itself needs ActivityKit and a real activity, neither
/// of which a unit test can have, so the two decisions worth testing live in
/// plain values: what goes into a payload, and whether a payload is worth
/// pushing at all.
final class LiveActivityComposeTests: XCTestCase {

    private let camera = CameraActivityFields(
        nearbyCameraCount: 2,
        nearestCameraDistance: 180,
        nearestCameraBearing: 95,
        nearestCameraType: "alpr",
        isTracking: true
    )

    private let navigation = NavigationActivityFields(
        maneuverCode: ManeuverType.right.rawValue,
        instruction: "Turn right onto Test Street",
        distanceToNextTurnMeters: 400,
        eta: Date(timeIntervalSinceReferenceDate: 800_000_000),
        isRerouting: false
    )

    // MARK: - Composition

    /// The radius goes into the payload, so the card can say how close
    /// "none" is, in the payload's units.
    func testCompositionCarriesTheAlertRadiusAndTheCardNamesIt() {
        var clear = CameraActivityFields(isTracking: true)
        XCTAssertNil(LiveActivityContent.compose(camera: clear, navigation: nil).alertRadiusMeters)
        clear.alertRadiusMeters = 200
        let imperial = LiveActivityContent.compose(camera: clear, navigation: navigation, units: .imperial)
        XCTAssertEqual(imperial.alertRadiusMeters, 200)
        XCTAssertEqual(imperial.noCamerasText(otherwise: "No cameras"), "None within 650 ft")
        let metric = LiveActivityContent.compose(camera: clear, navigation: nil, units: .metric)
        XCTAssertEqual(metric.noCamerasText(otherwise: "No cameras"), "None within 200 m")
        var older = metric
        older.alertRadiusMeters = nil
        XCTAssertEqual(older.noCamerasText(otherwise: "No cameras in range"), "No cameras in range",
                       "a payload without the radius keeps the old wording")
    }

    /// Rounded as Settings' Alert Radius slider labels it.
    func testTheRadiusIsRoundedLikeTheSlider() {
        XCTAssertEqual(CameraStatusText.radius(200, units: .imperial), "650 ft")
        XCTAssertEqual(CameraStatusText.radius(150 * 0.3048, units: .imperial), "150 ft")
        XCTAssertEqual(CameraStatusText.radius(1_650 * 0.3048, units: .imperial), "1,650 ft")
        XCTAssertEqual(CameraStatusText.radius(5, units: .imperial), "50 ft")
        XCTAssertEqual(CameraStatusText.radius(2_000, units: .imperial), "1.2 mi")
        XCTAssertEqual(CameraStatusText.radius(200, units: .metric), "200 m")
        XCTAssertEqual(CameraStatusText.radius(212, units: .metric), "200 m")
        XCTAssertEqual(CameraStatusText.radius(5, units: .metric), "25 m")
        XCTAssertEqual(CameraStatusText.radius(1_500, units: .metric), "1.5 km")
        XCTAssertNil(CameraStatusText.radius(0, units: .metric))
        XCTAssertNil(CameraStatusText.radius(.nan, units: .imperial))
        XCTAssertNil(CameraStatusText.radius(nil, units: .imperial))
        for step in DistanceSetting.alertRadius.scale(for: .imperial).steps {
            XCTAssertEqual(CameraStatusText.radius(step.stored, units: .imperial), step.label)
        }
        XCTAssertEqual(CameraStatusText.nearby(1), "1 camera nearby")
        XCTAssertEqual(CameraStatusText.nearby(3), "3 cameras nearby")
    }

    func testCompositionCarriesUnitsWithAndWithoutNavigation() {
        for units in DistanceUnits.allCases {
            for fields in [nil, navigation] {
                let state = LiveActivityContent.compose(camera: camera, navigation: fields, units: units)
                XCTAssertEqual(state.distanceUnits, units)
            }
        }
    }

    func testCameraOnlyCompositionLeavesEveryNavigationFieldAbsent() {
        let state = LiveActivityContent.compose(camera: camera, navigation: nil)

        XCTAssertEqual(state.nearbyCameraCount, 2)
        XCTAssertEqual(state.nearestCameraDistance, 180)
        XCTAssertEqual(state.nearestCameraBearing, 95)
        XCTAssertEqual(state.nearestCameraType, "alpr")
        XCTAssertTrue(state.isTracking)

        XCTAssertNil(state.nextManeuverCode)
        XCTAssertNil(state.nextManeuverInstruction)
        XCTAssertNil(state.distanceToNextTurnMeters)
        XCTAssertNil(state.eta)
        XCTAssertNil(state.isRerouting)
        XCTAssertFalse(state.hasNavigation)
    }

    /// The reason composition exists: `ContentState` is replaced wholesale, so a
    /// camera update that carried only camera fields would blank the turn.
    func testACameraUpdateCarriesTheTurnAlongWithIt() {
        let laterCamera = CameraActivityFields(
            nearbyCameraCount: 5,
            nearestCameraDistance: 40,
            nearestCameraBearing: 10,
            nearestCameraType: "speed_camera",
            isTracking: true
        )

        let state = LiveActivityContent.compose(camera: laterCamera, navigation: navigation)

        XCTAssertEqual(state.nearbyCameraCount, 5)
        XCTAssertEqual(state.nearestCameraType, "speed_camera")
        XCTAssertEqual(state.nextManeuverCode, ManeuverType.right.rawValue)
        XCTAssertEqual(state.nextManeuverInstruction, "Turn right onto Test Street")
        XCTAssertEqual(state.distanceToNextTurnMeters, 400)
        XCTAssertTrue(state.hasNavigation)
    }

    /// And the other way round: a turn must not blank the camera warning.
    func testATurnKeepsTheCameraWarningOnScreen() {
        var later = navigation
        later.distanceToNextTurnMeters = 120
        later.instruction = "Turn left onto Example Avenue"
        later.maneuverCode = ManeuverType.left.rawValue

        let state = LiveActivityContent.compose(camera: camera, navigation: later)

        XCTAssertEqual(state.nearbyCameraCount, 2)
        XCTAssertEqual(state.nearestCameraDistance, 180)
        XCTAssertEqual(state.nearestCameraType, "alpr")
        XCTAssertEqual(state.distanceToNextTurnMeters, 120)
    }

    func testReroutingIsAbsentRatherThanFalseWhenNotNavigating() {
        var rerouting = navigation
        rerouting.isRerouting = true

        XCTAssertNil(LiveActivityContent.compose(camera: camera, navigation: nil).isRerouting)
        XCTAssertEqual(
            LiveActivityContent.compose(camera: camera, navigation: navigation).isRerouting,
            false
        )
        XCTAssertEqual(
            LiveActivityContent.compose(camera: camera, navigation: rerouting).isRerouting,
            true
        )
    }

    // MARK: - Throttle

    func testTheFirstUpdateOfATripIsAlwaysPushed() {
        var throttle = NavigationUpdateThrottle()

        XCTAssertTrue(throttle.shouldPush(navigation, units: .imperial))
        XCTAssertFalse(throttle.shouldPush(navigation, units: .imperial))
    }

    func testANewInstructionIsAlwaysPushed() {
        var throttle = NavigationUpdateThrottle()
        XCTAssertTrue(throttle.shouldPush(navigation, units: .imperial))

        var next = navigation
        next.instruction = "Turn left onto Example Avenue"
        next.maneuverCode = ManeuverType.left.rawValue

        XCTAssertTrue(throttle.shouldPush(next, units: .imperial))
    }

    /// The distance is pushed on exactly the update where the drawn text
    /// changes, and on no other: the Live Activity never shows a stale number
    /// once a new one would read differently, and never spends an update on
    /// one that reads the same. With the old 50 m buckets the card kept
    /// "6.0 mi" for up to 50 m after CarPlay's card read "5.9 mi".
    func testADistanceIsPushedExactlyWhenItsDrawnTextChanges() {
        for units in DistanceUnits.allCases {
            var throttle = NavigationUpdateThrottle()
            var shown: String?
            var meters = 16_000.0
            while meters >= 0 {
                let text = units.turnDistanceText(meters)
                XCTAssertEqual(throttle.shouldPush(withDistance: meters, units: units), text != shown,
                               "\(units) at \(meters) m: on screen \(shown ?? "nothing"), now \(text)")
                shown = text
                meters -= 7
            }
        }
    }

    /// Far from the turn the drawn text changes every tenth of a mile, so a
    /// six-mile step costs about sixty distance updates where 50 m buckets
    /// spent about two hundred.
    func testFarOutTheTextThrottleSpendsFewerUpdatesThanBuckets() {
        var throttle = NavigationUpdateThrottle()
        var pushes = 0
        var meters = 9_700.0
        while meters >= 300 {
            if throttle.shouldPush(withDistance: meters, units: .imperial) { pushes += 1 }
            meters -= 1
        }
        XCTAssertLessThanOrEqual(pushes, 60)
        XCTAssertGreaterThanOrEqual(pushes, 55)
    }

    func testTheDistanceTextIsTheWidgetsText() {
        XCTAssertEqual(NavigationUpdateThrottle.distanceText(forMeters: 9_495, units: .imperial),
                       DistanceUnits.imperial.turnDistanceText(9_495))
        XCTAssertEqual(NavigationUpdateThrottle.distanceText(forMeters: -5, units: .metric),
                       DistanceUnits.metric.turnDistanceText(0))
        XCTAssertNil(NavigationUpdateThrottle.distanceText(forMeters: nil, units: .imperial))
        XCTAssertNil(NavigationUpdateThrottle.distanceText(forMeters: .nan, units: .imperial))
    }

    func testAChangeOfUnitsIsPushed() {
        var throttle = NavigationUpdateThrottle()
        XCTAssertTrue(throttle.shouldPush(withDistance: 9_495, units: .imperial))
        XCTAssertFalse(throttle.shouldPush(withDistance: 9_495, units: .imperial))
        XCTAssertTrue(throttle.shouldPush(withDistance: 9_495, units: .metric))
    }

    func testANewArrivalMinuteIsPushed() {
        var throttle = NavigationUpdateThrottle()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        XCTAssertTrue(throttle.shouldPush(withETA: base))

        XCTAssertFalse(throttle.shouldPush(withETA: base.addingTimeInterval(20)))
        XCTAssertTrue(throttle.shouldPush(withETA: base.addingTimeInterval(90)))
    }

    func testAnArrivalTimeAppearingOrGoingAwayIsPushed() {
        var throttle = NavigationUpdateThrottle()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        XCTAssertTrue(throttle.shouldPush(withETA: nil))

        XCTAssertTrue(throttle.shouldPush(withETA: base))
        XCTAssertTrue(throttle.shouldPush(withETA: nil))
    }

    /// The reroute spinner is the one thing a driver watches for when the route
    /// stops making sense, so it never waits for a bucket.
    func testTheRerouteFlagIsPushedBothWays() {
        var throttle = NavigationUpdateThrottle()
        XCTAssertTrue(throttle.shouldPush(navigation, units: .imperial))

        var rerouting = navigation
        rerouting.isRerouting = true
        XCTAssertTrue(throttle.shouldPush(rerouting, units: .imperial))
        XCTAssertFalse(throttle.shouldPush(rerouting, units: .imperial))
        XCTAssertTrue(throttle.shouldPush(navigation, units: .imperial))
    }

    func testResettingForgetsWhatIsOnScreen() {
        var throttle = NavigationUpdateThrottle()
        XCTAssertTrue(throttle.shouldPush(navigation, units: .imperial))
        XCTAssertFalse(throttle.shouldPush(navigation, units: .imperial))

        throttle.reset()

        XCTAssertTrue(throttle.shouldPush(navigation, units: .imperial))
    }

    /// A newly requested activity carries its first fields in the request
    /// itself, so the throttle has to be told rather than pushed through.
    func testRecordingAPushMadeElsewhereSuppressesTheNextIdenticalOne() {
        var throttle = NavigationUpdateThrottle()

        throttle.recordPush(of: navigation, units: .imperial)

        XCTAssertFalse(throttle.shouldPush(navigation, units: .imperial))
    }

    // MARK: - Feed

    func testTheSpinnerIsPushedAtOnceAndCarriedByEveryPayload() {
        var feed = NavigationActivityFeed()
        XCTAssertTrue(feed.receive(navigation, units: .imperial))

        XCTAssertTrue(feed.setRerouting(true, units: .imperial))
        XCTAssertEqual(feed.fields?.isRerouting, true)

        // Instructions that arrive meanwhile keep it.
        XCTAssertFalse(feed.receive(navigation, units: .imperial))
        XCTAssertEqual(feed.fields?.isRerouting, true)
    }

    /// After a reroute the turn held is the old route's. Taking the spinner
    /// away on its own would put that turn and its distance back on screen
    /// while CarPlay's card shows the new route's maneuver, so the spinner
    /// stays until the next instruction, which brings the new turn with it.
    func testEndingARerouteWaitsForTheNextInstructionInsteadOfShowingTheOldTurn() {
        var feed = NavigationActivityFeed()
        XCTAssertTrue(feed.receive(navigation, units: .imperial))
        XCTAssertTrue(feed.setRerouting(true, units: .imperial))

        XCTAssertFalse(feed.setRerouting(false, units: .imperial), "the old turn was pushed without the spinner")
        XCTAssertEqual(feed.fields?.isRerouting, true, "a camera update would have shown the old turn")
        XCTAssertEqual(feed.fields?.instruction, navigation.instruction)

        var newRoute = navigation
        newRoute.instruction = "Turn left onto Example Avenue"
        newRoute.distanceToNextTurnMeters = 9_495
        XCTAssertTrue(feed.receive(newRoute, units: .imperial))
        XCTAssertEqual(feed.fields?.isRerouting, false)
        XCTAssertEqual(feed.fields?.instruction, newRoute.instruction)
    }

    /// The same next instruction, unchanged, is still pushed: what is on
    /// screen is the spinner.
    func testTheFirstInstructionAfterARerouteIsPushedEvenWhenItIsTheSameTurn() {
        var feed = NavigationActivityFeed()
        XCTAssertTrue(feed.receive(navigation, units: .imperial))
        XCTAssertTrue(feed.setRerouting(true, units: .imperial))
        XCTAssertFalse(feed.setRerouting(false, units: .imperial))

        XCTAssertTrue(feed.receive(navigation, units: .imperial))
        XCTAssertEqual(feed.fields?.isRerouting, false)
    }

    func testTheSpinnerWithNoTurnYetHasNothingToPush() {
        var feed = NavigationActivityFeed()
        XCTAssertFalse(feed.setRerouting(true, units: .imperial))
        XCTAssertNil(feed.fields)
        XCTAssertTrue(feed.receive(navigation, units: .imperial))
        XCTAssertEqual(feed.fields?.isRerouting, true)
    }

    func testResettingTheFeedEndsTheTrip() {
        var feed = NavigationActivityFeed()
        XCTAssertTrue(feed.receive(navigation, units: .imperial))
        XCTAssertTrue(feed.setRerouting(true, units: .imperial))

        feed.reset()

        XCTAssertNil(feed.fields)
        XCTAssertFalse(feed.rerouting)
        XCTAssertTrue(feed.receive(navigation, units: .imperial))
        XCTAssertEqual(feed.fields?.isRerouting, false)
    }
}

private extension NavigationUpdateThrottle {

    mutating func shouldPush(withDistance meters: Double, units: DistanceUnits = .imperial) -> Bool {
        var fields = NavigationActivityFields(
            maneuverCode: ManeuverType.right.rawValue,
            instruction: "Turn right onto Test Street",
            eta: Date(timeIntervalSinceReferenceDate: 800_000_000)
        )
        fields.distanceToNextTurnMeters = meters
        return shouldPush(fields, units: units)
    }

    mutating func shouldPush(withETA eta: Date?) -> Bool {
        var fields = NavigationActivityFields(
            maneuverCode: ManeuverType.right.rawValue,
            instruction: "Turn right onto Test Street",
            distanceToNextTurnMeters: 400
        )
        fields.eta = eta
        return shouldPush(fields, units: .imperial)
    }
}
