import CarPlay
import Foundation
@preconcurrency import FerrostarCoreFFI

/// The pure half of guidance on the car's screen: what each maneuver card
/// says, which slots it fills, the lanes, and when estimates are worth
/// sending. `CarPlayGuidanceSession` turns these values into CarPlay objects.
///
/// The patterns are other apps': instruction variants longest first, a
/// maneuver's `initialTravelEstimates` set once and counted down by CarPlay,
/// and the card rebuilt only when what it shows changes (Ferrostar's
/// `CarPlayModels`); a lane strip in the second slot with a symbol-only style
/// and a "Then" maneuver after it (CoMaps, Organic Maps, Apple's guide);
/// trip time floored at a minute (Mapbox); Ferrostar's distance rounding.
enum CarPlayGuidance {

    // MARK: - Maneuver Text

    /// One maneuver card's content, without images.
    struct Maneuver: Equatable {
        /// Longest first, at least one, no duplicates.
        var instructionVariants: [String]
        /// The SF Symbol `ManeuverType` draws, the phone's arrow.
        var symbolName: String
        /// "Exit 12B", for the card's badge and the cluster.
        var exitLabel: String?
        var maneuverType: CPManeuverType
        var junctionType: CPJunctionType
        var trafficSide: CPTrafficSide
        /// The road after the maneuver, for the cluster.
        var roadFollowingVariants: [String]
    }

    /// The card for the maneuver a banner describes. Valhalla puts the
    /// upcoming maneuver in the current step's banner, so `content` is the
    /// banner of the step that ends at the maneuver and `roundaboutExit` the
    /// exit number of the step after it, as the phone's speech reads them.
    static func maneuver(
        content: VisualInstructionContent?,
        secondary: VisualInstructionContent? = nil,
        roundaboutExit: UInt8? = nil,
        roadAfter: String? = nil,
        drivingSide: DrivingSide? = nil,
        fallback: String
    ) -> Maneuver {
        let type = ManeuverType(
            osrmType: content?.maneuverType,
            modifier: content?.maneuverModifier,
            roundaboutExitDegrees: content?.roundaboutExitDegrees
        )
        let label = content == nil ? fallback : type.displayLabel
        let road = clean(roadAfter)
        return Maneuver(
            instructionVariants: instructionVariants(text: content?.text, secondary: secondary?.text, label: label,
                                                     preposition: preposition(for: content?.maneuverType)),
            symbolName: content == nil ? ManeuverType.start.symbolName : type.symbolName,
            exitLabel: exitLabel(content?.exitNumbers ?? []),
            maneuverType: cpManeuverType(type: content?.maneuverType, modifier: content?.maneuverModifier,
                                         roundaboutExit: roundaboutExit),
            junctionType: junctionType(content?.maneuverType),
            trafficSide: drivingSide == .left ? .left : .right,
            roadFollowingVariants: road.map { [$0] } ?? []
        )
    }

    /// The instruction in up to three lengths, longest first, as CarPlay
    /// shows the longest that fits (Apple's guide: "Turn Right on Solar
    /// Circle", ..., "Turn Right"). The banner text is what the phone's turn
    /// card shows: the road, or for ramps and forks the signed destination,
    /// or a whole sentence when the road has no name. The longest variant
    /// joins the action to it; then the banner text; the action alone is
    /// always there.
    static func instructionVariants(text: String?, secondary: String?, label: String,
                                    preposition: String = "onto") -> [String] {
        var primary = clean(text)
        // Valhalla writes a sentence ("Turn right.") when it has no name.
        let sentence = primary?.hasSuffix(".") == true
        if sentence, let text = primary { primary = clean(String(text.dropLast())) }
        let extra = clean(secondary)
        var variants: [String] = []
        if let primary {
            let full = sentence ? primary : "\(label) \(preposition) \(primary)"
            variants.append(extra.map { "\(full) \u{00B7} \($0)" } ?? full)
            variants.append(primary)
        }
        variants.append(label)
        var seen = Set<String>()
        let unique = variants.filter { seen.insert($0).inserted }
        // Stable, so equal lengths keep their order.
        return unique.enumerated().sorted { a, b in
            a.element.count != b.element.count ? a.element.count > b.element.count : a.offset < b.offset
        }.map(\.element)
    }

