import SwiftUI
import UIKit

/// The first-run screen: what the app does, why it asks for location and
/// for "Always", the routing region download, and a safety notice.
///
/// Shown once, before the tabs exist (`OnboardingGate`), so nothing asks
/// for a permission and no map loads until the reader has been told why.
/// The location prompts are opened from the location page, one per tap.
struct OnboardingView: View {
    let onFinish: () -> Void

    @Environment(LocationManager.self) private var locationManager
    @State private var model: OnboardingModel

    init(locationManager: LocationManager, notificationManager: NotificationManager, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        _model = State(initialValue: OnboardingModel(
            locationManager: locationManager, notificationManager: notificationManager))
    }

    var body: some View {
        NavigationStack(path: $model.path) {
            OnboardingWelcomePage { model.show(.location) }
                .navigationDestination(for: OnboardingModel.Page.self) { page in
                    switch page {
                    case .location:
                        OnboardingLocationPage(
                            stage: model.locationStage,
                            opensPrompt: model.locationPageOpensPrompt,
                            notificationsNext: model.locationStage.asksNotificationsNext(
                                alreadyAsked: model.notificationsRequested)
                        ) { model.continueFromLocation() }
                    case .region:
                        OnboardingRegionPage { model.show(.safety) }
                    case .safety:
                        OnboardingSafetyPage(onFinish: onFinish)
                    }
                }
        }
        .tint(OnboardingPalette.accent)
        .background(OnboardingPalette.slate.ignoresSafeArea())
        .onChange(of: locationManager.authorizationStatus) { _, _ in
            model.authorizationChanged()
        }
    }
}

// MARK: - 1. What the app does

private struct OnboardingWelcomePage: View {
    let onContinue: () -> Void

