@preconcurrency import FerrostarCoreFFI

/// Which way the driving map's arrow points.
///
/// The arrow shows the direction of travel: course over ground, which Apple
/// describes as "independent of the device's physical orientation". The
/// compass (`CLHeading`, where the phone faces) never reaches it, so a phone
/// in a pocket or turned in its mount can't turn the arrow.
///
/// A course from the route (Ferrostar snaps it to the route's bearing at the
/// snapped point, and gives it no accuracy) always counts, stopped or not. A
/// raw fix's course counts only when Core Location vouches for it: an
/// accuracy within `maxCourseAccuracy` (Apple: the course is "plus or minus
/// the specified number degrees"), at `minSpeed` or more when the fix has a
/// speed. Otherwise the map keeps the last course that counted, and with none
/// yet shows no direction at all. This happens at the start of a drive and
/// whenever GPS is weak, when Core Location reports courses it is unsure of.
enum PuckHeading {
    /// Degrees either way. A raw course less certain than this is ignored.
    static let maxCourseAccuracy: Double = 30
    /// Metres per second. Below this, creeping or stopped, a raw course is
    /// ignored however certain it claims to be.
    static let minSpeed: Double = 2

    /// The course to point along, or nil to keep the last one.
    static func course(of location: UserLocation, onRoute: Bool) -> Double? {
        guard let course = location.courseOverGround else { return nil }
        if onRoute, course.accuracy == nil { return Double(course.degrees) }
        guard let accuracy = course.accuracy, Double(accuracy) <= maxCourseAccuracy else { return nil }
        if let speed = location.speed?.value, speed < minSpeed { return nil }
        return Double(course.degrees)
    }
}
