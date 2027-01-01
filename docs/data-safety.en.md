# Data Safety & Privacy FAQ

[简体中文](data-safety.md) | **English**

This document explains where OurDays stores your data, what happens on updates, unpairing, reinstalling or adding a second device, how sharing windows and 30-day tombstone purges work, and how China mainland iCloud pairing works. See [Architecture](architecture.en.md) for CloudKit record details and [Privacy Policy](privacy-policy.en.md) for the formal policy.

## The Four Data Safety Questions

### 1. Where is my data?

Your data lives in only two places — **no independent server ever touches it, and the developer cannot see anyone's data**:

- **Your own Apple iCloud private database**:
  - `CoupleSpace` zone: stores your mirrored calendar events (`EventMirror`), nickname and avatar (`MemberProfile`; a time zone is added only after you turn on "Follow device time zone" or fix one by hand; turning it off keeps the last zone, marked as turned off; after you change partners it is not sent to the new one automatically, and a zone already written is cleared), shared interactions (`EventInvitation`, `EventComment`, `PartnerNudge`), and root record `couple-space-root`. One `CKShare` exposes this zone read-only to your paired partner; your partner can only write back responses directed at you (comments on your events, invitation/history replies, and lightweight `PartnerNudge` push records).
  - `OwnDevices` zone: stores an unshared `OwnSettings` record that relays your personal preferences (partner note & avatar override, selected calendars, global default visibility, language, pairing day, whether your time zone is followed, fixed or not shared) strictly across devices signed into **your own Apple ID** (such as your iPhone and Mac). **Your partner cannot read this zone.**
- **On-device local cache**: SwiftData is used purely as a local cache (`cloudKitDatabase: .none`), with settings and pairing state in `UserDefaults`.

**About your system calendars & visibility**:

- OurDays reads only the calendars you explicitly select through EventKit (whether iCloud, Google, Outlook, or local calendars). It uploads no calendar credentials and never modifies your existing system calendar events.
- When you deselect a calendar, the next sync takes back the events it had shared: your partner no longer sees them, and their title, location, notes and URL are cleared from the iCloud record. Selecting it again brings the events and their comments back; after 30 days the withdrawn records and their comments are deleted for good.
- The only writes to Apple Calendar happen when you tap "+" to create a new event or accept an invitation from your partner.
- Sharing visibility is a **global 4-level setting** (**Us → What partner can see**): **Full details / Title + location / Busy only / Hidden**, applied across all calendars you choose to share.

### 2. Does my data survive app updates?

**Yes.**

- Updating OurDays never touches iCloud data. The local SwiftData cache performs lightweight migration, and settings/pairing state stay in `UserDefaults`.
- Even if the local cache were damaged or cleared, the next sync rebuilds it cleanly from EventKit and your iCloud zones.
- CloudKit schema changes are deployed to Production ahead of each release; additive fields are simply ignored by older versions without breaking compatibility.

### 3. What happens to my data when I unpair?

Tapping **Unpair** on the **Us** tab executes four steps in order so **both sides cleanly return to the unpaired state (Step 1)**:

1. **Deletes your outgoing `CKShare`**: your ex-partner immediately loses access to your `CoupleSpace` zone.
2. **Purges ex-partner records from your private `CoupleSpace` zone**: removes every comment **not written by you**, **all** invitations and pre-pairing history requests, and **all** `PartnerNudge` records (comments you wrote on your own events remain). Cleaning your private zone prevents ex-partner records from carrying over into a future share; even if this step fails while offline, `PartnerScopedDataPolicy` still filters out any record belonging to neither you nor your current partner at import time as a second layer of defense.
3. **Leaves your partner's share**: calls `deleteAcceptedSharedZones` to leave the accepted shared zone owned by your ex-partner, so they no longer see you as a participant on their share and both sides return to unpaired.
4. **Clears local partner data and pairing state**: wipes partner mirrors, comments, invitations, and pairing state from local storage. Events in Apple Calendar are completely untouched.

