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
/// the window's safe area and the area clear of the template's map buttons
/// (`CPWindow.mapButtonSafeAreaLayoutGuide`). An empty, hidden view is pinned
/// to that guide so a change to it lays this view out again, and the insets
/// are recomputed on every layout pass.
///
/// Call `stop()` when the scene disconnects: the map's display link retains
/// the map controller.
@MainActor
final class CarPlayMapViewController: UIViewController {

    let map = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false))
    private let feed: CarPlayMapFeed
    private let guideTracker = UIView()
    private var guideConstraints: [NSLayoutConstraint] = []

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
        let unobscured = guideConstraints.isEmpty ? nil : guideTracker.frame
        map.obscuredInsets = CarPlayMapControls.obscuredInsets(
            bounds: view.bounds, safeArea: view.safeAreaInsets, unobscured: unobscured)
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
