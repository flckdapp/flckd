#if DEBUG
import CarPlay
import os
import UIKit

/// Debug only: the order the app, its services and its scenes start in, for
/// settling how CarPlay launches the app on a real phone.
///
/// Everything goes to unified logging under category `launch`, one line per
/// event, each starting `launch `. Lines carry only fixed labels, scene roles,
/// states and screen sizes: no location, no route, nothing a person typed.
/// `protectedData=false` means the phone is locked (with a passcode set,
/// Data Protection makes it unavailable a few seconds after locking).
@MainActor
enum CarPlayLaunchLog {

    private static let log = Logger(subsystem: "io.vws.app.flckd", category: "launch")
    private static var observers: [NSObjectProtocol] = []

    /// For `App.init` and `AppServices`, which may run before UIKit has made
    /// the `UIApplication`, so nothing here touches it.
    static func early(_ event: String) {
        emit("launch \(event) uptime=\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime))")
    }

    static func event(_ event: String, _ detail: String = "") {
        let application = UIApplication.shared
        emit("launch \(event) app=\(name(of: application.applicationState)) protectedData=\(application.isProtectedDataAvailable) scenes=[\(sceneSummary())] \(detail)")
    }

    /// The car map's layout inputs and result, logged when any of them
    /// changes: view bounds, the window's safe area, the map-button guide's
    /// frame, the insets the map is given and the map view's frame.
    static func carPlayLayout(_ text: String) {
        guard text != lastLayout else { return }
        lastLayout = text
        event("carplay.layout", text)
    }

    private static var lastLayout = ""

    /// The Dashboard map's layout, logged when it changes: bounds, safe
    /// area (what CarPlay keeps for the card's guidance or buttons), the
    /// window's light or dark style and where the car is drawn.
    static func dashboardLayout(_ text: String) {
        guard text != lastDashboardLayout else { return }
        lastDashboardLayout = text
        event("carplay.dashboard.layout", text)
    }

    private static var lastDashboardLayout = ""

    /// Every CarPlay touch gesture report, so a real drag, pinch or turn
    /// shows whether CarPlay sends totals or steps. Drags turned out to be
    /// steps; pinch scale and rotation are still to confirm.
    static func carPlayGesture(_ text: String) {
        event("carplay.gesture", text)
    }

