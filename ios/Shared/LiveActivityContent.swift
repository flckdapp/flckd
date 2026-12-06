import Foundation

/// The camera half of the Live Activity's payload.
///
/// Its defaults are the state a freshly requested activity starts in: nothing
/// found yet, and scanning.
struct CameraActivityFields: Equatable, Sendable {
    var nearbyCameraCount: Int = 0
    var nearestCameraDistance: Double = -1
    var nearestCameraBearing: Double = 0
    var nearestCameraType: String = ""
    var isTracking: Bool = true
    /// The radius `nearbyCameraCount` counts within, in metres; nil until
    /// the camera path has said.
    var alertRadiusMeters: Double?
}

/// The navigation half. Absent, rather than zeroed, when no trip is running.
struct NavigationActivityFields: Equatable, Sendable {
    var maneuverCode: Int?
    var instruction: String?
    var distanceToNextTurnMeters: Double?
    var eta: Date?
    var isRerouting: Bool = false
}

/// Builds the Live Activity payload from both halves at once.
///
/// Camera proximity and guidance arrive from different places at different
/// rates, and `ContentState` is replaced wholesale on every update, so whoever
/// pushes last would otherwise erase the other's fields: a camera update a
/// second after a turn instruction would blank the turn, and the next turn
/// would blank the camera warning. Composing from both stores means neither
/// can happen.
enum LiveActivityContent {

    static func compose(
        camera: CameraActivityFields,
        navigation: NavigationActivityFields?, units: DistanceUnits? = nil
    ) -> SurveillanceActivityAttributes.ContentState {
        SurveillanceActivityAttributes.ContentState(
            nearbyCameraCount: camera.nearbyCameraCount,
            nearestCameraDistance: camera.nearestCameraDistance,
            nearestCameraBearing: camera.nearestCameraBearing,
            nearestCameraType: camera.nearestCameraType,
            isTracking: camera.isTracking,
            nextManeuverCode: navigation?.maneuverCode,
            nextManeuverInstruction: navigation?.instruction,
            distanceToNextTurnMeters: navigation?.distanceToNextTurnMeters,
            eta: navigation?.eta,
            isRerouting: navigation.map(\.isRerouting),
            distanceUnits: units,
            alertRadiusMeters: camera.alertRadiusMeters
        )
    }
}

/// Decides which guidance updates are worth one of ActivityKit's pushes.
///
/// Ferrostar hands over a new instruction on every location fix, which is about
/// once a second. Spending an update on a distance that moved eight metres buys
/// nothing, so an update is worth making when the lock screen would actually
/// draw something different: a new instruction, a different arrow, a distance
/// that reads differently, a new arrival minute, or the reroute spinner
/// appearing or going away.
struct NavigationUpdateThrottle {

    /// The fields behind what is currently on screen, not the last ones seen.
    private var lastPushed: NavigationActivityFields?
    private var lastUnits: DistanceUnits?

    /// The distance as the Live Activity draws it.
    ///
    /// Keyed on the drawn text rather than on metre buckets: buckets that
    /// don't line up with the text's rounding leave the old text on screen
    /// after it should have changed. With 50 m buckets the card kept reading
    /// "6.0 mi" for up to 50 m after CarPlay's maneuver card, which rounds the
    /// same way and updates as soon as its text changes, had moved to
    /// "5.9 mi". Far out this is also fewer updates than the buckets were:
    /// one per tenth of a mile, or per mile beyond ten.
    static func distanceText(forMeters meters: Double?, units: DistanceUnits) -> String? {
        guard let meters, meters.isFinite else { return nil }
        return units.turnDistanceText(meters)
    }

    /// The arrival time as drawn: to the minute.
    static func etaMinute(_ eta: Date?) -> Int? {
        guard let eta, eta.timeIntervalSinceReferenceDate.isFinite else { return nil }

        return Int((eta.timeIntervalSinceReferenceDate / 60).rounded(.down))
    }

    /// True when `fields` would change the lock screen. Records them as pushed
    /// when it answers true, so the caller must push if it does.
    mutating func shouldPush(_ fields: NavigationActivityFields, units: DistanceUnits) -> Bool {
        guard let last = lastPushed, let lastUnits else {
            recordPush(of: fields, units: units)
            return true
        }

        let changed = last.instruction != fields.instruction
            || last.maneuverCode != fields.maneuverCode
            || last.isRerouting != fields.isRerouting
            || Self.distanceText(forMeters: last.distanceToNextTurnMeters, units: lastUnits)
                != Self.distanceText(forMeters: fields.distanceToNextTurnMeters, units: units)
            || Self.etaMinute(last.eta) != Self.etaMinute(fields.eta)

        if changed { recordPush(of: fields, units: units) }
        return changed
    }

    /// Records fields that reached the screen some other way, such as the
    /// initial content of a newly requested activity.
    mutating func recordPush(of fields: NavigationActivityFields, units: DistanceUnits) {
        lastPushed = fields
        lastUnits = units
    }

    /// Forgets what is on screen, so the next update is pushed whatever it says.
    mutating func reset() {
        lastPushed = nil
        lastUnits = nil
    }
}

/// The guidance half's state and when it is worth a push: the newest turn,
/// the reroute flag, and the throttle.
///
/// A plain value so the decisions are testable without ActivityKit.
/// `LiveActivityManager` owns one and composes every payload from `fields`.
struct NavigationActivityFeed {

    /// The newest guidance fields, `nil` when no trip is running. Always the
    /// newest known values, including the ones the throttle decided not to
    /// spend a push on: a camera update that follows carries them for free.
    private(set) var fields: NavigationActivityFields?

    /// Owned here rather than passed with each instruction: Ferrostar hands
    /// over no instruction while the driver is completely off the route,
    /// which is exactly when a reroute runs, so the flag has to be settable
    /// without one.
    private(set) var rerouting = false

    private var throttle = NavigationUpdateThrottle()

    /// A new instruction from Ferrostar. True when it should be pushed.
    mutating func receive(_ instruction: NavigationActivityFields, units: DistanceUnits) -> Bool {
        var instruction = instruction
        instruction.isRerouting = rerouting
        fields = instruction
        return throttle.shouldPush(instruction, units: units)
    }

    /// The reroute spinner. True when the change should be pushed.
    ///
    /// Showing it is pushed at once. Taking it away is not: the turn held
    /// here is the one from before the reroute, and after a new route is
    /// accepted that turn and its distance are no longer on the route.
    /// Putting them back on screen while CarPlay's card already shows the new
    /// route's maneuver would have the two cards disagree, and if the car is
    /// completely off the new route as well, Ferrostar sends no instruction
    /// to correct it. So the spinner stays until Ferrostar's next instruction,
    /// which `receive` pushes with the spinner off: on an accepted route that
    /// is the route's first state, published straight after; after a failed
    /// reroute it is the next fix back on the old route.
    mutating func setRerouting(_ rerouting: Bool, units: DistanceUnits) -> Bool {
        self.rerouting = rerouting
        guard rerouting, var fields else { return false }
        fields.isRerouting = true
        self.fields = fields
        return throttle.shouldPush(fields, units: units)
    }

    /// Records the fields a newly requested activity opened with.
    mutating func recordPush(units: DistanceUnits) {
        guard let fields else { return }
        throttle.recordPush(of: fields, units: units)
    }

    /// The trip ended: no turn, no spinner, and nothing on screen to compare with.
    mutating func reset() {
        fields = nil
        rerouting = false
        throttle.reset()
    }
}