    /// How the action joins the banner text: ramps and forks are signed with
    /// where they lead, arrival names the place, the rest name a road.
    static func preposition(for type: FerrostarCoreFFI.ManeuverType?) -> String {
        switch type {
        case .onRamp, .offRamp, .fork: return "toward"
        case .arrive: return "at"
        case .continue, .notification: return "on"
        default: return "onto"
        }
    }

    /// "Exit 12B" from the banner's exit numbers, as the phone's card writes
    /// them; nil when there are none.
    static func exitLabel(_ exits: [String]) -> String? {
        let numbers = exits.compactMap(clean)
        return numbers.isEmpty ? nil : "Exit \(numbers.joined(separator: ", "))"
    }

    private static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: - Cluster Metadata

    /// The cluster's maneuver type for an OSRM banner (Apple's table in the
    /// CarPlay guide, "Maneuver types"). A roundabout with a known exit
    /// number is that exit, as Organic Maps maps it.
    static func cpManeuverType(
        type: FerrostarCoreFFI.ManeuverType?,
        modifier: FerrostarCoreFFI.ManeuverModifier?,
        roundaboutExit: UInt8?
    ) -> CPManeuverType {
        func turn(straight: CPManeuverType) -> CPManeuverType {
            switch modifier {
            case .sharpRight: return .sharpRightTurn
            case .right: return .rightTurn
            case .slightRight: return .slightRightTurn
            case .straight, nil: return straight
            case .slightLeft: return .slightLeftTurn
            case .left: return .leftTurn
            case .sharpLeft: return .sharpLeftTurn
            case .uTurn: return .uTurn
            }
        }
        func side(left: CPManeuverType, right: CPManeuverType, none: CPManeuverType) -> CPManeuverType {
            switch modifier {
            case .sharpRight, .right, .slightRight: return right
            case .sharpLeft, .left, .slightLeft: return left
            default: return none
            }
        }
        guard let type else { return .noTurn }
        switch type {
        case .turn: return turn(straight: .straightAhead)
        case .newName: return turn(straight: .straightAhead)
        case .continue: return turn(straight: .followRoad)
        case .depart: return modifier == .uTurn ? .startRouteWithUTurn : .startRoute
        case .arrive: return side(left: .arriveAtDestinationLeft, right: .arriveAtDestinationRight, none: .arriveAtDestination)
        case .merge: return side(left: .keepLeft, right: .keepRight, none: .followRoad)
        case .onRamp: return .onRamp
        case .offRamp: return side(left: .highwayOffRampLeft, right: .highwayOffRampRight, none: .offRamp)
        case .fork: return side(left: .keepLeft, right: .keepRight, none: .followRoad)
        case .endOfRoad: return side(left: .leftTurnAtEnd, right: .rightTurnAtEnd, none: .straightAhead)
        case .roundabout, .rotary, .roundaboutTurn:
            if modifier == .uTurn { return .uTurnAtRoundabout }
            return roundaboutExitType(roundaboutExit) ?? .enterRoundabout
        case .exitRoundabout, .exitRotary: return .exitRoundabout
        case .notification: return .followRoad
        }
    }

    /// `roundaboutExit1` to `roundaboutExit19`, which are consecutive.
    static func roundaboutExitType(_ exit: UInt8?) -> CPManeuverType? {
        guard let exit, (1...19).contains(exit) else { return nil }
        return CPManeuverType(rawValue: CPManeuverType.roundaboutExit1.rawValue + UInt(exit) - 1)
    }

    static func junctionType(_ type: FerrostarCoreFFI.ManeuverType?) -> CPJunctionType {
        switch type {
        case .roundabout, .rotary, .roundaboutTurn, .exitRoundabout, .exitRotary: return .roundabout
        default: return .intersection
        }
    }

    /// How close the maneuver is, for the cluster. Apple's guide: "When
    /// approaching a maneuver, the maneuver state should transition from
    /// continue → initial → prepare → execute → continue." Continue lasts
    /// until the farthest point the phone would speak about the turn (its
    /// first spoken countdown distance for a step this long, or 2 km when
    /// the step gets none); prepare and execute use Organic Maps' 500 m and
    /// 50 m.
    static func maneuverState(distanceToManeuver meters: Double, stepLength: Double, units: DistanceUnits) -> CPManeuverState {
        let distance = clean(meters)
        if distance <= executeDistance { return .execute }
        if distance <= prepareDistance { return .prepare }
        if distance <= continueThreshold(stepLength: stepLength, units: units) { return .initial }
        return .continue
    }

