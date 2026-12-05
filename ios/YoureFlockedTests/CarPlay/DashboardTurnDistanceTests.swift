import AVFoundation
import Combine
import CoreLocation
import XCTest
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI
@testable import YoureFlocked

/// The two turn distances on the CarPlay Dashboard: the system maneuver card,
/// fed by `CarPlayGuidanceSession`'s maneuver estimates, and the Live
/// Activity's small card, fed by `FlckdNavigationWidgetProvider` through
/// `NavigationActivityFeed`. Both read the same Ferrostar updates, so they
/// should never read differently for the same maneuver.
///
/// The real Rust core is driven with fixes every 31 m (about a second at
/// highway speed) through a step boundary onto a six-mile step, down that
/// step, completely off the route without a reroute, and through a reroute.
/// After every update the test records what each card would read and checks
/// they agree. Positions are synthetic offsets from null island; text is
/// invented.
@MainActor
final class DashboardTurnDistanceTests: XCTestCase {

    // MARK: - Geometry

    private static let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    private static let b = CLLocationCoordinate2D(latitude: 0.003, longitude: 0)
    /// About 6.0 mi east of `b`.
    private static let c = CLLocationCoordinate2D(latitude: 0.003, longitude: 0.087)
    private static let d = CLLocationCoordinate2D(latitude: 0.006, longitude: 0.087)
    /// 89 m north of the long step: completely off the route.
    private static let offRouteLatitude = 0.0038
    private static let lonStep = 0.00028

    private static let mainSteps: [OSRMFixture.Step] = [
        step([a, b], "depart", nil, "Test Road"),
        step([b, c], "turn", "right", "Test Highway"),
        step([c, d], "turn", "left", "Example Avenue"),
        step([d, d], "arrive", nil, "Test Destination"),
    ]

    private static func detourSteps(from start: CLLocationCoordinate2D) -> [OSRMFixture.Step] {
        let rejoin = CLLocationCoordinate2D(latitude: offRouteLatitude, longitude: c.longitude)
        return [
            step([start, rejoin], "depart", nil, "Detour Road"),
            step([rejoin, d], "turn", "left", "Example Avenue"),
            step([d, d], "arrive", nil, "Test Destination"),
        ]
    }

    /// Valhalla's step lengths run about 0.1% longer than Ferrostar's
    /// haversine length of the same geometry (measured on real answers), so
    /// the banner is live from the start of every step, as on the road.
    private static func step(_ geometry: [CLLocationCoordinate2D], _ type: String, _ modifier: String?,
                             _ text: String) -> OSRMFixture.Step {
        let length = haversine(geometry[0], geometry[1]) * 1.001
        return OSRMFixture.Step(geometry: geometry, maneuverType: type, modifier: modifier, instruction: text,
                                roadName: text, distanceMeters: length, durationSeconds: length / 29)
    }

