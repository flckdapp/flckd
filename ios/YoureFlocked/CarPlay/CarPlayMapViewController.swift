import CarPlay
import UIKit

/// The root view controller of the CarPlay window: the driving map and
/// nothing else.
///
/// Apple lets a navigation app's CarPlay window draw only the map, so this
/// hosts a `NavigationMapController` with no compass and no touch observer,
/// and draws no banner, label or control of its own. Buttons, the turn card
/// and alerts belong to `CPMapTemplate`.
///
/// It keeps the car in the middle of the part of the screen nothing covers:
/// inside the window's safe area and clear of the map buttons' column
/// (`CarPlayMapInsets`). An empty, hidden view is pinned to
/// `CPWindow.mapButtonSafeAreaLayoutGuide` so the column can be measured, and
/// the insets are recomputed on every layout pass.
///
/// Call `stop()` when the scene disconnects: the map's display link retains
/// the map controller.
@MainActor
final class CarPlayMapViewController: UIViewController {

    let map = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false, camerasInView: true))
    private let feed: CarPlayMapFeed
    private let guideTracker = UIView()
    private var guideConstraints: [NSLayoutConstraint] = []
    private var insets = CarPlayMapInsets()

    init(feed: CarPlayMapFeed) {
        self.feed = feed
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = CarPlayMapRootView()
        root.onWindowChange = { [weak self] in self?.windowDidChange() }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(map)
        map.view.frame = view.bounds
        map.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(map.view)
        map.didMove(toParent: self)

        guideTracker.isHidden = true
        guideTracker.isUserInteractionEnabled = false
        guideTracker.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(guideTracker)

        map.onVisibleRegionChange = { [weak self] region in self?.feed.visibleRegionChanged(region) }
        feed.start { [weak self] snapshot in self?.map.update(snapshot) }
    }

    /// Follows the car's light or dark setting rather than the phone's.
    func apply(contentStyle: UIUserInterfaceStyle) {
        overrideUserInterfaceStyle = CarPlayMapControls.interfaceStyle(for: contentStyle)
    }

    /// Stops the feed and the map's display link. The controller can't be
    /// shown again after this.
    func stop() {
        feed.stop()
        map.stop()
        NSLayoutConstraint.deactivate(guideConstraints)
        guideConstraints = []
    }

    // MARK: - Insets

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateObscuredInsets()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateObscuredInsets()
    }

    private func windowDidChange() {
        NSLayoutConstraint.deactivate(guideConstraints)
        guideConstraints = []
        if let window = view.window as? CPWindow {
            let guide = window.mapButtonSafeAreaLayoutGuide
            guideConstraints = [
                guideTracker.topAnchor.constraint(equalTo: guide.topAnchor),
                guideTracker.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
                guideTracker.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
                guideTracker.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            ]
            NSLayoutConstraint.activate(guideConstraints)
        }
        view.setNeedsLayout()
    }

    private func updateObscuredInsets() {
        let guide = guideConstraints.isEmpty ? nil : guideTracker.frame
        map.obscuredInsets = insets.insets(
            bounds: view.bounds, safeArea: view.safeAreaInsets, buttonGuide: guide,
            rightToLeft: view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
        #if DEBUG
        let windowGuide = (view.window as? CPWindow)?.mapButtonSafeAreaLayoutGuide.layoutFrame
        CarPlayLaunchLog.carPlayLayout(
            "bounds=\(view.bounds) viewSafe=\(view.safeAreaInsets) windowSafe=\(view.window?.safeAreaInsets ?? .zero) "
            + "window=\(view.window?.bounds ?? .zero) guide=\(windowGuide.map { "\($0)" } ?? "nil") tracker=\(guideTracker.frame) "
            + "column=\(insets.columnWidth.map { "\($0)" } ?? "fallback") "
            + "obscured=\(map.obscuredInsets) focus=\(map.focusOnMap) direction=\(view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? "rtl" : "ltr")")
        #endif
    }
}

/// Reports window changes, so the guide tracker can be pinned to the
/// `CPWindow`'s layout guide once the view is in it.
private final class CarPlayMapRootView: UIView {
    var onWindowChange: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
}
