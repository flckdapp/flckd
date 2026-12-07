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
        /// Which cameras get markers. False (the phone's driving screen):
        /// those within 5 km of the car, reconciled each kilometre, which
        /// covers the follow camera's view at any speed; the phone's driving
        /// screen is only shown during guidance, and its route's cameras
        /// near the car are the ones that matter there. True (CarPlay, which
        /// browses, pans, zooms out and previews whole routes): those in the
        /// visible region plus a margin, clustered past the main map's
        /// threshold (`CameraMapContent`), reconciled when the region
        /// settles, at most once a second.
        var camerasInView = false
    }

    let configuration: Configuration

    /// False once the driver has moved the map, until `recenter()`. Starts true.
    private(set) var isFollowing = true

    /// Called whenever `isFollowing` changes, including from `recenter()` and
    /// `stopFollowing()`.
    var onFollowingChange: ((Bool) -> Void)?

    /// With `camerasInView`, called with the region each time the markers
    /// are reconciled for it, so the host can load cameras for what is in
    /// view. At most once a second, and only once the region has moved
    /// noticeably.
    var onVisibleRegionChange: ((MKCoordinateRegion) -> Void)?

    /// Edges of this view the host draws over. The follow camera keeps the car
    /// in the middle of what's left. Zero on the phone, where the driving
    /// screen's chrome floats over the map.
    var obscuredInsets: UIEdgeInsets = .zero {
        didSet { if obscuredInsets != oldValue { view.setNeedsLayout() } }
    }

    /// The scene showing the map, for a host whose window can't name it.
    /// The CarPlay Dashboard's window is a plain `UIWindow` in a
    /// `CPTemplateApplicationDashboardScene`, which is not a window scene, so
    /// its `windowScene` is nil. Set it before the view enters the window;
    /// nil (the phone, the car's `CPWindow`) uses the window's own scene.
    weak var hostingScene: UIScene?

    /// Which way the map faces while following. Heading-up (the phone's only
    /// mode for now) by default. Changing it while following blends to the
    /// new tilt and heading over the recenter time; changing it while the
    /// driver has moved the map turns that view in place.
    var orientation: NavigationMapOrientation = .headingUp {
        didSet {
            guard orientation != oldValue, framing == .detailed else { return }
            if followState.canDriveCamera {
                recenterStart = (CACurrentMediaTime(), map.camera)
            } else {
                let base = cameraBase
                setUserCamera(MKMapCamera(lookingAtCenter: base.centerCoordinate, fromDistance: base.centerCoordinateDistance,
                                          pitch: orientation.followPitch, heading: orientation.followHeading(course: base.heading)),
                              animated: true)
            }
        }
    }

    /// What the camera frames while following. Detailed (the phone's only
    /// mode) follows the car in `orientation`; the overview frames the rest
    /// of the route north-up and flat, as Apple Maps' guidance overview does,
    /// and moves only when that frame has changed noticeably. Changing it
    /// while following moves there; while the driver has moved the map it
    /// takes effect at `recenter()`.
    var framing: NavigationMapFraming = .detailed {
        didSet {
            guard framing != oldValue, followState.canDriveCamera else { return }
            switch framing {
            case .overview:
                recenterStart = nil
                overviewTarget = nil
                refreshOverview()
            case .detailed:
                recenterStart = (CACurrentMediaTime(), map.camera)
            }
        }
    }

    private let map = MKMapView()
    private let puck = MKPointAnnotation()
    private var overviewTarget: (center: CLLocationCoordinate2D, distance: Double)?
    private var link: CADisplayLink?
    private weak var linkScreen: UIScreen?
    private var motion = NavigationMotion()
    private var zoom = NavigationZoom()
    private var speed: Double?
    private var timestamp: Date?
    private var cameras: [SurveillanceCamera] = []
    private var cameraAnnotations: [MKPointAnnotation] = []
    private var cameraAnnotationsByID: [Int64: MKPointAnnotation] = [:]
    private var cameraModels: [ObjectIdentifier: SurveillanceCamera] = [:]
    /// The route shown's cameras and those passed, for marker styles.
    private var cameraMarks: RouteCameraMarks?
    /// The camera-visible stretches drawn over the route line.
    private var cameraStretches: RouteCameraStretches?
    private var stretchOverlays: [MKPolyline] = []
    /// The cameras whose markers were on the map when the stretch overlays
    /// were last drawn: only their stretches are.
    private var stretchCameraIDs = Set<Int64>()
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
    private var clusterAnnotations: [String: CameraClusterAnnotation] = [:]
    private var suspected: [SuspectedLocation] = []
    private var suspectedAnnotations: [String: SuspectedLocationAnnotation] = [:]
    private var culledRegion: MKCoordinateRegion?
    private var cullTask: Task<Void, Never>?
    private var cullForced = false
    private var lastCull: TimeInterval = 0
    private var sceneObservers: [NSObjectProtocol] = []
    private let followingPuck = NavigationPuckView()
    private var followState = NavigationFollowState()
    private var recenterStart: (time: TimeInterval, camera: MKMapCamera)?
    private var pendingCamera: MKMapCamera?
    private var gestureBase: MKMapCamera?
    private var pitchStart: CGPoint?
    private var continuousPan: Task<Void, Never>?
    private var appliedMargins = false
    private var puckAnchor: [NSLayoutConstraint] = []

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
        // The stretches' colour is resolved for the map's light or dark when
        // drawn; redraw them when that changes (CarPlay follows the car).
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: NavigationMapController, _: UITraitCollection) in
            controller.replaceStretchOverlays()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let host = MapHostView()
        host.clipsToBounds = true
        host.onWindowChange = { [weak self] in self?.windowDidChange() }
        host.addSubview(map)
        view = host
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        map.frame = view.bounds
        // MapKit draws the camera's centre in the middle of the map's layout
        // margins, which by default include the safe area (measured on iOS
        // 27.2, flat and tilted), and keeps its logo and Legal link inside
        // them. CarPlay's safe area changes whenever the navigation bar shows,
        // so where the host covers edges the margins are exactly those edges
        // and the safe area is left out: the car stays put and the logo stays
        // clear of the dock. The phone covers nothing and keeps MapKit's
        // defaults.
        let insets = NavigationCameraControls.clean(obscuredInsets)
        if insets != .zero || appliedMargins {
            map.insetsLayoutMarginsFromSafeArea = false
            map.layoutMargins = insets
            appliedMargins = true
        }
    }

    /// Where MapKit draws the camera's centre, in the map view's own
    /// coordinates: the middle of its layout margins.
    private var focus: CGPoint {
        NavigationCameraControls.focus(in: map.bounds, margins: map.layoutMargins)
    }

    /// The focus, for tests and diagnostics.
    var focusOnMap: CGPoint { focus }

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
        if let scene = scene(of: window) {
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

    /// The scene the window belongs to: the host's `hostingScene` if it
    /// named one, else a `CPWindow`'s CarPlay scene through
    /// `templateApplicationScene`, else the window's `windowScene`.
    private func scene(of window: UIWindow) -> UIScene? {
        if let hostingScene { return hostingScene }
        if let car = window as? CPWindow { return car.templateApplicationScene }
        return window.windowScene
    }

    /// True while a destination pin is on the map.
    var showsDestination: Bool { destination != nil }

    /// Shows `region` at once and stops following, as a pan would. A test
    /// seam: the display link that moves the camera needs a window.
    func show(region: MKCoordinateRegion) {
        stopFollowing()
        map.setRegion(region, animated: false)
    }

    /// How many suspected-location dots are on the map now.
    var shownSuspectedLocations: Int { map.annotations.filter { $0 is SuspectedLocationAnnotation }.count }

    /// How many camera markers and cluster badges are on the map now.
    var shownCameraMarkers: (cameras: Int, clusters: Int) {
        (map.annotations.filter { cameraModels[ObjectIdentifier($0)] != nil }.count,
         map.annotations.filter { $0 is CameraClusterAnnotation }.count)
    }

    /// Which way each drawn camera's first wedge points on screen, in
    /// degrees clockwise from up, by camera ID: its compass direction turned
    /// by its marker view. Leaves out cameras with no direction or no view
    /// yet. For tests.
    var cameraWedgeScreenAngles: [Int64: Double] {
        var angles: [Int64: Double] = [:]
        for annotation in map.annotations {
            guard let camera = cameraModels[ObjectIdentifier(annotation)], let direction = camera.direction,
                  let view = map.view(for: annotation) else { continue }
            let turned = atan2(Double(view.transform.b), Double(view.transform.a)) * 180 / .pi
            angles[camera.id] = ((direction + turned).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        }
        return angles
    }

    /// Each drawn camera marker's opacity and scale, and which view draws
    /// it, by camera ID. For tests.
    var cameraMarkerAppearance: [Int64: (alpha: Double, scale: Double, view: ObjectIdentifier)] {
        var result: [Int64: (alpha: Double, scale: Double, view: ObjectIdentifier)] = [:]
        for (key, host) in cameraHosts {
            guard let camera = cameraModels[key], let marker = host.view.superview else { continue }
            result[camera.id] = (Double(host.view.alpha), Double(host.view.transform.a), ObjectIdentifier(marker))
        }
        return result
    }

    /// The MapKit view's frame in this controller's view.
    var mapViewFrame: CGRect { map.frame }

    /// The level the route line and its casing are drawn at.
    static let routeOverlayLevel = MKOverlayLevel.aboveRoads

    /// How many route polylines (casing, line and camera stretches) are on
    /// the map at each level.
    var routeOverlayCounts: (aboveLabels: Int, aboveRoads: Int) {
        (map.overlays(in: .aboveLabels).count, map.overlays(in: .aboveRoads).count)
    }

    /// The route level's overlays back to front, by title ("route-casing",
    /// nil for the line, `cameraStretchTitle`), with their point counts and
    /// identities. For tests.
    var routeOverlays: [(title: String?, points: Int, id: ObjectIdentifier)] {
        map.overlays(in: Self.routeOverlayLevel).compactMap { overlay in
            guard let polyline = overlay as? MKPolyline else { return nil }
            return (polyline.title, polyline.pointCount, ObjectIdentifier(polyline))
        }
    }

    /// The coordinates of each route-level polyline with `title` (nil for
    /// the line), back to front. For tests.
    func routeOverlayCoordinates(title: String?) -> [[CLLocationCoordinate2D]] {
        map.overlays(in: Self.routeOverlayLevel).compactMap { overlay in
            guard let polyline = overlay as? MKPolyline, polyline.title == title else { return nil }
            var points = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: polyline.pointCount)
            polyline.getCoordinates(&points, range: NSRange(location: 0, length: polyline.pointCount))
            return points
        }
    }

    /// The title of a camera-visible stretch's polyline.
    static let cameraStretchTitle = "camera-stretch"

    /// The stretches' warning orange: deep enough to read on the light map,
    /// brighter on the dark one, and apart from the teal line and the white
    /// casing either way.
    static let cameraStretchColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.62, blue: 0.04, alpha: 1)
            : UIColor(red: 0.90, green: 0.36, blue: 0.0, alpha: 1)
    }

    /// True while the display link exists and isn't paused: the view is in a
    /// window whose scene isn't in the background.
    var isDisplayLinkRunning: Bool { link.map { !$0.isPaused } ?? false }

    private func refreshPause() {
        guard let window = view.window else {
            link?.isPaused = true
            return
        }
        link?.isPaused = scene(of: window)?.activationState == .background
    }

    /// Stops the display link and releases the controller from it. The map
    /// stops moving for good; make a new controller to show it again.
    func stop() {
        endContinuousPan()
        cullTask?.cancel()
        cullTask = nil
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
            // On the focus, where the follow camera draws the car.
            followingPuck.centerXAnchor.constraint(equalTo: map.layoutMarginsGuide.centerXAnchor),
            followingPuck.centerYAnchor.constraint(equalTo: map.layoutMarginsGuide.centerYAnchor),
            followingPuck.widthAnchor.constraint(equalToConstant: 34),
            followingPuck.heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    // MARK: - Follow And Camera Controls

    /// Resumes following, blending from the current camera to the follow
    /// camera over 0.8 seconds. Waits for an active touch to end.
    func recenter() {
        guard !isFollowing else { return }
        endContinuousPan()
        pendingCamera = nil
        gestureBase = nil
        isFollowing = true
        followState.recenter()
        if framing == .overview {
            recenterStart = nil
            overviewTarget = nil
            refreshOverview()
        } else {
            recenterStart = (CACurrentMediaTime(), map.camera)
        }
        onFollowingChange?(true)
    }

    /// Moves the overview to frame what is left of the route and the car,
    /// when that frame has moved enough to matter. Only while the overview
    /// is following; the display link leaves the camera alone in overview.
    private func refreshOverview() {
        guard framing == .overview, followState.canDriveCamera else { return }
        var points = geometry
        if let pose = motion.sample(at: CACurrentMediaTime()) { points.append(pose.coordinate) }
        guard let target = NavigationCameraControls.overviewCamera(
            points: points, visibleSize: visibleSize, viewHeight: Double(map.bounds.height)),
            NavigationCameraControls.overviewNeedsMove(from: overviewTarget, to: target) else { return }
        overviewTarget = target
        map.setCamera(MKMapCamera(lookingAtCenter: target.center, fromDistance: target.distance, pitch: 0, heading: 0),
                      animated: true)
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

    /// Moves the map one step the way the arrow points. Leaves follow mode,
    /// like a drag.
    ///
    /// As Mapbox Navigation does on CarPlay: the step is the ground distance
    /// from the middle of the visible map to a point half its smaller side
    /// below, and the middle moves that far along the camera's heading plus
    /// 0, 90, 180 or 270 degrees. Every arrow covers the same ground in the
    /// direction it points, so three rights then three lefts come back.
    func pan(_ direction: NavigationPanDirection) {
        endContinuousPan()
        yieldCamera()
        move(direction, meters: arrowStepMeters(for: cameraBase), animated: true)
    }

    /// Moves the map steadily while a CarPlay arrow is held, one step's
    /// ground a second, until `endContinuousPan()`.
    func beginContinuousPan(_ directions: [NavigationPanDirection]) {
        endContinuousPan()
        guard !directions.isEmpty else { return }
        yieldCamera()
        continuousPan = Task { @MainActor [weak self] in
            let tick = 1.0 / 30
            while !Task.isCancelled {
                guard let self else { return }
                let meters = self.arrowStepMeters(for: self.cameraBase) * NavigationCameraControls.heldArrowStepsPerSecond * tick
                for direction in directions { self.move(direction, meters: meters, animated: false) }
                do { try await Task.sleep(for: .seconds(tick)) } catch { return }
            }
        }
    }

    func endContinuousPan() {
        continuousPan?.cancel()
        continuousPan = nil
    }

    // MARK: - Touch Gestures From The Car

    /// A drag on the car's screen. Stops following, and settles any camera
    /// animation where it was heading so the drag starts from what is shown.
    func beginDrag() {
        endContinuousPan()
        yieldCamera()
        if let pending = pendingCamera {
            setUserCamera(pending, animated: false)
        }
    }

    /// One drag update: `translation` is the movement since the last update
    /// (Organic Maps and Mapbox both apply it that way, and the values CarPlay
    /// sends are small and change sign). The map content moves with the
    /// finger, measured through the map's own projection so it stays under
    /// the finger when the map is tilted and turned.
    func drag(translation: CGPoint) {
        guard translation.x.isFinite, translation.y.isFinite, translation != .zero else { return }
        let middle = focus
        let from = map.convert(middle, toCoordinateFrom: map)
        let to = map.convert(CGPoint(x: middle.x - translation.x, y: middle.y - translation.y), toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(from), CLLocationCoordinate2DIsValid(to) else { return }
        let camera = map.camera
        let center = NavigationCameraControls.dragged(camera.centerCoordinate, from: from, to: to)
        setUserCamera(MKMapCamera(lookingAtCenter: center, fromDistance: camera.centerCoordinateDistance,
                                  pitch: camera.pitch, heading: camera.heading), animated: false)
    }

    /// The map stays where the finger left it. Neither Organic Maps nor
    /// Mapbox glides on after a CarPlay drag.
    func endDrag() {}

    /// A pinch, double tap or two-finger double tap. CarPlay reports the
    /// scale since the gesture began; the point between the fingers stays
    /// where it is on screen.
    func beginPinch() {
        endContinuousPan()
        yieldCamera()
        gestureBase = cameraBase
    }

    func pinch(scale: CGFloat, center: CGPoint) {
        guard let base = gestureBase, scale > 0, scale.isFinite else { return }
        let distance = NavigationCameraControls.clampedDistance(base.centerCoordinateDistance / Double(scale))
        let before = metersPerPoint(at: base)
        let after = before * distance / base.centerCoordinateDistance
        let mapCenter = focus
        let anchor = view.convert(center, to: map)
        let offset = CGVector(dx: anchor.x - mapCenter.x, dy: anchor.y - mapCenter.y)
        let shifted = NavigationCameraControls.moved(
            base.centerCoordinate,
            by: NavigationCameraControls.groundOffset(offset, heading: base.heading, metersPerPoint: before - after))
        setUserCamera(MKMapCamera(lookingAtCenter: shifted, fromDistance: distance, pitch: base.pitch, heading: base.heading),
                      animated: false)
    }

    func endGesture() {
        gestureBase = nil
        pitchStart = nil
    }

    /// Two fingers turning. CarPlay reports the rotation since the gesture
    /// began, clockwise positive; the map turns with the fingers.
    func beginRotation() {
        endContinuousPan()
        yieldCamera()
        gestureBase = cameraBase
    }

    func rotate(by radians: CGFloat) {
        guard let base = gestureBase, radians.isFinite else { return }
        let heading = NavigationCameraControls.rotatedHeading(base.heading, byRadians: Double(radians))
        setUserCamera(MKMapCamera(lookingAtCenter: base.centerCoordinate, fromDistance: base.centerCoordinateDistance,
                                  pitch: base.pitch, heading: heading), animated: false)
    }

    /// Two fingers sliding up or down. CarPlay reports only where the fingers
    /// are, so the tilt follows how far they have moved since the first
    /// report: up tilts towards the horizon, as in Maps.
    func beginPitch() {
        endContinuousPan()
        yieldCamera()
        gestureBase = cameraBase
        pitchStart = nil
    }

    func pitch(center: CGPoint) {
        guard let base = gestureBase else { return }
        let start = pitchStart ?? center
        pitchStart = start
        let pitch = NavigationCameraControls.pitched(base.pitch, fingersMovedUpBy: Double(start.y - center.y))
        setUserCamera(MKMapCamera(lookingAtCenter: base.centerCoordinate, fromDistance: base.centerCoordinateDistance,
                                  pitch: pitch, heading: base.heading), animated: false)
    }

    // MARK: - Camera Moves

    /// The camera the map is showing or animating to.
    var cameraTarget: MKMapCamera { cameraBase }

    /// The camera the map is showing right now.
    var shownCamera: MKMapCamera { map.camera }

    /// The region the map is showing right now.
    var shownRegion: MKCoordinateRegion { map.region }

    /// Where `coordinate` is drawn, in the MapKit view's own coordinates.
    func pointOnMap(of coordinate: CLLocationCoordinate2D) -> CGPoint {
        map.convert(coordinate, toPointTo: map)
    }

    /// What the driver can see of the map: the view less the covered edges.
    private var visibleSize: CGSize {
        view.bounds.inset(by: NavigationCameraControls.clean(obscuredInsets)).size
    }

    /// The camera the next move starts from: the one an animation is heading
    /// for, if one is running, so quick presses add up instead of starting
    /// from wherever the animation had got to.
    private var cameraBase: MKMapCamera { pendingCamera ?? map.camera }

    private func setUserCamera(_ camera: MKMapCamera, animated: Bool) {
        pendingCamera = animated ? camera : nil
        map.setCamera(camera, animated: animated)
    }

    private func move(_ direction: NavigationPanDirection, meters: Double, animated: Bool) {
        let base = cameraBase
        let center = NavigationCameraControls.moved(
            base.centerCoordinate, meters: meters,
            bearing: NavigationCameraControls.arrowBearing(direction, heading: base.heading))
        setUserCamera(MKMapCamera(lookingAtCenter: center, fromDistance: base.centerCoordinateDistance,
                                  pitch: base.pitch, heading: base.heading), animated: animated)
    }

    /// One arrow step's ground distance for `camera`: measured on the map as
    /// it is, from the middle to the point `arrowStepPoints` below it, then
    /// scaled to `camera`'s distance in case a zoom is still animating. The
    /// same camera always gives the same step.
    private func arrowStepMeters(for camera: MKMapCamera) -> Double {
        let middle = focus
        let below = CGPoint(x: middle.x, y: middle.y + NavigationCameraControls.arrowStepPoints(visibleSize: visibleSize))
        let a = map.convert(middle, toCoordinateFrom: map)
        let b = map.convert(below, toCoordinateFrom: map)
        let shown = map.camera.centerCoordinateDistance
        let fallback = metersPerPoint(at: camera) * Double(NavigationCameraControls.arrowStepPoints(visibleSize: visibleSize))
        guard CLLocationCoordinate2DIsValid(a), CLLocationCoordinate2DIsValid(b), shown > 0 else { return fallback }
        let measured = NavigationMotion.distance(a, b)
        guard measured.isFinite, measured > 0 else { return fallback }
        return measured * camera.centerCoordinateDistance / shown
    }

    /// Metres per point across the middle of the map for `camera`, from the
    /// camera's distance alone, so every step taken from the same camera
    /// covers the same ground whatever the map is doing mid-animation.
    private func metersPerPoint(at camera: MKMapCamera) -> Double {
        NavigationCameraControls.metersPerPoint(distance: camera.centerCoordinateDistance, viewHeight: Double(map.bounds.height))
    }

    private func zoomCamera(in zoomingIn: Bool) {
        endContinuousPan()
        yieldCamera()
        let old = cameraBase
        let distance = NavigationCameraControls.zoomedDistance(old.centerCoordinateDistance, zoomingIn: zoomingIn)
        let camera = MKMapCamera(lookingAtCenter: old.centerCoordinate, fromDistance: distance, pitch: old.pitch, heading: old.heading)
        setUserCamera(camera, animated: true)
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
            replaceCameras(with: snapshot.cameras)
            if configuration.camerasInView { scheduleCull(force: true) }
        }
        if configuration.camerasInView, snapshot.suspectedLocations != suspected {
            suspected = snapshot.suspectedLocations
            scheduleCull(force: true)
        }
        if snapshot.cameraMarks != cameraMarks {
            let previous = cameraMarks
            cameraMarks = snapshot.cameraMarks
            restyleCameras(from: previous)
        }
        if !configuration.camerasInView, let here = snapshot.userLocation?.coordinates.clLocationCoordinate2D,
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
            refreshStretchesForMarkers()
        }
        if !sameGeometry(geometry, snapshot.remainingGeometry) {
            geometry = snapshot.remainingGeometry
            map.removeOverlays(map.overlays)
            // Shaped so MapKit draws all of it (`RouteLineShape`).
            let drawn = RouteLineShape.drawable(geometry)
            if drawn.count > 1 {
                let casing = MKPolyline(coordinates: drawn, count: drawn.count)
                casing.title = "route-casing"
                // Above roads, below labels, so street names stay readable
                // over the line. Annotations draw above both levels.
                map.addOverlay(casing, level: Self.routeOverlayLevel)
                map.addOverlay(MKPolyline(coordinates: drawn, count: drawn.count), level: Self.routeOverlayLevel)
            }
            // Removed with the rest; back on top of the new line.
            stretchOverlays = []
            replaceStretchOverlays()
            // A new route in the overview (CarPlay's trip preview switching
            // route choices) is framed now, not at the next fix.
            refreshOverview()
        }
        if snapshot.cameraStretches != cameraStretches {
            cameraStretches = snapshot.cameraStretches
            replaceStretchOverlays()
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
        refreshOverview()
    }

    /// Keeps the annotation (and its marker view) of every camera that is
    /// in both sets unchanged, and only removes and adds the difference. The
    /// car's idle map is fed the camera store's whole set, which changes
    /// with every fetch; rebuilding every annotation and marker view each
    /// time is the kind of annotation churn that once starved the main
    /// actor. The next reconcile shows the new ones that are near.
    private func replaceCameras(with next: [SurveillanceCamera]) {
        cameras = next
        let change = NavigationCameraDiff.diff(shown: cameraAnnotationsByID.compactMapValues { cameraModels[ObjectIdentifier($0)] },
                                               next: next)
        let removed = change.removed.compactMap { cameraAnnotationsByID.removeValue(forKey: $0) }
        for annotation in removed {
            cameraModels[ObjectIdentifier(annotation)] = nil
            cameraHosts[ObjectIdentifier(annotation)] = nil
        }
        map.removeAnnotations(removed)
        for camera in change.added {
            let annotation = MKPointAnnotation()
            annotation.coordinate = camera.coordinate
            annotation.title = camera.displayName
            cameraModels[ObjectIdentifier(annotation)] = camera
            cameraAnnotationsByID[camera.id] = annotation
        }
        cameraAnnotations = Array(cameraAnnotationsByID.values)
        annotationCenter = nil
        if !removed.isEmpty { refreshStretchesForMarkers() }
    }

    /// Restyles the markers whose relevance changed, in place: the same
    /// annotation and view, a new opacity, scale and z priority. Runs when
    /// the route or the passed set changes, never per frame, and rebuilds no
    /// marker (annotation churn once starved the main actor).
    private func restyleCameras(from previous: RouteCameraMarks?) {
        for (key, host) in cameraHosts {
            guard let camera = cameraModels[key], let marker = host.view.superview as? MKAnnotationView else { continue }
            let next = CameraMarkerRelevance.of(camera.id, marks: cameraMarks)
            guard next != CameraMarkerRelevance.of(camera.id, marks: previous) else { continue }
            Self.style(marker, content: host.view, next)
        }
    }

    /// The route's cameras keep the full marker; others are smaller and
    /// dimmer, and passed ones fade. The scale goes on the drawing inside the
    /// marker view, whose own transform is the turn against the map's heading.
    private static func style(_ marker: MKAnnotationView, content: UIView, _ relevance: CameraMarkerRelevance) {
        content.alpha = relevance.alpha
        content.transform = CGAffineTransform(scaleX: relevance.scale, y: relevance.scale)
        marker.zPriority = MKAnnotationViewZPriority(rawValue: relevance.zPriority)
    }

    /// Puts the camera-visible stretches on top of the route line, at its
    /// level, replacing the ones there. Only the stretch overlays change;
    /// the line and casing stay. Runs when the route or the stretches change
    /// (a camera passed), never per frame. Drawn only with a route line.
    ///
    /// A stretch is drawn only while its camera's marker is on the map. The
    /// phone's driving screen draws markers within 5 km of the car, from the
    /// route planner's cameras, and the car's maps those in view (or
    /// cluster badges past 600), while the stretches come from every camera
    /// on the route; without this, panning along the route showed orange
    /// dashes with no camera near them.
    private func replaceStretchOverlays() {
        map.removeOverlays(stretchOverlays)
        stretchOverlays = []
        stretchCameraIDs = shownCameraIDs
        guard geometry.count > 1, let cameraStretches else { return }
        stretchOverlays = cameraStretches.lines(for: stretchCameraIDs).map { RouteLineShape.drawable($0) }.filter { $0.count > 1 }.map { line in
            let polyline = MKPolyline(coordinates: line, count: line.count)
            polyline.title = Self.cameraStretchTitle
            return polyline
        }
        map.addOverlays(stretchOverlays, level: Self.routeOverlayLevel)
    }

    /// The cameras with a marker on the map now.
    private var shownCameraIDs: Set<Int64> {
        Set(map.annotations.compactMap { cameraModels[ObjectIdentifier($0)]?.id })
    }

    /// Redraws the stretches when the markers on the map have changed which
    /// cameras they show. Called where markers are added or removed (the
    /// kilometre reconcile, a camera set change, the in-view cull), not per
    /// frame.
    private func refreshStretchesForMarkers() {
        guard cameraStretches != nil, shownCameraIDs != stretchCameraIDs else { return }
        replaceStretchOverlays()
    }

    // MARK: - Cameras In View

    /// Reconciles the markers for the visible region soon: after a short
    /// settle, and no sooner than a second after the last time. `force`
    /// reconciles even if the region hasn't moved (the camera set changed).
    /// The follow camera moves the region every frame, so this coalesces
    /// those into at most one reconcile a second, and skips it while the
    /// region stays inside the drawn margin.
    private func scheduleCull(force: Bool) {
        cullForced = cullForced || force
        guard cullTask == nil else { return }
        let wait = max(Self.cullSettle, Self.cullInterval - (CACurrentMediaTime() - lastCull))
        cullTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.cullTask = nil
            self.cull()
        }
    }

    private static let cullSettle: TimeInterval = 0.25
    private static let cullInterval: TimeInterval = 1

    private func cull() {
        let region = map.region
        let force = cullForced
        cullForced = false
        guard region.span.latitudeDelta > 0, force || CameraMapContent.needsRecull(from: culledRegion, to: region) else { return }
        culledRegion = region
        lastCull = CACurrentMediaTime()
        let content = CameraMapContent.content(cameras: cameras, region: region)

        let wanted = Set(content.cameras.map(\.id))
        let shown = map.annotations.compactMap { annotation -> (Int64, MKAnnotation)? in
            guard let camera = cameraModels[ObjectIdentifier(annotation)] else { return nil }
            return (camera.id, annotation)
        }
        let shownIDs = Set(shown.map(\.0))
        let leaving = shown.filter { !wanted.contains($0.0) }.map(\.1)
        map.removeAnnotations(leaving)
        for annotation in leaving { cameraHosts[ObjectIdentifier(annotation)] = nil }
        map.addAnnotations(content.cameras.compactMap { shownIDs.contains($0.id) ? nil : cameraAnnotationsByID[$0.id] })

        let nextClusters = Dictionary(content.clusters.map { (CameraClusterAnnotation.key(for: $0), $0) },
                                      uniquingKeysWith: { first, _ in first })
        let staleClusters = clusterAnnotations.filter { nextClusters[$0.key] == nil }
        map.removeAnnotations(Array(staleClusters.values))
        for key in staleClusters.keys { clusterAnnotations[key] = nil }
        let newClusters = nextClusters.filter { clusterAnnotations[$0.key] == nil }.map { key, cluster in
            (key, CameraClusterAnnotation(cluster))
        }
        for (key, annotation) in newClusters { clusterAnnotations[key] = annotation }
        map.addAnnotations(newClusters.map(\.1))

        // Suspected locations, when turned on: those in view, diffed by ID
        // like the clusters.
        let nextSuspected = Dictionary(CameraMapContent.suspected(suspected, region: region).map { ($0.id, $0) },
                                       uniquingKeysWith: { first, _ in first })
        let staleSuspected = suspectedAnnotations.filter { nextSuspected[$0.key] == nil }
        map.removeAnnotations(Array(staleSuspected.values))
        for key in staleSuspected.keys { suspectedAnnotations[key] = nil }
        let newSuspected = nextSuspected.filter { suspectedAnnotations[$0.key] == nil }.map { key, location in
            (key, SuspectedLocationAnnotation(location))
        }
        for (key, annotation) in newSuspected { suspectedAnnotations[key] = annotation }
        map.addAnnotations(newSuspected.map(\.1))

        refreshStretchesForMarkers()
        onVisibleRegionChange?(region)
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
            if followState.canDriveCamera, framing == .detailed {
                var center = pose.coordinate
                var followDistance = distance
                let targetHeading = orientation.followHeading(course: pose.heading)
                let targetPitch = orientation.followPitch
                var heading = targetHeading
                var pitch = targetPitch
                if let transition = recenterStart {
                    let t = min(1, max(0, (now - transition.time) / 0.8))
                    let eased = t * t * (3 - 2 * t)
                    let old = transition.camera
                    center = CLLocationCoordinate2D(latitude: old.centerCoordinate.latitude + (center.latitude - old.centerCoordinate.latitude) * eased,
                                                    longitude: old.centerCoordinate.longitude + (center.longitude - old.centerCoordinate.longitude) * eased)
                    followDistance = old.centerCoordinateDistance + (distance - old.centerCoordinateDistance) * eased
                    heading = NavigationMotion.heading(from: old.heading, to: targetHeading, fraction: eased)
                    pitch = old.pitch + (targetPitch - old.pitch) * eased
                    if t >= 1 { recenterStart = nil }
                }
                let camera = MKMapCamera(lookingAtCenter: center, fromDistance: followDistance, pitch: pitch, heading: heading)
                map.setCamera(camera, animated: false)
            }
            positionPuck(pose, on: map)
            if !lastMapHeading.isFinite || abs(map.camera.heading - lastMapHeading) > 0.2 {
                lastMapHeading = map.camera.heading
                for host in cameraHosts.values where host.view.window != nil {
                    if let marker = host.view.superview { Self.orient(marker, heading: map.camera.heading) }
                }
            }
        }
    }

    // MARK: - Touches

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        if configuration.camerasInView { scheduleCull(force: false) }
        // An interrupted animation also ends here; only forget the target
        // once the camera has reached it.
        if let pending = pendingCamera, NavigationCameraControls.sameCamera(mapView.camera, pending) {
            pendingCamera = nil
        }
    }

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
        if !followState.canDriveCamera || framing == .overview {
            lastMapHeading = .nan
            if let pose = motion.sample(at: CACurrentMediaTime()) {
                positionPuck(pose, on: mapView)
            }
        }
    }

    private func positionPuck(_ pose: NavigationMotion.Pose, on map: MKMapView) {
        if followState.canDriveCamera, framing == .detailed, recenterStart == nil {
            // Heading-up turns the map with the car, so the puck points up;
            // north-up keeps the map still and turns the puck.
            followingPuck.transform = CGAffineTransform(rotationAngle: (pose.heading - map.camera.heading) * .pi / 180)
        } else {
            let point = map.convert(pose.coordinate, toPointTo: map)
            followingPuck.transform = CGAffineTransform(
                translationX: point.x - focus.x, y: point.y - focus.y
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
        if annotation is SuspectedLocationAnnotation {
            // The phone map's dot. Display only, below the cameras.
            let view = MKAnnotationView(annotation: annotation, reuseIdentifier: "suspected-location")
            view.addSubview(SuspectedLocationDot())
            view.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
            view.zPriority = .min
            return view
        }
        if let cluster = annotation as? CameraClusterAnnotation {
            // Display only: CarPlay delivers no touches to the map.
            let view = MKAnnotationView(annotation: annotation, reuseIdentifier: "camera-cluster")
            let badge = CameraClusterBadge(count: cluster.count)
            view.frame = badge.frame
            view.addSubview(badge)
            return view
        }
        if let camera = cameraModels[ObjectIdentifier(annotation)] {
            let view = MKAnnotationView(annotation: annotation, reuseIdentifier: "camera-warning")
            let host = UIHostingController(rootView: CameraMarkerView(camera: camera))
            cameraHosts[ObjectIdentifier(annotation)] = host
            host.view.backgroundColor = .clear; host.view.frame = CGRect(x: 0, y: 0, width: 88, height: 88)
            view.frame = host.view.frame; view.addSubview(host.view)
            // Turned now: the display link turns markers only when the
            // heading changes, so on a steady heading a new marker would
            // otherwise be drawn as if the map were north-up.
            Self.orient(view, heading: mapView.camera.heading)
            Self.style(view, content: host.view, CameraMarkerRelevance.of(camera.id, marks: cameraMarks))
            return view
        }
        let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "destination")
        view.markerTintColor = UIColor(NavigationPalette.accent)
        return view
    }

    /// Turns a camera marker against the map's `heading`. Its wedges are
    /// drawn at compass bearings, so this makes them point the right way on
    /// a turned map.
    private static func orient(_ marker: UIView, heading: Double) {
        marker.transform = CGAffineTransform(rotationAngle: -heading * .pi / 180)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let polyline = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolylineRenderer(polyline: polyline)
        if polyline.title == Self.cameraStretchTitle {
            // The line's width, so it covers the teal; the casing shows
            // round it. Resolved now: renderers don't follow trait changes.
            renderer.strokeColor = Self.cameraStretchColor.resolvedColor(with: mapView.traitCollection)
            renderer.lineWidth = 7
            renderer.lineCap = .round; renderer.lineJoin = .round
            return renderer
        }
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

/// A cluster badge's annotation, keyed by its cell and count so an unchanged
/// cluster keeps its annotation across reconciles.
private final class CameraClusterAnnotation: MKPointAnnotation {
    let count: Int

    init(_ cluster: CameraMapContent.Cluster) {
        count = cluster.count
        super.init()
        coordinate = cluster.coordinate
        title = "\(cluster.count) cameras"
    }

    static func key(for cluster: CameraMapContent.Cluster) -> String { "\(cluster.id)-\(cluster.count)" }
}

/// A suspected location's annotation, keyed by its ticket.
private final class SuspectedLocationAnnotation: MKPointAnnotation {
    init(_ location: SuspectedLocation) {
        super.init()
        coordinate = location.coordinate
        title = "Suspected ALPR"
    }
}

/// The phone map's suspected-location dot in UIKit: a 10 point yellow
/// circle with a faint dark edge.
private final class SuspectedLocationDot: UIView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        backgroundColor = .systemYellow
        layer.cornerRadius = 5
        layer.borderColor = UIColor.black.withAlphaComponent(0.35).cgColor
        layer.borderWidth = 1
        isUserInteractionEnabled = false
        accessibilityLabel = "Suspected ALPR"
    }

    required init?(coder: NSCoder) { nil }
}

