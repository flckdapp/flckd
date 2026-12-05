import Foundation

/// Runs CarPlay's callbacks on the main actor whichever thread CarPlay
/// calls them on.
///
/// Swift 6 checks at run time that a main-actor function is entered on the
/// main thread, and stops the app if not. A closure written in main-actor
/// code and handed to a CarPlay API is main-actor too, and so is a
/// `@MainActor` delegate's method. CarPlay's headers give no thread for any
/// handler or completion block, and the one guarantee they do give,
/// `CARPLAY_TEMPLATE_UI_ACTOR` on `CPMapTemplateDelegate`, CarPlay broke:
/// it asked `mapTemplate(_:shouldShowNotificationFor:)` from a background
/// XPC queue when a trip started with the app's car screen behind the
/// Dashboard, and the check stopped the app.
///
/// So CarPlay's entry points are `nonisolated` (or `@Sendable` closures)
/// and call `run`, which runs the body at once when it is already on the
/// main thread, as taps and nearly everything else are, so behaviour and
/// ordering are unchanged there, and otherwise in a main-actor task.
enum CarPlayMain {

    nonisolated static func run(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            Task { @MainActor in body() }
        }
    }
}
