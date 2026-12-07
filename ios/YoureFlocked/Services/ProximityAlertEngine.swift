import Foundation
import CoreLocation
import Observation
import UIKit

// MARK: - Relative Direction

/// Bucketed direction from the user toward a camera, relative to user's heading.
enum RelativeDirection: String, CaseIterable {
    case ahead = "Ahead"
    case right = "Right"
    case behind = "Behind"
    case left = "Left"
    case nearby = "Nearby" // Heading unavailable

    /// Classify a relative bearing (0–360, where 0 = directly ahead) into a direction bucket.
    static func from(relativeBearing: Double) -> RelativeDirection {
        let angle = relativeBearing.truncatingRemainder(dividingBy: 360)
        let normalized = angle < 0 ? angle + 360 : angle

        switch normalized {
        case 0..<45, 315..<360:
            return .ahead
        case 45..<135:
            return .right
        case 135..<225:
            return .behind
        case 225..<315:
            return .left
        default:
            return .nearby
        }
    }

    /// Rotation angle for a direction arrow icon (degrees, clockwise from up).
    var arrowRotation: Double {
        switch self {
        case .ahead: return 0
        case .right: return 90
        case .behind: return 180
        case .left: return 270
        case .nearby: return 0
        }
    }
}

// MARK: - Proximity Alert Engine

/// Owns proximity alerting: which camera is being warned about, the
/// hysteresis and cooldown around that decision, the haptics, and the trip
/// tally.
///
/// Lives at app scope rather than on a view. It used to sit in
/// `MapViewModel`, which a view owns, so warnings only surfaced while the map
/// was on screen; a driver with a route open was told nothing. Alerting is the
/// app's primary job and cannot depend on which tab is visible.
@Observable @MainActor
final class ProximityAlertEngine {

    @ObservationIgnored var voiceContext: (() -> VoicePlaybackContext)?
    @ObservationIgnored private var speechTrack = CameraSpeechTrack()
    @ObservationIgnored private var speechEntries: [Int64: Date] = [:]
    @ObservationIgnored private var speechPasses = Set<Int64>()
    @ObservationIgnored private var speechRoute: [CLLocationCoordinate2D]?
    @ObservationIgnored private var speechProgress = 0.0
    @ObservationIgnored private var speechOnRoute = false
    @ObservationIgnored private var speechExposure: CameraObservability.RouteExposure?
    @ObservationIgnored private var exposureTask: Task<Void, Never>?
    @ObservationIgnored private var exposureGeneration = UUID()
    @ObservationIgnored private var exposureCameras: [SurveillanceCamera] = []
    @ObservationIgnored private var routeCameraSeed: [SurveillanceCamera] = []
    @ObservationIgnored private var lastCountProgress = 0.0
    @ObservationIgnored private var cameraFilter = CameraTypeFilter.fromDefaults()
    #if DEBUG
    @ObservationIgnored private var cameraDiagnosticStates: [Int64: String] = [:]
    #endif

    var routeExposedCount: Int { speechExposure?.windowsByCamera.count ?? 0 }

    func waitForExposure() async { await exposureTask?.value }
    func beginNavigationTally() { navigationStats = TripStats() }

    func setSpeechRoute(_ path: [CLLocationCoordinate2D]?, cameras: [SurveillanceCamera] = [],
                        filter: CameraTypeFilter = .fromDefaults()) {
        #if DEBUG
        if let exposure = speechExposure {
            for (index, id) in exposure.orderedIDs.enumerated() where speechEntries[id] == nil {
                CameraDiagnostics.record(ordinal: index + 1, stage: "notRequested", reason: "routeEndedBeforeEntry")
            }
        }
        cameraDiagnosticStates.removeAll()
        #endif
        exposureTask?.cancel()
        exposureGeneration = UUID()
        speechRoute = path
        speechProgress = 0
        speechOnRoute = false
        speechExposure = nil
        exposureCameras = []
        routeCameraSeed = cameras
        cameraFilter = filter
        lastCountProgress = 0
        speechTrack = CameraSpeechTrack()
        speechPasses.removeAll()
        speechEntries.removeAll()
        VoicePromptPlayer.shared.cancel(.camera)
        VoicePromptPlayer.shared.updateCameraEligibility(CameraSpeechEligibility())
        if path != nil { refreshSpeechExposure(cameras.sorted { $0.id < $1.id }) }
    }

