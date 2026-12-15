import CoreLocation
import UIKit
import XCTest
@testable import YoureFlocked

/// The highest accuracy only while plugged in and driving the map; `Best` for
/// a trip on battery; the usual ten-metre level otherwise and without
/// precise location.
final class LocationAccuracyPolicyTests: XCTestCase {

    private func accuracy(charging: Bool, trip: Bool, car: Bool, precise: Bool = true) -> CLLocationAccuracy {
        LocationAccuracyPolicy.desiredAccuracy(charging: charging, tripRunning: trip, carPlayConnected: car,
                                               preciseLocation: precise)
    }

    func testTheRule() {
        XCTAssertEqual(accuracy(charging: true, trip: true, car: false), kCLLocationAccuracyBestForNavigation)
        XCTAssertEqual(accuracy(charging: true, trip: false, car: true), kCLLocationAccuracyBestForNavigation)
        XCTAssertEqual(accuracy(charging: true, trip: true, car: true), kCLLocationAccuracyBestForNavigation)
        XCTAssertEqual(accuracy(charging: false, trip: true, car: false), kCLLocationAccuracyBest)
        XCTAssertEqual(accuracy(charging: false, trip: true, car: true), kCLLocationAccuracyBest)
        XCTAssertEqual(accuracy(charging: false, trip: false, car: true), kCLLocationAccuracyNearestTenMeters)
        XCTAssertEqual(accuracy(charging: true, trip: false, car: false), kCLLocationAccuracyNearestTenMeters)
        XCTAssertEqual(accuracy(charging: false, trip: false, car: false), kCLLocationAccuracyNearestTenMeters)
    }

    func testWithoutPreciseLocationTheUsualLevelStays() {
        for charging in [false, true] {
            for trip in [false, true] {
                for car in [false, true] {
                    XCTAssertEqual(accuracy(charging: charging, trip: trip, car: car, precise: false),
                                   kCLLocationAccuracyNearestTenMeters)
                }
            }
        }
    }

    func testPluggedInMeansChargingOrFull() {
        XCTAssertTrue(LocationAccuracyPolicy.isPluggedIn(.charging))
        XCTAssertTrue(LocationAccuracyPolicy.isPluggedIn(.full))
        XCTAssertFalse(LocationAccuracyPolicy.isPluggedIn(.unplugged))
        XCTAssertFalse(LocationAccuracyPolicy.isPluggedIn(.unknown))
    }

    // MARK: - Applied by the location manager

    private func manager() -> LocationManager {
        let manager = LocationManager()
        manager.ingest(accuracyAuthorization: .fullAccuracy)
        return manager
    }

    func testStartsAtTheUsualLevel() {
        XCTAssertEqual(LocationManager().desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
    }

    func testACarScreenOnTheChargerGetsTheNavigationLevel() {
        let manager = manager()
        manager.setCharging(true)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
        manager.carScreen(.dashboard, connected: true)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyBestForNavigation)
        manager.setCharging(false)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
        manager.setCharging(true)
        manager.carScreen(.dashboard, connected: false)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
    }

    func testATripFollowsTheCharger() {
        let manager = manager()
        manager.setNavigationMode(true)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyBest)
        manager.setCharging(true)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyBestForNavigation)
        manager.setNavigationMode(false)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
    }

    func testReducedAccuracyKeepsTheUsualLevel() {
        let manager = manager()
        manager.setCharging(true)
        manager.setNavigationMode(true)
        manager.ingest(accuracyAuthorization: .reducedAccuracy)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
        manager.ingest(accuracyAuthorization: .fullAccuracy)
        XCTAssertEqual(manager.desiredAccuracy, kCLLocationAccuracyBestForNavigation)
    }
}
