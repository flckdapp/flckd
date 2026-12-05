import Foundation
import MapKit

enum DistanceUnits: String, Codable, CaseIterable, Sendable {
    case imperial, metric
    static let storageKey = "useMetric"

    static func selected(_ defaults: UserDefaults = .standard) -> Self {
        defaults.bool(forKey: storageKey) ? .metric : .imperial
    }

    var formatterUnits: MKDistanceFormatter.Units { self == .metric ? .metric : .imperial }

    /// The distance to the next turn as the Live Activity draws it ("5.9 mi",
    /// "350 ft"). One function for the widget's text and for the app's
    /// decision whether a new distance is worth an update, so the two can't
    /// round differently.
    func turnDistanceText(_ meters: Double) -> String {
        let formatter = MKDistanceFormatter()
        formatter.unitStyle = .abbreviated
        formatter.units = formatterUnits
        return formatter.string(fromDistance: max(0, meters))
    }
}
