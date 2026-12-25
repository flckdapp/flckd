import CoreLocation
import XCTest
@testable import YoureFlocked

/// Whether the first-run screen is shown at launch.
final class OnboardingGateTests: XCTestCase {

    private func decide(_ stored: OnboardingProgress, _ authorization: CLAuthorizationStatus) -> OnboardingGate.Decision {
        OnboardingGate.decide(stored: stored, authorization: authorization)
    }

    func testAFreshInstallSeesTheScreenAndIsRecordedAsStarted() {
        XCTAssertEqual(decide(.notStarted, .notDetermined), .init(show: true, progress: .started))
    }

    /// Someone who granted location on a build without the screen has been
    /// through the system prompts already.
    func testAnEarlierGrantSkipsTheScreenForGood() {
        for granted in [CLAuthorizationStatus.authorizedAlways, .authorizedWhenInUse] {
            XCTAssertEqual(decide(.notStarted, granted), .init(show: false, progress: .finished), "\(granted.rawValue)")
        }
    }

    /// iOS reports these on a fresh install too, with Location Services off
    /// or a restriction in place, so they prove nothing about an earlier one.
    func testDeniedAndRestrictedStillSeeTheScreenOnce() {
        for status in [CLAuthorizationStatus.denied, .restricted] {
            XCTAssertEqual(decide(.notStarted, status), .init(show: true, progress: .started), "\(status.rawValue)")
        }
    }

    /// Answering the first prompt ends "not asked". Quitting after it and
    /// reopening must come back to the screen, not skip the pages after it.
    func testQuittingHalfwayComesBackToTheScreenWhateverWasAnswered() {
        let all: [CLAuthorizationStatus] = [.notDetermined, .authorizedWhenInUse, .authorizedAlways, .denied, .restricted]
        for status in all {
            XCTAssertEqual(decide(.started, status), .init(show: true, progress: .started), "\(status.rawValue)")
        }
    }

    /// Shown once: not again after Allow Once runs out, after access is
    /// revoked, or after permissions are reset.
    func testFinishedNeverShowsAgain() {
        let all: [CLAuthorizationStatus] = [.notDetermined, .authorizedWhenInUse, .authorizedAlways, .denied, .restricted]
        for status in all {
            XCTAssertEqual(decide(.finished, status), .init(show: false, progress: .finished), "\(status.rawValue)")
        }
    }

    func testAnEarlierGrantStaysSkippedOnceRecorded() {
        let first = decide(.notStarted, .authorizedAlways)
        XCTAssertFalse(decide(first.progress, .denied).show)
        XCTAssertFalse(decide(first.progress, .notDetermined).show)
    }

    func testAStoredValueFromNowhereCountsAsNotStarted() {
        XCTAssertEqual(OnboardingProgress.stored(0), .notStarted)
        XCTAssertEqual(OnboardingProgress.stored(1), .started)
        XCTAssertEqual(OnboardingProgress.stored(2), .finished)
        XCTAssertEqual(OnboardingProgress.stored(7), .notStarted)
        XCTAssertEqual(OnboardingProgress.stored(-1), .notStarted)
    }
}

/// What the location page shows and whether its button opens a prompt.
final class OnboardingLocationStageTests: XCTestCase {

    private func stage(_ authorization: CLAuthorizationStatus, always: Bool = false) -> OnboardingLocationStage {
        .stage(authorization: authorization, alwaysRequested: always)
    }

    func testNotAskedLeadsToTheFirstPrompt() {
        XCTAssertEqual(stage(.notDetermined), .askWhileUsing)
    }

    /// Nothing this run of the screen has done turns "not asked" into
    /// "off". Leaving the app with the prompt up answers nothing.
    func testNotAskedIsNeverOff() {
        XCTAssertEqual(stage(.notDetermined, always: true), .askWhileUsing)
    }

    func testWhileUsingLeadsToTheAlwaysPromptUntilItHasBeenAskedFor() {
        XCTAssertEqual(stage(.authorizedWhenInUse), .askAlways)
        XCTAssertEqual(stage(.authorizedWhenInUse, always: true), .whileUsing)
    }

    func testAlwaysIsSettledHoweverItWasReached() {
        XCTAssertEqual(stage(.authorizedAlways), .always)
        XCTAssertEqual(stage(.authorizedAlways, always: true), .always)
    }

    /// Denied is also what iOS reports with Location Services switched off
    /// for the whole device.
    func testDeniedAndRestrictedAreOff() {
        XCTAssertEqual(stage(.denied), .off)
        XCTAssertEqual(stage(.denied, always: true), .off)
        XCTAssertEqual(stage(.restricted), .off)
    }

    func testOnlyTheTwoAskStagesOpenALocationPrompt() {
        XCTAssertTrue(OnboardingLocationStage.askWhileUsing.opensSystemPrompt)
        XCTAssertTrue(OnboardingLocationStage.askAlways.opensSystemPrompt)
        for settled in [OnboardingLocationStage.always, .whileUsing, .off] {
            XCTAssertFalse(settled.opensSystemPrompt, "\(settled)")
        }
    }

