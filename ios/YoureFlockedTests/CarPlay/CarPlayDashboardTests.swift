import Foundation
import XCTest
@testable import YoureFlocked

/// The Dashboard's shortcut buttons and the hand-off of a press to the main
/// CarPlay scene. Destinations are synthetic, at null island.
@MainActor
final class CarPlayDashboardTests: XCTestCase {

    private func recent(_ name: String, subtitle: String = "") -> RecentDestination {
        RecentDestination(name: name, subtitle: subtitle, latitude: 0.001, longitude: 0.002, // geo-ok: synthetic, null island
                          lastUsed: Date(timeIntervalSinceReferenceDate: 0))
    }

    // MARK: - Buttons

    func testWithNoRecentsOnlyTheDestinationListIsOffered() {
        XCTAssertEqual(CarPlayDashboardShortcut.available(recents: []), [.destinations])
    }

    func testTheMostRecentDestinationIsTheSecondButtonAndThereAreNeverMoreThanTwo() {
        let first = recent("First"), second = recent("Second")
        XCTAssertEqual(CarPlayDashboardShortcut.available(recents: [first, second]), [.destinations, .recent(first)])
    }

    func testEveryButtonHasATitleASubtitleAndAnImage() {
        let card = CarPlayDashboardCard(shortcuts: [], cameras: .nearby(count: 2, nearest: .alpr), recentDistance: nil)
        let shortcuts: [CarPlayDashboardShortcut] = [.destinations, .recent(recent("Place")), .recent(recent("Place", subtitle: "Town"))]
        for shortcut in shortcuts {
            XCTAssertFalse(shortcut.titleVariants.isEmpty)
            XCTAssertTrue(shortcut.titleVariants.allSatisfy { !$0.isEmpty })
            XCTAssertFalse(card.subtitleVariants(for: shortcut).isEmpty)
            XCTAssertNotNil(UIImage(systemName: shortcut.symbolName), shortcut.symbolName)
            XCTAssertNotNil(CarPlayManeuverImages.dashboardButton(shortcut.symbolName, marker: nil, scale: 2))
            XCTAssertNotNil(CarPlayManeuverImages.dashboardButton(shortcut.symbolName, marker: .alpr, scale: 2))
        }
        XCTAssertEqual(CarPlayDashboardShortcut.recent(recent("Place")).titleVariants, ["Place"])
    }

    func testTheButtonImageFitsTheDashboardLimitAndHasLightAndDark() throws {
        let image = try XCTUnwrap(CarPlayManeuverImages.dashboardButton("magnifyingglass", marker: .camera, scale: 3))
        XCTAssertLessThanOrEqual(image.size.width, 30)
        XCTAssertLessThanOrEqual(image.size.height, 30)
        let asset = try XCTUnwrap(image.imageAsset)
        let light = asset.image(with: UITraitCollection(userInterfaceStyle: .light))
        let dark = asset.image(with: UITraitCollection(userInterfaceStyle: .dark))
        XCTAssertFalse(light.pngData() == dark.pngData(), "the teal is darker on a light card")
    }

    // MARK: - Hand-off

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
    }

    func testAPressWaitsUntilTheMainSceneTakesIt() {
        let clock = Clock()
        let requests = CarPlayShortcutRequests(now: { clock.now })
        var performed: [CarPlayDashboardShortcut] = []

        requests.request(.destinations)
        requests.deliver()
        XCTAssertTrue(performed.isEmpty, "no main scene yet")

        requests.perform = { performed.append($0) }
        requests.deliver()
        XCTAssertEqual(performed, [.destinations])

        requests.deliver()
        XCTAssertEqual(performed, [.destinations], "a press runs once")
    }

    func testANewerPressReplacesAnOlderOne() {
        let requests = CarPlayShortcutRequests()
        let place = recent("Place")
        requests.request(.destinations)
        requests.request(.recent(place))
        XCTAssertEqual(requests.take(), .recent(place))
        XCTAssertNil(requests.take())
    }

    func testAPressNeverTakenLapses() {
        let clock = Clock()
        let requests = CarPlayShortcutRequests(now: { clock.now })
        requests.request(.destinations)
        clock.now += CarPlayShortcutRequests.lifetime + 1
        XCTAssertNil(requests.take())

        requests.request(.destinations)
        clock.now += CarPlayShortcutRequests.lifetime
        XCTAssertEqual(requests.take(), .destinations)
    }

    func testACancelledPressIsForgotten() {
        let requests = CarPlayShortcutRequests()
        requests.request(.destinations)
        requests.cancel()
        XCTAssertNil(requests.take())
    }

    func testOnlyTheAppsOwnURLCounts() throws {
        XCTAssertTrue(CarPlayShortcutRequests.isShortcutURL(try XCTUnwrap(URL(string: "io.vws.app.flckd://carplay"))))
        XCTAssertTrue(CarPlayShortcutRequests.isShortcutURL(try XCTUnwrap(URL(string: "IO.VWS.APP.FLCKD://CarPlay"))))
        XCTAssertFalse(CarPlayShortcutRequests.isShortcutURL(try XCTUnwrap(URL(string: "io.vws.app.flckd://other"))))
        XCTAssertFalse(CarPlayShortcutRequests.isShortcutURL(try XCTUnwrap(URL(string: "https://carplay"))))
    }

    /// The main screen acts on a shortcut only while browsing; otherwise it
    /// already shows the trip in hand.
    func testShortcutsActOnlyWhileBrowsing() {
        XCTAssertTrue(CarPlayTripFlow.acceptsShortcut(in: .browsing))
        for phase in [CarPlayTripPhase.planning, .previewing, .starting, .navigating] {
            XCTAssertFalse(CarPlayTripFlow.acceptsShortcut(in: phase))
        }
    }
}
