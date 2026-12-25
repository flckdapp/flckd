import Foundation
import CoreLocation
import Observation

@Observable
final class LocationManager: NSObject, CLLocationManagerDelegate {

    // MARK: - Published State

    var currentLocation: CLLocation?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var locationError: Error?
    var isTracking: Bool = false
    var isLocationPaused: Bool = false
    var heading: CLHeading?

    // MARK: - Configuration

    /// The key Settings' slider writes through `@AppStorage`. Named so the
    /// slider and the seeding in `init` can't drift apart on a typo.
    static let alertRadiusKey = "alertRadius"

    var alertRadius: CLLocationDistance = 200
    var distanceFilter: CLLocationDistance = 25

    /// Mirrors the `CLLocationManager` setting of the same name, which is
    /// write-only from outside, so navigation mode can be seen to have
    /// taken effect.
    private(set) var pausesLocationUpdatesAutomatically: Bool = true

    /// Distance filter while a guidance session is running. Turn-by-turn needs
    /// finer updates than proximity alerting does, and iOS must not pause them
    /// when the car stops at a light.
    static let navigationDistanceFilter: CLLocationDistance = 10
    static let idleDistanceFilter: CLLocationDistance = 25

    // MARK: - Callbacks

    var onProximityEnter: ((SurveillanceCamera, CLLocationDistance) -> Void)?

    /// Set by the guidance session's location adapter. Kept out of observation
    /// because assigning a closure is not a state change any view should
    /// re-render for.
    @ObservationIgnored var navigationSink: ((CLLocation) -> Void)?
    @ObservationIgnored var headingSink: ((CLHeading) -> Void)?

    /// Set by `ProximityMonitor`. Called once each time `currentLocation`
    /// takes a new fix, real or simulated, so camera warnings don't depend on
    /// a view observing this object.
    @ObservationIgnored var proximitySink: ((CLLocation) -> Void)?

    #if DEBUG
    @ObservationIgnored private var debugSource = DebugLocationSource<CLLocation>()
    @ObservationIgnored private var latestRealHeading: CLHeading?
    private(set) var simulatedSourceActive = false

    func beginSimulatedSource() -> UUID {
        let token = debugSource.begin()
        simulatedSourceActive = true
        heading = nil
        return token
    }

    func ingestSimulated(_ location: CLLocation, token: UUID) {
        guard let selected = debugSource.simulated(location, token: token) else { return }
        currentLocation = selected
        locationError = nil
        // The simulation wrapper delivers directly to Ferrostar. Never echo
        // this fix through navigationSink and create a second guidance update.
        proximitySink?(selected)
    }

    func endSimulatedSource(_ token: UUID) {
        guard debugSource.token == token else { return }
        currentLocation = debugSource.end(token)
        heading = latestRealHeading
        simulatedSourceActive = false
        // The restored real fix is new to proximity detection: it arrived
        // while the simulation held the shared position.
        if let restored = currentLocation { proximitySink?(restored) }
    }
    #endif

    // MARK: - Private

    private let manager = CLLocationManager()
    private var hasRequestedAlways: Bool = false

    /// Whether the app may show a location permission prompt without being
    /// asked to: only once the phone's tabs have appeared (`allowPrompts()`),
    /// which is after the first-run screen. CarPlay can launch the app with
    /// the phone locked and that window never built, and no documentation
    /// says where iOS shows a prompt then; the Always upgrade in particular
    /// is shown once ever, so it must not be spent on a locked phone nobody
    /// is looking at. An existing grant still starts tracking at once.
    @ObservationIgnored private(set) var promptsAllowed = false

    /// Whether some screen asked for heading updates, so leaving navigation
    /// mode doesn't switch off the compass the map is still using.
    private var headingRequested: Bool = false

    override init() {
        super.init()
        // Same trap as the fetch radius: Settings pushed this on change and
        // nothing read it back, so a user who widened their alert radius got
        // the 200 m default again on the next launch while Settings showed
        // the wider value. This one decides whether a warning fires at all.
        let storedAlertRadius = UserDefaults.standard.double(forKey: Self.alertRadiusKey)
        if storedAlertRadius > 0 { alertRadius = storedAlertRadius }
        manager.delegate = self
        // Known from the first read, not only after the delegate's first
        // callback: the first-run screen is shown or skipped on it at launch.
        authorizationStatus = manager.authorizationStatus
        preciseLocation = manager.accuracyAuthorization == .fullAccuracy
        manager.desiredAccuracy = desiredAccuracy
        manager.distanceFilter = distanceFilter
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = true
    }

