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
///   map. The minute starts when the warning is actually on screen.
///
/// Showing is `CarPlayNavigationAlerts`' job, which also holds the arrival:
/// one alert at a time, a newer camera updating the warning in place. With
/// another app on the car's screen the scene's `shouldShowNotificationFor`
/// lets it through as a banner. Location access denied or restricted asks
/// for "Location is off", which shows once nothing else is up.
@MainActor
final class CarPlayCameraAlerts {

    /// Longer than CarPlay's five-second minimum, short enough not to hide
    /// the map for long.
    static let duration: TimeInterval = 8

    private let engine: ProximityAlertEngine
    private let notifications: any ProximityNotifying
    private let authorization: @MainActor () -> CLAuthorizationStatus
    private let alerts: CarPlayNavigationAlerts
    private let units: @MainActor () -> DistanceUnits
    private let now: @MainActor () -> Date

    private var policy = CarPlayCameraAlertPolicy()
    private var running = false
    private var generation = 0
    private var lastCameraID: Int64?
    private var lastAuthorization: CLAuthorizationStatus?

    init(
        engine: ProximityAlertEngine,
        notifications: any ProximityNotifying,
        authorization: @escaping @MainActor () -> CLAuthorizationStatus,
        alerts: CarPlayNavigationAlerts,
        units: @escaping @MainActor () -> DistanceUnits = { .selected() },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.engine = engine
        self.notifications = notifications
        self.authorization = authorization
        self.alerts = alerts
        self.units = units
        self.now = now
    }

    /// Over the app's services.
    convenience init(services: AppServices, alerts: CarPlayNavigationAlerts) {
        let locationManager = services.locationManager
        self.init(engine: services.proximityEngine, notifications: services.notificationManager,
                  authorization: { locationManager.authorizationStatus }, alerts: alerts)
    }

    /// Starts following the proximity engine. A camera already being warned
    /// about on the phone is warned about on the car at once.
    func start() {
        guard !running else { return }
        running = true
        let now = now
        alerts.onCameraShown = { [weak self] id in self?.policy.recordShown(cameraID: id, now: now()) }
        refresh()
    }

    func stop() {
        running = false
        generation += 1
        alerts.onCameraShown = nil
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
            alerts.setLocationOff(CarPlayCameraAlertText.locationIsOff(inputs.authorization) ? Self.locationOffContent : nil)
        }
        let cameraID = inputs.alert?.cameraID
        guard cameraID != lastCameraID else { return }
        lastCameraID = cameraID
        if let alert = inputs.alert { warn(about: alert) }
    }

    private func warn(about alert: ProximityAlertEngine.ProximityAlert) {
        // The same camera already up, or waiting its turn: nothing to add.
        guard alerts.wantedCameraID != alert.cameraID,
              policy.shouldWarn(cameraID: alert.cameraID, alertsEnabled: notifications.alertsEnabled, now: now()) else { return }
        alerts.showCamera(Self.content(for: alert, units: units()), cameraID: alert.cameraID)
    }

    static func content(for alert: ProximityAlertEngine.ProximityAlert, units: DistanceUnits) -> CarPlayNavigationAlerts.Content {
        .init(titles: CarPlayCameraAlertText.titleVariants(camera: alert.camera, direction: alert.relativeDirection),
              subtitles: CarPlayCameraAlertText.subtitleVariants(distance: alert.distance, nearbyCount: alert.nearbyCount, units: units),
              action: CarPlayCameraAlertText.dismiss, duration: duration)
    }

    static let locationOffContent = CarPlayNavigationAlerts.Content(
        titles: CarPlayCameraAlertText.locationOffTitles, subtitles: CarPlayCameraAlertText.locationOffSubtitles,
        action: CarPlayCameraAlertText.dismiss, duration: duration)
}

/// Whether a camera is warned about: not with "Enable Alerts" off, and not
/// again within a minute of its warning being on screen.
struct CarPlayCameraAlertPolicy {

    /// The entry haptic's per-camera cooldown.
    static let cooldown: TimeInterval = 60

    private var shownAt: [Int64: Date] = [:]

    func shouldWarn(cameraID: Int64, alertsEnabled: Bool, now: Date) -> Bool {
        guard alertsEnabled else { return false }
        guard let shown = shownAt[cameraID] else { return true }
        return now.timeIntervalSince(shown) >= Self.cooldown
    }

    /// The warning for `cameraID` is on screen; the minute starts now.
    mutating func recordShown(cameraID: Int64, now: Date) {
        shownAt = shownAt.filter { now.timeIntervalSince($0.value) < Self.cooldown }
        shownAt[cameraID] = now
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
