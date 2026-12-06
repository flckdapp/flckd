import Foundation
import Observation
import os

/// The suspected locations the car's maps draw while Settings → "Show
/// Suspected Locations" is on: the phone map's layer, from the same
/// `SuspectedLocationService` (its week-old cache, or the ALPRWatch file).
///
/// Nothing is loaded while the setting is off, so the car never fetches the
/// file the user hasn't asked for (PRIVACY.md: "Only if you switch on 'Show
/// Suspected Locations'"). Turning it on, on the phone while the car shows
/// the app, loads it then; turning it off empties the layer at once.
///
/// One instance serves the car's main map and the Dashboard's, so the file
/// is read once for both. The maps cull what they draw to the visible
/// region (`CameraMapContent.suspected`).
@Observable @MainActor
final class CarPlaySuspectedLocations {

    static let settingKey = "showSuspectedLocations"

    static let shared = CarPlaySuspectedLocations()

    nonisolated private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")

    /// Whether the setting is on.
    private(set) var enabled = false
    private(set) var locations: [SuspectedLocation] = []

    /// What the maps draw: the locations while the setting is on.
    var visible: [SuspectedLocation] { enabled ? locations : [] }

    @ObservationIgnored private let isEnabled: @MainActor () -> Bool
    @ObservationIgnored private let load: @Sendable () async throws -> [SuspectedLocation]
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    init(isEnabled: @escaping @MainActor () -> Bool = { UserDefaults.standard.bool(forKey: CarPlaySuspectedLocations.settingKey) },
         load: @escaping @Sendable () async throws -> [SuspectedLocation] = {
             try await SuspectedLocationService.shared.loadSuspectedLocations()
         }) {
        self.isEnabled = isEnabled
        self.load = load
    }

    /// Starts following the setting, and loads if it is on. Idempotent;
    /// each car map calls it when it starts, which also retries a load that
    /// failed.
    func activate() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    /// Reads the setting and loads the file the first time it is on.
    func refresh() {
        let on = isEnabled()
        if on != enabled { enabled = on }
        guard on, !loaded, loading == nil else { return }
        let load = load
        loading = Task { [weak self] in
            let result: [SuspectedLocation]?
            do {
                result = try await load()
            } catch {
                Self.log.error("suspected locations not loaded: \(String(describing: type(of: error)), privacy: .public)")
                result = nil
            }
            guard let self else { return }
            self.loading = nil
            if let result {
                self.loaded = true
                self.locations = result
            }
        }
    }

    /// Waits for a load in flight. For tests.
    func waitForLoad() async {
        await loading?.value
    }
}
