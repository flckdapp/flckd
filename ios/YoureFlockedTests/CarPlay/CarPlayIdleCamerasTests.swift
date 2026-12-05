import CoreLocation
import Observation
import XCTest
@testable import YoureFlocked

/// Synthetic cameras on null island, metres east and north.
private func camera(_ id: Int64, east: Double = 0, north: Double = 0, type: String = "ALPR") -> SurveillanceCamera {
    SurveillanceCamera(osmID: id, latitude: north / 111_320, longitude: east / 111_320, tags: ["surveillance:type": type])
}

private func fix(east: Double = 0, north: Double = 0) -> CLLocation {
    CLLocation(latitude: north / 111_320, longitude: east / 111_320)
}

final class NavigationCameraDiffTests: XCTestCase {

    func testUnchangedCamerasStayAndOnlyTheDifferenceMoves() {
        let a = camera(1), b = camera(2), c = camera(3)
        let change = NavigationCameraDiff.diff(shown: [1: a, 2: b], next: [b, c])
        XCTAssertEqual(change.removed, [1])
        XCTAssertEqual(change.added, [c])
    }

    func testAChangedCameraIsReplaced() {
        let moved = camera(1, east: 50)
        let change = NavigationCameraDiff.diff(shown: [1: camera(1)], next: [moved])
        XCTAssertEqual(change.removed, [1])
        XCTAssertEqual(change.added, [moved])
    }

    func testTheSameSetIsNoChangeAndDuplicatesCountOnce() {
        let a = camera(1)
        let same = NavigationCameraDiff.diff(shown: [1: a], next: [a, a])
        XCTAssertTrue(same.removed.isEmpty)
        XCTAssertTrue(same.added.isEmpty)
        XCTAssertEqual(NavigationCameraDiff.diff(shown: [:], next: [a, a]).added, [a])
        XCTAssertEqual(NavigationCameraDiff.diff(shown: [1: a], next: []).removed, [1])
    }
}

