import CarPlay
import CoreLocation
import MapKit
import Observation
import os

/// The route a trip preview draws on the car's map: the selected route
/// choice, its destination and the cameras the choices were planned
/// against. `CarPlayMapFeed` reads it into the idle snapshot, so the map
/// draws it the way it draws a guidance route, as map content rather than
/// an overlay (Apple: the base view draws only the map).
@Observable @MainActor
final class CarPlayPreviewRoute {

    struct Drawing {
        var coordinates: [CLLocationCoordinate2D]
        var destination: CLLocationCoordinate2D?
        var destinationName: String
        var cameras: [SurveillanceCamera]
        /// The route's cameras by the route-count rule, after the camera
        /// filter, which the map draws as on the route. Nil: no styling.
        var routeCameraIDs: Set<Int64>? = nil
    }

    /// The one the car's main screen shows and the Dashboard's map reads.
    /// `CarPlayTripFlow.stop()` clears it when the main scene goes.
    static let shared = CarPlayPreviewRoute()

    private(set) var drawing: Drawing?
    /// The stretches of the drawn route its cameras can see, worked out off
    /// the main actor after `show`; nil until then.
    private(set) var stretches: RouteCameraStretches?
    /// Bumped by every `show`, so stretches worked out for an earlier
    /// drawing are dropped.
    @ObservationIgnored private(set) var generation = 0

    func show(_ drawing: Drawing?) {
        generation += 1
        self.drawing = drawing
        stretches = nil
    }

    /// The stretches for the drawing `show` put up as `generation`.
    func showStretches(_ stretches: RouteCameraStretches, generation: Int) {
        guard generation == self.generation, drawing != nil else { return }
        self.stretches = stretches
    }

    /// Adds the route to a snapshot with no guidance: its line and its
    /// destination pin. The feed adds `drawing.cameras` to the snapshot's
    /// cameras itself, once per change rather than per fix.
    func apply(to snapshot: inout NavigationSnapshot) {
        guard let drawing, drawing.coordinates.count > 1 else { return }
        snapshot.remainingGeometry = drawing.coordinates
        snapshot.destinationCoordinate = drawing.destination
        snapshot.destinationName = drawing.destinationName
        snapshot.cameraMarks = drawing.routeCameraIDs.map { RouteCameraMarks(route: $0) }
        snapshot.cameraStretches = stretches
    }
}

/// Destination entry, trip previews and the hand-off to guidance on the car.
///
/// A view of `TripPlanner` and `NavigationSessionController`, followed with
/// `withObservationTracking` like `CarPlayMapFeed`, so the car shows the same
/// trip whichever screen asked for it: planning started on the phone shows
/// "Routing…" here, and its plan becomes a trip preview here too. The car
/// never starts a second trip: Go goes through `TripPlanner.startGuidance`,
/// which refuses while a plan runs or guidance is starting or running.
///
/// - Browsing: a Destination button (`CarPlayDestinations`).
/// - Planning: Cancel, and a Routing… status.
/// - Previewing: up to three route choices (`TripPlanner.routeChoices`) in
///   CarPlay's trip preview, each with time, distance and cameras; the
///   selected one drawn on the map; Avoidance and Cancel in the bar.
/// - Go: `startedTrip` hides the preview and starts guidance on that choice;
///   `CarPlayGuidanceSession` takes over once guidance is active.
/// - Failures: an alert with the condition only, never phone instructions.
@MainActor
final class CarPlayTripFlow {

    nonisolated private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")

    private let planner: TripPlanner
    private let session: NavigationSessionController
    private let mapTemplate: CPMapTemplate
    private weak var interfaceController: CPInterfaceController?
    private let previewRoute: CarPlayPreviewRoute
    private let location: @MainActor () -> CLLocation?
    private var destinations: CarPlayDestinations?
    private var spinner: CarPlayRoutingSpinner?
    /// False until the first state is applied, so connecting to a car while
    /// the phone plans shows the spinner but plays no chime.
    private var applied = false

