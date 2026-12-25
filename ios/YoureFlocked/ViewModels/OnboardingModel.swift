import CoreLocation
import Observation

/// The first-run screen's state: which page is showing, and the location
/// page's three permission prompts, each opened by a tap of its own.
///
/// What the location page shows is `OnboardingLocationStage`, worked out
/// from the permission iOS reports, so it is right after a prompt, after a
/// trip to Settings, and after quitting halfway.
///
/// Nothing here waits for a prompt to be answered before opening the next.
/// iOS tells the app about an answer only when it changes a permission
/// ("Keep Only While Using" changes nothing), a prompt does not reliably
/// make the scene inactive while it is up, and asking for notifications
/// while the Always prompt is showing takes that prompt off the screen
/// with the request never returning. So each prompt has its own Continue,
/// and the one thing taken as a sign is a tap on Continue itself: a prompt
/// covers the button, so a tap means no prompt is on screen.
@Observable @MainActor
final class OnboardingModel {

    /// The pages after the welcome page, which is the stack's root.
    enum Page: Hashable {
        case location, region, safety
    }

    /// What the location page reads from the system and asks of it, so the
    /// tap rules can be tested with none of it real.
    struct Permissions {
        var authorization: @MainActor () -> CLAuthorizationStatus
        var requestWhenInUse: @MainActor () -> Void
        var requestAlways: @MainActor () -> Void
        /// Returns when the notification prompt is answered, or at once if
        /// it was answered before.
        var requestNotifications: @MainActor () async -> Void
        /// The moment given to the Always prompt to cover the page before
        /// the page changes under it.
        var promptCoversPage: @MainActor () async -> Void
    }

    var path: [Page] = []

    private(set) var alwaysRequested = false
    private(set) var notificationsRequested = false

    /// The Always request has been made and the page has yet to show it.
    private var alwaysAsking = false

    private let permissions: Permissions

    init(permissions: Permissions) {
        self.permissions = permissions
    }

    convenience init(locationManager: LocationManager, notificationManager: NotificationManager) {
        self.init(permissions: Permissions(
            authorization: { locationManager.authorizationStatus },
            requestWhenInUse: { locationManager.requestWhenInUse() },
            requestAlways: { locationManager.requestAlwaysUpgrade() },
            requestNotifications: { _ = await notificationManager.requestAuthorization() },
            promptCoversPage: { try? await Task.sleep(for: .milliseconds(600)) }
        ))
    }

    var locationStage: OnboardingLocationStage {
        .stage(authorization: permissions.authorization(), alwaysRequested: alwaysRequested)
    }

    /// Whether the location page's Continue opens a system prompt, which
    /// makes it a pre-alert screen: one button and no way round.
    var locationPageOpensPrompt: Bool {
        locationStage.opensSystemPrompt
            || locationStage.asksNotificationsNext(alreadyAsked: notificationsRequested)
    }

    func show(_ page: Page) {
        guard !path.contains(page) else { return }
        path.append(page)
    }

    // MARK: - Location

    /// The location page's one button.
    func continueFromLocation() async {
        switch locationStage {
        case .askWhileUsing:
            // Asked for on every tap while iOS reports "not asked". A tap
            // means no prompt is covering the button, so either this is the
            // first, or the last prompt went unanswered (the app was left
            // with it up) and has to be shown again. A second request while
            // a prompt is on its way is not a second prompt.
            permissions.requestWhenInUse()
        case .askAlways:
            guard !alwaysAsking else { return }
            alwaysAsking = true
            permissions.requestAlways()
            // The page goes on to say what is set, whatever is answered and
            // whether or not iOS shows the prompt (it doesn't after Allow
            // Once), but not before the prompt has had time to cover it.
            await permissions.promptCoversPage()
            alwaysRequested = true
            alwaysAsking = false
        case .always, .whileUsing, .off:
            await leaveLocation()
        }
    }

    /// Alerts reach a locked phone as notifications, so with location
    /// allowed the page's last Continue asks for them, then moves on when
    /// that is answered. Already answered, the request returns at once.
    /// A tap while it is outstanding means no prompt is covering the
    /// button, so it moves on rather than wait for an answer that isn't
    /// coming; the map asks again when it opens.
    private func leaveLocation() async {
        guard locationStage.asksNotificationsNext(alreadyAsked: notificationsRequested) else {
            show(.region)
            return
        }
        notificationsRequested = true
        await permissions.requestNotifications()
        show(.region)
    }
}
