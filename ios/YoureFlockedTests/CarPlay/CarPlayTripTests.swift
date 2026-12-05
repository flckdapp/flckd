import CoreLocation
import XCTest
@testable import YoureFlocked

/// Destination entry and trip previews on the car: the wording, the phases,
/// the bar and the list limits.
final class CarPlayTripTests: XCTestCase {

    private static let region = USStateBounds(id: "test-a", name: "Region A", minLat: -1, minLon: -1, maxLat: -0.1, maxLon: -0.1)

    // MARK: - Error wording

    /// Apple's guide: state the condition. Never send the driver to
    /// Settings, to a download, or to the phone.
    func testCarErrorTextStatesTheConditionOnly() {
        let errors: [TripPlanningError] = [
            .regionsNotDownloaded([Self.region]), .noOfflineRegion, .locationUnavailable, .invalidDestination,
            .placeNotFound, .placeLookupFailed(reason: "Open Settings to allow it"), .searchUnavailable, .noRoute,
            .routingFailed(reason: "Download a region in Settings"),
        ]
        for error in errors {
            let titles = CarPlayTripText.errorTitles(error)
            XCTAssertFalse(titles.isEmpty, "\(error)")
            XCTAssertEqual(titles.last?.count, titles.map(\.count).min(), "the shortest comes last for \(error)")
            for title in titles {
                for banned in ["Settings", "phone", "Download ", "open ", "Open ", "Try ", "pick up"] {
                    XCTAssertFalse(title.contains(banned), "\"\(title)\" contains \"\(banned)\"")
                }
            }
        }
        XCTAssertEqual(CarPlayTripText.errorTitles(.noRoute), ["No route found"])
        XCTAssertEqual(CarPlayTripText.errorTitles(.noOfflineRegion).first,
                       "Offline routing data isn\u{2019}t downloaded for this area")
        XCTAssertEqual(CarPlayTripText.errorTitles(.regionsNotDownloaded([Self.region])).first,
                       "Offline routing data for Region A isn\u{2019}t downloaded")
    }

    func testRetryIsOfferedOnlyWhereAskingAgainCanHelp() {
        XCTAssertTrue(CarPlayTripText.offersRetry(.locationUnavailable))
        XCTAssertTrue(CarPlayTripText.offersRetry(.routingFailed(reason: "x")))
        for error: TripPlanningError in [.noRoute, .noOfflineRegion, .regionsNotDownloaded([Self.region]),
                                         .placeNotFound, .invalidDestination, .searchUnavailable,
                                         .placeLookupFailed(reason: "x")] {
            XCTAssertFalse(CarPlayTripText.offersRetry(error), "\(error)")
        }
    }

    func testStartFailureWording() {
        XCTAssertEqual(CarPlayTripText.startFailureTitles(RoutingError.engineUnavailable),
                       CarPlayTripText.errorTitles(.noOfflineRegion))
        XCTAssertEqual(CarPlayTripText.startFailureTitles(RoutingError.invalidResponse).first,
                       "Guidance couldn\u{2019}t start on this route")
    }

    // MARK: - Route choice text

    func testCameraCounts() {
        XCTAssertEqual(CarPlayTripText.cameraCount(0), "No cameras")
        XCTAssertEqual(CarPlayTripText.cameraCount(1), "1 camera")
        XCTAssertEqual(CarPlayTripText.cameraCount(4), "4 cameras")
    }

    func testThePicksTextLeadsWithTimeAndCameras() {
        let text = CarPlayTripText.choice(cameras: 2, time: "25 min", distance: "12 mi", road: "Test Road", level: .balanced,
                                          context: .pick(corridorCameras: 14, filterIsAll: true))
        XCTAssertEqual(text.summary, ["25 min \u{00B7} 2 cameras \u{00B7} 12 mi", "25 min \u{00B7} 2 cameras", "25 min"])
        XCTAssertEqual(text.additional, ["Via Test Road \u{00B7} Avoids 12 of 14 \u{00B7} Balanced avoidance",
                                         "Avoids 12 of 14 \u{00B7} Balanced avoidance", "Balanced avoidance"])
        XCTAssertEqual(text.selection, ["2 cameras \u{00B7} 25 min", "2 cameras"])
    }

    /// With a camera filter the corridor count covers types the driver
    /// hid, so "Avoids N of M" is left out, as on the phone.
    func testThePicksTextWithAFilterOrNoCamerasNearby() {
        let filtered = CarPlayTripText.choice(cameras: 0, time: "5 min", distance: "1 mi", road: nil, level: .max,
                                              context: .pick(corridorCameras: 9, filterIsAll: false))
        XCTAssertEqual(filtered.additional, ["Max avoidance"])
        XCTAssertEqual(filtered.summary.first, "5 min \u{00B7} No cameras \u{00B7} 1 mi")
        let none = CarPlayTripText.choice(cameras: 0, time: "5 min", distance: "1 mi", road: "A", level: .low,
                                          context: .pick(corridorCameras: 0, filterIsAll: true))
        XCTAssertEqual(none.additional, ["Via A \u{00B7} Low avoidance", "Low avoidance"])
    }

