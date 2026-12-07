import SwiftUI
import MapKit
import UIKit

/// The phone's route planner: a view of `TripPlanner`, which owns search,
/// recents and planning. What stays here is presentation: the sheet, the map
/// camera, formatting and the Offline Routing sheet.
struct RouteView: View {
    @Environment(LocationManager.self) private var locationManager
    @Environment(NavigationSessionController.self) private var navigationController
    @Environment(TripPlanner.self) private var planner

    private let overpassService = OverpassService()

    @State private var searchText: String = ""
    @FocusState private var searchFocused: Bool
    // Avoidance aggressiveness (slider in the result card). Persisted so the
    // preference sticks across launches. Raw value of AvoidanceLevel; the
    // planner reads the same key when a plan starts.
    @AppStorage(RoutePlanOptions.avoidanceLevelKey) private var avoidanceLevelRaw = RoutePlanOptions.defaultAvoidanceLevel.rawValue

    @State private var showOfflineRoutingSheet = false

    // Nearby category search (Gas, Food, ...), shown in place of recents.
    @State private var nearbyCategory: PlaceCategory?
    @State private var nearbyPlaces: [NearbyPlace] = []
    @State private var nearbyError: TripPlanningError?
    @State private var nearbyLoading = false

    // Sheet control
    @State private var sheetDetent: PresentationDetent = .fraction(0.25)
    @State private var isSheetPresented = false
    
    @AppStorage(DistanceUnits.storageKey) private var useMetric: Bool = false
    @AppStorage(CameraTypeFilter.alprOnlyKey) private var alprOnly = false
    @AppStorage(CameraTypeFilter.speedKey) private var showSpeed = true
    @AppStorage(CameraTypeFilter.genericKey) private var showGeneric = true

    private var cameraFilter: CameraTypeFilter {
        CameraTypeFilter(alprOnly: alprOnly, showSpeed: showSpeed, showGeneric: showGeneric)
    }

