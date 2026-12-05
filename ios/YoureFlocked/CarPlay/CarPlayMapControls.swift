import CarPlay
import UIKit

/// The CarPlay map's buttons.
///
/// `CPMapTemplate.h`: the template displays at most four map buttons, the
/// first four of `mapButtons`, and while the panning interface is up at most
/// two. The set follows Apple Maps and Google Maps on CarPlay: zoom, an
/// orientation (compass) button, pan, and recenter in the orientation
/// button's place once the driver has moved the map. Panning mode keeps only
/// the zoom buttons; the way out is the Done button the app must put in the
/// navigation bar (`CarPlayNavigationBar`).
enum CarPlayMapButton: CaseIterable {
    case zoomIn, zoomOut, orientation, framing, recenter, pan

    /// The buttons to show, in order. During guidance the compass gives way
    /// to Apple Maps' guidance pair: the detailed view and the overview
    /// (`framing`); once the driver has moved the map, recenter (Resume)
    /// takes its place, with no timer to bring the map back.
    static func visible(following: Bool, panning: Bool, navigating: Bool = false) -> [CarPlayMapButton] {
        if panning { return [.zoomIn, .zoomOut] }
        let third: CarPlayMapButton = following ? (navigating ? .framing : .orientation) : .recenter
        return [.zoomIn, .zoomOut, third, .pan]
    }

    /// SF Symbols available since iOS 13 or 14, as template images.
    /// `CPMapButton.h`: the focused image is made from the image's alpha.
    /// The orientation button shows the mode the map is in: an arrow with a
    /// north line for north-up, a compass for heading-up. The framing button
    /// shows where it goes: the route overview from the detailed view, the
    /// car from the overview.
    func symbolName(orientation: NavigationMapOrientation, framing: NavigationMapFraming = .detailed) -> String {
        switch self {
        case .zoomIn: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .orientation: return orientation == .northUp ? "location.north.line.fill" : "safari"
        case .framing: return framing == .detailed ? "point.topleft.down.to.point.bottomright.curvepath" : "location.north.circle"
        case .recenter: return "location.fill"
        case .pan: return "arrow.up.and.down.and.arrow.left.and.right"
        }
    }

    func image(orientation: NavigationMapOrientation, framing: NavigationMapFraming = .detailed) -> UIImage? {
        UIImage(systemName: symbolName(orientation: orientation, framing: framing),
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))?
            .withRenderingMode(.alwaysTemplate)
    }
}

/// The map template's navigation bar.
///
/// In panning mode `CPMapTemplate.h` requires the app to provide the button
/// that leaves it: "Done", on the trailing side, where iOS puts the button
/// that finishes a mode. During guidance the bar is Mapbox's, Organic Maps'
/// and CoMaps': the voice button leading and End trailing. Debug builds add
/// a leading "Simulate" button while not navigating.
enum CarPlayNavigationBar {

    enum Button: Equatable {
        case done
        case voice
        case end
        #if DEBUG
        case simulate
        #endif

        var title: String {
            switch self {
            case .done: return "Done"
            case .voice: return "Voice"
            case .end: return "End"
            #if DEBUG
            case .simulate: return "Simulate"
            #endif
            }
        }
    }

    static func leadingButtons(panning: Bool, navigating: Bool = false) -> [Button] {
        if navigating { return [.voice] }
        #if DEBUG
        return [.simulate]
        #else
        return []
        #endif
    }

    /// Done while panning, which replaces End until panning ends: End stays
    /// one press away, and the bar has room for two.
    static func trailingButtons(panning: Bool, navigating: Bool = false) -> [Button] {
        if panning { return [.done] }
        return navigating ? [.end] : []
    }

    /// Outside panning, letting the bar hide only hides buttons the driver
    /// can bring back with a touch. While panning it holds the only way out,
    /// and during a drag Mapbox keeps it up too, so the controls don't
    /// flicker under the finger.
    static func automaticallyHides(panning: Bool, dragging: Bool = false) -> Bool {
        !panning && !dragging
    }
}

/// The guidance voice button, the phone's mute: the same per-trip state
/// (`NavigationSessionController.isMuted`), so pressing either screen's
/// button changes both. With the master Voice switch off it shows silence
/// and is disabled, as the phone's is.
///
/// CoMaps' button cycles three states (all prompts, speed-camera warnings
/// only, muted). That third state has no equivalent here: the phone's mute
/// is a two-state, per-trip switch over all speech, and "cameras only" would
/// need a new trip state in `VoicePlaybackContext` and a third state on the
/// phone's button for the two screens to agree, which changes the phone.
/// So the car mirrors the phone's two states.
enum CarPlayVoiceButton {
    static func symbolName(muted: Bool, voiceEnabled: Bool) -> String {
        muted || !voiceEnabled ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }

