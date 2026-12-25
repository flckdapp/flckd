import CoreLocation

/// When the app asks for notifications without a tap on a button that says
/// so.
///
/// A notification carries a camera alert, and there are no alerts without
/// location. So the map asks only while location is allowed: at once for
/// someone who granted it, and for someone who refused it, when they turn
/// it on in Settings and come back. Only with the app in front: the
/// permission changes while the app is behind Settings, and asked then, the
/// prompt comes up over Settings. The first-run screen follows the same
/// rule about location (`OnboardingLocationStage.asksNotificationsNext`),
/// and Settings has a button that asks whatever the location answer.
enum NotificationPromptPolicy {
    static func mapAsks(location: CLAuthorizationStatus, appInFront: Bool) -> Bool {
        appInFront && (location == .authorizedAlways || location == .authorizedWhenInUse)
    }
}
