# Privacy Policy — FLCKD (You're Flocked)

**Last updated:** 2026-12-23

FLCKD warns you when you're near surveillance cameras. This document
describes what the code actually does, including the parts that aren't
flattering.

Everything here can be checked against this repository. If you find a
mismatch between this document and the source, the source is what's true.
Please open an issue.

---

## Summary

- There is no account, no sign-up, and no user identifier.
- There is no analytics, no telemetry, no crash reporting, and no
  advertising.
- Routing happens on your device. There is no routing server, so no server
  is ever handed your start point and destination to plan between.
- Turn-by-turn directions happen on your device too. Easton and Harper are
  generated live by the bundled Phonon model; Eric and Jessica are bundled
  recordings. A live voice that is not ready is skipped, never replaced by
  a recording. No speech download or
  network synthesis occurs. A reroute runs the same on-device planner.
- No location history is written to disk. Apart from Apple's map tiles for
  the area on screen, your position leaves the device in one case only: a
  place search. Searching asks Apple for places around you, so it sends an
  area centred on where you are (see the table below). Nothing else sends a
  position. Speed and red-light cameras come from one national file that is
  downloaded with your routing region and is the same for everyone. Other
  camera data, and speed cameras before you have a region, is requested by
  whole-degree grid cell (about 111 km by 85 km), so the most a camera-data
  server learns is which cell you are in, and when you come within a few
  kilometres of the next one.
- The routing map packs are static files in a Cloudflare R2 bucket. There is
  no server of mine in the path, so nothing of mine sees or logs the
  request. Cloudflare does see your IP address and which pack you fetched,
  under its own policy.

The app is not fully offline. It still asks DeFlock for ALPR data,
OpenStreetMap's servers for camera data when it has no other source, and
Apple for map imagery and place search. Camera requests name a fixed tile or
grid cell, never a position. The table below says exactly what.

---

## How routing works

The route planner runs entirely on your phone.

You download map data for a region you choose, a state-sized pack. From then
on, planning a route is a calculation over data already in your phone's
storage. No coordinates are sent and no request is made. The route planner
works in airplane mode.

A hosted routing service would have to be told where you are and where
you're going. That's the most sensitive pair of coordinates this app could
produce, and handing it to a third party would undermine the reason the app
exists.

