# Mac DMG (Direct Download Outside the Mac App Store)

[简体中文](mac-dmg.md) | **English**

In addition to the Mac App Store, the Mac app is distributed as an Apple-notarized DMG on [GitHub Releases](https://github.com/siliconhiker/OurDays/releases/latest) and [ourdays.cn](https://ourdays.cn/mac/OurDays.dmg). Both are the exact same app (same Bundle ID, same iCloud container) and sync with your iPhone identically; keep only one copy installed on a Mac. See [decision 0003](plantree/plans/releases/decisions/0003-mac-dmg-direct-distribution.md) for the rationale.

## One-Time Setup (on the Build Mac)

Choose either credential option:

**A. Cloud-managed Developer ID certificate + App Store Connect API key notarization (recommended)**: sign in to Xcode with an Admin Apple Account that has "Access to Cloud Managed Developer ID Certificates" enabled in App Store Connect, so Xcode signs the exported app with Apple's cloud-managed certificate. Notarization uses an App Store Connect API key (place the `.p8` file at `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8` and pass `ASC_KEY_ID` and `ASC_ISSUER_ID`). Because API keys themselves do not have cloud-signing permission, the key is used only for notarization by default; set `ASC_SIGN_WITH_KEY=1` only if you want signing to use the key too. Without a local Developer ID private key, the outer DMG container is unsigned; Gatekeeper verifies the notarized and stapled `.app` inside.

**B. Local Developer ID certificate + notarytool credentials**:
1. Sign in to Xcode with the **Account Holder's** Apple ID → Settings → Accounts → Manage Certificates → "+" → Developer ID Application (Admins cannot create this certificate). Export a `.p12` backup after creating it.
2. Generate an app-specific password at `account.apple.com`, then run:
   ```bash
   xcrun notarytool store-credentials OurDays-notary --apple-id <Apple ID> --team-id 3SF92B92JF
   ```
When a local certificate is available, the DMG container itself is also signed, notarized, and stapled.

You do not need to create a Developer ID provisioning profile (with iCloud and push entitlements) manually: the script passes `-allowProvisioningUpdates`, so Xcode generates it automatically during export.

## Every Release

```bash
ASC_KEY_ID=<KEY_ID> ASC_ISSUER_ID=<ISSUER_ID> \
NOTES_ZH="这一版修了什么" NOTES_EN="What changed" Scripts/release-mac-dmg.sh
```

The script builds locally and uploads nothing on its own:

1. Archives the Release Mac Catalyst app with `DIRECT_DISTRIBUTION` and Hardened Runtime enabled (Mac App Store archives are unaffected).
2. Exports the Developer ID–signed `.app` using `Scripts/ExportOptions.DeveloperID.plist`.
3. Verifies required entitlements: iCloud container, Production environment, CloudKit, push (`production`), App Sandbox, and Calendar access. Stops immediately if any is missing so a broken build that cannot sync is never shipped.
4. Notarizes and staples the `.app`, packages the DMG (with an Applications shortcut), signs/notarizes/staples the DMG as well when a local certificate is present, and verifies with `spctl` against Gatekeeper.
5. Writes `docs/site/mac/latest.json` (version, build, download URL, minimum macOS, SHA-256, and file size).

At the end, the script prints the release commands — run them in order:

1. `gh release upload vX.Y build/mac-dmg/OurDays-X.Y.dmg --clobber` (create the GitHub Release first if it does not exist yet).
2. `scp build/mac-dmg/OurDays-X.Y.dmg tencent:/usr/share/nginx/html/mac/`, then copy it on the server to `mac/OurDays.dmg` (the stable download URL used by the README and website buttons).
3. `scp docs/site/mac/latest.json tencent:/usr/share/nginx/html/mac/latest.json`, and commit `docs/site/mac/latest.json` to `main` (the GitHub fallback feed).

Upload the DMG before publishing `latest.json` so the app never prompts users for a version that is not downloadable yet.

## How Update Prompts Work

On launch and when returning to the foreground (at most once every 6 hours), the DMG build fetches `https://ourdays.cn/mac/latest.json`, falling back to `docs/site/mac/latest.json` in this repository if unreachable. When `build` is higher than the installed build, an alert appears once: clicking **Download** opens the DMG URL in the browser (drag the new version into Applications to replace it); clicking **Later** suppresses prompts for that build. **Us → More** also provides a permanent **Check for Updates** row. The Mac App Store build compiles this checker out (`DirectDistribution.isEnabled == false`) and never checks the feed.

## Local Test Packaging Only

```bash
Scripts/release-mac-dmg.sh --skip-notarize
```

Skips notarization; the resulting DMG only opens on the build Mac (other Macs will block it via Gatekeeper).