    static let executeDistance = 50.0
    static let prepareDistance = 500.0
    static let continueFallback = 2_000.0

    /// Beyond this the state is continue: the first spoken countdown for a
    /// step this long, never inside the prepare band.
    static func continueThreshold(stepLength: Double, units: DistanceUnits) -> Double {
        let first = GuidancePromptSchedule.approachThresholds(length: clean(stepLength), units: units).first?.meters
        return max(prepareDistance, first ?? continueFallback)
    }

    // MARK: - Lanes

    /// One lane as CarPlay's `CPLane` wants it: angles from -180 to 180, the
    /// highlighted one kept out of the rest.
    struct Lane: Equatable {
        var preferred: Bool
        var highlightedAngle: Double?
        var angles: [Double]
    }

    /// Ferrostar's lanes as CarPlay lanes. A lane Valhalla marks active is
    /// preferred, with its active direction (or its first direction)
    /// highlighted; the others are not good. Ferrostar carries no "good but
    /// not best" flag, so no lane is merely good.
    static func lanes(_ info: [LaneInfo]) -> [Lane] {
        info.map { lane in
            var angles: [Double] = []
            for direction in lane.directions {
                if let angle = laneAngle(direction), !angles.contains(angle) { angles.append(angle) }
            }
            if angles.isEmpty { angles = [0] }
            guard lane.active else { return Lane(preferred: false, highlightedAngle: nil, angles: angles) }
            let highlighted = lane.activeDirection.flatMap(laneAngle) ?? angles[0]
            return Lane(preferred: true, highlightedAngle: highlighted, angles: angles.filter { $0 != highlighted })
        }
    }

    /// OSRM lane indications as angles. A U-turn swings left: every region
    /// pack is a US state, so traffic is right-hand (as `ManeuverSymbol`).
    static func laneAngle(_ direction: String) -> Double? {
        switch direction.lowercased() {
        case "uturn", "u-turn", "u turn": return -180
        case "sharp left": return -135
        case "left": return -90
        case "slight left": return -45
        case "straight", "none": return 0
        case "slight right": return 45
        case "right": return 90
        case "sharp right": return 135
        default: return nil
        }
    }

    /// The arrow drawn for a lane in the strip: its highlighted direction if
    /// it has one, else its first.
    static func laneSymbolName(_ lane: Lane) -> String {
        switch lane.highlightedAngle ?? lane.angles.first ?? 0 {
        case ...(-157.5): return "arrow.uturn.left"
        case ...(-112.5): return "arrow.turn.left.down"
        case ...(-67.5): return "arrow.turn.up.left"
        case ..<(-22.5): return "arrow.up.left"
        case ..<22.5: return "arrow.up"
        case ..<67.5: return "arrow.up.right"
        case ..<112.5: return "arrow.turn.up.right"
        default: return "arrow.turn.right.down"
        }
    }

    /// What goes into the session for a route, in the chronological order
    /// `CPNavigationSession.h` requires for `addManeuvers:`: each step's
    /// maneuver, followed by its lane-strip maneuver when the step has lanes.
    enum RouteItem: Equatable {
        case maneuver(step: Int)
        case lanes(step: Int)
    }

    static func chronologicalItems(stepCount: Int, laneSteps: Set<Int>) -> [RouteItem] {
        (0..<max(0, stepCount)).flatMap { step -> [RouteItem] in
            laneSteps.contains(step) ? [.maneuver(step: step), .lanes(step: step)] : [.maneuver(step: step)]
        }
    }

    /// Each step's lanes, from the first of its banners that has any, in
    /// step order: the order lane guidances are added in
    /// (`addLaneGuidances:` is chronological too).
    static func plannedLanes(_ bannerLanes: [[[LaneInfo]?]]) -> [(step: Int, lanes: [LaneInfo])] {
        bannerLanes.enumerated().compactMap { step, banners in
            guard let lanes = banners.lazy.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
            return (step, lanes)
        }
    }

    // MARK: - Slots

    /// What the guidance card holds: the maneuver at the end of the current
    /// step, the lanes for it in the second slot when the banner has lanes
    /// (Apple's guide requires the second slot for lane guidance), and the
    /// next maneuver as "Then" when it comes soon after.
    struct Slots: Equatable {
        /// Index into the route's steps of the step that ends at the maneuver.
        var step: Int
        var lanes: [LaneInfo]?
        /// The step index of the "Then" maneuver.
        var then: Int?
    }

