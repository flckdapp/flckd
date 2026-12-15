import Combine
import CoreLocation
import Foundation
import Observation
import os
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI

/// Owns a turn-by-turn guidance session.
///
/// `FerrostarCore` is a non-`Sendable`, non-isolated `NSObject` that publishes
/// on the main queue, so it is created and talked to only from here, and its
/// state is mirrored onto an observable property for the UI. One core per
/// session: a fresh instance per trip is cheaper to reason about than resetting
/// a long-lived one, and it means a reroute that lands after the user stopped
/// cannot revive a finished trip.
///
/// Lives at app scope beside `ProximityAlertEngine` rather than on a view.
/// Guidance has to survive a tab switch.
@Observable @MainActor
final class NavigationSessionController: NSObject, @preconcurrency FerrostarCoreDelegate {

    static let voiceGuidanceKey = VoiceSettings.directionsKey

    private static let log = Logger(subsystem: "io.vws.app.flckd", category: "navigation")

    /// Within this distance of the destination, a deviation is treated as
    /// arrival rather than a wrong turn. Without it, overshooting the pin by a
    /// few metres triggers a reroute back to it, and the trip never completes.
    private static let arrivalRadiusMeters: CLLocationDistance = 100

    struct Destination: Sendable {
        let name: String
        let coordinate: CLLocationCoordinate2D
    }

    /// Why the latest reroute was asked for: the car tells its own
    /// navigation (`CPRerouteReason`).
    enum RerouteCause: Sendable {
        case leftRoute, avoidanceChanged
    }

    struct RerouteInfo: Sendable {
        let avoidedCount: Int
        let totalCount: Int
        let date: Date
    }

    /// Held in memory for the length of one summary card and never written
    /// anywhere: duration, distance and camera counts together describe a trip.
    struct TripSummary: Sendable {
        let duration: TimeInterval
        let distanceMeters: Double
        /// Cameras whose view the car drove through (`DrivenCameraTally`),
        /// with the per-type counts below from the same tally.
        let camerasEncountered: Int
        /// Cameras near the route when the trip started that never saw the
        /// car (`TripAvoidance`). Never also in `camerasEncountered`.
        let camerasAvoided: Int
        let alprCount: Int
        let speedCount: Int
        let otherCount: Int
        let rerouteCount: Int
        /// Asked for, spoken and named prompts, when the trip used live speech.
        var speech: SpeechStats? = nil
    }

    private let locationManager: LocationManager
    private let cameraStore: CameraStore
    private let proximityEngine: ProximityAlertEngine
    private let liveActivityManager: LiveActivityManager
    private let routingService: ValhallaRoutingService
    private let locationAdapter: NavigationLocationAdapter

    @ObservationIgnored private var core: FerrostarCore?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var startedAt: Date?
    /// The cameras this trip has driven through the view of
    /// (`DrivenCameraTally`), and the store's array it last took cameras from.
    @ObservationIgnored private var drivenTally = DrivenCameraTally(filter: .all)
    @ObservationIgnored private var tallyStore: [SurveillanceCamera] = []
    @ObservationIgnored private var plannedDistanceMeters: Double = 0
    @ObservationIgnored private(set) var rerouteCount = 0
    @ObservationIgnored private var routeCameras: [SurveillanceCamera] = []
    /// The cameras the trip's "Avoids N of M" counted at the start
    /// (`TripAvoidance.corridor`); fixed for the trip.
    @ObservationIgnored private var corridorCameraIDs = Set<Int64>()
    @ObservationIgnored private var promptSchedule = GuidancePromptSchedule()
    @ObservationIgnored private var routeSignals = RouteSignals()
    @ObservationIgnored private var signalTask: Task<Void, Never>?
    @ObservationIgnored private var signalGeneration = UUID()
    @ObservationIgnored private var voiceCosting = "auto"
    @ObservationIgnored private var announcedArrival = false
    @ObservationIgnored private var namesPlannedStep: Int?
    @ObservationIgnored private var speechRouteID = UUID()
    /// What this trip's reroutes plan at; read by the route provider.
    @ObservationIgnored private var rerouteAvoidance = RerouteAvoidance(RoutePlanOptions.defaultAvoidanceLevel)
    @ObservationIgnored private var avoidanceTask: Task<Void, Never>?
    /// A level was picked and the trip hasn't replanned at it yet: it waits
    /// for a reroute in flight to end, or for a position to plan from.
    @ObservationIgnored private var avoidanceReroutePending = false
    /// The avoidance reroute in flight, if any. While set, Ferrostar starts
    /// no reroute of its own and any route not from this request is dropped.
    @ObservationIgnored private var avoidanceRequest: UUID?
    /// That request's planning numbers, shown only if its route is taken.
    @ObservationIgnored private var avoidanceStats: RoutePlanStats?
    /// New for every trip start and end. A route provider's report carries
    /// the token of the trip that asked, and one from an earlier trip is
    /// dropped: the provider keeps planning after the trip ends.
    @ObservationIgnored private var tripToken = UUID()

