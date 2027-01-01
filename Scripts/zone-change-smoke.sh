#!/usr/bin/env bash
# Real-iCloud smoke test of A PHONE THAT CHANGES TIME ZONES while it follows the system zone
# (calendar-ux-fixes decision 0008): with the app open, in the background, and closed. What
# counts is that the app notices by itself: after the switch is on, no step asks it to sync.
#
# The simulators read the whole Mac's time zone, which this script never touches. `TZ` moves
# one app process instead: Foundation looks there first, also when the app has it read the
# system zone anew. So everything from that read on is the real thing; how iOS itself changes
# the zone is not covered.
#
# Prerequisite: Owner and Partner are paired (dev-pairing-smoke.sh or upgrade-smoke.sh).
# Usage: Scripts/zone-change-smoke.sh [--skip-build]
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"
LOG_PREFIX="zone"
SHOTS="$ROOT_DIR/.screenshots/zone-change"

build_smoke_app "${1:-}"
log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null
if [ "${SKIP_ICLOUD_PRECHECK:-0}" != "1" ]; then
  icloud_precheck "$OWNER_UDID" "Owner" owner
  icloud_precheck "$PARTNER_UDID" "Partner" partner
fi
OWNER_ID=$(read_default "$OWNER_UDID" currentMemberID)
[ "$OWNER_ID" != "(none)" ] && [ "$(read_default "$PARTNER_UDID" partnerShareOwnerID)" = "$OWNER_ID" ] \
  || fail "Owner and Partner are not paired; run Scripts/dev-pairing-smoke.sh first"
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  xcrun simctl install "$udid" "$APP_PATH"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
done

# Right after an update or a fresh install iOS asks about notifications, on top of the app.
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  TEST_RUNNER_SHARECAL_SMOKE_UI=1 TEST_RUNNER_SHARECAL_SMOKE_NAME="Smoke$(label "$udid")" \
    run_ui_test "$udid" testAnswersTheNotificationPrompt "$DERIVED/prompt.xcresult" \
    || fail "$(label "$udid"): a system prompt still covers the app"
done

