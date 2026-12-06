import CoreLocation
import os
import XCTest
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI
@testable import YoureFlocked

/// What the car's options panel asks of the controller: a mid-trip
/// avoidance change is stored and reroutes at once at the new level, and a
/// voice mode is picked directly. The route provider is a stand-in, as the
/// on-device one needs the engine's tiles. Positions are synthetic offsets
/// from null island.
@MainActor
final class NavigationAvoidanceRerouteTests: XCTestCase {

    private var savedLevel: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedLevel = UserDefaults.standard.object(forKey: RoutePlanOptions.avoidanceLevelKey)
    }

    override func tearDown() async throws {
        if let savedLevel {
            UserDefaults.standard.set(savedLevel, forKey: RoutePlanOptions.avoidanceLevelKey)
        } else {
            UserDefaults.standard.removeObject(forKey: RoutePlanOptions.avoidanceLevelKey)
        }
        try await super.tearDown()
    }

    /// The on-device provider reads the trip's level each time it is asked,
    /// which is what makes every later reroute keep a level picked mid-trip.
    func testTheOnDeviceProviderPlansAtTheTripsLevelAtTheTimeOfAsking() {
        let options = RoutePlanOptions(avoidanceLevel: .balanced, useFOV: false, costing: "auto", useMetric: false)
        let avoidance = RerouteAvoidance(.low)
        let provider = FlckdRouteProvider(routing: ValhallaRoutingService(), options: options, avoidance: avoidance,
                                          cameras: { _ in [] }, planned: { _ in })
        XCTAssertEqual(provider.avoidanceLevel, .low)
        avoidance.set(.max)
        XCTAssertEqual(provider.avoidanceLevel, .max)
        let fixed = FlckdRouteProvider(routing: ValhallaRoutingService(), options: options, cameras: { _ in [] }, planned: { _ in })
        XCTAssertEqual(fixed.avoidanceLevel, .balanced, "without a trip level, the options' level")
    }

    private static let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    private static let b = CLLocationCoordinate2D(latitude: 0.001, longitude: 0)
    private static let c = CLLocationCoordinate2D(latitude: 0.002, longitude: 0)
    private static let side = CLLocationCoordinate2D(latitude: 0.001, longitude: 0.001)

    private func makeController() throws -> NavigationSessionController {
        let controller = NavigationSessionController(
            locationManager: LocationManager(), cameraStore: CameraStore(), proximityEngine: ProximityAlertEngine(),
            liveActivityManager: LiveActivityManager(activityRequestsEnabled: false), routingService: ValhallaRoutingService())
        controller.debugNavigationResponse = try OSRMFixture.response(shape: [Self.a, Self.b, Self.c])
        return controller
    }

    private func start(_ controller: NavigationSessionController) async throws {
        let plan = RoutePlan(route: ValhallaRoute(coordinates: [Self.a, Self.b, Self.c], distanceKm: 0.2226, timeSeconds: 30,
                                                  maneuvers: []),
                             avoidedCount: 0, totalCount: 0, requestJSON: Data("{}".utf8), candidateIndex: 0)
        await controller.start(plan: plan, destination: .init(name: "Test", coordinate: Self.c), routeCameras: [])
        XCTAssertTrue(controller.isActive, "\(String(describing: controller.startError))")
        try await waitUntil("state mirrored") { controller.state?.remainingWaypoints?.isEmpty == false }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what)
    }

    private func detour() throws -> Route {
        try XCTUnwrap(FlckdRouteProvider.routes(fromOSRM: OSRMFixture.response(shape: [Self.a, Self.side, Self.c])).first)
    }

    /// Wires a fresh recording provider into each trip the controller
    /// starts; `providers` lists them in order.
    private func record(_ controller: NavigationSessionController, routes: [Route], hold: Bool = false,
                        fails: Bool = false) -> ProviderLog {
        let log = ProviderLog()
        controller.debugRouteProvider = { avoidance, planned in
            let provider = RecordingRouteProvider(routes: routes, levels: avoidance, planned: planned)
            provider.hold = hold
            provider.fails = fails
            log.providers.append(provider)
            return provider
        }
        return log
    }

    /// What Ferrostar's deviation handling would hand the delegate. The
    /// delegate ignores which core asks; a reroute's result from a core that
    /// isn't the trip's is dropped, as one from an ended trip would be.
    private func otherCore() -> FerrostarCore {
        FerrostarCore(customRouteProvider: RecordingRouteProvider(routes: [], levels: nil, planned: { _ in }),
                      locationProvider: SimulatedLocationProvider(),
                      navigationControllerConfig: NavigationSessionController.navigationConfig,
                      networkSession: NoNetworkRequestLoader(),
                      spokenInstructionObserver: SpokenInstructionObserver(
                        synthesizer: SilentNavigationSynthesizer(), isMuted: true, managesAudioSession: false))
    }

    private func isDoNothing(_ action: CorrectiveAction) -> Bool {
        if case .doNothing = action { return true }
        return false
    }

    private var remaining: [Waypoint] {
        [Waypoint(coordinate: GeographicCoordinate(lat: Self.c.latitude, lng: Self.c.longitude), kind: .break)]
    }

    func testAChosenLevelIsStoredAndReroutesTheTripAtItNow() async throws {
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let detour = try detour()
        let log = record(controller, routes: [detour])
        try await start(controller)
        defer { controller.stop() }
        let provider = try XCTUnwrap(log.providers.first)
        XCTAssertEqual(controller.avoidanceLevel, .balanced)

        controller.setAvoidanceLevel(.balanced)
        XCTAssertFalse(controller.isRerouting, "the level the trip already routes at changes nothing")
        XCTAssertTrue(provider.calls.isEmpty)

        controller.setAvoidanceLevel(.high)
        XCTAssertTrue(controller.isRerouting, "rerouting at once: the chime, the Live Activity and the car's pause")
        XCTAssertEqual(controller.avoidanceLevel, .high)
        XCTAssertEqual(controller.rerouteCause, .avoidanceChanged, "the car resumes with an alternate route, not a missed turn")
        XCTAssertEqual(RoutePlanOptions.storedAvoidanceLevel(), .high, "stored where the phone's slider keeps it")

        try await waitUntil("reroute accepted") { !controller.isRerouting }
        XCTAssertEqual(provider.calls.map(\.level), [.high], "the provider planned at the new level")
        let call = try XCTUnwrap(provider.calls.first)
        XCTAssertEqual(call.waypoints.last?.coordinate.lat ?? 0, Self.c.latitude, accuracy: 1e-6, "to the destination")
        XCTAssertEqual(controller.currentRoute?.geometry.map(\.lng), detour.geometry.map(\.lng), "the new route is the trip's")
        XCTAssertEqual(controller.currentRoute?.geometry[1].lng ?? 0, Self.side.longitude, accuracy: 1e-6)
        XCTAssertEqual(controller.rerouteCount, 1)
        XCTAssertNotNil(controller.lastReroute, "the phone shows what the new route avoids")
        XCTAssertFalse(controller.rerouteFailed)
    }

    /// A reroute already in flight may have read the old level, so a change
    /// during it replans once it lands, at the newest level.
    func testAChangeDuringAnAvoidanceReroutePlansAgainAfterIt() async throws {
        UserDefaults.standard.set(AvoidanceLevel.low.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let log = record(controller, routes: [try detour()], hold: true)
        try await start(controller)
        defer { controller.stop() }
        let provider = try XCTUnwrap(log.providers.first)

        controller.setAvoidanceLevel(.high)
        try await waitUntil("first request asked") { provider.calls.count == 1 }
        controller.setAvoidanceLevel(.max)
        XCTAssertEqual(provider.calls.count, 1, "one request at a time")
        provider.hold = false

        try await waitUntil("second request asked") { provider.calls.count == 2 }
        try await waitUntil("settled") { !controller.isRerouting }
        XCTAssertEqual(provider.calls.map(\.level), [.high, .max])
        XCTAssertEqual(controller.avoidanceLevel, .max)
    }

    /// Ferrostar started a reroute when the level changed: it runs out, and
    /// the trip then replans at the new level.
    func testAChangeDuringAFerrostarRerouteReplansAfterIt() async throws {
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let log = record(controller, routes: [try detour()])
        try await start(controller)
        defer { controller.stop() }
        let provider = try XCTUnwrap(log.providers.first)
        let ferrostar = otherCore()

        let action = controller.core(ferrostar, correctiveActionForDeviation: .completelyOffRoute(deviationFromRouteLine: 80),
                                     remainingWaypoints: remaining)
        XCTAssertFalse(isDoNothing(action), "Ferrostar's reroute goes ahead")
        XCTAssertTrue(controller.isRerouting)

        controller.setAvoidanceLevel(.high)
        XCTAssertEqual(controller.avoidanceLevel, .high, "taken: the trip replans at it once Ferrostar's reroute ends")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(provider.calls.isEmpty, "nothing asked alongside Ferrostar's reroute")

        // Ferrostar's result arrives (from a core that isn't the trip's, so
        // it is dropped, as any stale result is) and its reroute ends.
        controller.core(ferrostar, loadedAlternateRoutes: [try detour()])
        try await waitUntil("avoidance request asked") { provider.calls.count == 1 }
        try await waitUntil("settled") { !controller.isRerouting }
        XCTAssertEqual(provider.calls.map(\.level), [.high])
        XCTAssertEqual(controller.rerouteCount, 1)
    }

    /// The race the reviewer found: a location update asking for a reroute
    /// before Ferrostar's own in-flight guard is set. It is refused, so
    /// there is one request and one accept.
    func testADeviationDuringAnAvoidanceRerouteStartsNoSecondRequest() async throws {
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let log = record(controller, routes: [try detour()], hold: true)
        try await start(controller)
        defer { controller.stop() }
        let provider = try XCTUnwrap(log.providers.first)

        controller.setAvoidanceLevel(.high)
        let early = controller.core(otherCore(), correctiveActionForDeviation: .completelyOffRoute(deviationFromRouteLine: 80),
                                    remainingWaypoints: remaining)
        XCTAssertTrue(isDoNothing(early), "before the request is under way")
        try await waitUntil("request asked") { provider.calls.count == 1 }
        let during = controller.core(otherCore(), correctiveActionForDeviation: .completelyOffRoute(deviationFromRouteLine: 80),
                                     remainingWaypoints: remaining)
        XCTAssertTrue(isDoNothing(during), "while it runs")
        XCTAssertEqual(controller.rerouteCause, .avoidanceChanged, "not overwritten")

        provider.hold = false
        try await waitUntil("settled") { !controller.isRerouting }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(provider.calls.count, 1)
        XCTAssertEqual(controller.rerouteCount, 1, "accepted once")
    }

    /// The trip ends while the provider is still planning; a new trip starts
    /// before it reports. Its outcome reaches neither trip.
    func testEndingTheTripDuringAnAvoidanceRerouteDropsItsOutcome() async throws {
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let log = record(controller, routes: [try detour()], hold: true, fails: true)
        try await start(controller)
        let first = try XCTUnwrap(log.providers.first)
        controller.setAvoidanceLevel(.high)
        try await waitUntil("request asked") { first.calls.count == 1 }

        controller.stop()
        XCTAssertFalse(controller.isRerouting)
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        try await start(controller)
        defer { controller.stop() }
        let route = controller.currentRoute?.geometry.map(\.lng)

        first.hold = false
        try await waitUntil("old request finished") { first.finished }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(controller.rerouteFailed, "the old trip's failure isn't the new trip's")
        XCTAssertNil(controller.lastReroute)
        XCTAssertFalse(controller.isRerouting)
        XCTAssertEqual(controller.rerouteCount, 0)
        XCTAssertEqual(controller.avoidanceLevel, .balanced)
        XCTAssertEqual(controller.currentRoute?.geometry.map(\.lng), route)
    }

    /// The same for a report of success, which would show a reroute toast.
    func testAnEndedTripsPlanReportIsDropped() async throws {
        let controller = try makeController()
        let log = record(controller, routes: [try detour()], hold: true)
        try await start(controller)
        let provider = try XCTUnwrap(log.providers.first)
        controller.setAvoidanceLevel(controller.avoidanceLevel == .max ? .low : .max)
        try await waitUntil("request asked") { provider.calls.count == 1 }
        controller.stop()

        provider.hold = false
        try await waitUntil("finished") { provider.finished }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(controller.lastReroute)
        XCTAssertFalse(controller.rerouteFailed)
        XCTAssertEqual(controller.rerouteCount, 0)
    }

    /// The new level finds the route the trip is already on: nothing is
    /// restarted, announced or counted, and the level is kept.
    func testTheSameRouteAtTheNewLevelIsNotANewRoute() async throws {
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let same = try XCTUnwrap(FlckdRouteProvider.routes(fromOSRM: OSRMFixture.response(shape: [Self.a, Self.b, Self.c])).first)
        let log = record(controller, routes: [same])
        try await start(controller)
        defer { controller.stop() }
        let provider = try XCTUnwrap(log.providers.first)

        controller.setAvoidanceLevel(.high)
        try await waitUntil("settled") { !controller.isRerouting && provider.finished }
        XCTAssertEqual(provider.calls.count, 1)
        XCTAssertEqual(controller.rerouteCount, 0, "not counted")
        XCTAssertNil(controller.lastReroute, "no new-route toast")
        XCTAssertFalse(controller.rerouteFailed)
        XCTAssertEqual(controller.avoidanceLevel, .high)
        XCTAssertEqual(RoutePlanOptions.storedAvoidanceLevel(), .high)
    }

    func testFollowingTheSameRoadAllowsForWhereTheCarIs() throws {
        let current = try XCTUnwrap(FlckdRouteProvider.routes(fromOSRM: OSRMFixture.response(shape: [Self.a, Self.b, Self.c])).first)
        let fromB = try XCTUnwrap(FlckdRouteProvider.routes(fromOSRM: OSRMFixture.response(shape: [Self.b, Self.c])).first)
        XCTAssertTrue(NavigationSessionController.followsSameRoad(current, as: current, remaining: nil))
        XCTAssertTrue(NavigationSessionController.followsSameRoad(fromB, as: current, remaining: 111.3),
                      "the rest of the route, from where the car is")
        XCTAssertFalse(NavigationSessionController.followsSameRoad(try detour(), as: current, remaining: nil),
                       "leaves the road")
        XCTAssertFalse(NavigationSessionController.followsSameRoad(fromB, as: current, remaining: nil),
                       "on the road but not as long as what remains")
    }

    func testVoiceModeIsPickedDirectlyAndTheButtonCarriesOnFromIt() async throws {
        let controller = try makeController()
        controller.setVoiceMode(.muted)
        XCTAssertEqual(controller.voiceMode, .all, "nothing to change without a trip")
        try await start(controller)
        defer { controller.stop() }

        controller.setVoiceMode(.camerasOnly)
        XCTAssertEqual(controller.voiceMode, .camerasOnly)
        controller.cycleVoiceMode()
        XCTAssertEqual(controller.voiceMode, .muted, "the voice buttons go on from the panel's choice")
    }
}

