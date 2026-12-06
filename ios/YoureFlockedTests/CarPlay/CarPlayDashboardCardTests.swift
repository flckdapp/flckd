import CoreLocation
import Observation
import XCTest
@testable import YoureFlocked

/// The Dashboard card's camera status, recent-destination distance, and
/// when the buttons may be replaced. Places are synthetic, metres from null
/// island.
private func camera(_ id: Int64, east: Double = 0, type: String = "ALPR") -> SurveillanceCamera {
    SurveillanceCamera(osmID: id, latitude: 0, longitude: east / 111_320, tags: ["surveillance:type": type])
}

private func fix(east: Double = 0, north: Double = 0) -> CLLocation {
    CLLocation(latitude: north / 111_320, longitude: east / 111_320)
}

private func recent(_ name: String, east: Double, subtitle: String = "") -> RecentDestination {
    RecentDestination(name: name, subtitle: subtitle, latitude: 0, longitude: east / 111_320,
                      lastUsed: Date(timeIntervalSinceReferenceDate: 0))
}

/// What the card feed reads, standing in for the shared services.
@Observable @MainActor
private final class CardSource {
    var cameras = 0
    var distance = "2 mi"
}

@MainActor
final class CarPlayDashboardCardTests: XCTestCase {

    // MARK: - Camera status

    func testCountsUseTheLiveActivitysWords() {
        XCTAssertEqual(CarPlayCameraStatus.nearby(count: 0, nearest: nil).subtitleVariants, ["No cameras in range", "None nearby"])
        XCTAssertEqual(CarPlayCameraStatus.nearby(count: 0, nearest: nil, within: "650 ft").subtitleVariants,
                       ["None within 650 ft", "None nearby"])
        XCTAssertEqual(CarPlayCameraStatus.nearby(count: 1, nearest: .alpr).subtitleVariants, ["1 camera nearby", "1 camera"])
        XCTAssertEqual(CarPlayCameraStatus.nearby(count: 3, nearest: .camera).subtitleVariants, ["3 cameras nearby", "3 cameras"])
    }

    func testVariantsGoLongestFirst() {
        let statuses: [CarPlayCameraStatus] = [.unknown, .paused, .nearby(count: 0, nearest: nil),
                                               .nearby(count: 0, nearest: nil, within: "1,650 ft"),
                                               .nearby(count: 1, nearest: .alpr), .nearby(count: 12, nearest: .alpr)]
        for status in statuses {
            for variants in [status.subtitleVariants, status.titleVariants] {
                let lengths = variants.map(\.count)
                XCTAssertEqual(lengths, lengths.sorted(by: >), "\(status)")
            }
        }
    }

    /// CarPlay draws only the icon and title on the Dashboard, so the
    /// Destination button's title is the camera status, in the Live
    /// Activity's words and the user's radius and units. With no fix it
    /// keeps its name; a recent destination keeps its name too.
    func testTheDestinationTitleIsTheCameraStatus() {
        func card(_ nearby: [SurveillanceCamera], radius: Double? = 200, units: DistanceUnits = .imperial,
                  tracking: Bool = true, location: CLLocation? = fix()) -> CarPlayDashboardCard {
            CarPlayDashboardCard.make(recents: [recent("Place", east: 1_000)], isTracking: tracking, location: location,
                                      nearby: nearby, alertRadius: radius, units: units)
        }
        XCTAssertEqual(card([]).titleVariants(for: .destinations), ["None within 650 ft", "None nearby"])
        XCTAssertEqual(card([], units: .metric).titleVariants(for: .destinations), ["None within 200 m", "None nearby"])
        XCTAssertEqual(card([camera(1), camera(2)]).titleVariants(for: .destinations), ["2 cameras nearby", "2 cameras"])
        XCTAssertEqual(card([camera(1)]).titleVariants(for: .destinations), ["1 camera nearby", "1 camera"])
        XCTAssertEqual(card([], radius: nil).titleVariants(for: .destinations), ["No cameras in range", "None nearby"])
        XCTAssertEqual(card([], tracking: false).titleVariants(for: .destinations),
                       ["Camera alerts paused", "Alerts paused", "Paused"])
        XCTAssertEqual(card([], location: nil).titleVariants(for: .destinations), ["Destination"])
        XCTAssertEqual(card([]).titleVariants(for: .recent(recent("Place", east: 1_000))), ["Place"])
        XCTAssertEqual(card([]).subtitleVariants(for: .destinations).first, "None within 650 ft", "the second line still says it")
        XCTAssertNotEqual(card([], radius: 100), card([]), "a new radius is a change to show")
        XCTAssertTrue(card([], radius: 100).isUrgentChange(from: card([])))
    }

