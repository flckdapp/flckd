import Combine
import CoreLocation
import Foundation
import MapKit
import Observation
import os

// MARK: - Errors

/// Why a search or a route plan failed.
///
/// A value rather than a sentence so each screen can say it its own way. The
/// phone's wording lives with `RouteView`; a car screen can't tell the driver
/// to open Settings, so it needs the condition, not the phone's instructions.
enum TripPlanningError: Error, Equatable, Sendable {
    /// The route needs road data for these regions and they aren't installed.
    /// The origin's region comes first.
    case regionsNotDownloaded([USStateBounds])
    /// The engine has no region installed, and no specific region could be
    /// named for either end of the route.
    case noOfflineRegion
    /// No location fix arrived in time.
    case locationUnavailable
    /// The chosen place has no usable coordinate.
    case invalidDestination
    /// The search completion resolved to no place.
    case placeNotFound
    /// Resolving the search completion failed; `reason` is the system's text.
    case placeLookupFailed(reason: String)
    /// Destination search failed, usually for want of a connection.
    case searchUnavailable
    /// The engine found no route between the two ends.
    case noRoute
    /// Any other planning failure; `reason` is the underlying error's text.
    case routingFailed(reason: String)
}

// MARK: - Route Result

/// What the preview shows for a planned route.
struct RouteResult {
    let coordinates: [CLLocationCoordinate2D]
    let distanceMeters: Double
    let timeSeconds: Double
    let cameraCount: Int
    let avoidanceInfo: String
    let maneuvers: [ValhallaManeuver]
}

// MARK: - Route Choice

/// One of the routes a preview can offer for the current destination
/// (`TripPlanner.routeChoices`). The first is always the planner's own pick,
/// the route the phone previews.
struct RouteChoice: Identifiable {
    /// Position among the choices; 0 is the planner's pick.
    let id: Int
    let plan: RoutePlan
    /// The cameras that can see this route, by the phone's exposure rule,
    /// against every camera fetched for the choices, so routes outside the
    /// original corridor are counted too. Every type, as `exposedRouteCameras`
    /// holds them; screens apply the camera filter when they count.
    let exposedCameras: [SurveillanceCamera]
    /// `exposedCameras` after the user's camera-type filter: the number the
    /// choices were picked on and the number to show, as the phone's Cameras
    /// stat counts.
    let cameraCount: Int
    /// Every camera fetched for the choices: the plan's own plus any along
    /// alternatives outside the boxes the plan fetched. Guidance on this
    /// route gets these, as it gets `routeCameras` for the planner's pick.
    let cameras: [SurveillanceCamera]
    /// The planner request this choice belongs to. A newer plan or a reset
    /// makes it stale, and a stale choice can't be chosen.
    let generation: Int

    var distanceMeters: Double { plan.route.distanceKm * 1000 }
    var timeSeconds: Double { plan.route.timeSeconds }
    /// The cameras the plan's corridor held, as in the phone's summary.
    var corridorCameraCount: Int { plan.totalCount }
}

// MARK: - Trip Planner

/// Destination search, recents and camera-avoiding route planning, with no
/// view involved.
///
/// This used to be state inside `RouteView`. CarPlay has to search, plan and
/// start guidance while the phone's window may never have been opened, so the
/// work lives here, owned by `AppServices`, and `RouteView` draws it.
///
/// Each request gets a token. A newer request, or `reset()`, makes every
/// older one stale: a stale request returns `.superseded` at its next
/// suspension point without touching any state, so a slow plan can never
/// overwrite a newer destination or bring back a route the user cleared.
/// Nothing is cancelled: an engine call or camera fetch already under way
/// runs to completion and only its result is dropped, so a superseded plan
/// can still be routing while a newer one starts.
///
/// The synchronous start of each method runs before its first suspension.
/// Call them with `Task.immediate` when the caller wants that start (the
/// "Locating…" state, the chosen destination) applied in the same main-actor
/// turn as its own changes.
@Observable @MainActor
final class TripPlanner {

    /// How far a plan proceeded before it returned.
    enum PlanOutcome: Equatable, Sendable {
        case planned
        case failed(TripPlanningError)
        /// A newer request or a reset took over; nothing was changed.
        case superseded
    }

    /// What `routeChoices` found.
    enum ChoicesOutcome {
        case choices([RouteChoice])
        /// There's no finished plan to offer choices for.
        case unavailable
        /// A newer request or a reset took over while cameras were fetched.
        case superseded
    }

