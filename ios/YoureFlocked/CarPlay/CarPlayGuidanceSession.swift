import CarPlay
import CoreLocation
import MapKit
import Observation
import os
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI

/// Turn-by-turn guidance on the car's screen: a `CPNavigationSession` that
/// follows `NavigationSessionController`, whichever screen started the trip.
///
/// It watches the controller the way `CarPlayMapFeed` does
/// (`withObservationTracking`, one rebuild per main-actor turn) and asks the
/// pure `CarPlayGuidanceMachine` what to do: begin, reroute, pause, resume,
/// update, finish or cancel. Then it:
/// - builds one maneuver per route step when a route is installed, plus a
///   lane-strip maneuver after each step with lanes, and adds them all in
///   route order, with the steps' lane guidance, for the instrument cluster;
///   images are drawn only for the next few steps;
/// - sets the card (`upcomingManeuvers`) only when what it shows changes:
///   the current step's maneuver, the lane strip and the "Then" maneuver
///   (`CarPlayGuidance.slots`); CarPlay counts each maneuver's
///   `initialTravelEstimates` down by itself between estimate updates;
/// - sends step and trip estimates only when what they show changes, the
///   step's to the maneuver on the card and only from updates with a banner,
///   the same updates the Live Activity's turn distance comes from;
/// - pauses for rerouting and resumes with the new route.
///
/// Everything here is main-actor; Ferrostar values are only read.
@MainActor
final class CarPlayGuidanceSession {

    private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")
    /// Images are drawn for the current step and this many after it.
    private static let imageLookahead = 3

    private let session: NavigationSessionController
    private let mapTemplate: CPMapTemplate
    private let displayScale: @MainActor () -> CGFloat
    private let voiceEnabled: @MainActor () -> Bool
    private let alerts: CarPlayNavigationAlerts

    /// Called when guidance starts or ends on the car, so the scene can
    /// change the bar and map buttons and the map's framing.
    var onNavigatingChange: ((Bool) -> Void)?
    /// Called when the voice button's state changes.
    var onVoiceChange: (() -> Void)?

    private(set) var isNavigating = false
    private(set) var voiceState = VoiceState(mode: .all, enabled: true)

    struct VoiceState: Equatable {
        var mode: TripVoiceMode
        var enabled: Bool
    }

    private var navigation: CPNavigationSession?
    private var trip: CPTrip?
    private var origin: CLLocationCoordinate2D?
    private var destination: NavigationSessionController.Destination?
    private var installedRoute: Route?
    private var installedIdentity: CarPlayGuidanceMachine.RouteIdentity?
    private var generation = 0
    private var planned: [CPManeuver] = []
    private var plannedText: [CarPlayGuidance.Maneuver] = []
    private var imagedSteps = Set<Int>()
    private var stepLanes: [Int: [LaneInfo]] = [:]
    private var laneManeuvers: [Int: CPManeuver] = [:]
    /// The route's lane guidances in step order, as `addLaneGuidances:`
    /// and the reroute's route information require.
    private var orderedGuidances: [CPLaneGuidance] = []
    private var guidanceByStep: [Int: CPLaneGuidance] = [:]
    private var shown: Shown?
    private var stepKey: CarPlayGuidance.EstimateKey?
    private var tripKey: CarPlayGuidance.EstimateKey?
    private var tripCameras: CarPlayGuidance.CameraDetail?
    private var roadName: String?
    private var maneuverState: CPManeuverState?
    private var paused = false
    /// `CPManeuver.linkedLaneGuidance` is an unretained (`assign`) property,
    /// and CarPlay keeps its own strong copies of maneuvers from routes
    /// already replaced, so every lane guidance is kept until the scene
    /// stops. A few KB per reroute.
    private var retainedGuidances: [[CPLaneGuidance]] = []

    private var running = false
    private var observationGeneration = 0
    /// The trip's avoidance level, for the options panel's tick.
    private var avoidanceLevel = RoutePlanOptions.defaultAvoidanceLevel
    /// The session's `CarPlayGuidanceOptionsPanel` (iOS 27).
    private var optionsStorage: AnyObject?
    private var defaultsObserver: NSObjectProtocol?

