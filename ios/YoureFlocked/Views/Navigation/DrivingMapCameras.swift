import CoreLocation
import MapKit

/// The cameras the phone's driving screen hands its map, by the car map's
/// rule: every loaded camera the phone's map shows (the camera store's,
/// through the user's camera filter), plus the cameras the route was planned
/// against, from which the map draws whatever is in view
/// (`NavigationMapController`). Loading follows the view as on the car: each
/// time the markers are reconciled for a new region, its coverage area is
/// asked of the camera store, which fetches only whole-degree grid cells it
/// hasn't loaded (`CarPlayIdleCameras`).
///
/// The combined array is rebuilt only when either part changes, so the map's
/// comparison stays a buffer check between fetches. Held by the driving
/// screen for the length of a trip; `stop()` ends any coverage request.
@MainActor
final class DrivingMapCameras {

    private let makeSource: @MainActor (CameraStore) -> CarPlayIdleCameras
    private var source: CarPlayIdleCameras?
    private var union = CarPlayMapFeed.CameraUnion()

    /// - Parameter makeSource: the loaded cameras over a store; the camera
    ///   store's own by default. A test seam.
    init(makeSource: @escaping @MainActor (CameraStore) -> CarPlayIdleCameras = { CarPlayIdleCameras(cameraStore: $0) }) {
        self.makeSource = makeSource
    }

    /// The loaded cameras and the route's, without duplicates. `location`
    /// keeps the area around the car loaded, every kilometre.
    func cameras(store: CameraStore, route: [SurveillanceCamera], location: CLLocation?) -> [SurveillanceCamera] {
        let source = self.source ?? makeSource(store)
        self.source = source
        return union.of(source.cameras(near: location), route)
    }

    /// The map now shows `region`: load the cameras for it.
    func visibleRegionChanged(_ region: MKCoordinateRegion) {
        source?.cover(visible: region)
    }

    /// Ends any coverage request; the next `cameras` starts afresh.
    func stop() {
        source?.stop()
        source = nil
    }
}
