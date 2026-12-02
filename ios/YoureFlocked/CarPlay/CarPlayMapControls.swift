import CarPlay
import UIKit

/// The CarPlay map's buttons, in the order `CPMapTemplate.mapButtons` takes
/// them.
///
/// The template shows at most four buttons, and only two while the panning
/// interface is up, dropping visible buttons from the end of the array. Zoom
/// comes first so it survives into panning mode; the pan button hides itself
/// while panning, since the template brings its own button to leave it.
enum CarPlayMapButton: CaseIterable {
    case zoomIn, zoomOut, recenter, pan

    /// SF Symbols that ship with iOS, drawn as template images so CarPlay
    /// tints them for the car's light or dark appearance.
    var symbolName: String {
        switch self {
        case .zoomIn: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .recenter: return "location.fill"
        case .pan: return "arrow.up.and.down.and.arrow.left.and.right"
        }
    }

    var image: UIImage? {
        UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))?
            .withRenderingMode(.alwaysTemplate)
    }

    /// Recenter only means something once the driver has moved the map, as
    /// on the phone. Pan is pointless while panning.
    func isHidden(following: Bool, panning: Bool) -> Bool {
        switch self {
        case .zoomIn, .zoomOut: return false
        case .recenter: return following
        case .pan: return panning
        }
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

    /// The edges of the car's screen the map should treat as covered.
    ///
    /// - Parameters:
    ///   - bounds: the map's view.
    ///   - safeArea: the window's safe area insets, which keep clear of the
    ///     car's own chrome.
    ///   - unobscured: the frame of `CPWindow.mapButtonSafeAreaLayoutGuide`
    ///     in `bounds`' coordinates, or nil before the view is in the window.
    /// - Returns: per edge, whichever of the two covers more.
    static func obscuredInsets(bounds: CGRect, safeArea: UIEdgeInsets, unobscured: CGRect?) -> UIEdgeInsets {
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        var insets = UIEdgeInsets(top: clean(safeArea.top), left: clean(safeArea.left),
                                  bottom: clean(safeArea.bottom), right: clean(safeArea.right))
        guard let frame = unobscured, !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 else {
            return insets
        }
        insets.top = max(insets.top, clean(frame.minY - bounds.minY))
        insets.left = max(insets.left, clean(frame.minX - bounds.minX))
        insets.bottom = max(insets.bottom, clean(bounds.maxY - frame.maxY))
        insets.right = max(insets.right, clean(bounds.maxX - frame.maxX))
        return insets
    }
}
