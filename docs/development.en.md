# Development & Testing Operations

[简体中文](development.md) | **English**

This guide covers local build configurations, the Policy enum convention, running unit/UI tests, CI behavior, CloudKit schema deployment, and two-simulator CloudKit smoke testing. For full architecture and file layout see [Architecture](architecture.en.md); for Mac DMG notarization see [Mac DMG Guide](mac-dmg.en.md).

## Build Configurations & Entitlements

- **Debug (`LOCAL_SIGNING`)**: defines the `LOCAL_SIGNING` compilation condition, which disables CloudKit entirely (`AppServices.isCloudKitEnabled == false`) and uses the local entitlements (`OurDaysLocal.entitlements` / `OurDaysMacLocal.entitlements`). Anyone can build the UI and run all unit tests locally without a paid Apple Developer account; to install on a device, see [Run on a Device](run-on-device.en.md).
- **CloudKit Development**: used by `Scripts/dev-pairing-smoke.sh` (which overrides entitlements at build time) against container `iCloud.com.leeberty.CoupleCalendar` (`OurDays.entitlements` / `OurDaysMac.entitlements`).
- **Release (Production)**: connects to the Production CloudKit environment (`OurDaysProduction.entitlements` / `OurDaysMacProduction.entitlements`). Mac DMG builds additionally set `DIRECT_DISTRIBUTION` (see [Mac DMG Guide](mac-dmg.en.md)).
- **All 6 entitlements files** live under `OurDays/App/`. The four CloudKit-enabled files include `com.apple.developer.icloud-extended-share-access = [InProcessShareAccessRequests]` for iOS 26 / macOS 26 share access requests; the three Mac files add App Sandbox, network client, and calendar permissions.

## Architecture & Policy Enum Convention

Source files under `OurDays/` follow a strict one-way dependency graph: **App → Views → Services → Policies → Models**.

- Put all decision logic in stateless `enum XxxPolicy` types with pure `static` functions (no I/O, no SwiftData/CloudKit calls). Views and Services ask a Policy what to do, then perform the side effects.
- The unit-test target (`OurDaysTests`) compiles non-UI source files directly without `@testable import`. Whenever you add a new non-UI `.swift` file, add it to **both** the `OurDays` and `OurDaysTests` targets in `OurDays.xcodeproj/project.pbxproj`. SwiftUI view files belong to the `OurDays` app target only.
- See [`AGENTS.md`](../AGENTS.md) for identity invariants and shared helpers, and [`docs/plantree/`](plantree/) for design decision records before changing pairing, sync, invitation, comment, or notification rules, or how the calendar displays events.

## Running Unit & UI Tests

```bash
# Build the iOS Simulator app (Debug / LOCAL_SIGNING)
xcodebuild -project OurDays.xcodeproj -scheme OurDays \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Run all 624 unit tests on iOS Simulator
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# Run all 624 unit tests directly on Mac Catalyst (no simulator boot; matches PR CI)
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' test

# Run a single test class or method
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:OurDaysTests/TwoPersonPairingPolicyTests test
```

- **Unit tests (`OurDaysTests/`, 11 files, 624 tests)**: test Policies, mappers, models, and strings without mocking CloudKit. Because PR CI runs `OurDaysTests` on Mac Catalyst, all test and non-UI sources must compile cleanly for Catalyst.
- **UI tests (`OurDaysUITests/`, 10 tests)**:
  - `OurDaysUITests.swift` (9 tests): 3 standalone tests (`testLaunches`, `testSwipingContentAreaChangesSelectedDate`, `testFirstLaunchGuidanceNavigatesToCalendarSettings`) run in CI; 3 paired-simulator tests (`testPairedPartnerCalendarShowsOwnerEvent`, `testPairedPartnerCanOpenJointEventCommentThread`, `testOwnOrdinaryEventShowsPartnerCommentAndReply`) self-skip outside `Scripts/dev-pairing-smoke.sh`; 3 more (`testAnswersTheNotificationPrompt`, `testDayViewNamesTheOtherCity`, `testJointEventsSayTheTimeOfTheNewZone`) self-skip outside `Scripts/zone-change-smoke.sh`.
  - `SimulatorICloudSignInTests.swift` (1 test): unattended Settings UI automation driven exclusively by `Scripts/sim-icloud-relogin.sh`; self-skips during normal test runs and CI.

## CI Behavior (`.github/workflows/ios-ci.yml`)

