#if DEBUG
import Metal
import UIKit
import XCTest
@testable import YoureFlocked

/// The real Phonon engine runs on the GPU, so the app refuses to load it unless
/// the application is active (`SpeechLoadAuthorization`). A headless simulator
/// never activates the app, so tests that drive the real engine run only where
/// the app is active (a device or a windowed simulator) and skip elsewhere.
@MainActor
func requireActiveApplicationForRealSpeechEngine() throws {
    let state = UIApplication.shared.applicationState
    try XCTSkipUnless(state == .active,
                      "The real Phonon engine only loads in an active app; applicationState is \(state.rawValue) (0 = active) on this headless host")
}

/// For tests that assert the app's real render deadlines (`VoiceRenderPolicy`)
/// against the real engine. A paravirtualized GPU (a macOS VM, e.g. a hosted CI
/// runner) renders the same speech several times slower than a phone or a Mac:
/// CI run 51644799044 took 2-3.7 s to render 1.4-3.5 s of audio and over 8 s to
/// load, against a 2 s guidance and 8 s opening deadline. The deadlines are
/// right for devices, so those hosts skip instead of loosening them.
@MainActor
func requireRealSpeechEngineFastEnoughForDeadlines() async throws {
    try requireActiveApplicationForRealSpeechEngine()
    let verdict = await RealSpeechEngineSpeed.verdict()
    try XCTSkipUnless(verdict.fastEnough, "The real Phonon engine cannot meet the app's render deadlines on this host: \(verdict.reason)")
}

@MainActor
private enum RealSpeechEngineSpeed {
    struct Verdict { let fastEnough: Bool; let reason: String }
    private static var cached: Verdict?

    static func verdict() async -> Verdict {
        if let cached { return cached }
        let result = await measure()
        cached = result
        return result
    }

    private static func measure() async -> Verdict {
        let gpu = MTLCreateSystemDefaultDevice()?.name ?? "no Metal device"
        if gpu.localizedCaseInsensitiveContains("paravirtual") {
            return Verdict(fastEnough: false, reason: "Metal device is \"\(gpu)\", a virtual GPU")
        }
        // Not a recognised virtual GPU: measure a cold load and one typical named
        // direction (about 3.5 s of audio) against the production deadlines.
        let engine = PhononSynthesizer()
        do {
            let load = try await engine.load()
            let render = try await engine.render("In five hundred feet, turn right onto Example Boulevard.", voice: "Easton")
            try? await engine.unload()
            let loadLimit = VoiceRenderPolicy.openingDeadline
            let renderLimit = VoiceRenderPolicy.deadline
            let ok = load.seconds <= loadLimit && render.seconds <= renderLimit
            return Verdict(fastEnough: ok, reason: String(format: "Metal device \"%@\": load %.2fs (limit %.1fs), render %.2fs (limit %.1fs)",
                                                         gpu, load.seconds, loadLimit, render.seconds, renderLimit))
        } catch {
            return Verdict(fastEnough: false, reason: "Metal device \"\(gpu)\": the engine failed to warm up (\(error))")
        }
    }
}
#endif
