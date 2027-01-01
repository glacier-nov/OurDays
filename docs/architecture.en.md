# Architecture & Codebase Map

[简体中文](architecture.md) | **English**

This document describes OurDays's dual-zone CloudKit sync architecture, all record types, the sync pipeline, server-free instant pushes, and the up-to-date codebase, test, and CI layout. See [Data Safety FAQ](data-safety.en.md) for privacy and lifecycle behavior, and [Development & Operations Guide](development.en.md) for local workflows and testing.

## Dual-Zone CloudKit Sync Architecture

Each partner owns a private `CoupleSpace` zone inside their own iCloud private database (`privateCloudDatabase`). Every shared record parents to the root record `couple-space-root`, so a single `CKShare` shares the entire zone with the partner, who reads it through `sharedCloudDatabase`. **The zone's `ownerName` (the CloudKit `userRecordID`) is the sole authoritative identity** — there is no custom account system and no `pairingID`.

![OurDays sync architecture: two private zones, one CKShare each, read-only to the other side](diagrams/sync-architecture.en.png)

- **EventKit is the single calendar entry point**: Google (CalDAV), Outlook (Exchange), iCloud, and local calendars are synced by the OS into one calendar store. OurDays talks to no calendar provider directly and uploads no credentials; it reads selected calendars through EventKit and writes `EventMirror` records into its own zone. Any calendar visible in Apple Calendar can be shared.
- **Write-path rule**: your own mirrors and profile write into your private `CoupleSpace` zone; interactions targeting your partner's records (commenting on their events, replying to their invitations/history requests, dropping a `PartnerNudge`) write into your partner's shared zone.
- **Mirrors are derived data**: your own `EventMirror` records are recomputed from EventKit on every sync. SwiftData is a local cache only (`cloudKitDatabase: .none`).
- **`mirrorKey` anchors records and comment threads**: formatted as `calendarID:eventID:occurrenceDate`, it serves simultaneously as the SwiftData primary key, CloudKit `recordName`, and comment `eventMirrorID`. When an event is rescheduled or a repeating series moves, `EventMirrorKeyPolicy` preserves the original `mirrorKey` using local shadow history so records and comments stay intact; because both sides derive it identically, you can even comment on your own event before it has synced.
- **`stableKey` deduplicates across your own devices**: EventKit assigns different `calendarIdentifier` and `eventIdentifier` values on your iPhone vs. your Mac. `EventStableKeyPolicy` hashes `EKCalendarItem.calendarItemExternalIdentifier` (plus occurrence date for recurring/detached occurrences, or calendar day for all-day occurrences) into `s1:<16-byte-sha256>` stored in `EventMirror.stableKey`, letting your iPhone and Mac recognize and update the same cloud record instead of duplicating events.

## CloudKit Record Types (8 Custom Types + `cloudkit.share`)

The schema lives in [`CloudKit/ShareCalSchema.ckdb`](../CloudKit/ShareCalSchema.ckdb) and defines **8 custom record types** plus the system sharing type **`cloudkit.share`**.

### Shared `CoupleSpace` Zone (7 Custom Types + `cloudkit.share`)

Every record below parents to `couple-space-root` and is covered by one `CKShare`:

