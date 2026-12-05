import CarPlay

/// What shows navigation alerts on a map template. `CPMapTemplate` in the
/// app, a fake in tests.
@MainActor
protocol CarPlayNavigationAlertPresenting: AnyObject {
    var currentNavigationAlert: CPNavigationAlert? { get }
    func present(_ alert: CPNavigationAlert)
    func dismissCurrent(completion: @escaping @MainActor () -> Void)
}

extension CPMapTemplate: CarPlayNavigationAlertPresenting {
    func present(_ alert: CPNavigationAlert) {
        present(navigationAlert: alert, animated: true)
    }

    func dismissCurrent(completion: @escaping @MainActor () -> Void) {
        // CarPlay names no thread for this completion.
        dismissNavigationAlert(animated: true) { @Sendable _ in
            CarPlayMain.run { completion() }
        }
    }
}

/// The one owner of a map template's navigation alerts: the arrival, camera
/// warnings and "location is off".
///
/// CarPlay shows one navigation alert at a time and ignores a new one while
/// one is up (`CPMapTemplate.h`), so changing what's up is dismiss, wait,
/// present. Guidance and camera warnings used to do that each on their own,
/// and could interleave: an arrival could be dismissed by a camera warning
/// and never come back, or presented into a gap a camera warning then
/// filled. Now each says what it wants up and this class runs one sequence
/// at a time towards the alert that should show:
///
/// - A camera warning shows over anything, because it is about the next few
///   seconds of driving. A newer camera updates the warning on screen in
///   place (`updateTitleVariants(_:subtitleVariants:)`) rather than
///   flashing out and in.
/// - The arrival shows when no camera warning does. A camera warning that
///   interrupts it dismisses it for the moment; when the warning goes, the
///   arrival comes back, as long as guidance still wants it (the trip is
///   still in its arrived state and Done hasn't been pressed).
/// - "Location is off" shows only when neither does, and waits until it can.
///
/// An alert the driver dismissed, or that timed out, is no longer wanted. One
/// dismissed by this class to make way for another still is.
@MainActor
final class CarPlayNavigationAlerts {

    enum Kind: Int, Comparable {
        case locationOff, arrival, camera

        static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Content: Equatable {
        var titles: [String]
        var subtitles: [String]
        var action: String
        var duration: TimeInterval
    }

    /// If CarPlay hasn't confirmed a dismissal by then, stop waiting.
    static let dismissTimeout: Duration = .seconds(3)

    private let presenter: any CarPlayNavigationAlertPresenting
    private let timeout: Duration

    /// Called when a camera warning is put up or updated to `cameraID`.
    var onCameraShown: ((Int64) -> Void)?

    private var wants: [Kind: Content] = [:]
    private(set) var wantedCameraID: Int64?
    private var showing: (kind: Kind, alert: CPNavigationAlert, content: Content)?
    /// The dismissal in progress, if any.
    private var dismissing: Int?
    private var sequence = 0
    private var running = true

    init(presenter: any CarPlayNavigationAlertPresenting, timeout: Duration = CarPlayNavigationAlerts.dismissTimeout) {
        self.presenter = presenter
        self.timeout = timeout
    }

    /// What is up now, as far as this class knows.
    var showingKind: Kind? { showing?.kind }

    // MARK: - Wants

    func showCamera(_ content: Content, cameraID: Int64) {
        guard running else { return }
        wants[.camera] = content
        wantedCameraID = cameraID
        reconcile()
    }

    func showArrival(_ content: Content) {
        guard running else { return }
        wants[.arrival] = content
        reconcile()
    }

    func clearArrival() {
        guard wants[.arrival] != nil else { return }
        wants[.arrival] = nil
        reconcile()
    }

    func setLocationOff(_ content: Content?) {
        guard running, wants[.locationOff] != content else { return }
        wants[.locationOff] = content
        reconcile()
    }

    /// The scene is going: drops every want and forgets what's up. Late
    /// completions do nothing.
    func stop() {
        running = false
        sequence += 1
        wants = [:]
        wantedCameraID = nil
        showing = nil
        dismissing = nil
    }

    // MARK: - CarPlay

    /// From `CPMapTemplateDelegate.mapTemplate(_:didDismiss:dismissalContext:)`.
    func didDismiss(_ alert: CPNavigationAlert) {
        guard running, let shown = showing, shown.alert === alert else { return }
        showing = nil
        if dismissing != nil {
            // Ours, to make way for another: still wanted.
            dismissing = nil
        } else {
            // The driver, or its time ran out.
            wants[shown.kind] = nil
            if shown.kind == .camera { wantedCameraID = nil }
        }
        reconcile()
    }

    // MARK: - Sequencing

    private var wanted: (kind: Kind, content: Content)? {
        wants.max { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private func reconcile() {
        guard running, dismissing == nil else { return }
        let target = wanted
        if let shown = showing {
            if let target, target.kind == shown.kind {
                if target.content != shown.content {
                    shown.alert.updateTitleVariants(target.content.titles, subtitleVariants: target.content.subtitles)
                    showing = (shown.kind, shown.alert, target.content)
                    if target.kind == .camera, let id = wantedCameraID { onCameraShown?(id) }
                }
                return
            }
            dismiss()
            return
        }
        guard let target else { return }
        // Something this class didn't put up (or lost track of): it can't
        // present over it, so it waits for the next change.
        guard presenter.currentNavigationAlert == nil else { return }
        let alert = Self.makeAlert(target.content)
        showing = (target.kind, alert, target.content)
        presenter.present(alert)
        if target.kind == .camera, let id = wantedCameraID { onCameraShown?(id) }
    }

    private func dismiss() {
        sequence += 1
        let current = sequence
        dismissing = current
        presenter.dismissCurrent { [weak self] in self?.dismissFinished(current) }
        let timeout = timeout
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.dismissFinished(current)
        }
    }

    /// The dismissal finished, or CarPlay never said so in time. Either way
    /// the next alert gets its turn if the template is clear; if the old
    /// one is somehow still up, the next change tries again.
    private func dismissFinished(_ token: Int) {
        guard running, dismissing == token else { return }
        dismissing = nil
        if let shown = showing, presenter.currentNavigationAlert !== shown.alert {
            showing = nil
        }
        if showing == nil { reconcile() }
    }

    private static func makeAlert(_ content: Content) -> CPNavigationAlert {
        CPNavigationAlert(
            titleVariants: content.titles,
            subtitleVariants: content.subtitles,
            image: nil,
            primaryAction: CPAlertAction(title: content.action, style: .cancel) { @Sendable _ in },
            secondaryAction: nil,
            duration: content.duration
        )
    }
}