    /// - Parameters:
    ///   - completed: route steps already done.
    ///   - stepDistances: the length of every step of the route.
    ///   - lanes: the current banner's lanes.
    static func slots(completed: Int, stepDistances: [Double], lanes: [LaneInfo]?, units: DistanceUnits) -> Slots {
        let step = max(0, min(completed, stepDistances.count - 1))
        let next = step + 1
        // The "Then" maneuver ends the next step; it is shown when that step
        // is short, and never for the arrival step, which has no banner.
        let showsThen = next < stepDistances.count - 1 && isClose(stepDistances[next], units: units)
        let visibleLanes = (lanes?.isEmpty ?? true) ? nil : lanes
        return Slots(step: step, lanes: visibleLanes, then: showsThen ? next : nil)
    }

    /// Whether a maneuver this far after the previous one is shown with it.
    /// The same line the phone's spoken countdown draws: a step shorter than
    /// the last countdown distance (a quarter mile, or 200 m in metric) gets
    /// no countdown of its own (`GuidancePromptSchedule.approachThresholds`),
    /// so its maneuver follows too soon to wait for.
    static func isClose(_ meters: Double, units: DistanceUnits) -> Bool {
        guard meters.isFinite, meters >= 0 else { return false }
        return meters < thenThreshold(units)
    }

    static func thenThreshold(_ units: DistanceUnits) -> Double {
        let countdown = units == .metric ? GuidancePromptSchedule.metricCountdown : GuidancePromptSchedule.countdown
        return countdown.last?.meters ?? 0
    }

    // MARK: - Estimates

    /// Non-finite and negative values as zero.
    static func clean(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }

    /// Trip time, never under a minute, so the card never reads "0 min".
    static func tripSeconds(_ seconds: Double) -> Double {
        max(60, clean(seconds))
    }

    /// A distance in the unit the car should show, rounded the way
    /// Ferrostar's CarPlay models round it: feet below 289 m (roughly 0.18
    /// mi), else miles; metres below a kilometre, else kilometres.
    static func displayDistance(_ meters: Double, units: DistanceUnits) -> Measurement<UnitLength> {
        let distance = clean(meters)
        let short: UnitLength = units == .metric ? .meters : .feet
        let long: UnitLength = units == .metric ? .kilometers : .miles
        let threshold = units == .metric ? 1000.0 : 289.0
        let value = Measurement(value: distance, unit: UnitLength.meters).converted(to: distance <= threshold ? short : long)
        return Measurement(value: rounded(value.value, unit: value.unit), unit: value.unit)
    }

    private static func rounded(_ value: Double, unit: UnitLength) -> Double {
        func nearest(_ step: Double) -> Double { (value / step).rounded() * step }
        if unit == .feet || unit == .meters {
            if value < 50 { return nearest(5) }
            if value < 100 { return nearest(10) }
            if value < 500 { return nearest(50) }
            return nearest(100)
        }
        return value > 10 ? value.rounded() : (value * 10).rounded() / 10
    }

    /// What an estimate shows. Estimates go to CarPlay only when this
    /// changes: Apple's guide asks for updates "only when significant changes
    /// occur, such as when the number of remaining minutes changes".
    struct EstimateKey: Equatable {
        var distance: Measurement<UnitLength>
        var minutes: Int
    }

    static func tripKey(distance: Double, seconds: Double, units: DistanceUnits) -> EstimateKey {
        EstimateKey(distance: displayDistance(distance, units: units), minutes: Int((tripSeconds(seconds) / 60).rounded()))
    }

    /// The trip estimates' camera detail (iOS 27 `CPRouteDetail`): the
    /// cameras still ahead on the route by the route-count rule, as the
    /// route card and route choices count them. "3 cameras", "1 camera",
    /// "No cameras"; nil until the route's cameras are known.
    struct CameraDetail: Equatable {
        /// The camera type icon the app uses elsewhere.
        static let symbolName = "video.fill"
        var count: Int
        var text: String { CarPlayTripText.cameraCount(count) }
        /// Tinted (system red) while any camera is ahead; the label colour
        /// with none.
        var tinted: Bool { count > 0 }
    }

    static func cameraDetail(camerasAhead: Int?) -> CameraDetail? {
        camerasAhead.map { CameraDetail(count: max(0, $0)) }
    }