| Record type | Purpose | Who writes, and where |
| --- | --- | --- |
| `CoupleSpace` | Root record `couple-space-root`; stores `ownerMemberID`, `schemaVersion`, `createdAt`, and hosts the `CKShare` | Owner writes to own private zone |
| `EventMirror` | Mirror of a system calendar event (`recordName = mirrorKey`), carrying global visibility, `deletedAt` tombstone, and cross-device `stableKey` | Owner's devices write to own private zone; partner reads only |
| `MemberProfile` | Nickname and avatar (photo `BYTES` / text / background color), converged by newest edit timestamp; plus, once "Follow device time zone" is on or a zone is fixed by hand, the time zone the partner should see and when it was confirmed (`timeZoneIdentifier`, `timeZoneReportedAt`; not written by default), written when the zone changes and otherwise confirmed at most once every 24 hours; turning it off keeps the zone, sets the time to 1970-01-01 as the "turned off" mark, and writes nothing after that; it is meant for the partner at that time only, so a new partner is never sent it automatically and a zone already written is cleared | Owner writes to own private zone |
| `EventInvitation` | Event invitations and status (`pending` / `accepted` / `declined` / `cancelled`); **pre-pairing history access requests** also travel as this type with a `history-access-request:` `recordName` prefix | Sender writes to own private zone; responder writes status back to sender's shared zone |
| `EventComment` | Event comments; `eventMirrorID` points to `mirrorKey` (or invitation ID for joint events), with edit, delete, and read state | Comments on own events go to own zone; comments on partner's events go to partner's shared zone |
| `PartnerNudge` | Ephemeral push-inbox record (`nudge:<kind>:<invitationRecordName>`, or `nudge:time-zone-sync:<UTC day>` for a time zone reminder; holds `kind` and `text`) written to trigger an immediate visible push from the partner's private database; auto-purged by the receiver after 7 days and deleted on unpair | Sender writes to the **partner's shared zone** right after saving an invitation or reply, or on tapping Remind |
| `CalendarAccessRequest` | Declared in schema and used as the local SwiftData model; transported over CloudKit via prefixed `EventInvitation` records | Same as `EventInvitation` |
| `cloudkit.share` | CloudKit system share attached to `couple-space-root`; link-based for standard regions, automatically invite-only for China mainland accounts (`allowsAccessRequests` enabled on iOS 26 / macOS 26) | Created and deleted by zone owner |

### Unshared Private `OwnDevices` Zone (1 Custom Type)

- **`OwnSettings`**: lives in a separate, unshared private zone `OwnDevices` with a JSON `payload` (`OwnRelayedSettings`) and `updatedAt`. Relays user-owned settings between devices signed into the same Apple ID (merging part-by-part by newest timestamp): partner note & avatar override, selected calendars (matched by `EKSource.title` + calendar title), global default visibility, app language, last-seen Activity timestamp, pairing date & confirmation, unpair timestamp, Mac event-upload marker, and whether the time zone shown to the partner is followed, fixed or not shared, and for whom that was set. Your partner cannot read this zone.

### Local-Only SwiftData Model (Never Synced)

- **`LocalEventShadow`**: stays on device in SwiftData; stores each local event's last-uploaded fingerprint, occurrence timestamp, and `lastUploadedAt` to upload only changed mirrors, detect local deletes, and keep `mirrorKey` stable when events move.

## Sync Pipeline

The app runs a single serialized sync pipeline, `SyncCoordinator.foregroundSync`, on `@MainActor` for both foreground and background triggers. The order is deliberate: **compute everything locally first, resolve pairing before touching the cloud**, and abort without uploading or importing a single byte when a pairing conflict exists.

![What one OurDays sync does: compute locally, settle pairing, then touch the cloud](diagrams/sync-pipeline.en.png)

Key details:

- **Step 03 (local deletes & tombstone purge)**: diffs EventKit against `LocalEventShadow` to emit `deletedAt` tombstones for removed events (events leaving the shared time window are hard-deleted immediately). Tombstones are permanently hard-deleted from iCloud after 30 days by `EventTombstonePurgePolicy`, along with any orphan comments attached to them in your private zone.
- **Step 05 (changed-only writes)**: uploads only mirrors marked changed by `LocalEventShadow`; the root record and `MemberProfile` save only when fields actually changed, preventing unnecessary saves from triggering partner silent pushes and burning Apple's push budget.
- **Step 06 (incremental per-zone fetch via `ZoneChangeFeed`)**: sends **1 `CKFetchRecordZoneChangesOperation` per zone** with the stored change token to fetch only changes and deletions. `ZoneChangeFeed` maintains a complete local snapshot of each zone in Caches, merges deltas into it, and hands the full zone to each importer so stale-record removal still compares against the full list; a record leaves the snapshot only when CloudKit reports a deletion. An expired token, a snapshot older than 7 days, a changed query signature, or an account switch triggers a full download. On import, `ownerMemberID` is always overwritten with the zone's `ownerName`.
- **Step 07 (optimistic decision retries & notifications)**: accept / decline / approve actions in the UI write optimistically and upload once; failed decisions are retried here. Afterwards, `LocalNotificationPolicy` posts local notifications only for the four qualifying kinds (partner comments on your event, incoming invitation, invitation response, history request / reply).

