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
        log.notice("launch \(event, privacy: .public) uptime=\(ProcessInfo.processInfo.systemUptime, format: .fixed(precision: 3), privacy: .public)")
    }

    static func event(_ event: String, _ detail: String = "") {
        let application = UIApplication.shared
        log.notice("launch \(event, privacy: .public) app=\(name(of: application.applicationState), privacy: .public) protectedData=\(application.isProtectedDataAvailable, privacy: .public) scenes=[\(sceneSummary(), privacy: .public)] \(detail, privacy: .public)")
    }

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
    private static func describe(_ window: CPWindow) -> String {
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
