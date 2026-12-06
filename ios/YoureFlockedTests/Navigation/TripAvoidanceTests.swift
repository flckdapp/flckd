import CoreLocation
import XCTest
@testable import YoureFlocked

/// The arrival summary's "N avoided": cameras in the trip's starting
/// corridor, after the camera filter, that never saw the car. Positions are
/// synthetic offsets from null island.
final class TripAvoidanceTests: XCTestCase {

    private func camera(_ id: Int64, north: Double, east: Double = 0, type: String? = "ALPR") -> SurveillanceCamera {
        SurveillanceCamera(osmID: id, latitude: north / 111_320, longitude: east / 111_320,
                           tags: type.map { ["surveillance:type": $0] } ?? [:])
    }

    private let start = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    private let end = CLLocationCoordinate2D(latitude: 10_000 / 111_320, longitude: 0)

    /// The planner's corridor: the start-to-destination box padded by its
    /// buffer, as "Avoids N of M" counts it.
    func testTheCorridorIsThePlannersBoxAfterTheCameraFilter() {
        let buffer = ValhallaRoutingService.corridorBufferKm * 1000
        let cameras = [
            camera(1, north: 5_000),                           // on the way
            camera(2, north: 5_000, east: buffer - 100),       // inside the padding
            camera(3, north: 5_000, east: buffer + 500),       // outside it
            camera(4, north: 10_000 + buffer + 500),           // beyond the destination
            camera(5, north: 2_000, type: nil),                // a type the filter hides
        ]
        XCTAssertEqual(TripAvoidance.corridor(cameras: cameras, from: start, to: end, filter: .all), [1, 2, 5])
        XCTAssertEqual(TripAvoidance.corridor(cameras: cameras, from: start, to: end, filter: CameraTypeFilter(alprOnly: true)),
                       [1, 2], "counted as the summary's cameras are, after the filter")
    }

    /// A camera that saw the car is never also avoided, and one met outside
    /// the corridor (a reroute's detour) only counts as seen.
    func testAvoidedIsTheCorridorLessWhatSawTheCar() {
        let corridor: Set<Int64> = [1, 2, 3, 4]
        XCTAssertEqual(TripAvoidance.avoided(corridor: corridor, sawCar: []), 4)
        XCTAssertEqual(TripAvoidance.avoided(corridor: corridor, sawCar: [2, 3]), 2)
        XCTAssertEqual(TripAvoidance.avoided(corridor: corridor, sawCar: [2, 99]), 3, "99 was outside the corridor")
        XCTAssertEqual(TripAvoidance.avoided(corridor: [], sawCar: [1]), 0)
    }
}
