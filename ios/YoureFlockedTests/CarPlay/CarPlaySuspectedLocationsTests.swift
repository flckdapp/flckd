import MapKit
import os
import XCTest
@testable import YoureFlocked

private func location(_ id: Int, north: Double) -> SuspectedLocation {
    SuspectedLocation(ticketNo: "T\(id)", latitude: north / 111_320, longitude: 0, workDoneFor: nil, address: nil)
}

/// Suspected locations on the car's maps: only while the setting is on, and
/// nothing is loaded before that.
@MainActor
final class CarPlaySuspectedLocationsTests: XCTestCase {

    private final class Setting {
        var on = false
    }

    func testNothingIsLoadedWhileTheSettingIsOff() async {
        let setting = Setting()
        let loads = OSAllocatedUnfairLock(initialState: 0)
        let layer = CarPlaySuspectedLocations(isEnabled: { setting.on }, load: {
            loads.withLock { $0 += 1 }
            return [location(1, north: 0)]
        })
        layer.activate()
        await layer.waitForLoad()
        XCTAssertEqual(loads.withLock { $0 }, 0, "the file is never asked for while off")
        XCTAssertTrue(layer.visible.isEmpty)

        setting.on = true
        layer.refresh()
        await layer.waitForLoad()
        XCTAssertEqual(layer.visible.map(\.id), ["T1"])

        setting.on = false
        layer.refresh()
        XCTAssertTrue(layer.visible.isEmpty, "off hides them at once")
        setting.on = true
        layer.refresh()
        await layer.waitForLoad()
        XCTAssertEqual(loads.withLock { $0 }, 1, "loaded once")
        XCTAssertEqual(layer.visible.count, 1)
    }

    func testAFailedLoadIsTriedAgainOnTheNextActivation() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let layer = CarPlaySuspectedLocations(isEnabled: { true }, load: {
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt == 1 { throw URLError(.notConnectedToInternet) }
            return [location(1, north: 0)]
        })
        layer.activate()
        await layer.waitForLoad()
        XCTAssertTrue(layer.visible.isEmpty)
        layer.activate()
        await layer.waitForLoad()
        XCTAssertEqual(layer.visible.count, 1)
    }

    /// The car map draws the dots in view, and only a map that culls to its
    /// region (CarPlay's) draws them at all.
    func testTheCarMapDrawsTheDotsInView() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = NavigationMapController(configuration: .init(showsCompass: false, observesTouches: false, camerasInView: true))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 425, height: 255)
        window.rootViewController = controller
        window.isHidden = false
        defer { controller.stop(); window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()
        controller.show(region: MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                                                   span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        var snapshot = NavigationSnapshot.idle(location: nil)
        snapshot.suspectedLocations = [location(1, north: 100), location(2, north: 200), location(3, north: 50_000)]
        controller.update(snapshot)
        for _ in 0..<40 where controller.shownSuspectedLocations < 2 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(controller.shownSuspectedLocations, 2, "the one far out of view isn't drawn")

        snapshot.suspectedLocations = []
        controller.update(snapshot)
        for _ in 0..<40 where controller.shownSuspectedLocations > 0 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(controller.shownSuspectedLocations, 0, "turned off, they go")

        let phone = NavigationMapController()
        defer { phone.stop() }
        var withDots = NavigationSnapshot.idle(location: nil)
        withDots.suspectedLocations = [location(1, north: 100)]
        phone.update(withDots)
        XCTAssertEqual(phone.shownSuspectedLocations, 0)
    }
}