    private(set) var isActive = false
    private(set) var isStarting = false
    private(set) var isRerouting = false
    private(set) var state: NavigationState?
    /// Where the driving maps draw the car: Ferrostar's snapped position or
    /// the raw fix (`PuckPosition.Tracker`). Chosen here, once per update,
    /// because the choice depends on the one before it and every map must
    /// agree.
    private(set) var puck: PuckPosition.Choice?
    @ObservationIgnored private var puckTracker = PuckPosition.Tracker()
    private(set) var currentRoute: Route?
    private(set) var destination: Destination?
    private(set) var lastReroute: RerouteInfo?
    private(set) var rerouteFailed = false
    private(set) var startError: Error?
    /// How many times `start` has begun. `startError` stays until the next
    /// start, so a screen that asked for one compares this with the count
    /// when it asked to tell that attempt's outcome from an earlier one's.
    private(set) var startCount = 0
    private(set) var tripSummary: TripSummary?
    /// The active route's cameras by the route-count rule, and how many the
    /// car has passed, for CarPlay's trip estimates and the maps' markers.
    let routeCameraProgress: RouteCameraTracker

    /// The voice button's state. Per-trip only; persistent master and
    /// per-prompt preferences are separate.
    private(set) var voiceMode = TripVoiceMode.all
    var isMuted: Bool { voiceMode == .muted }

    /// The camera avoidance level this trip routes at: the stored level when
    /// it started, or the one picked since (`setAvoidanceLevel`).
    private(set) var avoidanceLevel = RoutePlanOptions.defaultAvoidanceLevel
    @ObservationIgnored private(set) var rerouteCause = RerouteCause.leftRoute

    #if DEBUG
    /// Replays the route through `SimulatedLocationProvider` instead of taking
    /// real fixes, so step advance and deviation can be exercised on
    /// camera-avoiding geometry without driving. Debug builds only.
    var simulateDrive = false
    /// Local synthetic integration tests bypass the native route re-issue,
    /// never guidance, scheduling, simulation or playback.
    var debugNavigationResponse: Data?
    /// Tests stand in for the on-device route provider, which needs the
    /// engine's tiles; the provider gets the trip's reroute level and the
    /// report callback the on-device one would.
    var debugRouteProvider: ((RerouteAvoidance, @escaping @Sendable (Result<RoutePlanStats, Error>) -> Void)
        -> any CustomRouteProvider)?
    @ObservationIgnored private var simulatedProvider: DebugDriveLocationProvider?
    #endif

    init(
        locationManager: LocationManager,
        cameraStore: CameraStore,
        proximityEngine: ProximityAlertEngine,
        liveActivityManager: LiveActivityManager,
        routingService: ValhallaRoutingService
    ) {
        self.locationManager = locationManager
        self.cameraStore = cameraStore
        self.proximityEngine = proximityEngine
        self.liveActivityManager = liveActivityManager
        self.routingService = routingService
        locationAdapter = NavigationLocationAdapter(locationManager: locationManager)
        routeCameraProgress = RouteCameraTracker(storeCameras: { cameraStore.cameras })
        super.init()
        UserDefaults.standard.register(defaults: [Self.voiceGuidanceKey: true])
        VoiceSettings.migrate()
        proximityEngine.voiceContext = { [weak self] in
            self?.voiceContext ?? VoicePlaybackContext()
        }
    }

    // MARK: - Session Lifecycle

