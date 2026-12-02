import CarPlay
import MapKit
import QuartzCore
import SwiftUI
import UIKit

/// The driving map, without SwiftUI: a retained `MKMapView`, the display-linked
/// puck and follow camera, route overlays, camera warnings and the destination.
///
/// The phone hosts it through `NavigationMotionMap`; CarPlay hosts it as the
/// root view controller of its `CPWindow`. It is a view controller rather than
/// an object that owns a map view because both hosts take one: CarPlay's window
/// needs a root view controller and SwiftUI embeds one as readily as a view.
///
/// The display link changes only the existing puck and camera. Camera warning
/// annotations and route overlays are reconciled at GPS rate, never per frame.
///
/// The display link retains the controller. Call `stop()` when the host is
/// done with the map.
@MainActor final class NavigationMapController: UIViewController, MKMapViewDelegate {

    struct Configuration {
        /// Apple's CarPlay rules let the map view draw only the map.
        var showsCompass = true
        /// CarPlay delivers no touches to its window; its map buttons call
        /// `zoomIn()`, `zoomOut()` and `pan(_:)` instead.
        var observesTouches = true
    }

    let configuration: Configuration

    /// False once the driver has moved the map, until `recenter()`. Starts true.
    private(set) var isFollowing = true

    /// Called whenever `isFollowing` changes, including from `recenter()` and
    /// `stopFollowing()`.
    var onFollowingChange: ((Bool) -> Void)?

    /// Edges of this view the host draws over. The follow camera keeps the car
    /// in the middle of what's left. Zero on the phone, where the driving
    /// screen's chrome floats over the map.
    var obscuredInsets: UIEdgeInsets = .zero {
        didSet { if obscuredInsets != oldValue { view.setNeedsLayout() } }
    }

    private let map = MKMapView()
    private let puck = MKPointAnnotation()
    private var link: CADisplayLink?
    private weak var linkScreen: UIScreen?
    private var motion = NavigationMotion()
    private var zoom = NavigationZoom()
    private var speed: Double?
    private var timestamp: Date?
    private var cameras: [SurveillanceCamera] = []
    private var cameraAnnotations: [MKPointAnnotation] = []
    private var cameraModels: [ObjectIdentifier: SurveillanceCamera] = [:]
    private var geometry: [CLLocationCoordinate2D] = []
    private var destination: MKPointAnnotation?
    private var heading = 0.0
    private var ready = false
    private var cameraHosts: [ObjectIdentifier: UIHostingController<CameraMarkerView>] = [:]
    private var wasFollowing = false
    private var wasMoving = false
    private var lastMapHeading = Double.nan
    private var renderRoute: [CLLocationCoordinate2D] = []
    private var annotationCenter: CLLocationCoordinate2D?
    private var sceneObservers: [NSObjectProtocol] = []
    private let followingPuck = NavigationPuckView()
    private var followState = NavigationFollowState()
    private var recenterStart: (time: TimeInterval, camera: MKMapCamera)?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        super.init(nibName: nil, bundle: nil)
        puck.title = "You"
        map.delegate = self
        map.pointOfInterestFilter = .excludingAll
        map.showsCompass = configuration.showsCompass
        map.addAnnotation(puck)
        installFollowingPuck(on: map)
        if configuration.observesTouches {
            let observer = MapTouchObserver(target: nil, action: nil)
            observer.onBegin = { [weak self] in self?.beginInteraction() }
            observer.onEnd = { [weak self] in self?.endInteraction() }
            map.addGestureRecognizer(observer)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let host = MapHostView()
        // The map overhangs this view when the host covers an edge.
        host.clipsToBounds = true
        host.onWindowChange = { [weak self] in self?.windowDidChange() }
        host.addSubview(map)
        view = host
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        map.frame = NavigationCameraControls.mapFrame(in: view.bounds, obscured: obscuredInsets)
    }

    // MARK: - Display Link

