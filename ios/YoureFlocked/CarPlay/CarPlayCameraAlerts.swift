import CarPlay
import CoreLocation
import Observation
import UIKit

/// Camera warnings on the car's screen, as `CPNavigationAlert`s on the map
/// template, while browsing and during guidance.
///
/// They follow the phone's banner: a warning goes up when
/// `ProximityAlertEngine.activeAlert` moves to a new camera. That event
/// already applies the Alert Mode setting (near a camera, or in its field
/// of view), the alert radius with its exit hysteresis, and the camera-type
/// filter, and it runs from `ProximityMonitor` on every fix with no view, so
/// it works on a CarPlay-only launch with the phone locked. The spoken
/// warning keeps its own, stricter "can see us" rule and plays through the
/// app's voice system as before; this is the visual half.
///
/// Two things the phone's banner doesn't have:
/// - "Enable Alerts" off silences it. The banner is a passive strip inside
///   the app; this pops up over the car's map and, with another app on the
///   car's screen, as a CarPlay notification, which is what that switch
///   turns off for the phone's notifications and spoken warnings.
/// - A camera warned about in the last minute isn't warned about again,
///   like the entry haptic, so circling a block doesn't keep covering the
///   map.
///
/// CarPlay shows one navigation alert at a time and ignores a new one while
/// one is up (`CPMapTemplate.h`), so a new camera replaces the warning on
/// screen (dismiss, then present), and the same camera is never stacked.
/// With another app on the car's screen the scene's
/// `shouldShowNotificationFor` lets it through as a banner.
@MainActor
final class CarPlayCameraAlerts {

    /// Longer than CarPlay's five-second minimum, short enough not to hide
    /// the map for long.
    static let duration: TimeInterval = 8
    /// After asking CarPlay to dismiss an alert, how long to wait for it to
    /// say so before trying again from scratch.
    static let replaceTimeout: TimeInterval = 3

    private let engine: ProximityAlertEngine
    private let notifications: any ProximityNotifying
    private let authorization: @MainActor () -> CLAuthorizationStatus
    private let mapTemplate: CPMapTemplate
    private let units: @MainActor () -> DistanceUnits
    private let now: @MainActor () -> Date

    private var policy = CarPlayCameraAlertPolicy()
    private var running = false
    private var generation = 0
    private var lastCameraID: Int64?
    private var lastAuthorization: CLAuthorizationStatus?
    private var shown: (alert: CPNavigationAlert, cameraID: Int64)?
    private var statusAlert: CPNavigationAlert?
    private var pending: (alert: CPNavigationAlert, cameraID: Int64)?
    private var replacingSince: Date?

    init(
        engine: ProximityAlertEngine,
        notifications: any ProximityNotifying,
        authorization: @escaping @MainActor () -> CLAuthorizationStatus,
        mapTemplate: CPMapTemplate,
        units: @escaping @MainActor () -> DistanceUnits = { .selected() },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.engine = engine
        self.notifications = notifications
        self.authorization = authorization
        self.mapTemplate = mapTemplate
        self.units = units
        self.now = now
    }

    /// Over the app's services.
    convenience init(services: AppServices, mapTemplate: CPMapTemplate) {
        let locationManager = services.locationManager
        self.init(engine: services.proximityEngine, notifications: services.notificationManager,
                  authorization: { locationManager.authorizationStatus }, mapTemplate: mapTemplate)
    }

    /// Starts following the proximity engine. A camera already being warned
    /// about on the phone is warned about on the car at once.
    func start() {
        guard !running else { return }
        running = true
        refresh()
    }

    func stop() {
        running = false
        generation += 1
        pending = nil
        replacingSince = nil
    }

    /// From the map template's delegate.
    func alertDismissed(_ alert: CPNavigationAlert) {
        if alert === shown?.alert { shown = nil }
        if alert === statusAlert { statusAlert = nil }
    }

    // MARK: - Observation

    private struct Inputs {
        var alert: ProximityAlertEngine.ProximityAlert?
        var authorization: CLAuthorizationStatus
    }