    /// An alternative's cameras can lie outside the plan's corridor, so it
    /// is compared with the pick, never given an "Avoids N of M".
    func testAnAlternativeIsComparedWithThePick() {
        let text = CarPlayTripText.choice(cameras: 3, time: "21 min", distance: "11 mi", road: "Test Road", level: .balanced,
                                          context: .alternative(secondsVersusPick: -240, camerasVersusPick: 2))
        XCTAssertEqual(text.additional, ["Via Test Road \u{00B7} 4 min faster \u{00B7} 2 more cameras",
                                         "4 min faster \u{00B7} 2 more cameras", "4 min faster"])
        XCTAssertFalse(text.additional.contains { $0.contains("Avoids") })
        XCTAssertEqual(text.summary.first, "21 min \u{00B7} 3 cameras \u{00B7} 11 mi")
    }

    func testComparisonPhrases() {
        XCTAssertEqual(CarPlayTripText.timeComparison(-240), "4 min faster")
        XCTAssertEqual(CarPlayTripText.timeComparison(130), "2 min slower")
        XCTAssertEqual(CarPlayTripText.timeComparison(20), "Same time")
        XCTAssertEqual(CarPlayTripText.timeComparison(.nan), "Same time")
        XCTAssertEqual(CarPlayTripText.cameraComparison(0), "Same cameras")
        XCTAssertEqual(CarPlayTripText.cameraComparison(1), "1 more camera")
        XCTAssertEqual(CarPlayTripText.cameraComparison(-3), "3 fewer cameras")
    }

    func testMainRoadIsTheLongestNamedStretch() {
        func maneuver(_ names: [String], km: Double) -> ValhallaManeuver {
            ValhallaManeuver(type: 1, instruction: "", streetNames: names, length: km, time: 0, beginShapeIndex: 0, endShapeIndex: 0)
        }
        XCTAssertEqual(CarPlayTripText.mainRoad([maneuver(["Short St"], km: 0.2), maneuver([], km: 9),
                                                 maneuver(["Long Rd", "Alias"], km: 4)]), "Long Rd")
        XCTAssertNil(CarPlayTripText.mainRoad([maneuver([], km: 1)]))
    }

    // MARK: - Phases

    func testThePhaseFollowsGuidanceThenPlanningThenAWaitingPlan() {
        func phase(planning: Bool = false, plan: Bool = false, attempted: Bool = false, starting: Bool = false,
                   active: Bool = false, awaiting: Bool = false) -> CarPlayTripPhase {
            .of(isPlanning: planning, hasPlan: plan, startAttempted: attempted, isStarting: starting,
                isActive: active, awaitingStart: awaiting)
        }
        XCTAssertEqual(phase(), .browsing)
        XCTAssertEqual(phase(planning: true), .planning)
        XCTAssertEqual(phase(planning: true, plan: true), .planning, "a replan replaces the preview")
        XCTAssertEqual(phase(plan: true), .previewing, "a plan made on the phone is previewed on the car")
        XCTAssertEqual(phase(plan: true, attempted: true), .browsing, "a plan already driven isn't offered again")
        XCTAssertEqual(phase(plan: true, attempted: true, awaiting: true), .starting, "Go before the controller reports")
        XCTAssertEqual(phase(plan: true, attempted: true, starting: true), .starting)
        XCTAssertEqual(phase(planning: true, active: true), .navigating)
        XCTAssertEqual(phase(plan: true, attempted: true, active: true), .navigating)
    }

    // MARK: - Bar

    func testTheBarForEachPhase() {
        XCTAssertEqual(CarPlayTripBar.leading(.browsing), [.destination])
        XCTAssertEqual(CarPlayTripBar.trailing(.browsing), [])
        XCTAssertEqual(CarPlayTripBar.leading(.planning), [.cancel])
        XCTAssertEqual(CarPlayTripBar.trailing(.planning), [.routing])
        XCTAssertEqual(CarPlayTripBar.leading(.previewing), [.avoidance])
        XCTAssertEqual(CarPlayTripBar.trailing(.previewing), [.cancel])
        XCTAssertEqual(CarPlayTripBar.trailing(.starting), [.starting])
        XCTAssertEqual(CarPlayTripBar.leading(.navigating), [])
        XCTAssertFalse(CarPlayTripBar.Button.routing.isEnabled)
        XCTAssertFalse(CarPlayTripBar.Button.starting.isEnabled)
        XCTAssertTrue(CarPlayTripBar.Button.cancel.isEnabled)
    }

