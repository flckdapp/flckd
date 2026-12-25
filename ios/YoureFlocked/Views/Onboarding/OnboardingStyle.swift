import SwiftUI

// MARK: - Palette

/// The first-run screen's colours: the splash screen's slate, which it
/// follows without a change of colour, with the website's paper for text and
/// its bright teal for the one accent. Fixed rather than following the
/// Theme setting, like the splash.
enum OnboardingPalette {
    /// The splash background (`SplashView`, `SplashBackground`).
    static let slate = Color(red: 0.133, green: 0.188, blue: 0.239)
    static let paper = Color(red: 0.953, green: 0.953, blue: 0.937)
    /// 7:1 on slate, and under slate text on the main button.
    static let accent = Color(red: 0.176, green: 0.831, blue: 0.749)

    static let text = paper
    /// 7:1 on slate.
    static let secondaryText = paper.opacity(0.72)
    /// 5.4:1 on slate.
    static let tertiaryText = paper.opacity(0.6)
    static let hairline = paper.opacity(0.14)
}

// MARK: - Background

/// Slate with the website's contour lines, drawn faintly. Still.
struct OnboardingBackground: View {
    var body: some View {
        OnboardingPalette.slate
            .overlay {
                OnboardingContours()
                    .stroke(OnboardingPalette.paper.opacity(0.07), lineWidth: 1)
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The contour lines from the website's hero: two families of parallel
/// curves on a 1200 by 900 canvas, scaled to fill.
struct OnboardingContours: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for index in 0..<8 {
            let dx = CGFloat(index) * 50
            path.move(to: CGPoint(x: 900 + dx, y: -100))
            path.addCurve(to: CGPoint(x: 710 + dx, y: 290),
                          control1: CGPoint(x: 620 + dx, y: 10), control2: CGPoint(x: 950 + dx, y: 180))
            path.addCurve(to: CGPoint(x: 830 + dx, y: 650),
                          control1: CGPoint(x: 470 + dx, y: 400), control2: CGPoint(x: 590 + dx, y: 520))
            path.addCurve(to: CGPoint(x: 760 + dx, y: 990),
                          control1: CGPoint(x: 1070 + dx, y: 780), control2: CGPoint(x: 1010 + dx, y: 940))
        }
        for index in 0..<4 {
            let dx = -CGFloat(index) * 50
            path.move(to: CGPoint(x: 300 + dx, y: -100))
            path.addCurve(to: CGPoint(x: 390 + dx, y: 490),
                          control1: CGPoint(x: 570 + dx, y: 80), control2: CGPoint(x: 190 + dx, y: 260))
            path.addCurve(to: CGPoint(x: 350 + dx, y: 1000),
                          control1: CGPoint(x: 590 + dx, y: 720), control2: CGPoint(x: 520 + dx, y: 740))
        }
        // A tall screen shows a slice of the canvas. Take the slice with the
        // larger family in it rather than the gap between the two.
        let scale = max(rect.width / 1200, rect.height / 900)
        let focusX: CGFloat = rect.width < rect.height ? 860 : 600
        let transform = CGAffineTransform(translationX: rect.midX - focusX * scale, y: rect.midY - 450 * scale)
            .scaledBy(x: scale, y: scale)
        return path.applying(transform)
    }
}

// MARK: - Text

extension View {
    /// Whether the window has room to spare both ways: an iPad that isn't
    /// in a narrow split. The page is set larger there.
    fileprivate func onboardingRoomy(_ horizontal: UserInterfaceSizeClass?, _ vertical: UserInterfaceSizeClass?) -> Bool {
        horizontal == .regular && vertical == .regular
    }
}

extension Text {
    /// A page's heading: the serif the wordmark uses, tight, with the page's
    /// one emphasised phrase in the accent.
    func onboardingTitle() -> some View {
        modifier(OnboardingTitleStyle())
    }

