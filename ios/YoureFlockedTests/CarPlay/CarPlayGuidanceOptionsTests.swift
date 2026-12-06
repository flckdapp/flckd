import CarPlay
import CoreLocation
import XCTest
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI
@testable import YoureFlocked

/// The options panel the car shows from the trip estimates' ellipsis during
/// guidance (iOS 27): its rows, ticks and the panel built from them.
@MainActor
final class CarPlayGuidanceOptionsTests: XCTestCase {

    // MARK: - Options Panel

    func testOptionsOfferTheFourLevelsTheVoiceModesAndEndWithTheCurrentOnesTicked() {
        let sections = CarPlayGuidanceOptions.sections(level: .high, voice: .init(mode: .camerasOnly, enabled: true))
        XCTAssertEqual(sections.map(\.title), ["Camera Avoidance", "Voice", nil])
        XCTAssertEqual(sections[0].rows.map(\.action), AvoidanceLevel.allCases.map { .avoidance($0) })
        XCTAssertEqual(sections[0].rows.map(\.text), ["Low", "Balanced", "High", "Max"])
        XCTAssertEqual(sections[0].rows.filter(\.checked).map(\.action), [.avoidance(.high)])
        XCTAssertEqual(sections[1].rows.map(\.action), [.voice(.all), .voice(.camerasOnly), .voice(.muted)])
        XCTAssertEqual(sections[1].rows.map(\.text), ["All Prompts", "Camera Warnings Only", "Muted"])
        XCTAssertEqual(sections[1].rows.filter(\.checked).map(\.action), [.voice(.camerasOnly)])
        XCTAssertEqual(sections[2].rows.map(\.action), [.end])
        XCTAssertEqual(sections[2].rows.map(\.text), ["End Route"])
        XCTAssertTrue(sections.flatMap(\.rows).allSatisfy(\.enabled))
        XCTAssertLessThanOrEqual(sections.flatMap(\.rows).count, 12, "Apple's guide: up to 12 items in a map panel")
    }

    /// As the voice button: silence and disabled with the master switch off.
    func testVoiceRowsAreDisabledAndUntickedWithVoiceOff() {
        let sections = CarPlayGuidanceOptions.sections(level: .balanced, voice: .init(mode: .all, enabled: false))
        XCTAssertEqual(sections[1].title, "Voice Is Off")
        XCTAssertTrue(sections[1].rows.allSatisfy { !$0.enabled && !$0.checked })
        XCTAssertTrue(sections[0].rows.allSatisfy(\.enabled))
        XCTAssertTrue(sections[2].rows.allSatisfy(\.enabled))
    }

    func testOnlyALevelOrEndClosesThePanel() {
        XCTAssertTrue(CarPlayGuidanceOptions.closesPanel(.avoidance(.low)))
        XCTAssertTrue(CarPlayGuidanceOptions.closesPanel(.end))
        XCTAssertFalse(CarPlayGuidanceOptions.closesPanel(.voice(.muted)))
    }

