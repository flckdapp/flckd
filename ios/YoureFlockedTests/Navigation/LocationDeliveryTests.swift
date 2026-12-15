import CoreLocation
import XCTest
@testable import YoureFlocked

/// While a car screen shows the driving map, fixes keep coming at the
/// guidance rate and iOS may not pause them. With no trip running, the
/// location manager kept its idle settings: a fix every 25 m, and iOS free to
/// pause at a standstill. Core Location never resumes a paused manager by
/// itself (Apple: "Core Location does not resume updates automatically after
/// it pauses them"), and the app resumed only on the next fix to arrive,
/// which after a pause is a significant-change event (500 m or more, no more
/// than every five minutes). A drive that began after the car had been
/// parked long enough for a pause showed the car where it had been parked.
final class LocationDeliveryTests: XCTestCase {

    private func paused() -> LocationManager {
        let manager = LocationManager()
        manager.isTracking = true
        manager.locationManagerDidPauseLocationUpdates(CLLocationManager())
        XCTAssertTrue(manager.isLocationPaused)
        return manager
    }

    func testACarScreenKeepsFixesComingAtTheDrivingRate() {
        let manager = LocationManager()
        manager.carScreen(.dashboard, connected: true)
        XCTAssertEqual(manager.distanceFilter, LocationManager.navigationDistanceFilter)
        XCTAssertFalse(manager.pausesLocationUpdatesAutomatically)
    }

    func testConnectingACarScreenResumesPausedUpdates() {
        let manager = paused()
        manager.carScreen(.main, connected: true)
        XCTAssertFalse(manager.isLocationPaused)
    }

    func testStartingGuidanceResumesPausedUpdates() {
        let manager = paused()
        manager.setNavigationMode(true)
        XCTAssertFalse(manager.isLocationPaused)
    }

    func testTheIdleSettingsReturnWithTheLastCarScreen() {
        let manager = LocationManager()
        manager.carScreen(.main, connected: true)
        manager.carScreen(.dashboard, connected: true)
        manager.carScreen(.main, connected: false)
        XCTAssertEqual(manager.distanceFilter, LocationManager.navigationDistanceFilter)
        XCTAssertFalse(manager.pausesLocationUpdatesAutomatically)
        manager.carScreen(.dashboard, connected: false)
        XCTAssertEqual(manager.distanceFilter, LocationManager.idleDistanceFilter)
        XCTAssertTrue(manager.pausesLocationUpdatesAutomatically)
    }

    func testGuidanceEndingLeavesTheCarScreenSettings() {
        let manager = LocationManager()
        manager.setNavigationMode(true)
        manager.carScreen(.dashboard, connected: true)
        manager.setNavigationMode(false)
        XCTAssertEqual(manager.distanceFilter, LocationManager.navigationDistanceFilter)
        XCTAssertFalse(manager.pausesLocationUpdatesAutomatically)
    }

    func testCarScreensLeavingDuringGuidanceLeaveTheGuidanceSettings() {
        let manager = LocationManager()
        manager.carScreen(.main, connected: true)
        manager.setNavigationMode(true)
        manager.carScreen(.main, connected: false)
        XCTAssertEqual(manager.distanceFilter, LocationManager.navigationDistanceFilter)
        XCTAssertFalse(manager.pausesLocationUpdatesAutomatically)
    }
}
