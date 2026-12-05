import Observation
import XCTest
@testable import YoureFlocked

@MainActor
final class AppLaunchWorkTests: XCTestCase {

    private final class Counts {
        var cache = 0, notifications = 0, activity = 0, follow = 0
        var order: [String] = []
    }

    private func makeWork(_ counts: Counts) -> AppLaunchWork {
        AppLaunchWork(steps: .init(
            loadCameraCache: { counts.cache += 1; counts.order.append("cache") },
            refreshNotificationAuthorization: { counts.notifications += 1; counts.order.append("notifications") },
            liveActivityOnLaunch: { counts.activity += 1; counts.order.append("activity") },
            followTracking: { counts.follow += 1; counts.order.append("follow") }
        ))
    }

    /// The phone's window and CarPlay both call it; the work happens once.
    func testEveryStepRunsOnceWhicheverSceneComesFirst() async throws {
        let counts = Counts()
        let work = makeWork(counts)
        await work.start()   // the car
        await work.start()   // the phone, later
        await work.finished()
        XCTAssertTrue(work.started)
        XCTAssertEqual([counts.cache, counts.notifications, counts.activity, counts.follow], [1, 1, 1, 1])
        // Tracking is followed only after the launch cleanup.
        let activity = try XCTUnwrap(counts.order.firstIndex(of: "activity"))
        let follow = try XCTUnwrap(counts.order.firstIndex(of: "follow"))
        XCTAssertLessThan(activity, follow)
    }

    func testAwaitingWaitsForTheLiveActivityStep() async {
        let counts = Counts()
        let work = makeWork(counts)
        await work.start()
        XCTAssertEqual(counts.activity, 1)
        XCTAssertEqual(counts.follow, 1)
    }

    func testNothingRunsUntilStarted() {
        let counts = Counts()
        let work = makeWork(counts)
        XCTAssertFalse(work.started)
        XCTAssertEqual(counts.order, [])
    }
}

@Observable @MainActor
private final class Flag {
    var on = false
}

@MainActor
final class ObservedValueTests: XCTestCase {

    func testReportsChangesButNotTheStartingValue() async {
        let flag = Flag()
        var reported: [Bool] = []
        var expectation = XCTestExpectation(description: "on")
        let observed = ObservedValue({ flag.on }) { value in
            reported.append(value)
            expectation.fulfill()
        }
        observed.start()
        XCTAssertEqual(reported, [])

        flag.on = true
        await fulfillment(of: [expectation], timeout: 5)
        expectation = XCTestExpectation(description: "off")
        flag.on = false
        await fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(reported, [true, false])

        observed.stop()
        let none = XCTestExpectation(description: "stopped")
        none.isInverted = true
        expectation = none
        flag.on = true
        await fulfillment(of: [none], timeout: 0.5)
        XCTAssertEqual(reported, [true, false])
    }
}

final class SpeechForegroundTests: XCTestCase {

    func testThePhoneAloneBehavesAsBefore() {
        var state = SpeechForeground()
        XCTAssertEqual(state.set(.phone, active: false), false, "the first report always goes through")
        XCTAssertEqual(state.set(.phone, active: true), true)
        XCTAssertNil(state.set(.phone, active: true))
        XCTAssertEqual(state.set(.phone, active: false), false)
    }

    /// The phone locks while the car shows the app: speech stays in the
    /// foreground until the car's screen goes too.
    func testTheCarKeepsSpeechInTheForegroundWithThePhoneLocked() {
        var state = SpeechForeground()
        XCTAssertEqual(state.set(.phone, active: true), true)
        XCTAssertNil(state.set(.carPlay, active: true))
        XCTAssertNil(state.set(.phone, active: false))
        XCTAssertEqual(state.set(.carPlay, active: false), false)
    }

    /// The Dashboard shows the app's map while the main car screen shows
    /// another app: still foreground until the Dashboard goes too.
    func testTheDashboardKeepsSpeechInTheForeground() {
        var state = SpeechForeground()
        XCTAssertEqual(state.set(.carPlay, active: true), true)
        XCTAssertNil(state.set(.carPlayDashboard, active: true))
        XCTAssertNil(state.set(.carPlay, active: false))
        XCTAssertEqual(state.set(.carPlayDashboard, active: false), false)
    }

    func testACarPlayOnlyLaunchIsForegroundWhileTheCarShowsTheApp() {
        var state = SpeechForeground()
        XCTAssertEqual(state.set(.carPlay, active: true), true)
        XCTAssertEqual(state.set(.carPlay, active: false), false)
        XCTAssertNil(state.set(.carPlay, active: false))
    }
}
