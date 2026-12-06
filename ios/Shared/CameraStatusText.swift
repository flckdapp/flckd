import Foundation

/// How the Live Activity and the CarPlay Dashboard card word the cameras
/// within the alert radius. Shared with the widget target so both say the
/// same thing.
///
/// With none in range they name the radius, so "none" reads as "none this
/// close" rather than "none anywhere": "None within 650 ft". The radius is
/// rounded the way Settings' Alert Radius slider shows it, to 50 ft or 25 m,
/// so the card names the same distance the user picked.
enum CameraStatusText {

    /// "3 cameras nearby", "1 camera nearby".
    static func nearby(_ count: Int) -> String {
        "\(count) camera\(count == 1 ? "" : "s") nearby"
    }

    /// "None within 650 ft", "None within 200 m"; nil without a usable radius
    /// (a payload from a build that didn't send one), where callers keep
    /// their old wording.
    static func noneWithin(_ radiusMeters: Double?, units: DistanceUnits) -> String? {
        radius(radiusMeters, units: units).map { "None within \($0)" }
    }

    /// The alert radius as Settings' slider labels it: feet in 50 ft steps or
    /// metres in 25 m steps, never below one step; miles or kilometres to a
    /// tenth past a mile or a kilometre, which the slider never reaches.
    static func radius(_ meters: Double?, units: DistanceUnits) -> String? {
        guard let meters, meters.isFinite, meters > 0 else { return nil }
        switch units {
        case .imperial:
            let feet = meters / 0.3048
            if feet >= 5280 { return String(format: "%.1f mi", feet / 5280) }
            let rounded = max(50, Int((feet / 50).rounded()) * 50)
            return rounded >= 1000 ? "\(rounded / 1000),\(String(format: "%03d", rounded % 1000)) ft" : "\(rounded) ft"
        case .metric:
            if meters >= 1000 { return String(format: "%.1f km", meters / 1000) }
            return "\(max(25, Int((meters / 25).rounded()) * 25)) m"
        }
    }
}
