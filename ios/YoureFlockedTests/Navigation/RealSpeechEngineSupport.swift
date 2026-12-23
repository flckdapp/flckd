#if DEBUG
import UIKit
import XCTest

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
#endif
