#!/usr/bin/env bash
# Real-iCloud smoke test of AN UPDATE FROM THE LAST RELEASE: two people paired on the old
# version, with events, comments and an open invitation, update one after the other by
# installing this checkout's app over it. Covers the days in which only one of them has the
# new version, too.
#
# It starts from empty iCloud data (the button "delete iCloud data", on both TEST accounts):
# what a newer version left there would be nothing an old one's user has.
#
# Usage: Scripts/upgrade-smoke.sh [--skip-build]
#   FROM_TAG=v2.1   the release to update from; built once, in build/from-<tag>.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"
LOG_PREFIX="upgrade"
FROM_TAG="${FROM_TAG:-v2.1}"
OLD_ROOT="$ROOT_DIR/build/from-$FROM_TAG"
OLD_APP="$OLD_ROOT/build/dev-smoke/Build/Products/Debug-iphonesimulator/OurDays.app"
NEW_APP="$APP_PATH"

app_version() { echo "$(plutil -extract CFBundleShortVersionString raw "$1/Info.plist") ($(plutil -extract CFBundleVersion raw "$1/Info.plist"))"; }
installed_version() { app_version "$(xcrun simctl get_app_container "$1" "$BUNDLE_ID" app)"; }

# ---------- 0. Both apps, and empty iCloud data ----------
if [ ! -d "$OLD_APP" ]; then
  log "Building $FROM_TAG (Debug, Development CloudKit)..."
  [ -d "$OLD_ROOT" ] || git -C "$ROOT_DIR" worktree add --detach "$OLD_ROOT" "$FROM_TAG" >&2
  # Older tags predate the widget and the app-only signing override.
  old_entitlements_setting=CODE_SIGN_ENTITLEMENTS
  if grep -q 'OURDAYS_APP_ENTITLEMENTS =' "$OLD_ROOT/OurDays.xcodeproj/project.pbxproj"; then
    old_entitlements_setting=OURDAYS_APP_ENTITLEMENTS
  fi
  xcodebuild -project "$OLD_ROOT/OurDays.xcodeproj" -scheme OurDays \
    -configuration Debug -destination "platform=iOS Simulator,id=$OWNER_UDID" \
    -derivedDataPath "$OLD_ROOT/build/dev-smoke" \
    "$old_entitlements_setting=OurDays/App/OurDays.entitlements" \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
    build -quiet
fi
build_smoke_app "${1:-}"
log "Updating from $(app_version "$OLD_APP") to $(app_version "$NEW_APP")"
log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null
if [ "${SKIP_ICLOUD_PRECHECK:-0}" != "1" ]; then
  icloud_precheck "$OWNER_UDID" "Owner" owner
  icloud_precheck "$PARTNER_UDID" "Partner" partner
fi
log_app_info

# The old app has no launch argument for a second calendar, so the new one makes it.
LEFT_TITLE="Unchecked Before The Update $RANDOM"
start_empty() { # start_empty <udid> [launch argument...]
  local udid="$1"; shift
  xcrun simctl uninstall "$udid" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl install "$udid" "$NEW_APP"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
  launch_app "$udid" "$(log_name "$udid" empty)" -ShareCalPurgeSmokeTestData -ShareCalDeleteICloudData "$@"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteICloudData succeeded" $SYNC_TIMEOUT "$(label "$udid") starts with empty iCloud data" >/dev/null
}
log "Deleting both test accounts' OurDays data from iCloud..."
start_empty "$PARTNER_UDID"
start_empty "$OWNER_UDID" -ShareCalSeedSmokeCalendarEvent "$LEFT_TITLE"
LEFT_CALENDAR="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedSmokeCalendarEvent succeeded" $DIAG_TIMEOUT "Owner gets a second calendar" | tail -1 | tr -d '\r' | sed -n 's/.* id=//p')"
[ -n "$LEFT_CALENDAR" ] || fail "no ID for the second calendar"

# ---------- 1. Paired on the old version ----------
log "Pairing on $FROM_TAG..."
APP_PATH="$OLD_APP" pair_devices
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  [ "$(installed_version "$udid")" = "$(app_version "$OLD_APP")" ] || fail "$(label "$udid") does not run $FROM_TAG"
done