    private struct Shown: Equatable {
        let generation: Int
        let slots: CarPlayGuidance.Slots
    }

    /// What one rebuild reads from the controller.
    private struct Inputs {
        var guidance: CarPlayGuidanceMachine.Guidance
        var route: Route?
        var state: NavigationState?
        var destination: NavigationSessionController.Destination?
        var voiceMode: TripVoiceMode
        /// Read here so the trip estimates follow it (`RouteCameraTracker`).
        var camerasAhead: Int?
        var avoidanceLevel: AvoidanceLevel
        var summary: NavigationSessionController.TripSummary?
    }

    init(
        session: NavigationSessionController,
        mapTemplate: CPMapTemplate,
        alerts: CarPlayNavigationAlerts,
        displayScale: @escaping @MainActor () -> CGFloat,
        voiceEnabled: @escaping @MainActor () -> Bool = { VoiceSettings.fromDefaults().master }
    ) {
        self.session = session
        self.mapTemplate = mapTemplate
        self.alerts = alerts
        self.displayScale = displayScale
        self.voiceEnabled = voiceEnabled
    }

    // MARK: - Lifecycle

    /// Starts following the controller. If guidance is already running, the
    /// car's session starts now.
    func start() {
        guard !running else { return }
        running = true
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVoice(mode: self?.session.voiceMode ?? .all) }
        }
        refresh()
    }

    /// Stops following, leaving guidance on the phone running. The car's
    /// session goes with the scene.
    func stop() {
        running = false
        observationGeneration += 1
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        reset()
        retainedGuidances = []
    }

    /// End on the car: the trip stops at once, as End does on the phone.
    /// The car's session is cancelled first, so the controller stopping
    /// leaves nothing for the machine to do.
    func endFromCar() {
        navigation?.cancelTrip()
        finishSession()
        session.stop()
    }

    /// CarPlay cancelled guidance (the car's own navigation started, for
    /// instance). Apple: end route guidance immediately.
    func systemCancelled() {
        finishSession()
        session.stop()
    }

    func toggleVoice() {
        session.cycleVoiceMode()
    }

    // MARK: - Observation

    private func refresh() {
        guard running else { return }
        observationGeneration += 1
        let current = observationGeneration
        let inputs = withObservationTracking {
            readInputs()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == current else { return }
                self.refresh()
            }
        }
        apply(inputs)
    }

    private func readInputs() -> Inputs {
        let state = session.state
        let route = session.currentRoute
        let summary = session.tripSummary
        return Inputs(
            guidance: .init(
                active: session.isActive,
                arrived: summary != nil,
                rerouting: session.isRerouting || state?.isCalculatingNewRoute == true,
                route: route.map(Self.identity),
                hasState: state?.currentProgress != nil
            ),
            route: route,
            state: state,
            destination: session.destination,
            voiceMode: session.voiceMode,
            camerasAhead: session.routeCameraProgress.camerasAhead,
            avoidanceLevel: session.avoidanceLevel,
            summary: summary
        )
    }

    static func identity(of route: Route) -> CarPlayGuidanceMachine.RouteIdentity {
        .init(points: route.geometry.count, steps: route.steps.count, distance: route.distance)
    }

    private var car: CarPlayGuidanceMachine.Car {
        .init(navigating: navigation != nil, installed: installedIdentity, paused: paused)
    }

    private func apply(_ inputs: Inputs) {
        refreshVoice(mode: inputs.voiceMode)
        refreshOptions(level: inputs.avoidanceLevel)
        // The arrival stays wanted while the trip is in its arrived state:
        // until the summary is dismissed or a new trip starts.
        if !inputs.guidance.arrived { alerts.clearArrival() }
        for command in CarPlayGuidanceMachine.commands(guidance: inputs.guidance, car: car) {
            switch command {
            case .begin:
                if let route = inputs.route { begin(route: route, destination: inputs.destination, state: inputs.state) }
            case .reroute:
                if let route = inputs.route { reroute(to: route, state: inputs.state) }
            case .pauseForRerouting:
                navigation?.pauseTrip(for: .rerouting, description: nil)
                paused = true
            case .resume:
                // The reroute failed; guidance carries on along the same route.
                resume(state: inputs.state)
            case .update:
                if let state = inputs.state {
                    let completed = completedSteps(state: state)
                    updateCard(state: state, completed: completed)
                    updateEstimates(state: state, completed: completed, camerasAhead: inputs.camerasAhead)
                }
            case .finish:
                navigation?.finishTrip()
                presentArrival(summary: inputs.summary)
                finishSession()
            case .cancel:
                navigation?.cancelTrip()
                finishSession()
            }
        }
    }

    private func refreshVoice(mode: TripVoiceMode) {
        let state = VoiceState(mode: mode, enabled: voiceEnabled())
        guard state != voiceState else { return }
        voiceState = state
        onVoiceChange?()
        refreshOptions(level: avoidanceLevel)
    }

    // MARK: - Options Panel

    /// The ticks follow the trip's level and voice state, whichever screen
    /// changed them.
    private func refreshOptions(level: AvoidanceLevel, force: Bool = false) {
        avoidanceLevel = level
        if #available(iOS 27.0, *) {
            (optionsStorage as? CarPlayGuidanceOptionsPanel)?.update(optionSections, force: force)
        }
    }

    /// The panel the car's session has now, for tests.
    @available(iOS 27.0, *)
    var sessionOptionsPanel: CPMapPanel? { navigation?.optionsPanel }

    private var optionSections: [CarPlayGuidanceOptions.Section] {
        CarPlayGuidanceOptions.sections(level: avoidanceLevel, voice: voiceState)
    }

    @available(iOS 27.0, *)
    private func attachOptions(to navigation: CPNavigationSession) {
        let options = CarPlayGuidanceOptionsPanel(mapTemplate: mapTemplate) { [weak self] action in
            self?.optionSelected(action)
        }
        options.attach(to: navigation, sections: optionSections)
        optionsStorage = options
    }

    private func optionSelected(_ action: CarPlayGuidanceOptions.Action) {
        guard isNavigating else { return }
        switch action {
        case .avoidance(let level): session.setAvoidanceLevel(level)
        case .voice(let mode): session.setVoiceMode(mode)
        case .end: endFromCar()
        }
    }

    // MARK: - Start And End

    private func begin(route: Route, destination: NavigationSessionController.Destination?, state: NavigationState?) {
        alerts.clearArrival()
        self.destination = destination
        origin = (state?.preferredUserLocation?.coordinates ?? route.geometry.first)?.clLocationCoordinate2D
        let trip = makeTrip(route: route)
        self.trip = trip
        let navigation = mapTemplate.startNavigationSession(for: trip)
        self.navigation = navigation
        if #available(iOS 27.0, *) { attachOptions(to: navigation) }
        install(route)
        if !orderedGuidances.isEmpty { navigation.add(orderedGuidances) }
        navigation.add(chronologicalManeuvers())
        // Apple's guide: at least one upcoming maneuver at all times,
        // including before Ferrostar's first state arrives.
        ensureImages(from: 0)
        if let first = planned.first { navigation.upcomingManeuvers = [first] }
        isNavigating = true
        Self.log.info("carplay guidance started: \(route.steps.count) steps")
        onNavigatingChange?(true)
    }

    /// Forgets the session after it was finished or cancelled.
    private func finishSession() {
        guard navigation != nil || isNavigating else { return }
        reset()
        onNavigatingChange?(false)
    }

    private func reset() {
        navigation = nil
        optionsStorage = nil
        trip = nil
        origin = nil
        installedRoute = nil
        installedIdentity = nil
        planned = []
        plannedText = []
        imagedSteps = []
        stepLanes = [:]
        laneManeuvers = [:]
        orderedGuidances = []
        guidanceByStep = [:]
        shown = nil
        stepKey = nil
        tripKey = nil
        tripCameras = nil
        roadName = nil
        maneuverState = nil
        paused = false
        isNavigating = false
    }

    /// Organic Maps' arrival: a navigation alert naming the destination,
    /// with Done; the map is back to browsing behind it. Shown through
    /// `CarPlayNavigationAlerts`, which gives way to a camera warning and
    /// brings the arrival back after it.
    private func presentArrival(summary: NavigationSessionController.TripSummary?) {
        alerts.showArrival(Self.arrivalContent(destinationName: destination?.name, summary: summary,
                                               useMetric: DistanceUnits.selected() == .metric))
    }

    /// The title names the destination ("Arrived at …", then "Arrived"
    /// where space is short). The subtitle carries the phone's arrival card
    /// (`TripSummaryView`) in its words and numbers, most important first,
    /// longest variant first: "3 cameras could see you · 12 avoided · 2
    /// reroutes · 24 min · 18 mi", then fewer facts, down to the cameras
    /// alone. Avoided and reroutes are left out when there were none, as the
    /// card leaves out "avoided"; the card's per-type breakdown is left to
    /// the phone.
    static func arrivalContent(destinationName: String?, summary: NavigationSessionController.TripSummary? = nil,
                               useMetric: Bool = false) -> CarPlayNavigationAlerts.Content {
        let name = destinationName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titles = name.isEmpty ? ["You have arrived", "Arrived"] : ["Arrived at \(name)", "Arrived"]
        return .init(titles: titles, subtitles: summary.map { arrivalSubtitles($0, useMetric: useMetric) } ?? [],
                     action: "Done", duration: 0)
    }

    static func arrivalSubtitles(_ summary: NavigationSessionController.TripSummary, useMetric: Bool) -> [String] {
        let format = NavigationFormat(useMetric: useMetric)
        var facts = [summary.camerasHeadline]
        if let avoided = summary.avoidedText { facts.append(avoided) }
        switch summary.rerouteCount {
        case ...0: break
        case 1: facts.append("1 reroute")
        default: facts.append("\(summary.rerouteCount) reroutes")
        }
        facts.append(format.duration(summary.duration))
        facts.append(format.distance(summary.distanceMeters))
        return stride(from: facts.count, to: 0, by: -1).map { facts.prefix($0).joined(separator: " · ") }
    }

    // MARK: - Trip

    /// Which initialisers exist where, checked against the CarPlay binaries
    /// of the iOS 26.2, 26.4.1 and 26.5 simulator runtimes: waypoints and
    /// `initWithOriginWaypoint:` from 26.4; the waypoint initialiser with
    /// `nameVariants:` only from 27.0, so 26.4 to 26.x use `name:address:`;
    /// before 26.4, `MKMapItem`s.
    private func makeTrip(route: Route) -> CPTrip {
        let name = destination?.name ?? "Destination"
        let end = destination?.coordinate ?? route.geometry.last?.clLocationCoordinate2D ?? kCLLocationCoordinate2DInvalid
        let choice = CPRouteChoice(summaryVariants: [name], additionalInformationVariants: [], selectionSummaryVariants: [])
        if #available(iOS 26.4, *) {
            return CPTrip(originWaypoint: waypoint(origin ?? kCLLocationCoordinate2DInvalid, name: nil),
                          destinationWaypoint: waypoint(end, name: name), routeChoices: [choice])
        }
        let start = origin.map { MKMapItem(location: CLLocation(latitude: $0.latitude, longitude: $0.longitude), address: nil) }
            ?? MKMapItem.forCurrentLocation()
        let finish = MKMapItem(location: CLLocation(latitude: end.latitude, longitude: end.longitude), address: nil)
        finish.name = name
        let trip = CPTrip(origin: start, destination: finish, routeChoices: [choice])
        trip.destinationNameVariants = [name]
        return trip
    }

    @available(iOS 26.4, *)
    private func waypoint(_ coordinate: CLLocationCoordinate2D, name: String?) -> CPNavigationWaypoint {
        let center = CPLocationCoordinate3D(latitude: coordinate.latitude, longitude: coordinate.longitude,
                                            altitude: CLLocationDistanceMax)
        if #available(iOS 27.0, *) {
            return CPNavigationWaypoint(centerPoint: center, locationThreshold: nil, nameVariants: name.map { [$0] } ?? [],
                                        addressVariants: [], entryPoints: [], timeZone: nil)
        }
        return CPNavigationWaypoint(centerPoint: center, locationThreshold: nil, name: name, address: nil,
                                    entryPoints: [], timeZone: nil)
    }

    // MARK: - Maneuvers

    /// Builds one maneuver per step of `route`, without images yet. Step
    /// `i`'s banner describes the maneuver at the end of step `i`, so the
    /// maneuver's initial estimates are step `i`'s length and duration: "the
    /// estimates beginning from the end of the preceding maneuver"
    /// (`CPManeuver.h`).
    private func install(_ route: Route) {
        generation += 1
        installedRoute = route
        installedIdentity = Self.identity(of: route)
        imagedSteps = []
        shown = nil
        stepKey = nil
        let units = DistanceUnits.selected()
        plannedText = route.steps.indices.map { index in
            let step = route.steps[index]
            let next = index + 1 < route.steps.count ? route.steps[index + 1] : nil
            let banner = step.visualInstructions.first
            let content = banner?.primaryContent ?? (next == nil ? arrivalContent() : nil)
            return CarPlayGuidance.maneuver(
                content: content, secondary: banner?.secondaryContent,
                roundaboutExit: next?.roundaboutExitNumber, roadAfter: next?.roadName,
                drivingSide: step.drivingSide, fallback: step.instruction)
        }
        planned = route.steps.indices.map { index in
            let maneuver = makeManeuver(plannedText[index])
            maneuver.initialTravelEstimates = estimates(distance: route.steps[index].distance,
                                                        seconds: route.steps[index].duration, units: units)
            return maneuver
        }
        stepLanes = [:]
        laneManeuvers = [:]
        orderedGuidances = []
        guidanceByStep = [:]
        let lanes = CarPlayGuidance.plannedLanes(route.steps.map { $0.visualInstructions.map { $0.subContent?.laneInfo } })
        for (step, info) in lanes {
            let guidance = laneGuidance(info, variants: plannedText[step].instructionVariants)
            stepLanes[step] = info
            orderedGuidances.append(guidance)
            guidanceByStep[step] = guidance
            planned[step].linkedLaneGuidance = guidance
            laneManeuvers[step] = makeLaneManeuver(copying: planned[step])
        }
        retainedGuidances.append(orderedGuidances)
    }

    /// The route's maneuvers in `addManeuvers:` order.
    private func chronologicalManeuvers() -> [CPManeuver] {
        CarPlayGuidance.chronologicalItems(stepCount: planned.count, laneSteps: Set(laneManeuvers.keys)).compactMap { item in
            switch item {
            case .maneuver(let step): return planned[step]
            case .lanes(let step): return laneManeuvers[step]
            }
        }
    }

    /// Draws the arrows, badges and lane strips for `step` and the few after
    /// it, once each. Drawing every step of a long route up front would put
    /// a hundred image renders on the main thread at the start of the trip.
    private func ensureImages(from step: Int) {
        guard !planned.isEmpty else { return }
        let scale = displayScale()
        let last = min(planned.count - 1, step + Self.imageLookahead)
        guard step <= last else { return }
        for index in step...last where !imagedSteps.contains(index) {
            imagedSteps.insert(index)
            let text = plannedText[index]
            let maneuver = planned[index]
            maneuver.symbolImage = CarPlayManeuverImages.symbol(text.symbolName, scale: scale)
            if let exit = text.exitLabel, let badge = CarPlayManeuverImages.exitBadge(exit, scale: scale) {
                // Apple's guide: attributed variants carry images such as a
                // road sign; the text-only variants stay for cars that
                // can't show them.
                maneuver.attributedInstructionVariants = text.instructionVariants.map { variant in
                    let line = NSMutableAttributedString(attachment: NSTextAttachment(image: badge))
                    line.append(NSAttributedString(string: " \(variant)"))
                    return line
                }
            }
            if let lanes = stepLanes[index], let strip = laneManeuvers[index] {
                strip.symbolImage = CarPlayManeuverImages.laneStrip(CarPlayGuidance.lanes(lanes), scale: scale)
            }
        }
    }

    /// The arrival step carries no banner; the destination stands in.
    private func arrivalContent() -> VisualInstructionContent {
        VisualInstructionContent(text: destination?.name ?? "", maneuverType: .arrive, maneuverModifier: nil,
                                 roundaboutExitDegrees: nil, laneInfo: nil, exitNumbers: [])
    }

    private func makeManeuver(_ text: CarPlayGuidance.Maneuver) -> CPManeuver {
        let maneuver = CPManeuver()
        maneuver.instructionVariants = text.instructionVariants
        if let exit = text.exitLabel { maneuver.highwayExitLabel = exit }
        maneuver.maneuverType = text.maneuverType
        maneuver.junctionType = text.junctionType
        maneuver.trafficSide = text.trafficSide
        if !text.roadFollowingVariants.isEmpty { maneuver.roadFollowingManeuverVariants = text.roadFollowingVariants }
        maneuver.userInfo = ManeuverRole.primary.rawValue
        return maneuver
    }

    /// The display-only maneuver that carries the lane strip in the second
    /// slot: an image across the card and no text (Apple's guide). It
    /// carries its step's maneuver metadata, so a car that lists the session's
    /// maneuvers in its cluster sees the same turn rather than an unknown one,
    /// and is added straight after that maneuver.
    private func makeLaneManeuver(copying primary: CPManeuver) -> CPManeuver {
        let maneuver = CPManeuver()
        maneuver.instructionVariants = []
        maneuver.maneuverType = primary.maneuverType
        maneuver.junctionType = primary.junctionType
        maneuver.trafficSide = primary.trafficSide
        maneuver.userInfo = ManeuverRole.lanes.rawValue
        return maneuver
    }

    private func laneGuidance(_ lanes: [LaneInfo], variants: [String]) -> CPLaneGuidance {
        let guidance = CPLaneGuidance()
        guidance.lanes = CarPlayGuidance.lanes(lanes).map { lane in
            let angles = lane.angles.map { Measurement(value: $0, unit: UnitAngle.degrees) }
            if lane.preferred, let highlighted = lane.highlightedAngle {
                return CPLane(angles: angles, highlightedAngle: Measurement(value: highlighted, unit: UnitAngle.degrees), isPreferred: true)
            }
            return CPLane(angles: angles)
        }
        guidance.instructionVariants = variants.isEmpty ? ["Lanes"] : variants
        return guidance
    }

    enum ManeuverRole: String {
        case primary, lanes
    }

    /// Apple's guide: lanes use the second slot with the symbol-only style.
    /// Everything else has its symbol before the text, as CoMaps does.
    /// Nonisolated, like `showsNotification(for:)`: the map template's
    /// delegate answers from whatever thread CarPlay asks on.
    nonisolated static func displayStyle(for maneuver: CPManeuver) -> CPManeuverDisplayStyle {
        (maneuver.userInfo as? String) == ManeuverRole.lanes.rawValue ? .symbolOnly : .leadingSymbol
    }

    /// Banners over other apps: the turn card's maneuvers, not the lane strip.
    /// CarPlay asks this off the main thread when a trip starts while the
    /// app's car screen is in the background (`CarPlaySceneDelegate`), so it
    /// reads only the maneuver it is given.
    nonisolated static func showsNotification(for maneuver: CPManeuver) -> Bool {
        (maneuver.userInfo as? String) == ManeuverRole.primary.rawValue
    }

    // MARK: - Card

    private func completedSteps(state: NavigationState) -> Int? {
        guard let route = installedRoute else { return nil }
        return CarPlayGuidance.completedSteps(routeSteps: route.steps, remaining: state.remainingSteps)
    }

    private func updateCard(state: NavigationState, completed: Int?) {
        guard let navigation, let route = installedRoute, let completed else { return }
        let units = DistanceUnits.selected()
        // The strip shows while the banner shows lanes, drawn from the
        // step's planned lanes, so every lane maneuver and guidance on the
        // card is one already added in route order.
        let bannerHasLanes = state.currentVisualInstruction?.subContent?.laneInfo?.isEmpty == false
        let slots = CarPlayGuidance.slots(completed: completed, stepDistances: route.steps.map(\.distance),
                                          lanes: bannerHasLanes ? stepLanes[completed] : nil, units: units)
        let next = Shown(generation: generation, slots: slots)
        if next != shown {
            let primaryChanged = shown?.slots.step != slots.step || shown?.generation != generation
            shown = next
            ensureImages(from: slots.step)
            var maneuvers = [planned[slots.step]]
            if slots.lanes != nil, let strip = laneManeuvers[slots.step] { maneuvers.append(strip) }
            if let then = slots.then { maneuvers.append(planned[then]) }
            navigation.upcomingManeuvers = maneuvers
            navigation.currentLaneGuidance = slots.lanes == nil ? nil : guidanceByStep[slots.step]
            if primaryChanged { stepKey = nil }
        }
        let road = state.currentRoadName
        if road != roadName {
            roadName = road
            navigation.currentRoadNameVariants = road.map { [$0] } ?? []
        }
        if let progress = state.currentProgress {
            let phase = CarPlayGuidance.maneuverState(distanceToManeuver: progress.distanceToNextManeuver,
                                                      stepLength: route.steps[completed].distance, units: units)
            if phase != maneuverState {
                maneuverState = phase
                navigation.maneuverState = phase
            }
        }
    }

    // MARK: - Estimates

    private func estimates(distance: Double, seconds: Double, units: DistanceUnits) -> CPTravelEstimates {
        let exact = Measurement(value: CarPlayGuidance.clean(distance), unit: UnitLength.meters)
        let shown = CarPlayGuidance.displayDistance(distance, units: units)
        return CPTravelEstimates(distanceRemaining: exact.converted(to: shown.unit), distanceRemainingToDisplay: shown,
                                 timeRemaining: CarPlayGuidance.clean(seconds))
    }

    /// From iOS 27 the trip estimates carry the cameras left on the route
    /// as a custom route detail (`CPRouteDetail.h`: shown with the estimates
    /// during navigation, where the system finds room for it).
    private func tripEstimates(distance: Double, seconds: Double, units: DistanceUnits,
                               cameras: CarPlayGuidance.CameraDetail? = nil) -> CPTravelEstimates {
        let exact = Measurement(value: CarPlayGuidance.clean(distance), unit: UnitLength.meters)
        let shown = CarPlayGuidance.displayDistance(distance, units: units)
        if #available(iOS 27.0, *), let cameras {
            let detail = CPRouteDetail(symbolName: CarPlayGuidance.CameraDetail.symbolName, value: cameras.text)
            // CPRouteDetail.h: a dynamic colour, or the label colour.
            if cameras.tinted { detail.symbolTintColor = .systemRed }
            return CPTravelEstimates(distanceRemaining: exact.converted(to: shown.unit), distanceRemainingToDisplay: shown,
                                     timeRemaining: CarPlayGuidance.tripSeconds(seconds), routeDetails: [detail])
        }
        return CPTravelEstimates(distanceRemaining: exact.converted(to: shown.unit), distanceRemainingToDisplay: shown,
                                 timeRemaining: CarPlayGuidance.tripSeconds(seconds))
    }

    private func updateEstimates(state: NavigationState, completed: Int?, camerasAhead: Int?) {
        guard let navigation, let trip, let progress = state.currentProgress else { return }
        let units = DistanceUnits.selected()
        let newTrip = CarPlayGuidance.tripKey(distance: progress.distanceRemaining, seconds: progress.durationRemaining, units: units)
        let cameras = CarPlayGuidance.cameraDetail(camerasAhead: camerasAhead)
        if newTrip != tripKey || cameras != tripCameras {
            tripKey = newTrip
            tripCameras = cameras
            mapTemplate.updateEstimates(tripEstimates(distance: progress.distanceRemaining,
                                                      seconds: progress.durationRemaining, units: units,
                                                      cameras: cameras), for: trip)
        }
        // Sent to the maneuver `updateCard` put on the card for this state,
        // never to whatever the card held before.
        guard shown?.generation == generation,
              let estimate = CarPlayGuidance.maneuverEstimate(
                completed: completed, cardStep: shown?.slots.step,
                hasBanner: state.currentVisualInstruction != nil,
                distance: progress.distanceToNextManeuver, seconds: progress.durationToNextManeuver),
              planned.indices.contains(estimate.step) else { return }
        let newStep = CarPlayGuidance.stepKey(distance: estimate.distance, seconds: estimate.seconds, units: units)
        if newStep != stepKey {
            stepKey = newStep
            navigation.updateEstimates(estimates(distance: estimate.distance, seconds: estimate.seconds, units: units),
                                       for: planned[estimate.step])
        }
    }

    // MARK: - Reroute

    /// A new route: pause if the reroute wasn't already showing, install the
    /// route, and resume with it (CoMaps and Organic Maps pause and resume
    /// the same way).
    private func reroute(to route: Route, state: NavigationState?) {
        guard let navigation else { return }
        if !paused { navigation.pauseTrip(for: .rerouting, description: nil) }
        paused = true
        install(route)
        resume(state: state, cause: session.rerouteCause)
    }

    /// Resumes with the installed route.
    ///
    /// The pairing follows the headers: from iOS 26.4 `resumeTripWithUpdatedRouteInformation:`
    /// is deprecated for `resumeTrip(updatedRouteSegments:currentSegment:rerouteReason:)`,
    /// which is how Apple's guide resumes a paused trip, so 26.4 and later
    /// resume with one segment holding the route's maneuvers and lanes.
    /// The segment is passed to resume only, never added with
    /// `addRouteSegments:`, and carries no coordinates; route sharing is
    /// opted into through `mapTemplateShouldProvideRouteSharing:`, which this
    /// app doesn't implement, so no route goes to the car's own navigation.
    /// Before 26.4 the route information carries the same maneuvers. Either
    /// way the maneuvers arrive with the resume, so they aren't added
    /// separately.
    private func resume(state: NavigationState?, cause: NavigationSessionController.RerouteCause = .leftRoute) {
        guard let navigation, !planned.isEmpty, let route = installedRoute else { return }
        let completed = state.flatMap(completedSteps) ?? 0
        let index = min(completed, planned.count - 1)
        ensureImages(from: index)
        let current = planned[index]
        let units = DistanceUnits.selected()
        let currentGuidance = guidanceByStep[index] ?? {
            // Organic Maps: the route information needs a current lane
            // guidance even when there are no lanes.
            let empty = CPLaneGuidance()
            empty.lanes = []
            empty.instructionVariants = current.instructionVariants.isEmpty ? ["Continue"] : current.instructionVariants
            return empty
        }()
        let progress = state?.currentProgress
        let step = route.steps[index]
        let tripEstimate = tripEstimates(
            distance: progress?.distanceRemaining ?? route.distance,
            seconds: progress?.durationRemaining ?? route.steps.map(\.duration).reduce(0, +), units: units)
        let maneuverEstimate = estimates(distance: progress?.distanceToNextManeuver ?? step.distance,
                                         seconds: progress?.durationToNextManeuver ?? step.duration, units: units)
        let maneuvers = chronologicalManeuvers()
        if #available(iOS 26.4, *), let trip {
            let segment = CPRouteSegment(
                origin: trip.originWaypoint, destination: trip.destinationWaypoint,
                maneuvers: maneuvers, laneGuidances: orderedGuidances, currentManeuvers: [current],
                currentLaneGuidance: currentGuidance, tripTravelEstimates: tripEstimate,
                maneuverTravelEstimates: maneuverEstimate, coordinates: [])
            // A level picked in the options panel is a route the driver
            // chose, not a missed turn.
            let reason: CPRerouteReason = cause == .avoidanceChanged ? .alternateRoute : .missedTurn
            navigation.resumeTrip(updatedRouteSegments: [segment], currentSegment: segment, rerouteReason: reason)
        } else {
            navigation.resumeTrip(updatedRouteInformation: CPRouteInformation(
                maneuvers: maneuvers, laneGuidances: orderedGuidances, currentManeuvers: [current],
                currentLaneGuidance: currentGuidance, trip: tripEstimate,
                maneuverTravelEstimates: maneuverEstimate))
        }
        paused = false
        shown = nil
        stepKey = nil
        tripKey = nil
        tripCameras = nil
        Self.log.info("carplay guidance resumed: \(self.planned.count) maneuvers")
        // The same session object resumes, but give it the panel again in
        // case the car reset it with the trip.
        refreshOptions(level: avoidanceLevel, force: true)
    }
}