    /// Starts guidance on the route the user previewed.
    ///
    /// The plan is re-issued in OSRM format rather than replanned: the user
    /// agreed to a specific route and a fresh plan could legitimately return a
    /// different one.
    func start(plan: RoutePlan, destination: Destination, routeCameras: [SurveillanceCamera]) async {
        guard !isActive, !isStarting else { return }
        isStarting = true
        startCount += 1
        tripToken = UUID()
        let trip = tripToken
        RoutingCue.shared.reset()
        VoicePromptPlayer.shared.updateContext(voiceContext)
        startError = nil
        tripSummary = nil
        lastReroute = nil
        rerouteFailed = false
        rerouteCount = 0
        self.routeCameras = routeCameras
        let filter = CameraTypeFilter.fromDefaults()
        corridorCameraIDs = TripAvoidance.corridor(
            cameras: routeCameras, from: plan.route.coordinates.first ?? destination.coordinate, to: destination.coordinate,
            filter: filter)
        drivenTally = DrivenCameraTally(filter: filter)
        drivenTally.add(cameras: routeCameras + cameraStore.cameras)
        tallyStore = cameraStore.cameras

        let options = RoutePlanOptions.fromDefaults()
        voiceCosting = options.costing
        let avoidance = RerouteAvoidance(options.avoidanceLevel)
        announcedArrival = false
        do {
            let response: Data
            #if DEBUG
            if let debugNavigationResponse { response = debugNavigationResponse }
            else { response = try await routingService.navigationResponse(for: plan, useMetric: options.useMetric) }
            #else
            response = try await routingService.navigationResponse(for: plan, useMetric: options.useMetric)
            #endif
            guard let route = FlckdRouteProvider.select(try FlckdRouteProvider.routes(fromOSRM: response), for: plan) else {
                throw NavigationError.noRouteInResponse
            }

            let planned: @Sendable (Result<RoutePlanStats, Error>) -> Void = { [weak self] result in
                Task { @MainActor in self?.recordPlan(result, trip: trip) }
            }
            var provider: any CustomRouteProvider = FlckdRouteProvider(
                routing: routingService,
                options: options,
                avoidance: avoidance,
                cameras: { [weak self] bounds in
                    await self?.cameras(in: bounds) ?? []
                },
                planned: planned
            )
            #if DEBUG
            if let debugRouteProvider { provider = debugRouteProvider(avoidance, planned) }
            #endif

            let locationProvider: LocationProviding
            #if DEBUG
            if simulateDrive {
                let simulated = try DebugDriveLocationProvider(route: route, settings: .fromDefaults(), locationManager: locationManager)
                simulatedProvider = simulated
                locationProvider = simulated
            } else {
                locationProvider = locationAdapter
            }
            #else
            locationProvider = locationAdapter
            #endif

            let core = FerrostarCore(
                customRouteProvider: provider,
                locationProvider: locationProvider,
                navigationControllerConfig: Self.navigationConfig,
                networkSession: NoNetworkRequestLoader(),
                spokenInstructionObserver: SpokenInstructionObserver(
                    synthesizer: SilentNavigationSynthesizer(), isMuted: true, managesAudioSession: false
                ),
                widgetProvider: FlckdNavigationWidgetProvider(liveActivityManager: liveActivityManager)
            )
            core.delegate = self
            self.core = core
            voiceMode = .all
            rerouteAvoidance = avoidance
            avoidanceLevel = options.avoidanceLevel
            mirrorState(of: core)

            try core.startNavigation(route: route)

            LocalValhallaEngine.shared.keepAliveInBackground = true
            plannedDistanceMeters = route.distance
            startedAt = Date()
            proximityEngine.beginNavigationTally()
            self.destination = destination
            currentRoute = route
            proximityEngine.setSpeechRoute(route.geometry.map(\.clLocationCoordinate2D),
                                           cameras: Array(Dictionary((routeCameras + cameraStore.cameras).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values))
            routeCameraProgress.setRoute(route.geometry.map(\.clLocationCoordinate2D), seed: routeCameras)
            isActive = true
            isStarting = false
            VoicePromptPlayer.shared.updateContext(voiceContext)
            VoicePromptPlayer.shared.resetSpeechStats()
            speechRouteID = UUID()
            let opening = VoiceUtterance(clips: ["depart"], voice: .selected,
                createdAt: ProcessInfo.processInfo.systemUptime, liveVoice: NavigationVoice.selected(), isOpening: true,
                guidanceContext: GuidanceContext(route: speechRouteID, step: 0))
            VoicePromptPlayer.shared.updateGuidanceContext(GuidanceContext(route: speechRouteID, step: 0))
            PhononSpeechService.shared.beginTrip(opening: opening)
            planNames(route: route, from: 0)
            VoicePromptPlayer.shared.enqueue(opening)
            loadSignals(for: route)
            Self.log.info("guidance started: \(Int(route.distance))m, \(route.steps.count) steps")
        } catch {
            Self.log.error("guidance start failed: \(error.localizedDescription, privacy: .public)")
            startError = error
            teardown()
        }
    }

    /// Ends the session. Also the arrival path, once the summary is built.
    func stop() {
        guard isActive || isStarting || core != nil else { return }
        teardown()
    }

    func dismissSummary() {
        tripSummary = nil
    }

    private func teardown(preserveArrivalPrompt: Bool = false) {
        signalTask?.cancel()
        signalTask = nil
        avoidanceTask?.cancel()
        avoidanceTask = nil
        avoidanceReroutePending = false
        avoidanceRequest = nil
        avoidanceStats = nil
        tripToken = UUID()
        signalGeneration = UUID()
        routeSignals = RouteSignals()
        promptSchedule.reset()
        PhononSpeechService.shared.endTrip()
        namesPlannedStep = nil
        if !preserveArrivalPrompt { VoicePromptPlayer.shared.cancel(.guidance) }
        core?.stopNavigation()
        proximityEngine.setSpeechRoute(nil)
        routeCameraProgress.setRoute(nil)
        #if DEBUG
        simulatedProvider?.stopUpdating()
        simulatedProvider = nil
        #endif
        cancellables.removeAll()
        core = nil
        // `stopNavigation()` calls the adapter for us, but a failed start may
        // never have reached it, and leaving the manager in navigation mode
        // would drain the battery of a user who is not navigating.
        locationAdapter.stopUpdating()
        LocalValhallaEngine.shared.keepAliveInBackground = false
        isActive = false
        voiceMode = .all
        isStarting = false
        VoicePromptPlayer.shared.updateContext(voiceContext)
        isRerouting = false
        rerouteFailed = false
        state = nil
        puck = nil
        puckTracker = PuckPosition.Tracker()
        currentRoute = nil
        destination = nil
        startedAt = nil
        drivenTally = DrivenCameraTally(filter: .all)
        tallyStore = []
        plannedDistanceMeters = 0
        routeCameras = []
        corridorCameraIDs = []
    }

    // MARK: - Voice

    /// The voice button: all prompts, then camera warnings only, then
    /// silence, then all again.
    func cycleVoiceMode() {
        guard isActive else { return }
        voiceMode = voiceMode.next
        VoicePromptPlayer.shared.updateContext(voiceContext)
    }

    /// Picks the trip's voice mode directly (the car's options panel); the
    /// voice buttons show the same state.
    func setVoiceMode(_ mode: TripVoiceMode) {
        guard isActive, mode != voiceMode else { return }
        voiceMode = mode
        VoicePromptPlayer.shared.updateContext(voiceContext)
    }

    func setVoiceGuidance(enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.voiceGuidanceKey)
        VoicePromptPlayer.shared.settingsDidChange()
    }

