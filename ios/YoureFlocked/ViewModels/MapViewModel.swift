import Foundation
import SwiftUI
import MapKit
import CoreLocation
import UIKit


// MARK: - Map View Model

/// Drives the main map view: camera position, visible region, filtering,
/// clustering and fetch triggers. Proximity alerting lives in
/// `ProximityAlertEngine` at app scope, because it has to keep working when
/// the map isn't on screen.
@Observable @MainActor
final class MapViewModel {

    // MARK: - Map State

    // Automatic framing depends on annotations, but viewport culling and
    // clustering depend on framing. Without a location fix those two inputs
    // chase each other indefinitely. A fixed world fallback breaks the cycle.
    static var locationFallback: MapCameraPosition { .rect(.world) }
    var cameraPosition: MapCameraPosition = .userLocation(followsHeading: true, fallback: locationFallback)
    var visibleRegion: MKCoordinateRegion?
    var selectedCamera: SurveillanceCamera?
    var showCameraDetail: Bool = false
    var mapHeading: Double = 0

    enum FollowMode: String {
        case off
        case follow          // north-up, centers on user
        case followHeading   // rotates map to heading, like Apple Maps driving
    }

    var followMode: FollowMode {
        if cameraPosition.followsUserHeading { return .followHeading }
        if cameraPosition == .userLocation(fallback: Self.locationFallback) { return .follow }
        return .off
    }

    var isFollowingUser: Bool { followMode != .off }

    // MARK: - Computed

    /// Cameras the user's type filter lets through.
    func filteredCameras(from allCameras: [SurveillanceCamera], filter: CameraTypeFilter) -> [SurveillanceCamera] {
        allCameras.filter(filter.allows)
    }

    /// A rolled-up group of nearby cameras, shown as a numbered badge
    /// when too many individual markers would be on screen at once.
    typealias CameraCluster = CameraMapContent.Cluster

    /// What the map should draw: individual cameras, clusters, or a mix.
    typealias MapAnnotationContent = CameraMapContent.Content

    /// Cameras/clusters that should actually be rendered: filtered, culled
    /// to the visible region (with margin), and clustered past the threshold
    /// (`CameraMapContent`, shared with the CarPlay map).
    func annotationContent(from allCameras: [SurveillanceCamera], filter: CameraTypeFilter) -> MapAnnotationContent {
        CameraMapContent.content(cameras: filteredCameras(from: allCameras, filter: filter), region: visibleRegion)
    }

    /// Tap on a cluster badge: zoom in far enough to break it apart.
    func zoomTo(_ cluster: CameraCluster) {
        withAnimation(.smooth(duration: 0.45)) {
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: cluster.coordinate,
                    span: MKCoordinateSpan(
                        latitudeDelta: cluster.spanLat,
                        longitudeDelta: cluster.spanLon
                    )
                )
            )
        }
    }

    // MARK: - Region-based Fetching

    /// Called when the visible map region changes. Determines if we need to fetch new data.
    func onRegionChange(
        region: MKCoordinateRegion,
        cameraStore: CameraStore,
        currentLocation: CLLocation?
    ) async {
        visibleRegion = region

        // Around the map centre (the user may be panning), scaled with the
        // visible span and capped at 40 km (`CameraMapContent.coverageArea`).
        await cameraStore.fetchCameras(covering: CameraMapContent.coverageArea(for: region,
                                                                              minimumRadiusKm: cameraStore.fetchRadiusKm))
    }

    // MARK: - Location Tracking

    func cycleFollowMode() {
        withAnimation(.smooth(duration: 0.5)) {
            switch followMode {
            case .off:
                cameraPosition = .userLocation(fallback: Self.locationFallback)
            case .follow:
                cameraPosition = .userLocation(followsHeading: true, fallback: Self.locationFallback)
            case .followHeading:
                // Keep the current view when leaving follow mode. `.automatic`
                // frames every annotation, which zooms far out after a long
                // pan session.
                if let region = visibleRegion {
                    cameraPosition = .region(region)
                } else {
                    cameraPosition = Self.locationFallback
                }
            }
        }
    }


    // MARK: - Camera Selection

    func selectCamera(_ camera: SurveillanceCamera) {
        selectedCamera = camera
        showCameraDetail = true
        cameraPosition = .region(MKCoordinateRegion(
            center: camera.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
        ))
    }
}
