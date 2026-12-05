import CoreLocation
import MapKit

/// The nearby-place searches offered next to destination search: what a
/// driver looks for on the way (Google Maps and Waze on CarPlay offer gas,
/// food and coffee; Apple Maps parking). Shared by the phone's route search
/// and CarPlay's destination list, through `TripPlanner.searchNearby`.
enum PlaceCategory: String, CaseIterable, Identifiable, Sendable {
    case gas, food, coffee, parking, evCharging

    var id: String { rawValue }

    /// Most places a search returns, nearest first. CarPlay shows at most 12
    /// list items while a car limits lists, the same number.
    static let resultLimit = 12

    var title: String {
        switch self {
        case .gas: return "Gas"
        case .food: return "Food"
        case .coffee: return "Coffee"
        case .parking: return "Parking"
        case .evCharging: return "EV Charging"
        }
    }

    /// SF Symbols available since iOS 16.
    var symbolName: String {
        switch self {
        case .gas: return "fuelpump.fill"
        case .food: return "fork.knife"
        case .coffee: return "cup.and.saucer.fill"
        case .parking: return "parkingsign.circle.fill"
        case .evCharging: return "bolt.car.fill"
        }
    }

    /// The text MapKit searches for. It is what a person would type, and it
    /// leaves the device as typed text does (PRIVACY.md).
    var query: String {
        switch self {
        case .gas: return "Gas Station"
        case .food: return "Restaurant"
        case .coffee: return "Coffee"
        case .parking: return "Parking"
        case .evCharging: return "EV Charger"
        }
    }

    /// The MapKit categories results must belong to, so a query like
    /// "Coffee" doesn't return a shop that sells beans.
    var pointOfInterestCategories: [MKPointOfInterestCategory] {
        switch self {
        case .gas: return [.gasStation]
        case .food: return [.restaurant, .bakery]
        case .coffee: return [.cafe]
        case .parking: return [.parking]
        case .evCharging: return [.evCharger]
        }
    }

    /// Width and height of the square searched, in metres, centred on the
    /// driver. Parking is wanted close by; chargers can be further apart.
    var searchSpanMeters: CLLocationDistance {
        switch self {
        case .parking: return 4_000
        case .gas, .food, .coffee: return 16_000
        case .evCharging: return 30_000
        }
    }

    /// The search request around `center`: the category's query, limited to
    /// its MapKit categories and to points of interest inside the region.
    ///
    /// `MKLocalPointsOfInterestRequest` would need no text but searches at
    /// most `MKLocalPointsOfInterestRequest.maxRadius` (2 km, read from the
    /// iOS 27.2 SDK), too small to find fuel outside a town.
    func request(around center: CLLocationCoordinate2D) -> MKLocalSearch.Request {
        let region = MKCoordinateRegion(center: center, latitudinalMeters: searchSpanMeters,
                                        longitudinalMeters: searchSpanMeters)
        let request = MKLocalSearch.Request(naturalLanguageQuery: query, region: region)
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: pointOfInterestCategories)
        request.regionPriority = .required
        return request
    }
}

/// A place a category search found.
struct NearbyPlace: Identifiable {
    let mapItem: MKMapItem
    let name: String
    /// The short address, or empty.
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    /// Straight-line distance from where the search was made.
    let distanceMeters: CLLocationDistance

    var id: String { "\(coordinate.latitude),\(coordinate.longitude),\(name)" }

    /// The usable items as places, nearest to `origin` first, at most `limit`.
    /// Items without a name or a valid coordinate are dropped.
    static func sorted(_ items: [MKMapItem], from origin: CLLocation, limit: Int) -> [NearbyPlace] {
        let places: [NearbyPlace] = items.compactMap { item in
            let location = item.location
            guard let name = item.name, !name.isEmpty, CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
            return NearbyPlace(mapItem: item, name: name, subtitle: item.address?.shortAddress ?? "",
                               coordinate: location.coordinate, distanceMeters: location.distance(from: origin))
        }
        return Array(places.sorted { $0.distanceMeters < $1.distanceMeters }.prefix(max(0, limit)))
    }
}

/// What a category search found.
enum NearbyOutcome {
    case places([NearbyPlace])
    case failed(TripPlanningError)
}
