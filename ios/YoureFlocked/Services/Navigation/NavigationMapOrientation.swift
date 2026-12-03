import Foundation

/// Which way the driving map faces while it follows the car.
///
/// Heading-up is the 3D view that turns with the car, tilted 45 degrees.
/// North-up is the flat 2D view with north at the top; the puck turns
/// instead of the map. Apple Maps and Google Maps on CarPlay offer the same
/// pair behind a compass button.
///
/// CarPlay reads and writes the choice under `storageKey`. The phone's
/// driving screen stays heading-up for now and doesn't read it; the key is
/// there for it to adopt.
enum NavigationMapOrientation: String, CaseIterable, Sendable {
    case headingUp
    case northUp

    static let storageKey = "navigationMapOrientation"

    /// The camera tilt while following, in degrees from straight down.
    var followPitch: Double {
        switch self {
        case .headingUp: return 45
        case .northUp: return 0
        }
    }

    /// The camera heading while following a car travelling `course`.
    func followHeading(course: Double) -> Double {
        switch self {
        case .headingUp: return course
        case .northUp: return 0
        }
    }

    var toggled: NavigationMapOrientation {
        switch self {
        case .headingUp: return .northUp
        case .northUp: return .headingUp
        }
    }

    /// The saved choice; heading-up if none or unreadable.
    static func stored(_ defaults: UserDefaults = .standard) -> NavigationMapOrientation {
        defaults.string(forKey: storageKey).flatMap(NavigationMapOrientation.init(rawValue:)) ?? .headingUp
    }

    func store(_ defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}
