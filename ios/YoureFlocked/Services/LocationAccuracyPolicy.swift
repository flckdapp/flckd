import CoreLocation
import UIKit

/// How accurately the location manager asks Core Location to fix the car.
///
/// The rule Organic Maps uses. Apple says of
/// `kCLLocationAccuracyBestForNavigation`, which "uses additional sensor data
/// to facilitate navigation apps": "use this level of accuracy only while the
/// device is plugged in". So the highest level is asked for only while the
/// phone is charging and something is driving the map (a trip, or a CarPlay
/// screen); a trip on battery gets `kCLLocationAccuracyBest`; anything else
/// keeps the ten-metre level proximity alerting has always used.
///
/// Both higher levels are "available only if isAuthorizedForPreciseLocation
/// is true", and with reduced accuracy any value other than
/// `kCLLocationAccuracyReduced` "has no effect", so without precise location
/// the usual level is kept rather than asking for one that can't apply.
enum LocationAccuracyPolicy {
    static let idle = kCLLocationAccuracyNearestTenMeters

    static func desiredAccuracy(charging: Bool, tripRunning: Bool, carPlayConnected: Bool,
                                preciseLocation: Bool = true) -> CLLocationAccuracy {
        guard preciseLocation else { return idle }
        if charging, tripRunning || carPlayConnected { return kCLLocationAccuracyBestForNavigation }
        if tripRunning { return kCLLocationAccuracyBest }
        return idle
    }

    /// Plugged in: charging, or full on the charger. `.unknown` (battery
    /// monitoring off, or the simulator) counts as on battery.
    static func isPluggedIn(_ state: UIDevice.BatteryState) -> Bool {
        state == .charging || state == .full
    }
}

/// Reports whether the phone is plugged in, now and on every change, from
/// `UIDevice`'s battery state. Battery monitoring is off by default, and the
/// state reads `.unknown` and no change is posted until it is turned on;
/// nothing else in the app reads the battery. Made once, by `AppServices`,
/// for the life of the process; the observer holds only `onChange`.
@MainActor
final class ChargingMonitor {
    private let observer: NSObjectProtocol

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        observer = NotificationCenter.default.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { onChange(LocationAccuracyPolicy.isPluggedIn(UIDevice.current.batteryState)) }
        }
        onChange(LocationAccuracyPolicy.isPluggedIn(device.batteryState))
    }
}