watched() { grep -F "ShareCalDiag zoneWatch cloud=" "$CONSOLE_LOG" 2>/dev/null | tr -d '\r'; }
# arrives <step> <zone> <seconds>: the app itself put <zone> in the cloud, once.
arrives() {
  local step="$1" zone="$2" writes
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag zoneWatch cloud=\[timeZoneIdentifier=$zone " "$3" "$step: the app reports $zone by itself" >/dev/null
  sleep 15   # long enough for a second write to show
  writes="$(watched | grep -cF "cloud=[timeZoneIdentifier=$zone ")"
  [ "$writes" = 1 ] || fail "$step: $zone was written $writes times. Log: $(watched)"
  xcrun simctl terminate "$OWNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
}
partner_shows() { # partner_shows <step> <status:zone>
  local line
  line="$(zone_line "$PARTNER_UDID" "$1")"
  echo "$line" | grep -qF " partnerZone=$2 " || fail "$1: the partner should show $2. Log: ${line##* mode=}"
  log "$1: the partner shows $2 ✓"
}
two_clocks() { # two_clocks <udid> <profile name> <file name> <city in any language> [zone of this device]
  local result="$DERIVED/$3.xcresult"
  export TEST_RUNNER_SHARECAL_SMOKE_NAME="$2" TEST_RUNNER_SHARECAL_SMOKE_CITY="$4"
  unset TEST_RUNNER_SHARECAL_SMOKE_DEVICE_ZONE
  [ -z "${5:-}" ] || export TEST_RUNNER_SHARECAL_SMOKE_DEVICE_ZONE="$5"
  run_ui_test "$1" testDayViewNamesTheOtherCity "$result" || fail "$3: the day view doesn't name $4 (see $result)"
  rm -rf "${SHOTS:?}/$3"
  xcrun xcresulttool export attachments --path "$result" --output-path "$SHOTS/$3" >/dev/null || true
  log "$(label "$1"): the day view names $4 (screenshot in $SHOTS/$3) ✓"
}

# ---------- 1. Both follow their phones ----------
log "Both turn on \"follow the system zone\"..."
HERE="$(zone_line "$OWNER_UDID" "start" -ShareCalSetOwnZone following | zone_in_cloud | sed -n 's/^timeZoneIdentifier=\([^ ]*\) .*/\1/p')"
[ -n "$HERE" ] && [ "$HERE" != "none" ] || fail "the Owner did not report its zone"
zone_line "$PARTNER_UDID" "start" -ShareCalSetOwnZone following >/dev/null
partner_shows "start-seen" "synced:$HERE"

# ---------- 2. The zone changes while the app is open ----------
log "Owner lands in New York with the app open..."
launch_app "$OWNER_UDID" "zone-open" -ShareCalForceSync -ShareCalWatchOwnZone -ShareCalMoveDevice foreground America/New_York
wait_for_console "$CONSOLE_LOG" "ShareCalDiag moveDevice moved .* to=America/New_York state=foreground" $SYNC_TIMEOUT "the phone lands in New York" >/dev/null
sleep 5
[ "$(watched | wc -l | tr -d ' ')" = 1 ] || fail "open: something was written before the app heard of the change. Log: $(watched)"
# What iOS posts when the zone changes.
xcrun simctl spawn "$OWNER_UDID" notifyutil -p com.apple.system.timezone >/dev/null || true
xcrun simctl spawn "$OWNER_UDID" notifyutil -p SignificantTimeChangeNotification >/dev/null || true
arrives "open" America/New_York 120
grep -F "ShareCalDiag moveDevice" "$CONSOLE_LOG" | sed 's/.*ShareCalDiag /  /' >&2
partner_shows "open" "synced:America/New_York"
two_clocks "$PARTNER_UDID" SmokePartner "partner-sees-new-york" "纽约|New York"
two_clocks "$OWNER_UDID" SmokeOwner "owner-in-new-york" "纽约|New York" America/New_York

# ---------- 3. The zone changes while the app is closed ----------
# Without TZ the phone is back where the Mac is.
log "Owner is back in $HERE; the app was closed all the way..."
sleep 65   # past the 60 s in which a launch doesn't sync again
launch_app "$OWNER_UDID" "zone-closed" -ShareCalWatchOwnZone
arrives "closed" "$HERE" 120
partner_shows "closed" "synced:$HERE"

# ---------- 4. The zone changes while the app is in the background ----------
# in_background <step> <zone> <with|without the system's signal> <seconds away>
in_background() {
  local step="$1" zone="$2" paused seen
  log "Owner leaves the app and lands in $zone ($3 the system's signal, $4 s away)..."
  launch_app "$OWNER_UDID" "zone-$step" -ShareCalForceSync -ShareCalWatchOwnZone -ShareCalMoveDevice background "$zone"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag moveDevice ready" $SYNC_TIMEOUT "$step: the app is ready to leave" >/dev/null
  sleep 1
  xcrun simctl launch "$OWNER_UDID" com.apple.Preferences >/dev/null
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag moveDevice moved .* to=$zone state=background" 60 "$step: the phone lands in $zone" >/dev/null
  seen="$(watched | wc -l)"
  if [ "$3" = "with" ]; then
    sleep 8
    xcrun simctl spawn "$OWNER_UDID" notifyutil -p com.apple.system.timezone >/dev/null || true
    xcrun simctl spawn "$OWNER_UDID" notifyutil -p SignificantTimeChangeNotification >/dev/null || true
  fi
  sleep "$4"
  [ "$(watched | wc -l)" = "$seen" ] || log "$step: note: the zone was already reported in the background"
  xcrun simctl launch "$OWNER_UDID" "$BUNDLE_ID" >/dev/null
  arrives "$step" "$zone" 120
  # No such line when iOS suspended the app in the middle of a cloud read: not a failure.
  paused="$(grep -F "ShareCalDiag zoneWatch paused=" "$CONSOLE_LOG" | tail -1 | tr -d '\r' || true)"
  if [ -n "$paused" ]; then
    log "$step: iOS had suspended the app (${paused##*zoneWatch }); it reported $zone after coming back ✓"
  else
    log "$step: it reported $zone, but iOS never suspended the app, so this only covers an app that keeps running"
  fi
  partner_shows "$step" "synced:$zone"
}
# Back within the 60 s in which the app doesn't sync by itself: only the zone can be the reason.
in_background "background-short" Europe/London without 30
in_background "background-long" Asia/Tokyo with 90

# ---------- 5. A joint event on the screen says its new time ----------
log "Both have a joint event today..."
JOINT_TITLE="Zone Joint Event $$"
launch_app "$OWNER_UDID" "zone-invite" -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$JOINT_TITLE" \
  -ShareCalSeedInvitation -ShareCalSeedInvitationTitle "$JOINT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedInvitation succeeded" $DIAG_TIMEOUT "Owner invites" >/dev/null
launch_app "$PARTNER_UDID" "zone-accept" -ShareCalAcceptInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag acceptInvitation succeeded" $DIAG_TIMEOUT "Partner accepts" >/dev/null
log "Owner has it on the screen and lands in New York..."
rm -rf "${SHOTS:?}/joint-event"
MOVED=0
TEST_RUNNER_SHARECAL_SMOKE_NAME=SmokeOwner TEST_RUNNER_SHARECAL_SMOKE_MOVE_TO=America/New_York \
  TEST_RUNNER_SHARECAL_SMOKE_TITLE="$JOINT_TITLE" \
  run_ui_test "$OWNER_UDID" testJointEventsSayTheTimeOfTheNewZone "$DERIVED/joint-event.xcresult" && MOVED=1
xcrun xcresulttool export attachments --path "$DERIVED/joint-event.xcresult" --output-path "$SHOTS/joint-event" >/dev/null || true
# Also after a failure: events of several runs side by side leave no room for their times.
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  launch_app "$udid" "zone-joint-cleanup" -ShareCalDeleteCalendarEventTitled "$JOINT_TITLE" -ShareCalForceSync
  wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "$(label "$udid") deletes the joint event" >/dev/null
done
[ "$MOVED" = 1 ] || fail "a joint event still says the time of the old zone, or the test could not read it (screenshots in $SHOTS/joint-event)"
log "Owner: the joint event says its New York time ✓"

# ---------- 6. A fixed zone and a switch that is off stay as they are ----------
log "Owner fixes Paris, then travels..."
zone_line "$OWNER_UDID" "pin" -ShareCalSetOwnZone Europe/Paris >/dev/null
BEFORE="$(zone_line "$OWNER_UDID" "pin-here" | zone_in_cloud)"
AFTER="$(SIMCTL_CHILD_TZ=America/New_York zone_line "$OWNER_UDID" "pin-away" | zone_in_cloud)"
[[ "$BEFORE" == "timeZoneIdentifier=Europe/Paris "* ]] && [ "$AFTER" = "$BEFORE" ] || fail "pin: '$BEFORE' became '$AFTER'"
partner_shows "pin" "synced:Europe/Paris"
log "Owner turns it off, then travels..."
zone_line "$OWNER_UDID" "off" -ShareCalSetOwnZone off >/dev/null
BEFORE="$(zone_line "$OWNER_UDID" "off-here" | zone_in_cloud)"
AFTER="$(SIMCTL_CHILD_TZ=America/New_York zone_line "$OWNER_UDID" "off-away" | zone_in_cloud)"
[ -n "$BEFORE" ] && [ "$AFTER" = "$BEFORE" ] || fail "off: '$BEFORE' became '$AFTER'"
partner_shows "off" "stopped:Europe/Paris"

# ---------- 7. Clean up ----------
zone_line "$PARTNER_UDID" "cleanup" -ShareCalSetOwnZone off >/dev/null
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
log "✅ PASS: a phone that follows the system zone reports a new one by itself, once, whether the app was open, closed or in the background, the partner shows it, the day view shows both clocks on both sides, a joint event on the screen says its new time, and neither a fixed zone nor a switched-off one travels along."