    private var voiceContext: VoicePlaybackContext {
        VoicePlaybackContext(navigating: isActive || isStarting, voiceMode: voiceMode)
    }

    // MARK: - Avoidance

    /// Stores `level` where the phone's slider keeps it, as the car's trip
    /// preview does, and replans the trip from where the car is at that
    /// level now, as a reroute: same provider, chime, "new route" prompt and
    /// reroute count. Every later reroute plans at it too. Nothing happens
    /// if the trip already routes at `level`.
    ///
    /// The level is taken only when the trip will replan at it: at once, or
    /// after a reroute already in flight (which may have read the old
    /// level). With neither, it isn't taken, so the car's tick stays on the
    /// level the trip uses.
    func setAvoidanceLevel(_ level: AvoidanceLevel) {
        guard isActive, level != avoidanceLevel, isRerouting || avoidanceOrigin != nil else { return }
        UserDefaults.standard.set(level.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        avoidanceLevel = level
        rerouteAvoidance.set(level)
        avoidanceReroutePending = true
        runPendingAvoidanceReroute()
    }

    /// Where an avoidance reroute plans from and to: the snapped position
    /// and the remaining waypoints, as Ferrostar's own reroutes use.
    private var avoidanceOrigin: (location: UserLocation, waypoints: [Waypoint])? {
        guard let location = state?.preferredUserLocation,
              let waypoints = state?.remainingWaypoints, !waypoints.isEmpty else { return nil }
        return (location, waypoints)
    }

    /// Ferrostar has no call to reroute on demand, so this asks the core for
    /// routes the way its own deviation handling does
    /// (`getRoutes(initialLocation:waypoints:)`) and hands them to the same
    /// acceptance path. One reroute runs at a time: this waits for one in
    /// flight, and while this one runs `correctiveAction` keeps Ferrostar
    /// from starting its own. Ferrostar's own guard (`routeRequestInFlight`)
    /// isn't enough: it is set only once the request is under way off the
    /// main actor, and a location update can ask for a reroute before that.
    private func runPendingAvoidanceReroute() {
        guard avoidanceReroutePending, isActive, let core, !isRerouting, avoidanceRequest == nil,
              let origin = avoidanceOrigin else { return }
        avoidanceReroutePending = false
        let request = UUID()
        avoidanceRequest = request
        avoidanceStats = nil
        let coreID = ObjectIdentifier(core)
        rerouteCause = .avoidanceChanged
        setRerouting(true)
        rerouteFailed = false
        avoidanceTask = Task { [weak self] in
            let result: Result<[Route], Error>
            do {
                result = .success(try await core.getRoutes(initialLocation: origin.location, waypoints: origin.waypoints))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            self?.finishAvoidanceReroute(result, request: request, from: coreID)
        }
    }

    private func finishAvoidanceReroute(_ result: Result<[Route], Error>, request: UUID, from coreID: ObjectIdentifier) {
        guard request == avoidanceRequest else { return }
        let stats = avoidanceStats
        avoidanceStats = nil
        switch result {
        case let .success(routes):
            if let route = routes.first, let current = currentRoute,
               Self.followsSameRoad(route, as: current, remaining: state?.currentProgress?.distanceRemaining) {
                // The new level changes nothing here: keep the route, with
                // no new route announced or counted. The level stays for
                // later reroutes.
                avoidanceRequest = nil
                RoutingCue.shared.routeFound()
                setRerouting(false)
                return
            }
            if let stats, !routes.isEmpty {
                lastReroute = RerouteInfo(avoidedCount: stats.avoidedCount, totalCount: stats.totalCount, date: stats.date)
            }
            acceptReroute(routes, from: coreID, request: request)
        case let .failure(error):
            // Guidance carries on along the old route.
            Self.log.error("avoidance reroute failed: \(error.localizedDescription, privacy: .public)")
            avoidanceRequest = nil
            rerouteFailed = true
            setRerouting(false)
        }
    }

    /// Whether `route`, planned from where the car is, follows the rest of
    /// `current`: every point within `tolerance` metres of it, and as long as
    /// what remains of it (within 3% or 30 m, whichever is more), so it
    /// neither leaves the road nor cuts a corner off it.
    nonisolated static func followsSameRoad(_ route: Route, as current: Route, remaining: Double?,
                                            tolerance: Double = 15) -> Bool {
        let remaining = remaining ?? current.distance
        guard abs(route.distance - remaining) <= max(30, remaining * 0.03),
              let origin = current.geometry.first, current.geometry.count > 1 else { return false }
        let metresPerDegree = 111_320.0
        let scale = cos(origin.lat * .pi / 180)
        func flat(_ point: GeographicCoordinate) -> (x: Double, y: Double) {
            ((point.lng - origin.lng) * metresPerDegree * scale, (point.lat - origin.lat) * metresPerDegree)
        }
        let line = current.geometry.map(flat)
        return route.geometry.allSatisfy { coordinate in
            let p = flat(coordinate)
            return zip(line, line.dropFirst()).contains { a, b in
                let dx = b.x - a.x, dy = b.y - a.y
                let length = dx * dx + dy * dy
                let t = length > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length)) : 0
                let ex = p.x - (a.x + t * dx), ey = p.y - (a.y + t * dy)
                return ex * ex + ey * ey <= tolerance * tolerance
            }
        }
    }

