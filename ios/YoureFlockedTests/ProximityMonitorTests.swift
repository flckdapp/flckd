import CoreLocation
import XCTest
@testable import YoureFlocked

/// Proves camera detection runs from `LocationManager` fixes with no view
/// alive, once per fix. Geometry is synthetic, in metres east of null island.
final class ProximityMonitorTests: XCTestCase {

    private var suiteName = ""
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        suiteName = "ProximityMonitorTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.set(false, forKey: ProximityMonitor.enableHapticsKey)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// `handleLocationUpdate` reads `alertsEnabled` once per call, so the read
    /// count is the number of detection passes.
    private final class Spy: ProximityNotifying {
        private(set) var passes = 0
        private(set) var sent: [Int64] = []
        var alertsEnabled: Bool { passes += 1; return true }
        func sendProximityAlert(for camera: SurveillanceCamera, distance: Double) { sent.append(camera.osmID) }
    }

    private func point(_ east: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: 0, longitude: east / 111_320)
    }

    private func fix(_ east: Double) -> CLLocation {
        CLLocation(coordinate: point(east), altitude: 0, horizontalAccuracy: 5,
                   verticalAccuracy: -1, course: 90, speed: 20, timestamp: Date())
    }

    @MainActor
    private func setUpMonitor(cameraEast: Double = 40, cameraDirection: String? = nil)
        -> (LocationManager, ProximityAlertEngine, Spy, ProximityMonitor) {
        let manager = LocationManager()
        manager.alertRadius = 100
        let store = CameraStore()
        var tags = ["surveillance:type": "ALPR"]
        if let cameraDirection { tags["direction"] = cameraDirection }
        let p = point(cameraEast)
        store.cameras = [SurveillanceCamera(osmID: 1, latitude: p.latitude, longitude: p.longitude, tags: tags)]
        store.lastFetchBounds = BoundingBox(south: -0.01, west: -0.01, north: 0.01, east: 0.01)
        let engine = ProximityAlertEngine()
        let spy = Spy()
        let monitor = ProximityMonitor(locationManager: manager, cameraStore: store, notificationManager: spy,
                                       liveActivityManager: nil, proximityEngine: engine, defaults: defaults)
        return (manager, engine, spy, monitor)
    }

    @MainActor
    func testRealFixRunsDetectionOnceWithNoView() {
        let (manager, engine, spy, monitor) = setUpMonitor()
        manager.ingest(fix(0))
        XCTAssertEqual(spy.passes, 1)
        XCTAssertEqual(engine.activeAlert?.cameraID, 1)
        XCTAssertEqual(spy.sent, [1])
        manager.ingest(fix(5))
        XCTAssertEqual(spy.passes, 2)
        XCTAssertEqual(spy.sent, [1], "same camera, no second notification")
        withExtendedLifetime(monitor) {}
    }

    @MainActor
    func testAlertModeIsReadFromSettingsAtCallTime() {
        let (manager, engine, spy, monitor) = setUpMonitor(cameraDirection: "90")
        defaults.set(AlertMode.inFieldOfView.rawValue, forKey: ProximityMonitor.alertModeKey)
        manager.ingest(fix(0))
        XCTAssertNil(engine.activeAlert, "camera faces away, so field-of-view mode stays quiet")
        defaults.set(AlertMode.nearCamera.rawValue, forKey: ProximityMonitor.alertModeKey)
        manager.ingest(fix(1))
        XCTAssertEqual(engine.activeAlert?.cameraID, 1)
        XCTAssertEqual(spy.sent, [1])
        withExtendedLifetime(monitor) {}
    }

    @MainActor
    func testRefreshRerunsOnCurrentFixOnlyWhenThereIsOne() {
        let (manager, _, spy, monitor) = setUpMonitor()
        monitor.refresh()
        XCTAssertEqual(spy.passes, 0)
        manager.ingest(fix(0))
        monitor.refresh()
        XCTAssertEqual(spy.passes, 2)
    }

    /// Leaving the radius keeps the banner for its grace period, but a fix
    /// far past it (the real fix a simulated drive restores, a coarse fix)
    /// clears it at once rather than showing a camera miles away.
    @MainActor
    func testAFixFarPastTheRadiusClearsTheBannerAtOnce() {
        let (manager, engine, _, monitor) = setUpMonitor()
        manager.ingest(fix(0))
        XCTAssertEqual(engine.activeAlert?.cameraID, 1)
        manager.ingest(fix(200))
        XCTAssertEqual(engine.activeAlert?.cameraID, 1, "160 m: past the 120 m exit radius, inside its grace")
        manager.ingest(fix(7_000))
        XCTAssertNil(engine.activeAlert, "miles away: gone at once")
        withExtendedLifetime(monitor) {}
    }

    #if DEBUG
    @MainActor
    func testSimulatedDriveFixesRunDetectionOnceAndNeverEchoIntoGuidance() {
        let (manager, engine, spy, monitor) = setUpMonitor()
        var guidanceFixes = 0
        manager.navigationSink = { _ in guidanceFixes += 1 }
        manager.ingest(fix(500))
        XCTAssertEqual(spy.passes, 1)
        XCTAssertEqual(guidanceFixes, 1)

        let token = manager.beginSimulatedSource()
        manager.ingestSimulated(fix(0), token: token)
        XCTAssertEqual(spy.passes, 2)
        XCTAssertEqual(engine.activeAlert?.cameraID, 1)
        XCTAssertEqual(guidanceFixes, 1, "the simulation feeds Ferrostar itself")

        manager.ingest(fix(600))
        XCTAssertEqual(spy.passes, 2, "real fixes are held back while simulating")

        manager.endSimulatedSource(token)
        XCTAssertEqual(spy.passes, 3, "the restored real fix is checked once")
        XCTAssertNil(engine.activeAlert, "the real fix is 560 m from the camera: the banner doesn't linger at that distance")
        XCTAssertEqual(guidanceFixes, 1)
        withExtendedLifetime(monitor) {}
    }
    #endif
}
