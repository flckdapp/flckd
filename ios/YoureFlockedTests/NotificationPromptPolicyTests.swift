import CoreLocation
import XCTest
@testable import YoureFlocked

/// When the map asks for notifications with no tap.
final class NotificationPromptPolicyTests: XCTestCase {

    private func asks(_ location: CLAuthorizationStatus, inFront: Bool = true) -> Bool {
        NotificationPromptPolicy.mapAsks(location: location, appInFront: inFront)
    }

    func testGrantedUsersAreAskedAsBefore() {
        XCTAssertTrue(asks(.authorizedAlways))
        XCTAssertTrue(asks(.authorizedWhenInUse))
    }

    /// The first-run screen skips the question when location is refused.
    /// The map must not ask it a moment later.
    func testNoQuestionWhileLocationIsRefusedOrRestricted() {
        XCTAssertFalse(asks(.denied))
        XCTAssertFalse(asks(.restricted))
    }

    /// With location not asked, the location prompt comes first; the map
    /// asks once it is granted.
    func testNoQuestionBeforeLocationIsAnswered() {
        XCTAssertFalse(asks(.notDetermined))
    }

    /// Location turned on in Settings: the permission changes while the
    /// app is behind Settings, and the prompt must not come up there.
    func testNoQuestionWhileTheAppIsBehindSettings() {
        XCTAssertFalse(asks(.authorizedWhenInUse, inFront: false))
        XCTAssertFalse(asks(.authorizedAlways, inFront: false))
    }

    /// Refused, turned on in Settings, back in the app: asked on the way
    /// back in, not before.
    func testTurningLocationOnInSettingsAsksOnTheWayBack() {
        let steps: [(CLAuthorizationStatus, Bool)] = [
            (.denied, true), (.denied, false), (.authorizedWhenInUse, false), (.authorizedWhenInUse, true),
        ]
        XCTAssertEqual(steps.map { asks($0.0, inFront: $0.1) }, [false, false, false, true])
    }
}
