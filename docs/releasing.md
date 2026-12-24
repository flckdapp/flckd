# Releasing

Releases go out through three fastlane lanes in `ios/fastlane/`. The same
lanes run on your Mac and on GitHub Actions.

| Lane | What it does | Where it runs |
|---|---|---|
| `checks` | Location-privacy hook over the whole tree, `xcodegen generate`, a Release simulator build with the diagnostics sentinel, then the full `YoureFlockedTests` suite (60 s per test, silent audio). Stops at the first failure. | Every pull request and push to `main` that touches `ios/`, `scripts/` or the workflow (`.github/workflows/ios-ci.yml`); your Mac |
| `beta` | Runs `checks`, picks the next build number, archives, signs, checks the IPA, uploads it to TestFlight, sets What to Test, waits for processing and sends the build to every tester group. | A pushed `v*` tag or a manual run (`.github/workflows/ios-release.yml`); your Mac |
| `store` | Captures the App Store screenshots on an iPhone and an iPad simulator, puts them on the ButterKit artboards and exports previews. With `upload:true` it also uploads screenshots and metadata. | Your Mac only |

Everything the lanes write (archives, IPAs, logs, DerivedData, screenshots,
previews) goes under `ios/_release/`, which is gitignored.

## One-time setup

### App Store Connect API key

1. In App Store Connect, open Users and Access > Integrations > App Store
   Connect API > Team Keys and create a key with the **Admin** role.
   Admin is needed: `xcodebuild` signs the export with Apple's
   cloud-managed distribution certificate, which needs the Cloud Managed
   Distribution Certificate permission, and Admin is the key role that has
   it. A key without it archives fine and then fails the export with
   "Cloud signing permission error". That is what the key in
   `~/development/keys` does today.
2. Download the `.p8` (you only get one chance) and note the key ID and the
   issuer ID at the top of the page.
3. For local runs, keep the file in `~/development/keys/` and the issuer as
   `APPSTORE_CONNECT_ISSUER_ID` in `~/development/.env`. With more than one
   key there, set `ASC_KEY_ID` to pick one. `ASC_KEY_PATH` and
   `ASC_ISSUER_ID` override the files.

### GitHub

1. Settings > Environments > New environment, named `release`.
2. Add yourself under Required reviewers, so every release waits for your
   approval.
3. Under Deployment branches and tags, allow `main` and tags matching `v*`.
4. Add these environment secrets:

   | Secret | Value |
   |---|---|
   | `ASC_KEY_ID` | the Admin key's ID |
   | `ASC_ISSUER_ID` | the issuer ID |
   | `ASC_KEY_P8_BASE64` | `base64 -i AuthKey_<KEYID>.p8 \| pbcopy`, then paste |
   | `APPLE_TEAM_ID` | your team ID (Membership details in the developer account) |

The workflow writes the key to the runner's temporary directory and deletes
it, the generated `Local.xcconfig` and its keychain at the end of the job.
`ios-ci.yml` uses no secrets and never runs on `pull_request_target`.

### App Store Connect app record

- The App Store version must have the same version string as
  `MARKETING_VERSION` in `ios/project.yml`. The record says `1.0` today and
  the release is `1.0.0`; rename the version in App Store Connect before
  running `store upload:true`, which refuses a mismatch.
- The 1.0 version holds six 1290 × 2796 screenshots in the large iPhone
  slot. App Store Connect now requires the medium iPhone set (1206 × 2622 or
  1179 × 2556) and, because the app runs on iPad, the 13-inch iPad set
  (2064 × 2752 or 2048 × 2732). The `store` lane uploads those two, then
  reads the version back and fails if either set is still empty. Delete
  the old large set by hand if you don't want it shown on large iPhones.
  Apple's list:
  [Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications).

### ButterKit

- Settings > Integrations: add an App Store Connect API key. `store` checks
  for one and stops with a message if there isn't one (only an upload needs
  it).
- The lane doesn't use the Agent Import Folder. It stages screenshots in
  ButterKit's own sandbox folder,
  `~/Library/Group Containers/group.app.butterkit/MCPAssets/flckd/`, which
  ButterKit can always read. If you want to link screenshot folders by hand
  in the app, point Settings > AI Agents (MCP) > Agent Import Folder at
  `~/development/flckd-design`, not at `flckd-site`, which is a git
  repository.

### Your Mac

Use Ruby 3.4.1 (`ios/.ruby-version`) through mise, rbenv or similar, so
`bundle` isn't Homebrew's or the system's Ruby.

```bash
brew install xcodegen
cd ios
bundle config set --local path vendor/bundle
bundle install                     # fastlane 2.242.0, pinned in Gemfile.lock
```

`uv` must be on your PATH: the lanes run
`uv run scripts/voice-model/fetch_phonon.py` when `ios/_phonon` is missing.

