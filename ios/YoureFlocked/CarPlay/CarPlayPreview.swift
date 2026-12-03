#if DEBUG
import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// Debug only. With the launch argument `-carPlayPreview`, the phone's window
/// shows the CarPlay map at each of Apple's CarPlay Simulator presets instead
/// of the app, so its layout can be checked in the iOS Simulator, which can't
/// show a CarPlay screen.
///
/// Each preview is the real `CarPlayMapViewController` at the preset's size in
/// points, scaled down to fit. What CarPlay would supply is simulated: the
/// dock as safe area, and grey blocks where the dock and the map-button column
/// would cover the map. There is no `CPWindow`, so the button column is the
/// fallback width. The position is Apple's own demo location, standing still.
///
/// After four seconds the map controls run on a three-second timer (zoom in,
/// left twice, right twice, up twice, down twice, a pinch, a turn, recenter),
/// each logged as `carplay.preview`.
enum CarPlayPreview {

    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-carPlayPreview") }

    struct Preset {
        let name: String
        let size: CGSize
        /// CarPlay's dock: leading in landscape, bottom in portrait.
        let dock: UIEdgeInsets
    }

    static let dockWidth: CGFloat = 48

    static let presets = [
        Preset(name: "Minimum 748x456@2x", size: CGSize(width: 374, height: 228), dock: UIEdgeInsets(top: 0, left: dockWidth, bottom: 0, right: 0)),
        Preset(name: "Standard 800x480@2x", size: CGSize(width: 400, height: 240), dock: UIEdgeInsets(top: 0, left: dockWidth, bottom: 0, right: 0)),
        Preset(name: "Widescreen 1920x720@3x", size: CGSize(width: 640, height: 240), dock: UIEdgeInsets(top: 0, left: dockWidth, bottom: 0, right: 0)),
        Preset(name: "Portrait 900x1200@3x", size: CGSize(width: 300, height: 400), dock: UIEdgeInsets(top: 0, left: 0, bottom: dockWidth, right: 0)),
    ]

    /// Apple's demo location for Simulator and previews (allowed by the
    /// pre-commit hook for that reason), heading north-east.
    static let location = CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 37.33182, longitude: -122.03118),
        altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1,
        course: 45, courseAccuracy: 5, speed: 0, speedAccuracy: 1, timestamp: Date()
    )
}

/// The previews, stacked and scaled to fit the phone's screen.
struct CarPlayPreviewView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CarPlayPreviewController { CarPlayPreviewController() }
    func updateUIViewController(_ controller: CarPlayPreviewController, context: Context) {}
}

final class CarPlayPreviewController: UIViewController {

    private var frames: [(container: UIView, map: CarPlayMapViewController, preset: CarPlayPreview.Preset)] = []
    private var script: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        for preset in CarPlayPreview.presets {
            let container = UIView(frame: CGRect(origin: .zero, size: preset.size))
            container.clipsToBounds = true
            let feed = CarPlayMapFeed(
                session: AppServices.shared.navigationController,
                location: { CarPlayPreview.location },
                cameras: { [] }, voiceEnabled: { true })
            let map = CarPlayMapViewController(feed: feed)
            map.additionalSafeAreaInsets = preset.dock
            addChild(map)
            map.view.frame = container.bounds
            container.addSubview(map.view)
            map.didMove(toParent: self)
            // Where CarPlay would draw: the dock and the map-button column.
            let dock = UIView(frame: container.bounds.inset(by: UIEdgeInsets(
                top: preset.dock.bottom > 0 ? preset.size.height - preset.dock.bottom : 0, left: 0,
                bottom: 0, right: preset.dock.left > 0 ? preset.size.width - preset.dock.left : 0)))
            dock.backgroundColor = UIColor.gray.withAlphaComponent(0.7)
            container.addSubview(dock)
            let column = UIView(frame: CGRect(x: preset.size.width - CarPlayMapInsets.fallbackColumnWidth + 8,
                                              y: preset.size.height - preset.dock.bottom - 4 * 44 - 8,
                                              width: CarPlayMapInsets.fallbackColumnWidth - 16, height: 4 * 44))
            column.backgroundColor = UIColor.gray.withAlphaComponent(0.7)
            column.layer.cornerRadius = 8
            container.addSubview(column)
            view.addSubview(container)
            frames.append((container, map, preset))
        }
        script = Task { @MainActor [weak self] in
            let steps: [(String, @MainActor (NavigationMapController) -> Void)] = [
                ("zoomIn", { $0.zoomIn() }), ("left", { $0.pan(.left) }), ("left", { $0.pan(.left) }),
                ("right", { $0.pan(.right) }), ("right", { $0.pan(.right) }), ("up", { $0.pan(.up) }),
                ("up", { $0.pan(.up) }), ("down", { $0.pan(.down) }), ("down", { $0.pan(.down) }),
                ("pinchOut", { map in
                    map.beginPinch(); map.pinch(scale: 0.5, center: CGPoint(x: 120, y: 60)); map.endGesture()
                }),
                ("rotate", { map in map.beginRotation(); map.rotate(by: 0.5); map.endGesture() }),
                ("recenter", { $0.recenter() }),
            ]
            do {
                try await Task.sleep(for: .seconds(4))
                for (name, step) in steps {
                    guard let self else { return }
                    CarPlayLaunchLog.event("carplay.preview", "step=\(name)")
                    for entry in self.frames { step(entry.map.map) }
                    try await Task.sleep(for: .seconds(3))
                    if let map = self.frames.dropFirst().first?.map.map {
                        let target = map.cameraTarget, shown = map.shownCamera
                        CarPlayLaunchLog.event("carplay.preview", "after=\(name) target=\(Self.describe(target)) shown=\(Self.describe(shown))")
                    }
                }
                CarPlayLaunchLog.event("carplay.preview", "step=finished")
            } catch {
                return
            }
        }
    }

    /// Offsets from the demo location in metres, so the log names no place.
    private static func describe(_ camera: MKMapCamera) -> String {
        let origin = CarPlayPreview.location.coordinate
        let north = (camera.centerCoordinate.latitude - origin.latitude) * 111_320
        let east = (camera.centerCoordinate.longitude - origin.longitude) * 111_320 * cos(origin.latitude * .pi / 180)
        return String(format: "n%.1f e%.1f d%.0f p%.1f h%.1f", north, east, camera.centerCoordinateDistance, camera.pitch, camera.heading)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let area = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 4, dy: 4)
        let gap: CGFloat = 6
        let widthScales = frames.map { min(1, area.width / $0.preset.size.width) }
        let natural = zip(frames, widthScales).reduce(0) { $0 + $1.0.preset.size.height * $1.1 } + gap * CGFloat(frames.count - 1)
        let fit = min(1, area.height / natural)
        var y = area.minY
        for (entry, widthScale) in zip(frames, widthScales) {
            let scale = widthScale * fit
            entry.container.transform = .identity
            entry.container.bounds = CGRect(origin: .zero, size: entry.preset.size)
            entry.container.transform = CGAffineTransform(scaleX: scale, y: scale)
            entry.container.center = CGPoint(x: area.minX + entry.preset.size.width * scale / 2,
                                             y: y + entry.preset.size.height * scale / 2)
            y += entry.preset.size.height * scale + gap
        }
    }
}
#endif