    func testTheTripBarMergesWithTheScenesBar() {
        typealias Bar = (leading: [String], trailing: [String])
        let trip: Bar = (["avoidance"], ["cancel"])
        let browsing: Bar = (["simulate"], [])
        let panning: Bar = (["simulate"], ["done"])
        let guidance: Bar = (["voice"], ["end"])

        let merged = CarPlayTripBar.merge(trip: trip, scene: browsing, navigating: false)
        XCTAssertEqual(merged.leading, ["avoidance", "simulate"])
        XCTAssertEqual(merged.trailing, ["cancel"])

        let whilePanning = CarPlayTripBar.merge(trip: trip, scene: panning, navigating: false)
        XCTAssertEqual(whilePanning.trailing, ["done"], "panning's way out wins")

        let navigating = CarPlayTripBar.merge(trip: trip, scene: guidance, navigating: true)
        XCTAssertEqual(navigating.leading, ["voice"])
        XCTAssertEqual(navigating.trailing, ["end"])

        let crowded = CarPlayTripBar.merge(trip: (["a", "b"], []), scene: (["c"], []), navigating: false)
        XCTAssertEqual(crowded.leading, ["a", "b"], "at most two a side")
    }

    // MARK: - List limits

    func testListLimits() {
        XCTAssertEqual(CarPlayTripText.listLimit(reported: 24, listsLimited: false), 24)
        XCTAssertEqual(CarPlayTripText.listLimit(reported: 24, listsLimited: true), 12, "some cars report 24 while limiting")
        XCTAssertEqual(CarPlayTripText.listLimit(reported: 8, listsLimited: true), 8)

        // Search plus five categories always; recents fill what's left.
        XCTAssertTrue(CarPlayTripText.destinationCounts(categories: 5, recents: 8, limit: 24) == (5, 8))
        XCTAssertTrue(CarPlayTripText.destinationCounts(categories: 5, recents: 8, limit: 12) == (5, 6))
        XCTAssertTrue(CarPlayTripText.destinationCounts(categories: 5, recents: 8, limit: 4) == (3, 0))
        XCTAssertTrue(CarPlayTripText.destinationCounts(categories: 5, recents: 8, limit: 0) == (0, 0))
    }

    // MARK: - Watching the car's own start

    /// An earlier failed start leaves its error on the controller until the
    /// next start begins; the car's Go must not read it as its own.
    func testAnEarlierStartsErrorIsNotThisStartsFailure() {
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: 3, startCount: 2, isStarting: false, isActive: false, hasError: true),
                       .pending, "this start hasn't begun; the error is the last one's")
    }

    func testThisStartsFailureIsReported() {
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: 3, startCount: 3, isStarting: true, isActive: false, hasError: false),
                       .pending)
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: 3, startCount: 3, isStarting: false, isActive: false, hasError: true),
                       .failed)
    }

    func testASuccessfulStartIsNotAFailure() {
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: 3, startCount: 3, isStarting: false, isActive: true, hasError: false),
                       .started)
        // Started and already ended (End pressed at once): nothing to report.
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: 3, startCount: 3, isStarting: false, isActive: false, hasError: false),
                       .started)
    }

    /// The controller's side: a failed start counts and keeps its error,
    /// which reads as a failure for that attempt and as nothing for the next.
    @MainActor func testAFailedControllerStartIsTheCarsFailureOnlyForItsOwnAttempt() async {
        let controller = NavigationSessionController(
            locationManager: LocationManager(), cameraStore: CameraStore(), proximityEngine: ProximityAlertEngine(),
            liveActivityManager: LiveActivityManager(activityRequestsEnabled: false), routingService: ValhallaRoutingService())
        controller.debugNavigationResponse = Data("not a route".utf8)
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: 0, longitude: 0.003)
        let plan = RoutePlan(route: ValhallaRoute(coordinates: [a, b], distanceKm: 0.33, timeSeconds: 30, maneuvers: []),
                             avoidedCount: 0, totalCount: 0, requestJSON: Data("{}".utf8), candidateIndex: 0)
        let attempt = controller.startCount + 1

        await controller.start(plan: plan, destination: .init(name: "Test", coordinate: b), routeCameras: [])

        XCTAssertEqual(controller.startCount, attempt)
        XCTAssertNotNil(controller.startError)
        XCTAssertFalse(controller.isStarting)
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: attempt, startCount: controller.startCount, isStarting: controller.isStarting,
                                              isActive: controller.isActive, hasError: controller.startError != nil), .failed)
        XCTAssertEqual(CarPlayStartOutcome.of(attempt: attempt + 1, startCount: controller.startCount, isStarting: controller.isStarting,
                                              isActive: controller.isActive, hasError: controller.startError != nil), .pending,
                       "the next Go doesn't inherit it")
    }
}
