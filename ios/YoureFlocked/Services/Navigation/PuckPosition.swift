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
        guard canOverrule(raw) else { return Choice(location: snapped, followsRoute: true) }
        let apart = separation(raw, snapped)
        if apart > maxSeparation { return Choice(location: raw, followsRoute: false) }
        if apart >= minSeparationForCourse,
           let rawCourse = raw.courseOverGround?.degrees, let routeCourse = snapped.courseOverGround?.degrees,
           angle(Double(rawCourse), Double(routeCourse)) > maxCourseDifference {
            return Choice(location: raw, followsRoute: false)
        }
        return Choice(location: snapped, followsRoute: true)
    }

    /// Once the raw fix is shown, the snap takes back over only when the raw
    /// fix is within this distance of it.
    static let returnSeparation: Double = 10

    /// `choose` over a run of fixes, with hysteresis. Without it, GPS noise
    /// either side of `maxSeparation` (a road beside the route line) swapped
    /// the puck between the snapped point and the raw fix on every fix, and
    /// the map moves straight to the new position on each swap. Showing the
    /// raw fix, it keeps doing so until the fix is back within
    /// `returnSeparation` of the snap. Poor accuracy, low speed and
    /// Ferrostar's deviation are judged as by `choose`.
    struct Tracker {
        private var showingRaw = false

        mutating func choose(raw: UserLocation, snapped: UserLocation, deviated: Bool) -> Choice {
            var choice = PuckPosition.choose(raw: raw, snapped: snapped, deviated: deviated)
            if choice.followsRoute, showingRaw, !deviated, PuckPosition.canOverrule(raw),
               PuckPosition.separation(raw, snapped) > PuckPosition.returnSeparation {
                choice = Choice(location: raw, followsRoute: false)
            }
            showingRaw = !choice.followsRoute
            return choice
        }
    }

    /// Whether a raw fix is good enough to overrule the snap at all.
    static func canOverrule(_ raw: UserLocation) -> Bool {
        guard raw.horizontalAccuracy >= 0, raw.horizontalAccuracy <= maxAccuracy,
              let speed = raw.speed?.value else { return false }
        return speed >= minSpeed
    }

    static func separation(_ a: UserLocation, _ b: UserLocation) -> Double {
        CLLocation(latitude: a.coordinates.lat, longitude: a.coordinates.lng)
            .distance(from: CLLocation(latitude: b.coordinates.lat, longitude: b.coordinates.lng))
    }

    static func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }
}