> Choosing **Replace with newcomer** in a third-party pairing conflict runs the exact same cleanup sequence.

### 4. What happens if I delete / reinstall the app, or add a second device (like a Mac)?

Deleting the app removes the local SwiftData cache and `UserDefaults` on that device, while your `CoupleSpace` zone, `OwnDevices` zone, outgoing `CKShare`, and accepted partner share all remain intact in iCloud.

- **Automatic resume when `OwnSettings` exists (no prompt)**: when you reinstall OurDays or install it on a second device (such as a Mac) signed into the same Apple ID, if `OwnSettings` already exists in `OwnDevices` (`ExistingICloudDataSecondDevicePolicy`), the app **automatically resumes your existing iCloud data without showing a keep-vs-delete prompt** — preventing an accidental tap on "Delete" from wiping the live data your other active device relies on. Your profile, partner note, selected calendars, global visibility, language, and pairing day carry over automatically with no re-pairing needed.
- **Reconciling deletes while the app was gone**: the first sync after reinstalling compares your cloud mirrors against your current system calendars (`OwnMirrorReconciliationPolicy`) and writes tombstones for events deleted while OurDays wasn't installed, so no ghost events linger for your partner.
- **When does the keep-vs-delete prompt appear?** Only if existing `CoupleSpace` cloud data is detected while `OwnSettings` is absent (for example, an older pre-`OwnDevices` install or after `OwnDevices` was removed). Before you choose, sync pauses so nothing is overwritten.
- **How to perform a full wipe**: go to **Us → More → Data & Recovery → Delete my iCloud data**. This deletes your `CKShare`, deletes the entire private `CoupleSpace` zone, leaves all accepted partner shared zones, **deletes the `OwnDevices` zone**, and purges all local SwiftData and `UserDefaults` state. Your Apple Calendar events remain untouched.

## Sharing Window & Pre-Pairing History Requests

- By default, OurDays **only shares events on or after your pairing day**, protecting pre-pairing calendar history.
- To view earlier events from before you paired, send a history request under **Us → Sharing range** for a specific date window. Once your partner approves it in the **Invites** tab, their device opens that time window for mirroring.

## 30-Day Tombstone Purge for Deleted Events

- When you delete a shared event from your system calendar, OurDays first marks its `EventMirror` with a `deletedAt` tombstone rather than immediately deleting the record (preserving comments on undo and letting your other devices converge cleanly).
- After **30 days** (`EventTombstonePurgePolicy`), the uploading device permanently hard-deletes the expired `EventMirror` record from iCloud along with any orphan comments attached to it in your private zone, and removes the local mirror and shadow rows.
- Events that move outside the shared time window are hard-deleted immediately without waiting 30 days.

## China Mainland iCloud Pairing & Fallback

Standard iCloud accounts use public link shares (`publicPermission = .readWrite`), where opening or pasting the link joins immediately.

China mainland iCloud accounts are restricted by Apple server policy from creating public link shares (`ShareTypeUnsupported`). OurDays detects this automatically and switches seamlessly to an **invite-only share** (`publicPermission = .none`); once paired, sync, comments, invitations, and unpairing behave identically:

- **iOS 26+ / macOS 26+ (recommended — one-tap Share Access Requests)**: OurDays enables `allowsAccessRequests` (via the `InProcessShareAccessRequests` entitlement). You still send a regular invite link (including via WeChat); when your partner opens or pastes the link, it submits an access request, and you tap **Approve** right on the pairing card (showing only their name components or "Partner" — OurDays never requests Contacts access or displays phone numbers/emails). When your partner shares back, OurDays recognizes them as the zone owner you already joined and **auto-approves the return share**.
- **iOS 18–25 / macOS 15 (fallback)**: because older OS versions do not support in-process access requests, OurDays explains the fallback and opens Apple's native share sheet so you can add your partner using the phone number or email registered to their Apple Account (also kept as a secondary fallback button on iOS 26+).
