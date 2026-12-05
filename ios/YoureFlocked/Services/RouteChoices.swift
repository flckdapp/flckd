import CoreLocation
import Foundation

/// Which of the planner's candidate routes are worth offering side by side.
///
/// Progressive avoidance asks the engine for many routes (one request per
/// rung, each with alternates) and keeps them all in a pool; most are the same
/// road found again by a different rung. CarPlay's trip preview shows up to
/// three route choices (Apple's guide, "Preview"), so the pool is cut down in
/// two steps:
///
/// 1. `alternatives` orders the plan's other candidates (`RoutePlan.candidates`)
///    best first and drops those that follow the same roads as one already
///    kept (`distinct`). It runs only when choices are asked for, never on
///    the phone's plan path.
/// 2. `select` picks what to show once each route's cameras have been counted
///    the way the driver sees them (`TripPlanner.camerasAlong`, after fetching
///    cameras along any part of a route outside the boxes already fetched):
///    the planner's own pick first, then only routes that offer something it
///    doesn't, fewer cameras or real time saved.
enum RouteChoices {

    /// Distinct alternatives considered besides the plan's own route. More
    /// than CarPlay shows, so recounting cameras can still reorder them.
    static let maxAlternatives = 6
    /// Route choices per trip in CarPlay's trip preview (Apple's guide: "up
    /// to 3 route choices").
    static let previewLimit = 3

    /// Share of each route's length that must lie along the other for the two
    /// to count as the same route.
    static let sameRouteOverlap = 0.9
    /// Grid cell for comparing routes, in metres. A point counts as on the
    /// other route when the other passes through its cell or a neighbouring
    /// one, so routes within about one to two cells (25 to 50 m) of each other
    /// read as the same road: a frontage road beside a highway, or a carriageway
    /// drawn as two lines.
    static let cellMeters = 25.0
    /// Spacing of the points a route is sampled at, half a cell so no cell
    /// the route crosses is skipped.
    static let sampleMeters = 12.5

    /// An alternative with at least as many cameras as a route already shown
    /// must save at least this much time over it to be shown too.
    static let minimumTimeSaving: Double = 60

    // MARK: - Same route

    struct Cell: Hashable, Sendable {
        let x: Int
        let y: Int
    }

    /// The grid cells a route passes through, sampled every `sampleMeters`
    /// along it, in a flat projection around `origin` (the first route's
    /// start, so every route compared shares one projection).
    struct Footprint: Sendable {
        let samples: [Cell]
        let cells: Set<Cell>
    }

    static func footprint(_ coordinates: [CLLocationCoordinate2D], origin: CLLocationCoordinate2D) -> Footprint {
        let metersPerDegreeLat = 110_540.0
        let metersPerDegreeLon = 111_320.0 * cos(origin.latitude * .pi / 180)
        func project(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
            ((c.longitude - origin.longitude) * metersPerDegreeLon, (c.latitude - origin.latitude) * metersPerDegreeLat)
        }
        func cell(_ p: (x: Double, y: Double)) -> Cell {
            Cell(x: Int((p.x / cellMeters).rounded(.down)), y: Int((p.y / cellMeters).rounded(.down)))
        }
        var samples: [Cell] = []
        guard let first = coordinates.first else { return Footprint(samples: [], cells: []) }
        var previous = project(first)
        samples.append(cell(previous))
        for coordinate in coordinates.dropFirst() {
            let next = project(coordinate)
            let dx = next.x - previous.x, dy = next.y - previous.y
            let length = (dx * dx + dy * dy).squareRoot()
            if length.isFinite, length > 0 {
                let steps = max(1, Int((length / sampleMeters).rounded(.up)))
                for step in 1...steps {
                    let t = Double(step) / Double(steps)
                    let sample = cell((previous.x + dx * t, previous.y + dy * t))
                    if sample != samples.last { samples.append(sample) }
                }
            }
            previous = next
        }
        return Footprint(samples: samples, cells: Set(samples))
    }

