import CarPlay
import CoreLocation
import XCTest
@testable import YoureFlocked

/// Drives one fix a second at 30 m/s along a straight synthetic road on the
/// equator, east from null island, and records the distance to a camera at
/// which each warning stage first fires: detection (`activeAlert`), the car's
/// warning on screen, and the Live Activity's camera fields. The default
/// 200 m alert radius means every stage should fire on the first fix inside
/// 200 m, between 200 m and 170 m. Geometry is synthetic, not a place.
@MainActor
final class CameraWarningTimelineTests: XCTestCase {

    private static let radius = 200.0
    private static let step = 30.0

    private var suiteName = ""
    private var defaults = UserDefaults.standard
    private let cdnDir = TestDirectories.fresh()
    private let overpassDir = TestDirectories.fresh()

    override func setUp() {
        super.setUp()
        suiteName = "CameraWarningTimelineTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.set(false, forKey: ProximityMonitor.enableHapticsKey)
        StubURLProtocol.recorder.reset()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        StubURLProtocol.recorder.reset()
        try? FileManager.default.removeItem(at: cdnDir)
        try? FileManager.default.removeItem(at: overpassDir)
        super.tearDown()
    }

    // MARK: - Harness

    private final class Notifier: ProximityNotifying {
        var alertsEnabled: Bool { true }
        func sendProximityAlert(for camera: SurveillanceCamera, distance: Double) {}
    }

    private final class Template: CarPlayNavigationAlertPresenting {
        var currentNavigationAlert: CPNavigationAlert?
        func present(_ alert: CPNavigationAlert) {
            guard currentNavigationAlert == nil else { return }
            currentNavigationAlert = alert
        }
        func dismissCurrent(completion: @escaping @MainActor () -> Void) {
            currentNavigationAlert = nil
            completion()
        }
    }

