import Foundation

/// What a CarPlay Dashboard shortcut button asks the main CarPlay screen to
/// do.
///
/// Apple's guide: a navigation app may give the Dashboard two buttons, shown
/// in the guidance card's place while the app isn't navigating
/// (`CPDashboardController.h`: the system hides and shows them with
/// navigation, and shows only the first two).
enum CarPlayDashboardShortcut: Equatable {
    /// The destination list: Search, nearby places and recents, as the
    /// map's Destination button opens it.
    case destinations
    /// Plans to a recent destination, which the car then previews.
    case recent(RecentDestination)

    /// The buttons to show: the destination list, then the most recent
    /// destination when there is one.
    static func available(recents: [RecentDestination]) -> [CarPlayDashboardShortcut] {
        var shortcuts: [CarPlayDashboardShortcut] = [.destinations]
        if let latest = recents.first { shortcuts.append(.recent(latest)) }
        return shortcuts
    }

    /// Longest first; the system picks the one that fits.
    var titleVariants: [String] {
        switch self {
        case .destinations: return ["Destination"]
        case .recent(let recent): return [recent.name]
        }
    }

    var subtitleVariants: [String] {
        switch self {
        case .destinations: return ["Search or nearby places", "Search"]
        case .recent(let recent): return recent.subtitle.isEmpty ? ["Recent"] : [recent.subtitle, "Recent"]
        }
    }

    /// The symbols the destination list uses for the same rows.
    var symbolName: String {
        switch self {
        case .destinations: return "magnifyingglass"
        case .recent: return "clock.arrow.circlepath"
        }
    }
}

/// Hands a Dashboard button press to the main CarPlay scene.
///
/// The Dashboard scene has no interface controller, so it can't show a
/// template. Apple documents no call for this; what navigation apps do
/// (Organic Maps, OsmAnd) is open a URL in the app's own scheme from the
/// Dashboard scene (`UIScene.open(_:options:completionHandler:)`), which
/// brings the app's main CarPlay screen forward and delivers the URL there.
///
/// The URL names no place. The press waits here, in memory, until the main
/// scene is ready for it: when the URL arrives in either scene, when the main
/// scene becomes active, or when it connects. A press the main scene never
/// takes lapses after `lifetime`, so a later, unrelated visit to the app
/// doesn't act on it.
@MainActor
final class CarPlayShortcutRequests {

    static let shared = CarPlayShortcutRequests()

    /// The app's bundle identifier, used as its URL scheme (Info.plist
    /// `CFBundleURLTypes`): unique to the app, and claims nothing generic.
    static let scheme = "io.vws.app.flckd"
    static let host = "carplay"
    static let url = URL(string: "\(scheme)://\(host)")
    /// Longer than CarPlay takes to bring the app forward.
    static let lifetime: TimeInterval = 20

    private var pending: (shortcut: CarPlayDashboardShortcut, at: Date)?
    private let now: () -> Date

    /// Set by the main CarPlay scene while it is connected.
    var perform: ((CarPlayDashboardShortcut) -> Void)?

    init(now: @escaping () -> Date = { Date() }) {
        self.now = now
    }

    /// Records a press; a newer press replaces an older one.
    func request(_ shortcut: CarPlayDashboardShortcut) {
        pending = (shortcut, now())
    }

    /// Forgets a press, when the URL couldn't be opened.
    func cancel() {
        pending = nil
    }

    /// The press waiting, if any and still fresh. Taking it clears it.
    func take() -> CarPlayDashboardShortcut? {
        guard let pending else { return nil }
        self.pending = nil
        guard now().timeIntervalSince(pending.at) <= Self.lifetime else { return nil }
        return pending.shortcut
    }

    /// Runs the waiting press through `perform`, if the main scene has set
    /// it. Without it the press keeps waiting.
    func deliver() {
        guard let perform, let shortcut = take() else { return }
        perform(shortcut)
    }

    static func isShortcutURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == host
    }
}
