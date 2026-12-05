import CarPlay
import MapKit
import Observation
import os

/// Choosing a destination on the car: the list behind the map's Destination
/// button, with Search, nearby categories and recents, and what each leads to.
///
/// Everything goes through `TripPlanner`, the same search, category search,
/// recents and planning the phone uses, so a destination picked here is
/// planned, recorded and previewed exactly as on the phone.
///
/// Templates: the map (1), this list (2), and Search or a category's results
/// (3), well inside Apple's limit of five for navigation apps. Picking a
/// place pops back to the map and starts planning; `CarPlayTripFlow` shows
/// the progress and the preview.
///
/// Results that arrive after the driver has left their template are
/// dropped: a category list is only filled while it is still on the stack,
/// and a search answer goes to the search template's latest request only.
@MainActor
final class CarPlayDestinations: NSObject, CPSearchTemplateDelegate, CPSessionConfigurationDelegate {

    nonisolated private static let log = Logger(subsystem: "io.vws.app.flckd", category: "carplay")
    /// How long a search request waits for the completer before answering
    /// with what it has. `CPSearchTemplate.h`: the handler must be called.
    private static let searchAnswerSeconds = 4.0

    private let planner: TripPlanner
    private weak var interfaceController: CPInterfaceController?
    private var sessionConfiguration: CPSessionConfiguration?
    private var list: CPListTemplate?
    /// Pops to the map and runs a planner request.
    private let choose: (@escaping @MainActor () async -> TripPlanner.PlanOutcome) -> Void

    private var pendingSearch: (text: String, answer: ([CPListItem]) -> Void)?
    private var searchGeneration = 0
    private var searchTimeout: Task<Void, Never>?

    init(planner: TripPlanner, interfaceController: CPInterfaceController,
         choose: @escaping (@escaping @MainActor () async -> TripPlanner.PlanOutcome) -> Void) {
        self.planner = planner
        self.interfaceController = interfaceController
        self.choose = choose
        super.init()
        sessionConfiguration = CPSessionConfiguration(delegate: self)
    }

    func stop() {
        answerPendingSearch(with: [])
        searchTimeout?.cancel()
        searchGeneration += 1
        sessionConfiguration?.delegate = nil
        sessionConfiguration = nil
        list = nil
    }

    private var keyboardLimited: Bool { sessionConfiguration?.limitedUserInterfaces.contains(.keyboard) ?? false }

    private var listLimit: Int {
        CarPlayTripText.listLimit(reported: Int(CPListTemplate.maximumItemCount),
                                  listsLimited: sessionConfiguration?.limitedUserInterfaces.contains(.lists) ?? false)
    }

    // MARK: - The destination list

    /// Pushes the destination list over the map.
    func show() {
        guard let interfaceController else { return }
        planner.reloadRecents()
        let list = CPListTemplate(title: "Destination", sections: sections())
        list.emptyViewTitleVariants = ["No destinations"]
        self.list = list
        interfaceController.pushTemplate(list, animated: true) { @Sendable success, _ in
            if !success { Self.log.error("destination list not shown") }
        }
    }

    private func sections() -> [CPListSection] {
        let counts = CarPlayTripText.destinationCounts(categories: PlaceCategory.allCases.count,
                                                       recents: planner.recents.count, limit: listLimit)
        let search = CPListItem(text: "Search", detailText: keyboardLimited ? "Not available while driving" : nil,
                                image: symbol("magnifyingglass"), accessoryImage: nil, accessoryType: .disclosureIndicator)
        search.isEnabled = !keyboardLimited
        search.handler = { @Sendable [weak self] _, completion in
            CarPlayMain.run { self?.showSearch() }
            completion()
        }
        let categories: [CPListItem] = PlaceCategory.allCases.prefix(counts.categories).map { category in
            let item = CPListItem(text: category.title, detailText: nil, image: symbol(category.symbolName),
                                  accessoryImage: nil, accessoryType: .disclosureIndicator)
            item.handler = { @Sendable [weak self] _, completion in
                CarPlayMain.run { self?.showNearby(category) }
                completion()
            }
            return item
        }
        let recents: [CPListItem] = planner.recents.prefix(counts.recents).map { recent in
            let item = CPListItem(text: recent.name, detailText: recent.subtitle.isEmpty ? nil : recent.subtitle,
                                  image: symbol("clock.arrow.circlepath"), accessoryImage: nil, accessoryType: .none)
            item.handler = { @Sendable [weak self] _, completion in
                completion()
                CarPlayMain.run {
                    guard let self else { return }
                    let planner = self.planner
                    self.choose { await planner.selectRecent(recent) }
                }
            }
            return item
        }
        var sections = [CPListSection(items: [search] + categories)]
        if !recents.isEmpty { sections.append(CPListSection(items: recents, header: "Recent", sectionIndexTitle: nil)) }
        return Array(sections.prefix(Int(CPListTemplate.maximumSectionCount)))
    }

    private func symbol(_ name: String) -> UIImage? {
        UIImage(systemName: name)?.withRenderingMode(.alwaysTemplate)
    }

