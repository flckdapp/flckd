import CoreLocation
import MapKit
import XCTest
@testable import YoureFlocked

/// Covers the trip planner's search, planning and stale-result handling with
/// the camera source, the routing engine and place lookup replaced by stubs.
/// Geometry is synthetic, in metres from null island; the regions are test
/// boxes, not real ones.
final class TripPlannerTests: XCTestCase {

    private var suiteName = ""
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        suiteName = "TripPlannerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - Geometry

    private static func point(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: north / 111_320, longitude: east / 111_320)
    }

    private static let start = point(0, 0)
    private static let end = point(1000, 0)
    /// Straight east along the corridor.
    private static let straight = [point(0, 0), point(500, 0), point(1000, 0)]
    /// Leaves the 3 km corridor box to the north and comes back.
    private static let detour = [point(0, 0), point(500, 5000), point(1000, 0)]

    /// On the shoulder of `straight`, facing oncoming traffic: can see it.
    private static let onRoute = camera(1, east: 500, north: 5, direction: "270")
    /// Inside the corridor, on a side street facing away: can't.
    private static let offRoute = camera(2, east: 500, north: 60, direction: "180")
    /// Only found along the detour.
    private static let onDetour = camera(3, east: 500, north: 4990, direction: "90")
    /// Far outside every box the planner asks about.
    private static let faraway = camera(4, east: 0, north: 20_000, direction: "0")

    private static func camera(_ id: Int64, east: Double, north: Double, direction: String) -> SurveillanceCamera {
        let p = point(east, north)
        return SurveillanceCamera(osmID: id, latitude: p.latitude, longitude: p.longitude,
                                  tags: ["surveillance:type": "ALPR", "direction": direction])
    }

    private static func routePlan(_ path: [CLLocationCoordinate2D], km: Double = 1, seconds: Double = 120,
                                  total: Int = 0, marker: String = "plan") -> RoutePlan {
        RoutePlan(route: ValhallaRoute(coordinates: path, distanceKm: km, timeSeconds: seconds, maneuvers: []),
                  avoidedCount: 0, totalCount: total, requestJSON: Data(marker.utf8), candidateIndex: 0)
    }

    // MARK: - Regions

    private static let regionA = USStateBounds(id: "test-a", name: "Region A",
                                               minLat: -1, minLon: -1, maxLat: -0.1, maxLon: -0.1)
    private static let regionB = USStateBounds(id: "test-b", name: "Region B",
                                               minLat: 0.5, minLon: 0.5, maxLat: 1, maxLon: 1)
    private static let inA = CLLocationCoordinate2D(latitude: -0.5, longitude: -0.5)
    private static let alsoInA = CLLocationCoordinate2D(latitude: -0.25, longitude: -0.25)
    private static let inB = CLLocationCoordinate2D(latitude: 0.75, longitude: 0.75)
    private static let nowhere = CLLocationCoordinate2D(latitude: 5, longitude: 5)

    private static func testRegion(_ coordinate: CLLocationCoordinate2D) -> USStateBounds? {
        [regionA, regionB].first { $0.contains(coordinate) }
    }

    // MARK: - Stubs

    /// Records every call and answers it with `reply`, or holds the calls
    /// listed in `hold` until the test releases them.
    @MainActor private final class Stub<Input, Output> {
        private(set) var inputs: [Input] = []
        var hold: Set<Int> = []
        var reply: (Input) throws -> Output
        private var held: [Int: CheckedContinuation<Output, Error>] = [:]

        init(_ reply: @escaping (Input) throws -> Output) { self.reply = reply }

        func call(_ input: Input) async throws -> Output {
            let index = inputs.count
            inputs.append(input)
            if hold.contains(index) {
                return try await withCheckedThrowingContinuation { held[index] = $0 }
            }
            return try reply(input)
        }

        func waitUntilHeld(_ index: Int) async {
            for _ in 0..<1000 where held[index] == nil { await Task.yield() }
            XCTAssertNotNil(held[index], "call \(index) should be held")
        }

        func release(_ index: Int, returning value: sending Output) {
            held.removeValue(forKey: index)?.resume(returning: value)
        }

        func release(_ index: Int, throwing error: Error) {
            held.removeValue(forKey: index)?.resume(throwing: error)
        }
    }

    private struct RouteCall {
        let cameraIDs: Set<Int64>
        let level: AvoidanceLevel
        let pass: TripPlanner.PlanPass
    }

    private struct FetchFailed: Error {}

    private final class FakeCompletion: MKLocalSearchCompletion {
        override var title: String { "Fake title" }
        override var subtitle: String { "Fake subtitle" }
    }

    @MainActor private final class Harness {
        let locationManager = LocationManager()
        let cameraStore = CameraStore()
        let fetches = Stub<BoundingBox, [SurveillanceCamera]> { _ in [] }
        let routes = Stub<RouteCall, RoutePlan> { _ in TripPlannerTests.routePlan(TripPlannerTests.straight) }
        let places = Stub<String, MKMapItem?> { _ in nil }
        let nearby = Stub<MKLocalSearch.Request, [MKMapItem]> { _ in [] }
        let planner: TripPlanner

        init(defaults: UserDefaults, location: CLLocationCoordinate2D? = TripPlannerTests.start) {
            let fix = location.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
            let proximityEngine = ProximityAlertEngine()
            let routingService = ValhallaRoutingService()
            let controller = NavigationSessionController(
                locationManager: locationManager,
                cameraStore: cameraStore,
                proximityEngine: proximityEngine,
                liveActivityManager: LiveActivityManager(activityRequestsEnabled: false),
                routingService: routingService
            )
            let fetches = fetches, routes = routes, places = places, nearby = nearby
            planner = TripPlanner(
                locationManager: locationManager,
                cameraStore: cameraStore,
                navigationController: controller,
                routingService: routingService,
                defaults: defaults,
                fetchCameras: { bounds in try await fetches.call(bounds) },
                planRoute: { _, _, cameras, level, pass in
                    try await routes.call(RouteCall(cameraIDs: Set(cameras.map(\.id)), level: level, pass: pass))
                },
                resolvePlace: { completion in try await places.call(completion.title) },
                searchNearby: { request in try await nearby.call(request) },
                currentLocation: { fix },
                regionContaining: TripPlannerTests.testRegion,
                installedRegionIDs: { [] }
            )
        }
    }

    private static func place(_ coordinate: CLLocationCoordinate2D, name: String = "Test place") -> MKMapItem {
        let item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
                             address: nil)
        item.name = name
        return item
    }

    private static func recent(_ name: String, _ coordinate: CLLocationCoordinate2D) -> RecentDestination {
        RecentDestination(name: name, subtitle: "", latitude: coordinate.latitude,
                          longitude: coordinate.longitude, lastUsed: Date())
    }

    // MARK: - Recents

    func testRecentsAreNewestFirstDedupedAndCapped() {
        RecentsStore.add(name: "One", subtitle: "", coordinate: Self.point(1000, 0), in: defaults)
        RecentsStore.add(name: "Two", subtitle: "s", coordinate: Self.point(2000, 0), in: defaults)
        XCTAssertEqual(RecentsStore.load(from: defaults).map(\.name), ["Two", "One"])

        // About 10 m from "One": replaces it and moves to the top.
        RecentsStore.add(name: "One again", subtitle: "", coordinate: Self.point(1010, 0), in: defaults)
        XCTAssertEqual(RecentsStore.load(from: defaults).map(\.name), ["One again", "Two"])

        for i in 0..<10 {
            RecentsStore.add(name: "P\(i)", subtitle: "", coordinate: Self.point(10_000 + Double(i) * 1000, 0), in: defaults)
        }
        let names = RecentsStore.load(from: defaults).map(\.name)
        XCTAssertEqual(names.count, RecentsStore.maxCount)
        XCTAssertEqual(names.first, "P9")

        RecentsStore.clear(in: defaults)
        XCTAssertTrue(RecentsStore.load(from: defaults).isEmpty)
    }

    @MainActor func testPlannerLoadsReloadsAndClearsRecents() {
        RecentsStore.add(name: "Saved", subtitle: "", coordinate: Self.point(1000, 0), in: defaults)
        let planner = Harness(defaults: defaults).planner
        XCTAssertEqual(planner.recents.map(\.name), ["Saved"])

        RecentsStore.add(name: "Later", subtitle: "", coordinate: Self.point(2000, 0), in: defaults)
        XCTAssertEqual(planner.recents.count, 1, "the list changes only when asked to reload")
        planner.reloadRecents()
        XCTAssertEqual(planner.recents.map(\.name), ["Later", "Saved"])

        planner.clearRecents()
        XCTAssertTrue(planner.recents.isEmpty)
        XCTAssertTrue(RecentsStore.load(from: defaults).isEmpty)
    }

    // MARK: - Avoidance level

    @MainActor func testAvoidanceLevelDefaultsToBalancedAndFollowsTheStoredValue() {
        let planner = Harness(defaults: defaults).planner
        XCTAssertEqual(planner.avoidanceLevel, .balanced, "no stored value means the slider's default")
        defaults.set(AvoidanceLevel.low.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        XCTAssertEqual(planner.avoidanceLevel, .low)
    }

    // MARK: - Error classification and wording

    func testMissingRegionsAreNamedOriginFirstWhateverTheEngineSaid() {
        func classify(_ error: Error, _ from: CLLocationCoordinate2D, _ to: CLLocationCoordinate2D,
                      installed: Set<String> = []) -> TripPlanningError {
            TripPlanner.classify(error, origin: from, destination: to,
                                 installedRegionIDs: installed, regionContaining: Self.testRegion)
        }
        XCTAssertEqual(classify(RoutingError.noRouteFound, Self.inA, Self.inB),
                       .regionsNotDownloaded([Self.regionA, Self.regionB]))
        XCTAssertEqual(classify(RoutingError.engineUnavailable, Self.inB, Self.inA),
                       .regionsNotDownloaded([Self.regionB, Self.regionA]))
        XCTAssertEqual(classify(RoutingError.engineUnavailable, Self.inA, Self.alsoInA),
                       .regionsNotDownloaded([Self.regionA]), "one region named once")
        XCTAssertEqual(classify(RoutingError.engineUnavailable, Self.inA, Self.inB, installed: ["test-a"]),
                       .regionsNotDownloaded([Self.regionB]))
    }

    func testEngineErrorsWhenNoRegionIsMissing() {
        func classify(_ error: Error, _ from: CLLocationCoordinate2D = TripPlannerTests.inA,
                      _ to: CLLocationCoordinate2D = TripPlannerTests.inB) -> TripPlanningError {
            TripPlanner.classify(error, origin: from, destination: to,
                                 installedRegionIDs: ["test-a", "test-b"], regionContaining: Self.testRegion)
        }
        XCTAssertEqual(classify(RoutingError.engineUnavailable), .noOfflineRegion)
        XCTAssertEqual(classify(RoutingError.engineUnavailable, Self.nowhere, Self.nowhere), .noOfflineRegion)
        XCTAssertEqual(classify(RoutingError.noRouteFound), .noRoute)
        XCTAssertEqual(classify(RoutingError.invalidResponse),
                       .routingFailed(reason: RoutingError.invalidResponse.localizedDescription))
    }

    /// Pins the text the route planner showed before planning moved out of
    /// the view.
    func testPhoneWordingMatchesThePlannerScreen() {
        XCTAssertEqual(TripPlanningError.regionsNotDownloaded([Self.regionA]).phoneMessage,
                       "This route needs Region A road data, which isn\u{2019}t downloaded yet. Download it, then try again.")
        XCTAssertEqual(TripPlanningError.regionsNotDownloaded([Self.regionA, Self.regionB]).phoneMessage,
                       "This route crosses state lines. Download Region A and Region B road data, then try again.")
        XCTAssertEqual(TripPlanningError.noOfflineRegion.phoneMessage,
                       "No offline map region is downloaded for this area. Download one in Settings \u{2192} Offline Routing.")
        XCTAssertEqual(TripPlanningError.locationUnavailable.phoneMessage,
                       "Couldn\u{2019}t get your location. Allow location access and try again.")
        XCTAssertEqual(TripPlanningError.invalidDestination.phoneMessage,
                       "Couldn't determine location for this place.")
        XCTAssertEqual(TripPlanningError.placeNotFound.phoneMessage, "Could not locate place.")
        XCTAssertEqual(TripPlanningError.placeLookupFailed(reason: "System text").phoneMessage, "System text")
        XCTAssertEqual(TripPlanningError.searchUnavailable.phoneMessage,
                       "Search is unavailable. Check your connection and try again.")
        XCTAssertEqual(TripPlanningError.noRoute.phoneMessage,
                       "Route failed: No camera-avoiding route could be found. Try a shorter distance or fewer cameras.")
        XCTAssertEqual(TripPlanningError.routingFailed(reason: "Boom").phoneMessage, "Route failed: Boom")

        XCTAssertTrue(TripPlanningError.regionsNotDownloaded([Self.regionA]).offersRegionDownload)
        XCTAssertTrue(TripPlanningError.noOfflineRegion.offersRegionDownload)
        XCTAssertFalse(TripPlanningError.noRoute.offersRegionDownload)
        XCTAssertFalse(TripPlanningError.locationUnavailable.offersRegionDownload)
        XCTAssertFalse(TripPlanningError.placeLookupFailed(reason: "x").offersRegionDownload)

        XCTAssertEqual(TripPlanner.Status.locating.phoneText, "Locating...")
        XCTAssertEqual(TripPlanner.Status.waitingForLocation.phoneText, "Getting your location...")
        XCTAssertEqual(TripPlanner.Status.fetchingCameras.phoneText, "Fetching cameras...")
        XCTAssertEqual(TripPlanner.Status.calculating.phoneText, "Calculating camera-avoidance route...")
        XCTAssertEqual(TripPlanner.Status.recheckingCameras.phoneText, "Rechecking cameras along the route...")
    }

    // MARK: - Boxes

    func testCorridorBoxReachesTheBufferAroundBothEnds() {
        let box = TripPlanner.corridorBounds(from: Self.start, to: Self.end, bufferKm: 3)
        for inside in [Self.start, Self.end, Self.point(-2900, 0), Self.point(3900, 0), Self.point(500, 2900), Self.point(500, -2900)] {
            XCTAssertTrue(box.contains(inside))
        }
        for outside in [Self.point(-3100, 0), Self.point(4100, 0), Self.point(500, 3100), Self.point(500, -3100)] {
            XCTAssertFalse(box.contains(outside))
        }
    }

    func testRouteBoxReachesTheBufferAroundEveryPoint() {
        let box = TripPlanner.boundsOfCoordinates(Self.detour, bufferKm: 1.5)
        for inside in Self.detour + [Self.point(500, 6400), Self.point(-1400, 0), Self.point(2400, 0), Self.point(500, -1400)] {
            XCTAssertTrue(box.contains(inside))
        }
        for outside in [Self.point(500, 6600), Self.point(-1600, 0), Self.point(2600, 0), Self.point(500, -1600)] {
            XCTAssertFalse(box.contains(outside))
        }
    }

    // MARK: - Planning

    @MainActor func testSuccessfulPlanPublishesRouteCamerasAndLevel() async {
        defaults.set(AvoidanceLevel.high.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute, Self.offRoute] }
        h.routes.reply = { _ in Self.routePlan(Self.straight, km: 1.2, seconds: 150, total: 2, marker: "winner") }

        let outcome = await h.planner.plan(to: Self.place(Self.end))

        XCTAssertEqual(outcome, .planned)
        XCTAssertEqual(h.fetches.inputs.count, 1, "the route stayed in the corridor, so no detour fetch")
        XCTAssertTrue(h.fetches.inputs[0].contains(Self.start) && h.fetches.inputs[0].contains(Self.end))
        XCTAssertEqual(h.routes.inputs.map(\.pass), [.initial])
        XCTAssertEqual(h.routes.inputs.first?.level, .high)
        XCTAssertEqual(h.routes.inputs.first?.cameraIDs, [Self.onRoute.id, Self.offRoute.id])

        let result = h.planner.result
        XCTAssertEqual(result?.coordinates.count, Self.straight.count)
        XCTAssertEqual(result?.distanceMeters, 1200)
        XCTAssertEqual(result?.timeSeconds, 150)
        XCTAssertEqual(result?.cameraCount, 1)
        XCTAssertEqual(result?.avoidanceInfo, "Avoided 1 of 2 nearby \u{00B7} 1 on route")
        XCTAssertEqual(h.planner.plan?.requestJSON, Data("winner".utf8))
        XCTAssertEqual(h.planner.exposedRouteCameras.map(\.id), [Self.onRoute.id])
        XCTAssertEqual(Set(h.planner.routeCameras.map(\.id)), [Self.onRoute.id, Self.offRoute.id])
        XCTAssertEqual(h.planner.lastRoutedLevel, AvoidanceLevel.high.rawValue)
        XCTAssertFalse(h.planner.isPlanning)
        XCTAssertNil(h.planner.status)
        XCTAssertNil(h.planner.error)
    }

    @MainActor func testFailedCameraFetchFallsBackToTheStoreInsideTheCorridor() async {
        let h = Harness(defaults: defaults)
        h.cameraStore.cameras = [Self.onRoute, Self.faraway]
        h.fetches.reply = { _ in throw FetchFailed() }

        let outcome = await h.planner.plan(to: Self.place(Self.end))

        XCTAssertEqual(outcome, .planned)
        XCTAssertEqual(h.routes.inputs.first?.cameraIDs, [Self.onRoute.id], "only the store's cameras inside the corridor")
        XCTAssertEqual(h.planner.routeCameras.map(\.id), [Self.onRoute.id])
    }

    @MainActor func testDetourRechecksWhenItFindsNewCameras() async {
        let h = Harness(defaults: defaults)
        var fetch = 0
        h.fetches.reply = { _ in
            fetch += 1
            return fetch == 1 ? [Self.onRoute] : [Self.onRoute, Self.onDetour]
        }
        h.routes.reply = { call in
            call.pass == .initial ? Self.routePlan(Self.detour, marker: "first") : Self.routePlan(Self.straight, marker: "recheck")
        }

        let outcome = await h.planner.plan(to: Self.place(Self.end))

        XCTAssertEqual(outcome, .planned)
        XCTAssertEqual(h.fetches.inputs.count, 2)
        XCTAssertTrue(h.fetches.inputs[1].contains(Self.point(500, 5000)), "the second fetch covers the detour")
        XCTAssertEqual(h.routes.inputs.map(\.pass), [.initial, .recheck])
        XCTAssertEqual(h.routes.inputs.last?.cameraIDs, [Self.onRoute.id, Self.onDetour.id])
        XCTAssertEqual(h.planner.plan?.requestJSON, Data("recheck".utf8))
        XCTAssertEqual(Set(h.planner.routeCameras.map(\.id)), [Self.onRoute.id, Self.onDetour.id])
    }

    @MainActor func testDetourWithNoNewCamerasKeepsTheFirstRoute() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute] }
        h.routes.reply = { _ in Self.routePlan(Self.detour, marker: "first") }

        let outcome = await h.planner.plan(to: Self.place(Self.end))

        XCTAssertEqual(outcome, .planned)
        XCTAssertEqual(h.fetches.inputs.count, 2, "the detour is still checked")
        XCTAssertEqual(h.routes.inputs.map(\.pass), [.initial], "nothing new, so no second plan")
        XCTAssertEqual(h.planner.plan?.requestJSON, Data("first".utf8))
    }

    @MainActor func testRoutingFailureIsClassified() async {
        let h = Harness(defaults: defaults)
        h.routes.reply = { _ in throw RoutingError.noRouteFound }

        let outcome = await h.planner.plan(to: Self.place(Self.end))

        XCTAssertEqual(outcome, .failed(.noRoute))
        XCTAssertEqual(h.planner.error, .noRoute)
        XCTAssertNil(h.planner.result)
        XCTAssertFalse(h.planner.isPlanning)
    }

    @MainActor func testInvalidDestinationFailsBeforeAnyPlanningStateChanges() async {
        let h = Harness(defaults: defaults)
        let outcome = await h.planner.plan(to: Self.place(kCLLocationCoordinate2DInvalid))
        XCTAssertEqual(outcome, .failed(.invalidDestination))
        XCTAssertEqual(h.planner.error, .invalidDestination)
        XCTAssertFalse(h.planner.isPlanning)
        XCTAssertTrue(h.fetches.inputs.isEmpty)
    }

    @MainActor func testReplanOnlyWhenTheLevelChanged() async {
        let h = Harness(defaults: defaults)
        let noDestination = await h.planner.replanIfAvoidanceChanged()
        XCTAssertNil(noDestination)

        _ = await h.planner.selectRecent(Self.recent("Here", Self.end))
        XCTAssertEqual(h.routes.inputs.map(\.level), [.balanced])

        let sameLevel = await h.planner.replanIfAvoidanceChanged()
        XCTAssertNil(sameLevel)
        XCTAssertEqual(h.routes.inputs.count, 1)

        defaults.set(AvoidanceLevel.max.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        let newLevel = await h.planner.replanIfAvoidanceChanged()
        XCTAssertEqual(newLevel, .planned)
        XCTAssertEqual(h.routes.inputs.map(\.level), [.balanced, .max])
        XCTAssertEqual(h.planner.lastRoutedLevel, AvoidanceLevel.max.rawValue)
    }

    // MARK: - Choosing a destination

    @MainActor func testSelectingACompletionRecordsItAndPlans() async {
        let h = Harness(defaults: defaults)
        h.places.reply = { _ in Self.place(Self.end, name: "Resolved") }

        let outcome = await h.planner.selectCompletion(FakeCompletion())

        XCTAssertEqual(outcome, .planned)
        XCTAssertEqual(h.places.inputs, ["Fake title"])
        XCTAssertEqual(h.planner.destination?.name, "Resolved")
        XCTAssertEqual(h.planner.recents.map(\.name), ["Resolved"])
        XCTAssertEqual(h.planner.recents.first?.subtitle, "Fake subtitle")
        XCTAssertNotNil(h.planner.result)
    }

    @MainActor func testACompletionThatResolvesToNothingKeepsTheDestination() async {
        let h = Harness(defaults: defaults)
        _ = await h.planner.selectRecent(Self.recent("Before", Self.end))

        let outcome = await h.planner.selectCompletion(FakeCompletion())

        XCTAssertEqual(outcome, .failed(.placeNotFound))
        XCTAssertEqual(h.planner.destination?.name, "Before")
        XCTAssertEqual(h.planner.recents.map(\.name), ["Before"])
        XCTAssertFalse(h.planner.isPlanning)
    }

    // MARK: - Stale results

    @MainActor func testASupersededLookupRecordsNothing() async {
        let h = Harness(defaults: defaults)
        h.places.hold = [0]
        h.fetches.hold = [0]
        let lookup = Task { await h.planner.selectCompletion(FakeCompletion()) }
        await h.places.waitUntilHeld(0)

        let newer = Task { await h.planner.selectRecent(Self.recent("Newer", Self.end)) }
        await h.fetches.waitUntilHeld(0)
        h.places.release(0, returning: Self.place(Self.point(2000, 0), name: "Stale"))
        let lookupOutcome = await lookup.value

        XCTAssertEqual(lookupOutcome, .superseded)
        XCTAssertEqual(h.planner.destination?.name, "Newer")
        XCTAssertEqual(h.planner.recents.map(\.name), ["Newer"], "the stale lookup adds no recent")
        XCTAssertEqual(h.fetches.inputs.count, 1, "the stale lookup plans nothing")

        h.fetches.release(0, returning: [])
        let newerOutcome = await newer.value
        XCTAssertEqual(newerOutcome, .planned)
    }

    @MainActor func testResetDuringTheLocationWaitMakesThePlanStale() async {
        let h = Harness(defaults: defaults, location: nil)
        defer { h.locationManager.stopTracking() }
        let plan = Task { await h.planner.plan(to: Self.place(Self.end)) }
        for _ in 0..<1000 where h.planner.status != .waitingForLocation { await Task.yield() }
        XCTAssertEqual(h.planner.status, .waitingForLocation)

        h.planner.reset()
        let outcome = await plan.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertNil(h.planner.error, "no location error after the user cleared")
        XCTAssertFalse(h.planner.isPlanning)
        XCTAssertNil(h.planner.status)
        XCTAssertTrue(h.fetches.inputs.isEmpty)
    }

    @MainActor func testResetDuringTheCameraFetchMakesThePlanStale() async {
        let h = Harness(defaults: defaults)
        h.fetches.hold = [0]
        let plan = Task { await h.planner.plan(to: Self.place(Self.end)) }
        await h.fetches.waitUntilHeld(0)

        h.planner.reset()
        h.fetches.release(0, returning: [Self.onRoute])
        let outcome = await plan.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertTrue(h.planner.routeCameras.isEmpty, "a stale plan must not publish its cameras")
        XCTAssertTrue(h.routes.inputs.isEmpty)
    }

    @MainActor func testResetDuringRoutingDropsTheRoute() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute] }
        h.routes.hold = [0]
        let plan = Task { await h.planner.plan(to: Self.place(Self.end)) }
        await h.routes.waitUntilHeld(0)

        h.planner.reset()
        h.routes.release(0, returning: Self.routePlan(Self.straight))
        let outcome = await plan.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertNil(h.planner.result)
        XCTAssertNil(h.planner.plan)
        XCTAssertTrue(h.planner.exposedRouteCameras.isEmpty)
        XCTAssertTrue(h.planner.routeCameras.isEmpty)
    }

    @MainActor func testResetDuringRoutingDropsAnEngineError() async {
        let h = Harness(defaults: defaults)
        h.routes.hold = [0]
        let plan = Task { await h.planner.plan(to: Self.place(Self.end)) }
        await h.routes.waitUntilHeld(0)

        h.planner.reset()
        h.routes.release(0, throwing: RoutingError.noRouteFound)
        let outcome = await plan.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertNil(h.planner.error)
    }

    @MainActor func testResetDuringTheDetourFetchSkipsTheRecheck() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute] }
        h.fetches.hold = [1]
        h.routes.reply = { _ in Self.routePlan(Self.detour) }
        let plan = Task { await h.planner.plan(to: Self.place(Self.end)) }
        await h.fetches.waitUntilHeld(1)

        h.planner.reset()
        h.fetches.release(1, returning: [Self.onDetour])
        let outcome = await plan.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(h.routes.inputs.count, 1, "no recheck for a stale plan")
        XCTAssertTrue(h.planner.routeCameras.isEmpty)
        XCTAssertNil(h.planner.result)
    }

    @MainActor func testResetDuringTheRecheckDropsItsRoute() async {
        let h = Harness(defaults: defaults)
        var fetch = 0
        h.fetches.reply = { _ in
            fetch += 1
            return fetch == 1 ? [Self.onRoute] : [Self.onDetour]
        }
        h.routes.reply = { _ in Self.routePlan(Self.detour) }
        h.routes.hold = [1]
        let plan = Task { await h.planner.plan(to: Self.place(Self.end)) }
        await h.routes.waitUntilHeld(1)
        XCTAssertEqual(h.planner.status, .recheckingCameras)

        h.planner.reset()
        h.routes.release(1, returning: Self.routePlan(Self.straight))
        let outcome = await plan.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertNil(h.planner.result)
        XCTAssertNil(h.planner.plan)
        XCTAssertTrue(h.planner.routeCameras.isEmpty)
    }

    @MainActor func testANewerPlanWinsOverAnOlderOne() async {
        let h = Harness(defaults: defaults)
        h.fetches.hold = [0, 1]
        let older = Task { await h.planner.plan(to: Self.place(Self.point(2000, 0), name: "Older")) }
        await h.fetches.waitUntilHeld(0)
        let newer = Task { await h.planner.plan(to: Self.place(Self.end, name: "Newer")) }
        await h.fetches.waitUntilHeld(1)

        h.fetches.release(0, returning: [Self.onRoute, Self.offRoute])
        let olderOutcome = await older.value
        XCTAssertEqual(olderOutcome, .superseded)
        XCTAssertTrue(h.planner.isPlanning, "the newer plan is still running")
        XCTAssertTrue(h.planner.routeCameras.isEmpty, "the older plan's cameras never land")

        h.fetches.release(1, returning: [Self.onRoute])
        let newerOutcome = await newer.value
        XCTAssertEqual(newerOutcome, .planned)
        XCTAssertEqual(h.routes.inputs.map(\.cameraIDs), [[Self.onRoute.id]], "only the newer plan reached the engine")
    }

    // MARK: - Guidance and reset

    @MainActor func testGuidanceDoesNotStartWhilePlanning() async {
        let h = Harness(defaults: defaults)
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        XCTAssertNotNil(h.planner.plan)

        // A lookup for a new destination keeps the old plan until it plans.
        h.places.hold = [0]
        let lookup = Task { await h.planner.selectCompletion(FakeCompletion()) }
        await h.places.waitUntilHeld(0)
        XCTAssertTrue(h.planner.isPlanning)
        XCTAssertNotNil(h.planner.plan)

        h.planner.startGuidance()
        XCTAssertFalse(h.planner.startAttempted, "no guidance on the plan being replaced")

        h.places.release(0, returning: nil)
        _ = await lookup.value
    }

    @MainActor func testResetClearsAPlannedTrip() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute, Self.offRoute] }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        XCTAssertNotNil(h.planner.destination)
        XCTAssertNotNil(h.planner.result)
        XCTAssertNotNil(h.planner.plan)
        XCTAssertFalse(h.planner.routeCameras.isEmpty)
        XCTAssertFalse(h.planner.exposedRouteCameras.isEmpty)

        h.planner.reset()

        XCTAssertNil(h.planner.destination)
        XCTAssertNil(h.planner.result)
        XCTAssertNil(h.planner.plan)
        XCTAssertTrue(h.planner.routeCameras.isEmpty)
        XCTAssertTrue(h.planner.exposedRouteCameras.isEmpty)
        XCTAssertEqual(h.planner.recents.map(\.name), ["Planned"], "recents survive a reset")
    }

    @MainActor func testResetClearsAFailedTrip() async {
        let h = Harness(defaults: defaults)
        h.routes.reply = { _ in throw RoutingError.noRouteFound }
        _ = await h.planner.selectRecent(Self.recent("Unroutable", Self.end))
        XCTAssertEqual(h.planner.error, .noRoute)
        XCTAssertNotNil(h.planner.destination)

        h.planner.reset()

        XCTAssertNil(h.planner.error)
        XCTAssertNil(h.planner.destination)
        let retried = await h.planner.retry()
        XCTAssertNil(retried, "nothing left to retry")
    }

    // MARK: - Route choices

    /// The planner's pick along the corridor, with two runners-up: a detour
    /// outside the corridor box that saves time, and a slower copy of the
    /// pick that offers nothing.
    private static func planWithAlternatives() -> RoutePlan {
        var plan = routePlan(straight, km: 1, seconds: 200, total: 2, marker: "winner")
        plan.candidates = [
            routePlan(detour, km: 10, seconds: 100, total: 2, marker: "detour"),
            routePlan(straight, km: 1, seconds: 190, total: 2, marker: "copy"),
        ]
        return plan
    }

    @MainActor func testRouteChoicesNeedAFinishedPlan() async {
        let h = Harness(defaults: defaults)
        guard case .unavailable = await h.planner.routeChoices() else { return XCTFail("no plan yet") }
    }

    @MainActor func testRouteChoicesFetchAlongAlternativesAndKeepOnlyRealChoices() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { box in box.contains(Self.point(500, 5000)) ? [Self.onRoute, Self.onDetour] : [Self.onRoute] }
        h.routes.reply = { _ in Self.planWithAlternatives() }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        XCTAssertEqual(h.fetches.inputs.count, 1, "the pick stayed in the corridor")

        guard case let .choices(choices) = await h.planner.routeChoices() else { return XCTFail("expected choices") }

        XCTAssertEqual(h.fetches.inputs.count, 2, "one fetch for the detour, none for the copy inside the corridor")
        XCTAssertTrue(h.fetches.inputs[1].contains(Self.point(500, 5000)))
        XCTAssertEqual(choices.map { String(decoding: $0.plan.requestJSON, as: UTF8.self) }, ["winner", "detour"])
        XCTAssertEqual(choices.map(\.id), [0, 1])
        XCTAssertEqual(choices[0].exposedCameras.map(\.id), [Self.onRoute.id])
        XCTAssertEqual(Set(choices[1].cameras.map(\.id)), [Self.onRoute.id, Self.onDetour.id],
                       "the detour's cameras count for every choice")
        XCTAssertEqual(choices[1].exposedCameras.map(\.id),
                       TripPlanner.camerasAlong(Self.detour, cameras: choices[1].cameras).map(\.id))
        XCTAssertEqual(choices[1].distanceMeters, 10_000)
        XCTAssertEqual(choices[1].corridorCameraCount, 2)
        // Asking changes nothing the phone shows.
        XCTAssertEqual(h.planner.plan?.requestJSON, Data("winner".utf8))
        XCTAssertEqual(h.planner.routeCameras.map(\.id), [Self.onRoute.id])
    }

    @MainActor func testAResetDuringTheChoicesFetchSupersedesThem() async {
        let h = Harness(defaults: defaults)
        h.routes.reply = { _ in Self.planWithAlternatives() }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        h.fetches.hold = [1]
        let choices = Task { await h.planner.routeChoices() }
        await h.fetches.waitUntilHeld(1)
        h.planner.reset()
        h.fetches.release(1, returning: [Self.onDetour])
        guard case .superseded = await choices.value else { return XCTFail("expected superseded") }
        XCTAssertTrue(h.planner.routeCameras.isEmpty)
    }

    @MainActor func testChoosingAnAlternativeMakesItThePreviewedRoute() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute] }
        h.routes.reply = { _ in Self.planWithAlternatives() }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        guard case let .choices(choices) = await h.planner.routeChoices(), choices.count == 2 else {
            return XCTFail("expected two choices")
        }

        XCTAssertTrue(h.planner.choose(choices[1]))

        XCTAssertEqual(h.planner.plan?.requestJSON, Data("detour".utf8))
        XCTAssertEqual(h.planner.result?.timeSeconds, 100)
        XCTAssertEqual(h.planner.result?.distanceMeters, 10_000)
        XCTAssertEqual(h.planner.result?.coordinates.count, Self.detour.count)
        XCTAssertEqual(h.planner.exposedRouteCameras.map(\.id), choices[1].exposedCameras.map(\.id))
        XCTAssertEqual(h.planner.result?.cameraCount, choices[1].exposedCameras.count)
        XCTAssertEqual(h.planner.result?.avoidanceInfo, TripPlanner.exposureSummary(choices[1].exposedCameras.count),
                       "no corridor total to compare an alternative with")

        XCTAssertTrue(h.planner.choose(choices[0]))
        XCTAssertEqual(h.planner.result?.avoidanceInfo,
                       TripPlanner.avoidanceSummary(totalCount: 2, exposedCount: choices[0].exposedCameras.count),
                       "the pick keeps the phone's summary")
    }

    @MainActor func testAStaleChoiceCannotBeChosenOrStarted() async {
        let h = Harness(defaults: defaults)
        h.routes.reply = { _ in Self.planWithAlternatives() }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        guard case let .choices(old) = await h.planner.routeChoices(), let stale = old.last else {
            return XCTFail("expected choices")
        }
        h.routes.reply = { _ in Self.routePlan(Self.straight, marker: "newer") }
        _ = await h.planner.selectRecent(Self.recent("Elsewhere", Self.end))

        XCTAssertFalse(h.planner.choose(stale))
        XCTAssertFalse(h.planner.startGuidance(with: stale))
        XCTAssertFalse(h.planner.startAttempted)
        XCTAssertEqual(h.planner.plan?.requestJSON, Data("newer".utf8))
    }

    // MARK: - Nearby categories

    @MainActor func testNearbySearchAsksAroundTheFixAndSortsNearestFirst() async {
        let h = Harness(defaults: defaults)
        h.nearby.reply = { _ in [Self.place(Self.point(3000, 0), name: "Far"), Self.place(Self.point(200, 0), name: "Near"),
                                 Self.place(Self.point(900, 0), name: "Middle")] }

        guard case let .places(places) = await h.planner.searchNearby(.gas, limit: 2) else { return XCTFail("expected places") }

        XCTAssertEqual(places.map(\.name), ["Near", "Middle"])
        XCTAssertEqual(places[0].distanceMeters, 200, accuracy: 2)
        XCTAssertEqual(h.nearby.inputs.count, 1)
        XCTAssertEqual(h.nearby.inputs[0].naturalLanguageQuery, PlaceCategory.gas.query)
        XCTAssertEqual(h.nearby.inputs[0].region.center.latitude, Self.start.latitude, accuracy: 1e-9)
        XCTAssertEqual(h.nearby.inputs[0].region.center.longitude, Self.start.longitude, accuracy: 1e-9)
    }

    @MainActor func testNearbySearchFailuresAreConditions() async {
        let noFix = Harness(defaults: defaults, location: nil)
        guard case .failed(.locationUnavailable) = await noFix.planner.searchNearby(.food) else { return XCTFail("no fix") }
        XCTAssertTrue(noFix.nearby.inputs.isEmpty, "nothing is sent without a fix")

        let h = Harness(defaults: defaults)
        h.nearby.reply = { _ in throw FetchFailed() }
        guard case .failed(.searchUnavailable) = await h.planner.searchNearby(.food) else { return XCTFail("offline") }
    }

    @MainActor func testSelectingANearbyPlaceRecordsItAndPlans() async {
        let h = Harness(defaults: defaults)
        h.nearby.reply = { _ in [Self.place(Self.end, name: "Fuel")] }
        guard case let .places(places) = await h.planner.searchNearby(.gas), let fuel = places.first else {
            return XCTFail("expected a place")
        }

        let outcome = await h.planner.selectPlace(fuel)

        XCTAssertEqual(outcome, .planned)
        XCTAssertEqual(h.planner.destination?.name, "Fuel")
        XCTAssertEqual(h.planner.recents.map(\.name), ["Fuel"])
        XCTAssertNotNil(h.planner.result)
    }

    // MARK: - Avoidance from the car

    @MainActor func testSettingTheAvoidanceLevelStoresItForThePhoneAndReplans() async {
        let h = Harness(defaults: defaults)
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        XCTAssertEqual(h.routes.inputs.map(\.level), [.balanced])

        let same = await h.planner.setAvoidanceLevel(.balanced)
        XCTAssertNil(same, "the route already uses that level")
        XCTAssertEqual(h.routes.inputs.count, 1)

        let changed = await h.planner.setAvoidanceLevel(.high)
        XCTAssertEqual(changed, .planned)
        XCTAssertEqual(h.routes.inputs.map(\.level), [.balanced, .high])
        XCTAssertEqual(defaults.object(forKey: RoutePlanOptions.avoidanceLevelKey) as? Int, AvoidanceLevel.high.rawValue,
                       "stored where the phone's slider reads it")
        XCTAssertEqual(RoutePlanOptions.storedAvoidanceLevel(defaults), .high, "guidance reroutes at the same level")
    }

    @MainActor func testSettingTheAvoidanceLevelWithNoDestinationOnlyStoresIt() async {
        let h = Harness(defaults: defaults)
        let outcome = await h.planner.setAvoidanceLevel(.low)
        XCTAssertNil(outcome)
        XCTAssertTrue(h.routes.inputs.isEmpty)
        XCTAssertEqual(h.planner.avoidanceLevel, .low)
    }

    // MARK: - Route choices on the driver's counts

    private static func speedCamera(_ id: Int64, east: Double, north: Double) -> SurveillanceCamera {
        let p = point(east, north)
        return SurveillanceCamera(osmID: id, latitude: p.latitude, longitude: p.longitude,
                                  tags: ["surveillance:type": "speed_camera", "direction": "270"])
    }

    /// 300 m north of `straight`, parallel to it.
    private static let parallel = [point(0, 0), point(0, 300), point(500, 300), point(1000, 300), point(1000, 0)]

    /// The choices are picked on the counts the car shows: after the user's
    /// camera filter, as the phone's Cameras stat counts.
    @MainActor func testChoicesArePickedOnFilteredCounts() async {
        let speedA = Self.speedCamera(10, east: 400, north: 305)
        let speedB = Self.speedCamera(11, east: 600, north: 305)
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.onRoute, speedA, speedB] }
        h.routes.reply = { _ in
            var plan = Self.routePlan(Self.straight, km: 1, seconds: 200, total: 3, marker: "winner")
            plan.candidates = [Self.routePlan(Self.parallel, km: 1.6, seconds: 260, total: 3, marker: "parallel")]
            return plan
        }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))

        // Every type counted: the parallel road is slower and sees two
        // speed cameras against the pick's one ALPR. No choice.
        guard case let .choices(all) = await h.planner.routeChoices() else { return XCTFail("expected choices") }
        XCTAssertEqual(all.map(\.id), [0])
        let parallelSees = TripPlanner.camerasAlong(Self.parallel, cameras: [Self.onRoute, speedA, speedB]).count
        XCTAssertGreaterThan(parallelSees, 1, "the fixture's speed cameras can see the parallel road")

        // Speed cameras hidden: it sees none the driver counts, one fewer.
        defaults.set(false, forKey: CameraTypeFilter.speedKey)
        guard case let .choices(filtered) = await h.planner.routeChoices() else { return XCTFail("expected choices") }
        XCTAssertEqual(filtered.map { String(decoding: $0.plan.requestJSON, as: UTF8.self) }, ["winner", "parallel"])
        XCTAssertEqual(filtered.map(\.cameraCount), [1, 0])
        XCTAssertEqual(filtered[1].exposedCameras.count, parallelSees, "every type is kept for guidance and the phone")
    }

    /// The recheck's route can leave every box fetched for the plan; its
    /// uncovered stretch is fetched before it is counted.
    @MainActor func testThePicksStretchOutsideTheFetchedBoxesIsFetched() async {
        let south = [Self.point(0, 0), Self.point(500, -5000), Self.point(1000, 0)]
        let h = Harness(defaults: defaults)
        var fetch = 0
        h.fetches.reply = { _ in
            fetch += 1
            return fetch == 2 ? [Self.onDetour] : []
        }
        h.routes.reply = { call in
            call.pass == .initial ? Self.routePlan(Self.detour, marker: "first") : Self.routePlan(south, marker: "recheck")
        }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))
        XCTAssertEqual(h.planner.plan?.requestJSON, Data("recheck".utf8))
        XCTAssertEqual(h.fetches.inputs.count, 2)

        guard case let .choices(choices) = await h.planner.routeChoices() else { return XCTFail("expected choices") }

        XCTAssertEqual(h.fetches.inputs.count, 3)
        XCTAssertTrue(h.fetches.inputs[2].contains(Self.point(500, -5000)), "the pick's southern stretch")
        XCTAssertEqual(choices.count, 1)
    }

    // MARK: - Counting what the route drives past

    /// At an intersection, on the corner, looking down the cross street:
    /// the route crosses its view 8 m away.
    private static let crossStreet = camera(20, east: 500, north: 8, direction: "180")
    /// The same corner, looking away from the route.
    private static let facingAway = camera(21, east: 500, north: 8, direction: "0")
    /// No direction tag, 20 m off the route.
    private static let undirected = SurveillanceCamera(osmID: 22, latitude: point(500, 20).latitude,
                                                       longitude: point(500, 20).longitude,
                                                       tags: ["surveillance:type": "ALPR"])

    /// A route that drives through a camera's view at an intersection counts
    /// it, as the map draws it there, even though the camera watches the
    /// cross street. Only a camera facing away from the route doesn't.
    func testARouteCountsTheCamerasWhoseViewItCrosses() {
        let counted = Set(TripPlanner.camerasAlong(Self.straight, cameras: [Self.crossStreet, Self.facingAway,
                                                                           Self.undirected, Self.offRoute]).map(\.id))
        XCTAssertEqual(counted, [Self.crossStreet.id, Self.undirected.id])
        XCTAssertEqual(TripPlanner.camerasAlong(Self.straight, cameras: [Self.onRoute]).map(\.id), [Self.onRoute.id],
                       "a camera watching the route's own road still counts")
    }

    /// The owner's report, in synthetic form: the planner's pick detours
    /// around a camera; the faster alternative drives straight through its
    /// view at an intersection. The alternative must not read "No cameras".
    @MainActor func testAFasterAlternativeThroughACamerasViewIsNotCountedAsClear() async {
        let h = Harness(defaults: defaults)
        h.fetches.reply = { _ in [Self.crossStreet] }
        let around = [Self.point(0, 0), Self.point(0, 1500), Self.point(1000, 1500), Self.point(1000, 0)]
        h.routes.reply = { _ in
            var plan = Self.routePlan(around, km: 4, seconds: 1620, total: 1, marker: "around")
            plan.candidates = [Self.routePlan(Self.straight, km: 1, seconds: 1140, total: 1, marker: "through")]
            return plan
        }
        _ = await h.planner.selectRecent(Self.recent("Planned", Self.end))

        guard case let .choices(choices) = await h.planner.routeChoices() else { return XCTFail("expected choices") }

        XCTAssertEqual(choices.map { String(decoding: $0.plan.requestJSON, as: UTF8.self) }, ["around", "through"])
        XCTAssertEqual(choices.map(\.cameraCount), [0, 1])
    }
}
