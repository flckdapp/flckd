import CoreLocation

/// How far the first-run screen has got, as stored in preferences.
enum OnboardingProgress: Int, Sendable {
    case notStarted = 0
    case started = 1
    case finished = 2

    /// Under `@AppStorage`, with the app's other preferences.
    static let storageKey = "onboardingProgress"

    static func stored(_ raw: Int) -> OnboardingProgress {
        OnboardingProgress(rawValue: raw) ?? .notStarted
    }
}

/// Whether the first-run screen is shown, decided once at launch.
///
/// The screen explains location before iOS asks for it, so it is for people
/// iOS has not asked yet. Someone who already granted location has been
/// through the system prompts on an earlier build: they go straight to the
/// map and are recorded as finished, so revoking access later doesn't bring
/// the screen back. Denied and restricted are not proof of an earlier
/// install, because iOS reports them on a fresh one too (Location Services
/// off, or a restriction), so those people see the screen once.
///
/// `started` exists because answering the first prompt ends "not asked".
/// Without it, quitting halfway and reopening would look like an earlier
/// install and skip the region and safety pages.
enum OnboardingGate {

    struct Decision: Equatable {
        let show: Bool
        /// What to store. Equal to the stored value when nothing changes.
        let progress: OnboardingProgress
    }

    static func decide(stored: OnboardingProgress, authorization: CLAuthorizationStatus) -> Decision {
        switch stored {
        case .finished:
            return Decision(show: false, progress: .finished)
        case .started:
            return Decision(show: true, progress: .started)
        case .notStarted:
            switch authorization {
            case .authorizedAlways, .authorizedWhenInUse:
                return Decision(show: false, progress: .finished)
            default:
                return Decision(show: true, progress: .started)
            }
        }
    }
}

/// What the location page is doing, from the permission iOS reports and
/// whether this run of the screen has asked for Always.
///
/// The two `ask` stages are pre-alert screens in Apple's sense: one button,
/// which opens the system prompt, and no way round it. The rest report an
/// answer; with location allowed, the first Continue from there opens the
/// notification prompt, so until then they are pre-alert screens too.
enum OnboardingLocationStage: Equatable, Sendable {
    /// Before the first prompt: While Using the App, Once, or Don't Allow.
    case askWhileUsing
    /// Before the Always upgrade, which iOS shows once ever.
    case askAlways
    case always
    case whileUsing
    /// Denied or restricted. With Location Services switched off for the
    /// whole device iOS reports denied too (Apple: "denied ... or they are
    /// disabled globally in Settings"), so that case needs no guessing.
    case off

    /// "Not asked" is the first prompt's stage for as long as iOS reports
    /// it, however often the prompt has been asked for: someone who left
    /// the app with the prompt up has answered nothing.
    static func stage(authorization: CLAuthorizationStatus, alwaysRequested: Bool) -> OnboardingLocationStage {
        switch authorization {
        case .notDetermined:
            return .askWhileUsing
        case .authorizedWhenInUse:
            return alwaysRequested ? .whileUsing : .askAlways
        case .authorizedAlways:
            return .always
        case .denied, .restricted:
            return .off
        @unknown default:
            return .off
        }
    }

    /// Whether the page's button opens a location prompt.
    var opensSystemPrompt: Bool {
        self == .askWhileUsing || self == .askAlways
    }

    /// Whether the page's Continue opens the notification prompt: once the
    /// location answer is in, if it allows an alert at all, and only the
    /// first time.
    func asksNotificationsNext(alreadyAsked: Bool) -> Bool {
        (self == .always || self == .whileUsing) && !alreadyAsked
    }
}
