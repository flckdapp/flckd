import XCTest
@testable import YoureFlocked

/// The car's arrival alert carries the phone's arrival card in short form.
/// Names are invented.
@MainActor
final class CarPlayArrivalSummaryTests: XCTestCase {

    // MARK: - Arrival

    private func summary(cameras: Int, reroutes: Int, minutes: Double = 24, meters: Double = 29_300)
        -> NavigationSessionController.TripSummary {
        .init(duration: minutes * 60, distanceMeters: meters, camerasEncountered: cameras,
              alprCount: cameras, speedCount: 0, otherCount: 0, rerouteCount: reroutes)
    }

    func testArrivalNamesTheDestinationAndCarriesThePhonesNumbersLongestFirst() {
        let content = CarPlayGuidanceSession.arrivalContent(destinationName: " Test Place ",
                                                            summary: summary(cameras: 3, reroutes: 2), useMetric: false)
        XCTAssertEqual(content.titles, ["Arrived at Test Place", "Arrived"])
        XCTAssertEqual(content.subtitles, [
            "3 cameras could see you · 2 reroutes · 24 min · 18 mi",
            "3 cameras could see you · 2 reroutes · 24 min",
            "3 cameras could see you · 2 reroutes",
            "3 cameras could see you",
        ])
        XCTAssertEqual(content.action, "Done")
        XCTAssertEqual(content.duration, 0, "stays until Done, as before")
    }

    func testArrivalUsesThePhoneCardsWordsAndLeavesOutNoReroutes() {
        let none = CarPlayGuidanceSession.arrivalSubtitles(summary(cameras: 0, reroutes: 0, minutes: 72, meters: 1_500),
                                                           useMetric: true)
        XCTAssertEqual(none, ["No cameras could see you · 1h 12m · 1.5 km", "No cameras could see you · 1h 12m",
                              "No cameras could see you"])
        let one = CarPlayGuidanceSession.arrivalSubtitles(summary(cameras: 1, reroutes: 1), useMetric: false)
        XCTAssertEqual(one.dropFirst().first, "1 camera could see you · 1 reroute · 24 min")
        XCTAssertEqual(one.last, "1 camera could see you")
        for variants in [none, one] {
            XCTAssertEqual(variants, variants.sorted { $0.count > $1.count }, "longest first")
        }
    }

    func testArrivalWithoutANameOrSummary() {
        let content = CarPlayGuidanceSession.arrivalContent(destinationName: "  ")
        XCTAssertEqual(content.titles, ["You have arrived", "Arrived"])
        XCTAssertEqual(content.subtitles, [])
    }
}