    private static func haversine(_ p: CLLocationCoordinate2D, _ q: CLLocationCoordinate2D) -> Double {
        let r = 6_371_008.8
        let dLat = (q.latitude - p.latitude) * .pi / 180
        let dLon = (q.longitude - p.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(p.latitude * .pi / 180) * cos(q.latitude * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(sqrt(h))
    }

    // MARK: - Fixtures

    private var locationProvider: TraceLocationProvider!
    private var core: FerrostarCore!
    private var delegate: NoRerouteDelegate!
    private var cancellables = Set<AnyCancellable>()
    private var tick: TimeInterval = 0
    private let units = DistanceUnits.imperial

    override func setUp() async throws {
        try await super.setUp()
        locationProvider = TraceLocationProvider()
        delegate = NoRerouteDelegate()
        core = FerrostarCore(
            customRouteProvider: NoRouteProvider(),
            locationProvider: locationProvider,
            navigationControllerConfig: NavigationSessionController.navigationConfig,
            networkSession: NoNetworkRequestLoader(),
            spokenInstructionObserver: SpokenInstructionObserver(
                synthesizer: SilentSynthesizer(), isMuted: true, managesAudioSession: false
            )
        )
        core.delegate = delegate
    }

    override func tearDown() async throws {
        cancellables.removeAll()
        core.stopNavigation()
        core = nil
        try await super.tearDown()
    }

    // MARK: - Tests

    func testBothCardsReadTheSameDistanceThroughAStepBoundaryAndDownASixMileStep() async throws {
        let route = try Self.route(Self.mainSteps)
        var cards = Cards(route: route, units: units)
        try start(route, at: Self.a, cards: &cards)

        let approach = (1...10).map { CLLocationCoordinate2D(latitude: 0.0003 * Double($0), longitude: 0) }
        let highway = stride(from: Self.lonStep, to: Self.c.longitude - 0.002, by: Self.lonStep)
            .map { CLLocationCoordinate2D(latitude: Self.b.latitude, longitude: $0) }
        for point in approach + highway {
            cards.observe(try await drive(to: point))
        }

        addTrace(cards)
        XCTAssertEqual(cards.disagreements, [], "the two cards read differently")
        XCTAssertTrue(cards.trace.contains { $0.contains("car[1]") && $0.contains("5.9 mi") }, "never reached 5.9 mi on the long step")
    }

    /// Ferrostar drops the banner while the car is completely off the route
    /// and Ferrostar's throttle holds the reroute back (5 s / 50 m after the
    /// last one): no widget update, so the Live Activity keeps its last turn
    /// distance. The car's card has to hold too.
    func testCompletelyOffRouteWithoutARerouteNeitherCardMoves() async throws {
        let route = try Self.route(Self.mainSteps)
        var cards = Cards(route: route, units: units)
        var longitude = try await driveOntoTheHighway(route, fixes: 20, cards: &cards)
        var flagged = false
        for _ in 0..<12 {
            let state = try await drive(to: CLLocationCoordinate2D(latitude: Self.offRouteLatitude, longitude: longitude))
            if state.currentDeviation != .noDeviation { flagged = true }
            cards.observe(state)
            longitude += Self.lonStep
        }

        addTrace(cards)
        XCTAssertTrue(flagged, "the core never flagged the car off the route")
        XCTAssertGreaterThan(delegate.deviations, 0)
        XCTAssertEqual(cards.disagreements, [], "the two cards read differently while off the route")
        XCTAssertTrue(cards.trace.contains { $0.contains("no banner") && $0.contains("car[1]") }, "never off the route on the long step")
    }

    /// The controller's order on an accepted reroute (`acceptReroute`): the
    /// spinner went up at the deviation; the new route's first state is
    /// published and CarPlay resumes with it; then the spinner is taken down;
    /// then Ferrostar's widget update for that first state arrives.
    func testAfterARerouteTheLiveActivityNeverShowsTheOldTurnBesideTheNewCard() async throws {
        let route = try Self.route(Self.mainSteps)
        var cards = Cards(route: route, units: units)
        var longitude = try await driveOntoTheHighway(route, fixes: 20, cards: &cards)

        // Off the route: the controller raises the spinner and pauses the car.
        let off = CLLocationCoordinate2D(latitude: Self.offRouteLatitude, longitude: longitude)
        cards.observe(try await drive(to: off))
        cards.reroutingStarted()
        cards.observe(try await drive(to: off))

        // The new route, from where the car is.
        let detour = try Self.route(Self.detourSteps(from: off))
        locationProvider.lastLocation = fix(at: off)
        try core.startNavigation(route: detour)
        let first = try XCTUnwrap(core.state)
        cards.rerouteAccepted(route: detour, firstState: first)

        for _ in 0..<15 {
            longitude += Self.lonStep
            cards.observe(try await drive(to: CLLocationCoordinate2D(latitude: Self.offRouteLatitude, longitude: longitude)))
        }

        addTrace(cards)
        XCTAssertEqual(cards.disagreements, [], "the two cards read differently around the reroute")
    }

    // MARK: - Driving

    /// From the start, round the corner and `fixes` fixes along the long
    /// step. Returns the next fix's longitude.
    private func driveOntoTheHighway(_ route: Route, fixes: Int, cards: inout Cards) async throws -> Double {
        try start(route, at: Self.a, cards: &cards)
        for index in 1...10 {
            cards.observe(try await drive(to: CLLocationCoordinate2D(latitude: 0.0003 * Double(index), longitude: 0)))
        }
        var longitude = Self.lonStep
        for _ in 0..<fixes {
            cards.observe(try await drive(to: CLLocationCoordinate2D(latitude: Self.b.latitude, longitude: longitude)))
            longitude += Self.lonStep
        }
        return longitude
    }

    private static func route(_ steps: [OSRMFixture.Step]) throws -> Route {
        try XCTUnwrap(FlckdRouteProvider.routes(fromOSRM: OSRMFixture.response(steps: steps)).first)
    }

    private func start(_ route: Route, at point: CLLocationCoordinate2D, cards: inout Cards) throws {
        locationProvider.lastLocation = fix(at: point)
        try core.startNavigation(route: route)
        cards.begin(firstState: try XCTUnwrap(core.state))
    }

    private func fix(at coordinate: CLLocationCoordinate2D) -> UserLocation {
        tick += 1
        return UserLocation(coordinates: GeographicCoordinate(lat: coordinate.latitude, lng: coordinate.longitude),
                            horizontalAccuracy: 5, courseOverGround: nil,
                            timestamp: Date(timeIntervalSince1970: tick), speed: nil)
    }

    /// Pushes one fix and returns the state the core published for it.
    private func drive(to point: CLLocationCoordinate2D) async throws -> NavigationState {
        let location = fix(at: point)
        let published = expectation(description: "state for t=\(location.timestamp.timeIntervalSince1970)")
        var captured: NavigationState?
        core.$state
            .compactMap { $0 }
            .filter { $0.fixTimestamp == location.timestamp }
            .first()
            .sink { state in
                captured = state
                published.fulfill()
            }
            .store(in: &cancellables)
        locationProvider.push(location)
        await fulfillment(of: [published], timeout: 5)
        return try XCTUnwrap(captured)
    }

    private func addTrace(_ cards: Cards) {
        let attachment = XCTAttachment(string: cards.trace.joined(separator: "\n"))
        attachment.name = "\(name) trace"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

// MARK: - The Two Cards

/// What each Dashboard card reads after each update, decided by the same
/// code the app runs: `CarPlayGuidance` for the car's card, and
/// `NavigationActivityFeed` with the widget provider's inputs for the Live
/// Activity (the camera-tracking-off path, where nothing else pushes).
@MainActor
private struct Cards {
    var route: Route
    let units: DistanceUnits

    /// The car's card: the step whose maneuver it shows and the distance it
    /// last received for it.
    var carStep: Int?
    var carDistance: Double?
    var carKey: CarPlayGuidance.EstimateKey?
    var carPaused = false

    /// The Live Activity: what it last pushed.
    var feed = NavigationActivityFeed()
    var laShown: NavigationActivityFields?

    var update = 0
    var trace: [String] = []
    var disagreements: [String] = []

    init(route: Route, units: DistanceUnits) {
        self.route = route
        self.units = units
    }

    mutating func begin(firstState: NavigationState) {
        carStep = 0
        carDistance = route.steps.first?.distance
        observe(firstState)
    }

    /// One published state, as `CarPlayGuidanceSession.apply(.update)` and
    /// `FerrostarCore.update` → `FlckdNavigationWidgetProvider` see it.
    mutating func observe(_ state: NavigationState) {
        update += 1
        if !carPaused { carUpdate(state) }
        widgetUpdate(state)
        record(state)
    }

    mutating func reroutingStarted() {
        carPaused = true
        if feed.setRerouting(true, units: units) { laShown = feed.fields }
        trace.append("     reroute started")
    }

    mutating func rerouteAccepted(route newRoute: Route, firstState: NavigationState) {
        // CarPlay: `reroute` installs the route and resumes with the state's
        // progress (`resume`), then `update` runs.
        route = newRoute
        let completed = CarPlayGuidance.completedSteps(routeSteps: route.steps, remaining: firstState.remainingSteps) ?? 0
        carStep = completed
        carDistance = firstState.currentProgress?.distanceToNextManeuver ?? route.steps[completed].distance
        carKey = nil
        carPaused = false
        carUpdate(firstState)
        // The controller's deferred `setRerouting(false)`.
        if feed.setRerouting(false, units: units) { laShown = feed.fields }
        update += 1
        record(firstState, note: "spinner down")
        // Ferrostar's widget update for the route's first state.
        widgetUpdate(firstState)
        update += 1
        record(firstState, note: "first widget update")
    }

    private mutating func carUpdate(_ state: NavigationState) {
        guard let progress = state.currentProgress else { return }
        let completed = CarPlayGuidance.completedSteps(routeSteps: route.steps, remaining: state.remainingSteps)
        if let completed, completed != carStep {
            carStep = completed
            carKey = nil
            carDistance = route.steps[completed].distance
        }
        guard let estimate = CarPlayGuidance.maneuverEstimate(
            completed: completed, cardStep: carStep, hasBanner: state.currentVisualInstruction != nil,
            distance: progress.distanceToNextManeuver, seconds: progress.durationToNextManeuver) else { return }
        let key = CarPlayGuidance.stepKey(distance: estimate.distance, seconds: estimate.seconds, units: units)
        if key != carKey {
            carKey = key
            carDistance = estimate.distance
        }
    }

    private mutating func widgetUpdate(_ state: NavigationState) {
        guard let banner = state.currentVisualInstruction, let progress = state.currentProgress else { return }
        let content = banner.primaryContent
        let maneuver = ManeuverType(osrmType: content.maneuverType, modifier: content.maneuverModifier,
                                    roundaboutExitDegrees: content.roundaboutExitDegrees)
        let fields = NavigationActivityFields(
            maneuverCode: maneuver.rawValue,
            instruction: content.text.isEmpty ? maneuver.displayLabel : content.text,
            distanceToNextTurnMeters: progress.distanceToNextManeuver,
            eta: nil)
        if feed.receive(fields, units: units) { laShown = feed.fields }
    }

    private mutating func record(_ state: NavigationState, note: String = "") {
        let car = carPaused ? "paused" : carStep.map { step in
            "car[\(step)] \(carDistance.map(units.turnDistanceText) ?? "-")"
        } ?? "-"
        let la: String
        if let laShown {
            la = laShown.isRerouting ? "LA Rerouting…"
                : "LA \(laShown.instruction ?? "-") \(laShown.distanceToNextTurnMeters.map(units.turnDistanceText) ?? "-")"
        } else {
            la = "LA -"
        }
        let actual = state.currentProgress.map { Int($0.distanceToNextManeuver) } ?? -1
        let banner = state.currentVisualInstruction == nil ? " no banner" : ""
        let line = "#\(update) \(actual) m\(banner) | \(car) | \(la) \(note)"
        trace.append(line)
        checkAgreement(line)
    }

    /// Where both cards show a distance, it is the same text for the same
    /// maneuver.
    private mutating func checkAgreement(_ line: String) {
        guard !carPaused, let carStep, let carDistance, let laShown, !laShown.isRerouting,
              let laDistance = laShown.distanceToNextTurnMeters else { return }
        let cardText = route.steps[carStep].visualInstructions.first?.primaryContent.text
        if laShown.instruction != cardText || units.turnDistanceText(laDistance) != units.turnDistanceText(carDistance) {
            disagreements.append(line)
        }
    }
}

// MARK: - Fakes

private final class TraceLocationProvider: LocationProviding {
    weak var delegate: LocationManagingDelegate?
    var authorizationStatus: CLAuthorizationStatus = .authorizedAlways
    var lastLocation: UserLocation?
    var lastHeading: Heading?

    func startUpdating() {}
    func stopUpdating() {}

    func push(_ location: UserLocation) {
        lastLocation = location
        delegate?.locationManager(self, didUpdateLocations: [location])
    }
}

/// Stands in for Ferrostar's reroute throttle: deviations are flagged but no
/// reroute is asked for.
private final class NoRerouteDelegate: FerrostarCoreDelegate, @unchecked Sendable {
    private(set) var deviations = 0

    func core(_: FerrostarCore, didStartWith _: Route) {}

    func core(_: FerrostarCore, correctiveActionForDeviation _: DeviationKind,
              remainingWaypoints _: [Waypoint]) -> CorrectiveAction {
        deviations += 1
        return .doNothing
    }

    func core(_: FerrostarCore, loadedAlternateRoutes _: [Route]) {}
}

private final class NoRouteProvider: CustomRouteProvider, Sendable {
    func getRoutes(userLocation _: UserLocation, waypoints _: [Waypoint]) async throws -> [Route] { [] }
}

private final class SilentSynthesizer: SpeechSynthesizer {
    var isSpeaking: Bool { false }
    func speak(_: AVSpeechUtterance) {}
    func stopSpeaking(at _: AVSpeechBoundary) -> Bool { true }
}

private extension NavigationState {
    var fixTimestamp: Date? {
        guard case let .navigating(_, userLocation, _, _, _, _, _, _, _, _, _) = tripState else { return nil }
        return userLocation.timestamp
    }
}