    var body: some View {
        OnboardingPage(step: 1) {
            appIcon
                .padding(.bottom, 28)
            Text("Know where the \(Text("cameras").foregroundStyle(OnboardingPalette.accent)) are.")
                .onboardingTitle()
                .padding(.bottom, 14)
            Text("You\u{2019}re Flocked warns you as you approach license plate readers and other surveillance cameras, shows them on a map, and plans routes that pass fewer of them.")
                .onboardingLead()
                .padding(.bottom, 32)
            exampleAlert
                .padding(.bottom, 32)
            OnboardingPoint(
                symbol: "lock.shield",
                title: "No account, no ads, no analytics.",
                text: "Alerts and routes are worked out on your phone."
            )
        } actions: {
            Button("Continue", action: onContinue)
                .buttonStyle(OnboardingPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    /// The splash screen's icon, so the splash hands over to this page.
    private var appIcon: some View {
        Group {
            if let image = UIImage(named: "SplashIcon") ?? UIImage(named: "AppIcon") {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "eye.trianglebadge.exclamationmark")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(OnboardingPalette.paper)
                    .padding(14)
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(OnboardingPalette.paper.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)
        .accessibilityHidden(true)
    }

    /// The app's own alert banner with a made-up camera, as proof of what
    /// an alert is rather than a drawing of one.
    private var exampleAlert: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProximityBannerView(alert: Self.sampleAlert)
                // The banner brings its own side margins and a fixed height.
                .padding(.horizontal, -16)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 6)
            Text("An alert, as it appears while you drive.")
                .font(.footnote)
                .foregroundStyle(OnboardingPalette.tertiaryText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example alert: a license plate reader ahead, with the distance to it.")
    }

    private static let sampleAlert = ProximityAlertEngine.ProximityAlert(
        cameraID: 0,
        camera: SurveillanceCamera(osmID: 0, latitude: 0, longitude: 0, tags: ["surveillance:type": "ALPR"]),
        distance: 152.5,
        bearing: 0,
        relativeBearing: 0,
        relativeDirection: .ahead,
        nearbyCount: 0,
        enteredAt: .distantPast,
        hasTriggeredVeryClose: false
    )
}

// MARK: - 2. Location

private struct OnboardingLocationPage: View {
    let stage: OnboardingLocationStage
    /// Continue opens a system prompt: location, Always or notifications.
    let opensPrompt: Bool
    /// Continue opens the notification prompt.
    let notificationsNext: Bool
    let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnboardingPage(step: 2, hidesBack: opensPrompt) {
            Group {
                switch stage {
                case .askWhileUsing: askWhileUsing
                case .askAlways: askAlways
                case .always: settledAlways
                case .whileUsing: settledWhileUsing
                case .off: settledOff
                }
            }
            .transition(.opacity)
            .id(stage)
        } actions: {
            // While Continue opens a system prompt it is the only button
            // (Apple's rule for a screen shown before a permission alert).
            Button("Continue", action: onContinue)
                .buttonStyle(OnboardingPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            if !opensPrompt, stage == .whileUsing || stage == .off {
                Button("Open Settings", action: openSettings)
                    .buttonStyle(OnboardingSecondaryButtonStyle())
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: stage)
    }

    @ViewBuilder
    private var askWhileUsing: some View {
        Text("Alerts need your \(Text("location").foregroundStyle(OnboardingPalette.accent)).")
            .onboardingTitle()
            .padding(.bottom, 14)
        Text("To warn you about a camera, the app has to know where you are.")
            .onboardingLead()
            .padding(.bottom, 28)
        OnboardingOnDeviceStrip()
            .padding(.bottom, 28)
        VStack(alignment: .leading, spacing: 22) {
            // The strip above has said where the comparison happens.
            OnboardingPoint(
                symbol: "lock.shield",
                title: "It stays on your phone.",
                text: "The comparison never leaves it, and the app keeps no record of where you\u{2019}ve been."
            )
            OnboardingPoint(
                symbol: "map",
                title: "What Apple sees.",
                text: "Apple\u{2019}s map sees the area on screen, and a place search asks Apple for results near you. Nothing else sends your position."
            )
        }
        .padding(.bottom, 24)
        Text("Continue opens the iOS location question. Alerts with the phone locked are a second question, on the next step.")
            .font(.footnote)
            .foregroundStyle(OnboardingPalette.tertiaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var askAlways: some View {
        Text("Alerts with the phone \(Text("locked").foregroundStyle(OnboardingPalette.accent)).")
            .onboardingTitle()
            .padding(.bottom, 14)
        Text("Alerts work while the app is open. To get them with the phone locked or another app in front, iOS has to allow location \u{201C}Always\u{201D}.")
            .onboardingLead()
            .padding(.bottom, 28)
        VStack(alignment: .leading, spacing: 22) {
            OnboardingPoint(
                symbol: "arrow.triangle.branch",
                title: "Either answer works.",
                text: "Keep \u{201C}While Using\u{201D} and the map and route planner still work. You just won\u{2019}t get alerts unless the app is open."
            )
            OnboardingPoint(
                symbol: "iphone",
                title: "Nothing else changes.",
                text: "In the background your location is still only compared with cameras on your phone, and iOS shows an indicator while the app is using it."
            )
        }
        .padding(.bottom, 24)
        Text("Continue opens the iOS question about Always. Notifications are a separate question, after it.")
            .font(.footnote)
            .foregroundStyle(OnboardingPalette.tertiaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var settledAlways: some View {
        Text("Location is \(Text("on").foregroundStyle(OnboardingPalette.accent)).")
            .onboardingTitle()
            .padding(.bottom, 14)
        Text("It\u{2019}s set to Always, so alerts reach you with the phone locked or another app in front.")
            .onboardingLead()
            .padding(.bottom, 28)
        settledPoints
    }

    @ViewBuilder
    private var settledWhileUsing: some View {
        Text("Location is \(Text("on").foregroundStyle(OnboardingPalette.accent)).")
            .onboardingTitle()
            .padding(.bottom, 14)
        Text("It\u{2019}s set to While Using, so you\u{2019}ll get alerts while the app is open. For alerts with the phone locked, choose Always in Settings.")
            .onboardingLead()
            .padding(.bottom, 28)
        settledPoints
    }

    @ViewBuilder
    private var settledOff: some View {
        Text("Location is \(Text("off").foregroundStyle(OnboardingPalette.accent)).")
            .onboardingTitle()
            .padding(.bottom, 14)
        Text("The map and route planner still work, but the app can\u{2019}t warn you about cameras. You can turn location on for You\u{2019}re Flocked in Settings at any time.")
            .onboardingLead()
            .padding(.bottom, 28)
        onPhonePoint
    }

    /// With location allowed: what Continue asks next, while it still asks.
    private var settledPoints: some View {
        VStack(alignment: .leading, spacing: 22) {
            if notificationsNext {
                OnboardingPoint(
                    symbol: "bell.badge",
                    title: "One more question: notifications.",
                    text: "A notification is how an alert reaches a locked phone. It\u{2019}s made on your phone; there\u{2019}s no push server."
                )
            }
            onPhonePoint
        }
    }

    private var onPhonePoint: some View {
        OnboardingPoint(
            symbol: "lock.shield",
            title: "It stays on your phone.",
            text: "Your location is compared with camera positions stored on your phone. That comparison never leaves it, and the app keeps no record of where you\u{2019}ve been."
        )
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// The website's three-step picture of an alert: location in, compared on
/// the phone, alert out. Across when it fits, down when it doesn't.
private struct OnboardingOnDeviceStrip: View {
    private static let steps: [(symbol: String, label: String)] = [
        ("location.fill", "Your location"),
        ("iphone", "Compared on your phone"),
        ("bell.fill", "Alert from your phone"),
    ]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        if index > 0 { arrow("arrow.down") }
                        HStack(spacing: 12) {
                            symbol(step.symbol)
                            label(step.label)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        if index > 0 { arrow("arrow.right").padding(.top, 5) }
                        VStack(spacing: 8) {
                            symbol(step.symbol)
                            label(step.label).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { OnboardingPalette.hairline.frame(height: 1) }
        .overlay(alignment: .bottom) { OnboardingPalette.hairline.frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your location is compared with camera positions on your phone, and the alert comes from your phone.")
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title3)
            .foregroundStyle(OnboardingPalette.accent)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(OnboardingPalette.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func arrow(_ name: String) -> some View {
        Image(systemName: name)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(OnboardingPalette.tertiaryText)
    }
}

// MARK: - 3. Offline region

private struct OnboardingRegionPage: View {
    let onContinue: () -> Void

    @State private var installed: [InstalledRegion] = []
    @State private var showOfflineRouting = false

    var body: some View {
        OnboardingPage(step: 3) {
            Text("Routes are planned \(Text("on your phone").foregroundStyle(OnboardingPalette.accent)).")
                .onboardingTitle()
                .padding(.bottom, 14)
            Text("That needs your state\u{2019}s road data on the phone: one download per state.")
                .onboardingLead()
                .padding(.bottom, 28)
            if !installed.isEmpty {
                installedNote
                    .padding(.bottom, 28)
            }
            VStack(alignment: .leading, spacing: 22) {
                OnboardingPoint(
                    symbol: "arrow.down.circle",
                    title: "Expect a few hundred megabytes.",
                    text: "Most states are that size, and the biggest are close to 2 GB. Use Wi-Fi."
                )
                OnboardingPoint(
                    symbol: "airplane",
                    title: "After that, no network.",
                    text: "Route planning works in airplane mode, and your start and destination never leave the phone."
                )
                OnboardingPoint(
                    symbol: "server.rack",
                    title: "The server learns the state, nothing else.",
                    text: "It sees which state you picked, not where you are or where you\u{2019}re going."
                )
            }
            .padding(.bottom, 28)
            Text("Alerts and the map work without a region. You can download one later in Settings, under Offline Routing.")
                .font(.footnote)
                .foregroundStyle(OnboardingPalette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            if installed.isEmpty {
                Button("Choose a Region") { showOfflineRouting = true }
                    .buttonStyle(OnboardingPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Button("Later", action: onContinue)
                    .buttonStyle(OnboardingSecondaryButtonStyle())
            } else {
                Button("Continue", action: onContinue)
                    .buttonStyle(OnboardingPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Button("Add Another Region") { showOfflineRouting = true }
                    .buttonStyle(OnboardingSecondaryButtonStyle())
            }
        }
        .onAppear(perform: refresh)
        // The same screen Settings and the route planner open. Nothing is
        // fetched until it is opened.
        .sheet(isPresented: $showOfflineRouting, onDismiss: refresh) {
            NavigationStack {
                OfflineRoutingView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showOfflineRouting = false }
                        }
                    }
            }
        }
    }

    private var installedNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(OnboardingPalette.accent)
                .accessibilityHidden(true)
            Text("\(installed.map(\.name).formatted(.list(type: .and))) downloaded.")
                .foregroundStyle(OnboardingPalette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.headline)
        .accessibilityElement(children: .combine)
    }

    private func refresh() {
        installed = RegionStore.installedRegions()
    }
}

// MARK: - 4. Safety and data accuracy

private struct OnboardingSafetyPage: View {
    let onFinish: () -> Void

    var body: some View {
        OnboardingPage(step: 4) {
            Text("Before you \(Text("drive").foregroundStyle(OnboardingPalette.accent)).")
                .onboardingTitle()
                .padding(.bottom, 14)
            Text("The app can warn you. It can\u{2019}t drive for you, and it can\u{2019}t see what nobody has mapped.")
                .onboardingLead()
                .padding(.bottom, 28)
            VStack(alignment: .leading, spacing: 22) {
                OnboardingPoint(
                    symbol: "eye",
                    title: "Watch the road.",
                    text: "Set your destination before you set off. Alerts and directions are spoken, so you don\u{2019}t have to look at the phone. Road signs and traffic laws come first."
                )
                OnboardingPoint(
                    symbol: "map",
                    title: "The map has gaps.",
                    text: "Camera locations come from OpenStreetMap and DeFlock, recorded by volunteers. Some cameras are missing, and some entries are out of date."
                )
                OnboardingPoint(
                    symbol: "bell.slash",
                    title: "No alert doesn\u{2019}t mean no camera.",
                    text: "A quiet road, or a route that counts zero cameras, means none are mapped there, not that none exist."
                )
            }
        } actions: {
            Button("Get Started", action: onFinish)
                .buttonStyle(OnboardingPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }
}
