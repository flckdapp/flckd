import XCTest
@testable import YoureFlocked

final class RoutePlanOptionsTests: XCTestCase {
    private func emptyDefaults() throws -> (UserDefaults, () -> Void) {
        let suite = "RoutePlanOptionsTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    func testEmptyDefaultsPlanAtTheSliderDefaultLikeThePreview() throws {
        let (defaults, cleanup) = try emptyDefaults()
        defer { cleanup() }
        XCTAssertEqual(RoutePlanOptions.defaultAvoidanceLevel, .balanced, "the slider's user-facing default")
        XCTAssertEqual(RoutePlanOptions.fromDefaults(defaults).avoidanceLevel, RoutePlanOptions.defaultAvoidanceLevel)
        XCTAssertEqual(RoutePlanOptions.fromDefaults(defaults).avoidanceLevel, RoutePlanOptions.storedAvoidanceLevel(defaults))
    }

    func testStoredLowIsHonouredAndDistinctFromAbsent() throws {
        let (defaults, cleanup) = try emptyDefaults()
        defer { cleanup() }
        defaults.set(AvoidanceLevel.low.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        XCTAssertEqual(RoutePlanOptions.fromDefaults(defaults).avoidanceLevel, .low)
        defaults.set(AvoidanceLevel.max.rawValue, forKey: RoutePlanOptions.avoidanceLevelKey)
        XCTAssertEqual(RoutePlanOptions.fromDefaults(defaults).avoidanceLevel, .max)
    }

    func testOtherOptionsMatchThePlannerDefaults() throws {
        let (defaults, cleanup) = try emptyDefaults()
        defer { cleanup() }
        let options = RoutePlanOptions.fromDefaults(defaults)
        XCTAssertFalse(options.useFOV)
        XCTAssertEqual(options.costing, "auto")
        XCTAssertFalse(options.useMetric)
    }
}