    // MARK: - State Mirroring

    /// Internal rather than private so the behaviour tests drive the real core
    /// with exactly this configuration.
    nonisolated static var navigationConfig: SwiftNavigationControllerConfig {
        SwiftNavigationControllerConfig(
            waypointAdvance: .waypointWithinRange(100),
            stepAdvanceCondition: stepAdvanceDistanceEntryAndExit(
                distanceToEndOfStep: 30,
                distanceAfterEndOfStep: 5,
                minimumHorizontalAccuracy: 32
            ),
            arrivalStepAdvanceCondition: stepAdvanceDistanceToEndOfStep(
                distance: 30,
                minimumHorizontalAccuracy: 32
            ),
            routeDeviationTracking: .staticThreshold(
                minimumHorizontalAccuracy: 25,
                maxAcceptableDeviation: 50
            ),
            snappedLocationCourseFiltering: .snapToRoute
        )
    }

    private func mirrorState(of core: FerrostarCore) {
        core.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                // Safe because of `receive(on:)` above, and necessary because
                // `Published` predates actor isolation.
                MainActor.assumeIsolated { self?.apply(state) }
            }
            .store(in: &cancellables)
    }

    private func apply(_ newState: NavigationState?) {
        if case let .navigating(_, raw, snapped, _, _, _, _, deviation, _, _, _)? = newState?.tripState {
            puck = puckTracker.choose(raw: raw, snapped: snapped, deviated: deviation != .noDeviation)
        } else {
            puck = nil
        }
        state = newState
        if let position = newState?.preferredUserLocation { recordDriven(position) }
        // A picked level that had no position to plan from yet.
        if avoidanceReroutePending { runPendingAvoidanceReroute() }
        if let progress = newState?.currentProgress, let route = currentRoute,
           let steps = newState?.remainingSteps {
            let completed = max(0, route.steps.count - steps.count)
            let toManeuver = route.steps.prefix(completed + 1).reduce(0.0) {
                $0 + (RouteSignals.cumulative($1.geometry).last ?? 0)
            }
            proximityEngine.updateSpeechProgress(traveled: toManeuver - progress.distanceToNextManeuver,
                                                 onRoute: newState?.currentDeviation == .noDeviation)
            routeCameraProgress.update(traveled: toManeuver - progress.distanceToNextManeuver,
                                       onRoute: newState?.currentDeviation == .noDeviation)
            if completed != namesPlannedStep { planNames(route: route, from: completed) }
        }
        if let newState { speakInstruction(from: newState) }
        guard let newState, case .complete = newState.tripState else { return }
        finish()
    }

    /// Snapped to the route while on it, the raw fix while off it, as
    /// Ferrostar prefers; the store's new cameras are taken in first.
    private func recordDriven(_ position: UserLocation) {
        let store = cameraStore.cameras
        if store != tallyStore {
            drivenTally.add(cameras: store)
            tallyStore = store
        }
        drivenTally.drive(to: position.coordinates.clLocationCoordinate2D, accuracy: position.horizontalAccuracy)
    }

    private func speak(_ clips: [String], fallback: String = "", kind: VoicePromptKind = .directions,
                       roadName: String? = nil, exitNumber: String? = nil) {
        guard VoiceSettings.fromDefaults().allows(kind, context: voiceContext) else { return }
        VoicePromptPlayer.shared.enqueue(VoiceUtterance(
            clips: clips, fallbackText: fallback, voice: .selected,
            kind: kind,
            createdAt: ProcessInfo.processInfo.systemUptime,
            liveVoice: NavigationVoice.selected(),
            roadName: roadName,
            exitNumber: exitNumber,
            guidanceContext: kind == .directions ? GuidanceContext(route: speechRouteID, step: namesPlannedStep ?? 0) : nil
        ))
    }

    /// Replaces the current/next-two-step speech window on every accepted route.
    private func planNames(route: Route, from completed: Int) {
        namesPlannedStep = completed
        VoicePromptPlayer.shared.updateGuidanceContext(GuidanceContext(route: speechRouteID, step: completed))
        let voice = NavigationVoice.selected()
        guard voice.live else { return }
        let settings = VoiceSettings.fromDefaults()
        let steps = SpeechAheadPlanner.steps(Array(route.steps.dropFirst(completed).prefix(4)))
        PhononSpeechService.shared.plan(SpeechAheadPlanner.utterances(steps: steps, units: .selected(), voice: voice,
            lanesEnabled: settings.allows(.lane, context: voiceContext), lightsEnabled: settings.allows(.trafficLight, context: voiceContext)))
    }

    private func speakInstruction(from state: NavigationState) {
        // Do not create a two-second direction while the opening still owns
        // the audio queue. The next progress update evaluates its real distance.
        guard !VoicePromptPlayer.shared.openingPending else { return }
        guard case let .navigating(_, user, _, steps, _, progress, _, deviation, visual, spoken, _) = state.tripState,
              case .noDeviation = deviation, let step = steps.first, let route = currentRoute else { return }
        // Once arrival has been said, nothing more is: the route's last step is
        // the arrival point, with no banner, and would otherwise fall through
        // to on-device speech saying it again.
        guard !announcedArrival else { return }
        let completed = max(0, route.steps.count - steps.count)
        // The current banner can appear later than the first progress update;
        // the step's stored banner still describes the same upcoming maneuver.
        let banner = step.visualInstructions.first ?? visual
        let speed = user.speed?.value ?? (step.duration > 0 ? step.distance / step.duration : 13.4)
        let units = DistanceUnits.selected()
        guard let prompt = promptSchedule.update(
            step: completed, length: step.distance, remaining: progress.distanceToNextManeuver, speed: speed, units: units
        ) else { return }
        if case let .continueRoad(key) = prompt {
            speak([key])
            return
        }
        let approach: Bool
        let distance: Double
        switch prompt {
        case .approach(_, let meters): approach = true; distance = meters
        case .final: approach = false; distance = 0
        case .continueRoad: return
        }
        let next = steps.dropFirst().first
        let settings = VoiceSettings.fromDefaults()
        var signal: String?
        if let point = step.geometry.last {
            let targetDistance = route.steps.prefix(completed + 1).reduce(0.0) {
                $0 + (RouteSignals.cumulative($1.geometry).last ?? 0)
            }
            signal = routeSignals.prefix(
                maneuver: point, targetDistance: targetDistance,
                userDistance: targetDistance - progress.distanceToNextManeuver, approach: approach
            )
        }
        var clips = GuidancePromptSelector.select(
            content: banner?.primaryContent, distance: distance,
            roundaboutExit: next?.roundaboutExitNumber,
            laneInfo: banner?.subContent?.laneInfo, signal: signal,
            lanesEnabled: settings.allows(.lane, context: voiceContext),
            trafficLightsEnabled: settings.allows(.trafficLight, context: voiceContext), isApproach: approach, units: units
        )
        // The arrival step itself carries no banner; if arrival was not said on
        // the way in, say it in the selected voice rather than Apple's.
        if clips.isEmpty, steps.count == 1, !approach { clips = ["arrive"] }
        if clips.first?.hasPrefix("arrive") == true { announcedArrival = true }
        let names = NavigationVoice.selected().live
        speak(clips, fallback: spoken?.text ?? banner?.primaryContent.text ?? next?.instruction ?? step.instruction,
              roadName: names ? banner?.primaryContent.text : nil,
              exitNumber: names ? banner?.primaryContent.exitNumbers.first : nil)
    }

    private func loadSignals(for route: Route) {
        signalTask?.cancel()
        routeSignals = RouteSignals()
        let generation = UUID()
        signalGeneration = generation
        let geometry = route.geometry
        let costing = voiceCosting
        signalTask = Task { [weak self] in
            let signals = await RouteSignals.load(geometry: geometry, costing: costing)
            guard !Task.isCancelled, let self, self.isActive, self.signalGeneration == generation else { return }
            self.routeSignals = signals
        }
    }

    func playVoiceSample(_ voice: PromptVoice) {
        guard !isActive, !isStarting,
              VoiceSettings.fromDefaults().allows(.preview, context: voiceContext) else { return }
        VoicePromptPlayer.shared.enqueue(.preview(voice: voice, now: ProcessInfo.processInfo.systemUptime, units: .selected()))
    }

    /// Builds the summary, then stops immediately: a reroute that completes
    /// after arrival would otherwise restart guidance on a finished trip
    /// (Ferrostar issue #951).
    private func finish() {
        guard isActive else { return }
        let now = Date()
        let seen = drivenTally
        let remaining = state?.currentProgress?.distanceRemaining ?? 0

        tripSummary = TripSummary(
            duration: now.timeIntervalSince(startedAt ?? now),
            distanceMeters: max(0, plannedDistanceMeters - remaining),
            camerasEncountered: seen.count,
            camerasAvoided: TripAvoidance.avoided(corridor: corridorCameraIDs, sawCar: seen.seenIDs),
            alprCount: seen.alprCount,
            speedCount: seen.speedCount,
            otherCount: seen.otherCount,
            rerouteCount: rerouteCount,
            speech: { let counts = VoicePromptPlayer.shared.speechStats(); return counts.requested > 0 ? counts : nil }()
        )
        Self.log.info("guidance complete after \(self.rerouteCount) reroutes")
        if !announcedArrival { speak(["arrive"]) }
        teardown(preserveArrivalPrompt: true)
    }

    // MARK: - Camera Data

    /// The camera set a reroute plans against.
    ///
    /// Only ever asks `CameraStore`, which fetches by fixed DeFlock tile or
    /// whole-degree grid cell. No request is derived from the user's position.
    /// On failure it falls back to what is already in memory, so a reroute in a
    /// dead spot still avoids the cameras the app knows about.
    private func cameras(in bounds: BoundingBox) async -> [SurveillanceCamera] {
        var byID: [Int64: SurveillanceCamera] = [:]
        do {
            for camera in try await cameraStore.fetchFromBestSource(in: bounds) {
                byID[camera.id] = camera
            }
        } catch {
            for camera in cameraStore.cameras where bounds.contains(camera.coordinate) {
                byID[camera.id] = camera
            }
        }
        // Keep the cameras the previewed route was planned against fenced for
        // the rest of the trip, whatever this fetch returned.
        for camera in routeCameras where bounds.contains(camera.coordinate) {
            byID[camera.id] = camera
        }
        let merged = Dictionary((routeCameras + Array(byID.values)).map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        routeCameras = Array(merged.values)
        drivenTally.add(cameras: Array(byID.values))
        return Array(byID.values)
    }

    private func recordPlan(_ result: Result<RoutePlanStats, Error>, trip: UUID) {
        // A trip that has ended, or been replaced, takes no reports.
        guard trip == tripToken else { return }
        if avoidanceRequest != nil {
            // The avoidance reroute's own outcome reports it; the numbers
            // wait to see whether its route is taken.
            if case let .success(stats) = result { avoidanceStats = stats }
            return
        }
        switch result {
        case let .success(stats):
            lastReroute = RerouteInfo(
                avoidedCount: stats.avoidedCount,
                totalCount: stats.totalCount,
                date: stats.date
            )
            rerouteFailed = false
        case .failure:
            // Guidance carries on along the old route. Ferrostar asks again
            // after its 5 s / 50 m throttle.
            setRerouting(false)
            rerouteFailed = true
        }
    }

    /// The lock screen is told as well: Ferrostar hands the widget provider no
    /// instruction while the driver is completely off the route, so the
    /// provider alone could never show the spinner.
    private func setRerouting(_ rerouting: Bool) {
        guard isRerouting != rerouting else { return }
        isRerouting = rerouting
        // The routing chime, as when planning starts on the car, once per
        // reroute however often Ferrostar retries (`RoutingCueGate`). It
        // replaces the spoken "Rerouting." rather than stacking with it;
        // "Found a new route…" still follows when the route arrives.
        if rerouting { RoutingCue.shared.rerouteStarted() }
        let liveActivityManager = liveActivityManager
        Task { await liveActivityManager.setNavigationRerouting(rerouting) }
        if !rerouting, avoidanceReroutePending {
            // After the route just accepted (or kept) is mirrored.
            Task { @MainActor [weak self] in self?.runPendingAvoidanceReroute() }
        }
    }

    // MARK: - FerrostarCoreDelegate

    func core(_: FerrostarCore, didStartWith route: Route) {
        currentRoute = route
    }

    func core(
        _: FerrostarCore,
        correctiveActionForDeviation _: DeviationKind,
        remainingWaypoints waypoints: [Waypoint]
    ) -> CorrectiveAction {
        if let here = state?.preferredUserLocation, let destination {
            let distance = here.clLocation.distance(
                from: CLLocation(
                    latitude: destination.coordinate.latitude,
                    longitude: destination.coordinate.longitude
                )
            )
            if distance <= Self.arrivalRadiusMeters { return .doNothing }
        }
        // One reroute at a time. An avoidance reroute replans from here
        // anyway, and Ferrostar asks again on a later update.
        if isRerouting || avoidanceRequest != nil { return .doNothing }
        rerouteCause = .leftRoute
        setRerouting(true)
        rerouteFailed = false
        return .getNewRoutes(waypoints: waypoints)
    }

    /// Unlike every other callback, Ferrostar makes this one from its reroute
    /// task, off the main queue. The `@preconcurrency` witness would trap on
    /// arrival, so it is non-isolated and hops by hand.
    nonisolated func core(_ core: FerrostarCore, loadedAlternateRoutes routes: [Route]) {
        let coreID = ObjectIdentifier(core)
        Task { @MainActor [weak self] in
            self?.acceptReroute(routes, from: coreID)
        }
    }

    /// `request` is the avoidance reroute the routes answer, or nil for
    /// Ferrostar's own. A result that isn't from the request in flight (or,
    /// for Ferrostar's, arrives while one is) is dropped and leaves the
    /// rerouting state to that request.
    private func acceptReroute(_ routes: [Route], from coreID: ObjectIdentifier, request: UUID? = nil) {
        guard request == avoidanceRequest else { return }
        avoidanceRequest = nil
        defer { setRerouting(false) }
        guard isActive, let core, ObjectIdentifier(core) == coreID, let route = routes.first else { return }
        do {
            // The summary's distance is planned length less what remains, so
            // switching routes has to bank the part already driven first.
            let remaining = state?.currentProgress?.distanceRemaining ?? plannedDistanceMeters
            VoicePromptPlayer.shared.cancel(.guidance)
            #if DEBUG
            try simulatedProvider?.replaceRoute(route)
            #endif
            try core.startNavigation(route: route)
            plannedDistanceMeters = max(0, plannedDistanceMeters - remaining) + route.distance
            currentRoute = route
            proximityEngine.setSpeechRoute(route.geometry.map(\.clLocationCoordinate2D),
                                           cameras: Array(Dictionary((routeCameras + cameraStore.cameras).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values))
            routeCameraProgress.setRoute(route.geometry.map(\.clLocationCoordinate2D), seed: routeCameras)
            promptSchedule.reset()
            speechRouteID = UUID()
            planNames(route: route, from: 0)
            rerouteCount += 1
            RoutingCue.shared.routeFound()
            speak(["new_route"], kind: .rerouting)
            loadSignals(for: route)
        } catch {
            Self.log.error("reroute could not start: \(error.localizedDescription, privacy: .public)")
            rerouteFailed = true
        }
    }
}

/// The arrival summary's "N avoided".
///
/// The route card and trip preview say "Avoids N of M": M is the cameras in
/// the planner's corridor (the start-to-destination box padded by
/// `ValhallaRoutingService.corridorBufferKm`), N those the route doesn't
/// pass. At arrival the same corridor, as it stood when the trip started,
/// after the camera filter, is compared with what actually happened: a
/// corridor camera is avoided if it never saw the car, by the tally the
/// summary's "N cameras could see you" counts (`DrivenCameraTally`: the
/// route rule on the path driven). So the two numbers never
/// share a camera, and reroutes are simply part of the drive: a reroute
/// past a corridor camera moves it from avoided to "could see you", and
/// cameras met outside the corridor count only as seen. The corridor isn't
/// widened by cameras fetched for reroutes, so the number answers "of the
/// cameras near my route when I set off, how many never saw me".
enum TripAvoidance {

    static func corridor(cameras: [SurveillanceCamera], from start: CLLocationCoordinate2D,
                         to end: CLLocationCoordinate2D, filter: CameraTypeFilter) -> Set<Int64> {
        let box = FlckdRouteProvider.corridorBounds(from: start, to: end)
        return Set(cameras.filter { box.contains($0.coordinate) && filter.allows($0) }.map(\.id))
    }

    static func avoided(corridor: Set<Int64>, sawCar: Set<Int64>) -> Int {
        corridor.subtracting(sawCar).count
    }
}