    /// Called when the view enters or leaves a window. The display link is
    /// made for the screen the window is on: a link made with
    /// `CADisplayLink(target:selector:)` follows the phone's display, which
    /// may be asleep while the map is on the car's screen.
    private func windowDidChange() {
        for observer in sceneObservers { NotificationCenter.default.removeObserver(observer) }
        sceneObservers = []
        guard let window = view.window else {
            refreshPause()
            return
        }
        if link == nil || linkScreen !== window.screen {
            link?.invalidate()
            let link = makeDisplayLink(for: window)
            let maximum = Float(window.screen.maximumFramesPerSecond)
            let minimum = min(30, maximum)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: minimum, maximum: maximum, preferred: maximum)
            link.add(to: .main, forMode: .common)
            self.link = link
            linkScreen = window.screen
        }
        if let scene = Self.scene(of: window) {
            // Pause with the scene that shows the map, not the whole app:
            // CarPlay's scene stays in the foreground while the phone is locked.
            sceneObservers.append(NotificationCenter.default.addObserver(
                forName: UIScene.didEnterBackgroundNotification, object: scene, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.link?.isPaused = true }
            })
            sceneObservers.append(NotificationCenter.default.addObserver(
                forName: UIScene.didActivateNotification, object: scene, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.link?.isPaused = false }
            })
        }
        refreshPause()
    }

    private func makeDisplayLink(for window: UIWindow) -> CADisplayLink {
        // `windowScene` is unavailable on `CPWindow`; its scene is a
        // `CPTemplateApplicationScene`, which is not a window scene.
        if #available(iOS 27, *), !(window is CPWindow), let scene = window.windowScene,
           let link = scene.displayLink(target: self, selector: #selector(renderFrame)) {
            return link
        }
        return window.screen.displayLink(withTarget: self, selector: #selector(renderFrame))
            ?? CADisplayLink(target: self, selector: #selector(renderFrame))
    }

    /// The scene the window belongs to: a `CPWindow` names its CarPlay scene
    /// through `templateApplicationScene`, any other window through
    /// `windowScene`.
    private static func scene(of window: UIWindow) -> UIScene? {
        if let car = window as? CPWindow { return car.templateApplicationScene }
        return window.windowScene
    }

    /// True while a destination pin is on the map.
    var showsDestination: Bool { destination != nil }

    /// True while the display link exists and isn't paused: the view is in a
    /// window whose scene isn't in the background.
    var isDisplayLinkRunning: Bool { link.map { !$0.isPaused } ?? false }

    private func refreshPause() {
        guard let window = view.window else {
            link?.isPaused = true
            return
        }
        link?.isPaused = Self.scene(of: window)?.activationState == .background
    }

    /// Stops the display link and releases the controller from it. The map
    /// stops moving for good; make a new controller to show it again.
    func stop() {
        link?.invalidate()
        link = nil
        for observer in sceneObservers { NotificationCenter.default.removeObserver(observer) }
        sceneObservers = []
        map.delegate = nil
    }

    private func installFollowingPuck(on map: MKMapView) {
        followingPuck.translatesAutoresizingMaskIntoConstraints = false
        followingPuck.isUserInteractionEnabled = false
        // Hidden until the first fix, so a map with no position yet (CarPlay
        // before a fix arrives) doesn't show the car somewhere it isn't.
        followingPuck.isHidden = true
        map.addSubview(followingPuck)
        NSLayoutConstraint.activate([
            followingPuck.centerXAnchor.constraint(equalTo: map.centerXAnchor),
            followingPuck.centerYAnchor.constraint(equalTo: map.centerYAnchor),
            followingPuck.widthAnchor.constraint(equalToConstant: 34),
            followingPuck.heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    // MARK: - Follow And Camera Controls

    /// Resumes following, blending from the current camera to the follow
    /// camera over 0.8 seconds. Waits for an active touch to end.
    func recenter() {
        guard !isFollowing else { return }
        isFollowing = true
        followState.recenter()
        recenterStart = (CACurrentMediaTime(), map.camera)
        onFollowingChange?(true)
    }

    /// Stops following without moving the camera.
    func stopFollowing() {
        guard isFollowing else { return }
        isFollowing = false
        followState.stopFollowing()
        onFollowingChange?(false)
    }

    /// Halves the camera distance. Leaves follow mode, like a pinch.
    func zoomIn() { zoomCamera(in: true) }

    /// Doubles the camera distance. Leaves follow mode, like a pinch.
    func zoomOut() { zoomCamera(in: false) }

    /// Moves the view a quarter of its size. Leaves follow mode, like a drag.
    func pan(_ direction: NavigationPanDirection) {
        yieldCamera()
        let center = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
        let target = NavigationCameraControls.panTarget(direction, center: center, visibleSize: view.bounds.size)
        let coordinate = map.convert(target, toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        let old = map.camera
        let camera = MKMapCamera(lookingAtCenter: coordinate, fromDistance: old.centerCoordinateDistance, pitch: old.pitch, heading: old.heading)
        map.setCamera(camera, animated: true)
    }

    private func zoomCamera(in zoomingIn: Bool) {
        yieldCamera()
        let old = map.camera
        let distance = NavigationCameraControls.zoomedDistance(old.centerCoordinateDistance, zoomingIn: zoomingIn)
        let camera = MKMapCamera(lookingAtCenter: old.centerCoordinate, fromDistance: distance, pitch: old.pitch, heading: old.heading)
        map.setCamera(camera, animated: true)
    }

    /// A map button takes the camera the way a touch does: touch down, then up
    /// with no recenter pending, so follow stays off until `recenter()`.
    private func yieldCamera() {
        beginInteraction()
        endInteraction()
    }

    // MARK: - Snapshot

    func update(_ snapshot: NavigationSnapshot) {
        refreshPause()
        if cameras != snapshot.cameras {
            map.removeAnnotations(cameraAnnotations)
            cameras = snapshot.cameras
            cameraModels.removeAll()
            cameraHosts.removeAll()
            annotationCenter = nil
            cameraAnnotations = cameras.map { camera in
                let annotation = MKPointAnnotation()
                annotation.coordinate = camera.coordinate
                annotation.title = camera.displayName
                cameraModels[ObjectIdentifier(annotation)] = camera
                return annotation
            }
        }
        if let here = snapshot.userLocation?.coordinates.clLocationCoordinate2D,
           annotationCenter.map({ NavigationMotion.distance($0, here) >= 1000 }) ?? true {
            annotationCenter = here
            // Reconcile at kilometre boundaries, not display ticks. The
            // five-kilometre margin covers the speed-dependent viewport.
            let nearby = cameraAnnotations.filter { NavigationMotion.distance(here, $0.coordinate) < 5000 }
            let wanted = Set(nearby.map(ObjectIdentifier.init))
            let shown = map.annotations.filter { cameraModels[ObjectIdentifier($0)] != nil }
            let existing = Set(shown.map(ObjectIdentifier.init))
            map.removeAnnotations(shown.filter { !wanted.contains(ObjectIdentifier($0)) })
            cameraHosts = cameraHosts.filter { wanted.contains($0.key) }
            map.addAnnotations(nearby.filter { !existing.contains(ObjectIdentifier($0)) })
        }
        if !sameGeometry(geometry, snapshot.remainingGeometry) {
            geometry = snapshot.remainingGeometry
            map.removeOverlays(map.overlays)
            if geometry.count > 1 {
                let casing = MKPolyline(coordinates: geometry, count: geometry.count)
                casing.title = "route-casing"
                map.addOverlay(casing)
                map.addOverlay(MKPolyline(coordinates: geometry, count: geometry.count))
            }
        }
        if !sameGeometry(renderRoute, snapshot.motionGeometry) { renderRoute = snapshot.motionGeometry }
        if let coordinate = snapshot.destinationCoordinate {
            if destination.map({ $0.coordinate.latitude != coordinate.latitude || $0.coordinate.longitude != coordinate.longitude }) ?? true {
                if let destination { map.removeAnnotation(destination) }
                let pin = MKPointAnnotation(); pin.coordinate = coordinate; pin.title = snapshot.destinationName
                destination = pin; map.addAnnotation(pin)
            }
        } else if let destination {
            // CarPlay keeps one map across trips; the pin goes when guidance does.
            map.removeAnnotation(destination)
            self.destination = nil
        }
        guard let location = snapshot.userLocation, location.timestamp != timestamp else { return }
        timestamp = location.timestamp
        speed = location.speed?.value
        let course = location.courseOverGround.map { Double($0.degrees) } ?? heading
        motion.receive(.init(coordinate: location.coordinates.clLocationCoordinate2D, heading: course),
                       at: CACurrentMediaTime(), route: renderRoute.isEmpty ? geometry : renderRoute, onRoute: snapshot.isOnRoute)
        ready = true
    }

    private func sameGeometry(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }

    // MARK: - Per Frame

    @objc private func renderFrame() {
        let now = CACurrentMediaTime()
        guard ready, let pose = motion.sample(at: now) else { return }
        // Observe recognizers directly before *every* camera write. MapKit
        // may report regionWillChange while our setCamera call is nested.
        if mapGestureIsActive(map), followState.following { beginInteraction() }
        let distance = zoom.update(speed: speed, at: now)
        let moving = motion.isMoving(at: now)
        let needsFrame = moving || wasMoving || zoom.isSettling || recenterStart != nil || wasFollowing != followState.canDriveCamera || !lastMapHeading.isFinite
        guard needsFrame else { return }
        wasMoving = moving
        wasFollowing = followState.canDriveCamera
        heading = pose.heading
        UIView.performWithoutAnimation {
            followingPuck.isHidden = false
            map.view(for: puck)?.isHidden = true
            // Following uses a screen-anchored puck. MapKit lays out
            // annotations separately from camera rendering, so moving both
            // coordinates on one callback still permits a screen-space hop.
            if followState.canDriveCamera {
                var center = pose.coordinate
                var followDistance = distance
                var heading = pose.heading
                var pitch = 45.0
                if let transition = recenterStart {
                    let t = min(1, max(0, (now - transition.time) / 0.8))
                    let eased = t * t * (3 - 2 * t)
                    let old = transition.camera
                    center = CLLocationCoordinate2D(latitude: old.centerCoordinate.latitude + (center.latitude - old.centerCoordinate.latitude) * eased,
                                                    longitude: old.centerCoordinate.longitude + (center.longitude - old.centerCoordinate.longitude) * eased)
                    followDistance = old.centerCoordinateDistance + (distance - old.centerCoordinateDistance) * eased
                    heading = NavigationMotion.heading(from: old.heading, to: heading, fraction: eased)
                    pitch = old.pitch + (45 - old.pitch) * eased
                    if t >= 1 { recenterStart = nil }
                }
                let camera = MKMapCamera(lookingAtCenter: center, fromDistance: followDistance, pitch: pitch, heading: heading)
                map.setCamera(camera, animated: false)
            }
            positionPuck(pose, on: map)
            if !lastMapHeading.isFinite || abs(map.camera.heading - lastMapHeading) > 0.2 {
                lastMapHeading = map.camera.heading
                for host in cameraHosts.values where host.view.window != nil {
                    host.view.superview?.transform = CGAffineTransform(rotationAngle: -map.camera.heading * .pi / 180)
                }
            }
        }
    }

    // MARK: - Touches

    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        if followState.following, mapGestureIsActive(mapView) { beginInteraction() }
    }

    private func mapGestureIsActive(_ view: UIView) -> Bool {
        (view.gestureRecognizers ?? []).contains { !($0 is MapTouchObserver) && ($0.state == .began || $0.state == .changed) }
            || view.subviews.contains { mapGestureIsActive($0) }
    }

    private func beginInteraction() {
        followState.beginInteraction()
        recenterStart = nil
        if isFollowing {
            isFollowing = false
            onFollowingChange?(false)
        }
    }

    private func endInteraction() { followState.endInteraction() }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        if !followState.canDriveCamera {
            lastMapHeading = .nan
            if let pose = motion.sample(at: CACurrentMediaTime()) {
                positionPuck(pose, on: mapView)
            }
        }
    }

    private func positionPuck(_ pose: NavigationMotion.Pose, on map: MKMapView) {
        if followState.canDriveCamera, recenterStart == nil {
            followingPuck.transform = .identity
        } else {
            let point = map.convert(pose.coordinate, toPointTo: map)
            followingPuck.transform = CGAffineTransform(
                translationX: point.x - map.bounds.midX, y: point.y - map.bounds.midY
            ).rotated(by: (pose.heading - map.camera.heading) * .pi / 180)
        }
    }

    // MARK: - Annotation And Overlay Views

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation === puck {
            let view = MKAnnotationView(annotation: annotation, reuseIdentifier: "navigation-puck")
            let artwork = NavigationPuckView(frame: CGRect(x: 0, y: 0, width: 34, height: 34))
            view.frame = artwork.frame
            view.addSubview(artwork)
            view.isHidden = true
            return view
        }
        if let camera = cameraModels[ObjectIdentifier(annotation)] {
            let view = MKAnnotationView(annotation: annotation, reuseIdentifier: "camera-warning")
            let host = UIHostingController(rootView: CameraMarkerView(camera: camera))
            cameraHosts[ObjectIdentifier(annotation)] = host
            host.view.backgroundColor = .clear; host.view.frame = CGRect(x: 0, y: 0, width: 88, height: 88)
            view.frame = host.view.frame; view.addSubview(host.view)
            return view
        }
        let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "destination")
        view.markerTintColor = UIColor(NavigationPalette.accent)
        return view
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let polyline = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolylineRenderer(polyline: polyline)
        let casing = polyline.title == "route-casing"
        renderer.strokeColor = casing ? .white : UIColor(NavigationPalette.accent)
        renderer.lineWidth = casing ? 10 : 7
        renderer.lineCap = .round; renderer.lineJoin = .round
        return renderer
    }
}

/// The controller's root view. Reports window changes, which UIKit always
/// delivers to a view, so the display link can follow the window's screen and
/// scene even where a host doesn't forward view controller appearance calls.
private final class MapHostView: UIView {
    var onWindowChange: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
}

/// Passive touch observer: it never recognizes, prevents, delays or cancels
/// MapKit's gestures. Touch-down yields the camera before pinch/pan can begin.
private final class MapTouchObserver: UIGestureRecognizer {
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    private var touches = Set<ObjectIdentifier>()

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let first = self.touches.isEmpty
        self.touches.formUnion(touches.map(ObjectIdentifier.init))
        if first { onBegin?() }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        self.touches.subtract(touches.map(ObjectIdentifier.init))
        if self.touches.isEmpty { onEnd?(); state = .failed }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        self.touches.removeAll(); onEnd?(); state = .failed
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func reset() { super.reset(); touches.removeAll() }
}

private final class NavigationPuckView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        layer.cornerRadius = 17
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        let inner = UIView(frame: CGRect(x: 3.5, y: 3.5, width: 27, height: 27))
        inner.backgroundColor = UIColor(NavigationPalette.accent)
        inner.layer.cornerRadius = 13.5
        addSubview(inner)
        let icon = UIImageView(image: UIImage(systemName: "location.north.fill"))
        icon.tintColor = .white
        icon.frame = CGRect(x: 10, y: 10, width: 14, height: 14)
        addSubview(icon)
        accessibilityLabel = "Your position"
    }

    required init?(coder: NSCoder) { nil }
}
