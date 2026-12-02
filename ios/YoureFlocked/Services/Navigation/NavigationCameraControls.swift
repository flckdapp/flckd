import CoreGraphics
import UIKit

/// Which way a map button moves the view. `.up` shows what is above the
/// current view, as CarPlay's pan buttons do.
enum NavigationPanDirection: CaseIterable, Sendable {
    case up, down, left, right
}

/// Pure camera arithmetic for the driving map's buttons and host insets.
///
/// CarPlay delivers no touches to its window, so the map is panned and zoomed
/// from buttons, and the buttons cover part of the screen. These numbers are
/// kept apart from `NavigationMapController` so they can be tested without a
/// map view.
enum NavigationCameraControls {

    /// One pan press moves the view by this fraction of its visible size.
    static let panFraction: CGFloat = 0.25
    /// One zoom press halves or doubles the camera distance.
    static let zoomFactor = 2.0
    /// Closer than the 450 m city follow camera allows, so a zoom-in press
    /// always does something, but not so close that MapKit shows nothing.
    static let minimumDistance = 150.0
    /// Wide enough to see a whole long trip; MapKit clamps further anyway.
    static let maximumDistance = 200_000.0

    /// The point, in the map view's coordinates, that becomes the new centre.
    ///
    /// `center` is the map's centre point. `visibleSize` is what the driver
    /// can see, which is smaller than the map when the host covers an edge.
    static func panTarget(_ direction: NavigationPanDirection, center: CGPoint, visibleSize: CGSize) -> CGPoint {
        let dx = max(0, visibleSize.width) * panFraction
        let dy = max(0, visibleSize.height) * panFraction
        switch direction {
        case .up: return CGPoint(x: center.x, y: center.y - dy)
        case .down: return CGPoint(x: center.x, y: center.y + dy)
        case .left: return CGPoint(x: center.x - dx, y: center.y)
        case .right: return CGPoint(x: center.x + dx, y: center.y)
        }
    }

    /// The camera distance after one zoom press, clamped to a usable range.
    static func zoomedDistance(_ distance: Double, zoomingIn: Bool) -> Double {
        guard distance.isFinite, distance > 0 else { return distance }
        let next = zoomingIn ? distance / zoomFactor : distance * zoomFactor
        return min(maximumDistance, max(minimumDistance, next))
    }

    /// Where to lay out the map view so its centre, where the follow camera
    /// puts the car, is the centre of the part nobody covers.
    ///
    /// MapKit centres the camera on the view and ignores safe area and layout
    /// margins when doing so. Rather than offset every camera write, the map
    /// is made larger than `bounds` on the side opposite the covered edge. It
    /// still covers all of `bounds`; the overhang is clipped by the host.
    /// With nothing covered this is `bounds` exactly.
    static func mapFrame(in bounds: CGRect, obscured insets: UIEdgeInsets) -> CGRect {
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        let top = clean(insets.top), left = clean(insets.left)
        let bottom = clean(insets.bottom), right = clean(insets.right)
        let visibleWidth = bounds.width - left - right
        let visibleHeight = bounds.height - top - bottom
        let focusX = visibleWidth > 0 ? bounds.minX + left + visibleWidth / 2 : bounds.midX
        let focusY = visibleHeight > 0 ? bounds.minY + top + visibleHeight / 2 : bounds.midY
        let halfWidth = max(focusX - bounds.minX, bounds.maxX - focusX)
        let halfHeight = max(focusY - bounds.minY, bounds.maxY - focusY)
        return CGRect(x: focusX - halfWidth, y: focusY - halfHeight, width: halfWidth * 2, height: halfHeight * 2)
    }
}