The routing engine is
[`valhalla-mobile`](https://github.com/rallista/valhalla-mobile) (MIT),
compiled into the app. It has no analytics and makes no network calls of its
own: its tile-download setting is left empty, and the engine skips its HTTP
fetcher when that value is empty.

Turn-by-turn guidance is
[Ferrostar](https://github.com/stadiamaps/ferrostar) 0.59.0 (BSD-3-Clause),
a navigation core written in Rust behind a thin Swift layer, also compiled
into the app. It never plans a route itself. The app hands it a route from
the on-device engine, and when you leave that route Ferrostar asks the app's
own route provider for a new one, which runs the same on-device planner
again. Ferrostar's only network code is an adapter for hosted routing APIs,
and this app never constructs one. To make that a fact about the code rather
than about the call graph, the app gives Ferrostar a request loader that
always throws (`NoNetworkRequestLoader`): if guidance ever acquired a network
path, it would fail loudly instead of quietly contacting a server.

Live speech uses [xn-ptts](https://github.com/gradium-ai/xn-ptts) 0.7.1
(MIT OR Apache-2.0) and the Apache-2.0 Phonon 31m English weights, tokenizer
and Easton/Harper voice embeddings. Swift Package Manager fetches the
checksum-pinned PhononCore static library at build time. The development-only
`scripts/voice-model/fetch_phonon.py` downloads and verifies a pinned Core ML
archive, keeps those two voices, and prepares the model bundled in every app
build. Neither tool receives user data. No model download happens on a phone.

The runtime Swift package contains an optional model downloader, which this
app never calls. Its Apple C/Rust synthesis path reads local files and makes
no network calls. The tokenizer can trace its model file path, not input text;
no input-text logging was found in the reviewed Swift/C/Core ML synthesis path.
Upstream errors are not logged or displayed verbatim. Compiled models live in
Application Support, excluded from backup. Rendered prompts and road names
remain in bounded memory and are cleared at trip end. The previous downloaded
speech engine's pack and obsolete preferences are removed locally on launch.
The large pack deletion runs off the main thread. Speech installation and C
model loading also run on a dedicated worker, after current foreground and
cancellation checks; obsolete queued foreground work is rejected. Automatic
warm-up runs only for a selected live voice with the master Voice switch on.

Those three libraries are the third-party runtimes in the binary. Swift Package
Manager also resolves three packages that Ferrostar's map-view products
depend on, `maplibre/swiftui-dsl`, `maplibre-gl-native-distribution` and
`swift-syntax`, because a package's dependencies resolve as a set. The app
links only the `FerrostarCore` product, so none of the three is in the app
and no MapLibre code is present.

The map data comes from a tile server. See
[About the tile server](#about-the-tile-server) for what it learns and how
to run your own.

---

## Turn-by-turn guidance

The app bundles recorded generic voice prompts generated during development
with ElevenLabs (Eric and Jessica). Only generic phrases were sent to that
service, never user, location or route data. The development tools live in
`scripts/voice-prompts/`; they do not run in the app. `scripts/voice-model/`
prepares the public speech model on the developer's Mac, sends no user data,
and does not run in the app.

Starting navigation hands the route you previewed to Ferrostar, on the
phone. It reads your position from the same location manager the proximity
alerts use, snaps it to the route, decides when you've reached a turn, and
decides when you've left the route. None of that leaves the device.

**Reroutes.** If you leave the route, the app plans a new one the way it
planned the first: the progressive-avoidance planner runs on the device
against the downloaded pack, from where you are to the same destination,
with the cameras it knows about for that corridor. Camera data for the
corridor comes through the same tile and grid-cell requests described below,
never through a request built around your position.

**Spoken directions and camera alerts.** Easton and Harper synthesize prompts,
street names and exit numbers on the phone using the model bundled in the app.
The name comes from the turn card and is processed locally. The app renders the
current and next few steps ahead, including while navigating in the background
when the engine/OS permits it. It never loads or compiles a model in the
background. If rendering fails, misses its bounded deadline, exceeds the spoken
length limit, or the phone reaches critical thermal state, that live prompt is
skipped silently. Easton and Harper never switch to Eric or Jessica during a
trip. Serious thermal state still permits rendering. Repeated background misses
open a breaker with a sixty-second single-probe retry; foreground activation
resets it. Choosing Eric or Jessica directly uses the same recorded prompts as
before. No input text or generated audio leaves the
phone; names and PCM are held in memory only and discarded with the trip.
With Eric or Jessica selected, when a direction has no matching recording, Apple's `AVSpeechSynthesizer`
speaks Ferrostar's instruction text on the device using an installed voice.
That text is never sent anywhere. The master Voice switch silences all automatic
speech. Separate switches control directions, traffic lights,
rerouting announcements and camera alerts. Turning directions off does not
silence camera alerts. Camera speech defaults to while navigating; you can also
allow it when not navigating, or disable individual device types. The driving
screen's mute silences all speech for that trip only, without changing Settings.
Each voice has an explicit preview button that works with Voice off; previews
are disabled during navigation and starting a new preview replaces the old one. The
audio session is active only while a prompt is playing, including when the
screen is locked. Decoded generic recordings are cached in memory. Route
text and rendered audio are never written to disk. The speech cache holds only
the upcoming window and generic prompts, and clears at trip end.

Distances default to imperial. Selecting metric switches both displayed and
spoken distances using another set of recordings already bundled in the app.
The unit preference is also included in local Live Activity updates so the
lock screen agrees with the app; no shared App Group or network request is used.

**Traffic lights.** At navigation start and after an accepted reroute, the
app asks the same on-device Valhalla engine for `trace_attributes` along the
route to find traffic-signal nodes. No request leaves the device. The result
is held only for the active route and discarded when it changes or navigation
ends. Missing data, errors or a late result leave ordinary distance prompts
in place; the app does not guess where lights are.

**The lock screen.** While you're navigating, the app's Live Activity shows
the next turn above the camera warning. The whole payload is: the number of
cameras nearby, the alert radius they are counted within (your Alert Radius
setting), the distance and bearing to the nearest one and its type,
whether tracking is on, the next maneuver as a small integer, the
instruction text already spoken aloud, the distance to that turn, the
arrival time, and whether a reroute is in progress. No coordinate is in it.
The activity is requested without a push token, so the app updates it
itself rather than through Apple's push service, and it ends with the trip.

**CarPlay.** When the phone is connected to CarPlay, the car's screen shows
the driving map with the nearby cameras, camera warnings, the destination
search and list, trip previews and, during guidance, the turn card. To draw
them the app hands iOS's CarPlay framework, on the phone, your recent
destinations and search results, the trip (your starting point and the
destination with its name), each route choice's time, distance, main road
and camera count, each turn's instruction text, arrow, road names and exit
number, lane arrows, the distance and time to the next turn and to the
destination, and for each camera warning the kind of camera, which side it
is on and how far away it is. CarPlay displays them on the car's screen,
and shows a camera warning as a CarPlay notification while another app is
on it. The map itself is drawn by the app inside the car's window. If the car can show directions in its instrument cluster or
head-up display, CarPlay also sends it the turn type, road names, lanes
and distances; the app opts in to that so the directions appear in front
of the driver. The app does not turn on route sharing or destination
sharing, so the route line and destination are not offered to the car's
own navigation system. Nothing here goes over the network, and what the car
does with what it is shown is up to the car's maker.

**The arrival card.** When you arrive, the app shows how long the trip took,
how far it was, how many cameras could see you and how many reroutes happened.
With a live voice it also says how many prompts Phonon spoke, of how many,
and how many carried a street name.
Those numbers are held in memory while the card is on screen and discarded
when you dismiss it. Nothing is written down.

**Development measurements.** Debug builds can include speech timing rows in
the existing routing metrics export: wall time, foreground/background, success,
error type name only, deadline hit/miss and skips by foreground/background and reason. No input
text, road names or audio are included. Text-free prompt timelines include kind,
application state, request/render times, wait, audio duration, cache hit, breaker
state, a fixed full/number-only/name-free variant label and played/skipped
reason, linked by random local IDs (not text hashes). Shorter live variants are
rendered and cached only in memory, with the same route-window cleanup.
Speech rows append to the same local session JSONL as routing measurements so an
app kill does not lose them; bounded in-memory rows are recovered on launch.
They are mirrored to the device's unified log for manual recovery with log
collect. There is no upload. Fixed labels, random IDs, counts and durations are
public in that DEBUG log; request/render clock values retain default privacy.
Camera diagnostics use only route-local ordinals, stage/reason and aggregate
exposed/nearby-not-exposed counts, never OSM IDs or coordinates. Speech render
rows also include character/word counts and predicted duration, never text.
The DEBUG HUD shows played/skipped totals, last skip reason and exposed/spoken
camera counts. This measurement
code is absent from Release and TestFlight; the existing binary sentinel check
enforces that.

---

## What leaves your device

| Destination | What it receives | When |
|---|---|---|
| **DeFlock CDN**<br>`cdn.deflock.me` | The public camera index, then the 20-degree ALPR data tile or tiles that intersect the grid cell being loaded. A tile name reveals a coarse area, not an exact position. | While the app is open: when a cell is loaded and its tile is missing or out of date |
| **OpenStreetMap Overpass**<br>`overpass.deflock.org`, then `overpass-api.de` if that fails | A fallback only. One whole-degree grid cell, as four integers: for speed cameras until you have downloaded a routing region, and for every camera type while the DeFlock CDN is unavailable. The cell is fixed to the global degree grid, not to you: every phone in the same cell sends the same bytes. The query is sent in the request body, not the URL. | Only in those two cases, the first time you are in a cell or within the fetch radius (5 km by default) of one, view one on the map (the phone's or the car's), or plan a route through one; then not again for that cell for a day. Never if you have a region and DeFlock is up |
| **Apple (MapKit)** | Map tiles for the area you're viewing. When you type a search, on the phone or on the CarPlay screen, the text you type plus, once the app has a location fix, a 50 km square centred on where you are; when you pick a result, which result you picked. For a nearby search (Gas, Food, Coffee, Parking, EV Charging), the category's name, as if typed, plus a square from 4 to 30 km across centred on where you are. | While the map, the route search or the navigation screen is open, and when you search or pick a nearby category, on the phone or on the CarPlay screen |
| **Tile server**<br>default `tiles.flckd.app` (a Cloudflare R2 bucket), configurable | The catalog, which region pack you're downloading, and the national speed-camera file, which is the same for everyone. Nothing about your position. | When you open Offline Routing (in Settings, from the route planner, or from the first-run screen), and while a region download is running. Once you have downloaded a region, also once a day when the app opens, to check for updates; with "Update Automatically" on (the default), newer regions download on Wi-Fi and a newer speed-camera file on any network. |
| **ALPRWatch**<br>`alprwatch.org` | Nothing about you. A static file download. | Only if you switch on "Show Suspected Locations", which is off by default |

Route planning itself makes no network request: the engine runs on the
phone. Before it runs, the app loads camera data for every grid cell in the
rectangle that has the start and destination at opposite corners, plus
about 3 km of margin, and for the cells around the route if it goes outside
that rectangle. ALPRs come from the DeFlock tiles covering those cells,
usually already cached. Speed cameras come from the downloaded file, which
takes no request. Overpass is asked only in the fallback cases above. Those
servers learn which tiles or cells, never the two points or the roads
you'll take.

Every request above also reveals your IP address to that server, as any
network request does. The app can't prevent that.

The app's own HTTP requests identify it with the header
`User-Agent: FLCKD/1.0 (iOS; +https://flckd.app)`.

### Links you tap

The camera detail screen and Settings contain ordinary web links. They open
your browser and send nothing unless you tap them.

| Link | What the site learns if you tap it |
|---|---|
| "View on OpenStreetMap" | The ID of the camera you were looking at, plus your IP |
| "View on DeFlock" | The ID of the camera you were looking at, plus your IP |
| OSM wiki, Atlas of Surveillance, DeFlock source (Settings) | That someone visited, plus your IP |
| "Camera and road data © OpenStreetMap contributors" (Settings) | That someone visited openstreetmap.org/copyright, plus your IP |

The first two reveal which camera you inspected, which is a hint about where
you are. They're there because verifying and correcting map data is useful,
and the choice is yours on every tap.

### In plain terms

Your route is private, and apart from what Apple's map and search see, no
server learns where you are to closer than a large area.

Nobody learns where you're driving, because the route is computed on your
phone. Speed and red-light cameras come from a file you downloaded with
your region; everyone gets the same file, so it says nothing about you.
DeFlock receives requests for the 20-degree tiles that hold ALPR data for
the area being loaded. Apple sees which part of the world you're looking at
and, when you search, on the phone or the car, what you search for (typed,
or a kind of place nearby) and where you are.

Overpass is the fallback. Before you have downloaded a region, or while
DeFlock is down, the app asks it for camera data one whole-degree grid cell
at a time: a fixed box about 111 km by 85 km, the same for everyone inside
it, asked for at most once a day. During a long drive in that situation
those servers could learn the sequence of cells you passed through. They
cannot learn where in a cell you were, which road you took, or where you
started or stopped.

It wouldn't be true to say nothing ever leaves your device. This is what
does.

---

## About the tile server

Routing on the phone needs road data on the phone, and that data has to be
downloaded from somewhere.

**What `tiles.flckd.app` is.** A Cloudflare R2 bucket of static files with a
custom domain and Cloudflare's cache in front. The builder uploads new road
packs to it weekly and a fresh speed-camera file daily. There is no web
server, no application, and no machine of mine anywhere in the request
path.

**What the request reveals.** Your IP address and which state-sized region
you asked for. That's a coarse hint about an area you're interested in, and
it's a real disclosure. The speed-camera file is the same national file for
everyone, so fetching it adds nothing. The daily update check fetches the
catalog, which is also the same for everyone, but its timing tells the
server roughly which days you opened the app. No request includes your
position, your route, your destination, or anything you type.

**Who sees it.** Cloudflare, because it terminates the connection and
serves the file. I haven't turned on any Cloudflare logging or analytics
product (no Logpush, no Web Analytics), and R2 itself gives me storage and
bandwidth totals, not per-request logs. What I can see is whatever
Cloudflare shows every account by default, which is aggregate traffic
figures for the domain. What Cloudflare records for its own purposes, and
for how long, is governed by Cloudflare's privacy policy, not by me. The
point is that no server of mine exists to write a request log, so there is
nothing of mine that could be leaked, subpoenaed, or breached.

**You don't have to use it.** The app takes a tile server address in
Settings. The packs are ordinary static files and the complete build recipe
is in this repository under [`server/`](server/README.md), so you can serve
them from a machine at home with no Cloudflare and no third party in the
path. If you
point the app somewhere else, it never silently falls back to
`tiles.flckd.app`. A failure is shown to you rather than worked around.

**You can also skip it.** Region packs are ordinary files. Sideload one,
download it over a VPN, or fetch it once on a network you don't mind being
seen on. Once the pack is on the phone, routing needs nothing further.

**How the packs are made.** The builder in [`server/`](server/README.md)
downloads OpenStreetMap extracts, daily changes and region boundaries from
Geofabrik, plus timezone boundaries from GitHub. It extracts road data and
the speed-camera file from that same map, so the camera file contacts no
further service. It publishes both locally and, when enabled, uploads that
site to the operator's configured
S3-compatible service, including R2. These services see the builder's IP
address and requested files; bucket uploads also carry authentication.
No mobile-user coordinates or routes are sent by the builder.

The self-hosted image runs a Bun/Hono control application with native
SQLite storage and a React/Radix UI built by Vite. Bun serves separate
builder and public tile endpoints. Tile requests are not forwarded to
the builder API. Neither endpoint writes request access
logs. The default Cloudflare-hosted service remains separate from the
builder machine.

Operators can enter publishing credentials in the control UI or override
them through environment variables. Saved credentials, preferences, job
history and bounded build logs stay in the private SQLite volume. Saved
credentials are **not encrypted at rest**; protect that volume and its
backups. Secrets are not returned by the settings API, included in the
public site, or stored in browser persistent storage. Pipeline logs redact
configured credential values. The builder is localhost-only by default and
has no login, session cookies or user accounts; it must not be exposed to
untrusted networks. `BUILDER_ENABLED=false` runs the public endpoint without
opening the private database or starting the builder.
The UI uses no analytics, external fonts or third-party browser requests.
Local development downloads dependencies and Docker images from their
registries; it does not send mobile-app traffic to those registries.

---

## What stays on your device

- Region map packs, the routing data you downloaded. These describe roads,
  not you.
- The speed-camera file downloaded with them. It describes cameras, not you.
- The bundled Phonon model and its compiled copy: the same speech engine for
  everyone, excluded from backup. They describe a voice, not you.
- Cached camera records (SwiftData). These describe cameras, not you.
- Your settings (alert radius, filters, map preferences, voice guidance) in
  standard iOS preferences storage, including the selected voice and spoken
  camera alert preferences.
- The cameras you muted from a notification. These are camera IDs, which
  amount to places you drive past, so they stay on the device and are never
  sent or logged by the app. They are saved in standard iOS preferences and
  can be included in backups managed by iOS. A mute affects notifications
  only, not banners, haptics, spoken alerts or trip counts. "Unmute All" in
  Settings clears them.

That's all. There's no location log, no visit history, no route history and
no trip history: the arrival card's numbers live in memory until you dismiss
it. Uninstalling the app removes all of it.

---

## Permissions

**Location, "Always".** Proximity alerts are the core feature, and they have
to work while the app is in the background, for example while you're
driving. Location is read continuously and compared against cached camera
positions on your device. That comparison never leaves the phone.

The app asks for background location so it can warn you before you pass a
camera rather than after. If you grant "While Using" instead, the map and
route planner still work, but background alerts won't.

The first time you open the app on the phone, a first-run screen explains
this before iOS asks anything. iOS asks only when you tap Continue on it, a
tap for each question: "While Using", then "Always", then notifications.
If you choose "Allow Once", iOS forgets the answer once you stop using the
app, and the app asks again the next time it starts.

Until you allow location on that screen the app doesn't know where you are,
so it fetches no camera data for where you are. Once you allow it, camera
data for your area is fetched as the table above describes, whether or not
you have finished the screen. The phone's map isn't loaded until the screen
is finished.

Two things can be fetched from that screen whatever you answer about
location. If you tap Choose a Region on it, Offline Routing opens and
fetches the catalog. And if you download a region there, the national
speed-camera file comes with it; it is the same file for everyone. Neither
uses your location, and what the tile server learns from them is in the
table above.

A CarPlay screen is separate from that screen. Connected before you have
finished it, the car shows its own map and loads camera data for the area
on it, as it does at any other time.

Turn-by-turn guidance reads the same stream. While a trip is running, or
while the app's map is on a CarPlay screen, the app asks for a fix every
10 m instead of every 25 m and stops iOS from pausing updates at a
standstill. It also asks iOS for a more accurate fix: during a trip, the
best iOS offers; while the phone is plugged in and a trip is running or
CarPlay shows the map, the navigation level, which iOS refines with
additional sensor data. Without precise location the accuracy stays as it
was. Once no trip is running and CarPlay has disconnected, it puts every
setting back. The fixes stay on the phone either way.

**Notifications.** Used only to deliver proximity alerts, sent locally by
your phone. There's no push server. There are no alerts without location,
so the app asks for notifications by itself only while location is
allowed; Settings has a button that asks at any time.

---

## Reducing your exposure

- Leave Suspected Locations off unless you want it. It's off by default.
- Download a routing region. It brings the speed-camera file, and from then
  on the app doesn't ask Overpass for speed cameras at all. Until then the
  speed-camera query goes out as soon as the app has your position, for the
  whole-degree grid cell you are in and any cell within the fetch radius,
  unless that cell was loaded in the last day; panning the map to a new cell
  sends that cell. Display filters hide
  cameras and their alerts, but do not stop camera downloads: routing still
  needs the full camera data. ALPR data comes from
  DeFlock's 20-degree tiles, which reveal an even coarser area.
- Use a VPN to hide your IP address from the OpenStreetMap servers and from
  whichever tile server you use.
- Once cameras for an area are cached and the region pack is downloaded,
  both proximity alerts and route planning work with no network at all.

---

## Children

The app isn't directed at children and collects nothing from anyone.

---

## Changes

Any change to this document is visible in this repository's commit history.
That history is the changelog.

---

## Verify this yourself

The relevant code is small:

```
ios/YoureFlocked/Services/OverpassService.swift          fallback camera lookups
ios/YoureFlocked/Services/DeFlockCDNService.swift        bulk ALPR camera data
ios/YoureFlocked/Services/TilePackService.swift          region pack and speed-camera file downloads
ios/YoureFlocked/Services/ValhallaRoutingService.swift   route planning
ios/YoureFlocked/Services/LocalValhallaEngine.swift      the on-device engine
ios/YoureFlocked/Services/Navigation/                    turn-by-turn guidance over that engine
ios/YoureFlocked/Services/SuspectedLocationService.swift optional CSV download
ios/YoureFlocked/Services/LocationManager.swift          on-device location handling
```

To confirm there are no hidden network calls, search the whole source for
URLs:

```bash
grep -rn 'https\?://' --include='*.swift' ios/
```

Runtime service URLs in the results are covered by the table above or by
"Links you tap". Documentation and source-reference URLs in comments aren't
network requests.

Any build output under `ios/` holds the checked-out packages and will swamp
that list — this built tree (with `_dd`) answers with 2,011 lines instead of the 32 tracked
source lines, two of which are a test's made-up server address. Those counts depend on resolved package sources. Skip
it with `--exclude-dir`, naming whichever derived-data directory you have
(`_dd` is what the commands below use, `_build` and `DerivedData` are the
other usual ones), or search only the files this repository tracks, which
needs no such care:

```bash
git ls-files 'ios/**/*.swift' | xargs grep -n 'https\?://'
```

To confirm routing and guidance specifically never touch the network, the
routing service, the engine wrapper and the navigation directory should
contain no `URLSession`, no `URLRequest`, and no endpoint constant:

```bash
grep -rnE 'URLSession|URLRequest|https?://' \
  ios/YoureFlocked/Services/ValhallaRoutingService.swift \
  ios/YoureFlocked/Services/LocalValhallaEngine.swift \
  ios/YoureFlocked/Services/Navigation/
```

That prints three lines, all in `NoNetworkRequestLoader.swift`: the name of
the Ferrostar protocol it adopts, `URLRequestLoading`, a doc comment naming
it, and the signature of its one method, which takes a `URLRequest` and
throws without reading it. Nothing else in those files mentions the network.

Ferrostar itself is open source and is checked out into your build
directory, so its network code can be read too. Once the project has built
(`-derivedDataPath _dd` below is what this repository's build commands use;
Xcode's own DerivedData works the same way):

```bash
grep -rn 'URLSession' ios/_dd/SourcePackages/checkouts/ferrostar/apple/Sources/FerrostarCore/
grep -n 'networkSession' ios/_dd/SourcePackages/checkouts/ferrostar/apple/Sources/FerrostarCore/FerrostarCore.swift
```

The first command prints eleven lines across three files, and they are four
kinds of thing: two doc comments; a `MockURLSession` class and its error
enum, for Ferrostar's own tests; a one-line conformance of `URLSession` to
`URLRequestLoading`; and `URLSession.shared` as the default value of the
`networkSession` parameter, which repeats across four convenience
initialisers. The second command shows every mention of that parameter.
Most are initialisers handing it along; it is stored once, and the only
call on it is a single `loadData(with:)` inside `getRoutes`, under
`case let .routeAdapter`. This app passes
`NoNetworkRequestLoader` for the parameter, so the default never applies,
and it builds the core with `customRouteProvider:`, so the `.routeAdapter`
branch is never entered. Both facts are a few lines of
`NavigationSessionController.swift`.

---

## Contact

Open an issue in this repository.
