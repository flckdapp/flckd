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

    func testAChosenLevelIsStoredAndReroutesTheTripAtItNow() async throws {
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let detour = try detour()
        let provider = RecordingRouteProvider(routes: [detour])
        controller.debugRouteProvider = { avoidance in
            provider.levels = avoidance
            return provider
        }
        try await start(controller)
        defer { controller.stop() }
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
        XCTAssertFalse(controller.rerouteFailed)
    }

    /// A reroute already in flight may have read the old level, so a change
    /// during it replans once it lands, at the newest level.
    func testAChangeDuringAReroutePlansAgainAfterIt() async throws {
        UserDefaults.standard.set(AvoidanceLevel.low.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let controller = try makeController()
        let provider = RecordingRouteProvider(routes: [try detour()])
        provider.hold = true
        controller.debugRouteProvider = { avoidance in
            provider.levels = avoidance
            return provider
        }
        try await start(controller)
        defer { controller.stop() }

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

/// Records what each reroute asked for, including the trip's level at the
/// time, and can hold a request until released.
private final class RecordingRouteProvider: CustomRouteProvider, @unchecked Sendable {
    struct Call {
        let level: AvoidanceLevel?
        let waypoints: [Waypoint]
    }

    private let routes: [Route]
    private let state = OSAllocatedUnfairLock(initialState: (calls: [Call](), hold: false, levels: RerouteAvoidance?.none))

    init(routes: [Route]) {
        self.routes = routes
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var hold: Bool {
        get { state.withLock { $0.hold } }
        set { state.withLock { $0.hold = newValue } }
    }
    var levels: RerouteAvoidance? {
        get { state.withLock { $0.levels } }
        set { state.withLock { $0.levels = newValue } }
    }

    func getRoutes(userLocation: UserLocation, waypoints: [Waypoint]) async throws -> [Route] {
        state.withLock { $0.calls.append(Call(level: $0.levels?.level, waypoints: waypoints)) }
        while hold { try await Task.sleep(for: .milliseconds(10)) }
        return routes
    }
}
