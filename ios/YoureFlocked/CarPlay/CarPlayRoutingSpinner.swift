import CarPlay
import os

/// The car's "finding a route" screen: a list template with no items, so
/// CarPlay shows its spinner (`CPListTemplate.showsSpinnerWhileEmpty`, iOS
/// 18.4) under "Finding a route", the destination and what the planner is
/// doing, with Cancel.
///
/// The map's disabled "Routing…" bar button was the only sign before, small
/// and in a corner. A list template is the one place CarPlay draws a spinner
/// for an app (no other template or panel has one in the iOS 27.2 headers),
/// and it covers the map while there is nothing on it to look at yet.
/// Navigation alerts are not used: they belong to `CarPlayNavigationAlerts`.
///
/// Shown only over the bare map (never over a list the driver has open),
/// popped when planning ends. The system's Back button leaves it without
/// cancelling: the map's Routing… stays, and the preview appears when ready.
@MainActor
final class CarPlayRoutingSpinner {

    nonisolated private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")

    private weak var interfaceController: CPInterfaceController?
    private let onCancel: () -> Void
    private var template: CPListTemplate?

    init(interfaceController: CPInterfaceController, onCancel: @escaping () -> Void) {
        self.interfaceController = interfaceController
        self.onCancel = onCancel
    }

    var isShown: Bool { template.map(isOnStack) ?? false }

    /// Pushes the spinner if only the map is on screen.
    func show(destination: String?, status: String) {
        guard let interfaceController, !isShown, interfaceController.templates.count == 1 else { return }
        let list = CPListTemplate(title: destination ?? "Destination", sections: [])
        list.emptyViewTitleVariants = CarPlayTripText.findingRouteTitles
        list.emptyViewSubtitleVariants = [status]
        list.showsSpinnerWhileEmpty = true
        // CarPlay gives no thread for its handlers (`CarPlayMain`).
        list.trailingNavigationBarButtons = [CPBarButton(title: "Cancel") { @Sendable [weak self] _ in
            CarPlayMain.run { self?.onCancel() }
        }]
        template = list
        interfaceController.pushTemplate(list, animated: true) { @Sendable success, _ in
            if !success { Self.log.error("routing spinner not shown") }
        }
    }

    /// What the planner is doing now, under the title.
    func update(status: String) {
        guard let template, isOnStack(template), template.emptyViewSubtitleVariants != [status] else { return }
        template.emptyViewSubtitleVariants = [status]
        template.updateSections([])
    }

    /// Pops the spinner if it is on top; forgets it either way.
    func hide() {
        defer { template = nil }
        guard let template, let interfaceController, interfaceController.topTemplate === template else { return }
        interfaceController.popTemplate(animated: true) { @Sendable _, _ in }
    }

    private func isOnStack(_ template: CPTemplate) -> Bool {
        interfaceController?.templates.contains { $0 === template } ?? false
    }
}