# ---------- 2. Events and comments on the old version ----------
# comment <device> <step> <title> <occurrence, or -> <text> [launch argument...]
comment() {
  local device="$1" step="$2" title="$3" occurrence="$4" text="$5"; shift 5
  [ "$occurrence" = "-" ] || set -- "$@" -ShareCalEventCommentOccurrence "$occurrence"
  launch_app "$device" "$(log_name "$device" "$step")" -ShareCalAddEventComment "$text" -ShareCalEventCommentTitle "$title" "$@"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "$step: $(label "$device") comments on '$title'" >/dev/null
}
# thread <device> <step> <title> <occurrence, or -> <text>...: syncs, finds every text in the
# event's thread, prints the name of the event's record.
thread() {
  local device="$1" step="$2" title="$3" occurrence="$4" line text key; shift 4
  local where=(-ShareCalProbeEventComments -ShareCalEventCommentTitle "$title")
  [ "$occurrence" = "-" ] || where+=(-ShareCalEventCommentOccurrence "$occurrence")
  launch_app "$device" "$(log_name "$device" "$step")" "${where[@]}"
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "$step: $(label "$device") reads '$title'" | tail -1 | tr -d '\r')"
  for text in "$@"; do
    echo "$line" | grep -qF "$text" || fail "$step: $(label "$device") misses '$text'. Log: ${line##*ShareCalDiag }"
  done
  key="$(echo "$line" | sed -n 's/.* key=//p')"
  [ -n "$key" ] || fail "$step: $(label "$device") has no record of '$title'. Log: ${line##*ShareCalDiag }"
  echo "$key"
}
joint_thread() { # joint_thread <device> <step> <text>...
  local device="$1" step="$2" line text; shift 2
  launch_app "$device" "$(log_name "$device" "$step")" -ShareCalProbeJointComments
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag jointComments count=" $DIAG_TIMEOUT "$step: $(label "$device") reads the joint event" | tail -1)"
  for text in "$@"; do
    echo "$line" | grep -qF "$text" || fail "$step: $(label "$device") misses '$text' on the joint event. Log: ${line##*ShareCalDiag }"
  done
}
invitation_is() { # invitation_is <device> <step> <status>
  local line
  launch_app "$1" "$(log_name "$1" "$2")" -ShareCalProbeInvitations
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag invitations count=" $DIAG_TIMEOUT "$2: $(label "$1") reads its invitations" | tail -1)"
  echo "$line" | grep -qF "$OPEN_ID:$3" || fail "$2: $(label "$1") should have the open invitation as $3. Log: ${line##*ShareCalDiag }"
}
stored() { # stored <udid> <key>: any type, on one line
  local plist
  plist="$(xcrun simctl get_app_container "$1" "$BUNDLE_ID" data)/Library/Preferences/$BUNDLE_ID.plist"
  plutil -extract "$2" xml1 -o - "$plist" 2>/dev/null | sed -n '/^<plist/,$p' | sed '1d;$d' | tr -d '\n\t' || true
}
KEPT_KEYS="currentMemberID partnerShareOwnerID pairingDate hasStartedPairing currentDisplayName partnerSyncedDisplayName outgoingShareParticipantIDs selectedCalendarIDs defaultVisibility hasCompletedInitialProfilePrompt hasResolvedExistingICloudDataPrompt"
settings_of() { local key; for key in $KEPT_KEYS; do echo "$key=$(stored "$1" "$key")"; done; }

OWN_TITLE="Own Comment Event $RANDOM"
SERIES_TITLE="Series Comment Event $RANDOM"
OPEN_TITLE="Own Comment Event Open $RANDOM"
# New every run: an event left over from an earlier one keeps the record name of its old
# time, which the comment's launch argument doesn't know.
THEIR_TITLE="Own Comment Event Theirs $RANDOM"
A1="old-owner-own-$RANDOM";    A2="old-partner-own-$RANDOM"
S1="old-owner-series-$RANDOM"; S2="old-partner-series-$RANDOM"
J1="old-owner-joint-$RANDOM";  J2="old-partner-joint-$RANDOM"
P1="old-partner-theirs-$RANDOM"; P2="old-owner-theirs-$RANDOM"
L1="old-owner-left-$RANDOM"