    func testTrackingOffSaysPausedAndNoFixSaysNothingAboutCameras() {
        XCTAssertEqual(CarPlayCameraStatus.of(isTracking: false, hasFix: true, nearby: [camera(1)]), .paused)
        XCTAssertEqual(CarPlayCameraStatus.of(isTracking: true, hasFix: false, nearby: [camera(1)]), .unknown)
        XCTAssertEqual(CarPlayCameraStatus.unknown.subtitleVariants, ["Search or nearby places", "Search"])
        XCTAssertNil(CarPlayCameraStatus.paused.markerType)
        XCTAssertNil(CarPlayCameraStatus.nearby(count: 0, nearest: nil).markerType)
    }

    func testTheNearestCamerasKindColoursTheMarker() {
        let status = CarPlayCameraStatus.of(isTracking: true, hasFix: true,
                                            nearby: [camera(1, type: "speed_camera"), camera(2)])
        XCTAssertEqual(status, .nearby(count: 2, nearest: .speedCamera))
        XCTAssertEqual(status.markerType, .speedCamera)
    }

    /// The card counts what the proximity engine counted for the Live
    /// Activity: the store's cameras in range after the camera-type filter.
    func testTheCountIsTheFilteredInRangeListTheLiveActivityGets() {
        let store = CameraStore()
        store.cameras = [camera(1, east: 50), camera(2, east: 80, type: "camera"), camera(3, east: 5_000)]
        let here = fix()
        let alprOnly = CameraTypeFilter(alprOnly: true)
        let nearby = store.checkProximity(location: here, alertRadius: 200, filter: alprOnly)
        XCTAssertEqual(store.nearbyCameras.count, nearby.count)
        let card = CarPlayDashboardCard.make(recents: [], isTracking: true, location: here,
                                             nearby: store.nearbyCameras.map(\.camera), units: .imperial)
        XCTAssertEqual(card.cameras, .nearby(count: 1, nearest: .alpr))
        XCTAssertEqual(card.subtitleVariants(for: .destinations).first, "1 camera nearby")
    }

    // MARK: - Recent destination

    func testTheRecentShowsItsStraightLineDistanceInTheChosenUnits() {
        let place = recent("Place", east: 3_380, subtitle: "Town")
        let imperial = CarPlayDashboardCard.make(recents: [place], isTracking: true, location: fix(),
                                                 nearby: [], units: .imperial)
        XCTAssertEqual(imperial.recentDistance, NavigationFormat(useMetric: false).distance(2.1 * 1609.344))
        XCTAssertEqual(imperial.subtitleVariants(for: .recent(place)),
                       ["\(imperial.recentDistance ?? "") away, Town", "\(imperial.recentDistance ?? "") away", "Recent"])
        let metric = CarPlayDashboardCard.make(recents: [place], isTracking: true, location: fix(),
                                               nearby: [], units: .metric)
        XCTAssertEqual(metric.recentDistance, NavigationFormat(useMetric: true).distance(3_400))
    }

    func testWithoutAFixTheRecentShowsItsAddress() {
        let place = recent("Place", east: 3_000, subtitle: "Town")
        let card = CarPlayDashboardCard.make(recents: [place], isTracking: true, location: nil, nearby: [], units: .imperial)
        XCTAssertNil(card.recentDistance)
        XCTAssertEqual(card.subtitleVariants(for: .recent(place)), ["Town", "Recent"])
        XCTAssertEqual(card.subtitleVariants(for: .recent(recent("Bare", east: 1))), ["Recent"])
    }

    func testDistancesRoundToTenthsNearbyAndWholeUnitsFarAway() {
        let mile = 1609.344
        XCTAssertEqual(CarPlayDashboardCard.distanceText(2.14 * mile, units: .imperial),
                       CarPlayDashboardCard.distanceText(2.08 * mile, units: .imperial))
        XCTAssertEqual(CarPlayDashboardCard.distanceText(12.4 * mile, units: .imperial),
                       NavigationFormat(useMetric: false).distance(12 * mile))
        XCTAssertEqual(CarPlayDashboardCard.distanceText(.nan, units: .metric), NavigationFormat(useMetric: true).distance(0))
    }

