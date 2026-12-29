<p align="center"><img src="docs/site/assets/appicon.jpg" width="96" alt="OurDays app icon"></p>

<h1 align="center">OurDays</h1>

<p align="center"><a href="README.md">简体中文</a> | <b>English</b></p>

<p align="center">
  A <b>strictly two-person</b> shared calendar for couples on <b>iPhone (iOS 18+) and Mac (macOS 15+)</b>. <b>Zero servers, zero accounts, zero third-party dependencies</b> — each partner chooses which system calendars to share, and everything syncs strictly inside your own two iCloud accounts via <code>CKShare</code>. <b>Fully open source and free forever.</b>
</p>

<p align="center">
  <a href="https://apps.apple.com/app/id6772868166"><img alt="App Store" src="https://img.shields.io/badge/App%20Store-OurDays-0D96F6?logo=apple&logoColor=white"></a>
  <a href="https://ourdays.cn"><img alt="Website" src="https://img.shields.io/badge/Website-ourdays.cn-ff7a59"></a>
  <a href="https://github.com/siliconhiker/OurDays/releases/latest"><img alt="Mac DMG" src="https://img.shields.io/badge/Mac-Download%20DMG-555?logo=apple&logoColor=white"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-green.svg"></a>
  <a href="https://github.com/siliconhiker/OurDays/actions/workflows/ios-ci.yml"><img alt="iOS CI" src="https://github.com/siliconhiker/OurDays/actions/workflows/ios-ci.yml/badge.svg"></a>
  <a href="https://linux.do"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX-DO-FFB003.svg?logo=data:image/svg%2bxml;base64,DQo8c3ZnIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyIgd2lkdGg9IjEwMCIgaGVpZ2h0PSIxMDAiPjxwYXRoIGQ9Ik00Ni44Mi0uMDU1aDYuMjVxMjMuOTY5IDIuMDYyIDM4IDIxLjQyNmM1LjI1OCA3LjY3NiA4LjIxNSAxNi4xNTYgOC44NzUgMjUuNDV2Ni4yNXEtMi4wNjQgMjMuOTY4LTIxLjQzIDM4LTExLjUxMiA3Ljg4NS0yNS40NDUgOC44NzRoLTYuMjVxLTIzLjk3LTIuMDY0LTM4LjAwNC0yMS40M1EuOTcxIDY3LjA1Ni0uMDU0IDUzLjE4di02LjQ3M0MxLjM2MiAzMC43ODEgOC41MDMgMTguMTQ4IDIxLjM3IDguODE3IDI5LjA0NyAzLjU2MiAzNy41MjcuNjA0IDQ2LjgyMS0uMDU2IiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZWNlY2VjO2ZpbGwtb3BhY2l0eToxIi8+PHBhdGggZD0iTTQ3LjI2NiAyLjk1N3EyMi41My0uNjUgMzcuNzc3IDE1LjczOGE0OS43IDQ5LjcgMCAwIDEgNi44NjcgMTAuMTU3cS00MS45NjQuMjIyLTgzLjkzIDAgOS43NS0xOC42MTYgMzAuMDI0LTI0LjM4N2E2MSA2MSAwIDAgMSA5LjI2Mi0xLjUwOCIgc3R5bGU9InN0cm9rZTpub25lO2ZpbGwtcnVsZTpldmVub2RkO2ZpbGw6IzE5MTkxOTtmaWxsLW9wYWNpdHk6MSIvPjxwYXRoIGQ9Ik03Ljk4IDcwLjkyNmMyNy45NzctLjAzNSA1NS45NTQgMCA4My45My4xMTNRODMuNDI2IDg3LjQ3MyA2Ni4xMyA5NC4wODZxLTE4LjgxIDYuNTQ0LTM2LjgzMi0xLjg5OC0xNC4yMDMtNy4wOS0yMS4zMTctMjEuMjYyIiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZjlhZjAwO2ZpbGwtb3BhY2l0eToxIi8+PC9zdmc+"></a>
</p>

https://github.com/user-attachments/assets/42fc867b-9cdc-41ec-a2e4-041bf91b71c9

<p align="center"><sub>A short film under two minutes (Chinese narration with subtitles), also on <a href="https://ourdays.cn/#video">ourdays.cn</a>.<br>
⬇ <a href="https://github.com/siliconhiker/OurDays/raw/main/docs/site/assets/promo.mp4">Download mp4</a></sub></p>

---

## Highlights

- **Strictly two-person by design**: side-by-side two-lane day timeline ("Me" and "Partner"), full-width joint blocks for accepted invitations, **both local times on one screen when you're in different time zones**, "Day N together", third-party pairing conflict warnings, and clean two-sided unpairing that purges ex-partner data.
- **Zero servers, zero accounts, 100% your own iCloud**: no backend, no ads, no subscriptions, and no third-party SDKs — built directly on Apple CloudKit private zones and `CKShare`, open source and free forever.
- **Works with every calendar already on your device**: mirrors iCloud, Google, Outlook, and local calendars through EventKit without uploading any credentials; provides a **global** 4-level sharing visibility setting (full details / title + location / busy only / hidden) and shares events from the pairing day onward by default (pre-pairing history requires partner approval).
- **Built-in invitations, comments & instant server-free push**: tap "+" to create an event and invite your partner in one step (accepted invites write into their system calendar); comment on events with avatars and an Activity feed (even before your own event finishes syncing); receive instant visible iCloud pushes in seconds via `CKQuerySubscription` + `PartnerNudge`.
- **Native iPhone & Mac experience**: App Store and Apple-notarized Mac DMG share the exact same iCloud data; your own devices on the same Apple ID seamlessly relay settings via `OwnDevices` and deduplicate events by `stableKey`; foldable- and wide-screen-ready, with China mainland iCloud pairing via iOS 26 / macOS 26 Share Access Requests (phone/email fallback on iOS 18–25).

