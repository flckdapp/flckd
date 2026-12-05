import CoreGraphics
import CoreLocation
import MapKit
import UIKit

/// Which way a map button moves the view. `.up` shows what is above the
/// current view, as CarPlay's pan buttons do.
enum NavigationPanDirection: CaseIterable, Sendable {
    case up, down, left, right
}

/// What the camera frames while it follows. Detailed follows the car; the
/// overview is Apple Maps' guidance overview: north-up and flat, framing the
/// rest of the route. The phone only uses detailed.
enum NavigationMapFraming: Sendable {
    case detailed, overview

    var toggled: NavigationMapFraming { self == .detailed ? .overview : .detailed }
}

/// Pure camera arithmetic for the driving map's buttons and host insets.
///
/// CarPlay delivers no touches to its window, so the map is panned and zoomed
/// from buttons, and the buttons cover part of the screen. These numbers are
/// kept apart from `NavigationMapController` so they can be tested without a
/// map view.
enum NavigationCameraControls {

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

    /// The middle of the part of `bounds` inside `margins`: where MapKit
    /// draws the camera's centre, and so where the car sits while followed.
    /// The middle of `bounds` on an axis the margins cover completely.
    static func focus(in bounds: CGRect, margins: UIEdgeInsets) -> CGPoint {
        let m = clean(margins)
        let width = bounds.width - m.left - m.right
        let height = bounds.height - m.top - m.bottom
        return CGPoint(x: width > 0 ? bounds.minX + m.left + width / 2 : bounds.midX,
                       y: height > 0 ? bounds.minY + m.top + height / 2 : bounds.midY)
    }

    /// Insets with negative and non-finite edges set to zero.
    static func clean(_ insets: UIEdgeInsets) -> UIEdgeInsets {
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        return UIEdgeInsets(top: clean(insets.top), left: clean(insets.left),
                            bottom: clean(insets.bottom), right: clean(insets.right))
    }

    // MARK: - Ground Moves

    /// The furthest pitch a two-finger slide reaches, as in Maps' 3D view.
    static let maximumPitch = 60.0
    /// Degrees of tilt per point the fingers slide.
    static let pitchPerPoint = 0.3

    /// One arrow press moves the map by the ground distance from the middle
    /// of the visible map to a point this fraction of its smaller side below
    /// it: Mapbox Navigation's CarPlay step. Organic Maps moves a tenth of
    /// the view per press, which on a 255-point car screen is about 25
    /// points and takes many presses to get anywhere; holding an arrow
    /// covers fine movement here.
    static let arrowStepFraction: CGFloat = 0.5
    /// A held arrow moves this many presses' worth of ground a second.
    static let heldArrowStepsPerSecond = 1.0

    /// The screen distance below the middle whose ground distance is one
    /// arrow step.
    static func arrowStepPoints(visibleSize: CGSize) -> CGFloat {
        max(0, min(visibleSize.width, visibleSize.height)) * arrowStepFraction
    }

    /// The compass bearing an arrow moves the middle of the map, for a camera
    /// facing `heading`: up is the way the camera faces, right a quarter turn
    /// clockwise. Right shows what is to the right.
    static func arrowBearing(_ direction: NavigationPanDirection, heading: Double) -> Double {
        let offset: Double
        switch direction {
        case .up: offset = 0
        case .right: offset = 90
        case .down: offset = 180
        case .left: offset = 270
        }
        let bearing = (heading + offset).truncatingRemainder(dividingBy: 360)
        return bearing < 0 ? bearing + 360 : bearing
    }

    /// `coordinate` moved `meters` along `bearing` degrees.
    static func moved(_ coordinate: CLLocationCoordinate2D, meters: Double, bearing: Double) -> CLLocationCoordinate2D {
        guard meters.isFinite, bearing.isFinite else { return coordinate }
        let radians = bearing * .pi / 180
        return moved(coordinate, by: (north: meters * cos(radians), east: meters * sin(radians)))
    }

    /// The camera centre after one drag update. CarPlay reports each update
    /// as the movement since the last one, and the map content follows the
    /// finger, so the ground now under the middle is what was under the
    /// middle minus that movement. `from` is the coordinate under the middle,
    /// `to` the coordinate under the middle minus the translation; the centre
    /// moves by their difference, as Mapbox's `dragCameraOptions` does.
    static func dragged(_ center: CLLocationCoordinate2D, from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: center.latitude + (to.latitude - from.latitude),
                               longitude: center.longitude + (to.longitude - from.longitude))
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

    /// MapKit's camera has a fixed vertical field of view, so the ground
    /// scale across the middle of the map is the camera distance times this,
    /// over the map view's height. Measured in the iOS 27.2 simulator: about
    /// 1.01 m per point at 450 m on a 240-point view, 0.30 on 800 points and
    /// 0.61 on 400 (a field of about 30 degrees). Pitch doesn't change it
    /// along the middle row, which is as far from the eye as the centre.
    static let groundSpanPerDistance = 0.5396

    static func metersPerPoint(distance: Double, viewHeight: Double) -> Double {
        guard distance.isFinite, distance > 0, viewHeight.isFinite, viewHeight > 0 else { return 1 }
        return distance * groundSpanPerDistance / viewHeight
    }

    // MARK: - Overview

    /// The overview keeps this share of the visible map as a margin around
    /// the remaining route.
    static let overviewPadding = 1.2
    /// The overview never comes closer than the city follow camera, so the
    /// last few hundred metres still read as an overview.
    static let minimumOverviewDistance = 450.0

    /// The north-up, flat camera that fits `points` inside the visible part
    /// of the map: the centre of their bounding box, from the distance whose
    /// ground scale (`metersPerPoint`) fits both sides with a margin. Nil
    /// without points or a visible area.
    static func overviewCamera(points: [CLLocationCoordinate2D], visibleSize: CGSize, viewHeight: Double)
        -> (center: CLLocationCoordinate2D, distance: Double)? {
        let valid = points.filter { CLLocationCoordinate2DIsValid($0) }
        guard !valid.isEmpty, visibleSize.width > 0, visibleSize.height > 0, viewHeight.isFinite, viewHeight > 0 else { return nil }
        let mapPoints = valid.map(MKMapPoint.init)
        let minX = mapPoints.map(\.x).min() ?? 0, maxX = mapPoints.map(\.x).max() ?? 0
        let minY = mapPoints.map(\.y).min() ?? 0, maxY = mapPoints.map(\.y).max() ?? 0
        let center = MKMapPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2).coordinate
        let metersPerMapPoint = MKMetersPerMapPointAtLatitude(center.latitude)
        let width = (maxX - minX) * metersPerMapPoint
        let height = (maxY - minY) * metersPerMapPoint
        let perPoint = max(width / Double(visibleSize.width), height / Double(visibleSize.height)) * overviewPadding
        let distance = perPoint * viewHeight / groundSpanPerDistance
        guard distance.isFinite else { return nil }
        return (center, min(maximumDistance, max(minimumOverviewDistance, distance)))
    }

    /// Whether the overview should move to a newly computed camera: when its
    /// centre has moved a tenth of the view's distance or its distance by a
    /// tenth. Each fix shortens the remaining route a little, and moving the
    /// map for every one of those would make it creep.
    static func overviewNeedsMove(from old: (center: CLLocationCoordinate2D, distance: Double)?,
                                  to new: (center: CLLocationCoordinate2D, distance: Double)) -> Bool {
        guard let old, old.distance > 0 else { return true }
        let moved = MKMapPoint(old.center).distance(to: MKMapPoint(new.center))
        return moved > old.distance * 0.1 || abs(new.distance - old.distance) > old.distance * 0.1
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
