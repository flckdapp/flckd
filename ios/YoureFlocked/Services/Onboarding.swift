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
/// which prompts this run of the screen has already asked for.
///
/// The two `ask` stages are pre-alert screens in Apple's sense: one button,
/// which opens the system prompt, and no way round it. The rest report an
/// answer and only move on.
enum OnboardingLocationStage: Equatable, Sendable {
    /// Before the first prompt: While Using the App, Once, or Don't Allow.
    case askWhileUsing
    /// Before the Always upgrade, which iOS shows once ever.
    case askAlways
    case always
    case whileUsing
    /// Denied, restricted, or asked with no answer (Location Services off).
    case off

    static func stage(authorization: CLAuthorizationStatus,
                      whileUsingRequested: Bool,
                      alwaysRequested: Bool) -> OnboardingLocationStage {
        switch authorization {
        case .notDetermined:
            return whileUsingRequested ? .off : .askWhileUsing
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

    /// Whether the page's button opens a system prompt.
    var opensSystemPrompt: Bool {
        self == .askWhileUsing || self == .askAlways
    }

    /// Whether the app can read location at all, so notifications are worth
    /// asking for.
    var locationAllowed: Bool {
        self == .askAlways || self == .always || self == .whileUsing
    }
}

/// Tells when a system permission prompt has been answered.
///
/// Core Location reports an answer only if it changes the permission:
/// "Keep Only While Using" on the Always prompt changes nothing, and iOS
/// ignores the Always request altogether after Allow Once or once it has
/// been asked before. A prompt does make the scene inactive while it is up,
/// so the answer is the scene going inactive and then active again; and if
/// the scene never left active by the end of a short grace period, no prompt
/// came and there is nothing to wait for.
struct SystemPromptWait: Equatable, Sendable {

    /// How long a prompt is given to appear.
    static let grace: Duration = .milliseconds(1500)

    private(set) var appeared = false

    /// Feeds a scene phase change. Returns true when the prompt has come
    /// and gone.
    mutating func sceneBecame(active: Bool) -> Bool {
        if !active {
            appeared = true
            return false
        }
        return appeared
    }

    /// At the end of the grace period: whether no prompt ever appeared.
    var neverAppeared: Bool { !appeared }
}
