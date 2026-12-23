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

    private func stage(_ authorization: CLAuthorizationStatus, whileUsing: Bool = false, always: Bool = false) -> OnboardingLocationStage {
        .stage(authorization: authorization, whileUsingRequested: whileUsing, alwaysRequested: always)
    }

    func testNotAskedLeadsToTheFirstPrompt() {
        XCTAssertEqual(stage(.notDetermined), .askWhileUsing)
    }

    func testWhileUsingLeadsToTheAlwaysPromptUntilItHasBeenAskedFor() {
        XCTAssertEqual(stage(.authorizedWhenInUse, whileUsing: true), .askAlways)
        XCTAssertEqual(stage(.authorizedWhenInUse, whileUsing: true, always: true), .whileUsing)
    }

    /// Quit after the first prompt and reopened: neither was asked for in
    /// this run, and the Always step is still owed.
    func testComingBackWithWhileUsingStillOffersAlways() {
        XCTAssertEqual(stage(.authorizedWhenInUse), .askAlways)
    }

    func testAlwaysIsSettledHoweverItWasReached() {
        XCTAssertEqual(stage(.authorizedAlways), .always)
        XCTAssertEqual(stage(.authorizedAlways, whileUsing: true, always: true), .always)
    }

    func testDeniedAndRestrictedAreOff() {
        XCTAssertEqual(stage(.denied, whileUsing: true), .off)
        XCTAssertEqual(stage(.restricted), .off)
    }

    /// With Location Services off iOS shows its own alert and the
    /// permission stays "not asked". The page must not ask for ever.
    func testAskedWithNoAnswerIsOffNotAnotherPrompt() {
        XCTAssertEqual(stage(.notDetermined, whileUsing: true), .off)
    }

    func testOnlyTheTwoAskStagesOpenASystemPrompt() {
        XCTAssertTrue(OnboardingLocationStage.askWhileUsing.opensSystemPrompt)
        XCTAssertTrue(OnboardingLocationStage.askAlways.opensSystemPrompt)
        for settled in [OnboardingLocationStage.always, .whileUsing, .off] {
            XCTAssertFalse(settled.opensSystemPrompt, "\(settled)")
        }
    }

    /// Notifications are asked for only when an alert could happen.
    func testNotificationsAreWorthAskingForOnlyWithLocation() {
        XCTAssertTrue(OnboardingLocationStage.always.locationAllowed)
        XCTAssertTrue(OnboardingLocationStage.whileUsing.locationAllowed)
        XCTAssertTrue(OnboardingLocationStage.askAlways.locationAllowed)
        XCTAssertFalse(OnboardingLocationStage.off.locationAllowed)
        XCTAssertFalse(OnboardingLocationStage.askWhileUsing.locationAllowed)
    }
}

/// Telling that a system prompt was answered when the permission didn't change.
final class SystemPromptWaitTests: XCTestCase {

    func testAPromptIsAnsweredWhenTheSceneComesBack() {
        var wait = SystemPromptWait()
        XCTAssertFalse(wait.sceneBecame(active: false))
        XCTAssertFalse(wait.neverAppeared)
        XCTAssertTrue(wait.sceneBecame(active: true))
    }

    /// The scene reporting active with no prompt before it is not an answer.
    func testActiveAloneIsNotAnAnswer() {
        var wait = SystemPromptWait()
        XCTAssertFalse(wait.sceneBecame(active: true))
        XCTAssertTrue(wait.neverAppeared)
    }

    /// Inactive, then background, then active: still one answer, at the end.
    func testSeveralInactiveReportsStillWaitForActive() {
        var wait = SystemPromptWait()
        XCTAssertFalse(wait.sceneBecame(active: false))
        XCTAssertFalse(wait.sceneBecame(active: false))
        XCTAssertTrue(wait.sceneBecame(active: true))
    }

    func testAFreshWaitHasSeenNothing() {
        XCTAssertTrue(SystemPromptWait().neverAppeared)
    }
}
