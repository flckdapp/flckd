import CoreLocation
import Foundation
import MapKit
import Observation

/// What the Dashboard's shortcut buttons say about cameras.
///
/// The count is the Live Activity's own: `CameraStore.nearbyCameras`, which
/// the proximity engine fills on each detection pass with the cameras within
/// the alert radius, in the alert mode, after the camera-type filter, the
/// same list it hands the Live Activity as `nearbyCameraCount`. So the card
/// and the Live Activity never disagree, and the wording is the Live
/// Activity's: "3 cameras nearby", "No cameras in range". The car map draws
/// every camera in view, a wider area, which "in range" leaves room for.
enum CarPlayCameraStatus: Equatable {
    /// No fix yet: nothing to say about cameras.
    case unknown
    /// Camera tracking is off.
    case paused
    /// Cameras within the alert radius, nearest first, and the nearest's
    /// kind, which colours the button's marker.
    case nearby(count: Int, nearest: SurveillanceType?)

    static func of(isTracking: Bool, hasFix: Bool, nearby: [SurveillanceCamera]) -> Self {
        guard isTracking else { return .paused }
        guard hasFix else { return .unknown }
        return .nearby(count: nearby.count, nearest: nearby.first?.surveillanceType)
    }

    /// Longest first: CarPlay shows the first that fits.
    var subtitleVariants: [String] {
        switch self {
        case .unknown: return ["Search or nearby places", "Search"]
        case .paused: return ["Camera alerts paused", "Alerts paused", "Paused"]
        case .nearby(0, _): return ["No cameras in range", "No cameras"]
        case .nearby(1, _): return ["1 camera nearby", "1 camera"]
        case .nearby(let count, _): return ["\(count) cameras nearby", "\(count) cameras"]
        }
    }

    /// The kind whose marker colour goes on the button, if any camera is
    /// near.
    var markerType: SurveillanceType? {
        if case .nearby(let count, let nearest) = self, count > 0 { return nearest ?? .unknown }
        return nil
    }
}

/// Everything the Dashboard's shortcut card shows, so a change can be
/// recognised and the buttons replaced only when it matters.
struct CarPlayDashboardCard: Equatable {

    var shortcuts: [CarPlayDashboardShortcut]
    var cameras: CarPlayCameraStatus
    /// The straight-line distance to the most recent destination, as shown,
    /// or nil without a fix.
    var recentDistance: String?

    @MainActor
    static func make(recents: [RecentDestination], isTracking: Bool, location: CLLocation?,
                     nearby: [SurveillanceCamera], units: DistanceUnits) -> Self {
        let shortcuts = CarPlayDashboardShortcut.available(recents: recents)
        var distance: String?
        if let location, let recent = recents.first {
            let meters = location.distance(from: CLLocation(latitude: recent.latitude, longitude: recent.longitude))
            distance = Self.distanceText(meters, units: units)
        }
        return Self(shortcuts: shortcuts,
                    cameras: .of(isTracking: isTracking, hasFix: location != nil, nearby: nearby),
                    recentDistance: distance)
    }

    /// Longest first.
    func subtitleVariants(for shortcut: CarPlayDashboardShortcut) -> [String] {
        switch shortcut {
        case .destinations:
            return cameras.subtitleVariants
        case .recent(let recent):
            var variants: [String] = []
            if let recentDistance {
                if !recent.subtitle.isEmpty { variants.append("\(recentDistance) away, \(recent.subtitle)") }
                variants.append("\(recentDistance) away")
            } else if !recent.subtitle.isEmpty {
                variants.append(recent.subtitle)
            }
            variants.append("Recent")
            return variants
        }
    }

    /// Whether going from `old` to this changes something the driver should
    /// see soon: a button, or the camera status. A new distance alone is
    /// routine.
    func isUrgentChange(from old: Self) -> Bool {
        shortcuts != old.shortcuts || cameras != old.cameras
    }

