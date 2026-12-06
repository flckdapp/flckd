import CoreLocation
import MapKit

/// Which camera markers a map draws for a region, and which area it loads
/// cameras for. The phone's main map (`MapViewModel`) and the CarPlay map
/// (`NavigationMapController` in its visible-region mode) share these rules.
///
/// Markers are the cameras inside the visible region plus a margin, so they
/// don't pop in at the edge. Past `clusterThreshold` the padded region is cut
/// into a grid and each non-empty cell becomes one numbered badge, so a
/// zoomed-out view never adds thousands of annotations.
enum CameraMapContent {

    /// Above this many cameras in the padded region, cluster. Rendering
    /// thousands of individual annotation views makes the map unresponsive.
    static let clusterThreshold = 600
    /// Half-span multiplier for the padded region: 0.65 is the half span
    /// (0.5) plus a 15% margin on each side, 30% in all.
    static let paddingFactor = 0.65
    /// Grid for clustering the padded region.
    static let clusterColumns = 9.0
    static let clusterRows = 14.0
    /// Largest coverage radius around the region's centre, so a
    /// continent-wide view asks for at most four whole-degree cells around it.
    static let maximumCoverageRadiusKm = 40.0

    /// A rolled-up group of nearby cameras, shown as a numbered badge.
    struct Cluster: Identifiable, Equatable {
        let id: String
        let latitude: Double
        let longitude: Double
        let count: Int
        let spanLat: Double
        let spanLon: Double

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    /// What the map should draw: individual cameras, or clusters.
    struct Content {
        var cameras: [SurveillanceCamera] = []
        var clusters: [Cluster] = []
    }

    /// Whether `coordinate` lies in `region` padded by `paddingFactor`.
    static func contains(_ region: MKCoordinateRegion, padded coordinate: CLLocationCoordinate2D) -> Bool {
        abs(coordinate.latitude - region.center.latitude) <= region.span.latitudeDelta * paddingFactor
            && abs(coordinate.longitude - region.center.longitude) <= region.span.longitudeDelta * paddingFactor
    }

    /// The cameras or clusters to draw for `region`. With no region yet, the
    /// first `threshold` cameras.
    static func content(cameras: [SurveillanceCamera], region: MKCoordinateRegion?,
                        threshold: Int = clusterThreshold) -> Content {
        guard let region else {
            return Content(cameras: Array(cameras.prefix(threshold)))
        }
        let padLat = region.span.latitudeDelta * paddingFactor
        let padLon = region.span.longitudeDelta * paddingFactor
        let center = region.center
        let inView = cameras.filter {
            abs($0.latitude - center.latitude) <= padLat &&
            abs($0.longitude - center.longitude) <= padLon
        }
        if inView.count <= threshold {
            return Content(cameras: inView)
        }

        // Each non-empty cell becomes one badge at the centroid of its cameras.
        let cellLon = max((padLon * 2) / clusterColumns, 1e-6)
        let cellLat = max((padLat * 2) / clusterRows, 1e-6)
        let minLat = center.latitude - padLat
        let minLon = center.longitude - padLon

        var buckets: [Int: (latSum: Double, lonSum: Double, count: Int)] = [:]
        for camera in inView {
            let col = Int((camera.longitude - minLon) / cellLon)
            let row = Int((camera.latitude - minLat) / cellLat)
            let key = row &* 10_000 &+ col
            var bucket = buckets[key] ?? (0, 0, 0)
            bucket.latSum += camera.latitude
            bucket.lonSum += camera.longitude
            bucket.count += 1
            buckets[key] = bucket
        }

        let clusters = buckets.map { key, bucket in
            Cluster(
                id: "cluster-\(key)",
                latitude: bucket.latSum / Double(bucket.count),
                longitude: bucket.lonSum / Double(bucket.count),
                count: bucket.count,
                spanLat: cellLat * 2.5,
                spanLon: cellLon * 2.5
            )
        }
        return Content(clusters: clusters)
    }

    /// Most suspected-location dots a map draws at once.
    static let suspectedLimit = 300

    /// The suspected locations to draw for `region`: those in the padded
    /// region, as for cameras, and past `limit` the ones nearest its centre,
    /// so a zoomed-out view doesn't add thousands of dots.
    static func suspected(_ locations: [SuspectedLocation], region: MKCoordinateRegion,
                          limit: Int = suspectedLimit) -> [SuspectedLocation] {
        let inView = locations.filter { contains(region, padded: $0.coordinate) }
        guard inView.count > limit else { return inView }
        let center = region.center
        let scale = cos(center.latitude * .pi / 180)
        func distance(_ location: SuspectedLocation) -> Double {
            let dx = (location.longitude - center.longitude) * scale, dy = location.latitude - center.latitude
            return dx * dx + dy * dy
        }
        return Array(inView.sorted { distance($0) < distance($1) }.prefix(limit))
    }

    /// Whether markers drawn for `old` need redrawing for `new`: the centre
    /// has moved past half the drawn margin (0.15 of the span each side), or
    /// the span changed by more than a fifth. Smaller moves stay inside what
    /// was already drawn.
    static func needsRecull(from old: MKCoordinateRegion?, to new: MKCoordinateRegion) -> Bool {
        guard let old else { return true }
        let shift = (paddingFactor - 0.5) / 2
        if abs(new.center.latitude - old.center.latitude) > old.span.latitudeDelta * shift { return true }
        if abs(new.center.longitude - old.center.longitude) > old.span.longitudeDelta * shift { return true }
        let ratio = new.span.latitudeDelta / max(old.span.latitudeDelta, 1e-9)
        return ratio > 1.2 || ratio < 1 / 1.2
    }

    /// The area to load cameras for when a map shows `region`: a square
    /// around its centre with a radius scaled to the visible span, at least
    /// `minimumRadiusKm` (the store's fetch radius) and at most
    /// `maximumCoverageRadiusKm`. The store loads the whole-degree cells this
    /// touches (`CameraStore.fetchCameras(covering:)`).
    static func coverageArea(for region: MKCoordinateRegion, minimumRadiusKm: Double) -> BoundingBox {
        let center = region.center
        let latKm = region.span.latitudeDelta * 111.0
        let lonKm = region.span.longitudeDelta * 111.0 * cos(center.latitude * .pi / 180)
        let radiusKm = min(max(max(latKm, lonKm) * 0.6, minimumRadiusKm), maximumCoverageRadiusKm)
        return BoundingBox.around(center: center, radiusKm: radiusKm)
    }
}
