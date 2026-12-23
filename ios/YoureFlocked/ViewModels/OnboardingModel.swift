import CoreLocation
import Observation

/// The first-run screen's state: which page is showing, and the location
/// page's two permission prompts, each asked for by a tap.
///
/// What the location page shows is `OnboardingLocationStage`, worked out
/// from the permission iOS reports, so it is right after a prompt, after a
/// trip to Settings, and after quitting halfway.
@Observable @MainActor
final class OnboardingModel {

    /// The pages after the welcome page, which is the stack's root.
    enum Page: Hashable {
        case location, region, safety
    }

    var path: [Page] = []

    private(set) var whileUsingRequested = false
    private(set) var alwaysRequested = false

    private enum Pending {
        case whileUsing, always
    }

    /// The prompt on screen, or asked for and not yet seen to be answered.
    private var pending: Pending?
    private var wait = SystemPromptWait()
    private var requestingNotifications = false
    /// The phone's scene, which a system prompt makes inactive.
    private var sceneActive = true
    /// The location step is done and the next page is owed, once the scene
    /// is active.
    private var leaving = false

    private let locationManager: LocationManager
    private let notificationManager: NotificationManager

    init(locationManager: LocationManager, notificationManager: NotificationManager) {
        self.locationManager = locationManager
        self.notificationManager = notificationManager
    }

    var locationStage: OnboardingLocationStage {
        .stage(authorization: locationManager.authorizationStatus,
               whileUsingRequested: whileUsingRequested,
               alwaysRequested: alwaysRequested)
    }

    /// True while a prompt is being waited on, so a second tap asks nothing.
    var isBusy: Bool { pending != nil || leaving || requestingNotifications }

    func show(_ page: Page) {
        guard path.last != page else { return }
        path.append(page)
    }

    // MARK: - Location

    /// The location page's one button.
    func continueFromLocation() {
        guard !isBusy else { return }
        switch locationStage {
        case .askWhileUsing:
            begin(.whileUsing)
            locationManager.requestWhenInUse()
        case .askAlways:
            begin(.always)
            locationManager.requestAlwaysUpgrade()
        case .always, .whileUsing, .off:
            leaving = true
            leaveIfActive()
        }
    }

    /// The phone's scene went inactive or active. A system prompt does both.
    func sceneBecame(active: Bool) {
        sceneActive = active
        if pending != nil, wait.sceneBecame(active: active) { resolve() }
        leaveIfActive()
    }

    /// The location permission changed, so whatever prompt was up is answered.
    func authorizationChanged() {
        resolve()
    }

    private func begin(_ prompt: Pending) {
        pending = prompt
        wait = SystemPromptWait()
        Task {
            try? await Task.sleep(for: SystemPromptWait.grace)
            // iOS showed nothing: Always after Allow Once or asked before,
            // or Location Services switched off.
            if pending == prompt, wait.neverAppeared { resolve() }
        }
    }

    private func resolve() {
        guard let prompt = pending else { return }
        pending = nil
        switch prompt {
        case .whileUsing:
            // The page now shows the Always step, or that location is off.
            whileUsingRequested = true
        case .always:
            alwaysRequested = true
            leaving = true
            leaveIfActive()
        }
    }

    /// Granting Always is reported while its prompt is still going away and
    /// the scene is inactive. iOS shows no notification prompt to a scene
    /// in that state, and the request then never returns, so the next step
    /// waits for the scene.
    private func leaveIfActive() {
        guard leaving, sceneActive else { return }
        leaving = false
        Task { await leaveLocation() }
    }

    /// Alerts reach a locked phone as notifications, so with location
    /// allowed that prompt comes last, before the next page. Already
    /// answered, it asks nothing.
    private func leaveLocation() async {
        guard !requestingNotifications else { return }
        if locationStage.locationAllowed {
            requestingNotifications = true
            _ = await notificationManager.requestAuthorization()
            requestingNotifications = false
        }
        show(.region)
    }
}
