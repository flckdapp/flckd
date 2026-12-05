import Foundation

/// The short chime that says "working out a route": when planning starts
/// while the car's screen shows it, and when guidance starts to reroute, on
/// either screen.
///
/// A tone rather than words. No recorded clip says "Finding a route", and the
/// recordings are generated at development time, so the recorded voices
/// can't say it; the live voices could, but then the cue would be words for
/// some voices and Apple's system voice for others, and the app keeps one
/// voice per trip. A tone is the same for every voice and language, needs no
/// render, and plays in the 0.4 seconds a driver glances away.
///
/// It goes through `VoicePromptPlayer` like any prompt: the app's voice
/// prompt audio session, ducking other audio, routed to the car, silent in
/// tests. `VoiceSettings` gates it as `.routingCue`.
@MainActor
final class RoutingCue {

    static let shared = RoutingCue(player: .shared)

    private let player: VoicePromptPlayer
    private let now: () -> TimeInterval
    private var gate = RoutingCueGate()

    init(player: VoicePromptPlayer, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.player = player
        self.now = now
    }

    /// Planning started.
    func planningStarted() {
        if gate.planningStarted(at: now()) { play() }
    }

    /// Guidance started rerouting.
    func rerouteStarted() {
        if gate.rerouteStarted(at: now()) { play() }
    }

    /// A reroute produced a route, so the next one is news again.
    func routeFound() {
        gate.routeFound()
    }

    /// A new trip: forget earlier cues.
    func reset() {
        gate = RoutingCueGate()
    }

    private func play() {
        player.enqueue(VoiceUtterance(clips: [], priority: .guidance, kind: .routingCue, createdAt: now(),
                                      renderedPCM: RoutingCueSound.samples()))
    }
}

/// When the cue plays. Planning is something the driver asked for, so it
/// cues each time, but not twice within `planningSpacing` (a replan that
/// immediately follows another). Rerouting is something that happens to the
/// driver: Ferrostar retries a failed reroute every few seconds, so one cue
/// per episode, until a route is found, or again after `rerouteRepeat` if
/// rerouting drags on.
struct RoutingCueGate: Equatable {
    static let planningSpacing: TimeInterval = 2
    static let rerouteRepeat: TimeInterval = 30

    private var lastPlanning: TimeInterval?
    private var lastReroute: TimeInterval?
    private var rerouteCued = false

    mutating func planningStarted(at now: TimeInterval) -> Bool {
        if let lastPlanning, now - lastPlanning < Self.planningSpacing { return false }
        lastPlanning = now
        return true
    }

    mutating func rerouteStarted(at now: TimeInterval) -> Bool {
        if rerouteCued, let lastReroute, now - lastReroute < Self.rerouteRepeat { return false }
        rerouteCued = true
        lastReroute = now
        return true
    }

    mutating func routeFound() {
        rerouteCued = false
    }
}

/// The cue's audio, synthesised here, so there is no file and no licence to
/// track: two soft rising notes (a fifth apart, E5 then B5), each with a
/// short attack and an exponential decay, about 0.4 seconds in all, peaking
/// near the level of the recorded prompts.
enum RoutingCueSound {
    static let sampleRate = 44_100.0
    static let peak: Float = 0.45
    /// Start, frequency and length of each note, in seconds and hertz.
    static let notes: [(start: Double, frequency: Double, length: Double)] = [
        (0, 659.25, 0.16),
        (0.13, 987.77, 0.27),
    ]
    static var duration: Double { notes.map { $0.start + $0.length }.max() ?? 0 }

    static func samples(sampleRate: Double = sampleRate) -> [Float] {
        let count = Int((duration * sampleRate).rounded(.up))
        var out = [Float](repeating: 0, count: count)
        let attack = 0.008
        for note in notes {
            let first = Int(note.start * sampleRate)
            let frames = Int(note.length * sampleRate)
            for i in 0..<frames where first + i < count {
                let t = Double(i) / sampleRate
                let rise = min(1, t / attack)
                let fall = exp(-5 * t / note.length)
                // The last 10 ms fade to silence, so the note never clicks off.
                let tail = min(1, (note.length - t) / 0.01)
                let tone = sin(2 * .pi * note.frequency * t) + 0.25 * sin(4 * .pi * note.frequency * t)
                out[first + i] += Float(tone / 1.25 * rise * fall * max(0, tail))
            }
        }
        let loudest = out.map(abs).max() ?? 0
        guard loudest > 0 else { return out }
        let scale = peak / loudest
        return out.map { $0 * scale }
    }
}