    // MARK: - CPSessionConfigurationDelegate

    /// The car limited or released the keyboard or list length: the list is
    /// rebuilt for the new limits (CoMaps does the same).
    func sessionConfiguration(_ sessionConfiguration: CPSessionConfiguration,
                              limitedUserInterfacesChanged limitedUserInterfaces: CPLimitableUserInterface) {
        guard let list, isOnStack(list) else { return }
        list.updateSections(sections())
    }

    private func isOnStack(_ template: CPTemplate) -> Bool {
        interfaceController?.templates.contains { $0 === template } ?? false
    }

    // MARK: - Nearby categories

    /// Pushes the category's list at once, with a spinner, and fills it when
    /// the search answers, if it is still on screen.
    private func showNearby(_ category: PlaceCategory) {
        guard let interfaceController else { return }
        let results = CPListTemplate(title: category.title, sections: [])
        results.emptyViewTitleVariants = ["Searching\u{2026}"]
        results.showsSpinnerWhileEmpty = true
        interfaceController.pushTemplate(results, animated: true) { @Sendable _, _ in }
        let limit = listLimit
        let units = DistanceUnits.selected()
        Task { [weak self, weak results] in
            guard let self else { return }
            let outcome = await self.planner.searchNearby(category, limit: limit)
            guard let results, self.isOnStack(results) else { return }
            switch outcome {
            case .places(let places):
                results.showsSpinnerWhileEmpty = false
                results.emptyViewTitleVariants = ["Nothing found nearby"]
                results.updateSections([CPListSection(items: places.map { self.item(for: $0, category: category, units: units) })])
            case .failed(let error):
                results.showsSpinnerWhileEmpty = false
                results.emptyViewTitleVariants = CarPlayTripText.errorTitles(error)
                results.updateSections([])
            }
        }
    }

    private func item(for place: NearbyPlace, category: PlaceCategory, units: DistanceUnits) -> CPListItem {
        let distance = NavigationFormat(useMetric: units == .metric).distance(place.distanceMeters)
        let detail = [distance, place.subtitle].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        let item = CPListItem(text: place.name, detailText: detail, image: symbol(category.symbolName),
                              accessoryImage: nil, accessoryType: .none)
        // The place's map item crosses to the main actor and is only read
        // there.
        nonisolated(unsafe) let place = place
        item.handler = { @Sendable [weak self] _, completion in
            completion()
            CarPlayMain.run {
                guard let self else { return }
                let planner = self.planner
                self.choose { await planner.selectPlace(place) }
            }
        }
        return item
    }

    // MARK: - Search

    private func showSearch() {
        guard let interfaceController, !keyboardLimited else { return }
        let search = CPSearchTemplate()
        search.delegate = self
        interfaceController.pushTemplate(search, animated: true) { @Sendable _, _ in }
    }

    /// Each change of text gets the planner's completions for that text. The
    /// completer is debounced and answers asynchronously, so the handler is
    /// kept until `TripPlanner.completionsQuery` says the results answer
    /// this text, or a few seconds pass. A newer request answers the older
    /// one with what is there, so every handler is called once.
    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
                        completionHandler: @escaping ([CPListItem]) -> Void) {
        answerPendingSearch(with: searchItems())
        searchGeneration += 1
        searchTimeout?.cancel()
        guard searchText.count >= 2 else {
            completionHandler([])
            return
        }
        pendingSearch = (searchText, completionHandler)
        planner.queryChanged(searchText)
        let generation = searchGeneration
        searchTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.searchAnswerSeconds))
            guard let self, !Task.isCancelled, self.searchGeneration == generation else { return }
            self.answerPendingSearch(with: self.searchItems())
        }
        watchCompletions(generation: generation)
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard let completion = item.userInfo as? MKLocalSearchCompletion else { return }
        answerPendingSearch(with: [])
        let planner = self.planner
        choose { await planner.selectCompletion(completion) }
    }

    /// Waits for the completer to answer the pending text.
    private func watchCompletions(generation: Int) {
        guard searchGeneration == generation, let pending = pendingSearch else { return }
        let answered = withObservationTracking {
            planner.completionsQuery == pending.text
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.watchCompletions(generation: generation) }
        }
        if answered {
            searchTimeout?.cancel()
            answerPendingSearch(with: searchItems())
        }
    }

    private func answerPendingSearch(with items: [CPListItem]) {
        guard let pending = pendingSearch else { return }
        pendingSearch = nil
        pending.answer(items)
    }

    private func searchItems() -> [CPListItem] {
        if planner.searchError != nil {
            let item = CPListItem(text: CarPlayTripText.errorTitles(.searchUnavailable)[0], detailText: nil)
            item.isEnabled = false
            return [item]
        }
        return planner.completions.prefix(listLimit).map { completion in
            let item = CPListItem(text: completion.title, detailText: completion.subtitle.isEmpty ? nil : completion.subtitle,
                                  image: symbol("mappin.circle.fill"), accessoryImage: nil, accessoryType: .none)
            item.userInfo = completion
            return item
        }
    }
}
