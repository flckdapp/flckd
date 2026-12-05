import CoreLocation
import XCTest
@testable import YoureFlocked

final class CarPlayCameraAlertTextTests: XCTestCase {

    private func camera(_ tags: [String: String]) -> SurveillanceCamera {
        SurveillanceCamera(osmID: 1, latitude: 0, longitude: 0, tags: tags)
    }

    func testTitleNamesTheCameraAndWhereItIs() {
        let flock = camera(["surveillance:type": "ALPR", "manufacturer": "Flock Safety"])
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .ahead), ["Flock camera ahead", "Flock camera"])
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .right).first, "Flock camera on the right")
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .left).first, "Flock camera on the left")
        XCTAssertEqual(CarPlayCameraAlertText.titleVariants(camera: flock, direction: .nearby).first, "Flock camera nearby")
        XCTAssertEqual(CarPlayCameraAlertText.kind(of: camera(["surveillance:type": "ALPR"])), "Plate reader")
        XCTAssertEqual(CarPlayCameraAlertText.kind(of: camera(["surveillance:type": "camera"])), "Camera")
    }

    func testSubtitleIsTheDistanceRoundedLikeTheTurnCardPlusOthersNearby() {
        XCTAssertEqual(CarPlayCameraAlertText.subtitleVariants(distance: 137, nearbyCount: 0, units: .imperial), ["450 ft away"])
        XCTAssertEqual(CarPlayCameraAlertText.subtitleVariants(distance: 137, nearbyCount: 2, units: .imperial),
                       ["450 ft away \u{00B7} 2 more nearby", "450 ft away"])
        XCTAssertEqual(CarPlayCameraAlertText.distance(180, units: .metric), "200 m")
        XCTAssertEqual(CarPlayCameraAlertText.distance(482, units: .imperial), "0.3 mi")
    }

    /// Apple's guideline 2: state the condition, never ask the driver to
    /// use the phone or open Settings.
    func testNothingTheCarShowsTellsTheDriverToUseThePhone() {
        let flock = camera(["surveillance:type": "ALPR", "manufacturer": "Flock Safety"])
        var strings = CarPlayCameraAlertText.locationOffTitles + CarPlayCameraAlertText.locationOffSubtitles + [CarPlayCameraAlertText.dismiss]
        for direction in RelativeDirection.allCases {
            strings += CarPlayCameraAlertText.titleVariants(camera: flock, direction: direction)
        }
        strings += CarPlayCameraAlertText.subtitleVariants(distance: 100, nearbyCount: 3, units: .imperial)
        for text in strings {
            for banned in ["iPhone", "phone", "Settings", "open", "Open", "tap", "Tap"] {
                XCTAssertFalse(text.contains(banned), "\(text) contains \(banned)")
            }
        }
    }

    func testLocationIsOffOnlyWhenDeniedOrRestricted() {
        XCTAssertTrue(CarPlayCameraAlertText.locationIsOff(.denied))
        XCTAssertTrue(CarPlayCameraAlertText.locationIsOff(.restricted))
        XCTAssertFalse(CarPlayCameraAlertText.locationIsOff(.notDetermined))
        XCTAssertFalse(CarPlayCameraAlertText.locationIsOff(.authorizedWhenInUse))
        XCTAssertFalse(CarPlayCameraAlertText.locationIsOff(.authorizedAlways))
    }
}

final class CarPlayCameraAlertPolicyTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_000)

    func testAFirstCameraIsPresented() {
        var policy = CarPlayCameraAlertPolicy()
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .none, now: start), .present)
    }

    func testANewCameraReplacesTheWarningOnScreenAndAnArrival() {
        var policy = CarPlayCameraAlertPolicy()
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .none, now: start), .present)
        XCTAssertEqual(policy.decide(cameraID: 2, alertsEnabled: true, visible: .camera(1), now: start + 2), .replace)
        XCTAssertEqual(policy.decide(cameraID: 3, alertsEnabled: true, visible: .other, now: start + 3), .replace)
    }

    func testTheSameCameraIsNeverStackedOrRepeatedWithinAMinute() {
        var policy = CarPlayCameraAlertPolicy()
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .none, now: start), .present)
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .camera(1), now: start + 1), .none)
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .none, now: start + 59), .none)
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .none, now: start + 61), .present)
    }

    func testEnableAlertsOffSilencesItWithoutUsingTheCooldown() {
        var policy = CarPlayCameraAlertPolicy()
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: false, visible: .none, now: start), .none)
        XCTAssertEqual(policy.decide(cameraID: 1, alertsEnabled: true, visible: .none, now: start + 1), .present)
    }
}