    /// A straight-line distance rounded so it changes about every tenth of
    /// a mile or kilometre nearby and every whole one past ten, in the units
    /// the user chose.
    @MainActor
    static func distanceText(_ meters: CLLocationDistance, units: DistanceUnits) -> String {
        let unit: Double = units == .metric ? 1000 : 1609.344
        let clean = meters.isFinite ? max(0, meters) : 0
        let step = clean >= 10 * unit ? unit : unit / 10
        let rounded = (clean / step).rounded() * step
        return NavigationFormat(useMetric: units == .metric).distance(rounded)
    }
}

/// When the card may be replaced.
///
/// Replacing `CPDashboardController.shortcutButtons` swaps the whole card,
/// so it happens only when what is shown changes, and not often: a button
/// or the camera status at most every `urgentSpacing`, a distance alone at
/// most every `routineSpacing`. A change that has to wait is applied when
/// its time comes, with whatever is current then.
struct CarPlayDashboardRefresh {

    static let urgentSpacing: TimeInterval = 2
    static let routineSpacing: TimeInterval = 30

    enum Decision: Equatable {
        case skip
        case applyNow
        case applyAt(Date)
    }

    var urgentSpacing = Self.urgentSpacing
    var routineSpacing = Self.routineSpacing
    private(set) var shown: CarPlayDashboardCard?
    private var appliedAt: Date?

    func decide(_ wanted: CarPlayDashboardCard, now: Date) -> Decision {
        guard wanted != shown else { return .skip }
        guard let shown, let appliedAt else { return .applyNow }
        let due = appliedAt.addingTimeInterval(wanted.isUrgentChange(from: shown) ? urgentSpacing : routineSpacing)
        return now >= due ? .applyNow : .applyAt(due)
    }

    mutating func applied(_ card: CarPlayDashboardCard, at now: Date) {
        shown = card
        appliedAt = now
    }

    mutating func reset() {
        shown = nil
        appliedAt = nil
    }
}

/// Follows what the card shows and hands over a new card when
/// `CarPlayDashboardRefresh` allows.
///
/// `read` is called inside `withObservationTracking`, so the card is rebuilt
/// (cheaply: a comparison, one distance) when anything it read changes,
/// which for the location is every fix; the buttons themselves change far
/// less often. `stop()` ends it for good: a change after that, or a wait
/// still pending, applies nothing.
@MainActor
final class CarPlayDashboardCardFeed {

    private let read: @MainActor () -> CarPlayDashboardCard
    private let now: () -> Date
    private var refresh: CarPlayDashboardRefresh
    private var apply: ((CarPlayDashboardCard) -> Void)?
    private var generation = 0
    private var pending: Task<Void, Never>?
    private var pendingDue: Date?

    init(refresh: CarPlayDashboardRefresh = CarPlayDashboardRefresh(),
         now: @escaping () -> Date = { Date() },
         read: @escaping @MainActor () -> CarPlayDashboardCard) {
        self.refresh = refresh
        self.now = now
        self.read = read
    }

    var isRunning: Bool { apply != nil }

    func start(_ apply: @escaping (CarPlayDashboardCard) -> Void) {
        self.apply = apply
        evaluate()
    }

    func stop() {
        apply = nil
        generation += 1
        pending?.cancel()
        pending = nil
        pendingDue = nil
        refresh.reset()
    }

    private func evaluate() {
        guard apply != nil else { return }
        generation += 1
        let current = generation
        let card = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.evaluate()
            }
        }
        switch refresh.decide(card, now: now()) {
        case .skip:
            pending?.cancel()
            pending = nil
            pendingDue = nil
        case .applyNow:
            pending?.cancel()
            pending = nil
            pendingDue = nil
            refresh.applied(card, at: now())
            apply?(card)
        case .applyAt(let due):
            guard pendingDue != due else { return }
            pending?.cancel()
            pendingDue = due
            let delay = max(0, due.timeIntervalSince(now()))
            pending = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard let self, self.apply != nil else { return }
                self.pending = nil
                self.pendingDue = nil
                self.evaluate()
            }
        }
    }
}