    /// Notifications are asked for once the location answer is in, and
    /// only when an alert could happen.
    func testNotificationsFollowALocationAnswerThatAllowsAlerts() {
        XCTAssertTrue(OnboardingLocationStage.always.asksNotificationsNext(alreadyAsked: false))
        XCTAssertTrue(OnboardingLocationStage.whileUsing.asksNotificationsNext(alreadyAsked: false))
        XCTAssertFalse(OnboardingLocationStage.off.asksNotificationsNext(alreadyAsked: false))
    }

    /// Never while a location prompt is still to come: asking for
    /// notifications over the Always prompt takes that prompt away.
    func testNotificationsNeverComeBeforeTheLocationPrompts() {
        XCTAssertFalse(OnboardingLocationStage.askWhileUsing.asksNotificationsNext(alreadyAsked: false))
        XCTAssertFalse(OnboardingLocationStage.askAlways.asksNotificationsNext(alreadyAsked: false))
    }

    func testNotificationsAreAskedForOnce() {
        for stage in [OnboardingLocationStage.always, .whileUsing, .off, .askWhileUsing, .askAlways] {
            XCTAssertFalse(stage.asksNotificationsNext(alreadyAsked: true), "\(stage)")
        }
    }
}

/// The location page's Continue button, with the system stood in for: what
/// each tap asks iOS for, and what the page shows after. No clock runs;
/// each wait is a gate the test opens.
@MainActor
final class OnboardingModelTests: XCTestCase {