    /// Unified logging, plus a file in the app's caches that `devicectl
    /// device copy from --domain-type appDataContainer` can fetch: an app the
    /// car launched on a locked phone has no console to read. The file starts
    /// over with each process.
    private static func emit(_ line: String) {
        log.notice("\(line, privacy: .public)")
        let stamped = "\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime)) \(line)\n"
        guard let url = logFileURL, let data = stamped.data(using: .utf8) else { return }
        do {
            if !startedFile {
                startedFile = true
                try data.write(to: url, options: .atomic)
                return
            }
            // FileHandle closes itself on release if a write throws first.
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            log.error("launch log file not written: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private static var startedFile = false

    /// `Library/Caches/carplay-launch.log` in the app's container.
    static var logFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("carplay-launch.log")
    }

    // MARK: - Darwin Notification Trigger

    /// Posted by `devicectl device notification post --name` to make the
    /// CarPlay scene run its button script.
    static let buttonScriptDarwinName = "io.vws.app.flckd.debug.carPlayButtonScript"
    static let buttonScriptRequested = Notification.Name("CarPlayButtonScriptRequested")

    /// Starts a simulated drive to a synthetic nearby destination
    /// (`CarPlayDebugDrive`).
    static let startDriveDarwinName = "io.vws.app.flckd.debug.carPlayStartDrive"
    /// Runs the guidance script: voice button, overview and back, a pan and
    /// Resume.
    static let guidanceScriptDarwinName = "io.vws.app.flckd.debug.carPlayGuidanceScript"
    /// Presses End on the car.
    static let endGuidanceDarwinName = "io.vws.app.flckd.debug.carPlayEndGuidance"
    /// Opens the Simulate list and presses its switch.
    static let simulateScriptDarwinName = "io.vws.app.flckd.debug.carPlaySimulateScript"

    static let darwinNames = [buttonScriptDarwinName, startDriveDarwinName, guidanceScriptDarwinName,
                              endGuidanceDarwinName, simulateScriptDarwinName]

    /// The `NotificationCenter` name a Darwin notification is forwarded as.
    static func requested(_ darwinName: String) -> Notification.Name {
        darwinName == buttonScriptDarwinName ? buttonScriptRequested : Notification.Name(darwinName)
    }

    /// Forwards each debug Darwin notification to `NotificationCenter` on
    /// the main queue, where the scene delegate listens.
    static func installButtonScriptTrigger() {
        guard !installedTrigger else { return }
        installedTrigger = true
        for darwinName in darwinNames {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), nil,
                { _, _, name, _, _ in
                    guard let name = name?.rawValue as String? else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            NotificationCenter.default.post(name: CarPlayLaunchLog.requested(name), object: nil)
                        }
                    }
                },
                darwinName as CFString, nil, .deliverImmediately)
        }
    }

    private static var installedTrigger = false

    /// Scene connections and activation changes for every scene, the phone's
    /// (which SwiftUI owns) and the car's alike, plus the app-wide
    /// notifications whose meaning changes once a second scene exists.
    static func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let sceneEvents: [(Notification.Name, String)] = [
            (UIScene.willConnectNotification, "scene.willConnect"),
            (UIScene.didDisconnectNotification, "scene.didDisconnect"),
            (UIScene.willEnterForegroundNotification, "scene.willEnterForeground"),
            (UIScene.didActivateNotification, "scene.didActivate"),
            (UIScene.willDeactivateNotification, "scene.willDeactivate"),
            (UIScene.didEnterBackgroundNotification, "scene.didEnterBackground"),
        ]
        for (name, label) in sceneEvents {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let scene = note.object as? UIScene
                MainActor.assumeIsolated {
                    event(label, scene.map { describe($0) } ?? "scene=?")
                }
            })
        }
        let appEvents: [(Notification.Name, String)] = [
            (UIApplication.didBecomeActiveNotification, "app.didBecomeActive"),
            (UIApplication.willResignActiveNotification, "app.willResignActive"),
            (UIApplication.didEnterBackgroundNotification, "app.didEnterBackground"),
            (UIApplication.willEnterForegroundNotification, "app.willEnterForeground"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "app.protectedDataWillBecomeUnavailable"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "app.protectedDataDidBecomeAvailable"),
        ]
        for (name, label) in appEvents {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { event(label) }
            })
        }
    }

    static func carPlayConnected(_ scene: CPTemplateApplicationScene, window: CPWindow) {
        event("carplay.didConnect", describe(scene) + " " + describe(window))
    }

    static func carPlayDisconnected(_ scene: CPTemplateApplicationScene, window: CPWindow) {
        event("carplay.didDisconnect", describe(scene))
    }

    static func dashboardConnected(_ scene: CPTemplateApplicationDashboardScene, window: UIWindow) {
        event("carplay.dashboard.didConnect", describe(scene) + " " + describe(window))
    }

    // MARK: - Formatting

    private static func describe(_ scene: UIScene) -> String {
        var text = "role=\(scene.session.role.rawValue) class=\(type(of: scene)) state=\(name(of: scene.activationState))"
        if let windowScene = scene as? UIWindowScene {
            text += " screenIdiom=\(name(of: windowScene.screen.traitCollection.userInterfaceIdiom))"
        }
        return text
    }

    /// Whether the car window's screen is the car's: its idiom, whether it is
    /// the phone window's screen, and its size.
    private static func describe(_ window: UIWindow) -> String {
        let screen = window.screen
        let phoneScreen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
        let same = phoneScreen.map { $0 === screen ? "yes" : "no" } ?? "noPhoneScene"
        return "windowScreenIdiom=\(name(of: screen.traitCollection.userInterfaceIdiom)) sameAsPhoneScreen=\(same) "
            + "screen=\(Int(screen.bounds.width))x\(Int(screen.bounds.height))@\(screen.scale) "
            + "window=\(Int(window.bounds.width))x\(Int(window.bounds.height)) maxFPS=\(screen.maximumFramesPerSecond) "
            + "windowTraitIdiom=\(name(of: window.traitCollection.userInterfaceIdiom))"
    }

    private static func sceneSummary() -> String {
        UIApplication.shared.connectedScenes
            .map { "\($0.session.role.rawValue):\(name(of: $0.activationState))" }
            .sorted()
            .joined(separator: ",")
    }

    private static func name(of state: UIApplication.State) -> String {
        switch state {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    private static func name(of state: UIScene.ActivationState) -> String {
        switch state {
        case .foregroundActive: return "foregroundActive"
        case .foregroundInactive: return "foregroundInactive"
        case .background: return "background"
        case .unattached: return "unattached"
        @unknown default: return "unknown"
        }
    }

    private static func name(of idiom: UIUserInterfaceIdiom) -> String {
        switch idiom {
        case .phone: return "phone"
        case .pad: return "pad"
        case .carPlay: return "carPlay"
        case .unspecified: return "unspecified"
        default: return "other(\(idiom.rawValue))"
        }
    }
}
#endif
