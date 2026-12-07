import CoreLocation
import MapKit
import SwiftUI

/// Where the Route tab's map looks when it follows the user.
///
/// The Route tab takes its map out of the view hierarchy while guidance runs
/// (the driving screen replaces it) and builds a new one when guidance ends.
/// A new `Map` has no location fix of its own yet, so it starts at the
/// position's fallback. The fallback was `.automatic`, which frames the
/// map's content, and with nothing to frame MapKit shows its default view of
/// most of the globe; a map the user had moved has no region to come back to
/// either. So the map is pointed at the user when guidance ends, with the
/// app's own last fix as the fallback, at the browsing zoom.
enum PlannerMapCamera {

    /// How far above the user the map looks until MapKit finds them itself.
    static let browsingDistance: CLLocationDistance = 2_000

    static func followingUser(lastKnown: CLLocationCoordinate2D?) -> MapCameraPosition {
        guard let lastKnown, CLLocationCoordinate2DIsValid(lastKnown) else { return .userLocation(fallback: .automatic) }
        return .userLocation(fallback: .camera(MapCamera(centerCoordinate: lastKnown, distance: browsingDistance)))
    }
}
