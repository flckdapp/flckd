# Releasing

Releases go out through three fastlane lanes in `ios/fastlane/`. The same
lanes run on your Mac and on GitHub Actions.

| Lane | What it does | Where it runs |
|---|---|---|
| `checks` | Location-privacy hook over the whole tree, `xcodegen generate`, a Release simulator build with the diagnostics sentinel, then the full `YoureFlockedTests` suite (60 s per test, silent audio). Stops at the first failure. | Every pull request and push to `main` that touches `ios/`, `scripts/` or the workflow (`.github/workflows/ios-ci.yml`); your Mac |
| `beta` | Checks its inputs, runs `checks`, picks the next build number, archives, signs, checks the IPA, uploads it to TestFlight, sets What to Test, waits for processing and sends the build to every tester group. | A pushed `v*` tag on a commit that's on `main`, or a manual run from `main` (`.github/workflows/ios-release.yml`); your Mac |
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
   "Cloud signing permission error".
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
4. Settings > Rules > Rulesets > New tag ruleset: target tags matching `v*`,
   restrict creations, updates and deletions, and leave only yourself in the
   bypass list. Anyone who can push a `v*` tag can otherwise start a release
   (you still approve the deployment, and the workflow refuses commits that
   aren't on `main`).
5. Add these environment secrets:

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

- The editable App Store version must have the same version string as
  `MARKETING_VERSION` in `ios/project.yml` (for example `1.0.0`, not `1.0`).
  `store upload:true` refuses a mismatch; rename the version in App Store
  Connect if needed.
- App Store Connect requires the medium iPhone set (1206 × 2622 or
  1179 × 2556) and, because the app runs on iPad, the 13-inch iPad set
  (2064 × 2752 or 2048 × 2732). The `store` lane uploads those two, then
  reads the version back and fails if either set is still empty. Sets in
  other slots, such as the large iPhone one, are left alone; delete them by
  hand if you don't want them shown. Apple's list:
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

Turn off fastlane's usage analytics for local runs too. The Fastfile starts
with `opt_out_usage`, and the workflows set the variable; add it to your
shell profile so other fastlane commands don't report either:

```bash
export FASTLANE_OPT_OUT_USAGE=1
```

#### Files the `store` lane needs that aren't in git

The screenshot test drives the app through real places, so it lives in
`ios/YoureFlockedUITests/`, which is gitignored on purpose for location
privacy (see `AGENTS.md`). A fresh checkout doesn't have these three files:

- `SnapshotHelper.swift`: fastlane's helper. Copy the one from the pinned
  gem, `cp "$(bundle exec gem contents fastlane | grep 'snapshot/lib/assets/SnapshotHelper.swift$')" YoureFlockedUITests/`
  (from `ios/`), or run `bundle exec fastlane snapshot init` and move the
  file it writes.
- `AppStoreScreenshotTests.swift`: the screenshot test itself. It is your
  own local file; keep a copy somewhere private, since git won't.
- `ScreenshotPlaces.json`: the places the test uses. Copy the tracked
  template, `ios/fastlane/ScreenshotPlaces.example.json`, to
  `ios/YoureFlockedUITests/ScreenshotPlaces.json` and fill it in with public
  places only. The test stops with a message while it has placeholders.

Never commit these. The pre-commit hook refuses anything in that folder and
any coordinate-precision number elsewhere.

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
   if the tag isn't `v` plus `MARKETING_VERSION`, or if the tagged commit
   isn't on `main`.

You can also run the release workflow by hand (Actions > iOS release > Run
workflow). The environment accepts only `main` and `v*` tags, and the job
refuses any commit that isn't on `main`. A manual run from `main` has no tag
check.

### When a release fails partway

If the build uploaded but distribution failed (for example Beta App Review
needs contact details in TestFlight > Test Information), don't run the
release again: that would upload a second build. Fix the cause, then send
the build that's already there:

- On GitHub: Run workflow from `main` with `distribute_build` set to the
  build number from the failed run's log.
- Locally: `bundle exec fastlane beta distribute_build:<number>`.

That skips the checks, the archive and the upload. It sets What to Test from
`whats_new.txt` again, adds the internal groups, then submits for Beta App
Review and adds the external groups.

### Build numbers

The build number is never committed. `beta` asks App Store Connect for every
build number the app has used, in any version and any state (processed,
failed, or only reserved), takes the highest, and adds one. A number can't
be reused within a version, and versions change between releases, so
counting across versions is the safe rule. `CURRENT_PROJECT_VERSION` in
`project.yml` is only a floor. The number reaches Xcode as a `-xcconfig`
override for the archive.

Exporting with the App Store Connect method makes Xcode create a build
upload record for that version and number on App Store Connect, even when
the export stays on disk. A dry run therefore exports a development build
instead: the same archive, signed locally, and no build upload record. It
reads the build upload list before and after and fails if anything was
added. The archive still runs with `-allowProvisioningUpdates`, so Xcode may
create or renew development certificates and profiles in your developer
account. Only a real run exercises distribution signing.

App Store Connect's API can remove a build upload record
(`DELETE /v1/buildUploads/{id}`), but Apple doesn't say whether that frees
the number, so the lane counts every record.

### Tester groups

`beta` reads the app's TestFlight groups when it runs, so a new group gets
builds without a code change. In order:

1. Internal groups with access to all builds get every build on their own
   and are only listed.
2. Other internal groups are added to the build as part of the upload.
3. Only if there is an external group, the build is then submitted for Beta
   App Review and added to the external groups.

A review submission can fail, for example on missing contact details. It
runs last, so internal testers already have the build when it does; rerun
with `distribute_build`.

## Running the lanes locally

From `ios/`:

```bash
bundle exec fastlane checks
bundle exec fastlane beta dry_run:true      # archive, development export, check the IPA; no build upload
bundle exec fastlane beta skip_checks:true  # rerun after checks already passed on this tree
bundle exec fastlane beta                   # the real thing
bundle exec fastlane beta distribute_build:12  # send uploaded build 12 to the groups; no build, no upload
bundle exec fastlane store                  # capture, place on artboards, previews
bundle exec fastlane store skip_capture:true upload:true
```

- `beta` checks What to Test, the tag and the API key before it runs the
  checks, and needs a clean working tree unless it's a dry run or a
  distribute-only run.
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

`ios-ci.yml` builds unsigned on the GitHub-hosted `xcode-27` runner with
Xcode 27.3, restores the Phonon model and Swift packages from the cache, installs a
pinned, checksummed XcodeGen, and runs `fastlane checks`. Logs are uploaded
when it fails.

`ios-release.yml` checks that the commit is on `main`, does the same setup
(it always reruns `fetch_phonon.py`, which re-checks a cached model against
its pinned SHA-256), then signs with the API key only:
Xcode creates a development certificate for the archive (into a throwaway
keychain) and uses the cloud-managed distribution certificate for the
export. The lane revokes the development certificate it created, because
its private key is gone with the runner and a team can hold only a few. If
a cancelled run leaves one behind, revoke "Created via API" development
certificates in the developer account.
