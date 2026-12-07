import CoreLocation
import XCTest
@testable import YoureFlocked

/// The arrival summary's "could see you" tally: the route rule on the path
/// driven. Positions are synthetic offsets from null island, in metres.
@MainActor
final class DrivenCameraTallyTests: XCTestCase {

    private func point(north: Double, east: Double = 0) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: north / 111_320, longitude: east / 111_320)
    }

    private func camera(_ id: Int64, north: Double, east: Double, direction: String?, type: String = "ALPR") -> SurveillanceCamera {
        var tags = ["surveillance:type": type]
        if let direction { tags["direction"] = direction }
        return SurveillanceCamera(osmID: id, latitude: north / 111_320, longitude: east / 111_320, tags: tags)
    }

    /// A road north, 500 m, with positions every 10 m.
    private var road: [CLLocationCoordinate2D] { stride(from: 0.0, through: 500, by: 10).map { point(north: $0) } }

    /// An intersection camera 20 m east of the road at 250 m, looking west:
    /// it watches the cross street, so its view crosses the road.
    private var intersection: SurveillanceCamera { camera(1, north: 250, east: 20, direction: "270") }

    private func drive(_ tally: inout DrivenCameraTally, _ path: [CLLocationCoordinate2D], accuracy: Double = 5) {
        for position in path { tally.drive(to: position, accuracy: accuracy) }
    }

    // MARK: - The owner's report

    /// The cause: driving through an intersection camera's view, the old
    /// tally (the spoken-alert rule, which also needs the car to travel along
    /// the road the camera watches) counted nothing, while the route card's
    /// rule counts it. The new tally counts it.
    func testACameraWhoseViewCrossesTheRoadIsCountedAsSeen() async {
        let road = self.road
        XCTAssertTrue(CameraObservability.windows(camera: intersection, path: road).isEmpty,
                      "the spoken rule: the car crosses the camera's view rather than driving along it")
        XCTAssertTrue(RouteCameraCount.counts(intersection, path: road), "the route card counts it")

        // The old summary's tally, as the trip fed it.
        let engine = ProximityAlertEngine()
        engine.beginNavigationTally()
        engine.setSpeechRoute(road, cameras: [intersection], filter: .all)
        await engine.waitForExposure()
        engine.updateSpeechProgress(traveled: 500, onRoute: true)
        XCTAssertEqual(engine.navigationStats.totalCount, 0, "what the arrival card used to say: no cameras could see you")
        engine.setSpeechRoute(nil)

        var tally = DrivenCameraTally(filter: .all)
        tally.add(cameras: [intersection])
        drive(&tally, road)
        XCTAssertEqual(tally.seenIDs, [1])
        XCTAssertEqual(tally.alprCount, 1)
    }

    /// Three passed cameras among many in the corridor: the three are seen,
    /// never avoided.
    func testPassedCamerasMoveFromAvoidedToSeen() {
        let passed = [intersection, camera(2, north: 100, east: -15, direction: "90"), camera(3, north: 400, east: 10, direction: nil)]
        let elsewhere = (10..<20).map { camera(Int64($0), north: Double($0) * 30, east: 2_000, direction: nil) }
        var tally = DrivenCameraTally(filter: .all)
        tally.add(cameras: passed + elsewhere)
        drive(&tally, road)
        XCTAssertEqual(tally.seenIDs, [1, 2, 3])
        let corridor = Set((passed + elsewhere).map(\.id))
        XCTAssertEqual(TripAvoidance.avoided(corridor: corridor, sawCar: tally.seenIDs), 10)
    }

    // MARK: - The rule

    func testACameraFacingAwayOrOutOfRangeIsNotSeen() {
        var tally = DrivenCameraTally(filter: .all)
        tally.add(cameras: [camera(1, north: 250, east: 20, direction: "90"),     // looks away from the road
                            camera(2, north: 250, east: 60, direction: "270")])   // beyond 35 m
        drive(&tally, road)
        XCTAssertEqual(tally.count, 0)
    }

    /// The path driven, not the route: a detour past a camera counts it.
    func testTheDrivenPathCountsADetour() {
        let offRoute = camera(5, north: 250, east: 300, direction: nil)
        var tally = DrivenCameraTally(filter: .all)
        tally.add(cameras: [offRoute])
        let detour = stride(from: 0.0, through: 300, by: 10).map { point(north: 250, east: $0) }
        drive(&tally, Array(road.prefix(26)) + detour)
        XCTAssertEqual(tally.seenIDs, [5])
    }

    /// A gap in fixes isn't bridged with a straight line, and an imprecise
    /// fix is skipped, the next good one joining the last good one.
    func testGapsAreNotBridgedAndImpreciseFixesAreSkipped() {
        var tally = DrivenCameraTally(filter: .all)
        tally.add(cameras: [intersection])
        tally.drive(to: point(north: 0), accuracy: 5)
        tally.drive(to: point(north: 500), accuracy: 5)
        XCTAssertEqual(tally.count, 0, "500 m between fixes: not joined")

        var precise = DrivenCameraTally(filter: .all)
        precise.add(cameras: [intersection])
        precise.drive(to: point(north: 200), accuracy: 5)
        precise.drive(to: point(north: 250), accuracy: 80)
        precise.drive(to: point(north: 300), accuracy: 5)
        XCTAssertEqual(precise.seenIDs, [1], "the 80 m fix is skipped; 200 to 300 m is joined")
    }

    func testTheCameraFilterAndTypesFollowTheSummary() {
        let speed = camera(2, north: 100, east: 10, direction: nil, type: "speed_camera")
        let generic = camera(3, north: 300, east: 10, direction: nil, type: "camera")
        var all = DrivenCameraTally(filter: .all)
        all.add(cameras: [intersection, speed, generic])
        drive(&all, road)
        XCTAssertEqual([all.count, all.alprCount, all.speedCount, all.otherCount], [3, 1, 1, 1])

        var alprOnly = DrivenCameraTally(filter: CameraTypeFilter(alprOnly: true))
        alprOnly.add(cameras: [intersection, speed, generic])
        drive(&alprOnly, road)
        XCTAssertEqual(alprOnly.seenIDs, [1])
    }

    /// Cameras the trip learns of later (a reroute's fetch, the store) count
    /// from then on; one already seen isn't counted twice.
    func testCamerasAddedDuringTheTripCountFromThen() {
        var tally = DrivenCameraTally(filter: .all)
        drive(&tally, Array(road.prefix(20)))
        tally.add(cameras: [intersection, intersection])
        drive(&tally, Array(road.dropFirst(19)))
        drive(&tally, road)
        XCTAssertEqual(tally.count, 1)
    }
}