    static func isEnabled(voiceEnabled: Bool) -> Bool { voiceEnabled }
}

/// The edges of the car's screen the driving map treats as covered, kept
/// steady while the map buttons and the navigation bar come and go.
///
/// Measured in CarPlay Simulator at the Standard preset (425 x 255 points):
/// the window's safe area is the dock on the left (49) plus either the
/// button column on the right (40) while the navigation bar is hidden, or the
/// navigation bar on top (44) and nothing on the right while it shows. The
/// bar shows whenever the driver touches anything and hides a few seconds
/// later, so following the safe area moved the car 20 points sideways and 22
/// down on every press.
///
/// So the top safe inset is ignored: the 44-point bar never reaches the car
/// in the middle of the screen. On the button column's edge the inset is the
/// column's width, which `CPWindow.mapButtonSafeAreaLayoutGuide` gives: it is
/// a strip above the buttons (measured x 385, width 36, its height following
/// the button stack), and the column runs from its leading edge to the
/// screen's edge (40). That width is read once per screen size and held. The
/// other edges follow the safe area as it changes: the dock now, and the
/// guidance cards once guidance runs.
struct CarPlayMapInsets {

    /// The column's width until the guide has been measured: the Standard
    /// preset's measurement.
    static let fallbackColumnWidth: CGFloat = 40
    /// A measured column wider than this share of the screen is not a column.
    static let maximumColumnFraction: CGFloat = 0.4

    private var measuredSize: CGSize?
    /// The column's width from the screen's edge, once measured.
    private(set) var columnWidth: CGFloat?
    /// Whether the column is on the left, once measured.
    private(set) var columnOnLeft: Bool?

    /// - Parameters:
    ///   - bounds: the map's view.
    ///   - safeArea: the view's safe area insets.
    ///   - buttonGuide: the guide's frame in `bounds`' coordinates, or nil
    ///     before the view is in a `CPWindow`.
    ///   - rightToLeft: which side to assume for the column until the guide
    ///     says: the trailing side, the left in a right-to-left layout.
    mutating func insets(bounds: CGRect, safeArea: UIEdgeInsets, buttonGuide: CGRect?, rightToLeft: Bool) -> UIEdgeInsets {
        if measuredSize != bounds.size {
            measuredSize = bounds.size
            columnWidth = nil
            columnOnLeft = nil
        }
        if columnWidth == nil, let column = Self.column(bounds: bounds, guide: buttonGuide) {
            columnWidth = column.width
            columnOnLeft = column.onLeft
        }
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        let column = columnWidth ?? Self.fallbackColumnWidth
        let onLeft = columnOnLeft ?? rightToLeft
        // On the column's edge the safe area is the column or nothing, so
        // taking the larger of the two holds still; a dock on that edge,
        // wider than the column, still counts.
        return UIEdgeInsets(
            top: 0,
            left: onLeft ? max(column, clean(safeArea.left)) : clean(safeArea.left),
            bottom: clean(safeArea.bottom),
            right: onLeft ? clean(safeArea.right) : max(column, clean(safeArea.right))
        )
    }

    /// The column beside the guide: from the guide's inner edge to the
    /// nearer side of the screen, if that is plausibly a column.
    static func column(bounds: CGRect, guide: CGRect?) -> (width: CGFloat, onLeft: Bool)? {
        guard let guide, !guide.isNull, !guide.isInfinite, guide.width > 0, guide.height > 0,
              bounds.width > 0, guide.minX.isFinite, guide.maxX.isFinite else { return nil }
        let onLeft = guide.midX < bounds.midX
        let width = onLeft ? guide.maxX - bounds.minX : bounds.maxX - guide.minX
        guard width > 0, width <= bounds.width * maximumColumnFraction else { return nil }
        return (width, onLeft)
    }
}

/// Pure pieces of the CarPlay map that don't need a car to test.
enum CarPlayMapControls {

    /// The map steps for one press of a CarPlay pan arrow. The direction is an
    /// option set and a knob can report a diagonal, so it may be two steps.
    static func panDirections(_ direction: CPMapTemplate.PanDirection) -> [NavigationPanDirection] {
        var steps: [NavigationPanDirection] = []
        if direction.contains(.up) { steps.append(.up) }
        if direction.contains(.down) { steps.append(.down) }
        if direction.contains(.left) { steps.append(.left) }
        if direction.contains(.right) { steps.append(.right) }
        return steps
    }

    /// The interface style for the car's suggested content style. Apple asks
    /// navigation apps to follow the car, not the phone; unspecified follows
    /// the system.
    static func interfaceStyle(for contentStyle: UIUserInterfaceStyle) -> UIUserInterfaceStyle {
        switch contentStyle {
        case .light: return .light
        case .dark: return .dark
        default: return .unspecified
        }
    }
}
