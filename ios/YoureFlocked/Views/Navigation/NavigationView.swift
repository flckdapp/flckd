import CoreLocation
import MapKit
import SwiftUI
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI

/// Turn-by-turn guidance, live.
///
/// Shadows SwiftUI's long-deprecated `NavigationView`, which nothing in this
/// app uses; every screen here is built on `NavigationStack`.
///
/// Rendered as an overlay inside the Route tab, not a sheet and not a
/// `fullScreenCover`. The proximity warning is drawn above the tab view in
/// `ContentView`, and a modal presentation would cover it. A camera warning
/// has to stay visible while navigating: that is what the app is for.
///
/// This is the only phone view that reads `NavigationSessionController`, and
/// only through `NavigationSnapshot(session:…)`, which CarPlay shares. No
/// position is computed here, nothing is snapped to a road, nothing is spoken
/// and nothing is fetched.
struct NavigationView: View {

    @Environment(NavigationSessionController.self) private var navigationController
    @Environment(ProximityAlertEngine.self) private var proximityEngine
    @Environment(CameraStore.self) private var cameraStore
    @Environment(LocationManager.self) private var locationManager
    @AppStorage(VoiceSettings.masterKey) private var voiceEnabled = true

    /// The cameras the previewed route was planned against. The controller
    /// keeps its own copy to fence reroutes against but does not publish it,
    /// so the route planner hands them down for drawing.
    let cameras: [SurveillanceCamera]

    /// How long the result of a reroute stays on screen. CarPlay times its
    /// own notice with the same value.
    static let rerouteToastSeconds: Double = 6

    @State private var showsRerouteToast = false
    /// What the map draws from: every loaded camera, as on the car map.
    /// A cache, not drawn state: it never invalidates the view.
    @State private var mapCameras = DrivingMapCameras()

    var body: some View {
        ZStack {
            if navigationController.isActive {
                NavigationDrivingView(
                    snapshot: snapshot,
                    proximityBannerShowing: proximityEngine.activeAlert != nil,
                    onToggleMute: { navigationController.cycleVoiceMode() },
                    onEnd: { navigationController.stop() },
                    onVisibleRegionChange: { region in mapCameras.visibleRegionChanged(region) }
                )
                .transition(.opacity)
            }

            if let summary = navigationController.tripSummary {
                summaryLayer(summary)
            }
        }
        .onChange(of: navigationController.isActive) { _, active in
            // Ends any coverage request with the trip.
            if !active { mapCameras.stop() }
        }
        .animation(.easeOut(duration: 0.25), value: navigationController.isActive)
        .animation(.easeOut(duration: 0.25), value: navigationController.tripSummary != nil)
        .task(id: navigationController.lastReroute?.date) {
            // Only reroutes land here: `start` clears `lastReroute`, and the
            // first route is issued directly rather than through the provider
            // that reports plans.
            guard navigationController.lastReroute != nil else { return }
            showsRerouteToast = true
            try? await Task.sleep(for: .seconds(Self.rerouteToastSeconds))
            guard !Task.isCancelled else { return }
            showsRerouteToast = false
        }
    }

    // MARK: - Session State

    private var snapshot: NavigationSnapshot {
        NavigationSnapshot(
            session: navigationController,
            cameras: mapCameras.cameras(store: cameraStore, route: cameras, location: locationManager.currentLocation),
            voiceEnabled: voiceEnabled,
            showsRerouteResult: showsRerouteToast
        )
    }

    /// Arrival tears the session down as soon as it has the numbers, so the
    /// card outlives `isActive` and the route planner's own map is what shows
    /// behind it.
    private func summaryLayer(_ summary: NavigationSessionController.TripSummary) -> some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
            TripSummaryView(summary: summary) {
                navigationController.dismissSummary()
            }
        }
        .transition(.opacity)
    }
}

// MARK: - Driving Screen

/// The map, the turn card and the controls.
///
/// Split from `NavigationView` so that the drawing takes values rather than a
/// live session: it is what makes the screen previewable.
struct NavigationDrivingView: View {

