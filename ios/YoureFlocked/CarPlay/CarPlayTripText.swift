import CarPlay
import CoreLocation
import Foundation

/// Text and rules for finding a destination and previewing a trip on the car,
/// kept apart from the templates so they can be tested without a car.
///
/// Apple's guide: CarPlay text states a condition only. It never tells the
/// driver to open Settings or pick up the phone, so the planner's typed
/// errors get their own car wording here rather than the phone's sentences.
enum CarPlayTripText {

    // MARK: - Errors

    /// Title variants for an alert about a planning failure, longest first.
    static func errorTitles(_ error: TripPlanningError) -> [String] {
        switch error {
        case .regionsNotDownloaded(let regions):
            let names = regions.map(\.name).joined(separator: " and ")
            return ["Offline routing data for \(names) isn\u{2019}t downloaded",
                    "Offline routing data isn\u{2019}t downloaded for this area",
                    "No routing data here"]
        case .noOfflineRegion:
            return ["Offline routing data isn\u{2019}t downloaded for this area", "No routing data here"]
        case .locationUnavailable:
            return ["Your location isn\u{2019}t available yet", "No location"]
        case .invalidDestination:
            return ["This place has no usable location", "Place unusable"]
        case .placeNotFound:
            return ["That place couldn\u{2019}t be found", "Place not found"]
        case .placeLookupFailed:
            return ["That place couldn\u{2019}t be looked up", "Lookup failed"]
        case .searchUnavailable:
            return ["Search isn\u{2019}t available right now", "Search unavailable"]
        case .noRoute:
            return ["No route found"]
        case .routingFailed:
            return ["The route couldn\u{2019}t be planned", "Routing failed"]
        }
    }

    /// Whether trying the same destination again could work from the car.
    /// Missing road data, an unroutable trip or a bad place won't change by
    /// asking again; a late location fix or a one-off engine failure might.
    static func offersRetry(_ error: TripPlanningError) -> Bool {
        switch error {
        case .locationUnavailable, .routingFailed: return true
        default: return false
        }
    }

    /// Title variants when guidance couldn't start on the chosen route.
    static func startFailureTitles(_ error: Error) -> [String] {
        if case RoutingError.engineUnavailable = error {
            return errorTitles(.noOfflineRegion)
        }
        return ["Guidance couldn\u{2019}t start on this route", "Guidance couldn\u{2019}t start"]
    }

    // MARK: - Route choices

    /// What a route choice says in the trip preview.
    struct ChoiceText: Equatable {
        var summary: [String]
        var additional: [String]
        var selection: [String]
    }

    /// "No cameras", "1 camera", "3 cameras".
    static func cameraCount(_ count: Int) -> String {
        switch count {
        case ...0: return "No cameras"
        case 1: return "1 camera"
        default: return "\(count) cameras"
        }
    }

    /// What a choice is measured against.
    enum ChoiceContext: Equatable {
        /// The planner's pick.
        case pick
        /// Another route, compared with the pick: time and cameras more or
        /// fewer. Its cameras may lie outside the plan's corridor, so no
        /// "Avoids N of M" is claimed for it.
        case alternative(secondsVersusPick: Double, camerasVersusPick: Int)
    }

    /// A route choice's text, longest variant first, each fact once.
    ///
    /// `CPTrip.h`: the summary is the choice's title ("Via I-280 S"), the
    /// additional information its detail ("Fastest Route"), and the
    /// selection summary what shows while it is selected, beside the trip's
    /// own estimates (`updateEstimates`), which already give time and
    /// distance. From iOS 27 each choice also carries its own travel
    /// estimates, which the route list shows, so the time and distance leave
    /// the text there (`systemShowsEstimates`).
    ///
    /// - Title: time and cameras ("19 min · 3 cameras"); cameras only when the
    ///   system shows the time.
    /// - Detail: distance and main road ("12.5 mi · via Main St") for the
    ///   pick; for an alternative, how it compares ("8 min faster · 3 more
    ///   cameras").
    /// - Selected: distance and main road, never the title's facts again.
    ///
    /// - Parameters:
    ///   - cameras: cameras on the route after the user's camera filter, as
    ///     the phone's Cameras stat counts them.
    ///   - road: the road most of the route follows, if known.
    static func choice(cameras: Int, time: String, distance: String, road: String?, context: ChoiceContext,
                       systemShowsEstimates: Bool = false) -> ChoiceText {
        let count = cameraCount(cameras)
        let via = road.map { "via \($0)" }
        let routeFacts = systemShowsEstimates
            ? unique([via.map(capitalized) ?? "", ""])
            : unique([[distance, via].compactMap { $0 }.joined(separator: " \u{00B7} "), distance])
        let summary = systemShowsEstimates ? [count] : ["\(time) \u{00B7} \(count)", count]
        let additional: [String]
        switch context {
        case .pick:
            additional = routeFacts
        case let .alternative(seconds, cameraDifference):
            let versusTime = timeComparison(seconds)
            additional = unique(["\(versusTime) \u{00B7} \(cameraComparison(cameraDifference))", versusTime])
        }
        return ChoiceText(summary: summary, additional: additional, selection: routeFacts)
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// "4 min faster", "2 min slower", "Same time" (under half a minute).
    static func timeComparison(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "Same time" }
        let minutes = Int((abs(seconds) / 60).rounded())
        guard minutes > 0 else { return "Same time" }
        return seconds < 0 ? "\(minutes) min faster" : "\(minutes) min slower"
    }

