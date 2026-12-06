import CoreLocation
import Foundation
import os
import Synchronization
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI

/// The planner settings a guidance session reads once at start, from the same
/// `UserDefaults` keys the route planner's own controls write.
struct RoutePlanOptions: Sendable {
    var avoidanceLevel: AvoidanceLevel
    var useFOV: Bool
    var costing: String
    var useMetric: Bool

    static let avoidanceLevelKey = "avoidanceLevel"
    static let useMetricKey = DistanceUnits.storageKey
    /// What the slider shows when nothing is stored. Preview, start and reroute
    /// all read through this, so an untouched slider means the same level
    /// everywhere.
    static let defaultAvoidanceLevel = AvoidanceLevel.balanced

    /// The stored level, or the slider's default when the key is absent.
    /// `UserDefaults.integer(forKey:)` can't tell absent from 0 (Low).
    static func storedAvoidanceLevel(_ defaults: UserDefaults = .standard) -> AvoidanceLevel {
        (defaults.object(forKey: avoidanceLevelKey) as? Int)
            .flatMap(AvoidanceLevel.init(rawValue:)) ?? defaultAvoidanceLevel
    }

    /// `useFOV` is false and `costing` is "auto" to match `TripPlanner`: wedge
    /// avoidance lets a route pass directly behind a camera pole, so planning
    /// always keeps physical distance from the whole camera.
    static func fromDefaults(_ defaults: UserDefaults = .standard) -> RoutePlanOptions {
        RoutePlanOptions(
            avoidanceLevel: storedAvoidanceLevel(defaults),
            useFOV: false,
            costing: "auto",
            useMetric: defaults.bool(forKey: useMetricKey)
        )
    }
}

/// The avoidance level a trip's reroutes plan at. It starts as the stored
/// level when guidance starts and changes only when the driver picks another
/// level during the trip (the car's options panel). Moving the phone's slider
/// mid-trip doesn't reach it, as before. The route provider reads it on every
/// reroute, from Ferrostar's reroute task, so it is locked.
final class RerouteAvoidance: Sendable {
    private let stored: Mutex<AvoidanceLevel>

    init(_ level: AvoidanceLevel) {
        stored = Mutex(level)
    }

    var level: AvoidanceLevel { stored.withLock { $0 } }

    func set(_ level: AvoidanceLevel) {
        stored.withLock { $0 = level }
    }
}

struct RoutePlanStats: Sendable {
    let avoidedCount: Int
    let totalCount: Int
    let date: Date
}

/// Generates guidance routes from the on-device engine.
///
/// FerrostarCore calls this for the first route and again for every reroute,
/// which is what keeps camera avoidance alive for the whole trip: a reroute is
/// a fresh run of the progressive-avoidance planner from the current position,
/// not a plain shortest path.
final class FlckdRouteProvider: CustomRouteProvider, Sendable {

    private static let log = Logger(subsystem: "io.vws.app.flckd", category: "navigation")

    /// How far a candidate's length may differ from the previewed route's
    /// before it is assumed to be a different route. Valhalla is deterministic,
    /// so the OSRM re-issue should match exactly; the tolerance absorbs
    /// rounding between the native summary's kilometres and OSRM's metres.
    private static let distanceTolerance = 0.02

    private let routing: ValhallaRoutingService
    private let options: RoutePlanOptions
    private let avoidance: RerouteAvoidance?
    private let cameras: @Sendable (BoundingBox) async -> [SurveillanceCamera]
    private let planned: @Sendable (Result<RoutePlanStats, Error>) -> Void

    /// With `avoidance`, each reroute plans at its level at the time of
    /// asking; without, at `options.avoidanceLevel`.
    init(
        routing: ValhallaRoutingService,
        options: RoutePlanOptions,
        avoidance: RerouteAvoidance? = nil,
        cameras: @escaping @Sendable (BoundingBox) async -> [SurveillanceCamera],
        planned: @escaping @Sendable (Result<RoutePlanStats, Error>) -> Void
    ) {
        self.routing = routing
        self.options = options
        self.avoidance = avoidance
        self.cameras = cameras
        self.planned = planned
    }