    func updateSpeechProgress(traveled: Double, onRoute: Bool) {
        speechProgress = max(0, traveled)
        speechOnRoute = onRoute
        if onRoute, let exposure = speechExposure {
            let passed = exposure.passedIDs(from: lastCountProgress, to: speechProgress)
            for camera in exposureCameras where passed.contains(camera.id) { recordEncounter(camera: camera) }
        }
        if speechExposure != nil || !onRoute { lastCountProgress = speechProgress }
    }

    private func refreshSpeechExposure(_ cameras: [SurveillanceCamera]) {
        let cameras = cameras.filter(cameraFilter.allows).sorted { $0.id < $1.id }
        guard let path = speechRoute,
              cameras != exposureCameras || (speechExposure == nil && exposureTask == nil) else { return }
        exposureCameras = cameras
        speechExposure = nil
        VoicePromptPlayer.shared.cancel(.camera)
        VoicePromptPlayer.shared.updateCameraEligibility(CameraSpeechEligibility())
        exposureTask?.cancel()
        let generation = UUID()
        exposureGeneration = generation
        let sortedCameras = cameras.sorted { $0.id < $1.id }
        exposureCameras = sortedCameras
        exposureTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                CameraObservability.RouteExposure.build(path: path, cameras: sortedCameras)
            }
            let exposure = await withTaskCancellationHandler {
                await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.exposureGeneration == generation else { return }
            self.speechExposure = exposure
            // Exposure can finish between sparse fixes. Reconcile from the
            // last counted progress, not from the async task's completion tick.
            if self.speechOnRoute {
                let passed = exposure.passedIDs(from: self.lastCountProgress, to: self.speechProgress)
                for camera in cameras where passed.contains(camera.id) { self.recordEncounter(camera: camera) }
            }
            #if DEBUG
            CameraDiagnostics.record(stage: "route", exposed: exposure.windowsByCamera.count,
                nearbyNotExposed: cameras.count - exposure.windowsByCamera.count)
            for index in exposure.orderedIDs.indices { CameraDiagnostics.record(ordinal: index + 1, stage: "exposed") }
            #endif
        }
    }

    /// Refetch once the user has travelled this fraction of the fetch radius
    /// from the centre of what's cached, leaving the rest as headroom ahead.
    private let cameraRefreshFraction: Double = 0.5

    // MARK: - Trip Encounter Tracking

    struct TripStats {
        var alprCount: Int = 0
        var speedCount: Int = 0
        var otherCount: Int = 0
        var encounteredCameraIDs: Set<Int64> = []

        var totalCount: Int { alprCount + speedCount + otherCount }
        var isEmpty: Bool { totalCount == 0 }

        var summary: String {
            var parts: [String] = []
            if alprCount > 0 { parts.append("\(alprCount) ALPR") }
            if speedCount > 0 { parts.append("\(speedCount) speed") }
            if otherCount > 0 { parts.append("\(otherCount) other") }
            return parts.isEmpty ? "No cameras" : parts.joined(separator: ", ")
        }
    }

    var tripStats = TripStats()
    private(set) var navigationStats = TripStats()
    var showTripSummary: Bool = false
    private var tripWasActive: Bool = false

    func recordEncounter(camera: SurveillanceCamera) {
        guard cameraFilter.allows(camera) else { return }
        if speechRoute != nil { Self.record(camera, in: &navigationStats) }
        Self.record(camera, in: &tripStats)
    }

    private static func record(_ camera: SurveillanceCamera, in tripStats: inout TripStats) {
        guard !tripStats.encounteredCameraIDs.contains(camera.osmID) else { return }
        tripStats.encounteredCameraIDs.insert(camera.osmID)

        switch camera.surveillanceType {
        case .alpr: tripStats.alprCount += 1
        case .speedCamera: tripStats.speedCount += 1
        default: tripStats.otherCount += 1
        }
    }

    /// The map's follow mode is the proxy for "a trip is under way", and it
    /// lives on the map view model, so it is passed in rather than reached for.
    func checkTripEnd(isFollowingUser: Bool) {
        if tripWasActive && !isFollowingUser {
            if !tripStats.isEmpty {
                showTripSummary = true
            }
            tripWasActive = false
        } else if isFollowingUser {
            tripWasActive = true
        }
    }

    func resetTrip() {
        tripStats = TripStats()
        showTripSummary = false
    }

    // MARK: - Proximity Alert State

    /// The currently displayed proximity alert (drives the banner).
    /// When non-nil, the banner is visible.
    var activeAlert: ProximityAlert?

    /// Rich proximity alert model for the non-modal banner.
    struct ProximityAlert: Equatable {
        let cameraID: Int64
        let camera: SurveillanceCamera
        var distance: CLLocationDistance
        var bearing: Double                     // Absolute compass bearing from user to camera
        var relativeBearing: Double?            // Relative to user heading (nil = heading unavailable)
        var relativeDirection: RelativeDirection
        var nearbyCount: Int                    // Other cameras also within radius
        let enteredAt: Date                     // When user first entered this camera's radius
        var hasTriggeredVeryClose: Bool          // One-shot: triggered "very close" haptic

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.cameraID == rhs.cameraID
        }
    }

    // MARK: - Proximity State Machine

    /// Hysteresis: exit radius is 20% larger than enter radius to prevent flicker at boundary.
    private let exitRadiusMultiplier: Double = 1.2

    /// Beyond this many exit radii the banner goes at once, without grace.
    private let farJumpMultiplier: Double = 2

    /// Grace period (seconds) after exiting radius before dismissing the banner.
    private let exitGraceDuration: TimeInterval = 8.0

    /// Per-camera cooldown: don't re-trigger haptics within this window.
    private let cameraCooldownDuration: TimeInterval = 60.0

    /// Distance threshold for "very close" escalation haptic.
    private let veryCloseRadius: CLLocationDistance = 60

    /// Minimum speed (m/s) to suppress haptics when stationary (e.g., parked).
    private let stationarySpeedThreshold: CLLocationSpeed = 3.0

    /// Exit grace timer, cancelled if the user re-enters the radius.
    private var exitGraceTask: Task<Void, Never>?

    /// Per-camera cooldown timestamps (cameraID → last entry time).
    private var cameraCooldowns: [Int64: Date] = [:]

    /// Whether we are in exit-grace (camera left radius, waiting before dismiss).
    private var isInExitGrace: Bool = false

    // MARK: - Proximity Alert Handling

    /// Main proximity update, called on every location change.
    /// Implements hysteresis, per-camera cooldown, haptic triggers, and banner state.
    func handleLocationUpdate(
        location: CLLocation,
        heading: CLHeading?,
        cameraStore: CameraStore,
        notificationManager: any ProximityNotifying,
        liveActivityManager: LiveActivityManager?,
        alertRadius: CLLocationDistance,
        alertMode: AlertMode,
        enableHaptics: Bool,
        filter: CameraTypeFilter = .fromDefaults()
    ) {
        applyCameraFilter(filter)
        refreshCamerasIfNeeded(around: location.coordinate, cameraStore: cameraStore)
        if let alert = activeAlert, !filter.allows(alert.camera) {
            cancelExitGrace()
            activeAlert = nil
        }

        let nearby = cameraStore.checkProximity(
            location: location,
            alertRadius: alertRadius,
            alertMode: alertMode,
            filter: filter
        )

        let exitRadius = alertRadius * exitRadiusMultiplier
        let compassHeading = heading?.trueHeading
        let userHeading: Double? = if let h = compassHeading, h >= 0 {
            h
        } else if location.course >= 0 {
            location.course
        } else {
            nil
        }

        updateCameraSpeech(location: location, cameraStore: cameraStore, alertRadius: alertRadius,
                           inFieldOfView: alertMode == .inFieldOfView, alertsEnabled: notificationManager.alertsEnabled,
                           filter: filter)

        // Check cameras within exit radius for hysteresis.
        // Bounding-box prefilter first: a full CLLocation/haversine pass
        // over thousands of stored cameras on every location update is
        // measurable main-thread work.
        let exitLatWindow = exitRadius * 1.5 / 111_000.0
        let exitLonWindow = exitLatWindow / max(0.2, cos(location.coordinate.latitude * .pi / 180))
        let withinExitRadius = cameraStore.cameras.compactMap { camera -> (camera: SurveillanceCamera, distance: CLLocationDistance)? in
            guard abs(camera.latitude - location.coordinate.latitude) <= exitLatWindow,
                  abs(camera.longitude - location.coordinate.longitude) <= exitLonWindow,
                  filter.allows(camera) else { return nil }
            let cameraLocation = CLLocation(latitude: camera.latitude, longitude: camera.longitude)
            let distance = location.distance(from: cameraLocation)
            guard distance <= exitRadius else { return nil }

            if alertMode == .inFieldOfView {
                guard camera.isInFieldOfView(from: location.coordinate) else { return nil }
            }

            return (camera: camera, distance: distance)
        }.sorted { $0.distance < $1.distance }

        if let closest = alertTarget(in: nearby, location: location, heading: userHeading) {
            // Camera within enter radius: show or update the banner.
            let absoluteBearing = closest.camera.bearing(from: location.coordinate)
            let relBearing: Double? = userHeading.map {
                (absoluteBearing - $0).truncatingRemainder(dividingBy: 360)
            }
            let normalizedRelBearing = relBearing.map { $0 < 0 ? $0 + 360 : $0 }
            let direction: RelativeDirection = normalizedRelBearing.map { RelativeDirection.from(relativeBearing: $0) } ?? .nearby

            let isNewCamera = activeAlert?.cameraID != closest.camera.osmID

            if isNewCamera {
                cancelExitGrace()

                let isOnCooldown = isCameraOnCooldown(closest.camera.osmID)
                let isMoving = location.speed >= stationarySpeedThreshold

                activeAlert = ProximityAlert(
                    cameraID: closest.camera.osmID,
                    camera: closest.camera,
                    distance: closest.distance,
                    bearing: absoluteBearing,
                    relativeBearing: normalizedRelBearing,
                    relativeDirection: direction,
                    nearbyCount: max(0, nearby.count - 1),
                    enteredAt: Date(),
                    hasTriggeredVeryClose: false
                )

                if enableHaptics && !isOnCooldown && isMoving {
                    triggerEntryHaptic()
                }

                setCameraCooldown(closest.camera.osmID)
                notificationManager.sendProximityAlert(for: closest.camera, distance: closest.distance)

            } else {
                // Same camera: update distance, bearing, and direction in place.
                cancelExitGrace()
                activeAlert?.distance = closest.distance
                activeAlert?.bearing = absoluteBearing
                activeAlert?.relativeBearing = normalizedRelBearing
                activeAlert?.relativeDirection = direction
                activeAlert?.nearbyCount = max(0, nearby.count - 1)


                // "Very close" escalation haptic (one-shot)
                if enableHaptics,
                   closest.distance <= veryCloseRadius,
                   activeAlert?.hasTriggeredVeryClose == false,
                   location.speed >= stationarySpeedThreshold {
                    activeAlert?.hasTriggeredVeryClose = true
                    triggerVeryCloseHaptic()
                }
            }

        } else if activeAlert != nil {
            // No camera within enter radius: check the hysteresis zone.
            if let currentAlertID = activeAlert?.cameraID,
               withinExitRadius.contains(where: { $0.camera.osmID == currentAlertID }) {
                // Still within exit radius: update distance but keep the banner.
                if let match = withinExitRadius.first(where: { $0.camera.osmID == currentAlertID }) {
                    let absoluteBearing = match.camera.bearing(from: location.coordinate)
                    let relBearing: Double? = userHeading.map {
                        (absoluteBearing - $0).truncatingRemainder(dividingBy: 360)
                    }
                    let normalizedRelBearing = relBearing.map { $0 < 0 ? $0 + 360 : $0 }
                    let direction: RelativeDirection = normalizedRelBearing.map { RelativeDirection.from(relativeBearing: $0) } ?? .nearby

                    activeAlert?.distance = match.distance
                    activeAlert?.bearing = absoluteBearing
                    activeAlert?.relativeBearing = normalizedRelBearing
                    activeAlert?.relativeDirection = direction
                }
            } else if let camera = activeAlert?.camera,
                      location.distance(from: CLLocation(latitude: camera.latitude, longitude: camera.longitude))
                        > exitRadius * farJumpMultiplier {
                // A fix far past the radius isn't the car easing out of range:
                // a simulated drive ending restores the real fix, which can be
                // miles away, and a coarse fix can land far off. The banner
                // goes at once instead of showing that distance for the grace
                // period ("ALPR · 4.5 mi" after a trip).
                cancelExitGrace()
                activeAlert = nil
            } else {
                // Beyond exit radius: keep updating distance while grace is active.
                if let camera = activeAlert?.camera {
                    let cameraLocation = CLLocation(latitude: camera.latitude, longitude: camera.longitude)
                    let currentDistance = location.distance(from: cameraLocation)
                    let absoluteBearing = camera.bearing(from: location.coordinate)
                    let relBearing: Double? = userHeading.map {
                        (absoluteBearing - $0).truncatingRemainder(dividingBy: 360)
                    }
                    let normalizedRelBearing = relBearing.map { $0 < 0 ? $0 + 360 : $0 }
                    let direction: RelativeDirection = normalizedRelBearing.map { RelativeDirection.from(relativeBearing: $0) } ?? .nearby

                    activeAlert?.distance = currentDistance
                    activeAlert?.bearing = absoluteBearing
                    activeAlert?.relativeBearing = normalizedRelBearing
                    activeAlert?.relativeDirection = direction
                }

                if !isInExitGrace {
                    startExitGrace()
                }
            }
        }

        if let liveActivityManager {
            let nearestType = nearby.first?.camera.surveillanceType.rawValue ?? ""
            let nearestDist = nearby.first?.distance ?? -1
            let nearestBearing = nearby.first.map { $0.camera.bearing(from: location.coordinate) } ?? 0
            Task {
                await liveActivityManager.update(
                    nearbyCameraCount: nearby.count,
                    nearestDistance: nearestDist,
                    nearestBearing: nearestBearing,
                    nearestCameraType: nearestType,
                    isTracking: true,
                    alertRadius: alertRadius
                )
            }
        }
    }

    /// Which camera inside the radius the warning is about.
    ///
    /// It used to be simply the nearest. A camera just passed, or one on a
    /// side street beside the road, stays the nearest for a while, so the
    /// next camera ahead was warned about only once it got nearer than that
    /// one: with cameras 300 m apart, at 150 m instead of at the radius. Half
    /// the cameras in a dense area have another within 200 m.
    ///
    /// So a moving car is warned about the nearest camera it hasn't been
    /// warned about in the last minute, unless that camera is behind it.
    /// Otherwise the warning stays on its camera while that camera is inside
    /// the radius, rather than going back to one already passed, and falls
    /// to the nearest when it isn't.
    private func alertTarget(
        in nearby: [(camera: SurveillanceCamera, distance: CLLocationDistance)],
        location: CLLocation,
        heading: Double?
    ) -> (camera: SurveillanceCamera, distance: CLLocationDistance)? {
        if let heading, location.speed >= stationarySpeedThreshold,
           let fresh = nearby.first(where: { candidate in
               guard !isCameraOnCooldown(candidate.camera.osmID) else { return false }
               let bearing = candidate.camera.bearing(from: location.coordinate) - heading
               return RelativeDirection.from(relativeBearing: bearing) != .behind
           }) {
            return fresh
        }
        if let current = activeAlert?.cameraID,
           let held = nearby.first(where: { $0.camera.osmID == current }) {
            return held
        }
        return nearby.first
    }

    // MARK: - Keeping Cameras Current

    func updateCameraSpeech(location: CLLocation, cameraStore: CameraStore, alertRadius: Double,
                            inFieldOfView: Bool, alertsEnabled: Bool, filter: CameraTypeFilter = .fromDefaults()) {
        applyCameraFilter(filter)
        speechTrack.append(location)
        let context = voiceContext?() ?? VoicePlaybackContext()
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= CameraExposureGeometry.radiusMeters else {
            VoicePromptPlayer.shared.updateCameraEligibility(CameraSpeechEligibility())
            return
        }
        let allCameras = context.navigating
            ? Array(Dictionary((routeCameraSeed + cameraStore.cameras).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values).sorted { $0.id < $1.id }
            : cameraStore.cameras
        let cameras = allCameras.filter(filter.allows)
        if context.navigating { refreshSpeechExposure(cameras) }
        else {
            for camera in cameras where speechTrack.permits(camera, at: location) { recordEncounter(camera: camera) }
        }
        let settings = VoiceSettings.fromDefaults()
        #if DEBUG
        if let exposure = speechExposure {
            for (index, id) in exposure.orderedIDs.enumerated() {
                guard let camera = cameras.first(where: { $0.id == id }) else { continue }
                let reason: String
                if !alertsEnabled { reason = "alertsOff" }
                else if !speechOnRoute { reason = "offRoute" }
                else if let type = CameraPromptSelector.type(for: camera), !settings.allows(.camera(type), context: context) { reason = "voiceDisabled" }
                else if speechEntries[id] != nil { reason = "entryRequested" }
                else if exposure.permits(camera: camera, progress: speechProgress, alertRadius: alertRadius, passing: false,
                    position: location.coordinate, course: location.course) { reason = "eligible" }
                else { reason = "outsideEntryWindow" }
                if cameraDiagnosticStates[id] != reason {
                    cameraDiagnosticStates[id] = reason
                    CameraDiagnostics.record(ordinal: index + 1, stage: "eligibility", reason: reason)
                }
            }
        }
        #endif
        struct Candidate {
            let camera: SurveillanceCamera
            let distance: Double
            let direction: RelativeDirection
            let passing: Bool
        }
        speechEntries = speechEntries.filter { Date().timeIntervalSince($0.value) < cameraCooldownDuration }
        let candidates: [Candidate] = cameras.compactMap { camera in
            guard filter.allows(camera), let type = CameraPromptSelector.type(for: camera), alertsEnabled,
                  settings.allows(.camera(type), context: context) else { return nil }
            let distance = CameraExposureGeometry.distance(camera.coordinate, location.coordinate)
            guard distance <= alertRadius else { return nil }
            let passing: Bool
            if context.navigating {
                guard speechOnRoute, let exposure = speechExposure,
                      exposure.permits(camera: camera, progress: speechProgress, alertRadius: alertRadius, passing: false,
                                       position: location.coordinate, course: location.course) else { return nil }
                passing = exposure.permits(camera: camera, progress: speechProgress, alertRadius: alertRadius, passing: true,
                                          position: location.coordinate, course: location.course)
            } else {
                guard speechTrack.permits(camera, at: location) else { return nil }
                passing = true
            }
            let direction: RelativeDirection = location.course >= 0
                ? .from(relativeBearing: camera.bearing(from: location.coordinate) - location.course) : .nearby
            return Candidate(camera: camera, distance: distance, direction: direction, passing: passing)
        }.sorted { $0.distance < $1.distance }
        let eligibility = CameraSpeechEligibility(entry: Set(candidates.map { $0.camera.id }),
                                                  passing: Set(candidates.filter(\.passing).map { $0.camera.id }))
        VoicePromptPlayer.shared.updateCameraEligibility(eligibility)
        // Speech is independent of the banner's nearest camera. A nearby side
        // street must not hide a second camera that actually watches this road.
        guard let chosen = candidates.first(where: { speechEntries[$0.camera.id] == nil && $0.direction != .behind })
            ?? candidates.first(where: { $0.passing && !speechPasses.contains($0.camera.id) }) else { return }
        let entry = speechEntries[chosen.camera.id] == nil && chosen.direction != .behind
        let unannounced = candidates.filter { speechEntries[$0.camera.id] == nil && $0.direction != .behind }
        let event: CameraPromptSelector.Event = entry ? .entry : .passing
        guard let key = CameraPromptSelector.select(
            camera: chosen.camera, direction: chosen.direction, distance: chosen.distance,
            nearbyCount: entry ? max(0, unannounced.count - 1) : 0,
            event: event, inFieldOfView: inFieldOfView && chosen.passing, settings: settings, context: context, units: .selected()
        ), let type = CameraPromptSelector.type(for: chosen.camera) else { return }
        if entry {
            speechEntries[chosen.camera.id] = Date()
            speechPasses.remove(chosen.camera.id)
            if key.hasPrefix("cam.cameras_ahead_") {
                for candidate in unannounced { speechEntries[candidate.camera.id] = Date() }
            }
        } else { speechPasses.insert(chosen.camera.id) }
        let grouped = key.hasPrefix("cam.cameras_ahead_")
        let targets = grouped ? Set(unannounced.map { $0.camera.id }) : [chosen.camera.id]
        var utterance = VoiceUtterance(
            clips: [key], voice: .selected, priority: .camera, kind: .camera(type),
            createdAt: ProcessInfo.processInfo.systemUptime, cameraTargets: targets,
            cameraRequiresView: !entry || key.hasSuffix(".in_view"),
            liveVoice: NavigationVoice.selected()
        )
        #if DEBUG
        if let exposure = speechExposure {
            utterance.cameraOrdinals = targets.compactMap { id in exposure.orderedIDs.firstIndex(of: id).map { $0 + 1 } }.sorted()
            utterance.cameraEvent = entry ? "entry" : "pass"
        }
        #endif
        VoicePromptPlayer.shared.enqueue(utterance)
    }

    private func applyCameraFilter(_ filter: CameraTypeFilter) {
        guard cameraFilter != filter else { return }
        cameraFilter = filter
        // Invalidate in-flight work too; a stale exposure must not re-admit
        // hidden cameras after the Settings change returns.
        exposureTask?.cancel()
        exposureTask = nil
        exposureGeneration = UUID()
        speechExposure = nil
        exposureCameras = []
        lastCountProgress = speechProgress
        speechEntries.removeAll()
        speechPasses.removeAll()
        VoicePromptPlayer.shared.cancel(.camera)
        VoicePromptPlayer.shared.updateCameraEligibility(CameraSpeechEligibility())
    }

    /// Fetches cameras for where the user actually is, as they move.
    ///
    /// Camera data used to be captured once, when a route was planned or the
    /// map first appeared, and never refreshed. Driving out of that box meant
    /// every camera beyond it was unknown: not avoided when routing, and not
    /// warned about, with nothing to indicate anything was missing.
    ///
    /// Distance travelled is the trigger rather than a timer, so it scales
    /// with speed and does nothing at all while parked.
    ///
    /// The decision reads `cameraStore.lastFetchBounds`, which only advances
    /// on a fetch that actually completed, rather than a copy kept here. The
    /// store throttles and can drop a request; against its real state a
    /// dropped fetch is simply retried on the next location update instead of
    /// being lost until the user has travelled another full step.
    ///
    /// It asks for every whole-degree cell within the fetch radius, not just
    /// the one the car is in, the same request the car's map makes. Asking
    /// only for the car's own cell meant a camera just past a cell edge was
    /// unknown until the car had crossed the edge and the cell had loaded:
    /// one 100 m past the edge was first warned about at 70 m.
    private func refreshCamerasIfNeeded(
        around coordinate: CLLocationCoordinate2D,
        cameraStore: CameraStore
    ) {
        let area = BoundingBox.around(center: coordinate, radiusKm: cameraStore.fetchRadiusKm)
        guard let covered = cameraStore.lastFetchBounds else {
            Task { await cameraStore.fetchCameras(covering: area) }
            return
        }

        let centre = CLLocation(
            latitude: (covered.north + covered.south) / 2,
            longitude: (covered.east + covered.west) / 2
        )
        let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let step = cameraStore.fetchRadiusKm * 1000 * cameraRefreshFraction
        guard here.distance(from: centre) >= step else { return }

        Task { await cameraStore.fetchCameras(covering: area) }
    }

    // MARK: - Exit Grace Timer

    private func startExitGrace() {
        isInExitGrace = true
        exitGraceTask?.cancel()
        let grace = exitGraceDuration
        exitGraceTask = Task {
            try? await Task.sleep(for: .seconds(grace))
            guard !Task.isCancelled else { return }
            activeAlert = nil
            isInExitGrace = false
        }
    }

    private func cancelExitGrace() {
        exitGraceTask?.cancel()
        exitGraceTask = nil
        isInExitGrace = false
    }

    // MARK: - Per-Camera Cooldown

    private func isCameraOnCooldown(_ cameraID: Int64) -> Bool {
        guard let lastEntry = cameraCooldowns[cameraID] else { return false }
        return Date().timeIntervalSince(lastEntry) < cameraCooldownDuration
    }

    private func setCameraCooldown(_ cameraID: Int64) {
        cameraCooldowns[cameraID] = Date()

        // Prune old entries to prevent unbounded growth
        let cutoff = Date().addingTimeInterval(-cameraCooldownDuration * 2)
        cameraCooldowns = cameraCooldowns.filter { $0.value > cutoff }
    }

    // MARK: - Haptics

    private func triggerEntryHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    private func triggerVeryCloseHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
    }
}