    /// "2 more cameras", "1 fewer camera", "Same cameras".
    static func cameraComparison(_ difference: Int) -> String {
        let n = abs(difference)
        let noun = n == 1 ? "camera" : "cameras"
        if difference == 0 { return "Same cameras" }
        return difference > 0 ? "\(n) more \(noun)" : "\(n) fewer \(noun)"
    }

    /// The street the longest stretch of the route follows.
    static func mainRoad(_ maneuvers: [ValhallaManeuver]) -> String? {
        maneuvers
            .filter { !($0.streetNames.first ?? "").isEmpty }
            .max { $0.length < $1.length }?
            .streetNames.first
    }

    private static func unique(_ variants: [String]) -> [String] {
        var seen = Set<String>()
        return variants.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Finding a route

    /// The routing spinner's title variants.
    static let findingRouteTitles = ["Finding a route", "Routing"]

    /// The line under the spinner: what the planner is doing.
    static func routingStatus(_ status: TripPlanner.Status?) -> String {
        switch status {
        case .locating: return "Looking up the place"
        case .waitingForLocation: return "Waiting for your location"
        case .fetchingCameras: return "Loading cameras"
        case .calculating, nil: return "Planning around cameras"
        case .recheckingCameras: return "Checking cameras on the detour"
        }
    }

    // MARK: - Avoidance levels

    /// The detail line under each level in the car's list.
    static func levelDetail(_ level: AvoidanceLevel) -> String {
        switch level {
        case .low: return "Shortest detours"
        case .balanced: return "Avoids most cameras"
        case .high: return "Wider berth, longer detours"
        case .max: return "Widest berth, longest detours"
        }
    }

    // MARK: - Lists

    /// Some cars keep reporting the unrestricted maximum while limiting lists
    /// to 12 (CoMaps found a car reporting 24), so while lists are limited
    /// the limit is at most 12.
    static let limitedListCount = 12

    static func listLimit(reported: Int, listsLimited: Bool) -> Int {
        listsLimited ? min(reported, limitedListCount) : reported
    }

    /// The destination list's sections within `limit` items: search and the
    /// categories always, then as many recents as fit.
    static func destinationCounts(categories: Int, recents: Int, limit: Int) -> (categories: Int, recents: Int) {
        let fixed = min(limit - 1, categories)
        return (max(0, fixed), max(0, min(recents, limit - 1 - max(0, fixed))))
    }
}

/// Which of the trip flow's states the car is in, from the planner's and
/// guidance's state. Guidance wins, then planning, then a plan waiting to be
/// started. A plan that guidance has been asked for is not previewed again,
/// so the car goes back to browsing after a trip ends.
enum CarPlayTripPhase: Equatable {
    case browsing
    case planning
    case previewing
    case starting
    case navigating

    static func of(isPlanning: Bool, hasPlan: Bool, startAttempted: Bool,
                   isStarting: Bool, isActive: Bool, awaitingStart: Bool) -> CarPlayTripPhase {
        if isActive { return .navigating }
        if isStarting || awaitingStart { return .starting }
        if isPlanning { return .planning }
        if hasPlan && !startAttempted { return .previewing }
        return .browsing
    }
}

/// What became of the guidance start the car asked for.
///
/// `NavigationSessionController.startError` stays set until the next start
/// begins, so an error on its own can be an earlier attempt's. The car notes
/// the start count its own start will have and reads only that start's
/// outcome: nothing until the count reaches it; then active is a start, and
/// no longer starting with an error is a failure.
enum CarPlayStartOutcome: Equatable {
    case pending
    case started
    case failed

    static func of(attempt: Int, startCount: Int, isStarting: Bool, isActive: Bool, hasError: Bool) -> CarPlayStartOutcome {
        guard startCount >= attempt else { return .pending }
        if isActive { return .started }
        if isStarting { return .pending }
        return hasError ? .failed : .started
    }
}

/// The map template's navigation bar outside guidance: the trip flow's
/// buttons, combined with the scene's own (Done while panning; the debug
/// Simulate button).
enum CarPlayTripBar {

    enum Button: Equatable {
        case destination
        case cancel
        case routing
        case avoidance
        case starting

        var title: String {
            switch self {
            case .destination: return "Destination"
            case .cancel: return "Cancel"
            case .routing: return "Routing\u{2026}"
            case .avoidance: return "Avoidance"
            case .starting: return "Starting\u{2026}"
            }
        }

        /// Status buttons show what is happening and do nothing.
        var isEnabled: Bool { self != .routing && self != .starting }
    }

    static func leading(_ phase: CarPlayTripPhase) -> [Button] {
        switch phase {
        case .browsing: return [.destination]
        case .planning: return [.cancel]
        case .previewing: return [.avoidance]
        case .starting, .navigating: return []
        }
    }

    static func trailing(_ phase: CarPlayTripPhase) -> [Button] {
        switch phase {
        case .planning: return [.routing]
        case .previewing: return [.cancel]
        case .starting: return [.starting]
        case .browsing, .navigating: return []
        }
    }

    /// The bar to show. During guidance the scene's bar alone. Otherwise the
    /// trip's leading buttons come first, then the scene's, at most two a
    /// side (`CPMapTemplate.h`); the scene's trailing buttons (Done while
    /// panning) replace the trip's, since panning needs its way out.
    static func merge<B>(trip: (leading: [B], trailing: [B]), scene: (leading: [B], trailing: [B]),
                         navigating: Bool) -> (leading: [B], trailing: [B]) {
        if navigating { return scene }
        let leading = Array((trip.leading + scene.leading).prefix(2))
        let trailing = scene.trailing.isEmpty ? Array(trip.trailing.prefix(2)) : scene.trailing
        return (leading, trailing)
    }
}