    // MARK: - When to replace the buttons

    private let start = Date(timeIntervalSinceReferenceDate: 10_000)

    private func card(cameras: Int, distance: String? = "2 mi") -> CarPlayDashboardCard {
        CarPlayDashboardCard(shortcuts: [.destinations], cameras: .nearby(count: cameras, nearest: cameras > 0 ? .alpr : nil),
                             recentDistance: distance)
    }

    func testTheFirstCardGoesUpAtOnceAndTheSameCardIsNeverReapplied() {
        var refresh = CarPlayDashboardRefresh()
        XCTAssertEqual(refresh.decide(card(cameras: 1), now: start), .applyNow)
        refresh.applied(card(cameras: 1), at: start)
        XCTAssertEqual(refresh.decide(card(cameras: 1), now: start.addingTimeInterval(100)), .skip)
    }

    func testACameraChangeWaitsOnlyTheShortSpacing() {
        var refresh = CarPlayDashboardRefresh()
        refresh.applied(card(cameras: 1), at: start)
        XCTAssertEqual(refresh.decide(card(cameras: 2), now: start.addingTimeInterval(1)),
                       .applyAt(start.addingTimeInterval(CarPlayDashboardRefresh.urgentSpacing)))
        XCTAssertEqual(refresh.decide(card(cameras: 2), now: start.addingTimeInterval(CarPlayDashboardRefresh.urgentSpacing)), .applyNow)
    }

    func testADistanceAloneWaitsTheLongSpacing() {
        var refresh = CarPlayDashboardRefresh()
        refresh.applied(card(cameras: 1), at: start)
        XCTAssertEqual(refresh.decide(card(cameras: 1, distance: "1.9 mi"), now: start.addingTimeInterval(5)),
                       .applyAt(start.addingTimeInterval(CarPlayDashboardRefresh.routineSpacing)))
    }

    // MARK: - Feed

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 10_000)
    }

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    func testTheFeedAppliesChangesOnlyWhenTheCardChangesAndWaitsOutTheSpacing() async throws {
        let source = CardSource()
        let clock = Clock()
        var refresh = CarPlayDashboardRefresh()
        refresh.urgentSpacing = 0.2
        refresh.routineSpacing = 0.2
        let feed = CarPlayDashboardCardFeed(refresh: refresh, now: { clock.now }) {
            CarPlayDashboardCard(shortcuts: [.destinations], cameras: .nearby(count: source.cameras, nearest: nil),
                                 recentDistance: source.distance)
        }
        var applied: [CarPlayDashboardCard] = []
        feed.start { applied.append($0) }
        XCTAssertEqual(applied.count, 1)

        // A rebuild that changes nothing shown applies nothing.
        source.distance = "2 mi"
        await settle()
        XCTAssertEqual(applied.count, 1)

        // Too soon: waits, then applies the latest.
        source.cameras = 1
        await settle()
        XCTAssertEqual(applied.count, 1)
        clock.now += 0.2
        try await Task.sleep(for: .milliseconds(400))
        await settle()
        XCTAssertEqual(applied.count, 2)
        XCTAssertEqual(applied.last?.cameras, .nearby(count: 1, nearest: nil))
        feed.stop()
    }

    func testStoppingEndsUpdatesIncludingOneThatWasWaiting() async throws {
        let source = CardSource()
        let clock = Clock()
        var refresh = CarPlayDashboardRefresh()
        refresh.urgentSpacing = 0.2
        let feed = CarPlayDashboardCardFeed(refresh: refresh, now: { clock.now }) {
            CarPlayDashboardCard(shortcuts: [.destinations], cameras: .nearby(count: source.cameras, nearest: nil),
                                 recentDistance: nil)
        }
        var applied = 0
        feed.start { _ in applied += 1 }
        source.cameras = 1
        await settle()
        feed.stop()
        XCTAssertFalse(feed.isRunning)
        clock.now += 1
        try await Task.sleep(for: .milliseconds(400))
        source.cameras = 2
        await settle()
        XCTAssertEqual(applied, 1)
    }
}