    private var displayedCameraCount: Int { planner.exposedRouteCameras.filter(cameraFilter.allows).count }
    #if DEBUG
    @AppStorage("showRoutingSpikeOverlay") private var showRoutingSpikeOverlay: Bool = false
    @AppStorage(DebugDriveSimulationSettings.speedKey) private var simulatedSpeed = 35
    @AppStorage(DebugDriveSimulationSettings.timeKey) private var simulatedTime = 1
    #endif
    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)

    private let cameraBufferMeters: Double = 35

    var body: some View {
        ZStack {
            if !navigationController.isActive { planningScreen }

            if navigationController.isActive || navigationController.tripSummary != nil {
                NavigationView(cameras: planner.routeCameras.filter(cameraFilter.allows))
            }
        }
        .onChange(of: navigationController.isActive) { _, active in
            // Guidance over (End on either screen, arrival): the planning map
            // is built again, and comes back on the user rather than to a
            // world view (`PlannerMapCamera`).
            guard active else {
                cameraPosition = PlannerMapCamera.followingUser(lastKnown: locationManager.currentLocation?.coordinate)
                return
            }
            // The results panel is a sheet, so it would sit above the driving
            // screen, and the driving screen replaces everything in it.
            searchFocused = false
            isSheetPresented = false
        }
    }

    private var planningScreen: some View {
        Map(position: $cameraPosition) {
            UserAnnotation()

            ForEach(planner.routeCameras.filter(cameraFilter.allows)) { camera in
                Annotation(camera.displayName, coordinate: camera.coordinate) {
                    CameraMarkerView(camera: camera)
                }
            }

            if let result = planner.result {
                MapPolyline(coordinates: result.coordinates)
                    .stroke(.white, lineWidth: 10)
                MapPolyline(coordinates: result.coordinates)
                    .stroke(Color(red: 0.0, green: 0.7, blue: 0.65), lineWidth: 7)
            }

            if let place = planner.destination {
                Marker(place.name ?? "Destination", coordinate: place.location.coordinate)
                    .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
            }
        }
        .mapStyle(.standard)
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onAppear {
            // The tab's first map, or one built after guidance: follow the
            // user from the app's last fix rather than `.automatic`.
            if cameraPosition == .userLocation(fallback: .automatic) {
                cameraPosition = PlannerMapCamera.followingUser(lastKnown: locationManager.currentLocation?.coordinate)
            }
        }
        .safeAreaInset(edge: .bottom) {
            // Spacer to push map controls up above the sheet
            Color.clear.frame(height: 80)
        }
        .overlay(alignment: .bottom) {
            // Swiping the panel away keeps the route; this pill floats above
            // the tab bar and brings the panel back in one tap.
            if let result = planner.result, !isSheetPresented, !navigationController.isActive {
                Button {
                    isSheetPresented = true
                    sheetDetent = .fraction(0.25)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.bold))
                        Text(planner.destination?.name ?? "Route")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("\u{00B7} \(formatTime(result.timeSeconds))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 8)
                .accessibilityLabel("Show route details")
            }
        }
        .safeAreaInset(edge: .top) {
            VStack(spacing: 8) {
                searchBar
                if let missing = planner.missingHomeRegion, planner.result == nil, !planner.isPlanning {
                    regionPreflightBanner(missing)
                }
                #if DEBUG
                if showRoutingSpikeOverlay {
                    HStack {
                        RoutingDebugOverlay(
                            destination: planner.destination?.location.coordinate
                        )
                        Spacer()
                    }
                    .padding(.horizontal)
                }
                #endif
            }
        }
        .sheet(isPresented: $isSheetPresented, onDismiss: {
            // Swiped away: drop keyboard focus so the sheet does not
            // immediately re-present, and reset to the collapsed detent
            // for the next presentation.
            searchFocused = false
            sheetDetent = .fraction(0.25)
        }) {
            sheetContent
                .presentationDetents(availableDetents, selection: $sheetDetent)
                .presentationBackgroundInteraction(.enabled)
                .presentationBackground(.regularMaterial)
                .presentationDragIndicator(.visible)
                // Swipe-down clears the panel so the tab bar stays reachable;
                // only lock it mid-calculation.
                .interactiveDismissDisabled(planner.isPlanning)
        }
        .onChange(of: searchText) { _, newValue in
            if !newValue.isEmpty {
                clearNearby()
                if planner.error != nil { planner.dismissError() }
                planner.queryChanged(newValue)
                if planner.result == nil && !planner.isPlanning {
                    isSheetPresented = true
                    sheetDetent = .fraction(0.6)
                }
            } else if planner.result == nil {
                // Cleared text: show recents while the field is focused,
                // otherwise put the sheet away.
                planner.clearCompletions()
                if !planner.isPlanning && !searchFocused {
                    isSheetPresented = false
                }
            }
        }
        .onChange(of: searchFocused) { _, focused in
            // Tapping the field surfaces recents immediately, before typing.
            if focused && planner.result == nil && !planner.isPlanning {
                planner.reloadRecents()
                isSheetPresented = true
                sheetDetent = .fraction(0.6)
            } else if focused && planner.result != nil && !isSheetPresented {
                // A route is active but its panel was swiped away; bring it
                // back rather than leaving the tap dead.
                isSheetPresented = true
                sheetDetent = .fraction(0.25)
            }
        }
        .task {
            await planner.refreshRegionPreflightOnceLocated()
        }
        .onChange(of: showOfflineRoutingSheet) { _, showing in
            // Re-check after the download sheet closes: a fresh install
            // should clear the banner without leaving the tab.
            if !showing { planner.refreshRegionPreflight() }
        }
    }
    
    private var availableDetents: Set<PresentationDetent> {
        if planner.result != nil {
            return [.fraction(0.25), .fraction(0.6), .large]
        } else if planner.isPlanning {
            return [.fraction(0.25)]
        } else {
            // Include a small detent so the panel can be collapsed out of the
            // way without being fully dismissed.
            return [.fraction(0.25), .fraction(0.6), .large]
        }
    }

    // MARK: - Region Preflight

    @ViewBuilder
    private func regionPreflightBanner(_ missing: USStateBounds) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(missing.name) isn\u{2019}t downloaded")
                    .font(.subheadline.weight(.semibold))
                Text("Route planning needs your state\u{2019}s road data on this device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Download") {
                // The offline-routing sheet is attached inside sheetContent,
                // so the results sheet must be live before it can present.
                if isSheetPresented {
                    showOfflineRoutingSheet = true
                } else {
                    isSheetPresented = true
                    sheetDetent = .fraction(0.6)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showOfflineRoutingSheet = true
                    }
                }
            }
            .accessibilityIdentifier("preflight-download")
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
        }
        .padding(12)
        .background(.thickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 4, y: 2)
        .padding(.horizontal)
    }

    // MARK: - Search Bar

    @ViewBuilder
    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Where to?", text: $searchText)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                     if let first = planner.completions.first {
                         selectCompletion(first)
                     }
                }
            
            if !searchText.isEmpty {
                Button {
                    clearAll()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(.thickMaterial) // Better visibility over map
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 4, y: 2)
        .padding(.horizontal)
        .padding(.top, 8)
        .opacity(planner.result != nil ? 0.8 : 1.0)
    }

    // MARK: - Sheet Content

    @ViewBuilder
    private var sheetContent: some View {
        VStack(spacing: 0) {
            if planner.isPlanning {
                loadingView
            } else if let result = planner.result {
                routeDetailView(result)
            } else if let error = planner.error {
                errorStateView(error)
            } else {
                searchResultsList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $showOfflineRoutingSheet) {
            NavigationStack {
                OfflineRoutingView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showOfflineRoutingSheet = false }
                        }
                    }
            }
        }
    }
    
    @ViewBuilder
    private var loadingView: some View {
        VStack(spacing: 16) {
            Text(planner.destination?.name ?? "Destination")
                .font(.headline)
            ProgressView()
                .controlSize(.large)
            Text(planner.status?.phoneText ?? "Loading...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 32)
    }

    @ViewBuilder
    private func errorStateView(_ error: TripPlanningError) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            Text("Couldn\u{2019}t get a route")
                .font(.headline)
            Text(error.phoneMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if error.offersRegionDownload {
                Button {
                    showOfflineRoutingSheet = true
                } label: {
                    Label("Download Region", systemImage: "arrow.down.circle.fill")
                        .frame(minWidth: 212)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
                .padding(.top, 4)
            }
            HStack(spacing: 12) {
                if planner.destination != nil {
                    Button {
                        sheetDetent = .fraction(0.25)
                        plan { await planner.retry() }
                    } label: {
                        Text("Try Again").frame(minWidth: 100)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
                }
                Button {
                    planner.dismissError()
                } label: {
                    Text("Back to Search").frame(minWidth: 100)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 32)
        .padding(.top, 32)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var searchResultsList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let error = planner.searchError {
                    searchStatusView(
                        icon: "wifi.exclamationmark",
                        title: "Search unavailable",
                        message: error.phoneMessage
                    )
                } else if searchText.isEmpty, let category = nearbyCategory {
                    nearbyList(category)
                } else if searchText.isEmpty {
                    categoryChips
                    recentsList
                } else if planner.isSearching && planner.completions.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Searching…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity)
                } else if planner.completions.isEmpty && searchText.count >= 2 {
                    searchStatusView(
                        icon: "magnifyingglass",
                        title: "No results",
                        message: "No places match \u{201C}\(searchText)\u{201D}. Try a different name or a street address."
                    )
                } else {
                    ForEach(planner.completions, id: \.self) { completion in
                        searchResultRow(
                            title: completion.title,
                            subtitle: completion.subtitle,
                            icon: "mappin.circle.fill"
                        ) {
                            selectCompletion(completion)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var recentsList: some View {
        if planner.recents.isEmpty {
            searchStatusView(
                icon: "clock",
                title: "Where to?",
                message: "Search for a place or address. Recent destinations will appear here."
            )
        } else {
            HStack {
                Text("Recent")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear") {
                    planner.clearRecents()
                }
                .font(.footnote)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            ForEach(planner.recents) { recent in
                searchResultRow(
                    title: recent.name,
                    subtitle: recent.subtitle,
                    icon: "clock.arrow.circlepath"
                ) {
                    selectRecent(recent)
                }
            }
        }
    }

    /// The categories `TripPlanner.searchNearby` offers, as on CarPlay.
    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PlaceCategory.allCases) { category in
                    Button {
                        searchNearby(category)
                    } label: {
                        Label(category.title, systemImage: category.symbolName)
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("category-\(category.rawValue)")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 12)
    }

    @ViewBuilder
    private func nearbyList(_ category: PlaceCategory) -> some View {
        HStack {
            Text("\(category.title) nearby")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Back") { clearNearby() }
                .font(.footnote)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        if nearbyLoading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Searching…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)
            .frame(maxWidth: .infinity)
        } else if let error = nearbyError {
            searchStatusView(icon: "wifi.exclamationmark", title: "Search unavailable", message: error.phoneMessage)
        } else if nearbyPlaces.isEmpty {
            searchStatusView(icon: category.symbolName, title: "Nothing nearby",
                             message: "No \(category.title.lowercased()) found close to you.")
        } else {
            ForEach(nearbyPlaces) { place in
                searchResultRow(
                    title: place.name,
                    subtitle: [formatDistance(place.distanceMeters), place.subtitle]
                        .filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
                    icon: category.symbolName
                ) {
                    selectPlace(place)
                }
            }
        }
    }

    @ViewBuilder
    private func searchResultRow(
        title: String,
        subtitle: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.gray)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        Divider().padding(.leading, 60)
    }

    private func searchStatusView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
        .padding(.top, 32)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func routeDetailView(_ result: RouteResult) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                // Summary Header
                VStack(spacing: 16) {
                    if let name = planner.destination?.name {
                        Text(name)
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    
                    HStack(spacing: 24) {
                        statItem(value: formatTime(result.timeSeconds), label: "Time", color: .primary)
                        statItem(value: formatDistance(result.distanceMeters), label: "Distance", color: .secondary)
                        
                        HStack(spacing: 4) {
                            Image(systemName: displayedCameraCount == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(displayedCameraCount == 0 ? Color(red: 0.0, green: 0.7, blue: 0.65) : .orange)
                            statItem(value: "\(displayedCameraCount)", label: "Cameras", color: displayedCameraCount == 0 ? Color(red: 0.0, green: 0.7, blue: 0.65) : .orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Avoidance summary ("Avoided all N cameras"), computed
                    // from the corridor set.
                    Text(cameraFilter == .all ? result.avoidanceInfo : "Camera count follows your filters. Routing avoids all camera types.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    // Aggressiveness slider: higher levels exclude more
                    // cameras with bigger keep-away radii. Recalculates the
                    // route when the thumb is released on a new level.
                    VStack(spacing: 2) {
                        HStack {
                            Text("Avoidance")
                                .font(.footnote.weight(.medium))
                            Spacer()
                            Text((AvoidanceLevel(rawValue: avoidanceLevelRaw) ?? .balanced).label)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(avoidanceLevelRaw) },
                                set: { avoidanceLevelRaw = Int($0.rounded()) }
                            ),
                            in: 0...3,
                            step: 1
                        ) { editing in
                            if !editing,
                               avoidanceLevelRaw != planner.lastRoutedLevel,
                               planner.destination != nil {
                                sheetDetent = .fraction(0.25)
                                plan { await planner.replanIfAvoidanceChanged() }
                            }
                        }
                        .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
                        .accessibilityLabel("Camera avoidance aggressiveness")
                        HStack {
                            Text("Low").font(.caption2).foregroundStyle(.tertiary)
                            Spacer()
                            Text("Max").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }

                    navigationActions
                }
                .padding(20)
                
                Divider()
                
                // Maneuvers List
                LazyVStack(spacing: 0) {
                    ForEach(Array(result.maneuvers.indices), id: \.self) { index in
                        let maneuver = result.maneuvers[index]
                        HStack(alignment: .top, spacing: 16) {
                            Image(systemName: ManeuverType(code: maneuver.type).symbolName)
                                .font(.title2)
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .center)
                                .padding(.top, 2)
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text(maneuver.instruction)
                                    .font(.body)
                                    .fixedSize(horizontal: false, vertical: true)
                                
                                if index < result.maneuvers.count - 1 {
                                    Text(formatDistance(maneuver.length * 1000))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        
                        Divider().padding(.leading, 66)
                    }
                }
            }
        }
    }
    
    private func statItem(value: String, label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Navigation

    @ViewBuilder
    private var navigationActions: some View {
        VStack(spacing: 10) {
            Button {
                startNavigation()
            } label: {
                HStack(spacing: 8) {
                    if navigationController.isStarting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("Starting navigation\u{2026}")
                    } else {
                        Image(systemName: "location.north.fill")
                        Text("Start navigation")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
            .disabled(navigationController.isStarting || planner.plan == nil)
            .accessibilityIdentifier("start-navigation")

            if planner.startAttempted, !navigationController.isStarting,
               let error = navigationController.startError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error.localizedDescription)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                openInAppleMaps()
            } label: {
                HStack {
                    Text("Open in Apple Maps")
                    Image(systemName: "arrow.up.right.circle.fill")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)

            #if DEBUG
            Toggle("Simulate drive", isOn: Bindable(navigationController).simulateDrive)
                .font(.footnote)
                .tint(Color(red: 0.0, green: 0.7, blue: 0.65))
            HStack {
                Picker("Speed", selection: $simulatedSpeed) {
                    ForEach(DebugDriveSimulationSettings.speeds, id: \.self) { speed in
                        Text("\(speed) mph").tag(speed)
                    }
                }
                Picker("Time", selection: $simulatedTime) {
                    ForEach(DebugDriveSimulationSettings.multipliers, id: \.self) { multiplier in
                        Text("\(multiplier)x").tag(multiplier)
                    }
                }
            }
            .font(.footnote)
            .disabled(!navigationController.simulateDrive)
            Text("Simulation changes apply on next Start.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        }
    }

    private func startNavigation() {
        planner.startGuidance()
    }

    // MARK: - Actions
    
    private func selectCompletion(_ completion: MKLocalSearchCompletion) {
        searchText = completion.title
        // Dismiss keyboard
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        isSheetPresented = true
        sheetDetent = .fraction(0.25)
        plan { await planner.selectCompletion(completion) }
    }

    private func selectRecent(_ recent: RecentDestination) {
        searchText = recent.name
        searchFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        isSheetPresented = true
        sheetDetent = .fraction(0.25)
        plan { await planner.selectRecent(recent) }
    }

    private func searchNearby(_ category: PlaceCategory) {
        nearbyCategory = category
        nearbyPlaces = []
        nearbyError = nil
        nearbyLoading = true
        Task {
            let outcome = await planner.searchNearby(category)
            // A later tap, typing or clearing has moved on.
            guard nearbyCategory == category, nearbyLoading else { return }
            nearbyLoading = false
            switch outcome {
            case .places(let places): nearbyPlaces = places
            case .failed(let error): nearbyError = error
            }
        }
    }

    private func clearNearby() {
        nearbyCategory = nil
        nearbyPlaces = []
        nearbyError = nil
        nearbyLoading = false
    }

    private func selectPlace(_ place: NearbyPlace) {
        searchText = place.name
        searchFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        isSheetPresented = true
        sheetDetent = .fraction(0.25)
        plan { await planner.selectPlace(place) }
    }

    /// Runs a planner request and arranges the panel and map for its outcome.
    ///
    /// `Task.immediate` runs the planner's synchronous start (the busy state,
    /// the chosen destination) in this turn, as the code did when it lived in
    /// this view, so the sheet never shows the old content for a frame.
    private func plan(_ request: @escaping @MainActor () async -> TripPlanner.PlanOutcome?) {
        Task.immediate {
            guard let outcome = await request() else { return }
            switch outcome {
            case .planned:
                if let result = planner.result {
                    zoomToRoute(result.coordinates)
                }
                isSheetPresented = true
                sheetDetent = .fraction(0.25) // Start collapsed
            case .failed(.regionsNotDownloaded), .failed(.noOfflineRegion),
                 .failed(.noRoute), .failed(.routingFailed):
                // The engine was asked and failed: room for the explanation.
                sheetDetent = .fraction(0.6)
            case .failed, .superseded:
                break
            }
        }
    }

    // MARK: - Helpers

    private func clearAll() {
        searchText = ""
        clearNearby()
        planner.reset()
        isSheetPresented = false
        cameraPosition = PlannerMapCamera.followingUser(lastKnown: locationManager.currentLocation?.coordinate)
    }

    private func zoomToRoute(_ coordinates: [CLLocationCoordinate2D]) {
        var allPoints = coordinates
        if let userCoord = locationManager.currentLocation?.coordinate {
            allPoints.append(userCoord)
        }
        guard let first = allPoints.first else { return }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for c in allPoints {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        let latSpan = maxLat - minLat
        let lonSpan = maxLon - minLon
        // Extra bottom padding to account for the sheet covering ~30% of screen
        let latPad = max(latSpan * 0.3, 0.01)
        let lonPad = max(lonSpan * 0.15, 0.01)
        let centerLat = (minLat + maxLat) / 2 + latPad * 0.3 // shift center up slightly
        cameraPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: latSpan + latPad * 2, longitudeDelta: lonSpan + lonPad * 2)
        ))
    }

    private func openInAppleMaps() {
        guard let place = planner.destination else { return }
        place.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving,
        ])
    }

    private func formatDistance(_ meters: Double) -> String {
        if useMetric {
            return meters >= 1000 ? String(format: "%.1f km", meters / 1000) : "\(Int(meters)) m"
        }
        let feet = meters * 3.28084
        return feet >= 5280 ? String(format: "%.1f mi", feet / 5280) : "\(Int(feet)) ft"
    }

    private func formatTime(_ seconds: Double) -> String {
        let mins = Int(seconds / 60)
        return mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins) min"
    }
}

// MARK: - MKPolyline Extension

extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords
    }
}

// MARK: - Phone wording

extension TripPlanningError {
    /// The phone's sentence for this failure. It may point at Settings and
    /// the download sheet, which the phone can show.
    var phoneMessage: String {
        switch self {
        case .regionsNotDownloaded(let regions):
            let list = regions.map(\.name).joined(separator: " and ")
            return regions.count == 1
                ? "This route needs \(list) road data, which isn\u{2019}t downloaded yet. Download it, then try again."
                : "This route crosses state lines. Download \(list) road data, then try again."
        case .noOfflineRegion:
            return RoutingError.engineUnavailable.localizedDescription
        case .locationUnavailable:
            return "Couldn\u{2019}t get your location. Allow location access and try again."
        case .invalidDestination:
            return "Couldn't determine location for this place."
        case .placeNotFound:
            return "Could not locate place."
        case .placeLookupFailed(let reason):
            return reason
        case .searchUnavailable:
            return "Search is unavailable. Check your connection and try again."
        case .noRoute:
            return "Route failed: \(RoutingError.noRouteFound.localizedDescription)"
        case .routingFailed(let reason):
            return "Route failed: \(reason)"
        }
    }

    /// Whether the error card offers the region download.
    var offersRegionDownload: Bool {
        switch self {
        case .regionsNotDownloaded, .noOfflineRegion: return true
        default: return false
        }
    }
}

extension TripPlanner.Status {
    /// The phone's progress line under the spinner.
    var phoneText: String {
        switch self {
        case .locating: return "Locating..."
        case .waitingForLocation: return "Getting your location..."
        case .fetchingCameras: return "Fetching cameras..."
        case .calculating: return "Calculating camera-avoidance route..."
        case .recheckingCameras: return "Rechecking cameras along the route..."
        }
    }
}