    /// The sentence under a heading.
    func onboardingLead() -> some View {
        modifier(OnboardingLeadStyle())
    }
}

private struct OnboardingTitleStyle: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .largeTitle) private var roomySize: CGFloat = 48

    func body(content: Content) -> some View {
        let roomy = content.onboardingRoomy(horizontalSizeClass, verticalSizeClass)
        content
            .font(roomy
                  ? .system(size: roomySize, weight: .bold, design: .serif)
                  : .system(.largeTitle, design: .serif, weight: .bold))
            .tracking(roomy ? -0.9 : -0.5)
            .foregroundStyle(OnboardingPalette.text)
            .lineSpacing(-2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct OnboardingLeadStyle: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        content
            .font(content.onboardingRoomy(horizontalSizeClass, verticalSizeClass) ? .title2 : .title3)
            .foregroundStyle(OnboardingPalette.secondaryText)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One point on a page: a symbol, what it is, and a sentence or two.
/// At accessibility text sizes the symbol sits above the text, so the text
/// keeps the full width.
struct OnboardingPoint: View {
    let symbol: String
    let title: String
    let text: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var symbolWidth: CGFloat = 30

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { icon; words }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    icon.frame(width: symbolWidth, alignment: .center)
                    words
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var icon: some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(OnboardingPalette.accent)
            .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(OnboardingPalette.text)
            Text(text)
                .font(.body)
                .foregroundStyle(OnboardingPalette.secondaryText)
                .lineSpacing(2)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Controls

/// The page's main action: bright teal under slate text.
struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(OnboardingPalette.slate)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(OnboardingPalette.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// A page's other action, as text.
struct OnboardingSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(OnboardingPalette.accent.opacity(configuration.isPressed ? 0.6 : 1))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Where the reader is in the four pages, in the navigation bar.
struct OnboardingStepIndicator: View {
    let step: Int
    static let count = 4

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...Self.count, id: \.self) { index in
                Capsule()
                    .fill(index <= step ? OnboardingPalette.accent : OnboardingPalette.paper.opacity(0.22))
                    .frame(width: 22, height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step) of \(Self.count)")
    }
}

// MARK: - Page

/// A page's frame.
///
/// On a phone, or an iPad window too narrow or short to count as regular:
/// the content in a column that scrolls if it has to, with the actions
/// fixed at the bottom and the content ending above them. Fixed actions
/// don't scroll under a finger and take their height from the reading
/// area, so when they would take more than `pinnedActionsLimit` of the
/// height (two buttons at the largest text sizes on a small phone), they go
/// at the end of the scrolling content instead.
///
/// In a regular-size window: content and actions together as one block in
/// the middle, so the button isn't a screen away from what it answers; if
/// that block is taller than the window (large text), the phone's
/// arrangement again.
struct OnboardingPage<Content: View, Actions: View>: View {
    let step: Int
    var hidesBack = false
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The actions' height, measured wherever they are placed. It is the
    /// same in either place, because the width is.
    @State private var actionsHeight: CGFloat = 0

    /// The most of the window's height the fixed actions may take.
    static var pinnedActionsLimit: CGFloat { 0.3 }

    private var roomy: Bool { onboardingRoomy(horizontalSizeClass, verticalSizeClass) }
    private var gutter: CGFloat { horizontalSizeClass == .regular ? 48 : 24 }
    private var columnWidth: CGFloat { roomy ? 620 : 560 }

    var body: some View {
        Group {
            if roomy {
                ViewThatFits(in: .vertical) {
                    block
                    scrolling
                }
            } else {
                scrolling
            }
        }
        .background { OnboardingBackground() }
        .toolbar {
            ToolbarItem(placement: .principal) { OnboardingStepIndicator(step: step) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hidesBack)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: columnWidth, alignment: .leading)
    }

    private var actionStack: some View {
        VStack(spacing: 4) { actions }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
    }

    private var block: some View {
        VStack(alignment: .leading, spacing: 44) {
            column
            VStack(spacing: 4) { actions }
                .frame(maxWidth: 360)
        }
        .padding(.horizontal, gutter)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scrolling: some View {
        GeometryReader { proxy in
            let pinned = actionsHeight <= proxy.size.height * Self.pinnedActionsLimit
            ScrollView {
                VStack(spacing: 32) {
                    column
                    if !pinned {
                        actionStack.frame(maxWidth: columnWidth)
                    }
                }
                .padding(.horizontal, gutter)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pinned { pinnedActions }
            }
        }
    }

    private var pinnedActions: some View {
        actionStack
            .frame(maxWidth: columnWidth)
            .padding(.horizontal, gutter)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            // Solid under the buttons, fading in above them, so text
            // scrolling behind and the contour lines end softly.
            .background {
                LinearGradient(
                    stops: [
                        .init(color: OnboardingPalette.slate.opacity(0), location: 0),
                        .init(color: OnboardingPalette.slate, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 28)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(OnboardingPalette.slate.padding(.top, 28).ignoresSafeArea(edges: .bottom))
            }
    }
}
