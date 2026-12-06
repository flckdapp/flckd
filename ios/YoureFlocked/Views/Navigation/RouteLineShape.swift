import CoreLocation

/// The points the driving map hands MapKit for a route line.
///
/// MapKit's vector drawing of a polyline on the standard map can leave out
/// the segments either side of a vertex that bends the line only about one
/// to two metres sideways, when that part of the line is in the far half of
/// a tilted map at highway zoom. Valhalla's shapes have such vertices along
/// straight streets, and joining Ferrostar's steps repeats every maneuver
/// point, so the line could stop at a corner and only resume farther along
/// the new street. A vertex bent by three quarters of a metre or less, or by
/// two metres or more, drew correctly in every test.
///
/// So the line is simplified first (Douglas–Peucker): any vertex within
/// `tolerance` of the line through the points kept either side of it is
/// dropped, and so are repeated points. Every corner and curve that bends
/// the road by more than the tolerance stays, and every point of the route
/// stays within the tolerance of the drawn line, so it still follows the
/// road and never cuts across a block.
enum RouteLineShape {

    /// Metres. Above the one-to-two-metre bends MapKit mis-draws, and well
    /// inside a road's width.
    static let tolerance = 2.0

    static func drawable(_ points: [CLLocationCoordinate2D], tolerance: Double = tolerance) -> [CLLocationCoordinate2D] {
        var unique: [CLLocationCoordinate2D] = []
        unique.reserveCapacity(points.count)
        for point in points where unique.last.map({ $0.latitude != point.latitude || $0.longitude != point.longitude }) ?? true {
            unique.append(point)
        }
        guard unique.count > 2 else { return unique }

        // Metres on a plane tangent at the first point: exact enough over a
        // route's length for a two-metre test.
        let origin = unique[0]
        let metresPerDegreeLatitude = 111_132.0
        let metresPerDegreeLongitude = 111_320.0 * cos(origin.latitude * .pi / 180)
        let xy = unique.map { point in
            ((point.longitude - origin.longitude) * metresPerDegreeLongitude,
             (point.latitude - origin.latitude) * metresPerDegreeLatitude)
        }

        var keep = [Bool](repeating: false, count: unique.count)
        keep[0] = true
        keep[unique.count - 1] = true
        var ranges = [(0, unique.count - 1)]
        while let (start, end) = ranges.popLast() {
            guard end > start + 1 else { continue }
            var farthest = -1.0
            var index = start
            for i in (start + 1)..<end {
                let d = distance(from: xy[i], toSegment: xy[start], xy[end])
                if d > farthest { farthest = d; index = i }
            }
            guard farthest > tolerance else { continue }
            keep[index] = true
            ranges.append((start, index))
            ranges.append((index, end))
        }
        return unique.indices.compactMap { keep[$0] ? unique[$0] : nil }
    }

    /// Metres from `p` to the segment `a`–`b`.
    static func distance(from p: (Double, Double), toSegment a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dx = b.0 - a.0, dy = b.1 - a.1
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared > 0 ? max(0, min(1, ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / lengthSquared)) : 0
        return hypot(p.0 - (a.0 + t * dx), p.1 - (a.1 + t * dy))
    }
}