    /// A wait the test ends by hand.
    @MainActor private final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        var entered: Int { waiting.count }
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func open() { waiting.forEach { $0.resume() }; waiting = [] }
    }

    @MainActor private final class FakeSystem {
        var authorization = CLAuthorizationStatus.notDetermined
        var whenInUseRequests = 0
        var alwaysRequests = 0
        var notificationRequests = 0
        /// Held, the request waits on its gate, like a prompt on screen.
        var holdNotifications = false
        var holdCover = false
        let notifications = Gate()
        let cover = Gate()

        func permissions() -> OnboardingModel.Permissions {
            OnboardingModel.Permissions(
                authorization: { self.authorization },
                requestWhenInUse: { self.whenInUseRequests += 1 },
                requestAlways: { self.alwaysRequests += 1 },
                requestNotifications: {
                    self.notificationRequests += 1
                    if self.holdNotifications { await self.notifications.wait() }
                },
                promptCoversPage: {
                    if self.holdCover { await self.cover.wait() }
                }
            )
        }
    }

    private func makeModel(_ system: FakeSystem) -> OnboardingModel {
        let model = OnboardingModel(permissions: system.permissions())
        model.show(.location)
        return model
    }

    /// Lets a task started by the test reach its first wait.
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    // MARK: The first prompt

    func testTheFirstTapAsksForWhileUsingAndNothingElse() async {
        let system = FakeSystem()
        let model = makeModel(system)
        await model.continueFromLocation()
        XCTAssertEqual(system.whenInUseRequests, 1)
        XCTAssertEqual(system.alwaysRequests, 0)
        XCTAssertEqual(system.notificationRequests, 0)
        XCTAssertEqual(model.locationStage, .askWhileUsing)
        XCTAssertEqual(model.path, [.location])
    }

    /// A double tap, or a tap after leaving the app with the prompt up and
    /// coming back: iOS still reports "not asked", so the page asks again
    /// and never calls location off.
    func testEveryTapAsksAgainWhileNothingIsAnswered() async {
        let system = FakeSystem()
        let model = makeModel(system)
        await model.continueFromLocation()
        await model.continueFromLocation()
        await model.continueFromLocation()
        XCTAssertEqual(system.whenInUseRequests, 3)
        XCTAssertEqual(model.locationStage, .askWhileUsing)
        XCTAssertTrue(model.locationPageOpensPrompt)
        XCTAssertEqual(model.path, [.location])
    }

    func testARefusalShowsOffAndTheNextTapMovesOnWithNoNotificationPrompt() async {
        let system = FakeSystem()
        let model = makeModel(system)
        await model.continueFromLocation()
        system.authorization = .denied
        XCTAssertEqual(model.locationStage, .off)
        XCTAssertFalse(model.locationPageOpensPrompt)
        await model.continueFromLocation()
        XCTAssertEqual(system.notificationRequests, 0)
        XCTAssertEqual(model.path, [.location, .region])
    }

    /// Location Services off for the whole device: iOS reports denied from
    /// the start, so the page says off without asking for anything.
    func testLocationServicesOffIsOffWithNothingAsked() async {
        let system = FakeSystem()
        system.authorization = .denied
        let model = makeModel(system)
        XCTAssertEqual(model.locationStage, .off)
        await model.continueFromLocation()
        XCTAssertEqual(system.whenInUseRequests, 0)
        XCTAssertEqual(model.path, [.location, .region])
    }

    // MARK: The Always prompt

    func testAGrantLeadsToTheAlwaysStepWhichAsksOnItsOwnTap() async {
        let system = FakeSystem()
        let model = makeModel(system)
        await model.continueFromLocation()
        system.authorization = .authorizedWhenInUse
        XCTAssertEqual(model.locationStage, .askAlways)
        XCTAssertEqual(system.alwaysRequests, 0, "Always waits for its own tap")

        await model.continueFromLocation()
        XCTAssertEqual(system.alwaysRequests, 1)
        XCTAssertEqual(system.notificationRequests, 0, "never over the Always prompt")
        XCTAssertEqual(model.path, [.location])
    }

    /// Keep Only While Using tells the app nothing, and after Allow Once
    /// iOS shows no prompt at all. Either way the page says what is set.
    func testThePageSaysWhatIsSetWithoutKnowingTheAnswer() async {
        let system = FakeSystem()
        system.authorization = .authorizedWhenInUse
        let model = makeModel(system)
        await model.continueFromLocation()
        XCTAssertEqual(model.locationStage, .whileUsing)
        XCTAssertTrue(model.locationPageOpensPrompt, "Continue opens the notification prompt next")
    }

    func testChangingToAlwaysShowsAlways() async {
        let system = FakeSystem()
        system.authorization = .authorizedWhenInUse
        let model = makeModel(system)
        await model.continueFromLocation()
        system.authorization = .authorizedAlways
        XCTAssertEqual(model.locationStage, .always)
    }

    /// The page holds still until the prompt has had time to cover it, and
    /// a second tap in that moment asks for nothing more.
    func testADoubleTapOnTheAlwaysStepAsksOnce() async {
        let system = FakeSystem()
        system.authorization = .authorizedWhenInUse
        system.holdCover = true
        let model = makeModel(system)

        let first = Task { await model.continueFromLocation() }
        await settle()
        XCTAssertEqual(system.cover.entered, 1)
        XCTAssertEqual(model.locationStage, .askAlways, "unchanged until the prompt covers the page")

        await model.continueFromLocation()
        XCTAssertEqual(system.alwaysRequests, 1)
        XCTAssertEqual(system.notificationRequests, 0)

        system.cover.open()
        await first.value
        XCTAssertEqual(model.locationStage, .whileUsing)
        XCTAssertEqual(system.alwaysRequests, 1)
    }

    // MARK: The notification prompt

    func testWithLocationSetContinueAsksForNotificationsThenMovesOn() async {
        let system = FakeSystem()
        system.authorization = .authorizedAlways
        system.holdNotifications = true
        let model = makeModel(system)
        XCTAssertTrue(model.locationPageOpensPrompt)

        let tap = Task { await model.continueFromLocation() }
        await settle()
        XCTAssertEqual(system.notificationRequests, 1)
        XCTAssertEqual(model.path, [.location], "waits for the answer")
        XCTAssertFalse(model.locationPageOpensPrompt, "asked: no longer a pre-alert page")

        system.notifications.open()
        await tap.value
        XCTAssertEqual(model.path, [.location, .region])
    }

    /// A prompt covers the button. A tap while the request is outstanding
    /// means no prompt came, so the page moves on instead of going dead.
    func testATapWhileTheRequestIsOutstandingMovesOn() async {
        let system = FakeSystem()
        system.authorization = .authorizedWhenInUse
        system.holdNotifications = true
        let model = makeModel(system)
        await model.continueFromLocation()   // Always
        let first = Task { await model.continueFromLocation() }   // notifications
        await settle()
        XCTAssertEqual(model.path, [.location])

        await model.continueFromLocation()
        XCTAssertEqual(system.notificationRequests, 1)
        XCTAssertEqual(model.path, [.location, .region])

        // The first request returning late adds no second page.
        model.show(.safety)
        system.notifications.open()
        await first.value
        XCTAssertEqual(model.path, [.location, .region, .safety])
    }

    func testComingBackToThePageAsksForNothingAgain() async {
        let system = FakeSystem()
        system.authorization = .authorizedAlways
        let model = makeModel(system)
        await model.continueFromLocation()
        XCTAssertEqual(model.path, [.location, .region])
        model.path = [.location]   // Back
        await model.continueFromLocation()
        XCTAssertEqual(system.notificationRequests, 1)
        XCTAssertEqual(system.alwaysRequests, 0)
        XCTAssertEqual(model.path, [.location, .region])
    }

    /// The whole step in order: three taps, three requests, one each.
    func testThreeTapsThreePrompts() async {
        let system = FakeSystem()
        let model = makeModel(system)
        await model.continueFromLocation()
        system.authorization = .authorizedWhenInUse
        await model.continueFromLocation()
        system.authorization = .authorizedAlways
        await model.continueFromLocation()
        XCTAssertEqual([system.whenInUseRequests, system.alwaysRequests, system.notificationRequests], [1, 1, 1])
        XCTAssertEqual(model.path, [.location, .region])
    }
}
