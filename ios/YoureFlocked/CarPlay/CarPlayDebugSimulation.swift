#if DEBUG
import CarPlay
import CoreLocation
import MapKit
import Observation
import UIKit

/// Debug only: the phone route card's "Simulate drive" box, on the car.
///
/// The rows read and write the same state as the phone's toggle and pickers
/// (`RouteView`): `NavigationSessionController.simulateDrive` and the
/// `DebugDriveSimulationSettings` speed and time keys, so a change on either
/// screen shows on both. The phone's `@AppStorage` follows UserDefaults; this
/// list follows the controller through observation and UserDefaults through
/// its change notification.
///
/// Self-contained so any bar layout can include it: the scene asks
/// `CarPlayNavigationBar` for a `.simulate` button and calls `show(on:)`.
enum CarPlaySimulateList {

    struct Row: Equatable {
        enum Kind: Equatable {
            case toggle
            case speed(Int)
            case multiplier(Int)
        }

        var kind: Kind
        var text: String
        var detail: String?
        var checked: Bool
        var enabled: Bool
    }

    struct Section: Equatable {
        var header: String
        var rows: [Row]
    }

    /// The phone's controls as list sections: the switch (with the phone's
    /// note that changes apply on the next Start), then a row per speed and
    /// per time multiplier with a checkmark on the selected one. As on the
    /// phone, speed and time are disabled while the switch is off.
    static func sections(simulate: Bool, settings: DebugDriveSimulationSettings) -> [Section] {
        [
            Section(header: "Simulation changes apply on next Start.", rows: [
                Row(kind: .toggle, text: "Simulate drive", detail: simulate ? "On" : "Off", checked: simulate, enabled: true),
            ]),
            Section(header: "Speed", rows: DebugDriveSimulationSettings.speeds.map { speed in
                Row(kind: .speed(speed), text: "\(speed) mph", detail: nil, checked: speed == settings.mph, enabled: simulate)
            }),
            Section(header: "Time", rows: DebugDriveSimulationSettings.multipliers.map { multiplier in
                Row(kind: .multiplier(multiplier), text: "\(multiplier)x", detail: nil,
                    checked: multiplier == settings.multiplier, enabled: simulate)
            }),
        ]
    }

    /// Applies a selected row to the shared state.
    @MainActor
    static func select(_ kind: Row.Kind, session: NavigationSessionController, defaults: UserDefaults = .standard) {
        switch kind {
        case .toggle: session.simulateDrive.toggle()
        case .speed(let mph): defaults.set(mph, forKey: DebugDriveSimulationSettings.speedKey)
        case .multiplier(let multiplier): defaults.set(multiplier, forKey: DebugDriveSimulationSettings.timeKey)
        }
    }
}

/// The pushed list template, kept in step with the phone while it is shown.
@MainActor
final class CarPlaySimulateMenu {

    private let session: NavigationSessionController
    private let defaults: UserDefaults
    private weak var template: CPListTemplate?
    private var shownSections: [CarPlaySimulateList.Section] = []
    private var observationGeneration = 0
    private var defaultsObserver: NSObjectProtocol?

    init(session: NavigationSessionController, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
    }

    /// Pushes the list over the map.
    func show(on interfaceController: CPInterfaceController) {
        let template = CPListTemplate(title: "Simulate drive", sections: [])
        self.template = template
        shownSections = []
        refresh()
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        interfaceController.pushTemplate(template, animated: true) { @Sendable _, _ in }
    }

    /// Runs a row's selection as a press on the car would, for the scripted
    /// on-car check.
    func press(_ kind: CarPlaySimulateList.Row.Kind) {
        CarPlaySimulateList.select(kind, session: session, defaults: defaults)
        refresh()
    }

    func stop() {
        observationGeneration += 1
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        template = nil
    }

    private func refresh() {
        guard let template else { return }
        observationGeneration += 1
        let current = observationGeneration
        let simulate = withObservationTracking {
            session.simulateDrive
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == current else { return }
                self.refresh()
            }
        }
        let sections = CarPlaySimulateList.sections(simulate: simulate, settings: .fromDefaults(defaults))
        guard sections != shownSections else { return }
        shownSections = sections
        template.updateSections(sections.map { section in
            CPListSection(items: section.rows.map(item), header: section.header, sectionIndexTitle: nil)
        })
    }

    private func item(_ row: CarPlaySimulateList.Row) -> CPListItem {
        let check = row.checked && row.kind != .toggle
            ? UIImage(systemName: "checkmark")?.withRenderingMode(.alwaysTemplate) : nil
        let item = CPListItem(text: row.text, detailText: row.detail, image: nil, accessoryImage: check, accessoryType: .none)
        item.isEnabled = row.enabled
        let kind = row.kind
        item.handler = { @Sendable [weak self] _, completion in
            CarPlayMain.run { self?.press(kind) }
            completion()
        }
        return item
    }
}

/// Debug only: starts a simulated drive from the car, so guidance can be
/// checked on the car's screen without touching the phone.
///
/// The destination is synthetic: a point a fixed distance from the current
/// fix, trying four diagonal bearings until one plans. Nothing about a place
/// is stored or logged. Simulation follows the car's "Simulate drive" switch;
/// with it off the drive takes real fixes.
@MainActor
enum CarPlayDebugDrive {

    static let distanceMeters = 2_000.0
    static let bearings = [45.0, 135.0, 225.0, 315.0]

    static func start(services: AppServices) async {
        let planner = services.tripPlanner
        let controller = services.navigationController
        guard !controller.isActive, !controller.isStarting else {
            CarPlayLaunchLog.event("carplay.debugDrive", "result=alreadyNavigating")
            return
        }
        guard let here = services.locationManager.currentLocation?.coordinate else {
            CarPlayLaunchLog.event("carplay.debugDrive", "result=noFix")
            return
        }
        for bearing in bearings {
            let point = NavigationCameraControls.moved(here, meters: distanceMeters, bearing: bearing)
            let item = MKMapItem(location: CLLocation(latitude: point.latitude, longitude: point.longitude), address: nil)
            item.name = "Test destination"
            let outcome = await planner.debugPlan(to: item)
            CarPlayLaunchLog.event("carplay.debugDrive", "bearing=\(Int(bearing)) outcome=\(outcome == .planned ? "planned" : "failed") simulate=\(controller.simulateDrive)")
            if outcome == .planned {
                planner.startGuidance()
                return
            }
        }
    }
}
#endif