    /// Called after the phase changes, so the scene can update its bar, map
    /// buttons and framing.
    var onChange: (() -> Void)?

    private(set) var phase = CarPlayTripPhase.browsing
    /// The `NavigationSessionController.startCount` Go's start will have,
    /// until that start's outcome is known, and the choice it was for, so
    /// Try Again starts guidance on the same route.
    private var requestedStart: (attempt: Int, choice: RouteChoice)?
    private var running = false
    private var observationGeneration = 0
    private var lastError: TripPlanningError?
    private var choicesGeneration = 0
    private var shownTrip: CPTrip?
    private var alert: CPAlertTemplate?
    /// Whether `alert` reports `TripPlanner.error`, so it goes when that
    /// error is cleared, from either screen.
    private var alertShowsPlanningError = false

    /// Whether the map shows a trip's route: previewing it, or starting
    /// guidance on it.
    var showsRoute: Bool { previewRoute.drawing != nil && (phase == .previewing || phase == .starting) }

    init(planner: TripPlanner, session: NavigationSessionController, mapTemplate: CPMapTemplate,
         interfaceController: CPInterfaceController, previewRoute: CarPlayPreviewRoute,
         location: @escaping @MainActor () -> CLLocation?) {
        self.planner = planner
        self.session = session
        self.mapTemplate = mapTemplate
        self.interfaceController = interfaceController
        self.previewRoute = previewRoute
        self.location = location
    }

    // MARK: - Lifecycle

    /// Starts following the planner. A plan already waiting (made on the
    /// phone) is previewed now.
    func start() {
        guard !running, let interfaceController else { return }
        running = true
        // An error the phone is already showing isn't news to the car.
        lastError = planner.error
        destinations = CarPlayDestinations(planner: planner, interfaceController: interfaceController) { [weak self] request in
            self?.plan(request)
        }
        let planner = self.planner
        spinner = CarPlayRoutingSpinner(interfaceController: interfaceController) { planner.reset() }
        refresh()
    }

    /// Stops following, leaving the planner and any trip as they are.
    func stop() {
        running = false
        observationGeneration += 1
        choicesGeneration += 1
        destinations?.stop()
        destinations = nil
        spinner = nil
        applied = false
        if shownTrip != nil { mapTemplate.hideTripPreviews() }
        shownTrip = nil
        alert = nil
        alertShowsPlanningError = false
        previewRoute.show(nil)
    }

    // MARK: - Dashboard shortcuts

    /// Whether a Dashboard shortcut acts in `phase`: only while browsing.
    /// In any other phase the screen the shortcut brought forward already
    /// shows the trip in hand, which is what the driver should see.
    static func acceptsShortcut(in phase: CarPlayTripPhase) -> Bool {
        phase == .browsing
    }

    /// Runs a Dashboard shortcut (`CarPlayDashboardSceneDelegate`) on this
    /// screen: the destination list over the map, or planning to a recent
    /// destination as if picked in that list.
    func perform(_ shortcut: CarPlayDashboardShortcut) {
        guard running, Self.acceptsShortcut(in: phase) else { return }
        switch shortcut {
        case .destinations:
            guard let interfaceController else { return }
            if interfaceController.templates.count > 1 {
                interfaceController.popToRootTemplate(animated: false) { @Sendable [weak self] _, _ in
                    CarPlayMain.run { self?.destinations?.show() }
                }
            } else {
                destinations?.show()
            }
        case .recent(let recent):
            let planner = self.planner
            plan { await planner.selectRecent(recent) }
        }
    }