> **Interactive step-by-step walkthrough**: [`sync-explainer/index.html`](sync-explainer/index.html) (Chinese only; download and open offline in a browser) steps through CloudKit field changes during uploads, edits, deletes, comments, partner reads, incremental sync, and Mac settings relay (covers core sync through v2.0).

## Sync Triggers & Server-Free Instant Pushes

- **Foreground UI**: opening the app, switching tabs, or completing an edit calls `SyncCoordinator.syncIfIdle`; automatic syncs throttle to at least 60 s apart, while pull-to-refresh and manual Sync run immediately.
- **Silent pushes (background catch-up)**: one `CKDatabaseSubscription` on the private database and one on the shared database send `content-available` silent pushes, triggering `ShareCalBackgroundSyncRunner.runSync` immediately without the 60 s throttle.
- **Background refresh fallback**: `BGAppRefreshTask` (`com.leeberty.CoupleCalendar.refresh`) catches up if the OS drops a silent push, re-scheduling itself on each run with iOS's ~15 min minimum interval.
- **Server-free instant visible pushes**:
  - **Partner comments on your event**: because the comment is written into your own private zone, a `CKQuerySubscription` on new `EventComment` records lets iCloud deliver a visible push containing the comment body within seconds; once delivered, sync skips posting a duplicate local notification.
  - **Incoming invitation or invitation reply**: invitations live in their sender's zone, which the recipient's private database cannot query-subscribe to. After saving the invitation or response, the sender drops a tiny `PartnerNudge` (`kind`: `invitation`, `invitation-accepted`, or `invitation-declined`) into the **partner's shared zone**, firing a per-kind `CKQuerySubscription` on the recipient's private database. If the partner runs an older build or schema without `PartnerNudge`, the write is ignored and it falls back to silent push + local notification.

## Tech Stack & Codebase Map

### Tech Stack

- **UI & Platforms**: SwiftUI (`@Observable`), zero third-party dependencies, supporting **iOS 18.0+** (iPhone, including foldables & wide screens) and **macOS 15.0+** (Mac Catalyst, shipped via Mac App Store and Apple-notarized DMG).
- **Local storage**: SwiftData (local cache only, `cloudKitDatabase: .none`) + `UserDefaults` (`SettingsStore`).
- **Cloud sync & Calendar**: Native CloudKit APIs (`CKModifyRecordsOperation`, `CKFetchRecordZoneChangesOperation`, `CKShare`, database & query subscriptions — **no `CKSyncEngine`, no SwiftData CloudKit sync**) + EventKit.
- **Tests**: **592 XCTest unit tests** (compiling non-UI sources directly, no CloudKit mocks needed) + **10 XCUITests** (3 CI-runnable UI tests + 6 paired-simulator smoke UI tests + 1 script-driven simulator iCloud re-login test).

### Directory Structure

`OurDays/` is strictly layered with one-way dependencies: **App → Views → Services → Policies → Models**. Policies never reference services or persistence:

