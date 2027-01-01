# OurDays Privacy Policy

[简体中文](privacy-policy.md) | **English**

Published at https://ourdays.cn/privacy-en.html (English) and https://ourdays.cn/privacy.html (中文).

Last updated: December 30, 2026 (v2.2, iPhone & Mac)

OurDays is a private calendar app for two people on iPhone and Mac. It helps two paired users view the system calendars they choose side by side, send each other event invitations, and comment on shared events.

## Data the App Uses

OurDays accesses only the calendars you explicitly select after granting calendar permission. Depending on your global visibility setting (Full details / Title + location / Busy only / Hidden), shared calendar mirrors may include the event title, time, location, notes, URL, source calendar name, and calendar color.

OurDays also stores the following in your own iCloud account:

- **Shared couple space (`CoupleSpace` zone)**: app-created event invitations and pre-pairing history requests, event comments and read state, basic profile information (nickname, avatar photo or text, and avatar color), your time zone (not sent by default; written only after you turn on "Follow device time zone" or fix a zone by hand, and only as the zone identifier and when it was confirmed, never your location; after you turn it off it is no longer updated, and your partner sees that you turned it off along with the last zone sent; if you change partners, it is not sent to the new partner automatically, and a zone already written is cleared), and the iCloud account identifier (`userRecordID`) needed for CloudKit sharing (the app never displays your email address or phone number).
- **Server-free push inbox (`PartnerNudge`)**: when you send or respond to an invitation, or remind your partner to sync their time zone, the app writes a minimal nudge record (event type and invitation title only; a time zone reminder holds just its type) into your partner's shared zone so Apple iCloud can deliver an immediate visible push notification. These records are **automatically purged after 7 days** by the receiver and deleted immediately on unpairing.
- **Same-Apple-ID settings relay (`OwnDevices` zone)**: relays your personal preferences (partner note, selected calendars, global default visibility, app language, pairing day, and how your time zone is shared) across your own iPhone and Mac signed into the same Apple ID. This zone is **never shared** and cannot be read by your partner.

## How Data Is Stored

OurDays stores data locally on your device (SwiftData cache and `UserDefaults`) and in your own Apple iCloud account using CloudKit so that selected information can sync between you, your own devices, and your paired partner. Shared data in `CoupleSpace` is visible only to the partner included in that CloudKit share.

OurDays **does not operate an independent server and does not sell personal data**.

## Tracking and Advertising

OurDays contains no advertising SDKs and no third-party analytics SDKs, and does not track you across apps.

## Data Sharing

Shared calendar mirrors, invitations, comments, and push-inbox nudges are shared only with the single partner you pair with through iCloud sharing. Data may also be processed by Apple as part of iCloud, the App Store, and the device operating system.

## Deleting Data

- **Unpairing**: tapping **Unpair** on the **Us** tab deletes your `CKShare`, purges your ex-partner's comments, all invitations/history requests, and all `PartnerNudge` records from your private zone, and leaves your partner's share.
- **Deleting all iCloud data**: going to **Us → More → Data & Recovery → Delete my iCloud data** deletes your `CKShare`, wipes both your `CoupleSpace` and `OwnDevices` private zones, leaves all accepted partner shared zones, and clears local cached data and settings.
- **Uninstalling**: you can stop using OurDays at any time by deleting the app from your device. Events created in your local Calendar remain under your control in Apple Calendar.

For full details on updates, reinstalling, multiple devices, and 30-day tombstone cleanup, see the [Data Safety FAQ](data-safety.en.md).

## Contact

For support or privacy questions, see [OurDays Support](support.en.md) (or https://ourdays.cn/support.html).
