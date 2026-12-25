# Architecture

How this repository is put together, where the data comes from, and why the
main decisions were made the way they were.

- What the app sends over the network: [PRIVACY.md](PRIVACY.md)
- Instructions for AI coding agents: [AGENTS.md](AGENTS.md)

---

## What it is

**You're Flocked** warns you when you're near ALPR (automated licence plate
reader) cameras and other surveillance devices. Camera locations come from
OpenStreetMap. The app does four things:

- warns you when you enter a camera's detection zone
- shows surveillance cameras on a live map
- plans routes that pass fewer cameras, on the device
- gives turn-by-turn directions along that route, and replans around cameras
  if you leave it

iOS ships first (SwiftUI, MapKit, CoreLocation, SwiftData, iOS 26+, Swift 6).
Android is planned but not started.

iOS 26 runs on the iPhone 11 and SE (2nd generation) and later, so the
smallest supported phone has 3 GB of memory. The App Store can't filter by
memory or model, so the app installs on all of them. Nothing is gated by
memory: the live Phonon voice uses about 95 MB while speaking, so every
supported phone gets it.

### Names and identifiers

| | |
|---|---|
| Product name | **You're Flocked** |
| Icon label | **FLCKD** |
| Domain | flckd.app |
| App bundle ID | `io.vws.app.flckd` |
| Widget bundle ID | `io.vws.app.flckd.widgets` |
| User-Agent | `FLCKD/1.0 (iOS; +https://flckd.app)` |

Use **You're Flocked** in UI copy, permission strings, and anything a user
reads. Use **FLCKD** only where space is tight. Swift types use
`YoureFlocked` because identifiers can't contain an apostrophe.

---

## Repository layout

```
ios/          the iOS app
server/       tile build and distribution service for on-device routing
docs/         design notes
.github/      workflows: iOS checks, TestFlight releases, the server's builder image
android/      empty, planned
```

[`server/`](server/README.md) isn't part of the app. It builds the road data
the app downloads so it can plan routes without sending your location
anywhere. See [docs/on-device-routing.md](docs/on-device-routing.md).

### The app

```
ios/
  project.yml                       XcodeGen project definition, the source of truth
  Shared/
    SurveillanceActivityAttributes.swift   shared with the widget target
    LiveActivityContent.swift              composes the camera and turn halves of its payload
    ManeuverType.swift                     Valhalla maneuver codes, names and turn icons
    DistanceUnits.swift                    imperial default, shared preference key and formatter units
  YoureFlocked/
    YoureFlockedApp.swift           entry point
    ContentView.swift               tab navigation
    CarPlay/
      CarPlaySceneDelegate.swift      the CarPlay scene: the map in the car's window, CPMapTemplate and its map buttons
      CarPlayMapViewController.swift  the car window's root: the driving map, its insets, the car's light or dark
      CarPlayMapFeed.swift            map snapshots from the shared session, or the latest fix, by observation
      CarPlaySuspectedLocations.swift the suspected-location layer for the car's maps, only while turned on
      CarPlayMapControls.swift        pure button, pan, content-style and inset rules
      CarPlayTripFlow.swift           destination, trip preview and Go on the car, following TripPlanner
      CarPlayDestinations.swift       the Destination list: search, nearby categories, recents
      CarPlayGuidanceOptions.swift    the options panel during guidance (iOS 27): avoidance, voice, End Route
      CarPlayTripText.swift           pure car wording, trip phases, bar and list-limit rules
      CarPlayDashboardSceneDelegate.swift  the Dashboard scene: its map card and shortcut buttons
      CarPlayDashboardShortcuts.swift the shortcut buttons, and handing a press to the main CarPlay scene
      CarPlayLaunchLog.swift          debug only: launch and scene order, for checking how CarPlay starts the app
    Models/
      SurveillanceCamera.swift      core model, parses OSM tags
      CachedCamera.swift            SwiftData model for the offline cache
      OverpassResponse.swift        Overpass JSON types
      SuspectedLocation.swift       unconfirmed locations from permit data
      DistanceSettingScale.swift    pure slider steps for distance settings, per unit system
    Views/
      CameraMapView.swift           the main map
      CameraDetailView.swift        camera info sheet
      RouteView.swift               route planner screen, drawn from TripPlanner
      OfflineRoutingView.swift      tile server and region pack settings
      SettingsView.swift            settings, with Voice and Camera Data sub-pages
      ProximityBannerView.swift     the in-app proximity warning
      OfflineUpdateBanner.swift     "update available" / "updated" notice
      SplashView.swift                launch screen
      Onboarding/
        OnboardingView.swift          the first-run screen's four pages
        OnboardingStyle.swift         its colours, page frame and controls
      RoutingDebugOverlay.swift       debug only: the routing latency HUD
      Navigation/
        NavigationView.swift          the driving screen: map, turn card, controls, arrival card
        NavigationBannerView.swift    the turn card
        NavigationStatusChips.swift   rerouting, rerouted and reroute-failed notices
        TripSummaryView.swift         the arrival card
        NavigationFormat.swift        distance, duration and arrival-time text
        NavigationSnapshot.swift      what the driving screen draws, built from the session outside any view
        NavigationMapController.swift UIKit driving map: retained MapKit map, display-linked puck and follow camera
        RouteLineShape.swift          the route line's points as handed to MapKit, without the bends MapKit mis-draws
        NavigationMotionMap.swift     the controller in SwiftUI, for the phone's driving screen
        DrivingMapCameras.swift       the driving screen's cameras: every loaded camera plus the route's, loaded for the view
    ViewModels/
      MapViewModel.swift            map state, filtering, proximity coordination
      CameraStore.swift             central data store
      OnboardingModel.swift         the first-run screen's page and its three permission prompts
    Services/
      AppServices.swift             the app's services, built once per process and shared by every scene
      ProximityMonitor.swift        runs proximity detection on every location fix, with or without a view
      TripPlanner.swift             destination search, recents and route planning, with or without a view
      RouteChoices.swift            which candidate routes are distinct and worth offering side by side
      PlaceCategory.swift           nearby searches (gas, food, coffee, parking, chargers) as MapKit requests
      OverpassService.swift         fallback camera lookups by grid cell, with retry
      DeFlockCDNService.swift       bulk ALPR tiles from DeFlock's CDN
      LocationManager.swift         location handling and distance checks
      Onboarding.swift              pure first-run rules: whether to show it, and the location page's stage
      ProximityAlertEngine.swift    proximity warnings: hysteresis, cooldown, trip tally
      NotificationManager.swift     local notifications
      NotificationPromptPolicy.swift  when the map asks for notifications with no tap
      ValhallaRoutingService.swift  request building, avoidance, scoring
      LocalValhallaEngine.swift     the embedded Valhalla engine
      TilePackService.swift         manifest, pack and speed-camera file download, RegionStore
      OfflineDataUpdater.swift      daily update check for packs and the camera file
      USStateBounds.swift           rough region boxes for preflight UX
      SuspectedLocationService.swift  optional CSV download
      LiveActivityManager.swift     Live Activity on the lock screen: camera warning and next turn
      Navigation/
        NavigationSessionController.swift   one FerrostarCore per trip; state, voice, reroutes, summary
        FlckdRouteProvider.swift            Ferrostar's route provider, over the on-device planner
        NavigationLocationAdapter.swift     feeds Ferrostar from the app's one LocationManager
        FlckdNavigationWidgetProvider.swift Ferrostar's widget hook, onto the shared Live Activity
        ManeuverSymbol.swift                OSRM type and modifier to the app's ManeuverType
        NoNetworkRequestLoader.swift        the request loader Ferrostar is given; always throws
        VoicePrompt.swift                  utterance model, priority queue and sample-frame join timeline
        VoicePromptPlayer.swift            serial AVAudioEngine playback and on-device speech fallback
        VoicePCM.swift                     silence trimming, fixed gaps and click-free fades
        GuidancePromptSelector.swift       pure maneuver, distance and lane clip selection
        GuidancePromptSchedule.swift       pure per-step continue, countdown and speed-scaled final triggers
        NavigationMotion.swift             pure path interpolation, fix intervals and speed-smoothed camera distance
        NavigationFollowState.swift        pure gesture/camera ownership and explicit recenter state
        NavigationCameraControls.swift     pure arrow, drag, zoom and gesture steps, and the focus under host insets
        NavigationMapOrientation.swift     heading-up 3D or north-up 2D while following, and where the choice is saved
        DebugDriveSimulation.swift          debug only: uniform path samples, simulated speed and clock
        CameraExposure.swift                shared route distance geometry and speech-only observability predicate
        RouteCameraProgress.swift          the active route's cameras by the route-count rule: ahead, passed, the stretches they see
        CameraPromptSelector.swift         pure camera type, clip and preference gating
        RouteSignals.swift                 optional on-device trace_attributes and signal-to-turn mapping
        PromptText.swift                   the sentence each clip says, numbers spelled out
        PhononSynthesizer.swift            actor-owned live speech, foreground load and fixed voice gains
        PhononSpeechService.swift          render-ahead window, bounded cache and background breaker
        SpeechAheadPlanner.swift           finite scheduled prompts for three steps
        NavigationVoice.swift              four-voice selection and legacy migration; no cross-voice fallback
        VoiceRenderPolicy.swift            deadline, duration limits and cache eviction
        VoiceResampler.swift               mono PCM sample-rate conversion
        PhononSentences.swift              sentence splitter, character gate and debug fixture examples
        PhononLoudness.swift               mono BS.1770 calibration on VoicePCM
        SpokenText.swift                   the word check every sentence passes before the engine sees it
        SpokenRoadName.swift               pure turn-card name to speakable words, or nothing
      RoutePlanMetrics.swift        debug only: one timed record per plan
      RoutingMetricsStore.swift     debug only: session stats and JSON export
      RerouteProbe.swift            debug only: repeated planning while driving
    Views/PhononEvaluationView.swift debug only: Phonon/recorded listening and short/long bench
    Resources/
      Info.plist, entitlements, assets   Info.plist holds the scene manifest (phone and CarPlay)
      VoicePrompts/{male,female}/     generic recorded prompts; one folder reference preserves both voices
      PromptText.json                 every clip's sentence, for live speech
      Licences/                       full licence texts for the bundled libraries and the Phonon model, including the Rust crates in Ferrostar and Phonon
  YoureFlockedWidgets/              widget and Live Activity target
  YoureFlockedUITests/              gitignored; contains real coordinates
  fastlane/                         release lanes; see docs/releasing.md
```

The `.xcodeproj` is generated and isn't in git. Edit `project.yml`, then run
`xcodegen generate`.

`scripts/voice-prompts/` holds the generic phrase script and development-only
ElevenLabs generation and normalization tools. Raw output stays in gitignored
`ai-docs/`; only the finished audio ships. See its README to regenerate it.
`scripts/voice-model/fetch_phonon.py` prepares the bundled offline speech model.
Run it before building locally or in CI; the build fails if the verified model
folder is absent. No speech assets are fetched by the app.

### Pattern

```
Views (SwiftUI) -> ViewModels (@Observable) -> Services -> data (SwiftData + APIs)
```

- **Views** are UI only: no business logic, no network calls.
- **ViewModels** hold UI state and coordinate.
- **Services** are infrastructure: network, location, notifications, the
  routing engine.
- **Models** are plain structs, `Codable`, `Hashable`, `Identifiable`.

---

## Where the data comes from

### Cameras: OpenStreetMap, via DeFlock, the tile server and Overpass