/// The phone map's cluster badge in UIKit: the count in a red circle.
private final class CameraClusterBadge: UIView {
    init(count: Int) {
        let text = count >= 1000 ? String(format: "%.1fk", Double(count) / 1000) : "\(count)"
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .caption1).withBoldTrait()
        label.textColor = .white
        label.textAlignment = .center
        let side = max(30, label.intrinsicContentSize.width + 14)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        backgroundColor = UIColor.systemRed.withAlphaComponent(0.88)
        layer.cornerRadius = side / 2
        layer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
        layer.borderWidth = 1.5
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.frame = bounds
        addSubview(label)
        isUserInteractionEnabled = false
        accessibilityLabel = "\(count) cameras"
    }

    required init?(coder: NSCoder) { nil }
}

private extension UIFont {
    func withBoldTrait() -> UIFont {
        fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? self
    }
}

/// Which camera annotations a new camera set needs removed and added,
/// keyed by camera ID. A camera whose data changed counts as both.
enum NavigationCameraDiff {
    static func diff(shown: [Int64: SurveillanceCamera], next: [SurveillanceCamera])
        -> (removed: Set<Int64>, added: [SurveillanceCamera]) {
        var wanted: [Int64: SurveillanceCamera] = [:]
        var order: [Int64] = []
        for camera in next where wanted[camera.id] == nil {
            wanted[camera.id] = camera
            order.append(camera.id)
        }
        let removed = Set(shown.compactMap { id, camera in wanted[id] == camera ? nil : id })
        let added = order.compactMap { id -> SurveillanceCamera? in
            guard let camera = wanted[id], shown[id] != camera else { return nil }
            return camera
        }
        return (removed, added)
    }
}
