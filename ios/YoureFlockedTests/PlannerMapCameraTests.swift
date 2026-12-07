import CoreLocation
import MapKit
import SwiftUI
import XCTest
@testable import YoureFlocked

/// The Route tab's map after guidance: it is built again, and must come back
/// on the user rather than at MapKit's view of most of the globe. Positions
/// are synthetic offsets from null island.
@MainActor
final class PlannerMapCameraTests: XCTestCase {

    private let here = CLLocationCoordinate2D(latitude: 0.01, longitude: 0.02)

    func testFollowingTheUserFallsBackToTheLastFixAtBrowsingZoom() throws {
        let position = PlannerMapCamera.followingUser(lastKnown: here)
        XCTAssertTrue(position.followsUserLocation)
        let fallback = try XCTUnwrap(position.fallbackPosition?.camera)
        XCTAssertEqual(fallback.centerCoordinate.latitude, here.latitude, accuracy: 1e-9)
        XCTAssertEqual(fallback.centerCoordinate.longitude, here.longitude, accuracy: 1e-9)
        XCTAssertEqual(fallback.distance, PlannerMapCamera.browsingDistance)

        let unknown = PlannerMapCamera.followingUser(lastKnown: nil)
        XCTAssertTrue(unknown.followsUserLocation)
        XCTAssertEqual(unknown.fallbackPosition, .automatic, "no fix yet: as before")
    }

    // MARK: - On a real map

    /// Builds a `Map` the way the Route tab does after guidance (new, no
    /// content, no location fix of its own: the test host has no location
    /// permission) and reads the region MapKit shows.
    private func shownRegion(_ position: MapCameraPosition) async throws -> MKCoordinateRegion {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                                  "the test host's phone scene")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(rootView: Map(position: .constant(position)))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        var mapView: MKMapView?
        for _ in 0..<100 {
            host.view.layoutIfNeeded()
            mapView = Self.find(in: host.view)
            if let mapView, mapView.region.span.latitudeDelta > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(300))
        return try XCTUnwrap(mapView, "no MKMapView under SwiftUI's Map").region
    }

    private static func find(in view: UIView) -> MKMapView? {
        if let map = view as? MKMapView { return map }
        for subview in view.subviews { if let map = find(in: subview) { return map } }
        return nil
    }

    /// The cause: a new map following the user with `.automatic` as the
    /// fallback, and nothing to frame, shows most of the globe.
    func testANewMapWithAnAutomaticFallbackShowsMostOfTheGlobe() async throws {
        let region = try await shownRegion(.userLocation(fallback: .automatic))
        XCTAssertGreaterThan(region.span.latitudeDelta, 20, "a continent or more: \(region.span)")
    }

    /// The fix: the same new map shows where the app last saw the user.
    func testANewMapFollowingTheUserShowsTheLastFix() async throws {
        let region = try await shownRegion(PlannerMapCamera.followingUser(lastKnown: here))
        XCTAssertLessThan(region.span.latitudeDelta, 0.5, "browsing zoom: \(region.span)")
        XCTAssertEqual(region.center.latitude, here.latitude, accuracy: 0.01)
        XCTAssertEqual(region.center.longitude, here.longitude, accuracy: 0.01)
    }
}
