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

    var path: [Page] = []

    private(set) var whileUsingRequested = false
    private(set) var alwaysRequested = false
    private(set) var notificationsRequested = false

    /// When the first prompt was asked for and has not been seen answered.
    private var whileUsingAskedAt: ContinuousClock.Instant?
    /// The Always request has been made and the page has yet to show it.
    private var alwaysAsking = false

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
    func continueFromLocation() {
        switch locationStage {
        case .askWhileUsing:
            if let askedAt = whileUsingAskedAt {
                // A second tap. Straight after the first, it is a double
                // tap and the prompt is still on its way. Later, the prompt
                // has gone with nothing granted or refused: with Location
                // Services off iOS shows an alert of its own instead.
                guard ContinuousClock.now - askedAt > .seconds(1) else { return }
                whileUsingAskedAt = nil
                whileUsingRequested = true
                return
            }
            whileUsingAskedAt = .now
            locationManager.requestWhenInUse()
        case .askAlways:
            guard !alwaysAsking else { return }
            alwaysAsking = true
            locationManager.requestAlwaysUpgrade()
            Task {
                // The page goes on to say what is set, whatever is answered
                // and whether or not iOS shows the prompt (it doesn't after
                // Allow Once). Not before the prompt has had time to cover
                // the page.
                try? await Task.sleep(for: .milliseconds(600))
                alwaysRequested = true
                alwaysAsking = false
            }
        case .always, .whileUsing, .off:
            leaveLocation()
        }
    }

    /// The location permission changed, so the first prompt is answered.
    func authorizationChanged() {
        guard whileUsingAskedAt != nil, locationManager.authorizationStatus != .notDetermined else { return }
        whileUsingAskedAt = nil
        whileUsingRequested = true
    }

    /// Alerts reach a locked phone as notifications, so with location
    /// allowed the page's last Continue asks for them, then moves on when
    /// that is answered. Already answered, the request returns at once.
    /// A tap while it is outstanding means no prompt is covering the
    /// button, so it moves on rather than wait for an answer that isn't
    /// coming; the map asks again when it opens.
    private func leaveLocation() {
        guard locationStage.asksNotificationsNext(alreadyAsked: notificationsRequested) else {
            show(.region)
            return
        }
        notificationsRequested = true
        Task {
            _ = await notificationManager.requestAuthorization()
            show(.region)
        }
    }
}
