import MapKit
import XCTest
@testable import YoureFlocked

/// The route line is drawn at MapKit's above-roads level, below labels, so
/// street names stay readable over it, and it stays one whole line through
/// a turn and a step advance.
@MainActor
final class NavigationMapRouteLineTests: XCTestCase {

    // Synthetic geometry near null island: north to a corner, then left.
    private let corner = CLLocationCoordinate2D(latitude: 0.002, longitude: 0.001)
    private var approach: [CLLocationCoordinate2D] {
        [CLLocationCoordinate2D(latitude: 0, longitude: 0.001),
         CLLocationCoordinate2D(latitude: 0.001, longitude: 0.001),
         corner]
    }
    private var turn: [CLLocationCoordinate2D] {
        [corner,
         CLLocationCoordinate2D(latitude: 0.002, longitude: 0),
         CLLocationCoordinate2D(latitude: 0.002, longitude: -0.001)]
    }

    private func guided(_ geometry: [CLLocationCoordinate2D], car: CLLocationCoordinate2D) -> NavigationSnapshot {
        var snapshot = NavigationSnapshot.idle(location: CLLocation(latitude: car.latitude, longitude: car.longitude))
        snapshot.remainingGeometry = geometry
        snapshot.motionGeometry = geometry
        snapshot.isOnRoute = true
        return snapshot
    }

    /// Approaching the corner, then just past it once the step advances, the
    /// line and its casing stay below labels. Ending guidance removes them.
    func testRouteLineIsDrawnBelowLabelsThroughATurn() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertEqual(NavigationMapController.routeOverlayLevel, .aboveRoads)

        // Ferrostar's remaining steps, joined: the corner appears twice.
        let approaching = CLLocationCoordinate2D(latitude: 0.0017, longitude: 0.001)
        controller.update(guided(approach + turn, car: approaching))
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 2)

        // The step advanced: the remaining route now starts at the corner.
        let pastCorner = CLLocationCoordinate2D(latitude: 0.002, longitude: 0.0009)
        controller.update(guided(turn, car: pastCorner))
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 2)

        controller.update(.idle(location: CLLocation(latitude: pastCorner.latitude, longitude: pastCorner.longitude)))
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 0)
    }

    /// A trip preview's route (CarPlay) goes through the same path.
    func testPreviewRouteIsDrawnBelowLabels() {
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false, camerasInView: true))
        defer { controller.stop() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 480)
        var preview = NavigationSnapshot.idle(location: nil)
        preview.remainingGeometry = approach + turn.dropFirst()
        controller.update(preview)
        XCTAssertEqual(controller.routeOverlayCounts.aboveLabels, 0)
        XCTAssertEqual(controller.routeOverlayCounts.aboveRoads, 2)
    }
}
