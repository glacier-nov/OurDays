# OurDays Support

[简体中文](support.md) | **English**

Last updated: December 15, 2026 (v2.1)

OurDays is a strictly two-person shared calendar for couples on **iPhone (iOS 18.0+)** and **Mac (macOS 15.0+)**. Each partner mirrors selected system calendars into their own Apple iCloud share (`CKShare`) to view both schedules side by side, send event invitations, and comment on shared events.

## Getting Help

If you run into a problem or have feedback:

- **GitHub Issues (recommended)**: open an issue at [github.com/siliconhiker/OurDays/issues](https://github.com/siliconhiker/OurDays/issues).
- **Support email**: contact us using the support email address listed on the App Store page (web support page: https://ourdays.cn/support.html).

When reporting an issue, please include:

- What you were trying to do and what happened instead.
- Your device and OS version (iOS / macOS), plus whether you installed the Mac App Store build or the notarized Mac DMG build.
- Whether Calendar full access and the OurDays toggle under **Settings → Apple Account → iCloud** are enabled.
- If pairing failed, tap **Copy Diagnostics** in the error sheet and paste the output (contains no personal calendar events).
- Screenshots if they help explain the problem.

## Requirements

- **Operating system**: **iOS 18.0 or later** on iPhone; **macOS 15.0 or later** on Mac (available via the Mac App Store or the [Apple-notarized DMG](mac-dmg.en.md) — both share the exact same iCloud data, so keep only one copy installed per Mac).
- **iCloud account**: signed in to an Apple Account with iCloud Drive and the OurDays iCloud switch enabled.
- **Calendar permission**: full Calendar access granted so OurDays can read the calendars you select and write events for accepted invitations.

## Common Troubleshooting

- **China mainland iCloud accounts & link sharing**: handled automatically — OurDays switches to an invite-only share. On iOS 26 / macOS 26, send the link as usual and tap **Approve** on the pairing card when your partner requests access; on iOS 18–25 / macOS 15, OurDays opens Apple's share sheet to add your partner by their Apple Account phone number or email. See [Data Safety FAQ: China Mainland iCloud Pairing](data-safety.en.md#china-mainland-icloud-pairing--fallback).
- **Share link won't open inside WeChat or another messenger**: copy the invite link and paste it into OurDays on the **Us** tab to accept or request access directly.
- **Reinstalling or adding a second device (like a Mac)**: using the same Apple ID automatically resumes your existing iCloud data and settings with no re-pairing needed. To wipe all cloud data and start fresh, go to **Us → More → Data & Recovery → Delete my iCloud data**. See [Data Safety FAQ](data-safety.en.md).
- **Mac DMG updates**: the DMG build checks for updates automatically (and manually under **Us → More → Check for Updates**); download the new DMG and drag OurDays into Applications to replace it. See [Mac DMG Guide](mac-dmg.en.md).

## Privacy

Read the [OurDays Privacy Policy](privacy-policy.en.md) for details about calendar mirroring, iCloud sharing, and data deletion.