    /// What a plan in progress is doing.
    enum Status: Equatable, Sendable {
        case locating
        case waitingForLocation
        case fetchingCameras
        case calculating
        case recheckingCameras
    }

    /// Which planning pass a routing call is: the first, or the re-run after
    /// the route strayed outside the corridor and more cameras turned up.
    enum PlanPass: Sendable {
        case initial
        case recheck
    }

    /// Camera lookup for a box. Production uses `CameraStore`'s merged
    /// source; tests substitute one that needs no network.
    typealias CameraFetch = @MainActor (BoundingBox) async throws -> [SurveillanceCamera]

    /// One progressive-avoidance plan from `from` to `to`. Production calls
    /// the routing service (timed in debug builds); tests substitute one that
    /// needs no engine.
    typealias RoutePlanning = @MainActor (
        _ from: CLLocationCoordinate2D,
        _ to: CLLocationCoordinate2D,
        _ cameras: [SurveillanceCamera],
        _ level: AvoidanceLevel,
        _ pass: PlanPass
    ) async throws -> RoutePlan

    /// The user's latest fix. Production reads `LocationManager`; tests
    /// substitute a fixed answer so a real fix can't arrive mid-test.
    typealias LocationReader = @MainActor () -> CLLocation?

    /// Resolves a search completion to a place, or nil when nothing matches.
    /// Production uses `MKLocalSearch`; tests substitute one that needs no
    /// network.
    typealias PlaceResolver = @MainActor (MKLocalSearchCompletion) async throws -> MKMapItem?

    /// Runs a nearby category search. Production uses `MKLocalSearch`; tests
    /// substitute one that needs no network.
    typealias NearbySearch = @MainActor (MKLocalSearch.Request) async throws -> [MKMapItem]

    private static let log = Logger(subsystem: "io.vws.app.flckd", category: "routing")

    /// Half-width of the start-to-end box cameras are fetched for.
    nonisolated static let corridorFetchBufferKm: Double = 3.0
    /// Padding around the planned route when it strays outside that box.
    nonisolated static let routeFetchBufferKm: Double = 1.5
    /// Search results kept from the completer.
    nonisolated static let maxCompletions = 12

    // MARK: Observable state

    /// The place the current plan goes to. Kept when a plan fails so it can
    /// be retried.
    private(set) var destination: MKMapItem?
    /// The previewed route.
    private(set) var result: RouteResult?
    /// The plan behind `result`, kept because starting guidance re-issues
    /// the exact request that produced the previewed route rather than
    /// planning again: a fresh plan could legitimately return a different
    /// route from the one the user agreed to.
    private(set) var plan: RoutePlan?
    /// Every camera the plan considered, corridor and detour.
    private(set) var routeCameras: [SurveillanceCamera] = []
    /// The cameras that can see the planned route.
    private(set) var exposedRouteCameras: [SurveillanceCamera] = []
    private(set) var isPlanning = false
    private(set) var status: Status?
    private(set) var error: TripPlanningError?
    /// Whether guidance has been asked for on the current plan. The
    /// controller keeps `startError` until the next `start`, so without this
    /// the error from an abandoned attempt would reappear under the next
    /// route.
    private(set) var startAttempted = false
    private(set) var recents: [RecentDestination]
    /// The user's own region when its road data isn't installed.
    private(set) var missingHomeRegion: USStateBounds?

    var completions: [MKLocalSearchCompletion] { searchCompleter.results }
    /// The query `completions` answer, once the completer has answered one.
    var completionsQuery: String? { searchCompleter.resultsQuery }
    var isSearching: Bool { searchCompleter.isSearching }
    var searchError: TripPlanningError? { searchCompleter.failed ? .searchUnavailable : nil }

    /// The level the slider has stored, read when a plan starts.
    var avoidanceLevel: AvoidanceLevel {
        RoutePlanOptions.storedAvoidanceLevel(defaults)
    }

    // MARK: Dependencies and bookkeeping

