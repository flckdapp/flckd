import CarPlay
import XCTest
@testable import YoureFlocked

/// The options panel the car shows from the trip estimates' ellipsis during
/// guidance (iOS 27): its rows, ticks and the panel built from them.
@MainActor
final class CarPlayGuidanceOptionsTests: XCTestCase {

    // MARK: - Options Panel

    func testOptionsOfferTheFourLevelsTheVoiceModesAndEndWithTheCurrentOnesTicked() {
        let sections = CarPlayGuidanceOptions.sections(level: .high, voice: .init(mode: .camerasOnly, enabled: true))
        XCTAssertEqual(sections.map(\.title), ["Camera Avoidance", "Voice", nil])
        XCTAssertEqual(sections[0].rows.map(\.action), AvoidanceLevel.allCases.map { .avoidance($0) })
        XCTAssertEqual(sections[0].rows.map(\.text), ["Low", "Balanced", "High", "Max"])
        XCTAssertEqual(sections[0].rows.filter(\.checked).map(\.action), [.avoidance(.high)])
        XCTAssertEqual(sections[1].rows.map(\.action), [.voice(.all), .voice(.camerasOnly), .voice(.muted)])
        XCTAssertEqual(sections[1].rows.map(\.text), ["All Prompts", "Camera Warnings Only", "Muted"])
        XCTAssertEqual(sections[1].rows.filter(\.checked).map(\.action), [.voice(.camerasOnly)])
        XCTAssertEqual(sections[2].rows.map(\.action), [.end])
        XCTAssertEqual(sections[2].rows.map(\.text), ["End Route"])
        XCTAssertTrue(sections.flatMap(\.rows).allSatisfy(\.enabled))
        XCTAssertLessThanOrEqual(sections.flatMap(\.rows).count, 12, "Apple's guide: up to 12 items in a map panel")
    }

    /// As the voice button: silence and disabled with the master switch off.
    func testVoiceRowsAreDisabledAndUntickedWithVoiceOff() {
        let sections = CarPlayGuidanceOptions.sections(level: .balanced, voice: .init(mode: .all, enabled: false))
        XCTAssertEqual(sections[1].title, "Voice Is Off")
        XCTAssertTrue(sections[1].rows.allSatisfy { !$0.enabled && !$0.checked })
        XCTAssertTrue(sections[0].rows.allSatisfy(\.enabled))
        XCTAssertTrue(sections[2].rows.allSatisfy(\.enabled))
    }

    func testOnlyALevelOrEndClosesThePanel() {
        XCTAssertTrue(CarPlayGuidanceOptions.closesPanel(.avoidance(.low)))
        XCTAssertTrue(CarPlayGuidanceOptions.closesPanel(.end))
        XCTAssertFalse(CarPlayGuidanceOptions.closesPanel(.voice(.muted)))
    }

    func testThePanelCarriesTheRowsAndFollowsChanges() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("map panels are iOS 27") }
        let options = CarPlayGuidanceOptionsPanel(mapTemplate: CPMapTemplate()) { _ in }
        let panel = options.makePanel(CarPlayGuidanceOptions.sections(level: .balanced, voice: .init(mode: .all, enabled: true)))
        XCTAssertEqual(panel.title, "Options")
        XCTAssertNil(panel.buttonConfiguration)
        XCTAssertEqual(panel.sections.map(\.title), ["Camera Avoidance", "Voice", nil])
        XCTAssertEqual(panel.sections.flatMap(\.items).compactMap { $0.userInfo as? String }, [
            "avoidance.0", "avoidance.1", "avoidance.2", "avoidance.3",
            "voice.all", "voice.camerasOnly", "voice.muted", "end",
        ])
        XCTAssertTrue(panel.sections.flatMap(\.items).allSatisfy(\.isEnabled))

        options.update(CarPlayGuidanceOptions.sections(level: .balanced, voice: .init(mode: .all, enabled: false)))
        XCTAssertEqual(panel.sections[1].title, "Voice Is Off", "the same panel, its sections replaced")
        XCTAssertFalse(panel.sections[1].items.contains(where: \.isEnabled))
    }
}