## Screenshots

| Two-column day view | Event details and comments | Us: Day N together | Nickname and avatar |
| --- | --- | --- | --- |
| ![Two-column day view](docs/site/assets/en/dayview.webp) | ![Event details with avatar comments](docs/site/assets/en/comments.webp) | ![Us tab: Day 1 together](docs/site/assets/en/pairing.webp) | ![Editing my avatar](docs/site/assets/en/profile.webp) |

Four standard tabs:

- **Calendar**: day / week two-lane timeline with side-by-side overlap layout, full-width joint events, a separate all-day row, dual time scales when your partner's zone is known and differs, and "+" quick create & invite.
- **Activity**: cross-event comment feed grouped by event, newest first, with unread count on the tab badge.
- **Invites**: to-do queue for incoming invitations and pre-pairing history requests; handled and expired items sink to the bottom.
- **Us**: four-step pairing guide / Day N together, nicknames & avatars, EN/ZH language toggle, shared calendars & visibility, dual time zones & time zone sync (nothing is sent by default), plus data recovery and full wipe.

## How It Works (At a Glance)

Each partner owns a private `CoupleSpace` zone in their own iCloud database where every shared record hangs under `couple-space-root`, exposed read-only to the other person through a single `CKShare`. **The zone's `ownerName` (CloudKit `userRecordID`) is the authoritative identity**: your own data writes to your private zone, while replies to your partner go into their shared zone. See [Architecture](docs/architecture.en.md) for all record types, the sync pipeline, and the full codebase map.

![OurDays sync architecture: two private zones, one CKShare each, read-only to the other side](docs/diagrams/sync-architecture.en.png)

### Data Safety at a Glance

Full FAQ in [Data Safety](docs/data-safety.en.md):

- **Where is my data?** Only in your own iCloud (shared `CoupleSpace` zone + unshared `OwnDevices` settings zone) and local cache — no servers, and source calendars are never modified.
- **Does it survive app updates?** Yes — iCloud data is untouched, local SwiftData performs lightweight migration, and caches rebuild cleanly from EventKit + iCloud if needed.
- **What happens on unpairing?** Deletes your `CKShare`, purges ex-partner comments + all invitations/history requests + all `PartnerNudge` records from your private zone, **leaves your partner's share**, and clears local partner state — both sides return to unpaired.
- **What about reinstall or adding a Mac?** When `OwnSettings` exists in `OwnDevices`, reinstalling or adding a second device automatically resumes your existing iCloud data without prompting so another active device can never be wiped by mistake; use **Us → More → Data & Recovery → Delete my iCloud data** for a full wipe.

## Install & Quick Build

- **iPhone & Mac App Store**: download from the [App Store](https://apps.apple.com/app/id6772868166) (iOS 18.0+ / macOS 15.0+).
- **Notarized Mac DMG**: download from [GitHub Releases](https://github.com/siliconhiker/OurDays/releases/latest) (or [ourdays.cn](https://ourdays.cn/mac/OurDays.dmg)) and drag OurDays to Applications. Same app and identical iCloud data as the Mac App Store build — keep only one copy on a Mac. Build & update details: [Mac DMG Guide](docs/mac-dmg.en.md).

Local Xcode build & tests (Debug defines `LOCAL_SIGNING`, turning CloudKit off so you can build the UI and run all unit tests without a paid Apple Developer account):

```bash
# Build for iOS Simulator
xcodebuild -project OurDays.xcodeproj -scheme OurDays \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Run unit tests (iOS Simulator)
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# Or run all 587 unit tests directly on Mac Catalyst (no simulator needed; matches PR CI)
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' test
```

To install on your own iPhone, see [Run on a Device with Your Own Apple Account](docs/run-on-device.en.md). See [Development & Operations Guide](docs/development.en.md) for CloudKit schema deployment, two-simulator smoke testing, and CI details.

## Documentation

- [Architecture & Codebase Map](docs/architecture.en.md) ([简体中文](docs/architecture.md)) — dual-zone CloudKit model, 8+1 record types, sync pipeline, server-free pushes, and full directory tree
- [Data Safety FAQ](docs/data-safety.en.md) ([简体中文](docs/data-safety.md)) — full 4-question FAQ, 30-day tombstone purge, history requests, and China mainland iCloud pairing
- [Development & Operations Guide](docs/development.en.md) ([简体中文](docs/development.md)) — build configs, Policy enum convention, schema deployment, two-simulator smoke tests, and CI
- [Mac DMG Direct Distribution](docs/mac-dmg.en.md) ([简体中文](docs/mac-dmg.md)) — Developer ID signing, notarization, release steps, and built-in update checks
- [Privacy Policy](docs/privacy-policy.en.md) ([简体中文](docs/privacy-policy.md)) and [Support](docs/support.en.md) ([简体中文](docs/support.md))
- [Interactive Sync Walkthrough](docs/sync-explainer/index.html) (Chinese only; download and open offline in a browser, covers core sync through v2.0)
- [Design Decisions (plantree)](docs/plantree/) and [Architecture Conventions (AGENTS.md)](AGENTS.md)

## License & Acknowledgements

Open source under the [MIT License](LICENSE): free to use, modify, and distribute with attribution.

Thanks to [SeemSeam/plan-tree](https://github.com/SeemSeam/plan-tree) for the planning workflow skill used during development (local tooling, not distributed with this repository).
