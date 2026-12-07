import CoreLocation
import Observation
import os
import XCTest
@testable import YoureFlocked

/// Synthetic geometry on null island, in metres east and north.
private func point(east: Double, north: Double = 0) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: north / 111_320, longitude: east / 111_320)
}

private func camera(_ id: Int64, east: Double, north: Double, direction: Double? = nil,
                    type: String = "ALPR") -> SurveillanceCamera {
    var tags = ["surveillance:type": type]
    if let direction { tags["direction"] = "\(Int(direction))" }
    return SurveillanceCamera(osmID: id, latitude: north / 111_320, longitude: east / 111_320, tags: tags)
}

/// A straight 2 km road east along the equator, sampled every 100 m.
private let road = stride(from: 0.0, through: 2_000, by: 100).map { point(east: $0) }

/// 10 m beside the road at 300 m, no direction: counts.
private let beside = camera(1, east: 300, north: 10)
/// 5 m north of the road at 1 km, looking west along it: counts, west of it.
private let lookingBack = camera(2, east: 1_000, north: 5, direction: 270)
/// 10 m north of the road at 1.5 km, looking north, away from it.
private let facingAway = camera(3, east: 1_500, north: 10, direction: 0)
/// 100 m off the road.
private let farOff = camera(4, east: 600, north: 100)
/// A speed camera beside the road at 1.8 km.
private let speed = camera(5, east: 1_800, north: 5, type: "speed_camera")

final class RouteCameraProgressTests: XCTestCase {

    /// The stretches use `counts`' rule and samples: a camera has a stretch
    /// exactly when it counts, wherever it sits and whichever way it faces.
    func testACameraHasAStretchExactlyWhenItCounts() {
        var generator = SystemRandomNumberGenerator()
        let bent = road + [point(east: 2_000, north: 300), point(east: 1_700, north: 600)]
        for id in 0..<600 {
            let east = Double.random(in: -50...2_100, using: &generator)
            let north = Double.random(in: -60...650, using: &generator)
            let direction: Double? = Bool.random(using: &generator) ? Double(Int.random(in: 0..<360, using: &generator)) : nil
            let candidate = camera(Int64(id), east: east, north: north, direction: direction)
            XCTAssertEqual(!RouteCameraCount.stretches(candidate, path: bent).isEmpty,
                           RouteCameraCount.counts(candidate, path: bent),
                           "camera at \(Int(east)) E \(Int(north)) N facing \(direction.map { "\($0)" } ?? "nowhere")")
        }
    }

    func testStretchesLieWhereTheCameraCanSeeTheRoad() throws {
        let undirected = RouteCameraCount.stretches(beside, path: road)
        XCTAssertEqual(undirected.count, 1)
        let reach = (35.0 * 35 - 10 * 10).squareRoot()
        XCTAssertEqual(try XCTUnwrap(undirected.first).start, 300 - reach, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(undirected.first).end, 300 + reach, accuracy: 0.5)

        // Looking west from 5 m north: only road to its west, and only
        // where the bearing is inside the 35 degree half-angle wedge.
        let directed = try XCTUnwrap(RouteCameraCount.stretches(lookingBack, path: road).first)
        XCTAssertLessThan(directed.end, 1_000 - 5 / tan(35 * .pi / 180) + 2.6)
        XCTAssertGreaterThan(directed.start, 1_000 - 35)
        XCTAssertTrue(RouteCameraCount.stretches(facingAway, path: road).isEmpty)
        XCTAssertTrue(RouteCameraCount.stretches(farOff, path: road).isEmpty)
    }

    func testBuildKeepsTheRoutesCamerasThroughTheFilter() {
        let all = [beside, lookingBack, facingAway, farOff, speed, beside]
        XCTAssertEqual(RouteCameraProgress.build(path: road, cameras: all).ids, [1, 2, 5])
        XCTAssertEqual(RouteCameraProgress.build(path: road, cameras: all, filter: CameraTypeFilter(alprOnly: true)).ids, [1, 2])
        XCTAssertEqual(RouteCameraProgress.build(path: road, cameras: all).cameras.map(\.id), [1, 2, 5], "sorted along the route")
        XCTAssertTrue(RouteCameraProgress.build(path: [point(east: 0)], cameras: all).cameras.isEmpty)
    }

