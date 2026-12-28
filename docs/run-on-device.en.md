# Run on a Device with Your Own Apple Account

[简体中文](run-on-device.md) | **English**

The project is signed by the maintainer's team, which your Xcode cannot use. Switch to your own Team and Bundle ID and you get a separate OurDays: it installs alongside the App Store version and shares neither app data nor an iCloud container with it. It does read and write the **real system calendars** on the phone, so create a calendar just for testing.

## Pick a Path

| What you are checking | What you need | Where to look |
| --- | --- | --- |
| How merged changes behave on a device, pairing included | An iPhone only (two for pairing) | [TestFlight beta](#testflight-beta-no-build-needed) |
| Policy logic, strings, most UI | Xcode only, no device | [Development guide](development.en.md#running-unit--ui-tests) |
| UI, gestures, and system calendar access on a device | Free Apple Account | [Option A](#option-a-free-account-no-pairing) |
| Pairing, sync, comments, pushes | Paid Apple Developer Program | [Option B](#option-b-paid-account-pairing-and-sync) |

If your change touches pairing or sync and you have no paid account, run the unit tests, open the PR, and say in it that pairing was not verified on a device.

## TestFlight Beta (No Build Needed)

Install TestFlight on your iPhone, then open the [public link](https://testflight.apple.com/join/HurDYCT9). You don't need a developer account. Places are limited, so the link stops accepting testers when it is full.

- It only has changes that are merged and released to the beta, not your unmerged code. To run your own changes, use Option A or B below.
- It **replaces the App Store version** and reads and writes your and your partner's **real iCloud data**. Install over the existing app; don't delete it first. To go back, reinstall from the App Store.
- Report problems with a screenshot in TestFlight or open an issue. Cover real events before posting a screenshot publicly.

## Before You Build

Options A and B need the phone prepared first: connect it to the Mac, turn on Settings → Privacy & Security → Developer Mode, and restart. The switch only appears once the phone has been paired with a Mac ([Apple's guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)).

## Option A: Free Account (No Pairing)

Free accounts (Personal Teams) do not support iCloud or push notifications. The Debug configuration already turns CloudKit off (`LOCAL_SIGNING`) and uses an empty entitlements file, so there are **no capabilities to remove**:

1. Sign in to your Apple Account in Xcode → Settings → Accounts.
2. Open `OurDays.xcodeproj` and select the **OurDays** target → Signing & Capabilities → the **Debug** tab. Do not edit under All: Release carries iCloud and push, which a free account cannot sign.
3. Set Team to your Personal Team and Bundle Identifier to your own, such as `com.yourname.OurDays`.
4. Select your iPhone and run. If the phone says the developer is not trusted, trust yourself in Settings → General → VPN & Device Management.

The Us tab shows "Pairing is unavailable in this local build." That is expected. Free provisioning profiles expire after 7 days; run again to reinstall ([Apple's limits](https://developer.apple.com/support/compare-memberships/)).

## Option B: Paid Account (Pairing and Sync)

This overrides signing on the command line and changes no tracked files. The examples use `com.yourname.OurDays`.

**1. Register identifiers in the [developer portal](https://developer.apple.com/account/resources/identifiers/list) (once)**

- Create an iCloud Container: `iCloud.com.yourname.OurDays`.
- Create an App ID: `com.yourname.OurDays`, with **iCloud** (including CloudKit, assigned to that container), **Push Notifications**, and **iCloud Extended Share Access** enabled.

**2. Make your own entitlements file** (`build/` is git-ignored)

```bash
mkdir -p build
sed 's/iCloud\.com\.leeberty\.CoupleCalendar/iCloud.com.yourname.OurDays/' \
  OurDays/App/OurDays.entitlements > build/my.entitlements
```

This is the only place to change: the app uses `CKContainer.default()`, which follows the entitlements. `CloudKitCoupleSpaceService.containerIdentifier` is only used in diagnostics, so leave it alone. Keep `icloud-extended-share-access` too; without it, creating a share that accepts access requests crashes on iOS 26.

**3. Import the schema into your container** (once, then again whenever the schema changes)

```bash
xcrun cktool save-token --type management --method keychain
TEAM_ID=YOUR_TEAM_ID CONTAINER_ID=iCloud.com.yourname.OurDays \
  Scripts/import-cloudkit-schema.sh development
```

Do not skip this: CloudKit creates fields on the fly in Development, but not the query indexes.

**4. Build and install**

```bash
xcodebuild -project OurDays.xcodeproj -scheme OurDays -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/device \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID \
  PRODUCT_BUNDLE_IDENTIFIER=com.yourname.OurDays \
  CODE_SIGN_ENTITLEMENTS=build/my.entitlements \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
  build

xcrun devicectl list devices
xcrun devicectl device install app --device <device identifier> \
  build/device/Build/Products/Debug-iphoneos/OurDays.app
```

`SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG` drops `LOCAL_SIGNING`, which is what turns CloudKit on.

**5. Pair**

- Use two devices signed in to two **different** Apple Accounts, both running the **same** build. Its container differs from the App Store and TestFlight versions, so it cannot pair with them.
- Register both devices with your team. This project's own Development tests use iCloud accounts that belong to the team; if CloudKit rejects your second account, add it to your team and retry.
- Check pushes on real devices. This project's simulators do not receive CloudKit pushes.

## Before You Commit

Keep signing changes local. Option A edits `project.pbxproj`, so commit with `git add -p` and skip the `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` lines. Option B leaves nothing behind.