    func testThePanelCarriesTheRowsAndFollowsChanges() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("map panels are iOS 27") }
        let options = CarPlayGuidanceOptionsPanel(mapTemplate: CPMapTemplate()) { _ in }
        let panel = options.makePanel(CarPlayGuidanceOptions.sections(level: .balanced, voice: .init(mode: .all, enabled: true)))
        XCTAssertEqual(panel.title, "Options")
        XCTAssertNil(panel.buttonConfiguration)
        XCTAssertEqual(panel.sections.map(\.title), ["Camera Avoidance", "Voice", nil])
        XCTAssertEqual(panel.sections.flatMap(\.items).compactMap { $0.userInfo as? String }, [
            "avoidance.0", "avoidance.1", "avoidance.2", "avoidance.3",
            "voice.all", "voice.camerasOnly", "voice.muted", "end",
        ])
        XCTAssertTrue(panel.sections.flatMap(\.items).allSatisfy(\.isEnabled))

        options.update(CarPlayGuidanceOptions.sections(level: .balanced, voice: .init(mode: .all, enabled: false)))
        XCTAssertEqual(panel.sections[1].title, "Voice Is Off", "the same panel, its sections replaced")
        XCTAssertFalse(panel.sections[1].items.contains(where: \.isEnabled))
    }

    // MARK: - The panel the car's session has

    /// The owner's report: after picking a level or a voice mode, reopening
    /// the panel showed the old tick. These follow the whole path, from the
    /// controller to the panel assigned to the car's navigation session.

    private static let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    private static let b = CLLocationCoordinate2D(latitude: 0.001, longitude: 0)
    private static let c = CLLocationCoordinate2D(latitude: 0.002, longitude: 0)
    private static let side = CLLocationCoordinate2D(latitude: 0.001, longitude: 0.001)

    private var savedLevel: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedLevel = UserDefaults.standard.object(forKey: RoutePlanOptions.avoidanceLevelKey)
        UserDefaults.standard.set(AvoidanceLevel.balanced.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
    }

    override func tearDown() async throws {
        if let savedLevel {
            UserDefaults.standard.set(savedLevel, forKey: RoutePlanOptions.avoidanceLevelKey)
        } else {
            UserDefaults.standard.removeObject(forKey: RoutePlanOptions.avoidanceLevelKey)
        }
        try await super.tearDown()
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what)
    }

    /// A trip under way with the car connected: the controller, with a
    /// stand-in route provider that answers reroutes with a detour, and the
    /// car's guidance following it on a map template.
    private func tripOnTheCar() async throws -> (NavigationSessionController, CarPlayGuidanceSession) {
        let controller = NavigationSessionController(
            locationManager: LocationManager(), cameraStore: CameraStore(), proximityEngine: ProximityAlertEngine(),
            liveActivityManager: LiveActivityManager(activityRequestsEnabled: false), routingService: ValhallaRoutingService())
        controller.debugNavigationResponse = try OSRMFixture.response(shape: [Self.a, Self.b, Self.c])
        let detour = try XCTUnwrap(FlckdRouteProvider.routes(fromOSRM: OSRMFixture.response(shape: [Self.a, Self.side, Self.c])).first)
        controller.debugRouteProvider = { _, _ in DetourProvider(route: detour) }
        let plan = RoutePlan(route: ValhallaRoute(coordinates: [Self.a, Self.b, Self.c], distanceKm: 0.2226, timeSeconds: 30,
                                                  maneuvers: []),
                             avoidedCount: 0, totalCount: 0, requestJSON: Data("{}".utf8), candidateIndex: 0)
        await controller.start(plan: plan, destination: .init(name: "Test", coordinate: Self.c), routeCameras: [])
        XCTAssertTrue(controller.isActive)
        try await waitUntil("state mirrored") { controller.state?.remainingWaypoints?.isEmpty == false }
        let template = CPMapTemplate()
        let guidance = CarPlayGuidanceSession(session: controller, mapTemplate: template,
                                              alerts: CarPlayNavigationAlerts(presenter: template),
                                              displayScale: { 2 }, voiceEnabled: { true })
        guidance.start()
        try await waitUntil("car session started") { guidance.isNavigating }
        return (controller, guidance)
    }

    /// The ticked rows of the panel the session has, as CarPlay gets them.
    @available(iOS 27.0, *)
    private func ticked(_ guidance: CarPlayGuidanceSession) -> [String] {
        (guidance.sessionOptionsPanel?.sections ?? []).flatMap(\.items).compactMap { item in
            guard (item.value(forKey: "panelItemObject") as? CPListItem)?.accessoryImage != nil else { return nil }
            return item.userInfo as? String
        }
    }

    func testTheSessionsPanelTicksTheVoiceModePicked() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("map panels are iOS 27") }
        let (controller, guidance) = try await tripOnTheCar()
        defer { guidance.stop(); controller.stop() }
        let first = try XCTUnwrap(guidance.sessionOptionsPanel)
        XCTAssertEqual(ticked(guidance), ["avoidance.1", "voice.all"])

        controller.setVoiceMode(.muted)
        try await waitUntil("panel replaced") { guidance.sessionOptionsPanel !== first }
        XCTAssertEqual(ticked(guidance), ["avoidance.1", "voice.muted"], "a new panel with the tick moved")

        controller.cycleVoiceMode()
        try await waitUntil("voice button followed") { self.ticked(guidance).contains("voice.all") }
        XCTAssertEqual(ticked(guidance), ["avoidance.1", "voice.all"], "the voice button moves the tick too")
    }

    func testTheSessionsPanelTicksTheLevelPickedAfterTheReroute() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("map panels are iOS 27") }
        let (controller, guidance) = try await tripOnTheCar()
        defer { guidance.stop(); controller.stop() }
        XCTAssertEqual(ticked(guidance), ["avoidance.1", "voice.all"])
        let first = try XCTUnwrap(guidance.sessionOptionsPanel)

        controller.setAvoidanceLevel(.high)
        try await waitUntil("rerouted") { controller.rerouteCount == 1 && !controller.isRerouting }
        try await waitUntil("panel follows") { self.ticked(guidance).first == "avoidance.2" }
        XCTAssertEqual(controller.avoidanceLevel, .high)
        XCTAssertFalse(guidance.sessionOptionsPanel === first, "assigned anew, as CarPlay shows")
        XCTAssertEqual(ticked(guidance), ["avoidance.2", "voice.all"], "still on High after the car resumed with the new route")
    }
}

/// Answers every reroute with the same detour, at once.
private final class DetourProvider: CustomRouteProvider, Sendable {
    private let route: Route
    init(route: Route) { self.route = route }
    func getRoutes(userLocation: UserLocation, waypoints: [Waypoint]) async throws -> [Route] { [route] }
}