For `store`, two files live only on your Mac, in the gitignored
`ios/YoureFlockedUITests/`: `AppStoreScreenshotTests.swift` with
fastlane's `SnapshotHelper.swift`, and `ScreenshotPlaces.json`, the start
point and destination every scene uses and the name of the region pack that
covers them. Copy `ScreenshotPlaces.example.json`
and fill it in with public places only. The test fails with a message while
it still has placeholders. Never commit these numbers; the pre-commit hook
refuses anything in that folder.

## Cutting a release

1. Set `MARKETING_VERSION` for both targets in `ios/project.yml` (for example
   `1.0.0`). Leave `CURRENT_PROJECT_VERSION` alone; the build number is set at
   build time.
2. Replace the text in `ios/fastlane/whats_new.txt` with what testers should
   try. Lines starting with `#` are ignored. `beta` refuses an empty file.
3. Merge both through a pull request so `ios-ci.yml` runs.
4. Tag the merge commit and push the tag:

   ```bash
   git tag v1.0.0
   git push origin v1.0.0
   ```

5. Approve the `release` deployment in the Actions tab. The job fails early
   if the tag isn't `v` plus `MARKETING_VERSION`.

Running the release workflow by hand (Actions > iOS release > Run workflow)
builds whatever commit you pick, with no tag check.

### Build numbers

The build number is never committed. `beta` asks App Store Connect for every
build number the app has used, in any version and any state (processed,
failed, or only reserved), takes the highest, and adds one. A number can't
be reused within a version, and builds 1 to 6 went out under 0.1.0, so
counting across versions is the safe rule. `CURRENT_PROJECT_VERSION` in
`project.yml` is only a floor. The number reaches Xcode as a `-xcconfig`
override for the archive.

Exporting with the App Store Connect method makes Xcode create a build
upload record for that version and number on App Store Connect, even when
the export stays on disk. A dry run therefore exports a development build
instead: the same archive, signed locally, nothing sent. It reads the
build upload list before and after and fails if anything was added. The
trade-off is that only a real run exercises distribution signing.

Exports made before this change left records for 0.1.0 builds 7, 8 and 9 in
the "awaiting upload" state; no binary went with them. App Store Connect's
API can remove a build upload (`DELETE /v1/buildUploads/{id}`), but Apple
doesn't say whether that frees the number, so the lane simply counts them.

### Tester groups

`beta` reads the app's TestFlight groups when it runs, so a new group gets
builds without a code change. Internal groups with access to all builds get
every build on their own and are only listed. Every other group is added to
the build, and if any of them is external the build is submitted for beta
review.

## Running the lanes locally

From `ios/`:

```bash
bundle exec fastlane checks
bundle exec fastlane beta dry_run:true      # archive, development export, check the IPA; nothing sent
bundle exec fastlane beta skip_checks:true  # rerun after checks already passed on this tree
bundle exec fastlane beta                   # the real thing
bundle exec fastlane store                  # capture, place on artboards, previews
bundle exec fastlane store skip_capture:true upload:true
```

- `beta` needs a clean working tree unless it's a dry run.
- Locally `beta` signs with the Apple account signed in to Xcode. Pass
  `sign_with_api_key:true` to sign with the API key, as CI does; that needs
  the Admin key.
- `store` needs ButterKit running with `~/development/flckd-design/flckd.butterkit`
  open. It won't launch or open either, because that takes keyboard focus.
  The simulators run headless. fastlane's screenshot tool quits
  Simulator.app and shuts down every booted simulator before it starts, so
  the lane stops if Simulator.app is open or another simulator is booted.
  `allow_simulator_shutdown:true` lets it go ahead anyway.
- `store` uses two simulators of its own, "FLCKD Store iPhone" (iPhone 17
  Pro Max) and "FLCKD Store iPad" (iPad Pro 13-inch), created on first use.
  The first run downloads the region pack that covers your start point into
  each, which can be several hundred megabytes. The lane boots each one
  headless and grants the app Always location, because the alert scene walks
  past cameras with the app in the background and locks the phone so the
  notifications stay on the lock screen. `ScreenshotPlaces.json` lists the
  public points that walk goes through.
- A plain `store` run stops after the previews in `ios/_release/butterkit-preview/`.
  The document then has the new screens but isn't saved. `upload:true`
  saves it and uploads.
- Which capture goes on which artboard is in `ios/fastlane/store_screens.json`.

## What happens on GitHub

`ios-ci.yml` builds unsigned on the `xcode-27` runner with Xcode 27.3,
restores the Phonon model and Swift packages from the cache, installs a
pinned, checksummed XcodeGen, and runs `fastlane checks`. Logs are uploaded
when it fails.

`ios-release.yml` does the same setup, then signs with the API key only:
Xcode creates a development certificate for the archive (into a throwaway
keychain) and uses the cloud-managed distribution certificate for the
export. The lane revokes the development certificate it created, because
its private key is gone with the runner and a team can hold only a few. If
a cancelled run leaves one behind, revoke "Created via API" development
certificates in the developer account.