    // MARK: - Authorization

    /// Called by the phone's tabs when they appear.
    func allowPrompts() {
        promptsAllowed = true
    }

    /// The first-run screen's first request, made by the tap on its
    /// Continue button. Not followed by the Always request: that waits for
    /// a tap of its own (`requestAlwaysUpgrade()`).
    func requestWhenInUse() {
        authorizationStatus = manager.authorizationStatus
        guard authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// The first-run screen's second request. iOS shows this prompt once
    /// ever, and not at all after Allow Once, so it is asked for only after
    /// the screen has said what Always is for.
    func requestAlwaysUpgrade() {
        authorizationStatus = manager.authorizationStatus
        guard authorizationStatus == .authorizedWhenInUse else { return }
        hasRequestedAlways = true
        manager.requestAlwaysAuthorization()
    }

    /// Asks for When In Use if never asked, then for Always. Does nothing
    /// until the phone's tabs have allowed prompts. After the first-run
    /// screen the first request only has something to ask when iOS reports
    /// "not asked" again: Allow Once on an earlier launch, or reset
    /// permissions. The Always request is made on every launch while
    /// access is While Using; iOS ignores it once that prompt has been shown.
    func requestAuthorizationIfNeeded() {
        authorizationStatus = manager.authorizationStatus
        guard promptsAllowed else { return }
        switch authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse where !hasRequestedAlways:
            hasRequestedAlways = true
            manager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    // MARK: - Fine Tracking (GPS)

    func startTracking() {
        // Don't call CLLocationManager.locationServicesEnabled() here: it
        // makes a blocking XPC call and Xcode flags it for main-thread
        // unresponsiveness. If services are disabled system-wide, Core
        // Location reports CLError.denied via didFailWithError instead.
        manager.startUpdatingLocation()
        isTracking = true
        isLocationPaused = false
        manager.startMonitoringSignificantLocationChanges()
    }

    func stopTracking() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        isTracking = false
        isLocationPaused = false
    }

    // MARK: - Navigation Mode

    /// Tightens location delivery for turn-by-turn guidance and restores the
    /// proximity-alerting defaults afterwards, unless a car screen still
    /// shows the driving map (`carScreen(_:connected:)`).
    ///
    /// Deliberately does not start or stop the shared `CLLocationManager`:
    /// proximity warning is the app's primary job and must keep running
    /// whether or not a route is being navigated.
    func setNavigationMode(_ active: Bool) {
        navigating = active
        applyDelivery()
        if active {
            manager.startUpdatingHeading()
        } else if !headingRequested {
            manager.stopUpdatingHeading()
        }
    }

    // MARK: - Car Screens

    /// A CarPlay screen that draws the driving map.
    enum CarScreen: Hashable {
        case main, dashboard
    }

    /// While a car screen is connected, fixes come as they do during
    /// guidance, every 10 m, and iOS may not pause them: the car map draws
    /// the car from them, trip or no trip. With the idle settings a drive
    /// that started after iOS had paused updates showed the car where it was
    /// parked until a significant-change fix restarted them, 500 m or more
    /// later, and fixes 25 m apart had the puck cut across every corner.
    func carScreen(_ screen: CarScreen, connected: Bool) {
        if connected { carScreens.insert(screen) } else { carScreens.remove(screen) }
        applyDelivery()
    }

    @ObservationIgnored private var navigating = false
    @ObservationIgnored private var carScreens = Set<CarScreen>()

    // MARK: - Accuracy

    /// Mirrors the `CLLocationManager` setting, chosen by
    /// `LocationAccuracyPolicy` from charging, guidance, car screens and
    /// precise-location permission.
    @ObservationIgnored private(set) var desiredAccuracy: CLLocationAccuracy = LocationAccuracyPolicy.idle
    @ObservationIgnored private(set) var charging = false
    @ObservationIgnored private(set) var preciseLocation = true

    /// Whether the phone is plugged in (`ChargingMonitor`).
    func setCharging(_ pluggedIn: Bool) {
        charging = pluggedIn
        applyDelivery()
    }

    /// The precise-location permission half of the authorization callback,
    /// separate so a test can feed it without Core Location.
    func ingest(accuracyAuthorization: CLAccuracyAuthorization) {
        preciseLocation = accuracyAuthorization == .fullAccuracy
        applyDelivery()
    }

    /// Sets the distance filter, auto-pause and accuracy for guidance or a
    /// car screen, or the idle defaults. Restarts updates iOS has paused when
    /// they're needed for driving: Core Location never resumes a paused
    /// manager by itself.
    private func applyDelivery() {
        let driving = navigating || !carScreens.isEmpty
        desiredAccuracy = LocationAccuracyPolicy.desiredAccuracy(
            charging: charging, tripRunning: navigating, carPlayConnected: !carScreens.isEmpty,
            preciseLocation: preciseLocation)
        if manager.desiredAccuracy != desiredAccuracy { manager.desiredAccuracy = desiredAccuracy }
        distanceFilter = driving ? Self.navigationDistanceFilter : Self.idleDistanceFilter
        manager.distanceFilter = distanceFilter
        pausesLocationUpdatesAutomatically = !driving
        manager.pausesLocationUpdatesAutomatically = pausesLocationUpdatesAutomatically
        if driving, isLocationPaused, isTracking {
            manager.startUpdatingLocation()
            isLocationPaused = false
        }
    }

    // MARK: - Heading (independent of tracking)

    func startHeading() {
        headingRequested = true
        manager.startUpdatingHeading()
    }

    func stopHeading() {
        headingRequested = false
        manager.stopUpdatingHeading()
        heading = nil
    }

    // MARK: - Proximity Check

    func checkProximity(to cameras: [SurveillanceCamera]) -> [(camera: SurveillanceCamera, distance: CLLocationDistance)] {
        guard let location = currentLocation else { return [] }

        return cameras.compactMap { camera in
            let cameraLocation = CLLocation(latitude: camera.latitude, longitude: camera.longitude)
            let distance = location.distance(from: cameraLocation)
            guard distance <= alertRadius else { return nil }
            return (camera: camera, distance: distance)
        }
        .sorted { $0.distance < $1.distance }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        ingest(location)

        // iOS auto-pauses fine GPS when the user is stationary
        // (pausesLocationUpdatesAutomatically) and never restarts it on its
        // own. Significant-location-change monitoring keeps running, so a
        // location arriving while paused means the user is moving again.
        // Restart fine updates so proximity alerts resume without the user
        // having to open the app.
        if isLocationPaused, isTracking {
            manager.startUpdatingLocation()
            isLocationPaused = false
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        ingest(newHeading)
    }

    /// The state update half of the delegate callbacks, separated from the
    /// `CLLocationManager` bookkeeping so a test can feed a fix in without
    /// Core Location running.
    func ingest(_ location: CLLocation) {
        #if DEBUG
        guard let location = debugSource.real(location) else { return }
        #endif
        currentLocation = location
        locationError = nil
        navigationSink?(location)
        proximitySink?(location)
    }

    func ingest(_ newHeading: CLHeading) {
        #if DEBUG
        latestRealHeading = newHeading
        guard debugSource.token == nil else { return }
        #endif
        heading = newHeading
        headingSink?(newHeading)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        #if DEBUG
        guard debugSource.token == nil else { return }
        #endif
        // CLError.denied covers both app-level denial and the system-wide
        // Location Services toggle being off, so map both to servicesDisabled.
        if (error as? CLError)?.code == .denied {
            locationError = LocationError.servicesDisabled
        } else {
            locationError = error
        }
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        isLocationPaused = true
    }

    func locationManagerDidResumeLocationUpdates(_ manager: CLLocationManager) {
        isLocationPaused = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        ingest(accuracyAuthorization: manager.accuracyAuthorization)

        switch authorizationStatus {
        case .authorizedAlways:
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            startTracking()
        case .authorizedWhenInUse:
            startTracking()
            if !hasRequestedAlways, promptsAllowed {
                hasRequestedAlways = true
                manager.requestAlwaysAuthorization()
            }
        case .denied, .restricted:
            stopTracking()
        default:
            break
        }
    }
}

// MARK: - Location Errors

enum LocationError: LocalizedError {
    case servicesDisabled
    case authorizationDenied

    var errorDescription: String? {
        switch self {
        case .servicesDisabled: return "Location services are disabled. Enable them in Settings."
        case .authorizationDenied: return "Location access denied. Enable in Settings > Privacy > Location."
        }
    }
}
