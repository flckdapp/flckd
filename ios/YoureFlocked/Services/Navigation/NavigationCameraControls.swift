import CoreGraphics
import CoreLocation
import MapKit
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
        let insets = clean(insets)
        let top = insets.top, left = insets.left
        let bottom = insets.bottom, right = insets.right
        let visibleWidth = bounds.width - left - right
        let visibleHeight = bounds.height - top - bottom
        let focusX = visibleWidth > 0 ? bounds.minX + left + visibleWidth / 2 : bounds.midX
        let focusY = visibleHeight > 0 ? bounds.minY + top + visibleHeight / 2 : bounds.midY
        let halfWidth = max(focusX - bounds.minX, bounds.maxX - focusX)
        let halfHeight = max(focusY - bounds.minY, bounds.maxY - focusY)
        return CGRect(x: focusX - halfWidth, y: focusY - halfHeight, width: halfWidth * 2, height: halfHeight * 2)
    }

    /// Insets with negative and non-finite edges set to zero.
    static func clean(_ insets: UIEdgeInsets) -> UIEdgeInsets {
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        return UIEdgeInsets(top: clean(insets.top), left: clean(insets.left),
                            bottom: clean(insets.bottom), right: clean(insets.right))
    }

    /// How far `frame` extends past `bounds` on each side; zero where it doesn't.
    static func overhang(of frame: CGRect, in bounds: CGRect) -> UIEdgeInsets {
        clean(UIEdgeInsets(top: bounds.minY - frame.minY, left: bounds.minX - frame.minX,
                           bottom: frame.maxY - bounds.maxY, right: frame.maxX - bounds.maxX))
    }

    static func adding(_ a: UIEdgeInsets, to b: UIEdgeInsets) -> UIEdgeInsets {
        UIEdgeInsets(top: a.top + b.top, left: a.left + b.left, bottom: a.bottom + b.bottom, right: a.right + b.right)
    }

    // MARK: - Ground Moves

    /// A held CarPlay arrow moves this many button steps a second.
    static let heldPanStepsPerSecond = 2.0
    /// The furthest pitch a two-finger slide reaches, as in Maps' 3D view.
    static let maximumPitch = 60.0
    /// Degrees of tilt per point the fingers slide.
    static let pitchPerPoint = 0.3
    /// How long a released drag keeps moving at its release speed.
    static let glideSeconds = 0.2

    /// One button step on screen: a quarter of the visible size, pointing at
    /// what comes into view. `.up` moves the view towards the top of the
    /// screen.
    static func panVector(_ direction: NavigationPanDirection, visibleSize: CGSize) -> CGVector {
        let dx = max(0, visibleSize.width) * panFraction
        let dy = max(0, visibleSize.height) * panFraction
        switch direction {
        case .up: return CGVector(dx: 0, dy: -dy)
        case .down: return CGVector(dx: 0, dy: dy)
        case .left: return CGVector(dx: -dx, dy: 0)
        case .right: return CGVector(dx: dx, dy: 0)
        }
    }

    /// A screen vector (x right, y down, points) as metres north and east on
    /// the ground, for a camera facing `heading` degrees: screen up is the
    /// heading, screen right a quarter turn clockwise from it.
    static func groundOffset(_ vector: CGVector, heading: Double, metersPerPoint: Double) -> (north: Double, east: Double) {
        guard heading.isFinite, metersPerPoint.isFinite else { return (0, 0) }
        let radians = heading * .pi / 180
        let forward = -Double(vector.dy) * metersPerPoint
        let right = Double(vector.dx) * metersPerPoint
        return (forward * cos(radians) - right * sin(radians), forward * sin(radians) + right * cos(radians))
    }

    /// `coordinate` moved by metres north and east. Longitude uses the
    /// latitude halfway along the move, so moving back by the same metres
    /// returns exactly.
    static func moved(_ coordinate: CLLocationCoordinate2D, by offset: (north: Double, east: Double)) -> CLLocationCoordinate2D {
        let metresPerDegree = 111_320.0
        let latitude = coordinate.latitude + offset.north / metresPerDegree
        let middle = (coordinate.latitude + latitude) / 2 * .pi / 180
        let scale = max(cos(middle), 0.01)
        return CLLocationCoordinate2D(latitude: latitude,
                                      longitude: coordinate.longitude + offset.east / (metresPerDegree * scale))
    }

    /// The camera distance a pinch may set: the button zoom's range.
    static func clampedDistance(_ distance: Double) -> Double {
        guard distance.isFinite, distance > 0 else { return minimumDistance }
        return min(maximumDistance, max(minimumDistance, distance))
    }

    /// The heading after the fingers turn by `radians`, clockwise positive.
    /// Turning the fingers clockwise turns the map clockwise, which is the
    /// camera turning the other way.
    static func rotatedHeading(_ heading: Double, byRadians radians: Double) -> Double {
        let turned = heading - radians * 180 / .pi
        let wrapped = turned.truncatingRemainder(dividingBy: 360)
        return wrapped < 0 ? wrapped + 360 : wrapped
    }

    /// The pitch after the fingers slide up by `points` (negative is down).
    static func pitched(_ pitch: Double, fingersMovedUpBy points: Double) -> Double {
        guard points.isFinite else { return pitch }
        return min(maximumPitch, max(0, pitch + points * pitchPerPoint))
    }

    /// How much further a released drag carries the map, on screen: the
    /// opposite of the finger's velocity, for `glideSeconds`, at most half
    /// the visible size.
    static func glide(velocity: CGPoint, visibleSize: CGSize) -> CGVector {
        guard velocity.x.isFinite, velocity.y.isFinite else { return .zero }
        let limitX = max(0, visibleSize.width) / 2, limitY = max(0, visibleSize.height) / 2
        let dx = min(limitX, max(-limitX, -velocity.x * glideSeconds))
        let dy = min(limitY, max(-limitY, -velocity.y * glideSeconds))
        return CGVector(dx: dx, dy: dy)
    }

    /// MapKit's camera has a fixed vertical field of view, so the ground
    /// scale across the middle of the map is the camera distance times this,
    /// over the map view's height. Measured in the iOS 27.2 simulator: 1.012
    /// m per point at 450 m on a 240-point view, 0.304 on 800 points, 0.607
    /// on 400 (about a 30-degree field). Pitch doesn't change it along the
    /// middle row, which is as far from the eye as the centre.
    static let groundSpanPerDistance = 0.5396

    static func metersPerPoint(distance: Double, viewHeight: Double) -> Double {
        guard distance.isFinite, distance > 0, viewHeight.isFinite, viewHeight > 0 else { return 1 }
        return distance * groundSpanPerDistance / viewHeight
    }

    /// Whether two cameras are, to within a metre and a tenth of a degree,
    /// the same view.
    static func sameCamera(_ a: MKMapCamera, _ b: MKMapCamera) -> Bool {
        let ground = MKMapPoint(a.centerCoordinate).distance(to: MKMapPoint(b.centerCoordinate))
        return ground < 1
            && abs(a.centerCoordinateDistance - b.centerCoordinateDistance) < max(1, b.centerCoordinateDistance * 0.001)
            && abs(a.pitch - b.pitch) < 0.1
            && abs(((a.heading - b.heading + 540).truncatingRemainder(dividingBy: 360)) - 180) < 0.1
    }
}
