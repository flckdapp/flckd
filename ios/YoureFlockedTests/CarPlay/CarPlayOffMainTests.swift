import CarPlay
import XCTest
@testable import YoureFlocked

/// CarPlay calls some of the app's entry points off the main thread: it
/// asked `mapTemplate(_:shouldShowNotificationFor:)` from a background XPC
/// queue when a trip started with the car screen behind the Dashboard, and
/// Swift's main-actor check stopped the app (CarPlay Simulator, iOS 27.2).
/// These call the same entry points from a global queue; a main-actor
/// method there would trap and fail the run.
@MainActor
private final class Flag {
    var value = false
}

@MainActor
final class CarPlayOffMainTests: XCTestCase {

    /// Runs `body` on a global queue and hands back what it returns.
    private func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: body())
            }
        }
    }

    private func maneuver(_ role: CarPlayGuidanceSession.ManeuverRole) -> CPManeuver {
        let maneuver = CPManeuver()
        maneuver.userInfo = role.rawValue
        return maneuver
    }

    // CarPlay sends these as Objective-C messages, which enter through the
    // method's @objc thunk, where Swift checks the isolation at run time.
    // Calling the thunk's implementation directly does the same.
    private typealias ManeuverQuestion = @convention(c) (AnyObject, Selector, CPMapTemplate, CPManeuver) -> Bool
    private typealias UpdateQuestion = @convention(c) (AnyObject, Selector, CPMapTemplate, CPManeuver, CPTravelEstimates) -> Bool
    private typealias AlertQuestion = @convention(c) (AnyObject, Selector, CPMapTemplate, CPNavigationAlert) -> Bool
    private typealias TemplateCallback = @convention(c) (AnyObject, Selector, CPMapTemplate) -> Void
    private typealias DismissCallback = @convention(c) (AnyObject, Selector, CPMapTemplate, CPNavigationAlert, UInt) -> Void

    private func implementation<T>(_ object: NSObject, _ name: String, as type: T.Type) throws -> T {
        let selector = NSSelectorFromString(name)
        XCTAssertTrue(object.responds(to: selector), name)
        return unsafeBitCast(try XCTUnwrap(object.method(for: selector)), to: type)
    }

    private func cameraAlert() -> CPNavigationAlert {
        CPNavigationAlert(titleVariants: ["Camera"], subtitleVariants: [], image: nil,
                          primaryAction: CPAlertAction(title: "OK", style: .cancel) { @Sendable _ in },
                          secondaryAction: nil, duration: 5)
    }

    /// The crash: the banner questions, sent as CarPlay sends them, from a
    /// background queue.
    func testTheBannerQuestionsAnswerOffTheMainThread() async throws {
        let delegate = CarPlaySceneDelegate()
        let template = CPMapTemplate()
        let alert = cameraAlert()
        let showName = "mapTemplate:shouldShowNotificationForManeuver:"
        let updateName = "mapTemplate:shouldUpdateNotificationForManeuver:withTravelEstimates:"
        let alertName = "mapTemplate:shouldShowNotificationForNavigationAlert:"
        let show = try implementation(delegate, showName, as: ManeuverQuestion.self)
        let update = try implementation(delegate, updateName, as: UpdateQuestion.self)
        let alertQuestion = try implementation(delegate, alertName, as: AlertQuestion.self)
        // CarPlay's objects, handed to a background queue as CarPlay does;
        // nothing else touches them meanwhile.
        nonisolated(unsafe) let object: AnyObject = delegate
        nonisolated(unsafe) let primary = maneuver(.primary)
        nonisolated(unsafe) let lanes = maneuver(.lanes)
        nonisolated(unsafe) let estimates = CPTravelEstimates(
            distanceRemaining: Measurement(value: 100, unit: UnitLength.meters), timeRemaining: 10)

        let answers = await offMain {
            [
                Thread.isMainThread,
                show(object, NSSelectorFromString(showName), template, primary),
                show(object, NSSelectorFromString(showName), template, lanes),
                update(object, NSSelectorFromString(updateName), template, primary, estimates),
                update(object, NSSelectorFromString(updateName), template, lanes, estimates),
                alertQuestion(object, NSSelectorFromString(alertName), template, alert),
            ]
        }
        XCTAssertEqual(answers, [false, true, false, true, false, true])
    }

    /// The Swift entry points too, so taking `nonisolated` off one stops
    /// this file compiling.
    func testTheQuestionsAreNonisolated() async {
        // `UIResponder` isn't `Sendable`; CarPlay holds the delegate anyway.
        nonisolated(unsafe) let delegate = CarPlaySceneDelegate()
        let template = CPMapTemplate()
        nonisolated(unsafe) let lanes = maneuver(.lanes)
        let answers = await offMain {
            [
                delegate.mapTemplate(template, shouldShowNotificationFor: lanes),
                delegate.mapTemplateShouldProvideNavigationMetadata(template),
                delegate.mapTemplate(template, displayStyleFor: lanes) == .symbolOnly,
            ]
        }
        XCTAssertEqual(answers, [false, true, true])
    }

    /// The state-changing callbacks most likely to come from CarPlay's
    /// session rather than a tap, sent as CarPlay sends them.
    func testCancelAndAlertDismissalAcceptMessagesOffTheMainThread() async throws {
        let delegate = CarPlaySceneDelegate()
        let template = CPMapTemplate()
        let alert = cameraAlert()
        let cancelName = "mapTemplateDidCancelNavigation:"
        let dismissName = "mapTemplate:didDismissNavigationAlert:dismissalContext:"
        let cancel = try implementation(delegate, cancelName, as: TemplateCallback.self)
        let dismiss = try implementation(delegate, dismissName, as: DismissCallback.self)
        nonisolated(unsafe) let object: AnyObject = delegate
        let wasMain = await offMain {
            cancel(object, NSSelectorFromString(cancelName), template)
            dismiss(object, NSSelectorFromString(dismissName), template, alert, CPNavigationAlert.DismissalContext.timeout.rawValue)
            return Thread.isMainThread
        }
        XCTAssertFalse(wasMain)
        await Task.yield()
    }

    /// The callbacks that change state hop to the main actor instead. With no
    /// car connected they find nothing to do, so this checks only that
    /// entering them off the main thread doesn't stop the app.
    func testTheMapTemplateCallbacksAcceptCallsOffTheMainThread() async {
        nonisolated(unsafe) let delegate = CarPlaySceneDelegate()
        let template = CPMapTemplate()
        let alert = cameraAlert()
        let wasMain = await offMain {
            delegate.mapTemplateDidCancelNavigation(template)
            delegate.mapTemplate(template, didDismiss: alert, dismissalContext: .timeout)
            delegate.mapTemplate(template, panWith: .left)
            delegate.mapTemplate(template, panBeganWith: .up)
            delegate.mapTemplate(template, panEndedWith: .up)
            delegate.mapTemplateDidShowPanningInterface(template)
            delegate.mapTemplateDidDismissPanningInterface(template)
            delegate.mapTemplateDidBeginPanGesture(template)
            delegate.mapTemplate(template, didUpdatePanGestureWithTranslation: .zero, velocity: .zero)
            delegate.mapTemplate(template, didEndPanGestureWithVelocity: .zero)
            delegate.mapTemplateDidBeginZoomGesture(template)
            delegate.mapTemplate(template, didUpdateZoomGestureWithCenter: .zero, scale: 1, velocity: 0)
            delegate.mapTemplate(template, didEndZoomGestureWithVelocity: 0)
            delegate.mapTemplateDidBeginRotationGesture(template)
            delegate.mapTemplate(template, didRotateWithCenter: .zero, rotation: 0, velocity: 0)
            delegate.mapTemplate(template, rotationDidEndWithVelocity: 0)
            delegate.mapTemplateDidBeginPitchGesture(template)
            delegate.mapTemplate(template, pitchWithCenter: .zero)
            delegate.mapTemplate(template, pitchEndedWithCenter: .zero)
            return Thread.isMainThread
        }
        XCTAssertFalse(wasMain)
        // Let the hopped calls run.
        await Task.yield()
    }

    func testCarPlayMainRunsAtOnceOnTheMainThreadAndHopsFromElsewhere() async {
        let ranInline = Flag()
        CarPlayMain.run { ranInline.value = true }
        XCTAssertTrue(ranInline.value, "on the main thread the body runs before run returns")

        let ranOnMain = expectation(description: "hopped to the main actor")
        let wasMain = await offMain {
            CarPlayMain.run {
                XCTAssertTrue(Thread.isMainThread)
                ranOnMain.fulfill()
            }
            return Thread.isMainThread
        }
        XCTAssertFalse(wasMain)
        await fulfillment(of: [ranOnMain], timeout: 5)
    }
}