    static func stepKey(distance: Double, seconds: Double, units: DistanceUnits) -> EstimateKey {
        EstimateKey(distance: displayDistance(distance, units: units), minutes: Int((clean(seconds) / 60).rounded()))
    }

    // MARK: - Progress

    /// How many of the installed route's steps a state has completed, or nil
    /// when the state doesn't describe that route: until Ferrostar publishes
    /// a new route's first state, the state still describes the old one.
    static func completedSteps(routeSteps: [RouteStep], remaining: [RouteStep]?) -> Int? {
        guard let remaining, !remaining.isEmpty, remaining.count <= routeSteps.count else { return nil }
        let completed = routeSteps.count - remaining.count
        guard routeSteps[completed] == remaining[0] else { return nil }
        return completed
    }

    /// The estimate for the maneuver on the card: which step's maneuver it
    /// belongs to and how far and long until it.
    struct ManeuverEstimate: Equatable {
        var step: Int
        var distance: Double
        var seconds: Double
    }

    /// The maneuver estimate a state gives, or nil when it gives none.
    ///
    /// - It belongs to the maneuver on the card (`cardStep`), and only when
    ///   the state describes that step: a state from another route or step
    ///   would put its distance under the wrong maneuver.
    /// - Only with a banner. Ferrostar drops the banner while the car is
    ///   completely off the route, because the distance it still reports is
    ///   measured from the car's projection onto a road it has left. The
    ///   phone's Live Activity takes its turn distance from the same updates
    ///   and only those with a banner (`FerrostarCore` calls the widget
    ///   provider only then), so counting that distance down on the car's card
    ///   would have the two cards disagree until the car was back on the
    ///   route or rerouted. The card keeps its last estimate instead.
    static func maneuverEstimate(completed: Int?, cardStep: Int?, hasBanner: Bool,
                                 distance: Double, seconds: Double) -> ManeuverEstimate? {
        guard hasBanner, let completed, completed == cardStep else { return nil }
        return ManeuverEstimate(step: completed, distance: distance, seconds: seconds)
    }
}

// MARK: - Session State Machine

/// What the car's navigation session should do next, decided from what the
/// phone's guidance is doing and what the car is showing. Pure, so every
/// transition is tested without CarPlay.
enum CarPlayGuidanceMachine {

    /// A route's identity, cheap to compare on every fix: Ferrostar
    /// `Route`s are compared whole otherwise, geometry included.
    struct RouteIdentity: Equatable {
        var points: Int
        var steps: Int
        var distance: Double
    }

    /// What `NavigationSessionController` reports.
    struct Guidance: Equatable {
        var active: Bool
        /// The trip summary is set: guidance ended by arriving.
        var arrived: Bool
        var rerouting: Bool
        var route: RouteIdentity?
        /// Ferrostar has published a state for the current trip.
        var hasState: Bool
    }

    /// What the car is showing.
    struct Car: Equatable {
        var navigating: Bool
        var installed: RouteIdentity?
        var paused: Bool
    }

    enum Command: Equatable {
        /// Start a navigation session and install the route.
        case begin
        /// Install a new route and resume with it.
        case reroute
        case pauseForRerouting
        /// Resume on the installed route: the reroute failed.
        case resume
        /// Refresh the card and the estimates from the latest state.
        case update
        case finish
        case cancel
    }

    static func commands(guidance: Guidance, car: Car) -> [Command] {
        guard guidance.active, let route = guidance.route else {
            guard car.navigating else { return [] }
            return [guidance.arrived ? .finish : .cancel]
        }
        let update: [Command] = guidance.hasState ? [.update] : []
        guard car.navigating else {
            return guidance.rerouting ? [.begin, .pauseForRerouting] : [.begin] + update
        }
        if route != car.installed { return [.reroute] + update }
        if guidance.rerouting { return car.paused ? [] : [.pauseForRerouting] }
        if car.paused { return [.resume] + update }
        return update
    }
}

// MARK: - Appearance

/// The guidance card's colours for the car's light or dark setting, Mapbox's
/// defaults: white with the light trip estimates by day, black with the dark
/// ones by night. CarPlay adjusts the text colour itself.
enum CarPlayGuidanceAppearance {
    static func backgroundColor(for contentStyle: UIUserInterfaceStyle) -> UIColor {
        contentStyle == .dark ? .black : .white
    }

    static func tripEstimateStyle(for contentStyle: UIUserInterfaceStyle) -> CPTripEstimateStyle {
        contentStyle == .dark ? .dark : .light
    }
}