    @ObservationIgnored private let locationManager: LocationManager
    @ObservationIgnored private let cameraStore: CameraStore
    @ObservationIgnored private let navigationController: NavigationSessionController
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetchCameras: CameraFetch
    @ObservationIgnored private let planRoute: RoutePlanning
    @ObservationIgnored private let resolvePlace: PlaceResolver
    @ObservationIgnored private let searchNearbyPlaces: NearbySearch
    @ObservationIgnored private let currentLocation: LocationReader
    @ObservationIgnored private let regionContaining: (CLLocationCoordinate2D) -> USStateBounds?
    @ObservationIgnored private let installedRegionIDs: () -> Set<String>
    @ObservationIgnored private let searchCompleter = SearchCompleter()
    @ObservationIgnored private let querySubject = PassthroughSubject<String, Never>()
    @ObservationIgnored private var querySubscription: AnyCancellable?
    /// The avoidance level of the last plan, so a slider release on the same
    /// level doesn't plan again.
    @ObservationIgnored private(set) var lastRoutedLevel = AvoidanceLevel.balanced.rawValue
    @ObservationIgnored private var generation = 0
    /// The boxes the current plan fetched cameras for, so route choices only
    /// fetch for the parts of alternatives outside them.
    @ObservationIgnored private var fetchedBoxes: [BoundingBox] = []

