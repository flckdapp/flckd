import CoreLocation
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI

/// Everything the driving screen draws, lifted out of the session.
///
/// A plain value rather than the controller itself. It keeps the one place
/// that reads session state down to a handful of lines, and it is the only
/// reason the screen can be put in a preview at all: Ferrostar's
/// `NavigationState` has an internal initialiser, so a state cannot be built
/// outside its own module.
///
/// Built by `init(session:cameras:voiceEnabled:showsRerouteResult:)` outside
/// any view, so the phone's driving screen and CarPlay draw the same values.
struct NavigationSnapshot {
    var instruction: VisualInstruction?
    var progress: TripProgress?
    /// Qualified because MapKit's SwiftUI layer has a `UserLocation` too.
    var userLocation: FerrostarCoreFFI.UserLocation?
    var remainingGeometry: [CLLocationCoordinate2D] = []
    var motionGeometry: [CLLocationCoordinate2D] = []
    var isOnRoute = true
    var destinationName: String = "Destination"
    var destinationCoordinate: CLLocationCoordinate2D?
    var cameras: [SurveillanceCamera] = []
    /// The cameras on the route shown and those the car has passed, for
    /// marker styles; nil with no route (every marker in the usual style).
    var cameraMarks: RouteCameraMarks?
    /// The parts of the route shown that cameras ahead can see, drawn in a
    /// warning colour over the route line; nil for none.
    var cameraStretches: RouteCameraStretches?
    /// Suspected locations to draw, when the user turned them on. Drawn
    /// only by a map that culls to its visible region (CarPlay's).
    var suspectedLocations: [SuspectedLocation] = []
    var status: NavigationStatus = .quiet
    var voiceMode: TripVoiceMode = .all
    var voiceEnabled: Bool = true
}

extension NavigationSnapshot {

    /// The snapshot of a live session.
    ///
    /// - Parameters:
    ///   - session: read and nothing else. No position is computed here
    ///     beyond choosing between Ferrostar's raw and snapped fixes, and
    ///     nothing is snapped, spoken or fetched.
    ///   - cameras: the cameras the previewed route was planned against. The
    ///     controller keeps its own copy to fence reroutes against but does
    ///     not publish it, so the route planner hands them down for drawing.
    ///   - voiceEnabled: the master Voice setting.
    ///   - showsRerouteResult: whether the result of the last reroute is still
    ///     on screen. Each host times its own notice.
    @MainActor init(
        session: NavigationSessionController,
        cameras: [SurveillanceCamera],
        voiceEnabled: Bool,
        showsRerouteResult: Bool
    ) {
        let state = session.state
        var puck = state?.preferredUserLocation
        var followsRoute = state?.currentDeviation == .noDeviation
        if case let .navigating(_, raw, snapped, _, _, _, _, deviation, _, _, _)? = state?.tripState {
            let choice = PuckPosition.choose(raw: raw, snapped: snapped, deviated: deviation != .noDeviation)
            puck = choice.location
            followsRoute = choice.followsRoute
        }
        self.init(
            instruction: state?.currentVisualInstruction,
            progress: state?.currentProgress,
            userLocation: puck,
            remainingGeometry: Self.remainingGeometry(of: session),
            motionGeometry: Self.motionGeometry(of: session),
            isOnRoute: followsRoute,
            destinationName: session.destination?.name ?? "Destination",
            destinationCoordinate: session.destination?.coordinate,
            cameras: cameras,
            cameraMarks: session.routeCameraProgress.marks,
            cameraStretches: session.routeCameraProgress.stretches,
            status: Self.status(of: session, showsRerouteResult: showsRerouteResult),
            voiceMode: session.voiceMode,
            voiceEnabled: voiceEnabled
        )
    }

    /// The snapshot with no guidance running: the puck at the latest fix and
    /// the nearby cameras, as the phone's map shows them. No route, no
    /// destination.
    ///
    /// Off route, so the map moves the puck straight between fixes instead of
    /// along a route it doesn't have. Ferrostar's conversion drops CoreLocation's
    /// negative "invalid" speed and course, so the map keeps its last heading
    /// and the slowest zoom when the fix has neither.
    static func idle(location: CLLocation?, cameras: [SurveillanceCamera] = []) -> NavigationSnapshot {
        NavigationSnapshot(userLocation: location.map { FerrostarCoreFFI.UserLocation(clLocation: $0) }, isOnRoute: false,
                           cameras: cameras)
    }

    /// The part of the route still ahead.
    ///
    /// Ferrostar already splits the route into steps and says which are left,
    /// so this is a concatenation of what it reports rather than anything
    /// worked out here. Until the first fix arrives there are no remaining
    /// steps, and the whole route stands in.
    @MainActor private static func remainingGeometry(of session: NavigationSessionController) -> [CLLocationCoordinate2D] {
        if let steps = session.state?.remainingSteps, !steps.isEmpty {
            return steps.flatMap(\.geometry).map(\.clLocationCoordinate2D)
        }
        return session.currentRoute?.geometry.map(\.clLocationCoordinate2D) ?? []
    }

    @MainActor private static func motionGeometry(of session: NavigationSessionController) -> [CLLocationCoordinate2D] {
        guard let route = session.currentRoute, let remaining = session.state?.remainingSteps else { return [] }
        let current = max(0, route.steps.count - remaining.count)
        // Include the just-completed step for the presentation buffer without
        // letting an earlier crossing of a looping route win projection.
        return route.steps[max(0, current - 1)..<min(route.steps.count, current + 2)]
            .flatMap(\.geometry).map(\.clLocationCoordinate2D)
    }

    @MainActor private static func status(of session: NavigationSessionController, showsRerouteResult: Bool) -> NavigationStatus {
        if session.isRerouting || session.state?.isCalculatingNewRoute == true {
            return .rerouting
        }
        if session.rerouteFailed {
            return .rerouteFailed
        }
        if showsRerouteResult, let reroute = session.lastReroute {
            return .rerouted(avoided: reroute.avoidedCount, total: reroute.totalCount)
        }
        return .quiet
    }
}