log "$FROM_TAG: an event, a daily series and a joint event, each with a comment from both..."
comment "$OWNER_UDID" "old-own1" "$OWN_TITLE" - "$A1" -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$OWN_TITLE"
comment "$OWNER_UDID" "old-series1" "$SERIES_TITLE" 3 "$S1" -ShareCalSeedDailySeriesTitled "$SERIES_TITLE"
thread "$PARTNER_UDID" "old-own2" "$OWN_TITLE" - "$A1" >/dev/null
comment "$PARTNER_UDID" "old-own3" "$OWN_TITLE" - "$A2"
thread "$PARTNER_UDID" "old-series2" "$SERIES_TITLE" 3 "$S1" >/dev/null
comment "$PARTNER_UDID" "old-series3" "$SERIES_TITLE" 3 "$S2"
comment "$PARTNER_UDID" "old-theirs1" "$THEIR_TITLE" - "$P1" -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$THEIR_TITLE"
thread "$OWNER_UDID" "old-theirs2" "$THEIR_TITLE" - "$P1" >/dev/null
comment "$OWNER_UDID" "old-theirs3" "$THEIR_TITLE" - "$P2"
launch_app "$OWNER_UDID" "upgrade-old-invite" -ShareCalSeedInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedInvitation succeeded" $DIAG_TIMEOUT "Owner invites" >/dev/null
launch_app "$PARTNER_UDID" "upgrade-old-accept" -ShareCalAcceptInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag acceptInvitation succeeded" $DIAG_TIMEOUT "Partner accepts" >/dev/null
launch_app "$OWNER_UDID" "upgrade-old-joint1" -ShareCalAddJointComment "$J1"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addJointComment succeeded" $DIAG_TIMEOUT "Owner comments on the joint event" >/dev/null
launch_app "$PARTNER_UDID" "upgrade-old-joint2" -ShareCalAddJointComment "$J2"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addJointComment succeeded" $DIAG_TIMEOUT "Partner comments on the joint event" >/dev/null

log "$FROM_TAG: an invitation that stays open..."
launch_app "$OWNER_UDID" "upgrade-old-open" -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$OPEN_TITLE" \
  -ShareCalSeedInvitation -ShareCalSeedInvitationTitle "$OPEN_TITLE"
OPEN_ID="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedInvitation succeeded" $DIAG_TIMEOUT "Owner invites again" | tail -1 | sed -n 's/.*seedInvitation succeeded id=\([^ ]*\).*/\1/p')"
[ -n "$OPEN_ID" ] || fail "no ID for the open invitation"
invitation_is "$PARTNER_UDID" "old-open" pending

# 2.1 left the events of an unchecked calendar with the partner. Checked for one launch only
# (the argument is read like the stored setting), then unchecked again.
log "$FROM_TAG: a calendar checked and unchecked again, whose event stays with the partner..."
CHECKED="$(plutil -extract selectedCalendarIDs json -o - "$(xcrun simctl get_app_container "$OWNER_UDID" "$BUNDLE_ID" data)/Library/Preferences/$BUNDLE_ID.plist")"
[[ "$CHECKED" == '["'*'"]' ]] || fail "unexpected calendar selection on $FROM_TAG: $CHECKED"
CHECKED="${CHECKED#[}"; CHECKED="${CHECKED%]}"
comment "$OWNER_UDID" "old-left1" "$LEFT_TITLE" - "$L1" -selectedCalendarIDs "($CHECKED,\"$LEFT_CALENDAR\")"
LEFT_KEY="$(thread "$PARTNER_UDID" "old-left2" "$LEFT_TITLE" - "$L1")"
launch_app "$OWNER_UDID" "upgrade-old-left3" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "Owner syncs without the calendar" >/dev/null
stored "$OWNER_UDID" selectedCalendarIDs | grep -qF "$LEFT_CALENDAR" && fail "$FROM_TAG kept the calendar checked, so this step proves nothing"
[ "$(thread "$PARTNER_UDID" "old-left4" "$LEFT_TITLE" - "$L1")" = "$LEFT_KEY" ] || fail "the leftover event changed its record on $FROM_TAG"

log "$FROM_TAG: what both sides have before the update..."
OWN_KEY="$(thread "$OWNER_UDID" "old-own4" "$OWN_TITLE" - "$A1" "$A2")"
SERIES_KEY="$(thread "$OWNER_UDID" "old-series4" "$SERIES_TITLE" 3 "$S1" "$S2")"
THEIR_KEY="$(thread "$PARTNER_UDID" "old-theirs4" "$THEIR_TITLE" - "$P1" "$P2")"
joint_thread "$OWNER_UDID" "old-joint3" "$J1" "$J2"
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
sleep 5   # settings reach the disk a moment after the app is gone
OWNER_SETTINGS="$(settings_of "$OWNER_UDID")"
PARTNER_SETTINGS="$(settings_of "$PARTNER_UDID")"
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  [ -n "$(stored "$udid" pairingDate)" ] || fail "$(label "$udid") has no pairing date on $FROM_TAG"
done

