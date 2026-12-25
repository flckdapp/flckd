import XCTest
@testable import YoureFlocked

/// The routing chime: when it plays, who can silence it, and that a reroute
/// result doesn't cut it.
@MainActor
final class RoutingCueTests: XCTestCase {

    // MARK: - Gate

    func testPlanningCuesEachTimeButNotTwiceInAMoment() {
        var gate = RoutingCueGate()
        XCTAssertTrue(gate.planningStarted(at: 100))
        XCTAssertFalse(gate.planningStarted(at: 101), "a replan straight after another")
        XCTAssertTrue(gate.planningStarted(at: 100 + RoutingCueGate.planningSpacing))
    }

    /// Ferrostar retries a failed reroute every few seconds: one chime per
    /// reroute until a route is found, or again if it drags on.
    func testRerouteRetriesDontRepeatTheCue() {
        var gate = RoutingCueGate()
        XCTAssertTrue(gate.rerouteStarted(at: 0))
        XCTAssertFalse(gate.rerouteStarted(at: 5), "retry after the 5 s throttle")
        XCTAssertFalse(gate.rerouteStarted(at: 10))
        XCTAssertTrue(gate.rerouteStarted(at: RoutingCueGate.rerouteRepeat), "still rerouting after half a minute")
        gate.routeFound()
        XCTAssertTrue(gate.rerouteStarted(at: RoutingCueGate.rerouteRepeat + 1), "a new reroute after a route was found")
    }

    func testPlanningAndReroutingAreGatedSeparately() {
        var gate = RoutingCueGate()
        XCTAssertTrue(gate.rerouteStarted(at: 0))
        XCTAssertTrue(gate.planningStarted(at: 0.5))
    }

    // MARK: - Settings

    func testTheChimeFollowsTheMasterSwitchAndTheTripMuteButNotCamerasOnly() {
        let on = VoiceSettings()
        XCTAssertTrue(on.allows(.routingCue, context: VoicePlaybackContext()), "planning, not navigating")
        XCTAssertTrue(on.allows(.routingCue, context: VoicePlaybackContext(navigating: true, voiceMode: .all)))
        XCTAssertTrue(on.allows(.routingCue, context: VoicePlaybackContext(navigating: true, voiceMode: .camerasOnly)),
                      "a tone, not speech")
        XCTAssertFalse(on.allows(.rerouting, context: VoicePlaybackContext(navigating: true, voiceMode: .camerasOnly)),
                       "the spoken reroute result stays silent in camera-only mode")
        XCTAssertFalse(on.allows(.routingCue, context: VoicePlaybackContext(navigating: true, voiceMode: .muted)))

        var masterOff = VoiceSettings()
        masterOff.master = false
        XCTAssertFalse(masterOff.allows(.routingCue, context: VoicePlaybackContext()))

        var noRerouting = VoiceSettings()
        noRerouting.rerouting = false
        XCTAssertFalse(noRerouting.allows(.routingCue, context: VoicePlaybackContext(navigating: true, voiceMode: .all)),
                       "Rerouting announcements off silences the reroute chime")
        XCTAssertTrue(noRerouting.allows(.routingCue, context: VoicePlaybackContext()),
                      "but not the chime when planning starts")
    }

    // MARK: - Sound

    func testTheSoundIsShortWithinItsPeakAndStartsAndEndsSilent() {
        let samples = RoutingCueSound.samples()
        XCTAssertEqual(Double(samples.count) / RoutingCueSound.sampleRate, RoutingCueSound.duration, accuracy: 0.001)
        XCTAssertLessThan(RoutingCueSound.duration, 0.5)
        XCTAssertEqual(samples.map(abs).max() ?? 0, RoutingCueSound.peak, accuracy: 0.001)
        XCTAssertLessThan(abs(samples.first ?? 1), 0.01)
        XCTAssertLessThan(abs(samples.last ?? 1), 0.01)
    }

    // MARK: - Player

    private func withVoiceOn(_ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let keys = [VoiceSettings.masterKey, VoiceSettings.reroutingKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        keys.forEach { defaults.set(true, forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        try await body()
    }

    /// An accepted reroute cancels the guidance that was waiting for the old
    /// route. The chime that announced the reroute must survive that.
    func testCancellingGuidanceKeepsTheChime() async throws {
        try await withVoiceOn {
            let player = VoicePromptPlayer()
            defer { player.stopAll() }
            var played: [VoicePromptKind] = []
            player.debugPlayback = { utterance, _ in played.append(utterance.kind) }
            let cue = RoutingCue(player: player)
            cue.rerouteStarted()
            player.cancel(.guidance)
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while played.isEmpty, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(played, [.routingCue])
        }
    }

    func testAMutedTripPlaysNoChime() async throws {
        try await withVoiceOn {
            let player = VoicePromptPlayer()
            defer { player.stopAll() }
            player.updateContext(VoicePlaybackContext(navigating: true, voiceMode: .muted))
            var played = 0
            player.debugPlayback = { _, _ in played += 1 }
            RoutingCue(player: player).rerouteStarted()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(played, 0)
        }
    }
}