    /// The level the next reroute plans at.
    var avoidanceLevel: AvoidanceLevel { avoidance?.level ?? options.avoidanceLevel }

    /// Reports through `planned` on every exit, including the guard: that
    /// callback is how the session controller learns a reroute stopped being
    /// in flight, so a path that threw without reporting would latch it on.
    func getRoutes(userLocation: UserLocation, waypoints: [Waypoint]) async throws -> [Route] {
        do {
            guard let last = waypoints.last else { throw NavigationError.noWaypoints }
            let origin = userLocation.coordinates.clLocationCoordinate2D
            let destination = last.coordinate.clLocationCoordinate2D
            let corridor = Self.corridorBounds(from: origin, to: destination)
            let corridorCameras = await cameras(corridor)

            let heading = userLocation.courseOverGround.map { Double($0.degrees) }
            let level = avoidanceLevel
            #if DEBUG
            // Ferrostar only asks this provider for reroutes; record each one
            // so a field report of a reroute past cameras has evidence.
            let plan = try await routing.timedRouteWithProgressiveAvoidance(
                from: origin,
                to: destination,
                cameras: corridorCameras,
                useFOV: options.useFOV,
                costing: options.costing,
                level: level,
                heading: heading,
                trigger: .reroute
            )
            #else
            let plan = try await routing.routeWithProgressiveAvoidance(
                from: origin,
                to: destination,
                cameras: corridorCameras,
                useFOV: options.useFOV,
                costing: options.costing,
                level: level,
                heading: heading
            )
            #endif
            let response = try await routing.navigationResponse(for: plan, useMetric: options.useMetric)
            guard let chosen = Self.select(try Self.routes(fromOSRM: response), for: plan) else {
                throw NavigationError.noRouteInResponse
            }
            let stats = RoutePlanStats(
                avoidedCount: plan.avoidedCount,
                totalCount: plan.totalCount,
                date: Date()
            )
            Self.log.info("guidance route: avoided \(stats.avoidedCount) of \(stats.totalCount) corridor cameras")
            planned(.success(stats))
            return [chosen]
        } catch {
            Self.log.error("guidance route failed: \(error.localizedDescription, privacy: .public)")
            planned(.failure(error))
            throw error
        }
    }

    static func routes(fromOSRM data: Data) throws -> [Route] {
        // Valhalla's OSRM serializer emits polyline6 by default, and the
        // request asks for it explicitly.
        try createOsrmResponseParser(polylinePrecision: 6).parseResponse(response: data)
    }

    /// Finds the previewed route in the OSRM re-issue of its own request.
    ///
    /// The index alone would be enough if the engine were guaranteed to order
    /// candidates identically across response formats. Checking the length
    /// first makes a mismatch degrade to the primary route instead of silently
    /// navigating an alternate the user never saw.
    static func select(_ routes: [Route], for plan: RoutePlan) -> Route? {
        guard !routes.isEmpty else { return nil }
        let expected = plan.route.distanceKm * 1000
        if expected > 0, routes.indices.contains(plan.candidateIndex) {
            let candidate = routes[plan.candidateIndex]
            if abs(candidate.distance - expected) <= expected * distanceTolerance {
                return candidate
            }
        }
        return routes.first
    }

    static func corridorBounds(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D
    ) -> BoundingBox {
        let bufferKm = ValhallaRoutingService.corridorBufferKm
        let latBuffer = bufferKm / 111.0
        let lonBuffer = bufferKm / (111.0 * cos(((start.latitude + end.latitude) / 2) * .pi / 180))
        return BoundingBox(
            south: min(start.latitude, end.latitude) - latBuffer,
            west: min(start.longitude, end.longitude) - lonBuffer,
            north: max(start.latitude, end.latitude) + latBuffer,
            east: max(start.longitude, end.longitude) + lonBuffer
        )
    }
}
