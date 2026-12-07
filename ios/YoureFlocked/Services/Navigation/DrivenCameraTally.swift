import CoreLocation
import Foundation

/// The cameras a trip actually drove through the view of: the arrival
/// summary's "N cameras could see you" and its per-type counts.
///
/// It counts by the route rule (`RouteCameraCount`: within 35 m at a point
/// inside the camera's view), the rule behind the route card, the route
/// choices, the cameras-left count and the coloured stretches, so the
/// summary agrees with what the map showed the car driving past. It is
/// measured on the path the car drove, one segment per position, so a
/// reroute or driving off the route counts what was really passed.
///
/// Spoken warnings keep their stricter rule (`CameraObservability`, which
/// also needs the car to travel along the road the camera watches). The
/// summary used to count by that rule too, so a route through intersection
/// cameras, whose views cross the road rather than run along it, ended with
/// "No cameras could see you" and those cameras counted as avoided.
///
/// Cheap per position: cameras sit in a grid of small cells, and each new
/// segment is checked only against the cameras in the cells it crosses.
struct DrivenCameraTally {

    /// Positions further apart than this aren't joined (a gap in fixes, a
    /// tunnel): a straight line across it would pass cameras the car didn't.
    static let maximumGap: CLLocationDistance = 250
    /// Fixes less precise than this are skipped; the route rule's radius is
    /// 35 m. The next good fix joins the last good one.
    static let maximumAccuracy: CLLocationAccuracy = 35
    /// Grid cell size in degrees, about 220 m of latitude.
    static let cell = 0.002

    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    let filter: CameraTypeFilter
    private(set) var seen: [Int64: SurveillanceCamera] = [:]
    private var grid: [Cell: [SurveillanceCamera]] = [:]
    private var known = Set<Int64>()
    private var last: CLLocationCoordinate2D?

    init(filter: CameraTypeFilter) {
        self.filter = filter
    }

    var seenIDs: Set<Int64> { Set(seen.keys) }
    var count: Int { seen.count }
    var alprCount: Int { seen.values.filter { $0.surveillanceType == .alpr }.count }
    var speedCount: Int { seen.values.filter { $0.surveillanceType == .speedCamera }.count }
    var otherCount: Int { count - alprCount - speedCount }

    /// Adds cameras the trip has come to know of (its planning set, the
    /// store's, a reroute's); ones already known are ignored.
    mutating func add(cameras: [SurveillanceCamera]) {
        for camera in cameras where filter.allows(camera) && known.insert(camera.id).inserted {
            grid[Self.cell(camera.coordinate), default: []].append(camera)
        }
    }

    /// The car is at `position`.
    mutating func drive(to position: CLLocationCoordinate2D, accuracy: CLLocationAccuracy) {
        guard CLLocationCoordinate2DIsValid(position), accuracy >= 0, accuracy <= Self.maximumAccuracy else { return }
        defer { last = position }
        guard let last, CameraExposureGeometry.distance(last, position) <= Self.maximumGap else { return }
        let segment = [last, position]
        for camera in candidates(near: last, position) where seen[camera.id] == nil {
            if RouteCameraCount.counts(camera, path: segment) { seen[camera.id] = camera }
        }
    }

    private func candidates(near a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> [SurveillanceCamera] {
        // The segment's box, widened by the rule's radius: at most a few
        // cells, as segments are at most `maximumGap` long.
        let margin = RouteCameraCount.radiusMeters / 110_000
        let lonMargin = margin / max(0.01, cos(a.latitude * .pi / 180))
        let low = Self.cell(CLLocationCoordinate2D(latitude: min(a.latitude, b.latitude) - margin,
                                                   longitude: min(a.longitude, b.longitude) - lonMargin))
        let high = Self.cell(CLLocationCoordinate2D(latitude: max(a.latitude, b.latitude) + margin,
                                                    longitude: max(a.longitude, b.longitude) + lonMargin))
        var found: [SurveillanceCamera] = []
        for x in low.x...high.x {
            for y in low.y...high.y { found += grid[Cell(x: x, y: y)] ?? [] }
        }
        return found
    }

    private static func cell(_ coordinate: CLLocationCoordinate2D) -> Cell {
        Cell(x: Int((coordinate.longitude / cell).rounded(.down)), y: Int((coordinate.latitude / cell).rounded(.down)))
    }
}