- **Docs-only changes** (`**.md`, `docs/**`, `LICENSE`) are skipped via `paths-ignore` and do not start a macOS runner.
- **Pull requests targeting `main`**: runs on one `macos-15` machine, one after the other — `OurDaysTests` on Mac Catalyst (624 unit tests), then an unsigned universal (`arm64 x86_64`) Release Mac Catalyst build of `OurDays`.
- **Pushes to `main` & manual `workflow_dispatch`**: creates and boots an iOS Simulator, runs `OurDays` (all 624 unit tests + the 3 CI-runnable UI tests, with `-retry-tests-on-failure -test-iterations 3`), then the universal Release Mac Catalyst build on the same machine. Two-simulator CloudKit smoke tests require signed-in iCloud accounts and run locally only.
- **Automatic rerun when no Mac was free (`.github/workflows/rerun-unstarted-ci.yml`)**: GitHub cancels a job that gets no macOS machine within 15 minutes; this Linux job then reruns it, at most twice. It leaves alone real test or build failures, runs with a newer commit, and runs cancelled by hand.

## Simulator Test Devices

Use these fixed simulator instances for the two-device CloudKit Share smoke test:

| Role | Simulator | UDID |
| --- | --- | --- |
| Owner | iPhone 17 | `AF9A93BC-6151-4C6D-B5F7-E4F5053351E2` |
| Partner | iPhone 17 Pro | `244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6` |

The previous pair on the other Mac was Owner `5509EBC5-44A3-4C7D-862D-2811FA330AF1`
and Partner `E75449FE-AD7B-429B-84A5-12ED862B2349`; on that Mac run the smoke
script with `OWNER_UDID=... PARTNER_UDID=...` overrides.

These simulator instances preserve their iCloud sign-in state as long as the
same UDIDs are reused. Do not erase, delete, or recreate them unless you intend
to sign in to iCloud again.