    func testAheadPassedAndTheNextCameraFollowTheCar() throws {
        var progress = RouteCameraProgress.build(path: road, cameras: [beside, lookingBack])
        let entry = try XCTUnwrap(progress.cameras.first).entry
        XCTAssertEqual(progress.aheadCount, 2)
        XCTAssertEqual(try XCTUnwrap(progress.distanceToNext), entry, accuracy: 0.01)

        progress.advance(to: 300)
        XCTAssertEqual(progress.aheadCount, 2, "still ahead while it can see the car")
        XCTAssertEqual(progress.distanceToNext, 0)

        progress.advance(to: 400)
        XCTAssertEqual(progress.aheadCount, 1)
        XCTAssertEqual(progress.passedIDs, [1])
        XCTAssertEqual(try XCTUnwrap(progress.distanceToNext), progress.cameras[1].entry - 400, accuracy: 0.01)
        XCTAssertEqual(progress.marks, RouteCameraMarks(route: [1, 2], passed: [1]))

        progress.advance(to: 200)
        XCTAssertEqual(progress.aheadCount, 1, "a fix projected behind doesn't un-pass a camera")
        progress.advance(to: .nan)
        XCTAssertEqual(progress.traveled, 400)

        progress.advance(to: 1_100)
        XCTAssertEqual(progress.aheadCount, 0)
        XCTAssertNil(progress.distanceToNext)
        XCTAssertEqual(progress.passedIDs, [1, 2])
    }

    /// Out and back along the same road: a camera beside it sees the car
    /// twice and is passed only after the second time.
    func testACameraSeenTwiceIsPassedAfterTheLastTime() {
        let outAndBack = [point(east: 0), point(east: 600), point(east: 600, north: 3), point(east: 0, north: 3)]
        var progress = RouteCameraProgress.build(path: outAndBack, cameras: [beside])
        XCTAssertEqual(progress.cameras.first?.stretches.count, 2)
        progress.advance(to: 400)
        XCTAssertEqual(progress.aheadCount, 1)
        progress.advance(to: 1_000)
        XCTAssertEqual(progress.aheadCount, 0)
    }

    /// The next camera is the one whose stretch starts first, even when an
    /// earlier-ending one starts later.
    func testTheNextCameraIsTheNearestEntryAhead() {
        var progress = RouteCameraProgress(cameras: [
            .init(id: 1, stretches: [.init(start: 500, end: 600)]),
            .init(id: 2, stretches: [.init(start: 100, end: 900)]),
        ])
        XCTAssertEqual(progress.cameras.map(\.id), [1, 2])
        XCTAssertEqual(progress.distanceToNext, 100)
        progress.advance(to: 650)
        XCTAssertEqual(progress.aheadCount, 1)
        XCTAssertEqual(progress.distanceToNext, 0)
    }

    // MARK: - Stretches on the line

    /// North 200 m to a corner, then east 200 m.
    private let corner = [point(east: 0), point(east: 0, north: 200), point(east: 200, north: 200)]

    func testASliceFollowsTheRouteThroughItsVertices() throws {
        let geometry = RouteGeometry(corner)
        let leg = geometry.cumulative[1]
        XCTAssertEqual(geometry.length, leg + CameraExposureGeometry.distance(corner[1], corner[2]), accuracy: 1e-6)
        let line = geometry.slice(from: 150, to: leg + 60)
        XCTAssertEqual(line.count, 3, "start, the corner, end: no shortcut across it")
        XCTAssertEqual(CameraExposureGeometry.distance(corner[0], line[0]), 150, accuracy: 0.1)
        XCTAssertEqual(line[0].longitude, 0, accuracy: 1e-12)
        XCTAssertEqual(line[1].latitude, corner[1].latitude)
        XCTAssertEqual(line[1].longitude, corner[1].longitude)
        XCTAssertEqual(CameraExposureGeometry.distance(corner[1], line[2]), 60, accuracy: 0.1)
        XCTAssertEqual(line[2].latitude, corner[1].latitude, accuracy: 1e-12, "on the east leg")

        let within = geometry.slice(from: 10, to: 20)
        XCTAssertEqual(within.count, 2)
        XCTAssertEqual(CameraExposureGeometry.distance(corner[0], within[1]), 20, accuracy: 0.1)
        XCTAssertEqual(geometry.slice(from: 350, to: 1_000).last?.longitude, corner[2].longitude, "clamped to the route")
        XCTAssertTrue(geometry.slice(from: 30, to: 30).isEmpty)
        XCTAssertTrue(geometry.slice(from: 30, to: 10).isEmpty)
        XCTAssertTrue(RouteGeometry([point(east: 0)]).slice(from: 0, to: 10).isEmpty)
        XCTAssertEqual(geometry.slice(from: 0, to: leg).count, 2, "ending on a vertex adds it once")
    }