@MainActor
private final class ProviderLog {
    var providers: [RecordingRouteProvider] = []
}

/// Records what each reroute asked for, including the trip's level at the
/// time, and can hold a request until released. Reports through `planned`
/// as the on-device provider does: success, or failure before throwing.
private final class RecordingRouteProvider: CustomRouteProvider, @unchecked Sendable {
    struct Call {
        let level: AvoidanceLevel?
        let waypoints: [Waypoint]
    }

    private struct Failed: Error {}

    private let routes: [Route]
    private let levels: RerouteAvoidance?
    private let planned: @Sendable (Result<RoutePlanStats, Error>) -> Void
    private let state = OSAllocatedUnfairLock(initialState: (calls: [Call](), hold: false, fails: false, finished: false))

    init(routes: [Route], levels: RerouteAvoidance?, planned: @escaping @Sendable (Result<RoutePlanStats, Error>) -> Void) {
        self.routes = routes
        self.levels = levels
        self.planned = planned
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var finished: Bool { state.withLock { $0.finished } }
    var hold: Bool {
        get { state.withLock { $0.hold } }
        set { state.withLock { $0.hold = newValue } }
    }
    var fails: Bool {
        get { state.withLock { $0.fails } }
        set { state.withLock { $0.fails = newValue } }
    }

    func getRoutes(userLocation: UserLocation, waypoints: [Waypoint]) async throws -> [Route] {
        let level = levels?.level
        state.withLock { $0.calls.append(Call(level: level, waypoints: waypoints)) }
        while hold { try? await Task.sleep(for: .milliseconds(10)) }
        defer { state.withLock { $0.finished = true } }
        if fails {
            planned(.failure(Failed()))
            throw Failed()
        }
        planned(.success(RoutePlanStats(avoidedCount: 1, totalCount: 2, date: Date())))
        return routes
    }
}