@MainActor
final class CarPlayIdleCamerasTests: XCTestCase {

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_000)
    }

    private final class Input {
        var store: [SurveillanceCamera] = []
        var filter = CameraTypeFilter.all
    }

    func testItShowsTheStoresCamerasThroughTheUsersFilter() {
        let input = Input()
        input.store = [camera(1), camera(2, type: "camera")]
        let idle = CarPlayIdleCameras(source: { input.store }, filter: { input.filter })
        XCTAssertEqual(idle.cameras(near: nil).map(\.id), [1, 2])

        input.filter.alprOnly = true
        XCTAssertEqual(idle.cameras(near: nil).map(\.id), [1], "a filter change applies on the next fix")

        input.store.append(camera(3))
        XCTAssertEqual(idle.cameras(near: nil).map(\.id), [1, 3], "a fetch applies on the next fix")
    }

    /// Unchanged input hands back the very same array, so the map
    /// controller's comparison is a buffer identity check, not a walk over
    /// every camera.
    func testUnchangedInputHandsBackTheSameArray() {
        let store = (1...500).map { camera(Int64($0), east: Double($0)) }
        let idle = CarPlayIdleCameras(source: { store })
        let first = idle.cameras(near: nil)
        let second = idle.cameras(near: nil)
        first.withUnsafeBufferPointer { a in
            second.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }
    }

    func testCoverageIsAskedForOnTheFirstFixThenEveryKilometre() async {
        var requested: [CLLocationCoordinate2D] = []
        var done = XCTestExpectation(description: "first")
        let idle = CarPlayIdleCameras(source: { [] }, cover: { coordinate in
            requested.append(coordinate)
            done.fulfill()
            return true
        })
        _ = idle.cameras(near: nil)
        XCTAssertTrue(requested.isEmpty, "no fix, nothing to cover")

        _ = idle.cameras(near: fix())
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requested.count, 1)

        let none = XCTestExpectation(description: "not yet")
        none.isInverted = true
        done = none
        _ = idle.cameras(near: fix(north: 600))
        await fulfillment(of: [none], timeout: 0.3)
        XCTAssertEqual(requested.count, 1)

        done = XCTestExpectation(description: "a kilometre on")
        _ = idle.cameras(near: fix(north: 1_100))
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requested.count, 2)
        idle.stop()
    }

    /// A request the store dropped (its five-second floor) or that failed
    /// leaves the anchor where it was and is retried from the car's
    /// position after the retry delay, not a kilometre later.
    func testAnUnloadedAreaIsAskedForAgainAfterTheRetryDelay() async {
        let clock = Clock()
        var results = [false, true]
        var requested = 0
        var done = XCTestExpectation(description: "first, dropped")
        let idle = CarPlayIdleCameras(source: { [] }, cover: { _ in
            requested += 1
            done.fulfill()
            return results.removeFirst()
        }, now: { clock.now })
        _ = idle.cameras(near: fix())
        await fulfillment(of: [done], timeout: 5)
        await Task.yield()

        let none = XCTestExpectation(description: "too soon")
        none.isInverted = true
        done = none
        clock.now += CarPlayIdleCameras.retryDelay - 1
        _ = idle.cameras(near: fix(north: 20))
        await fulfillment(of: [none], timeout: 0.3)
        XCTAssertEqual(requested, 1)

        done = XCTestExpectation(description: "retried")
        clock.now += 2
        _ = idle.cameras(near: fix(north: 40))
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requested, 2)
        await Task.yield()

        // Loaded now: the next request waits for the next kilometre.
        let quiet = XCTestExpectation(description: "covered")
        quiet.isInverted = true
        done = quiet
        clock.now += 60
        _ = idle.cameras(near: fix(north: 600))
        await fulfillment(of: [quiet], timeout: 0.3)
        XCTAssertEqual(requested, 2)
        idle.stop()
    }

    func testCoverageStepIsAKilometreFromWhereItLastAsked() {
        let origin = fix().coordinate
        XCTAssertTrue(CarPlayIdleCameras.needsCoverage(from: nil, to: origin))
        XCTAssertFalse(CarPlayIdleCameras.needsCoverage(from: origin, to: fix(east: 999).coordinate))
        XCTAssertTrue(CarPlayIdleCameras.needsCoverage(from: origin, to: fix(east: 1_100).coordinate))
    }
}

@Observable @MainActor
private final class IdleSource {
    var location: CLLocation?
    var cameras: [SurveillanceCamera] = []
}

@MainActor
final class CarPlayIdleFeedTests: XCTestCase {

    /// Without guidance the car's map gets the idle cameras near the fix,
    /// never the route planner's, and a fetch rebuilds the snapshot.
    func testTheIdleSnapshotCarriesTheNearbyCamerasAndFollowsFetches() async {
        let source = IdleSource()
        source.location = fix()
        source.cameras = [camera(1)]
        let session = NavigationSessionController(
            locationManager: LocationManager(),
            cameraStore: CameraStore(),
            proximityEngine: ProximityAlertEngine(),
            liveActivityManager: LiveActivityManager(activityRequestsEnabled: false),
            routingService: ValhallaRoutingService()
        )
        var askedNear: [CLLocation?] = []
        var stopped = false
        let feed = CarPlayMapFeed(
            session: session, location: { source.location },
            cameras: { [camera(99)] }, voiceEnabled: { true },
            idleCameras: { location in
                askedNear.append(location)
                return source.cameras
            },
            stopIdleCameras: { stopped = true }
        )
        var snapshots: [NavigationSnapshot] = []
        var expectation = XCTestExpectation(description: "start")
        feed.start { snapshot in
            snapshots.append(snapshot)
            expectation.fulfill()
        }
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.last?.cameras.map(\.id), [1])
        XCTAssertEqual(askedNear.last??.coordinate.latitude, source.location?.coordinate.latitude)

        expectation = XCTestExpectation(description: "fetch")
        source.cameras = [camera(1), camera(2)]
        await fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(snapshots.last?.cameras.map(\.id), [1, 2])

        feed.stop()
        XCTAssertTrue(stopped)
    }
}