    /// A camera's touching stretches become one line; a short one is
    /// widened to a dash; each line keeps its camera, so overlapping
    /// stretches of two cameras stay two lines, in order along the route.
    func testStretchesBecomeLinesOnTheRoutePerCamera() {
        let geometry = RouteGeometry(corner)
        let stretches = RouteCameraStretches.make(geometry: geometry, stretches: [
            (id: 7, stretches: [.init(start: 300, end: 300)]),
            (id: 5, stretches: [.init(start: 20, end: 60), .init(start: 61, end: 70)]),
            (id: 6, stretches: [.init(start: 50, end: 90)]),
        ])
        XCTAssertEqual(stretches.segments.map(\.cameraID), [5, 6, 7])
        XCTAssertEqual(CameraExposureGeometry.distance(corner[0], stretches.lines[0].first!), 20, accuracy: 0.1)
        XCTAssertEqual(CameraExposureGeometry.distance(corner[0], stretches.lines[0].last!), 70, accuracy: 0.1, "joined")
        XCTAssertEqual(CameraExposureGeometry.distance(corner[0], stretches.lines[1].first!), 50, accuracy: 0.1)
        let dash = stretches.lines[2]
        XCTAssertEqual(CameraExposureGeometry.distance(dash.first!, dash.last!), RouteCameraStretches.minimumLength, accuracy: 0.1)
        XCTAssertEqual(stretches.lines(for: [6, 7]).count, 2)
        XCTAssertTrue(stretches.lines(for: []).isEmpty)
        XCTAssertNotEqual(stretches, RouteCameraStretches(segments: []))
        var renumbered = stretches
        renumbered.segments[0] = .init(cameraID: 9, line: stretches.segments[0].line)
        XCTAssertNotEqual(stretches, renumbered, "the camera is part of a segment")
    }

    /// The real cameras' stretches end up on the road the route drives.
    func testARoutesStretchesLieOnItsRoad() {
        let stretches = RouteCameraStretches.forRoute(path: road, cameras: [beside, lookingBack, facingAway])
        XCTAssertEqual(stretches.segments.map(\.cameraID), [beside.id, lookingBack.id])
        for line in stretches.lines {
            for vertex in line { XCTAssertEqual(vertex.latitude, 0, accuracy: 1e-12, "on the road") }
        }
        let expected = RouteCameraCount.stretches(beside, path: road)[0]
        XCTAssertEqual(CameraExposureGeometry.distance(road[0], stretches.lines[0][0]), expected.start, accuracy: 0.1)
        XCTAssertLessThan(stretches.lines[1].last!.longitude, lookingBack.longitude, "the west-facing camera sees only road west of it")
    }

    /// A passed camera's stretches drop out of what is drawn.
    func testPassedCamerasLeaveTheStretchesAhead() {
        var progress = RouteCameraProgress.build(path: road, cameras: [beside, lookingBack])
        XCTAssertEqual(progress.stretchesAhead.count, 2)
        progress.advance(to: 300)
        XCTAssertEqual(progress.stretchesAhead.count, 2, "inside the first: still drawn")
        progress.advance(to: 400)
        XCTAssertEqual(progress.stretchesAhead.count, 1)
        XCTAssertEqual(progress.stretchesAhead.first?.id, lookingBack.id)
        XCTAssertEqual(progress.stretchesAhead.first?.stretches, progress.cameras[1].stretches)
        progress.advance(to: 1_100)
        XCTAssertTrue(progress.stretchesAhead.isEmpty)
    }

    func testMarkerRelevance() {
        let marks = RouteCameraMarks(route: [1, 2], passed: [1])
        XCTAssertEqual(CameraMarkerRelevance.of(1, marks: marks), .passed)
        XCTAssertEqual(CameraMarkerRelevance.of(2, marks: marks), .onRoute)
        XCTAssertEqual(CameraMarkerRelevance.of(3, marks: marks), .offRoute)
        XCTAssertEqual(CameraMarkerRelevance.of(3, marks: nil), .normal)
        XCTAssertEqual(CameraMarkerRelevance.onRoute.alpha, CameraMarkerRelevance.normal.alpha)
        XCTAssertLessThan(CameraMarkerRelevance.offRoute.alpha, 1)
        XCTAssertLessThan(CameraMarkerRelevance.offRoute.scale, 1)
        XCTAssertLessThan(CameraMarkerRelevance.passed.alpha, CameraMarkerRelevance.offRoute.alpha)
        XCTAssertGreaterThan(CameraMarkerRelevance.onRoute.zPriority, CameraMarkerRelevance.offRoute.zPriority)
    }
}

@MainActor
final class RouteCameraTrackerTests: XCTestCase {

    private final class Store {
        var cameras: [SurveillanceCamera] = []
        var filter = CameraTypeFilter.all
    }