```text
OurDays/
├── OurDays/
│   ├── App/                               Entry point, process delegates, and all 6 entitlements files
│   │   ├── OurDaysApp.swift               @main, AppDelegate (BGTask, silent push, notification auth)
│   │   ├── ShareCalSceneDelegate.swift    Scene delegate, CKShare acceptance & replace-partner guard
│   │   ├── AppServices.swift              Service container & CloudKit feature flag
│   │   ├── Info.plist                     App config & BGTask identifiers
│   │   ├── OurDays.entitlements           iOS Development (CloudKit Dev + InProcessShareAccessRequests)
│   │   ├── OurDaysLocal.entitlements      iOS local no-account Debug (LOCAL_SIGNING)
│   │   ├── OurDaysProduction.entitlements iOS Production (App Store / Release)
│   │   ├── OurDaysMac.entitlements        Mac Catalyst Development (App Sandbox + Calendar access)
│   │   ├── OurDaysMacLocal.entitlements   Mac Catalyst local no-account Debug
│   │   └── OurDaysMacProduction.entitlements Mac Catalyst Production (MAS / Developer ID DMG)
│   ├── Models/
│   │   └── Models.swift                   SwiftData models, enums, ModelContainer & local purge service
│   ├── Policies/                          Stateless pure decision layer (enum XxxPolicy + static funcs, zero I/O)
│   │   ├── PairingPolicies.swift          Two-person resolution, replace guard, reinstall recovery, ex-partner filter
│   │   ├── SyncPolicies.swift             Throttle, mirror delta, reinstall reconciliation, 30-day purge, BG refresh
│   │   ├── CloudKitPolicies.swift         Write routing, share hierarchy, region fallback, access requests, PartnerNudge, unpair cleanup
│   │   ├── OwnSettingsRelayPolicies.swift OwnDevices settings merge, calendar matching, pairing day & second-device resume
│   │   ├── OwnZoneReportPolicy.swift      When to report my time zone, which device writes it, settling after a save
│   │   ├── DirectDistributionPolicies.swift Mac DMG feed validation, build comparison & prompt throttling
│   │   ├── InvitationAndAccessRequestPolicies.swift Invitation expiry/withdraw/retry, history requests, shared window
│   │   ├── CommentPolicies.swift          Thread anchors, detail comment eligibility, unread dots
│   │   ├── ActivityAndNotificationPolicies.swift Activity feed grouping & four-kind local notification policy
│   │   ├── CalendarSourcePolicies.swift   EventKit auth, stable mirrorKey retention & stableKey hashing
│   │   ├── CalendarDisplayPolicies.swift  DateFormatterCache & immediate own-event display
│   │   ├── CalendarNavigationPolicies.swift Day/week date navigation
│   │   ├── DayTimelinePolicies.swift      Two-lane overlap layout & full-width joint event blocks
│   │   ├── AgendaPolicies.swift           Joint schedule, week agenda & focus routing
│   │   └── MemberIdentityPolicies.swift   Member ID normalization, nickname precedence & avatar rules
│   ├── Services/                          Execution layer (I/O, persistence, sync pipeline)
│   │   ├── SyncCoordinator.swift          Single foregroundSync pipeline, background sync runner & notification scheduler
│   │   ├── CloudKitCoupleSpaceService.swift All CloudKit I/O (zones, shares, subscriptions, access requests, cleanup)
│   │   ├── ZoneChangeFeed.swift           Incremental per-zone fetch & local full-zone snapshot cache
│   │   ├── CloudKitRecordMappers.swift    Pure CKRecord ↔ model mappers (changed fields only) & query field lists
│   │   ├── CalendarAccessService.swift    EventKit read/write wrapper
│   │   ├── EventServices.swift            EventMirror / Invitation / Comment mutators
│   │   ├── SettingsStore.swift            UserDefaults-backed settings & pairing state (@Observable)
│   │   └── DirectDistributionUpdater.swift Mac DMG update checker (compiled out of App Store builds)
│   ├── Views/                             SwiftUI screens (App target only)
│   │   ├── RootView.swift                 Four-tab shell, sheet/alert routing, conflict & recovery flows
│   │   ├── CalendarTabView.swift          Calendar tab (day/week toggle, two-lane container)
│   │   ├── DayTimeline/                   DayAlignedTimelineView.swift, DayTimelineChrome.swift, DayTimelineLane.swift
│   │   ├── WeekAgendaView.swift           Week agenda screen
│   │   ├── EventDetail/                   EventDetailView.swift, EventCommentsSection.swift
│   │   ├── ActivityTabView.swift          Activity tab
│   │   ├── InvitesTabView.swift           Invites tab (invitations & history requests)
│   │   ├── CreateInviteView.swift         Create own event / invite partner in one step
│   │   ├── Settings/                      SettingsTabView.swift, PairingStatusCard.swift, PairingGuideViews.swift,
│   │   │                                  AvatarEditorSheet.swift, HistoryRequestSheet.swift, DataRecoveryView.swift
│   │   ├── OnboardingSheets.swift         First-launch onboarding & pairing safety notes
│   │   ├── HierarchicalDatePickerSheet.swift Year/month/day picker
│   │   ├── DirectDistributionUpdateViews.swift Mac DMG update alert & Settings row
│   │   ├── DesignSystem.swift             OurDaysTheme, color identity, card/button styles, avatar views
│   │   └── CloudSharingController.swift   UICloudSharingController wrapper
│   ├── Diagnostics/                       Launch-argument-driven probes & smoke helpers
│   │   ├── LaunchDiagnosticPolicies.swift Argument parser
│   │   ├── LaunchDiagnostics.swift        Diagnostic runner (App target only)
│   │   └── CloudKitDiagnostics.swift      Account & shared-read probes
│   └── Resources/
│       ├── Assets.xcassets                App icons & accent color
│       ├── ShareCalStrings.swift          Hand-written EN/ZH strings, ICP & version helpers
│       └── InfoPlist.xcstrings            Localized Calendar permission prompts
├── OurDaysTests/                          592 XCTest unit tests (11 domain files, no @testable import)
│   ├── PairingTests.swift                 CloudKitTests.swift / SyncTests.swift
│   ├── CalendarMirrorTests.swift          InvitationAndAccessRequestTests.swift / CommentTests.swift
│   └── DayTimelineAndNavigationTests.swift ActivityAndNotificationTests.swift / SettingsAndStringsTests.swift
├── OurDaysUITests/                        10 XCUITests
│   ├── OurDaysUITests.swift               3 CI-runnable UI tests + 3 paired-simulator smoke UI tests
│   └── SimulatorICloudSignInTests.swift   1 simulator iCloud re-login test (script-driven; skipped in CI)
├── CloudKit/ShareCalSchema.ckdb           CloudKit schema source
├── Scripts/
│   ├── import-cloudkit-schema.sh          Schema completeness verification & Development import
│   ├── dev-pairing-smoke.sh               Unattended two-simulator CloudKit pairing & sync smoke test
│   ├── same-account-smoke.sh              Smoke test of an iPhone simulator and the Mac app on one Apple ID
│   ├── same-account-mac-agent.sh          Its half that runs in the Mac's test user
│   ├── smoke-common.sh                    Functions the smoke tests share
│   ├── upgrade-smoke.sh                   Smoke test of updating from the last release
│   ├── zone-change-smoke.sh               Smoke test of a phone that changes time zones
│   ├── sim-icloud-relogin.sh              Keychain-backed unattended simulator iCloud re-login
│   ├── release-mac-dmg.sh                 Mac Catalyst archive, Developer ID sign, notarize, DMG & latest.json
│   ├── ExportOptions.AppStoreUpload.plist / ExportOptions.TestFlight.plist / ExportOptions.DeveloperID.plist
│   └── dmg/                               DMG Finder background sources & dmgbuild config (background.html, background.png, background@2x.png, dmgbuild-settings.py)
├── .github/workflows/ios-ci.yml           GitHub Actions CI workflow
├── .github/workflows/rerun-unstarted-ci.yml  Reruns CI that got no Mac
└── docs/                                  Bilingual docs, diagrams (diagrams/), walkthrough (sync-explainer/), site (site/), decisions (plantree/)
```

### CI Workflow (`.github/workflows/ios-ci.yml`)

- **Docs-only changes skipped**: commits touching only `**.md`, `docs/**`, or `LICENSE` are ignored via `paths-ignore` and never start a macOS runner.
- **Pull requests to `main`**: runs on one `macos-15` machine, one after the other — all 592 unit tests in `OurDaysTests` directly as a **Mac Catalyst** bundle (avoiding the multi-minute iOS simulator boot overhead), then an unsigned universal (`arm64 x86_64`) Release Mac Catalyst build to catch iOS-only API regressions in SwiftUI views.
- **Pushes to `main` & manual dispatch**: creates and boots an iOS Simulator, runs all unit tests plus the 3 CI-runnable UI tests in the `OurDays` scheme (retrying failures up to 3 iterations), then the universal Release Mac Catalyst build on the same machine. The two-simulator iCloud smoke test requires signed-in Apple Accounts and runs locally.
- **Automatic rerun when no Mac was free (`rerun-unstarted-ci.yml`)**: GitHub cancels a job that gets no macOS machine within 15 minutes; this Linux job then reruns it, at most twice.