    private func refresh() {
        guard running else { return }
        generation += 1
        let current = generation
        let inputs = withObservationTracking {
            Inputs(alert: engine.activeAlert, authorization: authorization())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.refresh()
            }
        }
        if inputs.authorization != lastAuthorization {
            lastAuthorization = inputs.authorization
            if CarPlayCameraAlertText.locationIsOff(inputs.authorization) { presentLocationOff() }
        }
        let cameraID = inputs.alert?.cameraID
        guard cameraID != lastCameraID else { return }
        lastCameraID = cameraID
        if let alert = inputs.alert { warn(about: alert) }
    }

    // MARK: - Presenting

    private var visible: CarPlayCameraAlertPolicy.Visible {
        guard let current = mapTemplate.currentNavigationAlert else { return .none }
        if let shown, current === shown.alert { return .camera(shown.cameraID) }
        return .other
    }

    private func warn(about alert: ProximityAlertEngine.ProximityAlert) {
        let action = policy.decide(cameraID: alert.cameraID, alertsEnabled: notifications.alertsEnabled,
                                   visible: visible, now: now())
        guard action != .none else { return }
        let navigationAlert = makeAlert(for: alert)
        switch action {
        case .none: return
        case .present:
            present(navigationAlert, cameraID: alert.cameraID)
        case .replace:
            replace(with: navigationAlert, cameraID: alert.cameraID)
        }
    }

    private func present(_ alert: CPNavigationAlert, cameraID: Int64) {
        shown = (alert, cameraID)
        mapTemplate.present(navigationAlert: alert, animated: true)
    }

    /// Dismisses what's up, then presents the latest camera. A second camera
    /// arriving meanwhile takes the first's place rather than queueing.
    private func replace(with alert: CPNavigationAlert, cameraID: Int64) {
        let waiting = replacingSince.map { now().timeIntervalSince($0) < Self.replaceTimeout } ?? false
        pending = (alert, cameraID)
        guard !waiting else { return }
        replacingSince = now()
        let current = generation
        mapTemplate.dismissNavigationAlert(animated: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.running, self.generation >= current else { return }
                self.replacingSince = nil
                guard let next = self.pending else { return }
                self.pending = nil
                // Something else went up meanwhile (an arrival): leave it.
                guard self.mapTemplate.currentNavigationAlert == nil else { return }
                self.present(next.alert, cameraID: next.cameraID)
            }
        }
    }

    private func makeAlert(for alert: ProximityAlertEngine.ProximityAlert) -> CPNavigationAlert {
        CPNavigationAlert(
            titleVariants: CarPlayCameraAlertText.titleVariants(camera: alert.camera, direction: alert.relativeDirection),
            subtitleVariants: CarPlayCameraAlertText.subtitleVariants(distance: alert.distance, nearbyCount: alert.nearbyCount,
                                                                     units: units()),
            image: Self.image(for: alert.camera.surveillanceType),
            primaryAction: CPAlertAction(title: CarPlayCameraAlertText.dismiss, style: .cancel) { _ in },
            secondaryAction: nil,
            duration: Self.duration
        )
    }

    /// Location access denied or restricted: no fixes, so no warnings and
    /// no puck. Says so once; only over a map with nothing else up.
    private func presentLocationOff() {
        guard mapTemplate.currentNavigationAlert == nil else { return }
        let alert = CPNavigationAlert(
            titleVariants: CarPlayCameraAlertText.locationOffTitles,
            subtitleVariants: CarPlayCameraAlertText.locationOffSubtitles,
            image: nil,
            primaryAction: CPAlertAction(title: CarPlayCameraAlertText.dismiss, style: .cancel) { _ in },
            secondaryAction: nil,
            duration: Self.duration
        )
        statusAlert = alert
        mapTemplate.present(navigationAlert: alert, animated: true)
    }

    /// The banner's type symbol in the banner's colour.
    private static func image(for type: SurveillanceType) -> UIImage? {
        let color: UIColor = switch type {
        case .alpr: .systemRed
        case .camera: .systemOrange
        case .speedCamera: .systemYellow
        case .gunshotDetector: .systemPurple
        default: .systemGray
        }
        return UIImage(systemName: type.iconName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }
}

/// Whether a camera warning goes up, and how.
struct CarPlayCameraAlertPolicy {

    /// The entry haptic's per-camera cooldown.
    static let cooldown: TimeInterval = 60

    /// What the map template shows now.
    enum Visible: Equatable {
        case none
        /// This controller's warning for a camera.
        case camera(Int64)
        /// Any other navigation alert: an arrival, a status alert.
        case other
    }

    enum Action: Equatable {
        case none
        case present
        /// Dismiss what's up, then present.
        case replace
    }

    private var warnedAt: [Int64: Date] = [:]

    mutating func decide(cameraID: Int64, alertsEnabled: Bool, visible: Visible, now: Date) -> Action {
        guard alertsEnabled else { return .none }
        warnedAt = warnedAt.filter { now.timeIntervalSince($0.value) < Self.cooldown }
        guard warnedAt[cameraID] == nil, visible != .camera(cameraID) else { return .none }
        warnedAt[cameraID] = now
        return visible == .none ? .present : .replace
    }
}

/// What the car's warnings say: the condition, never an instruction to
/// touch the phone (Apple's CarPlay guideline 2). Variants longest first;
/// CarPlay picks the longest that fits.
enum CarPlayCameraAlertText {

    static let dismiss = "Dismiss"
    static let locationOffTitles = ["Location is off", "No location"]
    static let locationOffSubtitles = ["Camera warnings need location access."]

    static func locationIsOff(_ status: CLAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    static func kind(of camera: SurveillanceCamera) -> String {
        switch camera.surveillanceType {
        case .alpr: return CameraPromptSelector.type(for: camera) == .flock ? "Flock camera" : "Plate reader"
        case .camera: return "Camera"
        case .speedCamera: return "Speed camera"
        case .gunshotDetector: return "Gunshot detector"
        case .guard_: return "Security guard"
        case .unknown: return "Surveillance device"
        }
    }

    static func place(_ direction: RelativeDirection) -> String {
        switch direction {
        case .ahead: return "ahead"
        case .right: return "on the right"
        case .left: return "on the left"
        case .behind: return "behind"
        case .nearby: return "nearby"
        }
    }

    static func titleVariants(camera: SurveillanceCamera, direction: RelativeDirection) -> [String] {
        let kind = kind(of: camera)
        return ["\(kind) \(place(direction))", kind]
    }

    static func subtitleVariants(distance: Double, nearbyCount: Int, units: DistanceUnits) -> [String] {
        let away = "\(Self.distance(distance, units: units)) away"
        guard nearbyCount > 0 else { return [away] }
        return ["\(away) \u{00B7} \(nearbyCount) more nearby", away]
    }

    /// Rounded the way the turn card rounds ("450 ft", "0.3 mi").
    static func distance(_ meters: Double, units: DistanceUnits) -> String {
        let shown = CarPlayGuidance.displayDistance(meters, units: units)
        let value = shown.value.rounded() == shown.value
            ? String(Int(shown.value))
            : String(format: "%.1f", shown.value)
        return "\(value) \(shown.unit.symbol)"
    }
}
