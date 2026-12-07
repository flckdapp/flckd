import MapKit
import SwiftUI

/// The phone's driving map: `NavigationMapController` in SwiftUI.
///
/// Everything the map does lives in the controller, so CarPlay can host the
/// same map without SwiftUI. This only passes the snapshot down and keeps
/// `following` and the controller's follow state in step: setting it true is a
/// Re-center, and the controller sets it false when the driver moves the map.
struct NavigationMotionMap: UIViewControllerRepresentable {
    let snapshot: NavigationSnapshot
    @Binding var following: Bool
    /// Called when the map reconciles its markers for a new region.
    var onVisibleRegionChange: ((MKCoordinateRegion) -> Void)? = nil

    func makeUIViewController(context: Context) -> NavigationMapController {
        NavigationMapController()
    }

    func updateUIViewController(_ controller: NavigationMapController, context: Context) {
        let binding = $following
        controller.onVisibleRegionChange = onVisibleRegionChange
        controller.onFollowingChange = { value in
            // A change requested through the binding reports back the value
            // it already holds; writing it again would modify state during
            // the view update.
            if binding.wrappedValue != value { binding.wrappedValue = value }
        }
        if following != controller.isFollowing {
            if following { controller.recenter() } else { controller.stopFollowing() }
        }
        controller.update(snapshot)
    }

    static func dismantleUIViewController(_ controller: NavigationMapController, coordinator: ()) {
        controller.stop()
    }
}
