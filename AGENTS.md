# AGENTS.md

Guidance for coding agents (and people) working in this repository. OurDays is a calendar for exactly **two people**: each partner mirrors selected EventKit events into CloudKit, and they see each other's events through CKShare. SwiftUI + SwiftData, iOS 18+ and Mac Catalyst, no third-party dependencies. Multi-person sharing is intentionally unsupported; don't add it.

More detail: [architecture and directory tree](docs/architecture.en.md), [development, testing and CloudKit schema](docs/development.en.md), [design decisions](docs/plantree/). If they disagree with the code, trust the code.

## Commands

```bash
# Build for the simulator (Debug: CloudKit off, no Apple developer account needed)
xcodebuild -project OurDays.xcodeproj -scheme OurDays \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Unit tests, as PR CI runs them (Mac Catalyst, no simulator)
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' test
# One class or method: add -only-testing:OurDaysTests/<Class>[/<method>]
```

`Scripts/dev-pairing-smoke.sh` tests real pairing and sync on two simulators signed in to iCloud. Read the smoke-test section of `docs/development.en.md` first, and never erase or recreate those simulators.

## Before you change something

- **Pairing, sync, invitations, comments, notifications, or how the calendar and tabs lay out events**: read that topic's decisions in `docs/plantree/plans/<topic>/decisions/` (topic table in `docs/plantree/README.md`), so a rejected approach isn't rebuilt. Check each one's status first: a Superseded decision, or the items its 后续 line lists, give way to the decision it links. When a PR changes user-visible behavior or a sync/pairing/CloudKit rule, add a decision in the same PR and mark the decision it replaces (format in the same README).
- **Adding a Swift file**: the project lists files explicitly in `project.pbxproj`. SwiftUI files go in the `OurDays` target only. Policies, models and services go in both `OurDays` and `OurDaysTests`, because the tests compile the sources directly (no `@testable import`). Everything must build for Catalyst.
- **Changing a CloudKit record type or field**: update `CloudKit/ShareCalSchema.ckdb`. The schema must reach Development and then Production before a Release build can use it.
- **Renaming**: keep the old `ShareCal` prefix (types, launch arguments, the local calendar's name) and `CoupleCalendar` in the bundle ID, CloudKit container, BGTask identifier and OSLog subsystem. Changing the identifiers breaks installed users.

## Code conventions

- Dependencies point one way: App → Views → Services → Policies → Models.
- Decisions live in stateless `enum …Policy` types with pure static functions, and unit tests target those. Views and services ask a policy, then do the I/O. Policies never reference services or stores.
- User-facing text is a member of `ShareCalStrings`, built with `text(english, chinese)`, always in both languages.
- Reuse these helpers:
  - `SyncCoordinator.syncIfIdle(services:settings:modelContext:)`: the way a screen starts a sync.
  - `EventMirrorStore.upsert(_:modelContext:)`: insert or update by `mirrorKey`.
  - `MemberIDPolicy.normalized(_:)` / `normalizedList(_:)`: before comparing IDs or nicknames.
  - `EventTimeRangeTextPolicy.text(for:strings:)`: short event time text.
  - `DateFormatterCache.formatter(…)`: instead of a new `DateFormatter()`.

## Identity and pairing rules

- The only member ID is the CloudKit `userRecordID` (`_xxx`), cached as `SettingsStore.currentMemberID` (`"local-user"` until known). There is no pairing ID or local UUID; don't add migration paths for the old ones.
- The partner is the `ownerName` of the accepted shared zone (`partnerShareOwnerID`), checked against the accepted participants of my outgoing share. Compare only `_`-prefixed IDs.
- `TwoPersonPairingPolicy.resolve` alone decides who the partner is, which stale zones to leave, and when there is a conflict. During a conflict, sync uploads and imports no calendar data until the user picks a partner.
- Never remove an extra accepted participant automatically, and never accept a share from someone else without the user's confirmation (`ShareAcceptanceGuardPolicy`).
- **Never set `share.publicPermission` back to `.none` on a live link share**: CloudKit removes everyone who joined, including the partner. Accounts that can't create link shares (China mainland) get a share that is invite-only from the start (decisions 0022 and 0023 in `pairing-sync-integrity`).
- Show the partner by nickname only: `partnerNoteName`, then the synced `MemberProfile.displayName`, then "Partner". Never show an iCloud email address or phone number.

## CloudKit and sync rules

- `SyncCoordinator.foregroundSync` is the single pipeline. SwiftData is only a local cache; own events are rebuilt from EventKit on every sync.
- My data lives in my private zone `CoupleSpace`, under the root record `couple-space-root`, so one CKShare covers it. My own cross-device settings (`OwnSettings`) live in a separate zone that is never shared.
- The partner's data is read from the shared database, where the zone owner decides `ownerMemberID`. Comments and replies on the partner's records are written to the partner's zone.
- History access requests travel as `EventInvitation` records whose name starts with `history-access-request:`.
- `ZoneChangeFeed` downloads only changes but always returns the whole zone. `purgeStalePartnerMirrors` and `replaceOwnMirrors` treat a missing record as deleted, so never pass them a partial list. List any new record type or key that sync reads this way in `CloudKitForegroundQueryPolicy`.
- Every device uploads its own events. A Mac first adopts the iPhone's existing record by `stableKey`, so the partner doesn't see duplicates (`pairing-sync-integrity` decision 0017).

## Build configurations

- Debug defines `LOCAL_SIGNING`, which turns CloudKit off. The smoke script overrides this to use the Development environment.
- Release uses the Production CloudKit environment, with real user data. Never run tests or probes against someone's real data.

## Local files

- Screenshots, logs and other captures go in `.screenshots/` (gitignored), not in folders outside the checkout.
- Move untracked files to the Trash instead of using `rm -rf`; git can't bring them back.