# ---------- Checks after an update ----------
old_threads_are_there() { # old_threads_are_there <device> <step> [the comments of later steps on the own event...]
  local device="$1" step="$2"; shift 2
  [ "$(thread "$device" "$step-own" "$OWN_TITLE" - "$A1" "$A2" "$@")" = "$OWN_KEY" ] || fail "$step: $(label "$device") has the event under another record"
  [ "$(thread "$device" "$step-series" "$SERIES_TITLE" 3 "$S1" "$S2")" = "$SERIES_KEY" ] || fail "$step: $(label "$device") has the series under another record"
  [ "$(thread "$device" "$step-theirs" "$THEIR_TITLE" - "$P1" "$P2")" = "$THEIR_KEY" ] || fail "$step: $(label "$device") has the partner's event under another record"
  joint_thread "$device" "$step-joint" "$J1" "$J2"
  log "$step: $(label "$device") has every event under its old record, with all comments ✓"
}
# one_record_each <step>: no event got a second record, the way it would if the new version
# named records differently.
one_record_each() {
  local title line starts
  for title in "$OWN_TITLE" "$SERIES_TITLE"; do
    launch_app "$OWNER_UDID" "$(log_name "$OWNER_UDID" "$1-records")" -ShareCalTwins probe-partner "$title"
    line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag twins action=" $DIAG_TIMEOUT "$1: Owner counts the records of '$title'" | tail -1 | tr -d '\r')"
    line="${line##*ShareCalDiag }"
    [[ "$line" =~ own=([0-9]+)\ shown=([0-9]+)\ starts=\[([0-9,]*)\] ]] || fail "$1: unexpected line: $line"
    starts="$(echo "${BASH_REMATCH[3]}" | tr ',' '\n' | sort -u | grep -c . || true)"
    [ "${BASH_REMATCH[1]}" -ge 1 ] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] && [ "$starts" = "${BASH_REMATCH[1]}" ] \
      || fail "$1: '$title' should have one record per start time. Log: $line"
    log "$1: '$title' has ${BASH_REMATCH[1]} record(s), one per start time ✓"
  done
}
update() { # update <udid> <settings before>
  local udid="$1" before="$2" now=""
  xcrun simctl install "$udid" "$NEW_APP"
  [ "$(installed_version "$udid")" = "$(app_version "$NEW_APP")" ] || fail "$(label "$udid") does not run the new app"
  launch_app "$udid" "$(log_name "$udid" "first-launch")" -ShareCalForceSync
  wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "$(label "$udid")'s first sync on the new version" >/dev/null
  xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
  for _ in $(seq 1 30); do
    now="$(settings_of "$udid")"
    [ "$now" = "$before" ] && break
    sleep 1
  done
  [ "$now" = "$before" ] || fail "$(label "$udid"): the update changed settings: $(diff <(echo "$before") <(echo "$now") || true)"
  log "$(label "$udid") runs $(app_version "$NEW_APP"): pairing, pairing date, nicknames and calendars are as before ✓"
}
zone_defaults_are() { # zone_defaults_are <device> <step> <what it shows of the partner's zone>
  local line
  line="$(zone_line "$1" "$2")"
  [ "$(echo "$line" | zone_in_cloud)" = "timeZoneIdentifier=none timeZoneReportedAt=none" ] \
    || fail "$2: $(label "$1") shares a zone nobody turned on. Cloud: $(echo "$line" | zone_in_cloud)"
  echo "$line" | grep -qF " dualZones=on mode=none partnerZone=$3 " || fail "$2: wrong defaults on $(label "$1"). Log: ${line##* partner=}"
  log "$2: $(label "$1") shows two clocks, shares no zone, and shows $3 for the partner ✓"
}

# ---------- 3. Only the Owner has updated ----------
log "Owner updates; Partner stays on $FROM_TAG..."
update "$OWNER_UDID" "$OWNER_SETTINGS"
zone_defaults_are "$OWNER_UDID" "half-zones" neverReported
old_threads_are_there "$OWNER_UDID" "half"
one_record_each "half"
CAL_KEY="$LEFT_KEY"
assert_record_withdrawn "$(record_probe "$OWNER_UDID" "upgrade-half-left-owner" "Owner reads the unchecked calendar's event")" "Owner after the update"
event_comments "$PARTNER_UDID" "upgrade-half-left-partner" "$LEFT_TITLE" "Partner looks for the unchecked calendar's event" | grep -q "count=0 (no persisted mirror)" \
  || fail "the partner still has the event of the calendar unchecked on $FROM_TAG"