    /// The share of `a`'s samples that lie on `b`: in a cell `b` passes
    /// through, or one next to it.
    static func overlap(_ a: Footprint, on b: Footprint) -> Double {
        guard !a.samples.isEmpty else { return 0 }
        var near = 0
        for sample in a.samples {
            var found = false
            search: for dx in -1...1 {
                for dy in -1...1 where b.cells.contains(Cell(x: sample.x + dx, y: sample.y + dy)) {
                    found = true
                    break search
                }
            }
            if found { near += 1 }
        }
        return Double(near) / Double(a.samples.count)
    }

    /// Whether two routes follow the same roads: each lies along the other
    /// for at least `sameRouteOverlap` of its length. A short route that is
    /// part of a long one is not the same route.
    static func isSameRoute(_ a: Footprint, _ b: Footprint) -> Bool {
        overlap(a, on: b) >= sameRouteOverlap && overlap(b, on: a) >= sameRouteOverlap
    }

    /// The first `limit` items, in order, skipping any that follows the same
    /// roads as an item already kept. The first item is always kept, so put
    /// the best first.
    static func distinct<Item>(_ items: [Item], limit: Int,
                                           coordinates: (Item) -> [CLLocationCoordinate2D]) -> [Item] {
        guard limit > 0, let first = items.first,
              let origin = coordinates(first).first else { return Array(items.prefix(min(limit, 1))) }
        var kept: [(item: Item, footprint: Footprint)] = []
        for item in items {
            guard kept.count < limit else { break }
            let footprint = footprint(coordinates(item), origin: origin)
            if kept.contains(where: { isSameRoute($0.footprint, footprint) }) { continue }
            kept.append((item, footprint))
        }
        return kept.map(\.item)
    }

    /// The plan's other candidates that follow different roads from the plan
    /// and from each other, best first by the planner's own score (fewest
    /// cameras it can see, then fastest), at most `limit`.
    static func alternatives(of plan: RoutePlan, limit: Int = maxAlternatives) -> [RoutePlan] {
        let ordered = plan.candidates.enumerated().sorted { a, b in
            let ea = a.element.totalCount - a.element.avoidedCount, eb = b.element.totalCount - b.element.avoidedCount
            return (ea, a.element.route.timeSeconds, a.offset) < (eb, b.element.route.timeSeconds, b.offset)
        }.map(\.element)
        return Array(distinct([plan] + ordered, limit: limit + 1) { $0.route.coordinates }.dropFirst())
    }

    // MARK: - What to show

    /// A route's driver-facing figures.
    struct Score: Equatable, Sendable {
        /// Cameras that can see the route.
        let cameras: Int
        let seconds: Double
    }

    /// Indices of the routes to offer, at most `limit`. Index 0 is the
    /// planner's pick, the route the phone previews, and always comes first.
    /// Another route is offered only if, against every route already
    /// offered, it has fewer cameras or saves at least `minimumTimeSaving`;
    /// a route that is slower and no better for cameras is no choice at all.
    /// The fastest route is considered first so it makes the cut whenever it
    /// qualifies, then the rest by cameras and time.
    static func select(_ scores: [Score], limit: Int = previewLimit) -> [Int] {
        guard !scores.isEmpty, limit > 0 else { return [] }
        var kept = [0]
        let rest = scores.indices.dropFirst()
        let fastest = rest.min { (scores[$0].seconds, $0) < (scores[$1].seconds, $1) }
        let byCameras = rest.sorted { (scores[$0].cameras, scores[$0].seconds, $0) < (scores[$1].cameras, scores[$1].seconds, $1) }
        let order = (fastest.map { [$0] } ?? []) + byCameras.filter { $0 != fastest }
        for index in order where kept.count < limit {
            let candidate = scores[index]
            let offersSomething = kept.allSatisfy { shown in
                let other = scores[shown]
                return candidate.cameras < other.cameras || candidate.seconds <= other.seconds - minimumTimeSaving
            }
            if offersSomething { kept.append(index) }
        }
        return kept
    }
}
