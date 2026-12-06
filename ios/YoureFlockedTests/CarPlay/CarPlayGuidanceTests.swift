import CarPlay
import CoreLocation
import UIKit
import XCTest
@preconcurrency import FerrostarCoreFFI
@testable import YoureFlocked

/// The pure half of CarPlay guidance. Text is invented; positions are
/// synthetic offsets from null island.
@MainActor
final class CarPlayGuidanceTests: XCTestCase {

    private func content(_ text: String, _ type: FerrostarCoreFFI.ManeuverType?, _ modifier: ManeuverModifier?,
                         exits: [String] = []) -> VisualInstructionContent {
        VisualInstructionContent(text: text, maneuverType: type, maneuverModifier: modifier,
                                 roundaboutExitDegrees: nil, laneInfo: nil, exitNumbers: exits)
    }

    // MARK: - Instructions

    func testVariantsAreLongestFirstLikeApplesExample() {
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: "Example Avenue", secondary: nil, label: "Turn right"),
                       ["Turn right onto Example Avenue", "Example Avenue", "Turn right"])
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: "Test City", secondary: "Test Road", label: "Keep left",
                                                           preposition: "toward"),
                       ["Keep left toward Test City \u{00B7} Test Road", "Test City", "Keep left"])
        // Length alone decides the order after the full one.
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: "A1", secondary: nil, label: "Keep right"),
                       ["Keep right onto A1", "Keep right", "A1"])
    }

    func testSentencesAndEmptyTextFallBackToTheAction() {
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: "Turn right.", secondary: nil, label: "Turn right"), ["Turn right"])
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: "You have arrived at your destination.", secondary: nil, label: "Arrive"),
                       ["You have arrived at your destination", "Arrive"])
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: "  ", secondary: "", label: "Turn left"), ["Turn left"])
        XCTAssertEqual(CarPlayGuidance.instructionVariants(text: nil, secondary: nil, label: "Turn left"), ["Turn left"])
        XCTAssertEqual(CarPlayGuidance.preposition(for: .offRamp), "toward")
        XCTAssertEqual(CarPlayGuidance.preposition(for: .arrive), "at")
        XCTAssertEqual(CarPlayGuidance.preposition(for: .turn), "onto")
    }

    func testManeuverUsesThePhonesSymbolAndExitNumbers() {
        let maneuver = CarPlayGuidance.maneuver(content: content("Test Road", .offRamp, .slightRight, exits: ["12B"]),
                                                roadAfter: "Test Road", fallback: "Continue")
        XCTAssertEqual(maneuver.symbolName, ManeuverType.exitRight.symbolName)
        XCTAssertEqual(maneuver.exitLabel, "Exit 12B")
        XCTAssertEqual(maneuver.maneuverType, .highwayOffRampRight)
        XCTAssertEqual(maneuver.junctionType, .intersection)
        XCTAssertEqual(maneuver.trafficSide, .right)
        XCTAssertEqual(maneuver.roadFollowingVariants, ["Test Road"])
        XCTAssertEqual(maneuver.instructionVariants, ["Take the exit on the right toward Test Road", ManeuverType.exitRight.displayLabel, "Test Road"])

        let missing = CarPlayGuidance.maneuver(content: nil, fallback: "Head out")
        XCTAssertEqual(missing.instructionVariants, ["Head out"])
        XCTAssertNil(missing.exitLabel)
        XCTAssertEqual(missing.roadFollowingVariants, [])
    }

    func testExitLabel() {
        XCTAssertNil(CarPlayGuidance.exitLabel([]))
        XCTAssertNil(CarPlayGuidance.exitLabel([" "]))
        XCTAssertEqual(CarPlayGuidance.exitLabel(["4", "5A"]), "Exit 4, 5A")
    }

    // MARK: - Cluster Metadata

    func testClusterManeuverTypes() {
        typealias T = FerrostarCoreFFI.ManeuverType
        let cases: [(T?, ManeuverModifier?, UInt8?, CPManeuverType)] = [
            (.turn, .right, nil, .rightTurn),
            (.turn, .sharpLeft, nil, .sharpLeftTurn),
            (.turn, .uTurn, nil, .uTurn),
            (.continue, .straight, nil, .followRoad),
            (.newName, nil, nil, .straightAhead),
            (.depart, nil, nil, .startRoute),
            (.arrive, .left, nil, .arriveAtDestinationLeft),
            (.arrive, nil, nil, .arriveAtDestination),
            (.offRamp, .left, nil, .highwayOffRampLeft),
            (.offRamp, nil, nil, .offRamp),
            (.onRamp, .right, nil, .onRamp),
            (.fork, .right, nil, .keepRight),
            (.endOfRoad, .left, nil, .leftTurnAtEnd),
            (.roundabout, .right, 3, .roundaboutExit3),
            (.roundabout, .right, nil, .enterRoundabout),
            (.roundabout, .right, 20, .enterRoundabout),
            (.exitRoundabout, .right, nil, .exitRoundabout),
            (nil, nil, nil, .noTurn),
        ]
        for (type, modifier, exit, expected) in cases {
            XCTAssertEqual(CarPlayGuidance.cpManeuverType(type: type, modifier: modifier, roundaboutExit: exit), expected,
                           "\(String(describing: type)) \(String(describing: modifier)) \(String(describing: exit))")
        }
        XCTAssertEqual(CarPlayGuidance.roundaboutExitType(19), .roundaboutExit19)
        XCTAssertEqual(CarPlayGuidance.junctionType(.rotary), .roundabout)
        XCTAssertEqual(CarPlayGuidance.junctionType(.turn), .intersection)
    }

    func testManeuverStateRunsContinueInitialPrepareExecute() {
        // A five-mile step: the phone's first countdown is at two miles.
        let long = 5 * GuidancePromptSchedule.metersPerMile
        let twoMiles = 2 * GuidancePromptSchedule.metersPerMile
        XCTAssertEqual(CarPlayGuidance.continueThreshold(stepLength: long, units: .imperial), twoMiles, accuracy: 0.001)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: twoMiles + 100, stepLength: long, units: .imperial), .continue)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: twoMiles - 100, stepLength: long, units: .imperial), .initial)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: 501, stepLength: long, units: .imperial), .initial)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: 400, stepLength: long, units: .imperial), .prepare)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: 50, stepLength: long, units: .imperial), .execute)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: .nan, stepLength: long, units: .imperial), .execute)
        // Metric: the first countdown for a 5 km step is 2 km.
        XCTAssertEqual(CarPlayGuidance.continueThreshold(stepLength: 5_000, units: .metric), 2_000)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: 2_100, stepLength: 5_000, units: .metric), .continue)
        // A step with no countdown of its own (too short for even the short
        // approach) uses 2 km, and the threshold never falls inside prepare.
        XCTAssertEqual(CarPlayGuidance.continueThreshold(stepLength: 100, units: .imperial), CarPlayGuidance.continueFallback)
        XCTAssertEqual(CarPlayGuidance.continueThreshold(stepLength: 300, units: .imperial), CarPlayGuidance.prepareDistance)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: 2_500, stepLength: 100, units: .imperial), .continue)
        XCTAssertEqual(CarPlayGuidance.maneuverState(distanceToManeuver: 1_500, stepLength: 100, units: .imperial), .initial)
    }

    // MARK: - Route Order

    func testManeuversAndLaneStripsAreAddedInRouteOrder() {
        XCTAssertEqual(CarPlayGuidance.chronologicalItems(stepCount: 4, laneSteps: [2, 0]),
                       [.maneuver(step: 0), .lanes(step: 0), .maneuver(step: 1), .maneuver(step: 2), .lanes(step: 2), .maneuver(step: 3)])
        XCTAssertEqual(CarPlayGuidance.chronologicalItems(stepCount: 0, laneSteps: [1]), [])
    }

    func testLaneGuidancesAreInStepOrderFromEachStepsFirstLaneBanner() {
        let a = [LaneInfo(active: true, directions: ["left"], activeDirection: "left")]
        let b = [LaneInfo(active: false, directions: ["straight"], activeDirection: nil),
                 LaneInfo(active: true, directions: ["right"], activeDirection: "right")]
        let planned = CarPlayGuidance.plannedLanes([
            [nil],
            [nil, b, a],   // the first banner with lanes wins
            [],
            [[], a],       // an empty lane list is no lanes
            [nil],
        ])
        XCTAssertEqual(planned.map(\.step), [1, 3])
        XCTAssertEqual(planned.map(\.lanes), [b, a])
    }

    // MARK: - Session State Machine

    private typealias Machine = CarPlayGuidanceMachine
    private let routeA = Machine.RouteIdentity(points: 40, steps: 6, distance: 2_000)
    private let routeB = Machine.RouteIdentity(points: 55, steps: 7, distance: 2_300)

    private func guidance(active: Bool = true, arrived: Bool = false, rerouting: Bool = false,
                          route: Machine.RouteIdentity? = nil, state: Bool = true) -> Machine.Guidance {
        .init(active: active, arrived: arrived, rerouting: rerouting, route: active ? (route ?? routeA) : nil, hasState: state)
    }

    private func car(_ navigating: Bool, installed: Machine.RouteIdentity? = nil, paused: Bool = false) -> Machine.Car {
        .init(navigating: navigating, installed: navigating ? (installed ?? routeA) : nil, paused: paused)
    }

    func testGuidanceStartingBeginsOnceAndThenUpdates() {
        // The phone starts guidance; Ferrostar hasn't published a state yet.
        XCTAssertEqual(Machine.commands(guidance: guidance(state: false), car: car(false)), [.begin])
        // No second begin while the car's session runs, with or without state.
        XCTAssertEqual(Machine.commands(guidance: guidance(state: false), car: car(true)), [])
        XCTAssertEqual(Machine.commands(guidance: guidance(), car: car(true)), [.update])
        XCTAssertEqual(Machine.commands(guidance: guidance(active: false), car: car(false)), [])
    }

    func testConnectingMidTripBeginsAndShowsTheCurrentState() {
        XCTAssertEqual(Machine.commands(guidance: guidance(), car: car(false)), [.begin, .update])
        // Mid-reroute: begin, then show the reroute.
        XCTAssertEqual(Machine.commands(guidance: guidance(rerouting: true), car: car(false)), [.begin, .pauseForRerouting])
    }

    func testEndOnThePhoneCancels() {
        XCTAssertEqual(Machine.commands(guidance: guidance(active: false), car: car(true)), [.cancel])
    }

    func testEndOnTheCarLeavesNothingToDo() {
        // `endFromCar` cancels and forgets the car's session before stopping
        // the controller, so the stopped controller finds no session.
        XCTAssertEqual(Machine.commands(guidance: guidance(active: false), car: car(false)), [])
    }

    func testArrivalFinishesRatherThanCancels() {
        XCTAssertEqual(Machine.commands(guidance: guidance(active: false, arrived: true), car: car(true)), [.finish])
        // A summary left from an earlier trip doesn't finish anything.
        XCTAssertEqual(Machine.commands(guidance: guidance(active: false, arrived: true), car: car(false)), [])
    }

    func testReroutePausesThenResumesWithTheNewRoute() {
        XCTAssertEqual(Machine.commands(guidance: guidance(rerouting: true), car: car(true)), [.pauseForRerouting])
        // Paused and still rerouting: nothing more.
        XCTAssertEqual(Machine.commands(guidance: guidance(rerouting: true), car: car(true, paused: true)), [])
        // The new route arrives.
        XCTAssertEqual(Machine.commands(guidance: guidance(route: routeB), car: car(true, paused: true)), [.reroute, .update])
        // A new route without a pause first still goes through reroute.
        XCTAssertEqual(Machine.commands(guidance: guidance(route: routeB, state: false), car: car(true)), [.reroute])
    }

    func testAFailedRerouteResumesOnTheOldRoute() {
        XCTAssertEqual(Machine.commands(guidance: guidance(), car: car(true, paused: true)), [.resume, .update])
        XCTAssertEqual(Machine.commands(guidance: guidance(state: false), car: car(true, paused: true)), [.resume])
    }

    func testRouteIdentityIsCheap() {
        XCTAssertEqual(routeA, Machine.RouteIdentity(points: 40, steps: 6, distance: 2_000))
        XCTAssertNotEqual(routeA, routeB)
    }

    // MARK: - Lanes

    func testLanesKeepTheHighlightedAngleOutOfTheRest() {
        let lanes = CarPlayGuidance.lanes([
            LaneInfo(active: false, directions: ["left"], activeDirection: nil),
            LaneInfo(active: true, directions: ["straight", "right"], activeDirection: "right"),
            LaneInfo(active: true, directions: ["straight"], activeDirection: nil),
            LaneInfo(active: false, directions: ["mystery"], activeDirection: nil),
        ])
        XCTAssertEqual(lanes, [
            .init(preferred: false, highlightedAngle: nil, angles: [-90]),
            .init(preferred: true, highlightedAngle: 90, angles: [0]),
            .init(preferred: true, highlightedAngle: 0, angles: []),
            .init(preferred: false, highlightedAngle: nil, angles: [0]),
        ])
        for lane in lanes {
            if let highlighted = lane.highlightedAngle { XCTAssertFalse(lane.angles.contains(highlighted)) }
            for angle in lane.angles + [lane.highlightedAngle ?? 0] { XCTAssertTrue((-180...180).contains(angle)) }
        }
    }

    func testLaneAnglesAndArrows() {
        XCTAssertEqual(CarPlayGuidance.laneAngle("uturn"), -180)
        XCTAssertEqual(CarPlayGuidance.laneAngle("slight right"), 45)
        XCTAssertEqual(CarPlayGuidance.laneAngle("Sharp Left"), -135)
        XCTAssertNil(CarPlayGuidance.laneAngle(""))
        let arrows = [-180.0, -135, -90, -45, 0, 45, 90, 135].map {
            CarPlayGuidance.laneSymbolName(.init(preferred: true, highlightedAngle: $0, angles: []))
        }
        XCTAssertEqual(arrows, ["arrow.uturn.left", "arrow.turn.left.down", "arrow.turn.up.left", "arrow.up.left",
                                "arrow.up", "arrow.up.right", "arrow.turn.up.right", "arrow.turn.right.down"])
        for name in arrows { XCTAssertNotNil(UIImage(systemName: name), name) }
    }

    // MARK: - Slots

    func testThenAppearsOnlyWhenTheNextManeuverComesSoon() {
        // Steps: 900 m, 120 m, 2 km, arrival.
        let distances = [900.0, 120, 2000, 0]
        let soon = CarPlayGuidance.slots(completed: 0, stepDistances: distances, lanes: nil, units: .imperial)
        XCTAssertEqual(soon, .init(step: 0, lanes: nil, then: 1))
        let far = CarPlayGuidance.slots(completed: 1, stepDistances: distances, lanes: nil, units: .imperial)
        XCTAssertNil(far.then)
        // The arrival step has no banner, so it is never "Then".
        XCTAssertNil(CarPlayGuidance.slots(completed: 2, stepDistances: distances, lanes: nil, units: .imperial).then)
        XCTAssertEqual(CarPlayGuidance.slots(completed: 9, stepDistances: distances, lanes: nil, units: .imperial).step, 3)
    }

    func testThenUsesThePhonesShortStepLine() {
        XCTAssertEqual(CarPlayGuidance.thenThreshold(.imperial), GuidancePromptSchedule.metersPerMile / 4, accuracy: 0.001)
        XCTAssertEqual(CarPlayGuidance.thenThreshold(.metric), 200)
        XCTAssertTrue(CarPlayGuidance.isClose(300, units: .imperial))
        XCTAssertFalse(CarPlayGuidance.isClose(300, units: .metric))
        XCTAssertFalse(CarPlayGuidance.isClose(.nan, units: .imperial))
    }

    func testLanesTakeTheSecondSlotOnlyWhenThereAreSome() {
        let lanes = [LaneInfo(active: true, directions: ["left"], activeDirection: "left")]
        XCTAssertEqual(CarPlayGuidance.slots(completed: 0, stepDistances: [100, 0], lanes: lanes, units: .imperial).lanes, lanes)
        XCTAssertNil(CarPlayGuidance.slots(completed: 0, stepDistances: [100, 0], lanes: [], units: .imperial).lanes)
    }

    // MARK: - Estimates

    func testEstimatesAreCleanedAndTripTimeNeverReadsZero() {
        XCTAssertEqual(CarPlayGuidance.clean(-4), 0)
        XCTAssertEqual(CarPlayGuidance.clean(.infinity), 0)
        XCTAssertEqual(CarPlayGuidance.clean(.nan), 0)
        XCTAssertEqual(CarPlayGuidance.clean(12), 12)
        XCTAssertEqual(CarPlayGuidance.tripSeconds(0), 60)
        XCTAssertEqual(CarPlayGuidance.tripSeconds(.nan), 60)
        XCTAssertEqual(CarPlayGuidance.tripSeconds(-10), 60)
        XCTAssertEqual(CarPlayGuidance.tripSeconds(125), 125)
    }

    func testDistancesUseTheUsersUnitsWithFerrostarsRounding() {
        XCTAssertEqual(CarPlayGuidance.displayDistance(100, units: .imperial), Measurement(value: 350, unit: UnitLength.feet))
        XCTAssertEqual(CarPlayGuidance.displayDistance(10, units: .imperial), Measurement(value: 35, unit: UnitLength.feet))
        XCTAssertEqual(CarPlayGuidance.displayDistance(GuidancePromptSchedule.metersPerMile, units: .imperial),
                       Measurement(value: 1, unit: UnitLength.miles))
        XCTAssertEqual(CarPlayGuidance.displayDistance(GuidancePromptSchedule.metersPerMile * 14.4, units: .imperial),
                       Measurement(value: 14, unit: UnitLength.miles))
        XCTAssertEqual(CarPlayGuidance.displayDistance(640, units: .metric), Measurement(value: 600, unit: UnitLength.meters))
        XCTAssertEqual(CarPlayGuidance.displayDistance(2_360, units: .metric), Measurement(value: 2.4, unit: UnitLength.kilometers))
        XCTAssertEqual(CarPlayGuidance.displayDistance(-5, units: .metric), Measurement(value: 0, unit: UnitLength.meters))
    }

    func testEstimatesChangeOnlyWhenWhatTheyShowChanges() {
        let a = CarPlayGuidance.tripKey(distance: 10_000, seconds: 600, units: .imperial)
        let b = CarPlayGuidance.tripKey(distance: 9_990, seconds: 595, units: .imperial)
        let c = CarPlayGuidance.tripKey(distance: 9_990, seconds: 540, units: .imperial)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(CarPlayGuidance.tripKey(distance: 5, seconds: 2, units: .imperial).minutes, 1)
        let near = CarPlayGuidance.stepKey(distance: 120, seconds: 10, units: .imperial)
        XCTAssertNotEqual(near, CarPlayGuidance.stepKey(distance: 60, seconds: 10, units: .imperial))
        XCTAssertEqual(near, CarPlayGuidance.stepKey(distance: 119, seconds: 9, units: .imperial))
    }

    /// The trip estimates' camera detail: the cameras left on the route,
    /// in the route choices' words, nothing until they are known.
    func testTheCameraDetailCountsTheCamerasLeft() throws {
        XCTAssertNil(CarPlayGuidance.cameraDetail(camerasAhead: nil))
        XCTAssertEqual(CarPlayGuidance.cameraDetail(camerasAhead: 3)?.text, "3 cameras")
        XCTAssertEqual(CarPlayGuidance.cameraDetail(camerasAhead: 1)?.text, "1 camera")
        let none = try XCTUnwrap(CarPlayGuidance.cameraDetail(camerasAhead: 0))
        XCTAssertEqual(none.text, "No cameras")
        XCTAssertFalse(none.tinted)
        XCTAssertTrue(try XCTUnwrap(CarPlayGuidance.cameraDetail(camerasAhead: 2)).tinted)
        XCTAssertNotEqual(CarPlayGuidance.cameraDetail(camerasAhead: 2), CarPlayGuidance.cameraDetail(camerasAhead: 1),
                          "a passed camera sends the estimates again")
        XCTAssertNotNil(UIImage(systemName: CarPlayGuidance.CameraDetail.symbolName))
    }

    /// XCTest runs `@available` test methods on older runtimes too, so the
    /// check has to be inside: on iOS 26 this API is absent and the call crashes.
    func testTheCameraDetailIsACustomRouteDetail() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("CPTravelEstimates.routeDetails needs iOS 27") }
        let detail = CPRouteDetail(symbolName: CarPlayGuidance.CameraDetail.symbolName, value: "3 cameras")
        detail.symbolTintColor = .systemRed
        let estimates = CPTravelEstimates(distanceRemaining: Measurement(value: 5, unit: UnitLength.miles),
                                          distanceRemainingToDisplay: Measurement(value: 5, unit: UnitLength.miles),
                                          timeRemaining: 600, routeDetails: [detail])
        XCTAssertEqual(estimates.routeDetails.count, 1)
    }

    // MARK: - Appearance

    func testGuidanceColoursFollowTheCar() {
        XCTAssertEqual(CarPlayGuidanceAppearance.backgroundColor(for: .dark), .black)
        XCTAssertEqual(CarPlayGuidanceAppearance.backgroundColor(for: .light), .white)
        XCTAssertEqual(CarPlayGuidanceAppearance.tripEstimateStyle(for: .dark), .dark)
        XCTAssertEqual(CarPlayGuidanceAppearance.tripEstimateStyle(for: .light), .light)
        XCTAssertEqual(CarPlayGuidanceAppearance.tripEstimateStyle(for: .unspecified), .light)
    }

    // MARK: - Buttons And Bar

    func testGuidanceMapButtonsAreApplesGuidanceSet() {
        XCTAssertEqual(CarPlayMapButton.visible(following: true, panning: false, navigating: true), [.zoomIn, .zoomOut, .framing, .pan])
        XCTAssertEqual(CarPlayMapButton.visible(following: false, panning: false, navigating: true), [.zoomIn, .zoomOut, .recenter, .pan])
        XCTAssertEqual(CarPlayMapButton.visible(following: true, panning: true, navigating: true), [.zoomIn, .zoomOut])
        // Browsing is unchanged.
        XCTAssertEqual(CarPlayMapButton.visible(following: true, panning: false), [.zoomIn, .zoomOut, .orientation, .pan])
        for framing in [NavigationMapFraming.detailed, .overview] {
            XCTAssertNotNil(CarPlayMapButton.framing.image(orientation: .headingUp, framing: framing))
        }
        XCTAssertNotEqual(CarPlayMapButton.framing.symbolName(orientation: .headingUp, framing: .detailed),
                          CarPlayMapButton.framing.symbolName(orientation: .headingUp, framing: .overview))
    }

    func testGuidanceBarIsVoiceAndEnd() {
        XCTAssertEqual(CarPlayNavigationBar.leadingButtons(panning: false, navigating: true), [.voice])
        XCTAssertEqual(CarPlayNavigationBar.trailingButtons(panning: false, navigating: true), [.end])
        XCTAssertEqual(CarPlayNavigationBar.trailingButtons(panning: true, navigating: true), [.done])
        XCTAssertEqual(CarPlayNavigationBar.Button.end.title, "End")
        #if DEBUG
        XCTAssertEqual(CarPlayNavigationBar.leadingButtons(panning: false), [.simulate])
        XCTAssertEqual(CarPlayNavigationBar.Button.simulate.title, "Simulate")
        #endif
    }

    func testVoiceButtonShowsThePhonesThreeStates() {
        XCTAssertEqual(CarPlayVoiceButton.symbolName(mode: .all, voiceEnabled: true), "speaker.wave.2.fill")
        XCTAssertEqual(CarPlayVoiceButton.symbolName(mode: .camerasOnly, voiceEnabled: true), "speaker.badge.exclamationmark.fill")
        XCTAssertEqual(CarPlayVoiceButton.symbolName(mode: .muted, voiceEnabled: true), "speaker.slash.fill")
        for mode in [TripVoiceMode.all, .camerasOnly, .muted] {
            XCTAssertEqual(CarPlayVoiceButton.symbolName(mode: mode, voiceEnabled: false), "speaker.slash.fill")
            XCTAssertEqual(CarPlayVoiceButton.symbolName(mode: mode, voiceEnabled: true), mode.symbolName(voiceEnabled: true),
                           "the car and the phone draw the same symbol")
            XCTAssertNotNil(UIImage(systemName: mode.symbolName(voiceEnabled: true)))
        }
        XCTAssertFalse(CarPlayVoiceButton.isEnabled(voiceEnabled: false))
    }

    func testLaneManeuverIsSymbolOnlyAndOnlyTurnsBecomeBanners() {
        let lanes = CPManeuver()
        lanes.userInfo = CarPlayGuidanceSession.ManeuverRole.lanes.rawValue
        let turn = CPManeuver()
        turn.userInfo = CarPlayGuidanceSession.ManeuverRole.primary.rawValue
        XCTAssertEqual(CarPlayGuidanceSession.displayStyle(for: lanes), .symbolOnly)
        XCTAssertEqual(CarPlayGuidanceSession.displayStyle(for: turn), .leadingSymbol)
        XCTAssertFalse(CarPlayGuidanceSession.showsNotification(for: lanes))
        XCTAssertTrue(CarPlayGuidanceSession.showsNotification(for: turn))
    }

    // MARK: - Images

    func testImagesHaveLightAndDarkVariantsAtApplesSizes() throws {
        let symbol = try XCTUnwrap(CarPlayManeuverImages.symbol("arrow.turn.up.right", scale: 2))
        XCTAssertEqual(symbol.size, CarPlayManeuverImages.symbolSize)
        let dark = try XCTUnwrap(symbol.imageAsset?.image(with: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertFalse(dark === symbol)
        let strip = try XCTUnwrap(CarPlayManeuverImages.laneStrip(
            CarPlayGuidance.lanes([LaneInfo(active: true, directions: ["left"], activeDirection: "left"),
                                   LaneInfo(active: false, directions: ["straight"], activeDirection: nil)]), scale: 2))
        XCTAssertEqual(strip.size, CarPlayManeuverImages.laneStripSize)
        XCTAssertNil(CarPlayManeuverImages.laneStrip([], scale: 2))
        let badge = try XCTUnwrap(CarPlayManeuverImages.exitBadge("Exit 12B", scale: 2))
        XCTAssertLessThanOrEqual(badge.size.width, CarPlayManeuverImages.attachmentMaximum.width)
        XCTAssertLessThanOrEqual(badge.size.height, CarPlayManeuverImages.attachmentMaximum.height)
    }

    // MARK: - Overview

    func testOverviewFramesEveryPointNorthUp() throws {
        // A 2 km by 1 km box of synthetic points.
        let points = [CLLocationCoordinate2D(latitude: 0, longitude: 0),
                      CLLocationCoordinate2D(latitude: 1_000 / 111_320, longitude: 2_000 / 111_320)]
        let visible = CGSize(width: 376, height: 255)
        let camera = try XCTUnwrap(NavigationCameraControls.overviewCamera(points: points, visibleSize: visible, viewHeight: 255))
        XCTAssertEqual(camera.center.latitude, 500 / 111_320, accuracy: 1e-6)
        XCTAssertEqual(camera.center.longitude, 1_000 / 111_320, accuracy: 1e-6)
        // The ground both sides need fits the visible area.
        let perPoint = NavigationCameraControls.metersPerPoint(distance: camera.distance, viewHeight: 255)
        XCTAssertGreaterThanOrEqual(perPoint * Double(visible.width), 2_000)
        XCTAssertGreaterThanOrEqual(perPoint * Double(visible.height), 1_000)

        XCTAssertNil(NavigationCameraControls.overviewCamera(points: [], visibleSize: visible, viewHeight: 255))
        let single = try XCTUnwrap(NavigationCameraControls.overviewCamera(points: [points[0]], visibleSize: visible, viewHeight: 255))
        XCTAssertEqual(single.distance, NavigationCameraControls.minimumOverviewDistance)
    }

    func testOverviewMovesOnlyForNoticeableChanges() {
        let old = (center: CLLocationCoordinate2D(latitude: 0, longitude: 0), distance: 4_000.0)
        XCTAssertTrue(NavigationCameraControls.overviewNeedsMove(from: nil, to: old))
        XCTAssertFalse(NavigationCameraControls.overviewNeedsMove(
            from: old, to: (CLLocationCoordinate2D(latitude: 100 / 111_320, longitude: 0), 4_100)))
        XCTAssertTrue(NavigationCameraControls.overviewNeedsMove(
            from: old, to: (CLLocationCoordinate2D(latitude: 600 / 111_320, longitude: 0), 4_000)))
        XCTAssertTrue(NavigationCameraControls.overviewNeedsMove(
            from: old, to: (CLLocationCoordinate2D(latitude: 0, longitude: 0), 3_000)))
    }

    // MARK: - Debug Simulate List

    #if DEBUG
    func testSimulateListMirrorsThePhonesControls() {
        let off = CarPlaySimulateList.sections(simulate: false, settings: .init(mph: 45, multiplier: 4))
        XCTAssertEqual(off.count, 3)
        XCTAssertEqual(off[0].rows.map(\.text), ["Simulate drive"])
        XCTAssertEqual(off[0].header, "Simulation changes apply on next Start.")
        XCTAssertEqual(off[1].rows.map(\.text), DebugDriveSimulationSettings.speeds.map { "\($0) mph" })
        XCTAssertEqual(off[2].rows.map(\.text), DebugDriveSimulationSettings.multipliers.map { "\($0)x" })
        XCTAssertEqual(off[1].rows.filter(\.checked).map(\.kind), [.speed(45)])
        XCTAssertEqual(off[2].rows.filter(\.checked).map(\.kind), [.multiplier(4)])
        // Speed and time are disabled while the switch is off, as on the phone.
        XCTAssertTrue((off[1].rows + off[2].rows).allSatisfy { !$0.enabled })
        let on = CarPlaySimulateList.sections(simulate: true, settings: .init())
        XCTAssertEqual(on[0].rows[0].detail, "On")
        XCTAssertTrue((on[1].rows + on[2].rows).allSatisfy(\.enabled))
    }

    func testSimulateRowsWriteThePhonesState() throws {
        let suite = "CarPlaySimulate-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = NavigationSessionController(
            locationManager: LocationManager(), cameraStore: CameraStore(), proximityEngine: ProximityAlertEngine(),
            liveActivityManager: LiveActivityManager(activityRequestsEnabled: false), routingService: ValhallaRoutingService())
        CarPlaySimulateList.select(.speed(55), session: session, defaults: defaults)
        CarPlaySimulateList.select(.multiplier(8), session: session, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: DebugDriveSimulationSettings.speedKey), 55)
        XCTAssertEqual(DebugDriveSimulationSettings.fromDefaults(defaults).multiplier, 8)
        XCTAssertFalse(session.simulateDrive)
        CarPlaySimulateList.select(.toggle, session: session, defaults: defaults)
        XCTAssertTrue(session.simulateDrive)
    }
    #endif
}
