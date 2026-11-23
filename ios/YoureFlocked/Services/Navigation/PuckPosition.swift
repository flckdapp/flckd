import CoreLocation
@preconcurrency import FerrostarCoreFFI

/// Which position the driving map shows.
///
/// Ferrostar reports the car snapped to the route until it is more than
/// `maxAcceptableDeviation` (50 m) away, and snaps the course to the route as
/// well. Drive straight where the route turns and the snapped position slides
/// down the turn for several seconds before the deviation fires. The map uses
/// the raw fix as soon as it clearly disagrees with the route, so the puck
/// goes where the car goes. Rerouting is unaffected: Ferrostar still decides
/// when the car is off route.
enum PuckPosition {
    /// Raw fixes worse than this are too noisy to overrule the snap.
    static let maxAccuracy: Double = 20
    /// Below this speed the raw course is unreliable (stoplights, creeping).
    static let minSpeed: Double = 3
    /// Raw and snapped positions further apart than this disagree.
    static let maxSeparation: Double = 15
    /// A raw course this far from the snapped (route) course disagrees, once
    /// the two positions are at least `minSeparationForCourse` apart.
    static let maxCourseDifference: Double = 40
    static let minSeparationForCourse: Double = 8

    struct Choice {
        let location: UserLocation
        /// False when the map should move straight to the fix rather than
        /// animate along the route line.
        let followsRoute: Bool
    }

    static func choose(raw: UserLocation, snapped: UserLocation, deviated: Bool) -> Choice {
        if deviated { return Choice(location: raw, followsRoute: false) }
        guard raw.horizontalAccuracy >= 0, raw.horizontalAccuracy <= maxAccuracy,
              let speed = raw.speed?.value, speed >= minSpeed else {
            return Choice(location: snapped, followsRoute: true)
        }
        let separation = CLLocation(latitude: raw.coordinates.lat, longitude: raw.coordinates.lng)
            .distance(from: CLLocation(latitude: snapped.coordinates.lat, longitude: snapped.coordinates.lng))
        if separation > maxSeparation { return Choice(location: raw, followsRoute: false) }
        if separation >= minSeparationForCourse,
           let rawCourse = raw.courseOverGround?.degrees, let routeCourse = snapped.courseOverGround?.degrees,
           angle(Double(rawCourse), Double(routeCourse)) > maxCourseDifference {
            return Choice(location: raw, followsRoute: false)
        }
        return Choice(location: snapped, followsRoute: true)
    }

    static func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }
}