The sign-in still expires on its own after a while (Apple-side token policy;
nothing local extends it). The symptom is `cloudd` logging
`AuthTokenError (2011)` for every CloudKit call while the app silently never
reaches a share URL. `Scripts/dev-pairing-smoke.sh` checks for this up front
and fails fast (or re-signs in automatically via `Scripts/sim-icloud-relogin.sh`
when credentials are stored in your Mac's login Keychain); to check by hand:

```bash
xcrun simctl spawn <udid> log show --last 15m --style compact \
  --predicate 'process == "cloudd"' | grep -c AuthTokenError
```

A non-zero count with no later `Finished` line means: open Settings on that
simulator and sign in to iCloud again, or run `Scripts/sim-icloud-relogin.sh owner` / `partner`
after storing credentials once with `Scripts/sim-icloud-relogin.sh store owner|partner`.
Keeping the simulators booted and opening the app occasionally lets `accountsd` refresh
the token in the background; long shutdowns and account events on other devices (password
change, 2FA) make expiry more likely.

Useful commands:

```bash
xcrun simctl boot AF9A93BC-6151-4C6D-B5F7-E4F5053351E2
xcrun simctl boot 244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6
open -a Simulator
```

## CloudKit Schema

Release builds use the Production CloudKit environment. Before a Release
simulator or TestFlight build can create a share, the schema for
`iCloud.com.leeberty.CoupleCalendar` must be imported into Development and then
deployed to Production from CloudKit Console.

Save a CloudKit management token in `cktool`, or set
`CLOUDKIT_MANAGEMENT_TOKEN`, then import the schema into Development:

```bash
xcrun cktool save-token --type management --method keychain
Scripts/import-cloudkit-schema.sh development
```

The management token must be generated for Apple Developer team `3SF92B92JF`
with access to container `iCloud.com.leeberty.CoupleCalendar`.

`cktool import-schema` cannot import directly into Production. After the
Development import succeeds, open CloudKit Console for the Development
environment and run `Deploy Schema Changes...` to deploy the same record types
and indexes to Production.

The import script first checks that the local schema contains every CloudKit
record type and field currently written by the app, plus the CloudKit Sharing
system type `cloudkit.share`, then calls `cktool`.

For a quick local schema coverage check and Development import, the default is
also Development:

```bash
Scripts/import-cloudkit-schema.sh
```

If `Create or Open Share` reports `Cannot create new type CoupleSpace in
production schema`, the app reached the correct Production container, but this
schema has not been deployed yet, or a new field was added after the last
Production schema deployment.

If it reports `Cannot create new type cloudkit.share in production schema`, the
business record types are deployed but the CloudKit Sharing system schema is
missing. Create one share in the Development environment first, rerun the
Development import if needed, then deploy schema changes to Production again.

After deploying schema changes, rerun the Owner simulator flow and then retry
the Partner invitation flow.

## Release CloudKit Share Smoke Test

Use `Release` with `OurDaysProduction.entitlements` when validating
Production CloudKit sharing on the two fixed simulators.

Owner setup:

```bash
xcodebuild \
  -project OurDays.xcodeproj \
  -scheme OurDays \
  -configuration Release \
  -destination 'platform=iOS Simulator,id=AF9A93BC-6151-4C6D-B5F7-E4F5053351E2' \
  build
```

Launch the Owner app with `-ShareCalSeedCalendarEvent` to create or reuse a
real EventKit event named `ShareCal E2E Smoke Test` in the writable `ShareCal`
calendar. Then tap `Sync`; the Owner should show one event in the `Me` column.

Open `Settings > Create or Open Share`. Existing shares are upgraded to allow an
iCloud invite link, and the system sharing UI can be used to open the invitation
on the Partner simulator.

Partner validation:

1. Install and run the same Release build on
   `244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6`.
2. Open the Owner share URL on the Partner simulator and accept the system
   prompt.
3. Tap `Sync` in Partner.

Expected result: Partner logs show `acceptShare succeeded` and
`fetchSharedEventMirrors fetched records=1`, and the Partner UI shows
`ShareCal E2E Smoke Test` in the `Partner` column. If the Partner simulator has
no writable calendar, the app creates and selects a local `ShareCal` calendar
before syncing.

## Stop Sharing Privacy Probe

Release builds include launch diagnostics for validating that a stopped share is
not readable from the Partner simulator.

1. Before stopping sharing, run the Partner app with
   `-ShareCalSharedReadProbe`. The runtime log prints `Shared Zones` and shared
   record counts for `EventMirror`, `EventComment`, `EventInvitation`, and
   `CalendarAccessRequest`.
2. Run the Owner app with `-ShareCalStopICloudSharing`. The runtime log must
   print `ShareCal stop sharing probe succeeded`. If it reports an iCloud
   account error, refresh the Owner simulator's Apple Account sign-in and retry.
3. Run the Partner app with `-ShareCalSharedReadProbe` again.

Expected result after a successful stop-sharing probe: `Shared Zones: 0`, all
shared record counts are `0`, and the log prints
`ShareCal shared read probe proves no access: true`.

## Automated Pairing Smoke Test

`Scripts/dev-pairing-smoke.sh` runs the full two-simulator pairing flow
unattended against the Development environment:

```bash
Scripts/dev-pairing-smoke.sh            # build + run
Scripts/dev-pairing-smoke.sh --skip-build
```

Prerequisites: both fixed simulators signed in to iCloud accounts that are
members of the Apple Developer team (Development environment requirement).

What it does: builds Debug with CloudKit entitlement overrides (the project's
Debug configuration is `LOCAL_SIGNING`), resets app state, seeds an event on the
Owner, creates the pairing share via `-ShareCalPreparePairingShare`, accepts it
on the Partner via `-ShareCalAcceptShareURL` (no system prompt), repeats in the
reverse direction, and finally asserts that each device's stored
`partnerShareOwnerID` equals the other's `currentMemberID`.

Implementation notes (hard-won):

- Assertions read the app's captured stdout (`simctl launch --console-pty`),
  because info-level OSLog lines are not persisted on simulators and are
  invisible to `log show`. On hosts where the pty capture stays empty, run with
  `CONSOLE_CAPTURE=logstream`, which streams the app's log with
  `simctl spawn <udid> log stream` instead.
- `simctl spawn <udid> defaults write/read` operates on the device-level
  preferences domain, which the app's UserDefaults merges as a *fallback*.
  Seeding works through it, but stale identity keys left there shadow real
  state (this bit us with a leftover `currentMemberID = me`). The script reads
  verification values from the app container's plist instead.
- The two test accounts are reused by every run and their iCloud data survives an
  uninstall, so the script first launches each side with `-ShareCalPurgeSmokeTestData`
  (DEBUG builds only): it deletes every comment and invitation record in that account's
  own private zone and the throwaway events (`Own Comment Event <n>`,
  `Series Comment Event <n>`) a failed run left in the `ShareCal` calendar.
- Step 9e creates a throwaway `OurDays Smoke Calendar` on the owner (DEBUG only;
  removed at the end, and by `-ShareCalPurgeSmokeTestData` when a run stops halfway)
  and checks, unchecks and rechecks it. It asserts that the title, location and notes
  are gone from the cloud and from the partner's copy, that another checked calendar
  keeps its events, and that rechecking brings back the same record with both sides'
  comments. Last, it unchecks the calendar, deletes it at once and only then syncs, and
  asserts that the event is taken back from the partner all the same.
- A deleted event or comment is a `deletedAt` write, so it reaches the partner as a
  changed record. Step 11b launches the owner with `-ShareCalHardDeleteOwnTombstones`
  (DEBUG builds only) to delete its tombstoned event records for real, then checks that
  the partner's incremental read reports those deletions and still holds every other
  event of the owner.
- App console logs land in `build/dev-smoke/console/*.log` for debugging.
- Every `[smoke +MmSSs]` line carries the time since the script started. A passing
  run is about 10 minutes after the build; most of it is the ~20 app launches that
  each wait 13 to 20 s for one foreground sync against Development CloudKit.
- A diagnostic that logs `ShareCalDiag … failed` fails the run right away instead of
  waiting out its 15-minute timeout.
- The build lives in `build/dev-smoke` of the checkout, so a new worktree pays a full
  clean build (about 9 minutes). To smoke-test a PR, check its branch out in a
  worktree that has already been built rather than creating a fresh one.

## Two Devices of One Apple ID

`Scripts/same-account-smoke.sh` tests what the pairing smoke test can't: your own iPhone and
Mac agreeing with each other. The Owner simulator and the Mac app use one test Apple ID, and
the Partner simulator watches. The script makes and checks a throwaway calendar on the Mac,
lets the iPhone sync before the calendar gets there and flip another switch once it has, and
asserts that it is checked on both. It then unchecks and rechecks the calendar from either
device, the last checked calendar and one deleted right after its unchecking on the
iPhone included, and asserts that the other device's switch follows, that the partner's copy
is cleared and comes back as the same record, and that no event gets a second record. It then
sets the time zone the partner sees on the iPhone, turns it off on the Mac, and asserts that
both devices agree and stop writing. Last, it shares two calendars of one name with the same
event in both, and asserts that the partner sees two events, not four, also after one is moved
on the Mac and the other deleted on the iPhone.

The Mac app runs in a separate macOS user, never in yours: there it would sync your own
iCloud and calendars. Set that user up once:

1. In System Settings > Users & Groups, add a standard user and log in to it.
2. Sign it in to the Owner simulator's Apple ID, with iCloud Calendar on. The simulator stays
   signed in.

Then, for every run:

1. Run `Scripts/dev-pairing-smoke.sh` first if Owner and Partner aren't paired. The script
   leaves them paired.
2. In your own user, start `Scripts/same-account-smoke.sh`. It builds the Mac app into
   `build/mac-dev` and waits for the other user.
3. In the test user's Terminal, run `Scripts/same-account-mac-agent.sh` by its full path in
   this checkout and leave it running. The first time, allow calendar access.

The agent opens the app when the script asks. It refuses to run in the user who owns the
checkout, or on any Apple ID but the Owner's, and it waits for the iCloud calendars: an app
that starts before they arrive makes a second `ShareCal` calendar. To use the app by hand
there, open `build/mac-dev/Build/Products/Debug-maccatalyst/OurDays.app` by its full path; an
OurDays in Applications is the released version and uses Production.

Not covered:

- A real invitation in two calendars: EventKit lets no app choose an event's UID, so DEBUG
  builds read it from the smoke events' notes.
- The Settings screens: the script flips the switches in code.
- An iPhone and a Mac in different time zones: both read this computer's.
- Pushes: every step launches the app and syncs.
- Two iPhones of one Apple ID, real iPhones, and the Production environment.

## Updating From the Last Release, and Changing Time Zones

Both scripts use the pairing smoke test's Owner and Partner simulators against the real iCloud
Development environment. Run each once before a release.

`Scripts/upgrade-smoke.sh` builds the last release (`FROM_TAG`, `v2.1` by default), deletes both
test accounts' OurDays data from iCloud, pairs them on the old version, and gives them events, a
repeating series, a joint event, comments and an open invitation. Then it installs this checkout
over it, on the Owner first and the Partner later. It asserts that the pairing, its date, the
nicknames and the checked calendars stay; that every event keeps its record and its comments;
that the two get along while only one has updated; that events left with the partner by a calendar
unchecked on the old version are withdrawn; and that two clocks are on while nobody's zone is shared.

`Scripts/zone-change-smoke.sh` turns on "follow the system zone" and changes the zone with the app
open, in the background and closed. It asserts that the app notices by itself and reports the zone
once, that the partner shows it, that a joint event on the screen changes to its time in the new
zone (read from the picture: the accessibility label can be right while the picture is still old),
and that a fixed zone or a switched-off one stays as it is. It never touches the Mac's time zone:
the `TZ` environment variable moves this one app process, because Foundation looks there first when
it reads the system zone. So everything from that read on is the real thing; how iOS itself changes
the zone is not covered.

Neither covers pushes, real iPhones or Production.