    /// Metres east and north of null island.
    private static func point(_ east: Double, _ north: Double = 0) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: north / 111_320, longitude: east / 111_320)
    }

    private static func camera(_ id: Int64, east: Double, north: Double = 0) -> SurveillanceCamera {
        let p = point(east, north)
        return SurveillanceCamera(osmID: id, latitude: p.latitude, longitude: p.longitude,
                                  tags: ["surveillance:type": "ALPR", "manufacturer": "Flock Safety"])
    }

    private static func fix(_ east: Double) -> CLLocation {
        CLLocation(coordinate: point(east), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1,
                   course: 90, speed: 30, timestamp: Date())
    }

    /// The distance from the vehicle to the watched camera when each stage
    /// first showed it; nil if it never did.
    struct Timeline {
        var detected: Double?
        var carAlert: Double?
        var liveActivity: Double?
    }

    private struct Rig {
        let manager: LocationManager
        let store: CameraStore
        let engine: ProximityAlertEngine
        let monitor: ProximityMonitor
        let live: LiveActivityManager
        let alerts: CarPlayNavigationAlerts
        let carAlerts: CarPlayCameraAlerts
    }

    private func makeRig(store: CameraStore) -> Rig {
        let manager = LocationManager()
        manager.alertRadius = Self.radius
        let engine = ProximityAlertEngine()
        let live = LiveActivityManager(activityRequestsEnabled: false)
        let notifier = Notifier()
        let monitor = ProximityMonitor(locationManager: manager, cameraStore: store, notificationManager: notifier,
                                       liveActivityManager: live, proximityEngine: engine, defaults: defaults)
        let alerts = CarPlayNavigationAlerts(presenter: Template())
        let carAlerts = CarPlayCameraAlerts(engine: engine, notifications: notifier,
                                            authorization: { .authorizedAlways }, alerts: alerts)
        carAlerts.start()
        return Rig(manager: manager, store: store, engine: engine, monitor: monitor, live: live,
                   alerts: alerts, carAlerts: carAlerts)
    }

    /// Lets the main-actor hops after a fix run: the car warning's
    /// observation, the Live Activity update and any camera fetch the fix
    /// started, which here completes before the next fix (the best case).
    private func settle(_ store: CameraStore) async throws {
        for _ in 0..<5 { await Task.yield() }
        let deadline = Date().addingTimeInterval(10)
        while store.isLoading {
            guard Date() < deadline else { return XCTFail("camera fetch never finished") }
            try await Task.sleep(for: .milliseconds(1))
        }
        for _ in 0..<5 { await Task.yield() }
    }

    private func drive(_ rig: Rig, from start: Double, to end: Double, watching target: SurveillanceCamera,
                       onFix: ((Double) -> Void)? = nil) async throws -> Timeline {
        var timeline = Timeline()
        let cameraLocation = CLLocation(latitude: target.latitude, longitude: target.longitude)
        var east = start
        while east <= end {
            let location = Self.fix(east)
            rig.manager.ingest(location)
            try await settle(rig.store)
            let distance = location.distance(from: cameraLocation)
            if timeline.detected == nil, rig.engine.activeAlert?.cameraID == target.osmID {
                timeline.detected = distance
            }
            if timeline.carAlert == nil, rig.alerts.wantedCameraID == target.osmID, rig.alerts.showingKind == .camera {
                timeline.carAlert = distance
            }
            if timeline.liveActivity == nil, rig.live.cameraFields.nearbyCameraCount > 0,
               abs(rig.live.cameraFields.nearestCameraDistance - distance) < 1 {
                timeline.liveActivity = distance
            }
            onFix?(east)
            east += Self.step
        }
        return timeline
    }

    private func assertOnTime(_ value: Double?, _ stage: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let value else { return XCTFail("\(stage) never fired", file: file, line: line) }
        XCTAssertLessThanOrEqual(value, Self.radius, stage, file: file, line: line)
        XCTAssertGreaterThan(value, Self.radius - Self.step, "\(stage) fired late, at \(Int(value)) m", file: file, line: line)
    }

    private func loadedStore(_ cameras: [SurveillanceCamera]) -> CameraStore {
        let store = CameraStore()
        store.cameras = cameras
        store.lastFetchBounds = GridCell(lat: 0, lon: 0).bounds
        return store
    }

    // MARK: - Loaded camera

    /// The baseline: a camera already in memory is detected, put on the car's
    /// screen and on the Live Activity on the first fix inside the radius.
    func testALoadedCameraIsWarnedAboutOnTheFirstFixInsideTheRadius() async throws {
        let target = Self.camera(1, east: 1_000)
        let rig = makeRig(store: loadedStore([target]))
        let timeline = try await drive(rig, from: 500, to: 1_000, watching: target)
        assertOnTime(timeline.detected, "detection")
        assertOnTime(timeline.carAlert, "car warning")
        assertOnTime(timeline.liveActivity, "Live Activity")
        withExtendedLifetime(rig) {}
    }

    // MARK: - A camera already warned about

    /// A camera just passed is behind the car and still the nearest. The next
    /// camera on the road must be warned about when it enters the radius, not
    /// when it becomes nearer than the one behind (at the midpoint, 150 m).
    func testACameraBehindDoesNotHoldBackTheNextOneAhead() async throws {
        let passed = Self.camera(1, east: 0, north: 10)
        let next = Self.camera(2, east: 300, north: 10)
        let rig = makeRig(store: loadedStore([passed, next]))
        var flippedBack = false
        var sawNext = false
        let timeline = try await drive(rig, from: -400, to: 400, watching: next) { _ in
            if rig.engine.activeAlert?.cameraID == next.osmID { sawNext = true }
            if sawNext, rig.engine.activeAlert?.cameraID == passed.osmID { flippedBack = true }
        }
        assertOnTime(timeline.detected, "detection")
        assertOnTime(timeline.carAlert, "car warning")
        XCTAssertFalse(flippedBack, "the warning must not go back to the camera already passed")
        withExtendedLifetime(rig) {}
    }

    /// A side-street camera beside the road is warned about first. A camera
    /// on the road ahead must still get its own warning at the radius.
    func testACameraBesideTheRoadDoesNotHoldBackTheNextOneAhead() async throws {
        let beside = Self.camera(1, east: 100, north: 120)
        let ahead = Self.camera(2, east: 300)
        let rig = makeRig(store: loadedStore([beside, ahead]))
        let timeline = try await drive(rig, from: -400, to: 300, watching: ahead)
        assertOnTime(timeline.detected, "detection")
        assertOnTime(timeline.carAlert, "car warning")
        withExtendedLifetime(rig) {}
    }

    /// With nothing new ahead, the warning stays on the camera it is on while
    /// that camera is in range, and a parked car near two cameras keeps one.
    func testWithNothingNewAheadTheWarningStaysPut() async throws {
        let first = Self.camera(1, east: 0, north: 50)
        let second = Self.camera(2, east: 40, north: -60)
        let rig = makeRig(store: loadedStore([first, second]))
        var seen: [Int64] = []
        for _ in 0..<5 {
            let parked = CLLocation(coordinate: Self.point(-10), altitude: 0, horizontalAccuracy: 5,
                                    verticalAccuracy: -1, course: -1, speed: 0, timestamp: Date())
            rig.manager.ingest(parked)
            try await settle(rig.store)
            if let id = rig.engine.activeAlert?.cameraID, seen.last != id { seen.append(id) }
        }
        XCTAssertEqual(seen, [1])
        withExtendedLifetime(rig) {}
    }

    // MARK: - A camera in a cell not loaded yet

    /// Serves one ALPR 100 m east of the 0° meridian, in cell (0, 0), from the
    /// stubbed DeFlock CDN, and nothing in cell (0, -1).
    private func cellBoundaryStore() -> (CameraStore, SurveillanceCamera) {
        let target = Self.camera(77, east: 100)
        let index = Data("""
        {"expiration_utc": 4102444800,
         "tile_url": "https://cdn.deflock.me/regions/{lat}/{lon}.json?v=1",
         "tile_size_degrees": 20,
         "regions": ["0/-20", "0/0"]}
        """.utf8)
        let tile = Data("""
        [{"id": 77, "lat": \(target.latitude), "lon": \(target.longitude),
          "tags": {"surveillance:type": "ALPR", "manufacturer": "Flock Safety"}}]
        """.utf8)
        StubURLProtocol.recorder.reset { request in
            if request.host.contains("overpass") { return (200, StubURLProtocol.emptyOverpass) }
            if request.url.path.hasSuffix("index.json") { return (200, index) }
            if request.url.path.hasSuffix("/0/0.json") { return (200, tile) }
            if request.url.path.hasSuffix("/0/-20.json") { return (200, Data("[]".utf8)) }
            return (404, Data())
        }
        let store = CameraStore(
            overpassService: OverpassService(session: StubURLProtocol.session(), cacheDirectory: overpassDir),
            cdnService: DeFlockCDNService(session: StubURLProtocol.session(), cacheDirectory: cdnDir),
            speedCameraFile: nil
        )
        store.fetchRadiusKm = 5
        store.fetchFloor = 0
        return (store, target)
    }

    /// The camera is in the next cell, 100 m past its edge. Even with every
    /// fetch finishing before the next fix, it can only be warned about at
    /// the radius if its cell is loaded before the car reaches the edge.
    func testACameraJustInsideTheNextCellIsWarnedAboutAtTheRadius() async throws {
        let (store, target) = cellBoundaryStore()
        let rig = makeRig(store: store)
        let timeline = try await drive(rig, from: -3_000, to: 100, watching: target)
        assertOnTime(timeline.detected, "detection")
        assertOnTime(timeline.carAlert, "car warning")
        assertOnTime(timeline.liveActivity, "Live Activity")
        withExtendedLifetime(rig) {}
    }

    /// The next cell is loaded once the car is within the fetch radius of its
    /// edge, and not before: whole cells, nothing derived from the fix.
    func testTheNextCellIsAskedForWithinTheFetchRadiusOfItsEdge() async throws {
        let (store, target) = cellBoundaryStore()
        let rig = makeRig(store: store)
        var firstAskedAt: Double?
        _ = try await drive(rig, from: -8_000, to: -2_000, watching: target) { east in
            if firstAskedAt == nil, store.cellsNeedingFetch([GridCell(lat: 0, lon: 0)]).isEmpty {
                firstAskedAt = east
            }
        }
        let asked = try XCTUnwrap(firstAskedAt, "the next cell was never loaded")
        XCTAssertGreaterThanOrEqual(asked, -5_000 - Self.step)
        XCTAssertLessThanOrEqual(asked, -4_000)
        let wholeTile = try NSRegularExpression(pattern: #"^/regions/(index|-?\d+/-?\d+)\.json$"#)
        for request in StubURLProtocol.recorder.cdn {
            let path = request.url.path
            XCTAssertNotNil(wholeTile.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
                            "\(path) names something other than a whole tile")
        }
        withExtendedLifetime(rig) {}
    }
}