log "half: the event $FROM_TAG had left with the partner is gone ✓"
old_threads_are_there "$PARTNER_UDID" "half-partner"
invitation_is "$PARTNER_UDID" "half-open" pending

log "New and old version talk to each other..."
N1="new-owner-$RANDOM"; N2="old-partner-$RANDOM"
comment "$OWNER_UDID" "half-new1" "$OWN_TITLE" - "$N1"
thread "$PARTNER_UDID" "half-new2" "$OWN_TITLE" - "$A1" "$A2" "$N1" >/dev/null
comment "$PARTNER_UDID" "half-new3" "$OWN_TITLE" - "$N2"
thread "$OWNER_UDID" "half-new4" "$OWN_TITLE" - "$A1" "$A2" "$N1" "$N2" >/dev/null
HERE="$(zone_line "$OWNER_UDID" "half-follow" -ShareCalSetOwnZone following | zone_in_cloud | sed -n 's/^timeZoneIdentifier=\([^ ]*\) .*/\1/p')"
[ -n "$HERE" ] && [ "$HERE" != "none" ] || fail "the Owner did not report its zone"
thread "$PARTNER_UDID" "half-new5" "$OWN_TITLE" - "$N1" "$N2" >/dev/null
[ "$(stored "$PARTNER_UDID" partnerSyncedDisplayName)" = "$(echo "$PARTNER_SETTINGS" | sed -n 's/^partnerSyncedDisplayName=//p')" ] \
  || fail "$FROM_TAG lost the partner's nickname when the zone fields came"
log "half: comments go both ways, and $FROM_TAG reads a profile with a zone in it ✓"

# ---------- 4. Both have updated ----------
log "Partner updates..."
xcrun simctl terminate "$PARTNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
update "$PARTNER_UDID" "$PARTNER_SETTINGS"
zone_defaults_are "$PARTNER_UDID" "both-zones" "synced:$HERE"
old_threads_are_there "$PARTNER_UDID" "both" "$N1" "$N2"
old_threads_are_there "$OWNER_UDID" "both-owner" "$N1" "$N2"
one_record_each "both"
log "Partner accepts the invitation that was open before the update..."
invitation_is "$PARTNER_UDID" "both-open" pending
launch_app "$PARTNER_UDID" "upgrade-both-accept" -ShareCalAcceptInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag acceptInvitation succeeded" $DIAG_TIMEOUT "Partner accepts the old invitation" >/dev/null
invitation_is "$OWNER_UDID" "both-accepted" accepted
UI_RESULT="$DERIVED/upgrade-ui.xcresult"
TEST_RUNNER_SHARECAL_SMOKE_UI=1 run_ui_test "$PARTNER_UDID" testPairedPartnerCalendarShowsOwnerEvent "$UI_RESULT" \
  || fail "the partner's calendar does not show the owner's event after the update (see $UI_RESULT)"
xcrun xcresulttool export attachments --path "$UI_RESULT" --output-path "$ROOT_DIR/.screenshots/upgrade-$(date +%Y%m%d-%H%M%S)" >/dev/null || true
log "both: the old invitation can be accepted, and the partner's calendar shows the event ✓"

# ---------- 5. Clean up ----------
log "Removing the throwaway events and switching the zone off..."
zone_line "$OWNER_UDID" "cleanup-zone" -ShareCalSetOwnZone off >/dev/null
launch_app "$OWNER_UDID" "upgrade-cleanup-series" -ShareCalDeleteSeriesTitled "$SERIES_TITLE" -ShareCalRemoveSmokeCalendar \
  -ShareCalDeleteCalendarEventTitled "$OWN_TITLE" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "Owner syncs the cleanup" >/dev/null
launch_app "$PARTNER_UDID" "upgrade-cleanup-partner" -ShareCalDeleteCalendarEventTitled "$THEIR_TITLE" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "Partner syncs the cleanup" >/dev/null
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
log "✅ PASS: updating from $(app_version "$OLD_APP") to $(app_version "$NEW_APP") keeps the pairing, its date, the nicknames and the checked calendars; every event keeps its record and its comments on both sides, also while only one of the two has updated; an event left behind by a calendar unchecked on the old version leaves the partner; two clocks are on, and no zone is shared until someone turns it on."
