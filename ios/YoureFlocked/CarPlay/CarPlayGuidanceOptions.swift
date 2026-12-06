import CarPlay

/// What the options panel offers during guidance (iOS 27): the ellipsis on
/// the trip estimates opens it (`CPNavigationSession.optionsPanel`).
///
/// - Camera avoidance: the four levels, the trip's ticked. Another level is
///   stored as the phone's setting and replans the trip from here at once
///   (`NavigationSessionController.setAvoidanceLevel`).
/// - Voice: the voice button's three states, the current one ticked. With
///   the master Voice switch off the rows are disabled and none is ticked,
///   as the button shows silence and is disabled.
/// - End Route: the bar's End.
///
/// Eight items, inside the twelve Apple's guide allows a map panel. Kept
/// apart from CarPlay so the rows can be tested without a car.
enum CarPlayGuidanceOptions {

    enum Action: Equatable, Sendable {
        case avoidance(AvoidanceLevel)
        case voice(TripVoiceMode)
        case end

        /// Stored on the panel item, so a panel can be checked in tests.
        var identifier: String {
            switch self {
            case .avoidance(let level): return "avoidance.\(level.rawValue)"
            case .voice(.all): return "voice.all"
            case .voice(.camerasOnly): return "voice.camerasOnly"
            case .voice(.muted): return "voice.muted"
            case .end: return "end"
            }
        }
    }

    struct Row: Equatable {
        var action: Action
        var text: String
        var detail: String?
        var checked: Bool
        var enabled: Bool
    }

    struct Section: Equatable {
        var title: String?
        var rows: [Row]
    }

    static let title = "Options"

    static func sections(level: AvoidanceLevel, voice: CarPlayGuidanceSession.VoiceState) -> [Section] {
        let levels = AvoidanceLevel.allCases.map { option in
            Row(action: .avoidance(option), text: option.label, detail: CarPlayTripText.levelDetail(option),
                checked: option == level, enabled: true)
        }
        let modes: [TripVoiceMode] = [.all, .camerasOnly, .muted]
        let voices = modes.map { mode in
            Row(action: .voice(mode), text: voiceText(mode), detail: nil,
                checked: voice.enabled && mode == voice.mode, enabled: voice.enabled)
        }
        return [
            Section(title: "Camera Avoidance", rows: levels),
            Section(title: voice.enabled ? "Voice" : "Voice Is Off", rows: voices),
            Section(title: nil, rows: [Row(action: .end, text: "End Route", detail: nil, checked: false, enabled: true)]),
        ]
    }

    static func voiceText(_ mode: TripVoiceMode) -> String {
        switch mode {
        case .all: return "All Prompts"
        case .camerasOnly: return "Camera Warnings Only"
        case .muted: return "Muted"
        }
    }

    /// Whether choosing `action` closes the panel: a new level starts a
    /// reroute and End ends the trip, both shown on the map; a voice mode
    /// just moves the tick, so the panel stays.
    static func closesPanel(_ action: Action) -> Bool {
        switch action {
        case .avoidance, .end: return true
        case .voice: return false
        }
    }
}

/// The options panel on a navigation session.
///
/// When the trip's level or voice state changes, the session gets a new
/// `CPMapPanel` with the ticks moved. Changing the sections of the panel
/// already assigned isn't enough: the session does pass that on to CarPlay
/// (`updateOptionsPanel:`, as logged from the session in a test), but on
/// the car (CarPlay Simulator, iOS 27) reopening the panel still showed the
/// ticks it was first given. Assigning a panel (`setOptionsPanel:`) is what
/// CarPlay demonstrably shows, at the start of every trip, so every change
/// is assigned the same way. The old panel's sections are changed first as
/// well, in case it is open on the car (`CPMapPanel.h`: a panel on screen
/// follows its sections).
@available(iOS 27.0, *)
@MainActor
final class CarPlayGuidanceOptionsPanel {

    private let mapTemplate: CPMapTemplate
    private let onSelect: @MainActor (CarPlayGuidanceOptions.Action) -> Void
    private var panel: CPMapPanel?
    private var shown: [CarPlayGuidanceOptions.Section] = []
    /// The session the panel belongs to; the guidance session owns it.
    private weak var navigation: CPNavigationSession?

    init(mapTemplate: CPMapTemplate, onSelect: @escaping @MainActor (CarPlayGuidanceOptions.Action) -> Void) {
        self.mapTemplate = mapTemplate
        self.onSelect = onSelect
    }

    /// Gives a new session its panel.
    func attach(to navigation: CPNavigationSession, sections: [CarPlayGuidanceOptions.Section]) {
        self.navigation = navigation
        navigation.optionsPanel = makePanel(sections)
    }

    /// Builds the panel `update` changes. Separate from `attach` for tests,
    /// which have no car to start a session on.
    func makePanel(_ sections: [CarPlayGuidanceOptions.Section]) -> CPMapPanel {
        let panel = CPMapPanel(title: CarPlayGuidanceOptions.title, sections: makeSections(sections), buttonConfiguration: nil)
        self.panel = panel
        shown = sections
        return panel
    }

    /// Gives the session a new panel with these rows, if they changed or
    /// `force` (after a reroute's resume, in case CarPlay reset the trip's
    /// panel with it).
    func update(_ sections: [CarPlayGuidanceOptions.Section], force: Bool = false) {
        guard let panel, force || sections != shown else { return }
        panel.sections = makeSections(sections)
        let fresh = makePanel(sections)
        navigation?.optionsPanel = fresh
    }

    private func selected(_ action: CarPlayGuidanceOptions.Action) {
        if CarPlayGuidanceOptions.closesPanel(action) {
            mapTemplate.hidePanel { @Sendable _, _ in }
        }
        onSelect(action)
    }

    private func makeSections(_ sections: [CarPlayGuidanceOptions.Section]) -> [CPMapPanelSection] {
        var budget = CPMapPanel.maximumPanelItemsCount
        return sections.compactMap { section in
            let rows = section.rows.prefix(max(0, budget))
            budget -= rows.count
            guard !rows.isEmpty else { return nil }
            return CPMapPanelSection(title: section.title, items: rows.map(makeItem))
        }
    }

    private func makeItem(_ row: CarPlayGuidanceOptions.Row) -> CPMapPanelItem {
        let check = row.checked ? UIImage(systemName: "checkmark")?.withRenderingMode(.alwaysTemplate) : nil
        let listItem = CPListItem(text: row.text, detailText: row.detail, image: nil, accessoryImage: check, accessoryType: .none)
        listItem.isEnabled = row.enabled
        let action = row.action
        // CarPlay names no thread for the handler. The work it starts (a
        // reroute, ending the trip) is shown on the map, so the item's
        // spinner stops at once.
        listItem.handler = { @Sendable [weak self] _, completion in
            completion()
            CarPlayMain.run { self?.selected(action) }
        }
        let item = CPMapPanelItem(listItem: listItem)
        item.isEnabled = row.enabled
        item.userInfo = action.identifier
        return item
    }
}