Speed and red-light cameras come from a national file the tile server
publishes next to the region packs (`/v1/cameras/<sha256>.json`, listed as
`speed_cameras` in the manifest). The builder extracts it from the same OSM
extract as the roads, refreshes it on its own schedule (daily by default),
and reads both tagging schemes: `highway=speed_camera` nodes and
`type=enforcement` relations with `enforcement=maxspeed`, `average_speed`
or `traffic_signals`, placed on their `device` member. `OfflineRoutingView`
downloads it after a pack installs and when the catalog is opened with a
region installed; `TilePackService` checks its sha256 and `SpeedCameraFile`
stores it in Application Support. While it exists, `CameraStore` takes
speed cameras from it and never asks Overpass for them. See
[server/README.md](server/README.md#speed-cameras).

`OfflineDataUpdater` keeps the packs and the camera file current. When the
app becomes active, at most once a day and only if something has been
downloaded, it fetches the catalog and compares sha256s. With "Update
Automatically" on (the default) it downloads what changed, packs only over
a non-expensive, non-constrained network, and shows an "updated" banner;
otherwise, or if a download fails, it shows an "update available" banner
whose Update button downloads over any network.

Everything that still goes to the network is fetched by whole-degree grid
cell (`GridCell`), never by a box around the user. The grid is anchored at the equator and prime
meridian, so a cell's four corners are integers that are the same for every
phone inside it, and nothing in a request is derived from a position.
`CameraStore` keeps a record of which cells it has loaded and asks for a
cell again only when that record is older than the cache TTL (a day). The
proximity engine calls the store on every location update; those calls are
no-ops until the user crosses into a new cell.

ALPR cameras come mainly from DeFlock's hourly, OpenStreetMap-derived
20-degree tiles. The app reads the public index at
`https://cdn.deflock.me/regions/index.json`, honours its expiry, and
downloads only the tiles that intersect the cell being loaded.

Overpass is the fallback. Before the speed-camera file has been downloaded,
speed cameras come from an Overpass query for the cell, cached on disk per
cell. If the DeFlock CDN is unavailable, one Overpass query for the cell
supplies the other camera types. Camera display filters do not change these
fetches or remove routing data;
"Show Speed Cameras" now controls visibility and alerts only.

The primary Overpass endpoint is
`https://overpass.deflock.org/api/interpreter`, with `overpass-api.de` as
the fallback. A single fetch is sent to at most two hosts. The query goes
in a POST body, not the URL.

```overpassql
[out:json][timeout:25];
(
  node["highway"="speed_camera"](lat,lon,lat+1,lon+1);
  node["enforcement"~"(^|;)(maxspeed|average_speed|traffic_signals)(;|$)"](lat,lon,lat+1,lon+1);
  relation["type"="enforcement"]["enforcement"~"(^|;)(maxspeed|average_speed|traffic_signals)(;|$)"](lat,lon,lat+1,lon+1);
);
out center;
```

The CDN-down variant adds
`node["man_made"="surveillance"]["surveillance:type"~"camera|ALPR"]`.
Relations get a representative point from `out center` and are stored with
a negated OSM ID so they can't collide with a node of the same number.

`CameraStore` also keeps a five-second floor between fetches as a guard
against a runaway caller; it is not the throttle. `OverpassService` backs
off exponentially on 429 responses and moves to the fallback endpoint when
a request fails, and serves a stale cell from disk if both fail.

Tags parsed:

| Tag | Values | Meaning |
|---|---|---|
| `man_made` | `surveillance` | required base tag |
| `surveillance:type` | `ALPR`, `camera`, `guard`, `gunshot_detector` | device type |
| `surveillance` | `public`, `outdoor`, `indoor` | where it watches |
| `surveillance:zone` | `traffic`, `parking`, `town`, `entrance` | what it watches |
| `camera:type` | `fixed`, `panning`, `dome` | hardware |
| `camera:mount` | `pole`, `wall`, `ceiling` | mounting |
| `direction` | `0`–`360` | compass degrees, clockwise from north |
| `manufacturer` | `Flock Safety`, `Motorola Solutions`, `Genetec`, … | vendor |
| `operator` | free text | who runs it |
| `highway` | `speed_camera` | a separate scheme for speed cameras |
| `type` | `enforcement` | relation scheme for speed and red-light cameras; `enforcement=maxspeed` etc. |

Reference: [OSM wiki](https://wiki.openstreetmap.org/wiki/Tag:man_made=surveillance).
Licence and attribution obligations: [docs/deflock-data.md](docs/deflock-data.md).

### Suspected locations: ALPRWatch

`https://alprwatch.org/suspected-locations/deflock-latest.csv` provides
coordinates derived from utility permit filings. They aren't confirmed
sightings, so they render as a separate layer and the feature is off by
default.

### Road data: the tile server

Region packs for routing come from a static file server described in
[`server/README.md`](server/README.md). The default is `tiles.flckd.app`;
the address is a setting.

---

## Decisions worth knowing

### Proximity uses distance, not geofencing

When no location fix is available, the map's user-follow camera falls back to a
fixed world rectangle, not automatic annotation framing. Its annotation set is
culled and clustered by viewport; using that changing set to reframe the viewport
creates an update loop on iOS 18.2 that can monopolize the main actor. A fixed
fallback also keeps the unit-test host responsive without suppressing the real
map or changing test timeouts. Once a location is available, user-follow tracking
still takes over normally.

iOS allows only 20 monitored regions at a time. A city block can have more
cameras than that, so system geofencing can't do the job.

Instead the app takes continuous location updates and compares them against
cached camera positions in memory. That comparison never leaves the phone.
DeFlock's app does the same.

Warning is the app's primary job, so it can't depend on which screen is
open. `ProximityAlertEngine` is owned by the app, not by a view, and the
banner is drawn above the tab bar. It used to live in `MapViewModel`: a
driver with a route on screen got no warning at all, because the banner was
map-only and foreground notifications are suppressed in favour of it.

Detection doesn't depend on a view either. `ProximityMonitor` runs the
engine from a hook in `LocationManager` on every fix, real or simulated, so
warnings fire even if the phone's window was never opened. The services
live in `AppServices`, built once per process, so every scene shares the
same instances.

The engine also keeps the camera set current, refetching once you've
travelled half the search radius from the centre of what's cached. Distance
rather than a timer, so it scales with speed and does nothing while parked.
Camera data used to be loaded once and never refreshed, so driving out of
that first box meant every camera beyond it was invisible to both warnings
and routing, with nothing to say so. Each refetch asks for every
whole-degree cell within the fetch radius of the car, so the next cell is
loaded about 5 km before its edge. Asking only for the car's own cell left a
camera just past an edge unknown until the car had crossed it: one 100 m in
was first warned about at 70 m.

The warning is about one camera at a time. A moving car is warned about the
nearest camera inside the radius that it hasn't been warned about in the
last minute and that isn't behind it; failing that, the warning stays on its
camera while that camera is in range, and otherwise moves to the nearest.
It used to be simply the nearest, so a camera just passed, or one on a side
street, held back the warning for the next camera on the road until that
one was nearer: with cameras 300 m apart, about 150 m away instead of at the
200 m radius. Half the cameras in a dense area have another within 200 m.

### The first-run screen asks for location

The app used to ask for location, then "Always", then notifications as soon
as its window appeared, with nothing said first. Now a first-run screen
comes before the tabs, shown once (`OnboardingView`): what the app does, why
it wants location and "Always", the routing region download, and a safety
and data-accuracy notice.

The tabs are not built under it. They are what ask for permissions at
launch and load the phone's map, so nothing prompts before a tap on the
location page's Continue, and the phone's map isn't loaded until the screen
is finished. The services under the tabs are running all the same
(`AppServices`), so three things can still be fetched while the screen is
up:

- camera data for the area around the phone, from the first fix, which
  comes as soon as location is allowed on the location page, not when the
  screen is finished (`ProximityMonitor`);
- the tile server's catalog, when the region page opens `OfflineRoutingView`,
  and, if a region is downloaded there, the pack and the national
  speed-camera file with it, whatever was answered about location;
- whatever a connected CarPlay screen asks for. Its scene is separate: it
  shows its own map and loads cameras for the area on it.

The location page follows Apple's rule for a screen shown before a
permission alert: one button, "Continue", which opens the system prompt,
and no way round it. It asks three times, a tap each. The first tap asks
for When In Use. If that is granted the page changes to explain "Always"
(alerts with the phone locked or another app in front), and the second tap
asks for the upgrade, which iOS shows once ever and not at all after Allow
Once. The page then says what is set, and its Continue asks for
notifications, because a notification is how an alert reaches a locked
phone; not at all if location was refused. `OnboardingLocationStage` works
the page out from the permission iOS reports, so it is also right after a
trip to Settings.

While iOS reports the permission as not asked, the page is the first
question and every tap on Continue asks again, so leaving the app with the
prompt up and coming back never reads as a refusal. (The iOS 27 simulator
keeps the prompt on screen across that; the rule is for when it doesn't.)
"Location
is off" comes only from denied or restricted. Denied is also what iOS
reports with Location Services switched off for the whole device, on an
install that has never asked: the page then says off and asks nothing, and
goes back to the question if Location Services is switched on again.

No prompt is opened on the strength of the one before having been
answered, because the app can't tell. Core Location reports an answer only
if it changes the permission, and "Keep Only While Using" changes nothing.
A prompt doesn't reliably make the scene inactive while it is up (iOS 27
simulator: nothing, or a few milliseconds as it closes). And asking for
notifications while the Always prompt is showing takes that prompt off the
screen, with the notification request never returning. An earlier version
chained the prompts on those signals and a timer, and anyone who read the
Always prompt for more than a second and a half was left on a page whose
button did nothing. The one thing taken as a sign now is a tap on Continue
itself: a prompt covers the button, so a tap means no prompt is on screen.
`OnboardingModel` takes the system as a set of closures, so these rules are
tested with no Core Location and no clock.

`OnboardingGate` decides at launch whether to show the screen, from a
stored `OnboardingProgress` and the permission. Someone who granted location
on a build without the screen has seen the system prompts already and goes
straight to the map, recorded as finished. Denied and restricted are not
proof of an earlier install (iOS reports denied on a fresh one with
Location Services off, and restricted under a restriction), so those
people see the screen once. Progress is `started` from first launch until
the last button: answering the first prompt ends "not asked", and without
that record quitting halfway would look like an earlier install and skip
the region and safety pages.

After the screen, the tabs ask at launch as before
(`requestAuthorizationIfNeeded`). For When In Use that only has something
to ask when iOS reports "not asked" again: Allow Once on an earlier launch,
or reset permissions. With access at While Using it makes the Always
request on every launch, which iOS ignores once that prompt has been shown.

The map used to ask for notifications as soon as it opened, whatever the
location answer, so someone who refused location and was spared the
question on the first-run screen got it a moment later with no tap. It now
asks only while location is allowed and the app is in front
(`NotificationPromptPolicy`): when the map opens for someone who granted
location, as before, and for someone who refused it, on coming back to the
app after turning location on in Settings. The app being in front matters
because the permission changes while the app is behind Settings, and asked
then, the prompt came up over Settings. Settings' Permissions section has
a button that asks at any time.

The region page opens `OfflineRoutingView`, the same screen Settings and
the route planner open, and nothing is fetched from the tile server until
it is opened. The screen is slate, like the splash it follows, whatever the
Theme setting.

### Routing runs on the device

`MKDirections` can't route around arbitrary places, so Apple's routing can't
support the core feature. The app uses Valhalla, which can: camera positions
are passed as polygons to exclude, and the routes that come back are scored
by how many cameras remain nearby.

Valhalla is compiled into the app through
[`valhalla-mobile`](https://github.com/rallista/valhalla-mobile) 0.6.3,
which embeds Valhalla 3.6.3. There's no routing endpoint and no routing
request; `ValhallaRoutingService` and `LocalValhallaEngine` contain no
network code at all. Road data arrives as per-region packs the user
downloads through `TilePackService`, built by [`server/`](server/README.md).
Tiles are memory-mapped binary structures, so builder and engine must be the
same Valhalla version, which is why both are pinned.

There's no network fallback. If no region pack covers the route, the planner
says so and offers the download.

Search, recents and planning live in `TripPlanner`, owned by `AppServices`,
not in the route planner screen. CarPlay has to plan and start guidance when
the phone's window was never opened, so `RouteView` only draws the planner's
state and keeps the sheet, map camera and formatting. The planner reports
failures as a `TripPlanningError` value (a missing region, no location, no
route and so on) and each screen words it; the phone's sentences live with
`RouteView`. Every request takes a token, and a newer request or a clear
makes the older one stale: at its next `await` it returns without changing
anything, so a slow plan can't replace a newer destination or bring back a
cleared route. Nothing is cancelled. A superseded plan keeps running in the
engine until it finishes and its result is dropped, so two plans can be in
`ValhallaRoutingService` at once, and a plan can overlap a guidance reroute.
The planner uses the app's one routing service, the same instance guidance
reroutes through. That is safe because the service keeps no per-plan state:
each Debug timing run carries its own metrics down its call chain instead of
sharing a slot on the actor.

Avoidance can't always succeed. In a dense area, excluding every camera can
make a route impossible, so `routeWithProgressiveAvoidance` degrades in
steps: exclude everything it can, loosen the exclusion set when Valhalla
reports no path, and report how many cameras were avoided rather than
implying all of them were. The user picks one of four avoidance levels that
trade how many cameras are fenced against how large each fence is.

**Route choices.** Every rung of that ladder adds its routes to one pool,
and most are the same road found again. A preview plan keeps the rest of
the pool on `RoutePlan.candidates` as it is; nothing is sorted or compared
on the phone's plan path, and reroutes keep none. Only when CarPlay asks,
`TripPlanner.routeChoices` works them out, off the main actor: the pool best
first (fewest cameras, then fastest), dropping any route that shares 90% of
its length with one already kept both ways (`RouteChoices.alternatives`,
comparing 25 m grid cells sampled every 12.5 m, so a frontage road or a
one-block jog counts as the same route). Then any route, the planner's pick
included, with a stretch outside the boxes cameras were fetched for gets a
fetch along it, as the plan's detour recheck does, and every route is
counted by the Cameras stat's rule and the user's camera filter, the number
the car shows. The pick comes first, so both screens agree on the default;
an alternative is offered only if, against each route already offered, it
has fewer cameras or saves at least a minute (`RouteChoices.select`, fastest
considered first). A route that is slower and no better for cameras is no
choice at all. Choosing one (`choose`, or `startGuidance(with:)`) makes it
the planner's plan, counted on the same basis, so the phone shows the
numbers the car showed and guidance re-issues its own request. "Avoided N
of M" compares with the plan's corridor, so an alternative, whose cameras
may lie outside it, says how many cameras can see it instead, and on the
car is compared with the pick ("4 min faster · 2 more cameras"). Choices
carry the planner's request token, so a choice from an older plan can't be
started. Guidance reroutes still take the fewest-cameras route at the stored
level, whichever choice the trip began on.

**Nearby categories.** Gas, Food, Coffee, Parking and EV Charging are a
`MKLocalSearch` for the category's name around the latest fix, limited to
its MapKit point-of-interest categories and to the region, sorted by
distance on the phone (`TripPlanner.searchNearby`). The phone's search
sheet shows them above recents; CarPlay's Destination list shows them too.
`MKLocalPointsOfInterestRequest` would send no text but searches at most
2 km (`maxRadius`), too little for fuel outside a town.

Engine configuration, storage rules, and threading are in
[docs/on-device-routing.md](docs/on-device-routing.md).

### Turn-by-turn navigation

Guidance runs on [Ferrostar](https://github.com/stadiamaps/ferrostar)
0.59.0 (BSD-3-Clause), pinned exactly: a Rust core that snaps the car to the
route, advances steps, detects deviation and times the prompts, behind a thin
Swift layer. The app links `FerrostarCore` only. Ferrostar's map views are
built on MapLibre; SPM resolves those packages but nothing links them, and
the driving screen is drawn with MapKit like every other screen.

The flow, start to finish:

1. `TripPlanner` calls `routeWithProgressiveAvoidance`, which returns a
   `RoutePlan`: the chosen `ValhallaRoute`, the exact request JSON that
   produced it, and its index among that request's candidates.
2. "Start navigation" (`TripPlanner.startGuidance`) hands the plan to
   `NavigationSessionController`. It
   re-issues the same request to the same engine with `format: osrm`,
   `banner_instructions`, `voice_instructions` and `shape_format: polyline6`
   (`ValhallaRoutingService.navigationResponse(for:)`), parses the answer
   with Ferrostar's OSRM parser (`FlckdRouteProvider.routes(fromOSRM:)`), and
   picks the candidate at the plan's index after checking its length
   (`select(_:for:)`).
3. A fresh `FerrostarCore` is built for the trip with the app's
   `NavigationLocationAdapter`, `FlckdRouteProvider`,
   `NoNetworkRequestLoader` and `FlckdNavigationWidgetProvider`, and
   `startNavigation(route:)` is called. The controller mirrors Ferrostar's
   published state onto an observable property; `NavigationView` draws the
   banner, the remaining geometry and the progress bar from it, Ferrostar's
    muted `SpokenInstructionObserver` stays silent, the app's recorded-prompt
    player speaks, and the widget provider pushes the next turn into
    `LiveActivityManager`.
4. On deviation Ferrostar asks the delegate; the controller answers
   `.getNewRoutes` unless the car is within 100 m of the destination.
   `FlckdRouteProvider.getRoutes` runs the progressive-avoidance planner
   from the current position and heading, at the trip's avoidance level
   (`RerouteAvoidance`, read on each reroute), against the cameras
   `CameraStore` holds for the corridor plus the ones the preview was
   planned against, then re-issues the winner as OSRM. The routing chime
   plays (below), the screen shows "Rerouting…", then "New route avoids N
   of M cameras" with "Found a new route that avoids cameras." spoken; the
   lock screen shows the spinner too, and CarPlay the paused trip card
   (`pauseTrip(for: .rerouting)`, whose text the system provides).

   The trip's level is the stored one when guidance starts. Moving the
   phone's slider mid-trip doesn't change it; picking a level in the car's
   options panel does (`setAvoidanceLevel`): the level is stored where the
   slider keeps it and the trip is rerouted from where the car is, at once.
   Ferrostar has no call to reroute on demand, so the controller asks the
   core for routes as its deviation handling does
   (`getRoutes(initialLocation:waypoints:)`, from the snapped position to
   the remaining waypoints) and accepts them through the same path: chime,
   Live Activity spinner, "new route" prompt, reroute count.

   One reroute runs at a time. A reroute already in flight may have read
   the old level, so a change during one waits for it and then replans.
   While the controller's request runs, `correctiveAction` answers
   `.doNothing`: Ferrostar's own guard (`routeRequestInFlight`) is set only
   once the request is under way off the main actor, and a location update
   in that gap could otherwise start a second reroute, accepted twice. Each
   request carries a token, and a result that isn't from the request in
   flight is dropped. A level is only taken when the trip will replan at
   it, at once or after the reroute in flight, so the car's tick never shows
   a level the trip isn't using. If the new level finds the route the car
   is already on (every point within 15 m of it and the same length as
   what remains), nothing restarts and no new route is announced or
   counted; the level stays for later reroutes.

   Every trip start and end takes a new token, and the route provider's
   reports carry the token of the trip that asked for them. The provider
   keeps planning after End, so a report from an earlier trip is dropped
   rather than marking the idle controller, or the next trip, as rerouted
   or failed.
5. On `.complete` the controller builds the trip summary, shows the arrival
    card, lets the final arrival utterance finish, and tears the session down: Live Activity turn cleared, location
   manager back to its idle distance filter and auto-pause, engine
   keep-alive released. The same teardown runs on End and on a failed start.
   The Route tab takes its planning map out while guidance runs and builds
   it again when guidance ends (End on either screen, arrival). A new map
   has no location fix of its own yet and starts at its position's
   fallback, which was `.automatic`: with nothing to frame, MapKit's view
   of most of the globe. So guidance ending points the map at the user,
   with the app's last fix as the fallback at a 2 km browsing view
   (`PlannerMapCamera`), rather than back at the route region from before
   the trip, which the car has driven out of.

   The card's "N cameras could see you" (`DrivenCameraTally`) counts the
   cameras whose view the car actually drove through, by the route rule
   (`RouteCameraCount`: within 35 m at a point inside the camera's view),
   after the camera filter, so it agrees with the route card, the route
   choices, the cameras-left count and the orange stretches. It is measured
   on the path driven: each position Ferrostar reports (snapped to the route
   while on it, the raw fix while off it) adds a segment from the last, and
   the segment is checked against the cameras in the grid cells it crosses,
   so a reroute or a detour counts what was really passed and no position
   rescans every camera. Fixes worse than 35 m are skipped and the next good
   one joins the last good one; positions more than 250 m apart aren't
   joined. Its per-type counts come from the same tally, and the phone's
   card and the car's arrival alert both read it. It used to be the spoken
   warnings' tally, whose rule (`CameraObservability`) also needs the car to
   travel along the road the camera watches: a route through intersection
   cameras, whose views cross the road, ended with "No cameras could see
   you" and those cameras among the avoided. Spoken warnings keep that
   stricter rule.

   Its "N avoided" (`TripAvoidance`) starts from the number the route card
   and trip preview showed: their "Avoids N of M" counts the cameras in the
   planner's corridor, the start-to-destination box padded by 5 km. When
   guidance starts the controller takes that corridor from the trip's
   planning cameras, after the camera filter, and at arrival a corridor
   camera is avoided if it never saw the car. So the two numbers never share
   a camera, and a reroute is just part of the drive: one that takes the car
   past a corridor camera moves it from avoided to seen, and cameras met
   outside the corridor count only as seen. The corridor isn't widened by
   cameras fetched for reroutes, so the number answers "of the cameras near
   my route when I set off, how many never saw me". The summary is held in
   memory for the card only and is never encoded or stored.

Voice timing is app-owned. `GuidancePromptSchedule` consumes Ferrostar's
`TripProgress.distanceToNextManeuver` on every location-driven state update,
not Valhalla's `voiceInstructions` triggers. It deduplicates by accepted-route
step index and threshold, resets on step advance and reroute, and consumes all
crossed thresholds when a sparse fix jumps ahead, speaking only the nearest.
Heading changes do not publish progress; the location adapter requests 10 m
updates while navigating, not a fixed-frequency timer. Off-route fixes do not
consume the schedule.

At step entry, including departure and reroutes, a sufficiently long step gets
one "Continue on this road for..." prompt rounded to a quarter mile, up to ten
miles. Under an eighth of a mile it is omitted; over ten miles it uses the
generic recording. It is also omitted unless at least twelve seconds remain
before the first countdown, so short city steps do not get back-to-back prompts.
The imperial countdown uses 2 miles, 1 mile, half a mile and a quarter mile, only where
shorter than the step; sub-quarter-mile steps use 500 feet if there is room.
Final prompts fire six seconds ahead at current speed, clamped to 30-150 m.
An approach less than two seconds ahead of final is skipped. Missing speed uses
the route step's estimated speed. Imperial is the default, and metric is opt-in
through the single `DistanceUnits.storageKey` preference. Metric uses 2 km, 1 km,
500 m and 200 m, with 100 m for short steps; continue recordings round to half a
kilometer from 0.5 through 15 km, then use the generic clip. The speed-timed final
and minimum prompt gaps are shared. Changing units mid-step does not replay past
thresholds or the continue prompt. Pending speech in the previous units is
cancelled. Traffic-light and lane clips are unit-free and shared. Camera distance
clips use 200/300/400 m in metric, versus the existing imperial forms.

Both voices bundle 435 generic recordings, including 157 metric clips each
(115 approaches, 30 continue distances and 12 camera distances). The recorded
voices are never synthesized or downloaded at runtime. Runtime speech comes from the bundled Phonon model when Easton or Harper is
selected, or the recordings when Eric or Jessica is selected. Apple's
AVSpeechSynthesizer remains the recorded voices' existing last resort for
instructions with no matching recording, never a live voice fallback. The lock screen receives the app's
unit choice as an optional Live Activity payload field; absent means imperial,
including for payloads written by older builds. Both turn and camera distances
use explicit formatter units, never the device region. No App Group is needed.

Valhalla puts the upcoming maneuver in the current step's banner;
the step's own maneuver is the one at its start. The selector therefore uses
the current banner's primary content, the next step's roundabout exit number,
and the banner sub-content's lane information. Angles cannot identify an exit
number; an unknown or unsupported maneuver uses on-device speech rather than
guessing. Ferrostar's spoken instruction text is retained only as an on-device
fallback, never as the timing source. Approach prompts use distance recordings;
final prompts use the bare action even at the 150 m speed clamp. Only contiguous
one- or two-lane edge groups, or a single middle lane, get a lane recording,
and only on approach prompts. Reroute start and acceptance have recordings too.

After start and each accepted reroute, `RouteSignals` makes one on-device
`trace_attributes` call on the engine's existing serial queue. Its returned
polyline and edge end indices locate `end_node.traffic_signal` nodes. The
request filter is `node.traffic_signal`, not `end_node.traffic_signal`. An edge's
`traffic_signal` flag cannot locate a light along that edge and is not used to
invent a node. A node within 25 m of the maneuver, checked against route
progress as well as position to handle loops, enables light-based prompts.
Approaches name the next or second light only when zero or one other signal
lies ahead before the turn. Missing data, errors and results older than five
seconds silently leave ordinary prompts. Results are discarded on route
replacement or teardown; neither geometry nor positions are written down.

Spoken camera warnings have their own eligibility and cooldown path, independent
of which nearest camera the banner shows. `CameraObservability` is the pure,
reusable visibility predicate; planner scoring and speech share its extracted
point-to-segment geometry and the planner's 35 m scoring radius. Speech adds a
conservative watched-road test, without changing route-planning decisions.

For directed cameras, the vehicle/route must be within 35 m, inside the model's
existing view wedge (35 degree half-angle by default, explicit ranges and
multiple directions honored), and traveling within that angle of the watched
road axis, in either direction. A route must contain at least 10 m of such
exposure. This rejects a perpendicular underpass even if it intersects the
camera's point. For cameras without a usable direction, speech requires a
5-25 m shoulder-like offset over at least 30 m of path. The 5 m exclusion rejects
ambiguous centerline crossings, but deliberately misses undirected overhead
cameras. Exposure windows are sampled at 2.5 m with one sample of length
tolerance so sparse and dense geometry agree.

At start and every accepted reroute the active route's exposure windows are
computed off the main actor, replaced rather than accumulated, and updated if
the camera set changes. Entries speak only for windows ahead within the alert
radius, while the camera is also within that radius of the vehicle. Passing
requires the vehicle to be inside the actual window and wedge at 35 m (25 m for
undirected cameras), not the banner's old 60 m escalation. Outside navigation,
the same predicate uses up to 16 recent fixes over 15 seconds, at least 10 m
of movement, a valid course agreeing with the track, and current in-view range.
The undirected 30 m stretch still applies. Only eligible, enabled device types
contribute to the two/three/several prompt. Missing/stale direction, poor fixes
or unbuilt route exposure fail silent. Track and windows stay in memory only.

This is geometry, not proof of optical line of sight: OSM camera tags contain no
reliable road association/elevation. Parallel roads, mis-tagged directions and
occlusion can still be wrong; genuinely undirected cameras may be missed. The
predicate remains separate so it can later be reused for other alert surfaces.
Banner, haptic, notification and Live Activity camera fields remain governed by
the existing Alert mode in exactly the same way during and outside navigation;
they do not use the speech predicate. Trip counts use actual observability,
not the banner radius.

**Settings layout.** One native Form, ordered by what the app does, then how
it looks, then what it holds:

| Section | Contents |
|---|---|
| Alerts | Enable Alerts, Alert Mode, Alert Radius, Haptic Feedback, and Muted Cameras with Unmute All when anything is muted |
| Camera Filters | ALPR Cameras Only, Show Speed Cameras, Show Generic Cameras, Show Suspected Locations |
| Voice | the master switch and the "Voice & Spoken Prompts" page |
| Navigation | Offline Routing |
| Display | Theme, Distance Units, Keep Screen Awake |
| Permissions | location and notification status, with the button that fixes each |
| Data & Storage | the "Camera Data" page: Sources, Coverage (Fetch Radius, Offline Download Radius, the offline download), Storage (cache figures, Clear Camera Data) and Suspected Locations figures |
| About | version, links, licences |
| Developer | Debug builds only: Routing Latency HUD, Phonon Bench, Debug Overlay |

The Developer section is inside `#if DEBUG`, and so is everything it controls.
The Debug Overlay prints the current position on the map; it shipped in every
build until November 2026 and is now compiled out of Release and TestFlight.
It references `RoutingMetricsStore.buildSentinel`, so un-gating it breaks the
Release build. Value rows use `LabeledContent`, which stacks the value under
its label at accessibility text sizes.

**Distance settings.** Alert Radius is stored in metres, Fetch Radius and
Offline Download Radius in kilometres, under the keys they have always had,
because every reader expects metric. `DistanceSettingScale` holds one list of
steps per setting and unit system, and the sliders move between steps rather
than over the stored number:

| Setting | Metric | Standard |
|---|---|---|
| Alert Radius | 50-500 m in 25 m steps | 150-1,650 ft in 50 ft steps |
| Fetch Radius | 1-20 km in 0.5 km steps | 1-12 mi in 1 mi steps |
| Offline Download Radius | 5-50 km in 5 km steps | 5-30 mi in 5 mi steps |

A Standard step is stored as its exact metric equivalent (feet × 0.3048,
miles × 1.609344). A stored value that is not on the current scale, such as
the 200 m default in Standard units, shows as the nearest step (650 ft) and is
left alone until the slider moves to a different step, so the readout can
differ from the value in use by up to half a step (the 20 km offline default
shows as 10 mi). Standard steps are whole miles and stay inside the metric
range: Fetch Radius never drops below the 1 km minimum, which leaves room for
the largest alert radius between refetches. Live
distances (to a camera, to a turn, remaining) are formatted separately and do
not use these scales.

**Leaving the radius.** The banner stays for an eight-second grace after
the car leaves the exit radius (1.2 times the alert radius), updating its
distance, so it doesn't flicker at the edge. A fix more than twice the exit
radius away clears it at once: that isn't the car easing out of range but a
jump, such as the real fix a simulated drive restores when it ends, or a
coarse fix, and the banner showed it as a camera miles away.

**Alert settings.** Camera Filters (ALPR only, speed, generic) decide what the
user sees and hears: `CameraTypeFilter.allows(_:)` gates the map markers and,
in `ProximityAlertEngine`, the nearby list, the exit-radius hysteresis list
(so banner, haptics, notification and Live Activity), the observability
exposure set used for speech/counts, and the non-navigation track tally. It never
touches `CameraStore.cameras`, which route planning reads, so
filters do not change what a route avoids. The route card's camera count and
planner/driving-map markers follow the same filters: they are user-visible
information, not routing input. Changing filters updates the displayed count
without replanning; a short note makes clear that routing still avoids all
camera types. The route card's unfiltered exposure list is retained locally
so changing filters never requires a new route request. "Enable Alerts" and
notification
mutes ("Mute 1 Hour", "Mute This Camera") persist in UserDefaults
(`NotificationMuteStore`); a mute silences notifications only. Settings'
"Unmute All" clears them and the in-memory notification cooldown. Changes to
type filters immediately re-evaluate the current fix rather than leaving an
old banner visible until the next location update. Notification state and
actions are main-actor confined; identifiers are never logged.

ALPR manufacturer or
brand tags containing "flock" select Flock recordings; other ALPRs and cameras,
speed cameras and gunshot detectors each have their own clips. Unknown devices
and guards stay silent. Rear entry alerts are silent; field-of-view alerts and
passing have specific clips. Ahead groups use the two/three/several recording.

Settings shows one master Voice switch, default on, and a "Voice & Spoken
Prompts" page that holds everything else. That page starts with a voice list:
two plain groups: Live (Easton and Harper, generated on the phone with street
names and exit numbers) and Recorded (Eric and Jessica, fixed clips without
street names). One selection spans all four rows; each keeps the existing
checkmark and preview button. Previews are explicit, work with Voice off, and
are refused while starting or navigating. Live previews show an error instead
of substituting another voice.

**Live speech.** Phonon 31m English runs through xn-ptts 0.7.1 in every build.
The verified Core ML bundle includes only Easton and Harper, copied intact by a
build phase. Runtime calls are local file install/load/render only; no model
fetch or telemetry exists in the app path. All supported phones get live speech,
without a RAM threshold. The selected engine never changes during a trip:
Easton and Harper never use recordings or system speech. A failed, late,
unavailable or critical-thermal live prompt is skipped silently; the map,
turn card and camera banners remain unchanged. Serious thermal state still
permits short speech bursts; critical skips. Eric and Jessica keep their
recorded-only behavior and existing system-speech last resort for unsupported
instructions. SpokenRoadName keeps route names/exit numbers in
memory only, with the same shared fixture rules; the text gate no longer needs
a word list. Unsupported names are omitted, not spoken in part.

PhononSpeechService eagerly plans all scheduled approaches, final actions,
lane/light variants and continue prompts for the current and next two steps.
Accepted reroutes replace this window. A FIFO worker renders one utterance at a
time through the engine's user-initiated queue; current-step work precedes generic
camera/arrival/reroute warm-up. A 64 MiB route PCM cache with a separate bounded camera PCM cache retains this window plus generic
common prompts; window replacement removes route text immediately and trip end
clears all text/audio, jobs and failures. A generation token rejects stale results.
Navigation startup and location updates never wait for speech. At trip start,
the opening is queued ahead of the entire render-ahead window and waits up to
eight seconds, including foreground model load. The initially suggested five
seconds proved marginal with per-voice first-load calibration in the simulator;
eight permits calibration plus the first short sentence, while dropping an
opening that is no longer useful. Ordinary guidance waits at most two seconds
from creation (roughly 60 m at highway speed), never indefinitely. A route/step
identity and latest-prompt token discard a waiting direction after step change,
reroute or supersession. Queued time counts against every deadline.

Camera alerts wait only within their existing five-second lifetime, then skip.
A camera preempts guidance still waiting for PCM, so it cannot spend two seconds
behind a model lookup. Active audio is not interrupted. All live utterances use the five-second audio
ceiling: the former three-second guidance cap discarded ordinary named
approaches even when already cached. Camera lifetime governs the camera, not the
length of otherwise valid guidance; a camera may expire behind playing audio.
For overlong named guidance, render-ahead lazily tries shorter variants: full,
then exit-number-only when applicable, then the generic prompt without a name or
exit number. Before rendering, a conservative character-count predictor selects the richest
variant expected to fit; a render that still exceeds five seconds immediately
queues its shorter variant ahead of ordinary render-ahead work. It preserves
lane/light sentences and the selected live voice. This avoids
tripling ordinary render work and cache pressure. Overlong PCM is discarded;
only its duration verdict remains for the route window. Shorter variants share
the existing PCM budget, route window, deadline and playback freshness identity.
Resolution chooses the first (most informative) fitting variant, without starting
a new deadline. If even generic speech is too long it still skips; unavailable
or late rendering also retains the existing silent-skip policy. The player never
holds audio focus while waiting. There is no same-gender mapping or recorded
length comparison in the live path; the clip loader also refuses live requests
without live PCM as a second barrier against accidental switching.

Each sentence is generated separately with seed 42, resampled by VoiceResampler,
trimmed, levelled with a fixed gain calibrated once per voice from a long generic
passage, peak-limited to 0.66 with the shared 1 ms attack/50 ms release, and joined
by VoicePCM.compose using VoiceTimeline.sentenceGap (350 ms) and 8 ms fades.
The fixed gain avoids pumping on short turns and names. Calibration uses mono
BS.1770 gated loudness targeting -16 LUFS; limiting may lower the achieved level.
No prompt text, road name or rendered audio is written to disk or logged.
Phonon uses VoicePromptPlayer, not its own player, so there is one audio session.
The arrival summary counts Phonon prompts requested/spoken/with names in memory.

The Debug Phonon page and bench remain for listening and timing only. Debug
metrics exports add bounded render wall time, foreground/background, success,
error type name (never description), deadline outcome and skip counts grouped by foreground/background and reason.
Each prompt also has a text-free timeline: random prompt/render IDs, kind,
application state, foreground/background, request/render times, resolution wait,
audio duration, cache hit, breaker state, variant label (full/numberOnly/nameFree)
and played/skipped outcome. Render-ahead
and playback share a random render ID, never a text hash. Timeline and render
rows append immediately to the existing session JSONL and recover after an app
kill, including past a truncated line. The same timeline goes to unified logging
under `speech.timeline`; only fixed labels, random IDs, counts and durations are
public. The DEBUG latency HUD shows live played/skipped totals and last skip
reason, even collapsed. These records have no text, clip key, road name, route
identity or coordinates. They are compiled out of Release with the existing
sentinel gate.

Spoken Prompts has separate directions, traffic-light, rerouting and camera
switches, disabled under the master switch. The existing `voiceGuidanceEnabled`
key still controls directions only; camera alerts and rerouting are independent.
Camera alerts default to while navigating. Also when not navigating enables
them outside a trip, and four per-type switches default on. The old
`spokenCameraAlertMode` migrates once into the camera and outside-navigation
switches without overriding a saved new preference. The driving screen's voice
button is in-memory and per-trip and never changes a persisted preference. It
cycles CoMaps' three states: all prompts, camera warnings only (directions,
lanes, lights and rerouting go silent; cameras still follow their Settings
switches), and muted. With master Voice off, it shows silence and is disabled
rather than suggesting it can override Settings.

**Routing chime.** `RoutingCue` plays a short two-note chime when a route
starts being worked out: when planning starts while CarPlay is connected
(whichever screen asked: a destination, a recent, a Dashboard shortcut, an
avoidance change, a retry), and when guidance starts to reroute, on either
screen. It is a tone because no recorded clip says "Finding a route" (the
recordings are generated at development time) and the app keeps one voice
per trip: the live voices could speak it, but the recorded ones would fall
back to the system voice. The tone is synthesised in code (`RoutingCueSound`),
so there is no file or licence, and it plays through `VoicePromptPlayer`,
the voice prompt audio session with ducking, routed to the car. It follows
the master switch and the trip mute, and during a trip the Rerouting
switch; "camera warnings only" doesn't silence it, since it isn't speech and
says the route is changing. Phone-only planning has no chime: the spinner
is in front of the driver who just tapped. It replaces the spoken
"Rerouting." at reroute start rather than stacking with it. That prompt was
easy to miss: in camera-only mode it was silent, it was spoken only on the
first of Ferrostar's retries, and an accepted reroute cancelled pending and
playing guidance, so a quick on-device reroute (or a live voice still
rendering) cut it, leaving only the result. The chime is never cancelled by
an accepted reroute, is dropped if it waits over three seconds, and plays
once per reroute however often Ferrostar retries, again only after a route
is found or half a minute passes (`RoutingCueGate`); planning chimes each
time, but not twice within two seconds.

`VoiceSettings` is the pure permission policy shared by the controller, proximity
engine and player. Producers pass lane/signal permissions into the pure guidance
selector; disabled lights use plain distance/turn recordings. The player also
rechecks queued utterances at playback and stops disallowed active speech when
preferences or trip context change. All saved settings use UserDefaults; there
is no additional route or position storage.

Decisions:

- **Driving motion buffers delivery jitter instead of restarting ease-outs.**
  MapKit's system user following has no public hook for substituting Ferrostar's
  snapped position; SwiftUI's user-location camera exposes heading and fallback,
  not a controllable follow distance/pitch. It therefore cannot satisfy snapped
  guidance and speed-based zoom. Independent linear camera/puck animations still
  cut corners and hand off unpredictably when fixes arrive early. Instead a
  retained `MKMapView` drives a non-animated camera from one interpolated pose
  each display tick. The puck is a screen overlay anchored to the camera center
  while following; when panned, that same overlay is projected through the map.
  This avoids MapKit's asynchronous annotation layout shaking the puck against
  the map. The display link requests the display's full refresh range, including
  ProMotion, rather than the former 20 fps cap; iOS chooses the actual rate.
  Path interpolation follows the route, or raw fixes off route. It buffers about
  two fix intervals rather than predicting beyond GPS. Monotonic arrival intervals, clamped to
  0.1-5 s, determine duration (slow movement may take several seconds to cross
  the location manager's 10 m distance filter); a gap over ten seconds restarts
  instead of sweeping across it. Small arrival changes are filtered, and a
  monotone cubic segment preserves velocity at handoff instead of stopping or
  jumping in speed. Heading takes the shortest arc through north. Route overlays and
  camera annotations update only with their data, never on each display tick.
  Camera markers are those in view, reconciled when the region settles at
  most once a second (see the car map's camera rule below), and
  the covered planner map is removed while driving instead of rendering twice.
  Panning/zooming disables follow; Re-center resumes it. The same Release-safe
  path handles real location updates and does not depend on debug simulation.
  Camera ownership is yielded at map touch-down by a passive recognizer that
  never recognizes, delays, cancels or prevents MapKit gestures. Recognizer
  states are also checked before each display-link camera write, rather than
  relying on a region callback that may be nested inside `setCamera`. Pan,
  pinch, rotation, pitch and double-tap zoom therefore work immediately, and
  follow stays off after the gesture ends. Re-center blends from the user's
  camera to the current speed-dependent follow camera over 0.8 seconds while
  keeping the puck projected on the car throughout the transition.
- **The arrow points along a course Core Location vouches for.** The puck
  and the heading-up camera turn to course over ground, the direction of
  travel, which Apple describes as independent of the device's physical
  orientation; the compass (`CLHeading`) never reaches the driving map, so
  a phone in a pocket can't turn it. On the route the course is Ferrostar's
  route bearing at the snapped point and always counts. A raw course (no
  trip, or off the route) counts only within ±30° accuracy and, when the fix
  has a speed, at 2 m/s or more (`PuckHeading`). Otherwise the map keeps the
  last course that counted, not the heading part way through drawing a turn,
  and until one arrives the puck is a plain dot with no arrow and the
  heading-up map stays north-up. Before this the car map took every raw
  course, however uncertain, pointed north until the first, and fell back to
  the heading drawn at that moment, so at the start of a drive or with weak
  GPS the arrow and the map turned to directions the car wasn't going.
- **During guidance the car is drawn snapped to the route until a good raw
  fix clearly disagrees.** `PuckPosition` shows the raw fix when Ferrostar
  reports a deviation, or when a fix within 20 m accuracy at 3 m/s or more is
  over 15 m from the snapped point (or 8 m with a course 40° off the
  route's). The session chooses once per update (`PuckPosition.Tracker`)
  so every map agrees, and once the raw fix is shown it stays until the fix
  is back within 10 m of the snap. Without that, fixes either side of 15 m,
  as GPS noise gives on a road beside the route line, swapped the puck
  between the two on every fix, and the map moves straight to the new
  position on a swap.
- **The driving map is a UIKit view controller, so CarPlay can host it.**
  `NavigationMapController` owns the map, the display link and the follow
  state, and takes a `NavigationSnapshot`. The phone wraps it in
  `NavigationMotionMap`, whose `following` binding maps to the controller's
  `isFollowing`, `recenter()` and `onFollowingChange`; CarPlay hosts it inside
  the `CPWindow`'s root view controller (see [CarPlay](#carplay)). `NavigationSnapshot(session:…)`
  builds the snapshot from `NavigationSessionController` outside any view, so
  both screens draw the same values. CarPlay delivers no touches to its
  window, so `zoomIn()`, `zoomOut()` and `pan(_:)` move the camera for its map
  buttons and leave follow mode exactly as a touch does; a configuration
  turns off the compass and the touch observer. `obscuredInsets` keeps the car
  in the middle of the part of the screen nobody covers. MapKit draws the
  camera's centre in the middle of the map view's layout margins, which by
  default include the safe area (measured on iOS 27.2, flat and tilted), so
  where a host covers edges the margins are exactly those edges and the safe
  area is left out; the phone covers nothing and keeps MapKit's defaults. The
  following puck is pinned to the middle of the margins, where the car is
  drawn. The display link
  is made when the map enters a window, for that window's screen, because a
  plain `CADisplayLink` follows the phone's display, which may be asleep while
  the car shows the map. It pauses with the scene that holds the window (a
  `CPWindow` names it through `templateApplicationScene`; its `windowScene` is
  unavailable), not with the app, since CarPlay's scene stays in the
  foreground while the phone is locked.
- **The route line is drawn below MapKit's labels.** The line and its
  casing are added at `.aboveRoads`, MapKit's default, so street names,
  shields and one-way arrows draw over the line and stay readable; the
  owner wants to see what each street is called. Camera markers, the
  destination pin and the puck draw above both. Where a label sits on the
  route, the line shows through around its letters. MapKit has no public way
  to hide buildings, and when the map is tilted they are drawn over the line,
  so a tall building on the near corner can hide part of a turn.
- **The route line is simplified before MapKit draws it.** On the standard
  map, MapKit's vector drawing can leave out the segments either side of a
  vertex that bends a polyline only about one to two metres sideways, in the
  far half of a tilted map at highway zoom (camera distance around 1000 m or
  more). Valhalla's shapes have such vertices along straight streets, so at
  one turn the line stopped at the corner and resumed farther along the new
  street, every time. The coordinates handed to MapKit were whole; the same
  shape drew correctly flat, on the imagery map, over water, and with the
  bend at three quarters of a metre or less, or at two metres or more. `RouteLineShape.drawable` drops
  repeated points and any vertex within 2 m of the line through the points
  kept around it (Douglas–Peucker), so no such bend reaches MapKit. Every
  corner and curve that bends the road by more stays, and every route point
  stays within 2 m of the drawn line, so it follows the road and never cuts
  a block. The line, its casing and the camera stretches are all shaped this
  way; the route geometry itself, used for the puck's motion, the overview
  framing and the stretches' sampling, is unchanged.
- **Where cameras can see the route is drawn on the line.** The stretches of
  the route a camera can see, by the route-count rule
  (`RouteCameraCount.stretches`, the cameras the route card counts), are
  drawn in a warning orange over the teal line, at the line's width and at
  the same `.aboveRoads` level, added after it so they draw on top and
  street names still draw over all of it. Each is a sub-polyline cut from
  the route's own geometry (`RouteGeometry.slice`: the two ends interpolated
  on their segments the way the stretches were sampled, every vertex in
  between), so it follows the road through bends and never joins one
  stretch to the next. Each line belongs to one camera (a camera's own
  touching stretches are joined; different cameras' overlapping ones stay
  separate lines, which look the same since they are opaque), and a stretch
  shorter than 6 m (a single sample in a narrow wedge) is widened to a 6 m
  dash so it shows. A camera's lines are drawn only while its marker is on
  the map: markers and stretches came from different sets (the phone's
  markers were the planner's cameras within 5 km of the car, the car's
  those in view or cluster badges, the stretches every camera on the
  route), so a driver who panned along the route saw orange dashes with no
  camera near them. The stretch overlays are redrawn when the markers on
  the map change which cameras they show (the in-view cull, a camera set
  change), never per frame. During guidance they come from
  `RouteCameraTracker` with the marks: a passed camera's stretches drop out,
  and nothing changes between passes, so the stretch overlays are replaced
  only when a camera is passed, when the cameras are rebuilt, or when the
  route overlays themselves are replaced (step advance, reroute), and the
  line and casing are left alone when only the stretches change. A new
  route clears them at once, since they lie on the old road, while the
  marker marks wait for the new build. A trip preview works out the selected
  choice's stretches from its counted cameras off the main actor
  (`RouteCameraStretches.forRoute`) and draws them when ready, dropping them
  if another choice was selected meanwhile. The orange is a dynamic colour,
  deeper on the light map and brighter on the dark, resolved for the map's
  style when an overlay is drawn; a style change redraws the stretches. The
  same controller draws them on the car's main map, the Dashboard's and the
  phone's driving screen: the phone shows the same route and the same
  cameras, and seeing where on it a camera watches is as useful there.
- **The driving zoom opens gradually with speed.** Distance stays at 450 m
  through 20 mph, then follows `450 + 1250 * ((mph - 20) / 50)^2`, capped at
  1700 m at 70 mph. This gives about 563 m at 35 mph and 763 m at 45 mph while
  leaving room to read highway junctions. Speed has a three-second exponential
  filter, a 70 m zoom-target dead band and a further 2.5-second distance ease;
  negative/nonfinite speeds are ignored. Pitch stays 45 degrees so speed changes
  do not tilt the map as well. Zoom state continues settling while follow is
  off but never overrides the user's camera until Re-center.

  Simulator validation uses system CoreLocation scenarios with the debug route
  simulator off, so it exercises the production adapter. On the iOS 18.2
  simulator, 35 one-second process CPU samples during Freeway Drive averaged
  23.99% for regular following and 22.45% for the driving screen after removing
  the covered planner map and using the 20 fps cap. City Run averaged 23.53%
  regular and 18.58% driving in the same sampling window. These are simulator-process
  numbers, not device battery or GPU measurements. Videos and scenario route
  fixtures stay local because they contain real map locations.

  A close-zoom follow-up found up to 3.17 points of vertical annotation motion
  in a constant-speed debug replay and 2.33 points on system location playback:
  MapKit's annotation layout and camera rendering were out of phase even though
  one callback supplied both coordinates. The screen-anchored overlay removes
  that path; measured follow-position variation is now zero at 15/35/70 mph.
  The former 20 fps cap also moved the ground about 1.6 m per tick at 70 mph.
  Native-rate requests measured about 16.65 ms median on a 60 Hz simulator;
  ProMotion is enabled with `CADisableMinimumFrameDurationOnPhone`, but iOS
  controls the actual rate under thermal/power/display constraints. The cost is
  explicit: close-zoom app CPU rose from roughly 18-23% to 27-29% in the same
  instrumented simulator windows. No lower frame cap is silently substituted.
  Delivery jitter is separately filtered, with about two intervals of buffering
  and velocity-matched monotone cubic handoffs. This trades additional display
  latency for steadier motion; route progress and prompt timing still use the
  newest fix and are not delayed by presentation.

- **Ferrostar rather than guidance written here.** Snapping, step advance
  on looping detours and deviation with accuracy gating are
  where a navigation stack spends its bugs. Ferrostar's core is the one
  place those are being fixed with other people's drives, and the same Rust
  runs on Android, so the port keeps the hard half. The risk it carries,
  step skipping on hairpins, is exercised in
  `NavigationRerouteBehaviourTests` on synthetic detour geometry.
- **One Live Activity, not two.** Ferrostar's own activity attributes are
  internal, and a second activity would compete with the camera warning for
  the lock screen. The app's `ContentState` carries both halves, composed
  from both sources on every update so neither blanks the other, and the
  turn half is optional so a payload written before turns existed still
  decodes.
- **The preview stays in Valhalla's native format; the OSRM response is
  re-issued for the chosen request.** The planner's scoring parses the
  native response and that is well tested. Replanning at start could
  legitimately return a different route from the one the user agreed to, so
  start re-runs the exact winning request in OSRM format instead. Valhalla
  is deterministic, so the candidate order holds; the length check makes a
  mismatch degrade to the primary route rather than navigate an alternate
  the user never saw.
- **The app owns the audio session.** Ferrostar gets a muted no-op synthesizer
  with `managesAudioSession: false`. `VoicePromptPlayer` confines audio and
  queue state to the main actor; synthesis runs off it on Phonon's serial
  user-initiated queue. It activates `.playback` / `.voicePrompt` with
  `.duckOthers` and `.interruptSpokenAudioAndMixWithOthers` once per utterance
  and releases with `.notifyOthersOnDeactivation` after the final clip, never
  between an approach and its lane sentence. `AVAudioFile` decodes generic
  recordings to a per-voice PCM cache. Residual source/encoder silence is
  trimmed, then a single `AVAudioPlayerNode` buffer contains the whole
  utterance with fixed 350 ms sentence gaps and 8 ms endpoint fades; a 120 ms
  intra-sentence constant is reserved for future joins. Guidance wins between
  utterances, camera alerts wait for the current one and expire after five
  seconds. A missing clip falls back to on-device `AVSpeechSynthesizer`,
  preferring premium then enhanced installed voices for its language.
  Interruptions and unplugged outputs stop speech instead of resuming an old
  instruction. Background audio is declared for locked-screen prompts; no
  silence is played to keep the app running.
- **Foreground warm-up, opportunistic background speech.** Core ML's Neural
  Engine behavior is unconfirmed on iOS 26. Apple's iOS 27 Background Inference
  entitlement requires continued-processing authorization for background ANE
  access; this app neither requests it nor assumes it can obtain approval.
  Phonon uses cpuAndNeuralEngine (never all/GPU), with its vocoder CPU-only.
  Loading and first compilation start only in the foreground at activation or
  trip start, only with a live voice selected and the master Voice switch on.
  An explicit live preview separately authorizes warm-up even with Voice off.
  Installation and the synchronous C load run on an app-owned user-initiated
  actor executor, not the main actor or an unchecked upstream work queue.
  UIKit's active state and cancellation are checked immediately before
  dispatch, then a lifecycle generation grant is rechecked on that executor
  before both install and load. Already-running Core ML work cannot be forcibly
  interrupted, but revoked queued work never starts. If unloaded while locked,
  speech is skipped rather than loading or compiling. The warmed engine stays loaded across trips so a
  later background prompt needs no load. Foreground eagerly renders the whole
  upcoming window; background still attempts user-initiated renders, never
  background-QoS work. Three consecutive background errors or playback deadline
  misses open a pure circuit breaker. After sixty seconds one probe may run;
  success closes it, failure starts another cooldown, and foreground activation
  closes it immediately. Rendering
  uses one attempt identity for deadline and completion accounting, so a late
  error cannot count the same attempt twice. The active render key is excluded
  from the queue; success and failure both validate the route window before
  storing anything, including failed-name records. An unchanged exact key is accepted even when
  the window advances. Every waiting playback request owns its own deadline
  identity; a miss counts according to foreground state at expiry, even while
  queued behind a slow render. Completion suppresses an already-counted miss. Cached PCM
  remains usable when the breaker is open. No foreground/background reload or
  speculative CPU switch occurs. A locked-phone drive on the actual supported
  OS/device is what settles whether background live speech works; until then,
  silent skips and text-free Debug counts expose failure, rather than hiding
  missing ANE permission behind a different voice.
  Sources: Apple's Background Inference entitlement documentation and WWDC22
  session 10027, plus the pinned runtime's Core ML driver.
- **Tests must not leave OS-owned Live Activities.** Production activity
  creation, ownership transfer and foreground/background behavior are unchanged.
  Navigation and tracking tests inject `LiveActivityManager` with
  `activityRequestsEnabled: false`, including the Debug app host launched by
  the test scheme or local UI tests. Synthetic-drive teardown awaits cleanup.
  This avoids an orphan activity's relaunch racing XCTest's instrumented launch
  after simulator reboot; changing user-visible Live Activity behavior is not
  a test fix.
- **Drive simulation is debug-only.** `Simulate drive` under the route card has
  15/25/35/45/55/70 mph Speed presets and a 1x/2x/4x/8x Time multiplier, persisted
  only in Debug and applied on the next Start. At 1x a fix arrives each second;
  the distance per simulated second is mph converted to m/s. Ferrostar's provider
  only densifies geometry, advances one vertex per tick, and supplies no speed,
  so `DebugDriveLocationProvider` first makes uniform path-distance samples and
  wraps the provider. It stamps configured speed and timestamps advancing by
  path travel time, retaining its forward course. A time multiplier compresses
  wall time without multiplying speed or the simulated clock. All controls,
  settings keys and implementation live inside `#if DEBUG`; Release has none.
- **Thresholds.** Step advance: within 30 m of the end of a step, then 5 m
  past it, with fixes worse than 32 m ignored. Arrival: within 30 m.
  Deviation: a fix within 25 m accuracy more than 50 m from every remaining
  step. Reroute throttle: Ferrostar's 5 s and 50 m. They are in one place,
  `NavigationSessionController.navigationConfig`, and the behaviour tests
  use that same value.
- **The reroute callback hops.** Ferrostar calls
  `loadedAlternateRoutes` from its reroute task, off the main queue, unlike
  its other delegate calls. The controller's witness is non-isolated and
  hops to the main actor itself.

### CarPlay

The app is a CarPlay navigation app (entitlement
`com.apple.developer.carplay-maps`, set in `project.yml`). So far the car
shows the driving map: the same route, puck, cameras and following camera as
the phone while guidance runs, and the car's position and the nearby cameras
when it doesn't. While guidance runs the car also has the turn card, lanes, trip
estimates, the voice button and End, and from iOS 27 an options panel for
the avoidance level, the voice mode and End Route. A destination can be picked, its route
choices previewed, the avoidance level changed and guidance started from the
car alone, with the phone's window never opened. The CarPlay Dashboard shows
the app's map, with two shortcut buttons while no guidance runs, and the
Live Activity has a layout of its own there.

**Scenes.** Info.plist declares a static scene manifest with three roles. The
phone's `UIWindowSceneSessionRoleApplication` entry names no delegate, so
SwiftUI's `WindowGroup` keeps the phone window. The
`CPTemplateApplicationSceneSessionRoleApplication` entry names
`CarPlaySceneDelegate`, and the
`CPTemplateApplicationDashboardSceneSessionRoleApplication` entry names
`CarPlayDashboardSceneDelegate` (see Dashboard below), with
`CPSupportsDashboardNavigationScene` set. Info.plist is a checked-in file
(`GENERATE_INFOPLIST_FILE` is off and `project.yml` has no `info:` block), so
XcodeGen doesn't rewrite it. `UIApplicationSupportsMultipleScenes` is true:
Apple's CarPlay Simulator troubleshooting lists "supports multiple scenes"
as a requirement, and with false UIKit never creates more than one scene, so
the car and the phone couldn't both have one.

True also lets iPad, and any iPhone that offers a second window, open a
second phone window. There is no setting that allows the CarPlay scene while
capping phone windows at one, and SwiftUI's single `Window` scene isn't
available on iOS, so the app supports several phone windows instead of
fighting them. Each phone window builds its own `ContentView` over the same services, which
is safe for reading them, but launch work in the `WindowGroup`'s `.task` ran
per window, and a second window's orphan cleanup ended the Live Activity the
first had started. `AppServices.startLaunchWork()` now runs launch work
once per process (`AppLaunchWork`), whichever scene asks first: the phone's
window when it appears, the CarPlay scene when it connects. Keep screen
awake is still a per-window modifier, last-writer-wins across windows.

**What's shared.** `CarPlaySceneDelegate` builds everything from
`AppServices.shared`, the instances the phone uses, so nothing depends on
the phone's window having been opened. In `templateApplicationScene(_:didConnect:to:)`
it sets the window's root view controller and a `CPMapTemplate` as the root
template before returning, as Apple requires. On disconnect it stops the
feed and the map's display link and drops both.

**The map.** `CarPlayMapViewController` hosts a `NavigationMapController`
with no compass and no touch observer, and draws nothing else: Apple lets a
navigation app's CarPlay window draw only the map, so buttons, turn cards
and alerts belong to templates. Light and dark follow the car
(`CPTemplateApplicationScene.contentStyle` and `contentStyleDidChange`)
through `overrideUserInterfaceStyle`, not the phone.

The car stays in the middle of what's uncovered, and that point must not
move when the buttons or the navigation bar come and go (`CarPlayMapInsets`).
Measured in CarPlay Simulator at the Standard preset (a 425 x 255 point
window at 2x): the window's safe area is the dock on the left (49) plus
either the button column on the right (40) while the navigation bar is
hidden, or the bar on top (44) and nothing on the right while it shows. The
bar appears whenever the driver touches anything, so following the safe area
moved the car 20 points sideways and 22 down on every press. The top inset
is therefore ignored (the bar never reaches the car in the middle), the
column's edge uses the column's width, and the other edges follow the safe
area: the dock now, the guidance cards once guidance runs. The column's
width comes from `CPWindow.mapButtonSafeAreaLayoutGuide`, through an empty
hidden view pinned to it. The guide is a strip above the buttons (x 385,
width 36, its height following the button stack), not the free part of the
map; the first version read it as the free part, which put the car at the
screen's trailing edge. The column runs from the guide's inner edge to the
screen's edge, is measured once per screen size and held, and is 40 points
until measured. A dock on the column's side wider than the column still
counts. These insets become the map view's layout margins, with the safe
area left out of them: MapKit draws the camera's centre in the middle of the
margins and keeps its logo and Legal link inside them. The previous version
made the map larger than the screen instead and grew the margins to rescue
the Legal link; with the safe area still counted, MapKit's centre moved 20
points sideways and 22 down every time the navigation bar showed, while the
puck stayed put, so the map jumped under the puck with every press.

**Feeding it.** `CarPlayMapFeed` builds the snapshot inside
`withObservationTracking`, which registers exactly what the snapshot read;
the first change schedules one rebuild on the main actor, which registers
again. Changes in the same main-actor turn give one rebuild, so the car's map
is fed no more often than SwiftUI feeds the phone's. While guidance runs the
snapshot is `NavigationSnapshot(session:…)` with the master Voice setting
and a six-second reroute notice, as on the phone. Otherwise it is
`NavigationSnapshot.idle(location:cameras:)`: the location manager's latest
fix, off route, with no route or destination unless a trip is previewed.
Both car screens (the main map and the Dashboard) use this feed.

While either car screen is connected the location manager delivers fixes
as it does during guidance (`LocationManager.carScreen(_:connected:)`):
every 10 m, and iOS may not pause them. With the idle settings, 25 m and
auto-pause, iOS paused updates once the car had stood still long enough,
and Core Location never resumes a paused manager by itself; the app
restarted them only on the next fix, which after a pause is a
significant-change event (Apple: 500 m or more, at most every five
minutes). A drive that began after such a pause showed the car where it
had been parked. Connecting a car screen, or starting guidance, now
restarts paused updates, and fixes 10 m apart keep the idle puck's
straight path between fixes within about 3.5 m of a right-angle corner
rather than about 9 m.

Accuracy follows Organic Maps' rule (`LocationAccuracyPolicy`). Apple says
to use `kCLLocationAccuracyBestForNavigation`, which adds sensor data for
navigation, "only while the device is plugged in", so it is asked for only
while the phone is charging or full on the charger and a trip runs or a car
screen is connected; a trip on battery gets `kCLLocationAccuracyBest`;
otherwise the location manager keeps `kCLLocationAccuracyNearestTenMeters`.
`ChargingMonitor` turns on battery monitoring (nothing else reads the
battery) and reports `UIDevice.batteryStateDidChangeNotification`, and the
level is re-applied with every change of charging, trip, car screen or
precise-location permission. Both higher levels need precise location;
with reduced accuracy any other value "has no effect", so the usual level is
kept. Simulated drives don't read Core Location, so they are unaffected.

**Cameras on the car map** follow one rule, which the phone's driving
screen now follows too. The map draws what is in view
(`NavigationMapController`): the cameras in the
visible region plus a margin, clustered into display-only numbered badges
past 600 (`CameraMapContent`, the phone main map's own culling and grid
clustering, factored out so both call it). The set it draws from is the
cameras the phone's map shows (`CarPlayIdleCameras`: the camera store's,
through the same camera-type filter), and while a route is previewed or
guided, every camera fetched along that route as well (`TripPlanner`
fetches along every choice), so the whole route's cameras show when the
overview frames it, not only those near the car. Markers are reconciled
when the region settles (MapKit's region-change callback, which the follow
camera fires every frame), at most once a second and only once the region
has moved past half the drawn margin or the zoom changed by a fifth; the
follow camera at driving speed redraws every few seconds, and nothing is
done per frame. The controller diffs camera annotations by camera ID, and
the feed hands the same combined array back until either part changes:
the store's set changes with every fetch, and rebuilding every marker view
is the annotation churn that once starved the main actor.

The phone's driving screen used to draw only the planner's cameras within
5 km of the car, reconciled each kilometre, on the reasoning that the
follow camera's view is smaller than that. But the driver zooms out and
pans along the route, and then cameras in view were missing and popped in
as the car came within 5 km, and a camera's orange stretch could show with
its marker culled. It now uses the car map's rule and set: every loaded
camera through the camera filter plus the route's
(`DrivingMapCameras`, over the same `CarPlayIdleCameras` and
`CameraUnion` the car's feed uses), drawn for the visible region, with the
region's coverage loaded from the store as the car map loads it (whole-degree
cells, PRIVACY.md's "view one on the map"). No measurement favoured the
5 km rule: the cull is the same once-a-second, threshold-gated work the
car map already does under the same follow camera, and clustering caps the
markers at a zoomed-out view, so no map keeps it.

Markers are styled by relevance to the route shown
(`NavigationSnapshot.cameraMarks`, `CameraMarkerRelevance`). With no route
every marker has its usual look. With a route, its cameras by the
route-count rule keep that look and draw above the rest; other cameras are
drawn at 70% size and 45% opacity, and cameras the car has passed fade to
30% at 85% size. During guidance the marks come from `RouteCameraTracker`;
for a trip preview, from the selected choice's counted cameras, so the
cameras that stand out are the ones in the choice's count. A change of
route or of the passed set restyles the marker views already on the map in
place (opacity and scale on the drawing inside the view, whose own
transform stays the turn against the map's heading, and MapKit's z
priority); new markers are styled when made, as they are turned when made.
Nothing is rebuilt and nothing runs per frame. This applies to the car's
main map and the Dashboard's, and to the phone's driving screen, which is
the same controller fed by the same snapshot builder: its markers include
the planner's corridor cameras off the route, which dim the same way, so the
two screens agree on which cameras matter.

With Settings' "Show Suspected Locations" on, the car's maps also draw the
phone map's suspected-location layer: the same `SuspectedLocationService`
data and the same small yellow dot, below the cameras. One
`CarPlaySuspectedLocations` serves both car maps. It reads the setting when
a car map starts and whenever defaults change, and asks the service for the
file (its week-old cache, else the ALPRWatch download) only once the setting
is on, so the car never fetches what the user hasn't switched on, as
PRIVACY.md says; off empties the layer at once, and a failed load is tried
again the next time a car map starts. Dots are culled with the camera
markers: those in the visible region plus the same margin, at most 300, the
nearest the centre first, diffed by ticket so unchanged dots keep their
annotations. The phone's driving screen doesn't draw them.

Loading follows the view too, as on the phone: each reconcile passes the
region to `CarPlayIdleCameras`, which asks the store for the region's
coverage area (the phone's: scaled with the span, at least the fetch radius
and at most 40 km, so at most four whole-degree cells around the centre),
one request at a time with the newest region waiting, and asks again ten
seconds after one that left cells unloaded. The car's surroundings are also
asked for every kilometre, within the fetch radius, as proximity detection
asks for them on every fix; the store fetches only cells it hasn't loaded.
The kilometre counts from the last request that left the area loaded: one
the store dropped (its five-second floor) or that failed is
retried from the car's position ten seconds later. The
map draws a puck
without a route already; it now removes the destination pin when a snapshot
has none, since the car keeps one map across trips, and hides the puck until
the first fix.

**Map buttons.** As in Apple Maps and Google Maps on CarPlay: zoom in, zoom
out, an orientation (compass) button and pan while following; recenter in
the compass's place once the map has moved; and in panning mode only the
two zoom buttons. The template shows the first four of `mapButtons`, hidden
or not, so the array is replaced for each state. They stay on screen
(`hidesButtonsWithNavigationBar` is off; by default they vanish with the
navigation bar after a few idle seconds). The system gives panning mode no
way out: `CPMapTemplate.h` requires the app to put one in the navigation
bar, so a trailing "Done" calls `dismissPanningInterface`, and the bar stops
auto-hiding while panning and while the map is being dragged.

**Orientation.** Heading-up is the 3D view that turns with the car, pitched
45 degrees; north-up is flat with north at the top, and the puck turns
instead of the map. The compass button toggles them and shows the current
mode (`location.north.line.fill` for north-up, `safari` for heading-up);
recenter, and the 0.8-second blend into following, go to the current mode.
The choice is saved under `NavigationMapOrientation.storageKey`. The phone's
driving screen doesn't read it yet and stays heading-up. A two-finger turn
in north-up leaves following, like every other gesture, and turns the map;
recenter goes back to north-up.

**Arrows.** As Mapbox Navigation does on CarPlay: one press moves the map by
the ground distance from the focus to a point half the smaller visible side
below it (about 135 m at the 450 m camera on the Standard screen), along the
camera's heading plus 0, 90, 180 or 270 degrees. Every arrow covers the same
ground in the direction it points, and opposite presses cancel. Organic Maps
moves a tenth of the view per press instead, which is about 25 points here;
the larger step needs fewer presses, and holding an arrow
(`panBeganWith`/`panEndedWith`) moves the map steadily at one step's ground a
second for fine movement. Quick presses add up from the camera an animation
is heading for. Right shows what is to the right.

**Touch.** Cars with touchscreens move the map through the template's
gesture callbacks (the window itself gets no touches). A drag update is the
movement since the last update, as Organic Maps and Mapbox apply it and as
logged from a real drag (small values that change sign); treating them as
totals from the start made the map jiggle around where the drag began. Each
update moves the centre by the difference between the ground under the
focus and under the focus minus the movement, through MapKit's projection,
so the map stays under the finger when tilted and turned. Nothing glides on
after release, as in both apps. From iOS 26 there are also pinch, double tap
and two-finger double tap (the point between the fingers stays put),
two-finger turn and two-finger slide to tilt, up to 60 degrees. A real turn
logged rotation growing steadily from the start, so rotation is a total and
is applied from the camera at the gesture's start; pinch scale is treated
the same way and is still to confirm from a real pinch. Debug builds log
every report (`carplay.gesture`). Every control and gesture leaves follow
mode, as a pinch does on the phone, and recenter brings it back. Zoom keeps
the point at the focus (the car, if it was following) where it is.

The heading-up follow camera is the phone's: 450 m and up with speed, pitch 45°. MapKit
fixes the vertical field of view, so the same distance shows the same ground
ahead on a 240-point-tall car screen as on the phone, at about 1 m per point
instead of 0.3. That keeps the look-ahead the speed curve was tuned for, so
the constants are unchanged.

**Guidance.** `CarPlayGuidanceSession` follows `NavigationSessionController`
the way the map feed does (`withObservationTracking`), so it doesn't matter
which screen started the trip: when guidance becomes active it starts a
`CPNavigationSession` with a `CPTrip` for the route (at connect, if the trip
was already running), and when guidance ends it calls `finishTrip` after an
arrival or `cancelTrip` otherwise. End on the car stops guidance at once,
as End does on the phone, and `mapTemplateDidCancelNavigation` (the car's
own navigation taking over) stops it too, as Apple requires. Which of
begin, reroute, pause, resume, update, finish and cancel to do is decided by
the pure `CarPlayGuidanceMachine` from the controller's state and the car's,
comparing routes by point count, step count and length rather than whole.

The patterns are other apps', named where they come from:

- One `CPManeuver` per route step, built when a route is installed and
  all added to the session with their lane guidance for the instrument
  cluster (CoMaps), in route order as `CPNavigationSession.h` requires: each
  step's maneuver, then its lane-strip maneuver, which carries the same
  maneuver type, junction and traffic side so a cluster doesn't show an
  unknown turn. Images are drawn for the current step and the three after
  it, not the whole route at once. Valhalla puts the upcoming maneuver in the current
  step's banner, so step `i`'s maneuver has step `i`'s length and duration
  as its `initialTravelEstimates`, set once; CarPlay counts down from them
  (Ferrostar's `CarPlayModels`).
- The card is set only when what it shows changes (Ferrostar): the current
  step's maneuver, then the lane strip, then the next maneuver when it comes
  soon. "Soon" is the line the phone's spoken countdown draws: a step shorter
  than the last countdown distance (a quarter mile, or 200 m in metric) gets
  no countdown of its own (`CarPlayGuidance.isClose`).
- Instruction variants longest first, as Apple's guide shows ("Turn Right on
  Solar Circle" … "Turn Right"): the action joined to the banner text, the
  banner text (the phone card's text), then the action alone. With an exit
  number an attributed variant adds an exit badge; `highwayExitLabel` gets
  "Exit 12B". The arrow is the phone's SF Symbol, drawn as a light/dark
  `UIImageAsset` as `CPManeuver.h` asks.
- Lanes go in the second slot as a 120 x 18 point strip with no text and the
  symbol-only style (Apple's guide; CoMaps' strip, preferred lanes bright,
  others dimmed), plus `CPLaneGuidance`/`CPLane` for the cluster. Valhalla
  only sometimes emits lanes in its OSRM banners: a local query found lane
  data at most intersections but a lane banner on one step in ten, so the
  strip is often absent where the road has lanes.
- Cluster metadata is on (`mapTemplateShouldProvideNavigationMetadata`):
  maneuver type, junction type, traffic side, the road after the maneuver,
  the current road name and the maneuver state, continue → initial →
  prepare → execute as Apple's guide orders them: continue until the
  phone's first spoken countdown for the step (2 km when it has none),
  prepare within 500 m and execute within 50 m (Organic Maps).
- Step and trip estimates go out only when what they display changes
  (Apple: "only when significant changes occur"), in the app's units with
  Ferrostar's rounding. Non-finite and negative values become 0; trip time
  is at least 60 seconds so it never reads 0 min (Mapbox). The step
  estimate goes to the maneuver on the card for that state, and only from
  updates that carry a banner: Ferrostar drops the banner while the car is
  completely off the route, because the distance it still reports is
  measured from the car's projection onto a road it has left, and the Live
  Activity's turn distance only updates with a banner. Without that rule the
  car's card counted down while the Live Activity held its last distance
  (`DashboardTurnDistanceTests`).
- From iOS 27 the trip estimates also carry the cameras left on the route
  (`RouteCameraTracker`, the route card's rule): a custom `CPRouteDetail`
  with the app's camera symbol (`video.fill`) and "3 cameras", "1 camera" or
  "No cameras", the symbol tinted system red while any are ahead (the header
  asks for a dynamic colour; without one the label colour is used). It goes
  only with the trip estimates, not a maneuver's, and is sent again when the
  count changes as well as when the time or distance shown does; until the
  route's cameras are known the estimates carry no detail. `CPRouteDetail.h`
  says the system may show custom details in fewer places than its own kinds
  and chooses what fits, so where it appears is CarPlay's layout. iOS 26 is
  unchanged.
- Reroute: `pauseTrip(for: .rerouting)` while Ferrostar reroutes, then
  `resumeTrip(updatedRouteSegments:currentSegment:rerouteReason:)` with the
  new route's maneuvers (reason `.missedTurn`, or `.alternateRoute` after a
  level picked in the options panel; iOS 26.4 and later; `resumeTrip(updatedRouteInformation:)`
  before, whose route information needs a lane guidance even when empty, as
  Organic Maps found). The segment is only passed to resume, never added
  with `addRouteSegments`, and carries no coordinates; route sharing is
  opted into through `mapTemplateShouldProvideRouteSharing`, which the app
  doesn't implement. Trips use waypoints from iOS 26.4, with the
  `nameVariants` initialiser only from 27.0 (the 26.4 and 26.5 runtimes'
  CarPlay binaries lack it), and map items before 26.4.
- Arrival: Organic Maps' navigation alert naming the destination
  ("Arrived at …", then "Arrived"), with Done, and the map back to
  browsing; shown through `CarPlayNavigationAlerts` (below). The subtitle is
  the phone's arrival card (`TripSummary`) in its words and numbers,
  longest variant first: "3 cameras could see you · 12 avoided · 2 reroutes
  · 24 min · 18 mi", then fewer facts down to the cameras alone. Avoided and
  reroutes are left out when there were none, and the card's per-type
  breakdown stays on the phone. The camera wording is the card's own
  (`TripSummary.camerasHeadline`, `avoidedText`), so the two can't differ.
- Maneuvers show as banners over other apps (`shouldShowNotificationFor`,
  `shouldUpdateNotificationFor`); the lane strip doesn't.
- The guidance card and trip estimates are white and light by day, black
  and dark by night, following the car's `contentStyle` (Mapbox's defaults).

During guidance the bar is the voice button (leading) and End (trailing).
The voice button is the phone's, the same per-trip state, so both screens
agree: all prompts, camera warnings only, muted, as CoMaps cycles them; with
the master Voice switch off it shows silence and is disabled, as on the
phone. The map buttons are Apple Maps'
guidance set: zoom in, zoom out, the detailed/overview toggle and pan;
recenter (Resume) replaces the toggle once the map has moved, and returns
to the detailed view. Detailed is the heading-up 3D follow camera whatever
the browsing orientation is; the overview (`NavigationMapController.framing`)
is north-up and flat, framing the rest of the route and the car, and moves
only when that frame changes by a tenth. The phone never sets the overview.

**Options during guidance (iOS 27).** The ellipsis on the trip estimates
opens the session's `optionsPanel`, a `CPMapPanel` built by
`CarPlayGuidanceOptions` with eight list items, inside Apple's twelve:

- Camera Avoidance: Low, Balanced, High, Max, the trip's level ticked.
  Another level closes the panel and reroutes the trip from where the car
  is at that level (`NavigationSessionController.setAvoidanceLevel`, under
  Turn-by-turn navigation), storing it where the phone's slider keeps it,
  so the next preview starts there too. The car pauses for the reroute and
  resumes with the new route as for any reroute, with the same chime.
  The trip's level picked again does nothing.
- Voice: All Prompts, Camera Warnings Only, Muted, the voice button's
  state ticked (`setVoiceMode`); the panel stays open and the tick moves.
  The voice buttons on both screens show the same state and carry on
  cycling from it. With the master Voice switch off the rows are disabled
  and none is ticked, as the button is.
- End Route: as End in the bar.

When the level or voice state changes, whichever screen changed it, the
session is given a new panel with the ticks moved. Replacing the sections
of the panel already assigned isn't enough: the session passes that on
(`updateOptionsPanel:`, logged from the session in a test), but on the car
reopening the panel still showed the ticks it was first given. Assigning a
panel (`setOptionsPanel:`) is what CarPlay shows at the start of every
trip, so every change is assigned that way, and again after a reroute's
resume in case the car reset the trip's panel. The old panel's sections
are changed first as well, in case it is open (`CPMapPanel.h`: a panel on
screen follows its sections). Items are `CPListItem`s
wrapped in `CPMapPanelItem(listItem:)`; their handlers call the completion
at once and run the choice through `CarPlayMain`, as CarPlay names no
thread for them. On iOS 26 there is no options panel and nothing else
changes.

**Camera warnings.** `CarPlayCameraAlerts` puts a `CPNavigationAlert` on
the map template, browsing or guiding, whenever the phone's banner moves to
a new camera (`ProximityAlertEngine.activeAlert`). That event already
applies Alert Mode, the alert radius with its hysteresis and the camera-type
filter, and runs from `ProximityMonitor` with no view, so the car warns on a
CarPlay-only launch with the phone locked. The title names the camera and
where it is ("Flock camera on the right", then "Flock camera" where space is
short), the subtitle the distance rounded like the turn card and how many
others are near; Dismiss closes it, and it goes after eight seconds
(CarPlay's minimum is five). Unlike the banner, "Enable Alerts" off
silences it, because it pops up over the map and over other apps as a
CarPlay notification, which is what that switch governs for notifications
and speech; and a camera warned about in the last minute (counted from
when its warning was on screen) isn't warned about again, like the entry
haptic. With another app on the car's screen, `shouldShowNotificationFor`
lets every navigation alert through as a banner. The spoken warning is
unchanged: its own "can see us" rule, through the app's voice system and
its `.voicePrompt` audio session, which CarPlay routes to the car; the
voice button's "camera warnings only" keeps it. If location access is
denied or restricted the car says "Location is off". None of the car's
text asks the driver to use the phone or open Settings (Apple's guideline
2).

**Navigation alerts have one owner.** CarPlay shows one navigation alert at
a time and ignores a new one while one is up (`CPMapTemplate.h`), so
changing it is dismiss, wait for CarPlay, present. Guidance and camera
warnings first did that each on their own and could interleave: a camera
warning could dismiss the arrival for good, and a stale arrival record made
the next trip dismiss a camera warning. `CarPlayNavigationAlerts` now owns
the template's alerts. Guidance and camera warnings say what they want up,
and it runs one dismiss-and-present at a time towards the one that should
show:

- A camera warning shows over anything: it is about the next few seconds
  of driving. A newer camera updates the warning already on screen
  (`updateTitleVariants(_:subtitleVariants:)`) instead of flashing it out
  and in. Whether CarPlay restarts the eight seconds on an update isn't
  documented. The warning carries no image so an update never leaves the
  previous camera's icon behind.
- The arrival shows when no camera warning does. A camera warning dismisses
  it for the moment; when the warning goes, the arrival comes back while
  the trip is still in its arrived state (the summary not yet dismissed,
  no new trip, Done not pressed).
- "Location is off" shows only when neither does, waits its turn, and once
  the driver has seen and dismissed it, doesn't come back until access
  changes again.

An alert the driver dismissed, or that timed out, is no longer wanted; one
the owner dismissed to make way stays wanted. If CarPlay hasn't confirmed a
dismissal after three seconds, the owner stops waiting and carries on if
the template is clear. It never presents over an alert it didn't put up.

**Destination and trip preview.** `CarPlayTripFlow` is a view of
`TripPlanner` and `NavigationSessionController`, followed by observation
like the map feed, so whichever screen asks, the car shows the same trip:
planning started on the phone shows Routing… on the car and its plan
becomes the car's trip preview. A plan guidance has been asked for is not
offered again, so the car goes back to browsing after the trip. The
pure `CarPlayTripPhase` decides the state; the bar for each is:

- Browsing: a Destination (magnifying glass) button, leading. It pushes
  the Destination list (`CarPlayDestinations`): Search, the nearby
  categories, then recents, cut to `CPListTemplate.maximumItemCount` and to
  12 while the car limits lists (CoMaps found a car that reports 24 while
  limiting). Search is disabled while the car limits the keyboard, and the
  list rebuilds when `CPSessionConfiguration` reports a change. Search is
  `CPSearchTemplate` over the planner's completer: each request's handler
  waits until `TripPlanner.completionsQuery` says the results answer that
  text, or four seconds, and a newer request answers the older one, so
  every handler is called once. A category pushes its list at once with a
  spinner and fills it only if it is still on the stack. Depth is at most
  three of Apple's five.
- Picking a place pops to the map and plans; the bar is Cancel (which
  resets the planner) and a disabled Routing… status, as OsmAnd shows
  route calculation. The routing chime plays and a "Finding a route"
  screen covers the map (`CarPlayRoutingSpinner`): a list template with no
  items, so CarPlay draws its spinner (`showsSpinnerWhileEmpty`, iOS 18.4),
  the destination as its title, what the planner is doing underneath, and
  Cancel. In the iOS 27.2 headers no other template or panel offers a
  spinner, and navigation alerts belong to `CarPlayNavigationAlerts`. It is
  pushed only over the bare map, popped when planning ends, and Back leaves
  it without cancelling.
- Previewing: `showTripPreviews` with one trip of up to three
  `CPRouteChoice`s from `TripPlanner.routeChoices`, Go, More Routes and
  Overview. Each fact appears once (`CPTrip.h` lays a choice out as a
  title, a detail and a line shown while selected, next to the trip's own
  time and distance): the title is time and cameras ("19 min · 3 cameras"),
  the detail distance and main road ("12.5 mi · via Main St") for the pick
  and the comparison ("8 min faster · 3 more cameras") for an alternative,
  and the selected line distance and road. The text is the same on every
  iOS version: from iOS 27 each choice also carries its own travel
  estimates, but the owner wants time and cameras in every choice's title
  rather than left to whatever CarPlay draws from those. The title has one
  variant, as a shorter one would drop one of its two facts; the detail and
  selected line fall back to the distance or comparison alone. A camera
  `CPRouteDetail` would only repeat the title and isn't used. Camera counts follow the user's camera filter as
  the phone's Cameras stat does. The selected choice is drawn by the map feed
  as map content (`CarPlayPreviewRoute`), north-up in the guidance overview
  framing the route; `selectedPreviewFor` redraws. The bar is Avoidance
  (leading), which lists the four levels with the current one ticked and
  stores the choice where the phone's slider does, replanning if it
  changed, and Cancel (trailing).
- Go (`startedTrip`) hides the preview and calls `startGuidance(with:)`,
  the phone's path, so `NavigationSessionController` runs and
  `CarPlayGuidanceSession` starts the car's navigation session once the
  route is ready. Until then the bar shows a disabled Starting….
- Failures are alerts stating the condition ("No route found", "Offline
  routing data isn't downloaded for this area"), never the phone's
  sentences, with Try Again only where asking again can help (no location
  yet, a one-off engine failure) (`CarPlayTripText`). A failed start is
  read by the controller's start count (`startError` stays until the next
  start, so an error alone may be an earlier attempt's), and its Try Again
  starts guidance on the same route again rather than replanning. They are modal
  `CPAlertTemplate`s presented over the templates, not navigation alerts, so
  they never dismiss or hold back a camera warning; one replaces only an
  earlier trip alert, and is skipped if anything else is presented.

**Lifecycle with two scenes.** With a scene-based app, `UIApplication`'s
active and background notifications describe the app as a whole, and
`applicationState` reports its most active scene. While the car's scene is
in the foreground the app doesn't enter the background when the phone
locks, so `AppDelegate`'s speech transitions and `LocalValhallaEngine`'s
background teardown don't run, and code that asks whether the app is active
is told yes. SwiftUI's `scenePhase` is still the phone window's own.

What follows from that:

- Launch work no longer needs the phone's window. CarPlay can launch the
  app with the phone locked and that window never built, and the window's
  `.task`s used to be the only place the SwiftData camera cache was loaded
  and the Live Activity was started and made to follow tracking.
  `AppLaunchWork` does both once per process, and reads (never requests)
  notification authorisation, so camera notifications go out after a
  CarPlay launch. `AppServices` owns the camera cache's `ModelContainer`,
  and the phone's window is given the same one.
- Location permission prompts wait for the phone's window: the first-run
  screen's Continue buttons the first time, and after that the tabs
  appearing (`LocationManager.allowPrompts()`). Apple doesn't document
  where iOS shows a prompt to an app the car launched on a locked phone,
  and the Always upgrade is shown only once ever, so neither the When In
  Use request nor the Always upgrade is made before the phone's window
  appears. A grant given earlier starts tracking as soon as the location
  manager is built. With access never asked, a CarPlay-only launch has no
  position until the app is opened on the phone.
- Live speech is in the foreground while the phone's window or the car's
  screen is active (`SpeechForeground`): the phone reports `scenePhase`, the
  CarPlay scene its own activation. Before, the phone locking switched
  speech to its background mode (no model load) while the car still showed
  the app. With another app on the car's screen and the phone locked, both
  are inactive and speech is in background mode, as on a locked phone.
- `NotificationManager.willPresent` suppresses camera notifications while
  the app is in the foreground, which includes the car's screen showing it
  with the phone locked. The car's own warning covers that case; with
  another app on the car's screen and the phone locked the app is in the
  background and notifications go out.
- `LocalValhallaEngine` is torn down only when the app as a whole enters
  the background, so not while the car shows the app, and never while
  guidance runs (`keepAliveInBackground`).
- Disconnecting CarPlay stops the car's session (`CarPlayGuidanceSession.stop`)
  without stopping guidance, so the trip carries on on the phone; on
  reconnecting, `CarPlayGuidanceMachine` sees guidance running and an idle
  car and begins the car's session again, as for any connect mid-trip.

- iOS makes the app active while the CarPlay Dashboard shows its map,
  phone locked or not (measured on CarPlay Simulator: `app=active` with only
  the Dashboard scene in the foreground). So the Dashboard counts for
  `SpeechForeground` like the car's main screen, `LocalValhallaEngine`
  isn't torn down while it shows, and camera notifications are suppressed
  as in the foreground; the main scene's `CPNavigationAlert` banner is the
  car's warning then.
- `CPMapTemplateDelegate` is declared main-actor, but CarPlay asks
  `mapTemplate(_:shouldShowNotificationFor:)` from a background XPC queue
  when a trip starts while the main scene is in the background, as it is
  with the Dashboard in front. Swift's main-actor check stopped the app
  there. Swift checks at run time that main-actor code is entered on the
  main thread, and that covers a `@MainActor` delegate's methods and every
  closure written in main-actor code and handed to CarPlay. CarPlay's
  headers name no thread for any handler or completion block, and the one
  thread promise they make (`CARPLAY_TEMPLATE_UI_ACTOR` on the map
  template's delegate) CarPlay broke. So every `CPMapTemplateDelegate`
  method is `nonisolated`, and so is every framework-called closure in
  `CarPlay/` (`@Sendable`): bar, map and Dashboard buttons, list items,
  alert actions, the interface controller's and the navigation alert's
  completions, and the Dashboard's `UIScene.open` completion. The banner
  and display-style questions answer from their arguments alone; the rest
  go through `CarPlayMain.run`, which runs at once on the main thread (taps,
  and nearly every call) and otherwise in a main-actor task.
  `CarPlayOffMainTests` sends the banner questions and the cancel and
  dismissal callbacks as Objective-C messages from a background queue, as
  CarPlay does. Scene lifecycle (`UISceneDelegate`, the template and
  Dashboard scenes' connect and disconnect) stays main-actor: UIKit
  delivers it on the main thread, and the main scene's root template must
  be set before `didConnect` returns. `CPSearchTemplateDelegate` and
  `CPSessionConfigurationDelegate` stay main-actor as their headers
  declare; neither is on the session path that broke.

**Dashboard.** Without a Dashboard scene CarPlay fills the Dashboard's map
card with another navigation app's map (whichever last declared one) and
shows this app's guidance only as a notification banner along the bottom.
`CarPlayDashboardSceneDelegate` puts the app's own map there:
`CarPlayDashboardMapViewController` hosts a second `NavigationMapController`
fed by its own `CarPlayMapFeed` over the same services, so it draws the
same route, puck and cameras as the main car map, by the same camera rule
(every camera in view, clustered, with its region loaded
through `CarPlayMapFeed.visibleRegionChanged`). Both feeds read the one
trip preview route (`CarPlayPreviewRoute.shared`), so a previewed route
shows on the Dashboard too, around the car rather than framed whole. It
has no buttons, gets no touches, and always follows the car heading-up
in the detailed view
(Apple asks the same of an instrument cluster map). Its display link is
made for the Dashboard window's screen, and pauses with the Dashboard
scene, which the controller is told through `hostingScene` because the
Dashboard's plain `UIWindow` has no `windowScene` (the scene isn't a
`UIWindowScene`). Measured at the owner's CarPlay Simulator layout, the
window is the whole map card with no safe-area insets: CarPlay puts the
guidance and the shortcut buttons in a separate card beside it, not over
the map. The Dashboard scene reports no content style, so the map follows
the window's own light or dark traits.

The scene connects and disconnects independently of the main CarPlay
scene, in either order, and CarPlay launches the app for it alone with the
phone locked (seen in the launch log: the Dashboard scene first and the
main scene a few hundred milliseconds later, both in the background). It
therefore asks for `AppServices.startLaunchWork()` itself, and on
disconnect stops its feed and display link and clears its buttons.

During guidance CarPlay draws the maneuvers on the Dashboard itself from
the main scene's `CPNavigationSession` (Apple's guide: "CarPlay
automatically displays maneuver information"); the app draws only the map.
While no guidance runs, `CPDashboardController.shortcutButtons` holds two
buttons (`CarPlayDashboardShortcut`): Destination, which opens the
destination list, and the most recent destination, which plans to it and
shows the trip preview. CarPlay hides them during navigation by itself.

The card is the one thing on the Dashboard the app owns while idle (Live
Activity buttons are turned off in CarPlay), so it carries status
(`CarPlayDashboardCard`). CarPlay draws only each button's icon and title
on this Dashboard and ignores the subtitle, so the Destination button's
title is the camera status; pressing it still opens the destination list.
Its count is the Live Activity's own: `CameraStore.nearbyCameras`, the list
the proximity engine builds on each detection pass from the cameras within
the alert radius (200 m by default), in the alert mode, after the
camera-type filter, and hands the Live Activity as its camera count. The
words are the Live Activity's too (`CameraStatusText`): "3 cameras nearby",
then "3 cameras" for narrow cars; with none in range the alert radius as
Settings' slider shows it, in the chosen units, "None within 650 ft" or
"None within 200 m", then "None nearby"; "Camera alerts paused" with
tracking off; and "Destination" before the first fix, when there is no
status. Naming the radius makes plain that "none" means none that close:
the car map draws cameras further ahead. The subtitle still carries the
same status (and "Search or nearby places" before the first fix) for a car
that shows it. The recent destination's subtitle is its
straight-line distance ("2.1 mi away", in the chosen units), then its
address; nothing is planned to fill it. The card follows recents,
tracking, the fix and the in-range list through observation
(`CarPlayDashboardCardFeed`), the alert radius among them, but replaces `shortcutButtons`, which swaps
the whole card, only when what it shows changes, and then no more than
every 2 seconds for a camera or button change and every 30 seconds for a
distance alone (`CarPlayDashboardRefresh`). Distances are rounded to a
tenth below ten miles or kilometres and to whole ones above, so they
change seldom. It stops on disconnect.

`CPDashboardButton` lets the app set only the title and subtitle variants
(CarPlay picks the longest that fits) and one image of at most 30 x 30
points, not animated. The card's background, the fonts, the text colour
and the layout are CarPlay's. The images are drawn in the app's look
(`CarPlayManeuverImages.dashboardButton`): the glyph in the app's teal,
darker on a light card, and, while a camera is in range, the phone map's
camera marker (a white ring around the kind's colour) on the Destination
button. They are light and dark variants of one image asset; CarPlay chose
the variant for the card in the captures (the Dashboard scene reports no
content style of its own).

A button can't show a template: the Dashboard scene has no interface
controller. Apple documents no call for this; Organic Maps and OsmAnd open a
URL in the app's own scheme from the Dashboard scene
(`UIScene.open(_:options:completionHandler:)`), which brings the main CarPlay
screen forward. The app registers its bundle identifier as its URL scheme
(`CFBundleURLTypes`) and opens `io.vws.app.flckd://carplay`. The URL names no
place: the press waits in memory (`CarPlayShortcutRequests`) and the main
scene runs it when the URL arrives, when it becomes active, or when it
connects, whichever comes first, and only while browsing; a press nobody
takes lapses after 20 seconds. The phone's SwiftUI window ignores the URL
if anything else opens it.

**Live Activity in CarPlay.** CarPlay (iOS 26 and later) shows Live
Activities on the Dashboard in the small activity family, the size Apple
Watch's Smart Stack uses (Apple lists 240 x 78, 240 x 100 and 170 x 78
points); without it CarPlay joins the Dynamic Island's compact leading and
trailing views, which here were an arrow and a distance. The widget
declares `.supplementalActivityFamilies([.small])` and draws two rows for
it: the cameras near and the distance to the nearest, then the next turn
with its distance and the arrival time (or "Scanning"/"Paused" without a
trip). Cameras come first because CarPlay already shows the turn itself
on the Dashboard. It draws the nearest camera as the phone map's marker
and the turn arrow in the app's teal, on the app's navy. CarPlay turns off
buttons in it, so it has none. With no camera in range every layout that
said so (this one's "No cameras", the lock screen's and the navigating
camera row's "No cameras in range") names the alert radius instead, "None
within 650 ft", from an optional `alertRadiusMeters` in the payload, which
the proximity engine sends with each camera update (the radius it counted
within) and the manager sets when it requests an activity. A payload from
an older build has no radius and keeps the old words. Where CarPlay places the card, and any guidance
banner it draws over it, are CarPlay's layout, not the app's.

The two turn distances on the Dashboard, CarPlay's maneuver card and this
card, come from the same Ferrostar updates and round the same way
(`MKDistanceFormatter` and Ferrostar's rounding agree for imperial
distances). The Live Activity's turn update is throttled on the text it
draws, so it changes on the same fix as CarPlay's card; metre buckets had
it lag by up to 50 m. After a reroute the spinner stays until Ferrostar's
first instruction on the new route, rather than going away with the old
route's turn still in the payload (`NavigationActivityFeed`).

**Not built yet.** The instrument cluster scene. The app already provides
the cluster and head-up display's metadata
(`mapTemplateShouldProvideNavigationMetadata`).

Debug builds log the launch order under unified logging category `launch`
(`CarPlayLaunchLog`): `App.init`, `AppServices`, `didFinishLaunching`, every
scene's connection and activation changes, the app-wide notifications, the
car window's screen, the car map's layout (bounds, safe area, button
guide, insets, map frame) whenever it changes, and the same for the
Dashboard's map (`carplay.dashboard.*`, with each shortcut press by kind
only). The same lines go to
`Library/Caches/carplay-launch.log` in the app's container, because an app
the car launched on a locked phone has no console:
`xcrun devicectl device copy from --domain-type appDataContainer
--domain-identifier io.vws.app.flckd --source Library/Caches/carplay-launch.log`.
Posting the Darwin notification `io.vws.app.flckd.debug.carPlayButtonScript`
(`xcrun devicectl device notification post --name …`) runs a scripted
sequence through the CarPlay delegate every six seconds (compass, zoom,
recenter, three arrows each way, a drag, a held arrow), logging the camera
as metre offsets from where it started, so behaviour can be checked from
car-screen captures without touching the car. Four more names do the same
for guidance: `carPlayStartDrive` plans to a synthetic point 2 km from the
current fix (trying four bearings) and starts guidance, `carPlayGuidanceScript`
presses the voice button through its three states, the overview and back, two arrows and
Resume, `carPlayEndGuidance` presses End, and `carPlaySimulateScript` opens
the Simulate list and presses its switch. Debug builds also have the phone
route card's "Simulate drive" box on the car: a leading "Simulate" bar
button while not navigating opens a list with the switch and the speed and
time rows, reading and writing the same controller flag and UserDefaults
keys as the phone (`CarPlaySimulateMenu`). The iOS Simulator can't show a CarPlay
screen, so the launch argument `-carPlayPreview` replaces the phone's window
with the CarPlay map controller at each of Apple's four CarPlay Simulator
presets, with the dock and button column simulated and the same button
actions on a timer (`CarPlayPreview`). It holds fixed labels, scene roles,
states and sizes only, and is compiled out of Release.

### Routing diagnostics are debug-only, and enforced

Four files measure how long route planning takes: a per-plan record, a store
with session statistics and a JSON export, a probe that replans on a timer
while driving, and an on-screen HUD. They answered whether a reroute can
finish fast enough to be useful to a moving car.

They never ship. Everything is inside `#if DEBUG`, so Release builds, which
is what Archive and TestFlight use, don't contain them. A Release build phase
then checks the binary for a sentinel string and fails if it finds one,
because verifying the artefact is worth more than trusting that the source is
still guarded.

The export holds no coordinates, but it isn't anonymous: pack size resolves
to a state against the public tile manifest, and timestamps with speed and
remaining distance describe a trip. Acceptable for a development device,
which is the only place it exists. See [AGENTS.md](AGENTS.md).

### The camera cache is a feature, not an optimisation

Fetched cameras are stored with SwiftData, in a container `AppServices`
owns so a CarPlay launch loads it too. On launch the cached set loads
immediately while a fresh fetch runs behind it, so the app is useful with no
signal, and proximity alerts keep working when Overpass is unreachable. For
a warning app that matters more than freshness.

---

## Building

Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
cd ios
cp Example.xcconfig Local.xcconfig   # put your own Team ID in it
xcodegen generate
open YoureFlocked.xcodeproj
```

Run `xcodegen generate` after a fresh clone and after every change to
`project.yml`. Signing identity comes from the gitignored `Local.xcconfig`,
so the tracked project carries no Team ID.

To test proximity alerts without driving around, use Xcode's
**Debug → Simulate Location**. Location simulation is already enabled in the
scheme. To test turn-by-turn without driving, Debug builds have a
**Simulate drive** toggle under the route card that replays the planned
route. Don't commit GPX files or coordinates that correspond to real
places; see [AGENTS.md](AGENTS.md).

---

## Roadmap

**Working**

- MVVM scaffold
- National speed-camera file from the tile server; Overpass by grid cell as
  the fallback, plus DeFlock CDN tiles
- Camera model with full OSM tag parsing
- Map with camera markers
- Distance-based proximity alerts and local notifications
- Settings: alert radius, filters, data sources, units, haptics
- Route planner with progressive camera avoidance and scoring
- On-device routing with downloadable region packs and a configurable tile
  server
- Field-of-view cones for cameras that record a `direction`: drawn on the
  map, offered as an "in field of view" alert mode, and used as wedge-shaped
  exclusion zones when routing
- Live Activity on the lock screen
- Turn-by-turn guidance on the on-device engine: banner, spoken prompts, the
  next turn on the lock screen, camera-avoiding reroutes, an arrival summary
- CarPlay: the driving map, destination search, trip preview and Go, guidance
  options, and a Dashboard card

**Next**

- Verify the SwiftData cache under real use; it's wired up, not proven
- Measure real pack sizes with a full server build
- App icon and launch screen polish

**Later**

- Sign in to OpenStreetMap and submit cameras from the app (OAuth2, API v0.6)
- Edit and delete existing camera nodes, with changeset handling
- Android: Kotlin, Compose, Room

---

## Reference projects

| Project | Notes |
|---|---|
| [DeFlock Web](https://github.com/FoggedLens/deflock) | Vue 3 web app, MIT |
| [DeFlock App](https://github.com/FoggedLens/deflock-app) | Flutter mobile app, AGPL-3.0 |
| [EFF Atlas of Surveillance](https://atlasofsurveillance.org) | Agency-level data |
| [ALPRWatch](https://alprwatch.org) | Suspected locations from permits |
| [OSM surveillance wiki](https://wiki.openstreetmap.org/wiki/Tag:man_made=surveillance) | Tag documentation |
| [Overpass Turbo](https://overpass-turbo.eu) | Test queries interactively |

---

## Code standards

**Swift**

- `@Observable`, not `ObservableObject` + `@Published`
- `actor` for services that do async work; the Valhalla engine is the one
  exception and uses a serial `DispatchQueue` because its calls block
- SwiftData `@Model` for persistence, not Core Data
- The iOS 17 `Map(position:)` API, not the deprecated `Map(coordinateRegion:)`
- Don't swallow errors with a bare `try?`. Log or propagate.
- Models are `Codable`, `Hashable`, `Identifiable` by default

**Everywhere**

- No API keys in source. Use `.xcconfig` or build settings.
- Send the `FLCKD/1.0 (iOS; +https://flckd.app)` User-Agent on every
  request.
- Respect Overpass rate limits.
- Location data stays on the device. No analytics, no tracking, no
  telemetry.
- If a change adds a network call, changes what is sent, or adds a
  dependency, update [PRIVACY.md](PRIVACY.md) in the same commit.

### Exposure counts and locked speech diagnostics

Camera speech and trip counts use CameraObservability.RouteExposure windows,
after the user's camera-type filter. The route card's Cameras stat and
CarPlay's route choices count a planned route differently
(`RouteCameraCount`, via `TripPlanner.camerasAlong`): a camera counts when the
route passes within 35 m of it inside its view wedge, or within 35 m when it
has no usable direction. The speech rule also needs the car to travel along
the road the camera watches, so it rejects a route that drives straight
across a camera's view at an intersection; used for route counts, that let a
faster route through several intersection cameras read "No cameras" beside
the planner's detour around them, while the map drew those cameras on its
line. A route count must agree with what is drawn, and a prompt should name
only a camera that photographs the car, so the two rules differ on purpose.
The planner keeps scoring any camera within 35 m of a candidate, regardless
of facing unless FOV avoidance is on, so avoidance stays conservative and
planning cost is unchanged; the route count differs from it only by leaving
out cameras that face away from the route. Physical exclusion polygons keep
their original full-circle behavior. Trip counts mean unique cameras whose
observable window the car actually traversed, not the nearest camera inside a
200 m banner radius. Navigation has its own tally (including ALPR/speed/other),
while the map trip tally uses the same rule and the course-based predicate when
not navigating. Banners, haptics, notifications and Live Activity camera fields
retain their radius/Alert mode behavior. A planned count is a forecast: leaving
the route, disabled speech or ending early can legitimately change actual or
spoken totals. Exposure remains a geometric estimate, not proof of line of sight.

**The active route's cameras.** What the car shows about the route being
driven uses the route-count rule too, so it agrees with the route card and
the route choices it was picked from. `RouteCameraTracker`, owned by
`NavigationSessionController`, builds a `RouteCameraProgress` off the main
actor at start and on every accepted reroute: each camera the route passes
within 35 m of inside its view, after the camera filter, with the stretches
of the route it can see (`RouteCameraCount.stretches`, the same samples as
`counts`, so a camera has a stretch exactly when it counts). The cameras are
the trip's planning set plus the camera store's, as camera speech uses; a
fetch or a filter change is noticed on the next fix (the store's array is
compared by buffer while unchanged) and the set is rebuilt, keeping how far
the car has come. On each fix the controller passes the distance driven
along the route, the figure speech uses (geometry up to the current step's
end less Ferrostar's distance to the maneuver), and the progress moves an
index over the cameras sorted by where their last stretch ends: a camera is
passed once the car is beyond it, and ahead until then, including while it
can see the car. Distance only grows, so a fix projected a few metres back
doesn't un-pass a camera, and nothing is passed off the route, where
Ferrostar measures from a road the car has left. The tracker publishes the
route's cameras and those passed, and the count ahead, only when one
changes, so screens that follow it redraw when a camera is passed, not on
every fix. After a reroute it keeps publishing the previous route's until
the new route's build lands, so the markers and the car's camera detail
don't blink out on every reroute.

Navigation seeds exposure with the planner's corridor cameras and merges nearby
updates without discarding the seed. Per-route DEBUG camera diagnostics use
ordinals along the route, never OSM IDs or coordinates: exposed, eligibility,
entry/pass requested, played/skipped, and route-ended-before-entry. Nearby but
not exposed is a separate count. These append to session JSONL and unified log;
the HUD shows exposed/spoken unique ordinals. IDs and coordinates stay in memory.

Loaded speech renders are not cancelled by an inactive transition. The opening
owns the audio queue until completion; schedule updates wait rather than create
an already-expiring direction behind it. Fixed camera sentences use their own
bounded cache so a protected named-guidance window cannot starve them, and an
on-demand camera request moves ahead of ordinary render-ahead. Continue-distance
rounding variants are planned too, because the first fix may enter a step late.
Stored step banners drive both planning and playback, avoiding text-key drift.
The 24-render synthetic length fit is 0.8101 + 0.05352 * characters + 0.35 per
extra sentence, with 0.65 seconds of safety margin. The existing field timeline
has no text lengths, so it cannot validate prediction error; new DEBUG render
rows include only counts/prediction, never text, for a future measured comparison.
