import CoreLocation
import MapKit
import XCTest
@testable import YoureFlocked

/// How a nearby category becomes a MapKit request, and how results are
/// ordered. Positions are synthetic, near null island.
final class PlaceCategoryTests: XCTestCase {

    private static let center = CLLocationCoordinate2D(latitude: 0.01, longitude: 0.02)

    func testEveryCategoryAsksForItsOwnPointsOfInterestAroundTheDriver() {
        for category in PlaceCategory.allCases {
            let request = category.request(around: Self.center)
            XCTAssertEqual(request.naturalLanguageQuery, category.query)
            XCTAssertEqual(request.resultTypes, .pointOfInterest, "places, not addresses")
            XCTAssertEqual(request.regionPriority, .required, "results stay inside the region")
            XCTAssertEqual(request.region.center.latitude, Self.center.latitude, accuracy: 1e-9)
            XCTAssertEqual(request.region.center.longitude, Self.center.longitude, accuracy: 1e-9)
            // The region is the category's square: its span in degrees of
            // latitude, about 111 km each.
            XCTAssertEqual(request.region.span.latitudeDelta * 111_000, category.searchSpanMeters,
                           accuracy: category.searchSpanMeters * 0.02)
            let filter = request.pointOfInterestFilter
            XCTAssertNotNil(filter)
            for included in category.pointOfInterestCategories {
                XCTAssertTrue(filter?.includes(included) ?? false, "\(category) includes \(included.rawValue)")
            }
            XCTAssertFalse(filter?.includes(.hospital) ?? true, "\(category) excludes unrelated places")
        }
    }

    func testCategoryMapping() {
        XCTAssertEqual(PlaceCategory.gas.pointOfInterestCategories, [.gasStation])
        XCTAssertEqual(PlaceCategory.coffee.pointOfInterestCategories, [.cafe])
        XCTAssertEqual(PlaceCategory.parking.pointOfInterestCategories, [.parking])
        XCTAssertEqual(PlaceCategory.evCharging.pointOfInterestCategories, [.evCharger])
        XCTAssertTrue(PlaceCategory.food.pointOfInterestCategories.contains(.restaurant))
        XCTAssertLessThan(PlaceCategory.parking.searchSpanMeters, PlaceCategory.gas.searchSpanMeters,
                          "parking is wanted close by")
        XCTAssertEqual(Set(PlaceCategory.allCases.map(\.title)).count, PlaceCategory.allCases.count)
    }

    func testPlacesAreNearestFirstCappedAndNamed() {
        func item(_ name: String, _ meters: Double) -> MKMapItem {
            let item = MKMapItem(location: CLLocation(latitude: meters / 111_320, longitude: 0), address: nil)
            item.name = name
            return item
        }
        let origin = CLLocation(latitude: 0, longitude: 0)
        let places = NearbyPlace.sorted([item("C", 3000), item("A", 100), item("", 20), item("B", 900)],
                                        from: origin, limit: 2)
        XCTAssertEqual(places.map(\.name), ["A", "B"], "items with an empty name are dropped")
        XCTAssertEqual(places[0].distanceMeters, 100, accuracy: 1)
        XCTAssertEqual(places[0].subtitle, "")
        XCTAssertTrue(NearbyPlace.sorted([item("A", 1)], from: origin, limit: 0).isEmpty)
    }
}