    func testItCountsTheRoutesCamerasAndFollowsTheCar() async {
        let store = Store()
        store.cameras = [lookingBack, farOff]
        let tracker = RouteCameraTracker(storeCameras: { store.cameras }, filter: { store.filter })
        XCTAssertNil(tracker.marks)
        tracker.setRoute(road, seed: [beside])
        await tracker.waitForBuild()
        XCTAssertEqual(tracker.camerasAhead, 2)
        XCTAssertEqual(tracker.marks, RouteCameraMarks(route: [1, 2]))

        tracker.update(traveled: 400, onRoute: true)
        XCTAssertEqual(tracker.camerasAhead, 1)
        XCTAssertEqual(tracker.marks?.passed, [1])

        tracker.update(traveled: 1_100, onRoute: false)
        XCTAssertEqual(tracker.camerasAhead, 1, "off the route nothing is passed")

        tracker.setRoute(nil)
        XCTAssertNil(tracker.marks)
        XCTAssertNil(tracker.camerasAhead)
    }

    /// A fetch or a filter change is noticed on the next fix and the route's
    /// cameras rebuilt, keeping how far the car has come.
    func testAFetchOrFilterChangeRebuildsAndKeepsProgress() async {
        let store = Store()
        let tracker = RouteCameraTracker(storeCameras: { store.cameras }, filter: { store.filter })
        tracker.setRoute(road, seed: [beside])
        await tracker.waitForBuild()
        tracker.update(traveled: 400, onRoute: true)
        XCTAssertEqual(tracker.camerasAhead, 0)

        store.cameras = [lookingBack, speed]
        tracker.update(traveled: 410, onRoute: true)
        await tracker.waitForBuild()
        XCTAssertEqual(tracker.camerasAhead, 2)
        XCTAssertEqual(tracker.marks, RouteCameraMarks(route: [1, 2, 5], passed: [1]))

        store.filter = CameraTypeFilter(alprOnly: true)
        tracker.update(traveled: 420, onRoute: true)
        await tracker.waitForBuild()
        XCTAssertEqual(tracker.camerasAhead, 1)
        XCTAssertEqual(tracker.marks?.route, [1, 2])
    }

    /// Observers rebuild when a camera is passed, not on every fix.
    func testObserversHearOnlyWhenACameraIsPassed() async {
        let tracker = RouteCameraTracker(storeCameras: { [] }, filter: { .all })
        tracker.setRoute(road, seed: [beside, lookingBack])
        await tracker.waitForBuild()

        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = (tracker.marks, tracker.camerasAhead) } onChange: { changed.withLock { $0 = true } }
        tracker.update(traveled: 100, onRoute: true)
        tracker.update(traveled: 200, onRoute: true)
        XCTAssertFalse(changed.withLock { $0 }, "nothing passed")
        tracker.update(traveled: 400, onRoute: true)
        XCTAssertTrue(changed.withLock { $0 })
    }

    /// The tracker's stretches arrive with the build, lose a camera's when
    /// it is passed, and go at once with a new route.
    func testStretchesFollowTheBuildPassesAndNewRoutes() async {
        let tracker = RouteCameraTracker(storeCameras: { [] }, filter: { .all })
        XCTAssertNil(tracker.stretches)
        tracker.setRoute(road, seed: [beside, lookingBack])
        await tracker.waitForBuild()
        XCTAssertEqual(tracker.stretches?.lines.count, 2)

        tracker.update(traveled: 200, onRoute: true)
        XCTAssertEqual(tracker.stretches?.lines.count, 2)
        tracker.update(traveled: 400, onRoute: true)
        XCTAssertEqual(tracker.stretches?.lines.count, 1)

        tracker.setRoute([point(east: 0), point(east: 500)], seed: [beside])
        XCTAssertNil(tracker.stretches, "the old route's stretches lie on the old road")
        XCTAssertNotNil(tracker.marks, "the marks wait for the new build")
        await tracker.waitForBuild()
        XCTAssertEqual(tracker.stretches?.lines.count, 1)
        tracker.setRoute(nil)
        XCTAssertNil(tracker.stretches)
    }

    /// A newer route makes an older build stale.
    func testANewRouteReplacesTheOldOne() async {
        let tracker = RouteCameraTracker(storeCameras: { [] }, filter: { .all })
        tracker.setRoute(road, seed: [beside, lookingBack])
        tracker.setRoute([point(east: 0), point(east: 500)], seed: [beside, lookingBack])
        await tracker.waitForBuild()
        XCTAssertEqual(tracker.marks?.route, [1])
    }
}