    /// `routingService` is the app's one instance, shared with guidance
    /// reroutes. It keeps no per-plan state: each call carries its own debug
    /// metrics, so overlapping plans (a superseded one still running, or a
    /// reroute) can't mix their samples.
    init(
        locationManager: LocationManager,
        cameraStore: CameraStore,
        navigationController: NavigationSessionController,
        routingService: ValhallaRoutingService,
        defaults: UserDefaults = .standard,
        fetchCameras: CameraFetch? = nil,
        planRoute: RoutePlanning? = nil,
        resolvePlace: PlaceResolver? = nil,
        searchNearby: NearbySearch? = nil,
        currentLocation: LocationReader? = nil,
        regionContaining: @escaping (CLLocationCoordinate2D) -> USStateBounds? = USStateBounds.region(containing:),
        installedRegionIDs: @escaping () -> Set<String> = { Set(RegionStore.installedRegions().map(\.id)) }
    ) {
        self.locationManager = locationManager
        self.cameraStore = cameraStore
        self.navigationController = navigationController
        self.defaults = defaults
        self.fetchCameras = fetchCameras ?? { bounds in try await cameraStore.fetchFromBestSource(in: bounds) }
        // Route planning always keeps physical distance from every camera
        // (full circles). FOV wedges are for live driving alerts only: wedge
        // avoidance lets a route pass directly behind a camera pole, which
        // looks wrong on the map.
        self.planRoute = planRoute ?? { from, to, cameras, level, pass in
            // Every plan here is for a preview, so keep the candidate pool a
            // preview may offer route choices from. Kept as it is: nothing is
            // compared unless `routeChoices` is asked for.
            #if DEBUG
            try await routingService.timedRouteWithProgressiveAvoidance(
                from: from, to: to, cameras: cameras,
                useFOV: false, level: level, trigger: pass == .initial ? .initial : .recheck,
                keepCandidates: true
            )
            #else
            try await routingService.routeWithProgressiveAvoidance(
                from: from, to: to, cameras: cameras,
                useFOV: false, level: level, keepCandidates: true
            )
            #endif
        }
        self.currentLocation = currentLocation ?? { locationManager.currentLocation }
        self.resolvePlace = resolvePlace ?? { completion in
            let search = MKLocalSearch(request: MKLocalSearch.Request(completion: completion))
            return try await search.start().mapItems.first
        }
        self.searchNearbyPlaces = searchNearby ?? { request in
            try await MKLocalSearch(request: request).start().mapItems
        }
        self.regionContaining = regionContaining
        self.installedRegionIDs = installedRegionIDs
        recents = RecentsStore.load(from: defaults)
        querySubscription = querySubject
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] query in
                // RunLoop.main delivers on the main thread.
                MainActor.assumeIsolated { self?.search(query) }
            }
    }

    // MARK: - Search

    /// Feeds a non-empty query to the debounced completer. Queries shorter
    /// than two characters are ignored when the debounce fires.
    func queryChanged(_ query: String) {
        querySubject.send(query)
    }

    /// Drops the completer's results; a pending debounced query still runs.
    func clearCompletions() {
        searchCompleter.results = []
    }

    /// Places of `category` around the user's latest fix, nearest first, at
    /// most `limit`. Searching sends Apple the category's name and the area
    /// around the fix, as typing it in the search field would (PRIVACY.md).
    /// Changes no planner state, so a result arriving after the user moved on
    /// does nothing unless the caller uses it.
    func searchNearby(_ category: PlaceCategory, limit: Int = PlaceCategory.resultLimit) async -> NearbyOutcome {
        guard let location = currentLocation() else { return .failed(.locationUnavailable) }
        do {
            let items = try await searchNearbyPlaces(category.request(around: location.coordinate))
            return .places(NearbyPlace.sorted(items, from: location, limit: limit))
        } catch {
            return .failed(.searchUnavailable)
        }
    }

    private func search(_ query: String) {
        guard query.count >= 2 else { return }
        // Bias results toward the user when we have a fix, but don't
        // require one: searching must work before location resolves.
        let region: MKCoordinateRegion?
        if let location = currentLocation() {
            region = MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: 50_000,
                longitudinalMeters: 50_000
            )
        } else {
            region = nil
        }
        searchCompleter.search(query, region: region)
    }

    // MARK: - Choosing a destination

    /// Resolves a search completion to a place, records it as a recent and
    /// plans to it. A failed lookup keeps the previous destination.
    func selectCompletion(_ completion: MKLocalSearchCompletion) async -> PlanOutcome {
        let token = beginRequest()
        isPlanning = true
        status = .locating

        let failure: TripPlanningError
        do {
            let resolved = try await resolvePlace(completion)
            guard isCurrent(token) else { return .superseded }
            if let item = resolved {
                destination = item
                RecentsStore.add(
                    name: item.name ?? completion.title,
                    subtitle: completion.subtitle,
                    coordinate: item.location.coordinate,
                    in: defaults
                )
                recents = RecentsStore.load(from: defaults)
                return await plan(to: item)
            }
            failure = .placeNotFound
        } catch {
            guard isCurrent(token) else { return .superseded }
            failure = .placeLookupFailed(reason: error.localizedDescription)
        }
        self.error = failure
        isPlanning = false
        status = nil
        return .failed(failure)
    }

    /// Plans to a recent destination and moves it to the top of the list.
    func selectRecent(_ recent: RecentDestination) async -> PlanOutcome {
        let coordinate = CLLocationCoordinate2D(latitude: recent.latitude, longitude: recent.longitude)
        let item = MKMapItem(
            location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
            address: nil
        )
        item.name = recent.name
        destination = item

        isPlanning = true
        status = .locating

        RecentsStore.add(name: recent.name, subtitle: recent.subtitle, coordinate: coordinate, in: defaults)
        recents = RecentsStore.load(from: defaults)

        return await plan(to: item)
    }

    /// Plans to a place found by a category search and records it as a
    /// recent.
    func selectPlace(_ place: NearbyPlace) async -> PlanOutcome {
        let item = place.mapItem
        destination = item
        isPlanning = true
        status = .locating
        RecentsStore.add(name: place.name, subtitle: place.subtitle, coordinate: place.coordinate, in: defaults)
        recents = RecentsStore.load(from: defaults)
        return await plan(to: item)
    }

    /// Plans again to the current destination.
    func retry() async -> PlanOutcome? {
        guard let destination else { return nil }
        error = nil
        return await plan(to: destination)
    }

    /// Plans again when the stored avoidance level differs from the one the
    /// current route was planned with.
    func replanIfAvoidanceChanged() async -> PlanOutcome? {
        guard avoidanceLevel.rawValue != lastRoutedLevel, let destination else { return nil }
        return await plan(to: destination)
    }

    /// Stores `level` where the phone's slider keeps it, so both screens
    /// show the same level, then plans again if it differs from the level
    /// of the current route.
    func setAvoidanceLevel(_ level: AvoidanceLevel) async -> PlanOutcome? {
        defaults.set(level.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        return await replanIfAvoidanceChanged()
    }

    // MARK: - Planning

    /// Plans a camera-avoiding route from the user's position to `place`.
    func plan(to place: MKMapItem) async -> PlanOutcome {
        let token = beginRequest()

        // A cold start often reaches here before the first GPS fix. Waiting
        // beats failing: show status and give CoreLocation up to 10 seconds.
        var maybeLocation = currentLocation()?.coordinate
        if maybeLocation == nil {
            isPlanning = true
            status = .waitingForLocation
            locationManager.requestAuthorizationIfNeeded()
            locationManager.startTracking()
            for _ in 0..<20 where maybeLocation == nil {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard isCurrent(token) else { return .superseded }
                maybeLocation = currentLocation()?.coordinate
            }
        }
        guard let userLocation = maybeLocation else {
            return fail(.locationUnavailable)
        }
        let destCoord = place.location.coordinate
        guard CLLocationCoordinate2DIsValid(destCoord) else {
            return fail(.invalidDestination)
        }

        isPlanning = true
        error = nil
        result = nil
        plan = nil
        startAttempted = false
        routeCameras = []
        exposedRouteCameras = []

        do {
            status = .fetchingCameras
            let bounds = Self.corridorBounds(from: userLocation, to: destCoord, bufferKm: Self.corridorFetchBufferKm)
            fetchedBoxes = [bounds]
            // Use the same merged source as the Map tab (DeFlock CDN bulk
            // ALPRs plus Overpass speed cameras) so routes see every camera
            // the map shows.
            var cameras: [SurveillanceCamera]
            do {
                cameras = try await fetchCameras(bounds)
            } catch {
                cameras = []
            }
            guard isCurrent(token) else { return .superseded }
            // Merge in whatever the map already knows inside the corridor;
            // this covers offline runs and any source that just failed.
            let known = cameraStore.cameras.filter { bounds.contains($0.coordinate) }
            var byID = Dictionary(uniqueKeysWithValues: cameras.map { ($0.id, $0) })
            for cam in known where byID[cam.id] == nil { byID[cam.id] = cam }
            cameras = Array(byID.values)
            routeCameras = cameras

            status = .calculating
            let level = avoidanceLevel
            lastRoutedLevel = level.rawValue
            var routed = try await planRoute(userLocation, destCoord, cameras, level, .initial)
            guard isCurrent(token) else { return .superseded }

            // The chosen route can stray outside the start-to-end corridor
            // box. If it does, fetch cameras along the actual route geometry
            // and re-run avoidance once so cameras on the detour are shown
            // and avoided.
            if routed.route.coordinates.contains(where: { !bounds.contains($0) }) {
                let routeBox = Self.boundsOfCoordinates(routed.route.coordinates, bufferKm: Self.routeFetchBufferKm)
                var extra = (try? await fetchCameras(routeBox)) ?? []
                guard isCurrent(token) else { return .superseded }
                fetchedBoxes.append(routeBox)
                extra += cameraStore.cameras.filter { routeBox.contains($0.coordinate) }
                var grew = false
                for cam in extra where byID[cam.id] == nil {
                    byID[cam.id] = cam
                    grew = true
                }
                if grew {
                    cameras = Array(byID.values)
                    routeCameras = cameras
                    status = .recheckingCameras
                    routed = try await planRoute(userLocation, destCoord, cameras, level, .recheck)
                    guard isCurrent(token) else { return .superseded }
                }
            }

            let exposure = Self.camerasAlong(routed.route.coordinates, cameras: cameras)
            exposedRouteCameras = exposure

            result = RouteResult(
                coordinates: routed.route.coordinates,
                distanceMeters: routed.route.distanceKm * 1000,
                timeSeconds: routed.route.timeSeconds,
                cameraCount: exposure.count,
                avoidanceInfo: Self.avoidanceSummary(totalCount: routed.totalCount, exposedCount: exposure.count),
                maneuvers: routed.route.maneuvers
            )
            plan = routed
            isPlanning = false
            status = nil
            return .planned
        } catch {
            guard isCurrent(token) else { return .superseded }
            Self.log.error("route failed: \(error.localizedDescription, privacy: .public)")
            let failure = Self.classify(
                error,
                origin: userLocation,
                destination: destCoord,
                installedRegionIDs: installedRegionIDs(),
                regionContaining: regionContaining
            )
            self.error = failure
            isPlanning = false
            status = nil
            return .failed(failure)
        }
    }

    /// An early failure, before any planning state was cleared.
    private func fail(_ failure: TripPlanningError) -> PlanOutcome {
        error = failure
        isPlanning = false
        status = nil
        return .failed(failure)
    }

    // MARK: - Guidance

    /// Starts guidance on the previewed route. The request runs in its own
    /// task, so this returns at once; progress and failure are on
    /// `NavigationSessionController`. Does nothing while a plan is running or
    /// guidance is already starting or active, so callers without the phone's
    /// button states can't start a stale or second session.
    func startGuidance() {
        guard !isPlanning, !navigationController.isStarting, !navigationController.isActive,
              let plan, let place = destination else { return }
        startAttempted = true
        let destination = NavigationSessionController.Destination(
            name: place.name ?? "Destination",
            coordinate: place.location.coordinate
        )
        let cameras = routeCameras
        let controller = navigationController
        Task {
            await controller.start(plan: plan, destination: destination, routeCameras: cameras)
        }
    }

    // MARK: - Route choices

    /// Up to `limit` routes to the current destination that differ in a way
    /// a driver would care about, for a preview that offers route choices.
    ///
    /// The first choice is the current plan. The others are the plan's
    /// candidates that follow different roads (`RouteChoices.alternatives`),
    /// worked out here, off the main actor, so the phone's plan path does no
    /// extra work. Any route, the plan's own included, with a stretch outside
    /// the boxes cameras were fetched for gets a fetch along it, as the plan's
    /// detour recheck does, so no count is low for want of data. Every route
    /// is then counted by the phone's exposure rule and the user's camera
    /// filter, as the Cameras stat counts, and `RouteChoices.select` keeps
    /// those with fewer cameras or real time saved.
    ///
    /// Changes no planner state: the phone keeps previewing the planner's
    /// pick until a choice is started. A newer request or a reset meanwhile
    /// makes the result `.superseded`.
    func routeChoices(limit: Int = RouteChoices.previewLimit) async -> ChoicesOutcome {
        guard !isPlanning, let plan else { return .unavailable }
        let token = generation
        let filter = CameraTypeFilter.fromDefaults(defaults)
        let alternatives = await Task.detached(priority: .userInitiated) {
            RouteChoices.alternatives(of: plan)
        }.value
        guard isCurrent(token) else { return .superseded }
        var byID = Dictionary(routeCameras.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var boxes = fetchedBoxes
        let candidates = [plan] + alternatives
        for candidate in candidates {
            let coordinates = candidate.route.coordinates
            guard coordinates.contains(where: { point in !boxes.contains { $0.contains(point) } }) else { continue }
            let box = Self.boundsOfCoordinates(coordinates, bufferKm: Self.routeFetchBufferKm)
            let fetched = (try? await fetchCameras(box)) ?? []
            guard isCurrent(token) else { return .superseded }
            for camera in fetched + cameraStore.cameras.filter({ box.contains($0.coordinate) }) where byID[camera.id] == nil {
                byID[camera.id] = camera
            }
            boxes.append(box)
        }
        let cameras = Array(byID.values)
        let exposures = candidates.map { Self.camerasAlong($0.route.coordinates, cameras: cameras) }
        let counts = exposures.map { $0.filter(filter.allows).count }
        let scores = zip(candidates, counts).map { RouteChoices.Score(cameras: $1, seconds: $0.route.timeSeconds) }
        let picked = RouteChoices.select(scores, limit: limit)
        return .choices(picked.enumerated().map { position, index in
            RouteChoice(id: position, plan: candidates[index], exposedCameras: exposures[index], cameraCount: counts[index],
                        cameras: cameras, generation: token)
        })
    }

    /// Makes `choice` the previewed route, as if the planner had picked it:
    /// `plan`, `result` and the cameras follow it, so guidance starts on it
    /// and the phone shows it, counted on the same basis the car showed (the
    /// phone applies the camera filter to `exposedRouteCameras` as before).
    /// The phone's "Avoided N of M" compares with the plan's corridor, so it
    /// stays for the planner's pick; an alternative says how many cameras
    /// can see it instead. False, changing nothing, when the choice is from
    /// an older request or a plan is running.
    @discardableResult
    func choose(_ choice: RouteChoice) -> Bool {
        guard choice.generation == generation, !isPlanning, plan != nil else { return false }
        let route = choice.plan.route
        plan = choice.plan
        routeCameras = choice.cameras
        exposedRouteCameras = choice.exposedCameras
        result = RouteResult(
            coordinates: route.coordinates,
            distanceMeters: route.distanceKm * 1000,
            timeSeconds: route.timeSeconds,
            cameraCount: choice.exposedCameras.count,
            avoidanceInfo: choice.id == 0
                ? Self.avoidanceSummary(totalCount: choice.plan.totalCount, exposedCount: choice.exposedCameras.count)
                : Self.exposureSummary(choice.exposedCameras.count),
            maneuvers: route.maneuvers
        )
        return true
    }

    /// Starts guidance on `choice`, through `startGuidance()`. False, with
    /// nothing changed, when guidance is already starting or running or the
    /// choice is stale.
    @discardableResult
    func startGuidance(with choice: RouteChoice) -> Bool {
        guard !navigationController.isStarting, !navigationController.isActive, choose(choice) else { return false }
        startGuidance()
        return startAttempted
    }

    #if DEBUG
    /// Debug only: plans to `place` as the destination without adding it to
    /// recents, for CarPlay's scripted drive (`CarPlayDebugSimulation`).
    func debugPlan(to place: MKMapItem) async -> PlanOutcome {
        destination = place
        return await plan(to: place)
    }
    #endif

    // MARK: - Reset

    /// Hides the current error, keeping the destination for a retry.
    func dismissError() {
        error = nil
    }

    /// Forgets the destination and the route, and makes any plan in progress
    /// stale.
    func reset() {
        generation += 1
        searchCompleter.results = []
        destination = nil
        result = nil
        plan = nil
        startAttempted = false
        routeCameras = []
        exposedRouteCameras = []
        fetchedBoxes = []
        error = nil
        status = nil
        isPlanning = false
    }

    // MARK: - Recents

    func reloadRecents() {
        recents = RecentsStore.load(from: defaults)
    }

    func clearRecents() {
        RecentsStore.clear(in: defaults)
        recents = []
    }

    // MARK: - Region preflight

    /// Checks whether the user's own region is installed.
    func refreshRegionPreflight() {
        guard let coord = currentLocation()?.coordinate,
              let state = regionContaining(coord) else {
            missingHomeRegion = nil
            return
        }
        missingHomeRegion = installedRegionIDs().contains(state.id) ? nil : state
    }

    /// Cold start: wait briefly for the first GPS fix so the check runs
    /// against a real coordinate instead of silently doing nothing.
    func refreshRegionPreflightOnceLocated() async {
        for _ in 0..<20 where currentLocation() == nil {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        refreshRegionPreflight()
    }

    // MARK: - Request tokens

    private func beginRequest() -> Int {
        generation += 1
        return generation
    }

    private func isCurrent(_ token: Int) -> Bool {
        token == generation
    }

    // MARK: - Pure helpers

    /// Turns a planning failure into the condition behind it. Missing road
    /// data is named first whatever the engine said, because it is the
    /// failure the user can fix.
    nonisolated static func classify(
        _ error: Error,
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        installedRegionIDs installed: Set<String>,
        regionContaining: (CLLocationCoordinate2D) -> USStateBounds? = USStateBounds.region(containing:)
    ) -> TripPlanningError {
        var missing: [USStateBounds] = []
        if let home = regionContaining(origin), !installed.contains(home.id) {
            missing.append(home)
        }
        if let dest = regionContaining(destination), !installed.contains(dest.id),
           !missing.contains(where: { $0.name == dest.name }) {
            missing.append(dest)
        }
        if !missing.isEmpty { return .regionsNotDownloaded(missing) }
        switch error {
        case RoutingError.engineUnavailable: return .noOfflineRegion
        case RoutingError.noRouteFound: return .noRoute
        default: return .routingFailed(reason: error.localizedDescription)
        }
    }

    /// "Avoided" is the corridor total minus the cameras that can see the
    /// route, the same exposure count shown in the Cameras stat, so the two
    /// numbers add up.
    nonisolated static func avoidanceSummary(totalCount: Int, exposedCount: Int) -> String {
        if totalCount == 0 {
            return "No cameras detected along this corridor"
        } else if exposedCount == 0 {
            return "Avoided all \(totalCount) cameras nearby"
        } else {
            let avoided = max(0, totalCount - exposedCount)
            return "Avoided \(avoided) of \(totalCount) nearby \u{00B7} \(exposedCount) on route"
        }
    }

    /// An alternative route's summary: how many cameras can see it, with no
    /// corridor total to compare against.
    nonisolated static func exposureSummary(_ exposedCount: Int) -> String {
        switch exposedCount {
        case ...0: return "No cameras can see this route"
        case 1: return "1 camera can see this route"
        default: return "\(exposedCount) cameras can see this route"
        }
    }

    /// The cameras a path drives past, by the route-count rule
    /// (`RouteCameraCount`): within 35 m, inside the camera's view.
    nonisolated static func camerasAlong(_ coords: [CLLocationCoordinate2D], cameras: [SurveillanceCamera]) -> [SurveillanceCamera] {
        let exposed = RouteCameraCount.exposedIDs(path: coords, cameras: cameras)
        return cameras.filter { exposed.contains($0.id) }
    }

    /// Box around the straight start-to-end line, padded by `bufferKm`.
    nonisolated static func corridorBounds(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D, bufferKm: Double) -> BoundingBox {
        let latBuffer = bufferKm / 111.0
        let avgLat = (start.latitude + end.latitude) / 2
        let lonBuffer = bufferKm / (111.0 * cos(avgLat * .pi / 180))
        return BoundingBox(
            south: min(start.latitude, end.latitude) - latBuffer,
            west: min(start.longitude, end.longitude) - lonBuffer,
            north: max(start.latitude, end.latitude) + latBuffer,
            east: max(start.longitude, end.longitude) + lonBuffer
        )
    }

    /// Bounding box enclosing a set of coordinates, padded by `bufferKm`.
    nonisolated static func boundsOfCoordinates(_ coords: [CLLocationCoordinate2D], bufferKm: Double) -> BoundingBox {
        guard let first = coords.first else {
            return BoundingBox(south: 0, west: 0, north: 0, east: 0)
        }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for c in coords {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        let latBuffer = bufferKm / 111.0
        let lonBuffer = bufferKm / (111.0 * cos(((minLat + maxLat) / 2) * .pi / 180))
        return BoundingBox(south: minLat - latBuffer, west: minLon - lonBuffer,
                           north: maxLat + latBuffer, east: maxLon + lonBuffer)
    }
}

// MARK: - Search Completer

/// `MKLocalSearchCompleter` behind observable results.
///
/// Main-actor isolated: MapKit doesn't annotate the completer, but it
/// delivers delegate callbacks on the main thread, and Apple's guidance is to
/// keep completer code on the main actor. The `@preconcurrency` conformance
/// checks that at run time instead of trusting it.
@Observable @MainActor
final class SearchCompleter: NSObject, @preconcurrency MKLocalSearchCompleterDelegate {
    var results: [MKLocalSearchCompletion] = []
    private(set) var isSearching = false
    private(set) var failed = false
    /// The query fragment the latest results or failure answer.
    private(set) var resultsQuery: String?
    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.pointOfInterest, .address, .query]
    }

    /// Region is a bias only. Searching must work before a location fix
    /// exists, so `region` is optional.
    func search(_ query: String, region: MKCoordinateRegion?) {
        if let region {
            completer.region = region
        }
        isSearching = true
        failed = false
        completer.queryFragment = query
    }

    func cancel() {
        completer.cancel()
        isSearching = false
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        isSearching = false
        failed = false
        results = Array(completer.results.prefix(TripPlanner.maxCompletions))
        resultsQuery = completer.queryFragment
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        isSearching = false
        results = []
        failed = true
        resultsQuery = completer.queryFragment
    }
}

// MARK: - Recent Destinations

/// A previously routed-to destination, persisted so the user can re-route
/// with one tap instead of re-typing a search.
struct RecentDestination: Codable, Identifiable, Hashable {
    var id: String { "\(latitude),\(longitude)" }
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let lastUsed: Date
}

enum RecentsStore {
    static let key = "recentDestinations"
    static let maxCount = 8

    static func load(from defaults: UserDefaults = .standard) -> [RecentDestination] {
        guard let data = defaults.data(forKey: key),
              let recents = try? JSONDecoder().decode([RecentDestination].self, from: data) else {
            return []
        }
        return recents
    }

    static func add(name: String, subtitle: String, coordinate: CLLocationCoordinate2D, in defaults: UserDefaults = .standard) {
        // Dedupe by proximity (~20 m) so re-routing bumps instead of duplicates.
        var recents = load(from: defaults).filter {
            abs($0.latitude - coordinate.latitude) > 0.0002 ||
            abs($0.longitude - coordinate.longitude) > 0.0002
        }
        recents.insert(
            RecentDestination(
                name: name,
                subtitle: subtitle,
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                lastUsed: Date()
            ),
            at: 0
        )
        if recents.count > maxCount {
            recents = Array(recents.prefix(maxCount))
        }
        if let data = try? JSONEncoder().encode(recents) {
            defaults.set(data, forKey: key)
        }
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