    /// Pops back to the map and runs a planner request picked in a list.
    /// `Task.immediate` applies the planner's busy state in this turn, so
    /// the map shows Routing… as the list goes.
    private func plan(_ request: @escaping @MainActor () async -> TripPlanner.PlanOutcome) {
        // The spinner goes over the bare map, so it waits for the pop.
        interfaceController?.popToRootTemplate(animated: true) { @Sendable [weak self] _, _ in
            CarPlayMain.run { self?.showSpinnerIfPlanning() }
        }
        Task.immediate { _ = await request() }
    }

    private func showSpinnerIfPlanning() {
        guard running, phase == .planning else { return }
        spinner?.show(destination: planner.destination?.name, status: CarPlayTripText.routingStatus(planner.status))
    }

    // MARK: - Observation

    private struct Inputs {
        var isPlanning: Bool
        var hasPlan: Bool
        var startAttempted: Bool
        var error: TripPlanningError?
        var isStarting: Bool
        var isActive: Bool
        var startError: Error?
        var startCount: Int
        var status: TripPlanner.Status?
    }

    private func refresh() {
        guard running else { return }
        observationGeneration += 1
        let current = observationGeneration
        let inputs = withObservationTracking {
            Inputs(isPlanning: planner.isPlanning, hasPlan: planner.plan != nil, startAttempted: planner.startAttempted,
                   error: planner.error, isStarting: session.isStarting, isActive: session.isActive,
                   startError: session.startError, startCount: session.startCount, status: planner.status)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == current else { return }
                self.refresh()
            }
        }
        apply(inputs)
    }

    private func apply(_ inputs: Inputs) {
        if let requested = requestedStart {
            let outcome = CarPlayStartOutcome.of(attempt: requested.attempt, startCount: inputs.startCount,
                                                 isStarting: inputs.isStarting, isActive: inputs.isActive,
                                                 hasError: inputs.startError != nil)
            switch outcome {
            case .pending:
                // The planner gave up on it (a new plan or a reset).
                if !inputs.startAttempted { requestedStart = nil }
            case .started:
                requestedStart = nil
            case .failed:
                requestedStart = nil
                Self.log.error("carplay guidance start failed")
                let choice = requested.choice
                presentAlert(CarPlayTripText.startFailureTitles(inputs.startError ?? RoutingError.invalidResponse),
                             retry: { [weak self] in self?.startGuidance(on: choice) }, planningError: false)
            }
        }
        let next = CarPlayTripPhase.of(isPlanning: inputs.isPlanning, hasPlan: inputs.hasPlan,
                                       startAttempted: inputs.startAttempted, isStarting: inputs.isStarting,
                                       isActive: inputs.isActive, awaitingStart: requestedStart != nil)
        if inputs.error != lastError {
            lastError = inputs.error
            if let error = inputs.error, next != .navigating {
                let planner = self.planner
                let retry: (@MainActor () -> Void)? = CarPlayTripText.offersRetry(error)
                    ? { @MainActor in _ = Task.immediate { _ = await planner.retry() } } : nil
                presentAlert(CarPlayTripText.errorTitles(error), retry: retry, planningError: true)
            } else if inputs.error == nil, alertShowsPlanningError {
                dismissAlert()
            }
        }
        let first = !applied
        applied = true
        if next == .planning { spinner?.update(status: CarPlayTripText.routingStatus(inputs.status)) }
        guard next != phase else { return }
        let previous = phase
        phase = next
        transition(from: previous, to: next, first: first)
        onChange?()
    }

    private func transition(from previous: CarPlayTripPhase, to next: CarPlayTripPhase, first: Bool) {
        if previous == .previewing {
            choicesGeneration += 1
            hidePreviews()
        }
        if previous == .planning { spinner?.hide() }
        if next == .planning {
            // Planning started while the car shows it, whichever screen
            // asked: chime, and put the spinner over the map.
            if !first { RoutingCue.shared.planningStarted() }
            showSpinnerIfPlanning()
        }
        switch next {
        case .previewing:
            loadChoices()
        case .starting:
            // The chosen route stays drawn until guidance draws its own.
            hidePreviews()
        case .browsing, .planning, .navigating:
            hidePreviews()
            previewRoute.show(nil)
        }
    }

    // MARK: - Trip preview

    private func loadChoices() {
        choicesGeneration += 1
        let generation = choicesGeneration
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.planner.routeChoices()
            guard self.running, self.choicesGeneration == generation, self.phase == .previewing else { return }
            if case .choices(let choices) = outcome, !choices.isEmpty {
                self.showPreviews(choices)
            }
        }
    }

    private func showPreviews(_ choices: [RouteChoice]) {
        guard let destination = planner.destination else { return }
        let units = DistanceUnits.selected()
        let format = NavigationFormat(useMetric: units == .metric)
        let pick = choices[0]
        let routeChoices: [CPRouteChoice] = choices.map { choice in
            let cameras = choice.cameraCount
            let context: CarPlayTripText.ChoiceContext = choice.id == 0
                ? .pick
                : .alternative(secondsVersusPick: choice.timeSeconds - pick.timeSeconds,
                               camerasVersusPick: choice.cameraCount - pick.cameraCount)
            let text = CarPlayTripText.choice(
                cameras: cameras, time: format.duration(choice.timeSeconds), distance: format.distance(choice.distanceMeters),
                road: CarPlayTripText.mainRoad(choice.plan.route.maneuvers), context: context)
            let routeChoice: CPRouteChoice
            if #available(iOS 27.0, *) {
                routeChoice = CPRouteChoice(summaryVariants: text.summary, additionalInformationVariants: text.additional,
                                            selectionSummaryVariants: text.selection,
                                            travelEstimates: estimates(for: choice, units: units))
            } else {
                routeChoice = CPRouteChoice(summaryVariants: text.summary, additionalInformationVariants: text.additional,
                                            selectionSummaryVariants: text.selection)
            }
            routeChoice.userInfo = choice
            return routeChoice
        }
        let name = destination.name ?? "Destination"
        let end = destination.location.coordinate
        let start = location()?.coordinate ?? choices[0].plan.route.coordinates.first ?? end
        let trip = Self.makeTrip(origin: start, destination: end, name: name, choices: routeChoices)
        shownTrip = trip
        let text = CPTripPreviewTextConfiguration(startButtonTitle: "Go", additionalRoutesButtonTitle: "More Routes",
                                                  overviewButtonTitle: "Overview")
        mapTemplate.showTripPreviews([trip], textConfiguration: text)
        select(choices[0], on: trip)
    }

    /// Draws `choice` and shows its estimates for the trip.
    private func select(_ choice: RouteChoice, on trip: CPTrip) {
        let filter = CameraTypeFilter.fromDefaults()
        previewRoute.show(.init(coordinates: choice.plan.route.coordinates,
                                destination: planner.destination?.location.coordinate,
                                destinationName: planner.destination?.name ?? "Destination",
                                cameras: choice.cameras.filter(filter.allows),
                                routeCameraIDs: Set(choice.exposedCameras.filter(filter.allows).map(\.id))))
        // The stretches its counted cameras can see, drawn on its line.
        let preview = previewRoute
        let generation = preview.generation
        let path = choice.plan.route.coordinates
        let cameras = choice.exposedCameras.filter(filter.allows)
        Task {
            let stretches = await Task.detached(priority: .userInitiated) {
                RouteCameraStretches.forRoute(path: path, cameras: cameras)
            }.value
            preview.showStretches(stretches, generation: generation)
        }
        let units = DistanceUnits.selected()
        mapTemplate.updateEstimates(estimates(for: choice, units: units), for: trip)
        onChange?()
    }

    /// Time and distance in the app's units. No `CPRouteDetail` (iOS 27):
    /// its only use here would be the camera count, which the title already
    /// shows.
    private func estimates(for choice: RouteChoice, units: DistanceUnits) -> CPTravelEstimates {
        let exact = Measurement(value: CarPlayGuidance.clean(choice.distanceMeters), unit: UnitLength.meters)
        let shown = CarPlayGuidance.displayDistance(choice.distanceMeters, units: units)
        let seconds = CarPlayGuidance.tripSeconds(choice.timeSeconds)
        return CPTravelEstimates(distanceRemaining: exact.converted(to: shown.unit), distanceRemainingToDisplay: shown,
                                 timeRemaining: seconds)
    }

    private func hidePreviews() {
        guard shownTrip != nil else { return }
        mapTemplate.hideTripPreviews()
        shownTrip = nil
    }

    /// The same initialisers by OS version as `CarPlayGuidanceSession`'s
    /// trip: waypoints from iOS 26.4, with `nameVariants` only from 27.0, and
    /// map items before 26.4.
    private static func makeTrip(origin: CLLocationCoordinate2D, destination: CLLocationCoordinate2D,
                                 name: String, choices: [CPRouteChoice]) -> CPTrip {
        if #available(iOS 26.4, *) {
            return CPTrip(originWaypoint: waypoint(origin, name: nil), destinationWaypoint: waypoint(destination, name: name),
                          routeChoices: choices)
        }
        let start = MKMapItem(location: CLLocation(latitude: origin.latitude, longitude: origin.longitude), address: nil)
        let finish = MKMapItem(location: CLLocation(latitude: destination.latitude, longitude: destination.longitude), address: nil)
        finish.name = name
        let trip = CPTrip(origin: start, destination: finish, routeChoices: choices)
        trip.destinationNameVariants = [name]
        return trip
    }

    @available(iOS 26.4, *)
    private static func waypoint(_ coordinate: CLLocationCoordinate2D, name: String?) -> CPNavigationWaypoint {
        let center = CPLocationCoordinate3D(latitude: coordinate.latitude, longitude: coordinate.longitude,
                                            altitude: CLLocationDistanceMax)
        if #available(iOS 27.0, *) {
            return CPNavigationWaypoint(centerPoint: center, locationThreshold: nil, nameVariants: name.map { [$0] } ?? [],
                                        addressVariants: [], entryPoints: [], timeZone: nil)
        }
        return CPNavigationWaypoint(centerPoint: center, locationThreshold: nil, name: name, address: nil,
                                    entryPoints: [], timeZone: nil)
    }

    // MARK: - Map template callbacks

    /// The driver moved to another route choice: draw it.
    func selectedPreview(for trip: CPTrip, using routeChoice: CPRouteChoice) {
        guard trip === shownTrip, let choice = routeChoice.userInfo as? RouteChoice else { return }
        select(choice, on: trip)
    }

    /// Go. Apple's guide: hide the preview, then start guidance; guidance
    /// itself starts the navigation session once the route is ready
    /// (`CarPlayGuidanceSession`).
    func startedTrip(_ trip: CPTrip, using routeChoice: CPRouteChoice) {
        guard trip === shownTrip, let choice = routeChoice.userInfo as? RouteChoice else { return }
        hidePreviews()
        startGuidance(on: choice)
    }

    /// Starts guidance on `choice` and watches that start, by the
    /// controller's start count, so an earlier failed start's error is never
    /// mistaken for this one's.
    private func startGuidance(on choice: RouteChoice) {
        requestedStart = (session.startCount + 1, choice)
        if !planner.startGuidance(with: choice) {
            // The plan changed or guidance is already running elsewhere;
            // whatever the planner now holds is shown instead.
            requestedStart = nil
        }
        refresh()
    }

    // MARK: - Navigation bar

    /// The trip's bar buttons for the current phase.
    func barButtons() -> (leading: [CPBarButton], trailing: [CPBarButton]) {
        (CarPlayTripBar.leading(phase).map(barButton), CarPlayTripBar.trailing(phase).map(barButton))
    }

    private func barButton(_ kind: CarPlayTripBar.Button) -> CPBarButton {
        let button: CPBarButton
        if kind == .destination, let image = UIImage(systemName: "magnifyingglass",
                                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)) {
            button = CPBarButton(image: image.withRenderingMode(.alwaysTemplate)) { @Sendable [weak self] _ in
                CarPlayMain.run { self?.pressed(kind) }
            }
        } else {
            button = CPBarButton(title: kind.title) { @Sendable [weak self] _ in CarPlayMain.run { self?.pressed(kind) } }
        }
        button.isEnabled = kind.isEnabled
        return button
    }

    private func pressed(_ kind: CarPlayTripBar.Button) {
        switch kind {
        case .destination: destinations?.show()
        case .cancel: planner.reset()
        case .avoidance: showAvoidanceLevels()
        case .routing, .starting: break
        }
    }

    // MARK: - Avoidance

    /// The four levels, the current one ticked. The level is the phone's
    /// stored setting, so both screens agree; picking another plans again
    /// (`TripPlanner.setAvoidanceLevel`).
    private func showAvoidanceLevels() {
        guard let interfaceController else { return }
        let current = planner.avoidanceLevel
        let check = UIImage(systemName: "checkmark")?.withRenderingMode(.alwaysTemplate)
        let items: [CPListItem] = AvoidanceLevel.allCases.map { level in
            let item = CPListItem(text: level.label, detailText: CarPlayTripText.levelDetail(level), image: nil,
                                  accessoryImage: level == current ? check : nil, accessoryType: .none)
            item.handler = { @Sendable [weak self] _, completion in
                completion()
                CarPlayMain.run {
                    guard let self else { return }
                    let planner = self.planner
                    self.plan { await planner.setAvoidanceLevel(level) ?? .superseded }
                }
            }
            return item
        }
        let list = CPListTemplate(title: "Camera Avoidance", sections: [CPListSection(items: items)])
        interfaceController.pushTemplate(list, animated: true) { @Sendable _, _ in }
    }

    // MARK: - Alerts

    /// An alert stating the condition, with Try Again where asking again
    /// could work. One at a time; a newer one replaces it.
    private func presentAlert(_ titles: [String], retry: (@MainActor () -> Void)?, planningError: Bool) {
        guard let interfaceController else { return }
        var actions: [CPAlertAction] = []
        if let retry {
            actions.append(CPAlertAction(title: "Try Again", style: .default) { @Sendable [weak self] _ in
                CarPlayMain.run {
                    self?.dismissAlert()
                    retry()
                }
            })
        }
        actions.append(CPAlertAction(title: "OK", style: .cancel) { @Sendable [weak self] _ in
            CarPlayMain.run {
                self?.dismissAlert()
                if planningError { self?.planner.dismissError() }
            }
        })
        let alert = CPAlertTemplate(titleVariants: titles, actions: Array(actions.prefix(Int(CPAlertTemplate.maximumActionCount))))
        let present: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.alert = alert
            self.alertShowsPlanningError = planningError
            interfaceController.presentTemplate(alert, animated: true) { @Sendable success, _ in
                if !success { Self.log.error("carplay alert not shown") }
            }
        }
        // Only this flow's own alert is replaced; anything else presented on
        // the car is left alone, and this alert is skipped.
        if let presented = interfaceController.presentedTemplate {
            guard presented === self.alert else {
                Self.log.info("carplay alert skipped: another template is presented")
                return
            }
            interfaceController.dismissTemplate(animated: false) { @Sendable _, _ in CarPlayMain.run { present() } }
        } else {
            present()
        }
    }

    private func dismissAlert() {
        guard let alert, let interfaceController else { return }
        self.alert = nil
        alertShowsPlanningError = false
        if interfaceController.presentedTemplate === alert {
            interfaceController.dismissTemplate(animated: true) { @Sendable _, _ in }
        }
    }
}