    let snapshot: NavigationSnapshot
    var proximityBannerShowing: Bool = false
    let onToggleMute: () -> Void
    let onEnd: () -> Void
    /// The region the map's markers were last reconciled for, so cameras
    /// can be loaded for what is in view.
    var onVisibleRegionChange: ((MKCoordinateRegion) -> Void)? = nil

    @AppStorage(DistanceUnits.storageKey) private var useMetric: Bool = false

    @State private var isFollowing = true

    /// The proximity banner's height plus its own top padding and a gap.
    /// `ContentView` draws that banner above the tab view, and issue #15 asks
    /// for both banners visible at once rather than one on top of the other.
    private static let proximityReserve: CGFloat = 76

    private var format: NavigationFormat { NavigationFormat(useMetric: useMetric) }

    var body: some View {
        map
            .safeAreaInset(edge: .top, spacing: 0) { topChrome }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomChrome }
    }

    // MARK: - Map

    private var map: some View {
        NavigationMotionMap(snapshot: snapshot, following: $isFollowing, onVisibleRegionChange: onVisibleRegionChange)
    }

    // MARK: - Chrome

    private var topChrome: some View {
        VStack(spacing: 10) {
            NavigationBannerView(
                instruction: snapshot.instruction,
                distanceToNextManeuver: snapshot.progress?.distanceToNextManeuver,
                fallbackTitle: snapshot.destinationName
            )
            NavigationStatusView(status: snapshot.status)
        }
        .padding(.horizontal, 16)
        .padding(.top, proximityBannerShowing ? Self.proximityReserve : 8)
        .animation(.easeOut(duration: 0.25), value: proximityBannerShowing)
        .animation(.easeOut(duration: 0.25), value: snapshot.status)
    }

    private var bottomChrome: some View {
        VStack(spacing: 10) {
            if !isFollowing {
                recenterButton
            }
            progressBar
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.2), value: isFollowing)
    }

    private var recenterButton: some View {
        Button {
            isFollowing = true
        } label: {
            Label("Re-center", systemImage: "location.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.thickMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("navigation-recenter")
    }

    private var progressBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(primaryProgressText)
                    .font(.title3.bold().monospacedDigit())
                    .contentTransition(.numericText())
                Text(secondaryProgressText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            muteButton
            endButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }

    private var muteButton: some View {
        Button(action: onToggleMute) {
            Image(systemName: snapshot.voiceMode.symbolName(voiceEnabled: snapshot.voiceEnabled))
                .font(.title3)
                .foregroundStyle(snapshot.voiceMode == .muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(NavigationPalette.accent))
                .frame(width: 46, height: 46)
                .background(.quaternary, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!snapshot.voiceEnabled)
        .accessibilityLabel(snapshot.voiceMode.accessibilityLabel(voiceEnabled: snapshot.voiceEnabled))
        .accessibilityIdentifier("navigation-mute")
    }

    private var endButton: some View {
        Button(action: onEnd) {
            Text("End")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .frame(height: 46)
                .background(.red, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("navigation-end")
    }

    // MARK: - Progress Text

    private var primaryProgressText: String {
        guard let progress = snapshot.progress else { return "\u{2014}" }
        return format.duration(progress.durationRemaining)
    }

    private var secondaryProgressText: String {
        guard let progress = snapshot.progress else { return "Starting\u{2026}" }
        let distance = format.distance(progress.distanceRemaining)
        let arrival = format.arrival(in: progress.durationRemaining)
        return "\(distance) \u{00B7} arrives \(arrival)"
    }
}

// MARK: - Voice Button

/// How both driving screens draw the trip's voice button. With the master
/// Voice switch off it shows silence whatever the trip's mode, and the
/// button is disabled.
extension TripVoiceMode {
    func symbolName(voiceEnabled: Bool) -> String {
        guard voiceEnabled else { return "speaker.slash.fill" }
        switch self {
        case .all: return "speaker.wave.2.fill"
        case .camerasOnly: return "speaker.badge.exclamationmark.fill"
        case .muted: return "speaker.slash.fill"
        }
    }

    /// What the next press does.
    func accessibilityLabel(voiceEnabled: Bool) -> String {
        guard voiceEnabled else { return "Voice off in Settings" }
        switch self {
        case .all: return "Speak camera warnings only"
        case .camerasOnly: return "Mute trip speech"
        case .muted: return "Unmute trip speech"
        }
    }
}

// MARK: - Previews

/// Preview fixtures sit on the null island in 0.001 steps, so nothing here
/// names a place.
private enum NavigationPreview {

    static let geometry: [CLLocationCoordinate2D] = (0...12).map { step in
        CLLocationCoordinate2D(latitude: Double(step) * 0.001, longitude: Double(step) * 0.0005)
    }

    static var userLocation: FerrostarCoreFFI.UserLocation {
        FerrostarCoreFFI.UserLocation(
            coordinates: GeographicCoordinate(lat: 0.002, lng: 0.001),
            horizontalAccuracy: 8,
            courseOverGround: CourseOverGround(degrees: 26, accuracy: 6),
            timestamp: Date(),
            speed: Speed(value: 14, accuracy: 2)
        )
    }

    static let progress = TripProgress(
        distanceToNextManeuver: 240,
        distanceRemaining: 18_400,
        durationRemaining: 22 * 60,
        durationToNextManeuver: 40
    )

    static func instruction(
        text: String,
        type: FerrostarCoreFFI.ManeuverType,
        modifier: FerrostarCoreFFI.ManeuverModifier?
    ) -> VisualInstruction {
        VisualInstruction(
            primaryContent: VisualInstructionContent(
                text: text,
                maneuverType: type,
                maneuverModifier: modifier,
                roundaboutExitDegrees: nil,
                laneInfo: nil,
                exitNumbers: []
            ),
            secondaryContent: nil,
            subContent: nil,
            triggerDistanceBeforeManeuver: 300
        )
    }

    static let cameras: [SurveillanceCamera] = [
        SurveillanceCamera(
            osmID: 1,
            latitude: 0.004,
            longitude: 0.002,
            tags: ["surveillance:type": "ALPR", "direction": "30"]
        ),
        SurveillanceCamera(
            osmID: 2,
            latitude: 0.007,
            longitude: 0.0035,
            tags: ["surveillance:type": "speed_camera"]
        ),
    ]

    static var snapshot: NavigationSnapshot {
        NavigationSnapshot(
            instruction: instruction(
                text: "Turn right onto Example Avenue",
                type: .turn,
                modifier: .right
            ),
            progress: progress,
            userLocation: userLocation,
            remainingGeometry: geometry,
            destinationName: "Test Destination",
            destinationCoordinate: geometry.last,
            cameras: cameras,
            status: .quiet,
            voiceMode: .all
        )
    }
}

#Preview("Navigating") {
    NavigationDrivingView(
        snapshot: NavigationPreview.snapshot,
        onToggleMute: {},
        onEnd: {}
    )
}

#Preview("Rerouting, Muted, With A Warning") {
    var snapshot = NavigationPreview.snapshot
    snapshot.status = .rerouting
    snapshot.voiceMode = .muted

    return NavigationDrivingView(
        snapshot: snapshot,
        proximityBannerShowing: true,
        onToggleMute: {},
        onEnd: {}
    )
    .preferredColorScheme(.dark)
}

#Preview("Reroute Result") {
    var snapshot = NavigationPreview.snapshot
    snapshot.status = .rerouted(avoided: 4, total: 6)
    snapshot.instruction = NavigationPreview.instruction(
        text: "Keep left",
        type: .fork,
        modifier: .left
    )

    return NavigationDrivingView(
        snapshot: snapshot,
        onToggleMute: {},
        onEnd: {}
    )
}
