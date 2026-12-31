#!/usr/bin/env bash
# Real-iCloud smoke test of MY TWO DEVICES: the Owner simulator and the Mac app, both on the
# Owner's test Apple ID, with the Partner simulator looking on. It covers what
# dev-pairing-smoke.sh (one device each) can't: my devices agreeing with each other, and the
# Mac's own sync rules (pairing-sync-integrity decision 0017).
#
# Prerequisites:
#   - Owner and Partner are paired: dev-pairing-smoke.sh passed on them before.
#   - A separate macOS user, signed in to the Owner's Apple ID, runs
#     Scripts/same-account-mac-agent.sh. Never use your own user: the app would sync your
#     own iCloud and calendars. Setup: docs/development.md.
# Usage:
#   Scripts/same-account-smoke.sh [--skip-build]
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"

LOG_PREFIX="same"
MAC="mac"                                        # the Mac app, where a simulator has a UDID
MAC_DERIVED="$ROOT_DIR/build/mac-dev"
MAC_SHARED="$ROOT_DIR/build/mac-second-device"   # requests to the agent, logs back
# The event in the ShareCal calendar. The partner has events of its own called "ShareCal E2E
# Smoke Test", so this title is new every run; the purge knows it by its prefix.
OTHER_TITLE="Own Comment Event $RANDOM$RANDOM"

# ---------- The Mac app ----------
# Another macOS user's app can't be launched from here, so its agent does that: a request
# file goes in (an ID, the log's name, then one launch argument per line), a log comes out.
launch_mac_app() { # launch_mac_app <console-log-name> [args...]
  local request_id log="$1"; shift
  request_id="$(date +%s)-$RANDOM"
  CONSOLE_LOG="$MAC_SHARED/outbox/$request_id-$log.log"
  printf '%s\n' "$request_id" "$request_id-$log" "$@" > "$MAC_SHARED/inbox/request.new"
  mv "$MAC_SHARED/inbox/request.new" "$MAC_SHARED/inbox/request"
}
build_mac_app() {
  log "Building the Mac app (Debug, Development CloudKit)..."
  xcodebuild -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
    -configuration Debug -destination "platform=macOS,variant=Mac Catalyst" \
    -derivedDataPath "$MAC_DERIVED" \
    CODE_SIGN_ENTITLEMENTS=OurDays/App/OurDaysMac.entitlements \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
    build -quiet
}
wait_for_mac_agent() {
  mkdir -p "$MAC_SHARED/inbox" "$MAC_SHARED/outbox"
  chmod 755 "$MAC_SHARED" "$MAC_SHARED/inbox"
  chmod 1777 "$MAC_SHARED/outbox"   # the other user writes its logs here
  printf '%s' "$OWNER_ID" | shasum -a 256 | cut -d ' ' -f 1 > "$MAC_SHARED/inbox/account"
  log "Waiting for Scripts/same-account-mac-agent.sh in the other macOS user (15 minutes at most)..."
  local deadline=$((SECONDS + 900)) beat
  until beat="$(stat -f %m "$MAC_SHARED/outbox/alive" 2>/dev/null)" && [ $(($(date +%s) - beat)) -lt 15 ]; do
    [ "$SECONDS" -lt "$deadline" ] || fail "the agent isn't running in the other macOS user"
    sleep 2
  done
}

# ---------- Steps ----------
# flip <device> <step> <launch argument> <true|false> [more launch arguments...]: moves the
# throwaway calendar's switch the way Settings does, syncs, and prints the app's line.
flip() {
  local device="$1" step="$2" argument="$3" selected="$4" line; shift 4
  launch_app "$device" "$(log_name "$device" "$step")" "$argument" "$@"
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag selectSmokeCalendar succeeded" $DIAG_TIMEOUT "$(label "$device") runs $argument" | tail -1)"
  echo "$line" | grep -q "selected=$selected keptAfterSync=true" || fail "$(label "$device"): its own sync undid $argument. Log: $line"
  echo "$line"
}
# switch_follows <device> <step> <true|false> [probe argument]: this device must have taken
# over the switch position my other device chose. Prints the app's line.
switch_follows() {
  local line
  launch_app "$1" "$(log_name "$1" "$2-switch")" "${4:--ShareCalProbeSmokeCalendar}" "$CAL_TITLE"
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag smokeCalendar selected=" $DIAG_TIMEOUT "$(label "$1") reads the calendar's switch" | tail -1)"
  echo "$line" | grep -q "selected=$3 " || fail "$2: $(label "$1") did not follow my other device (expected selected=$3). Log: $line"
  log "$2: $(label "$1") follows: ${line##*ShareCalDiag }"
  echo "$line"
}
record_is() { # record_is <device> <step> <shared|withdrawn>
  local line
  line="$(record_probe "$1" "$(log_name "$1" "$2")" "$2: $(label "$1") reads the event record")"
  "assert_record_$3" "$line" "$2: $(label "$1")"
  echo "$line" | grep -q " twins=0 " || fail "$2: the event has a second live record, so the partner sees it twice. Probe: $line"
}
# agree_on <step> <shared|withdrawn> <device that acted> <device that follows>: all three
# read the same record. The partner looks last, after both of my devices synced again, so
# one of them undoing what the other did would show.
agree_on() {
  record_is "$4" "$1" "$2"
  record_is "$3" "$1" "$2"
  record_is "$PARTNER_UDID" "$1" "$2"
  log "$1: Owner, Mac and Partner agree: $2 ✓"
}
comments_are_back() { # comments_are_back <step>
  local device line
  for device in "$OWNER_UDID" "$MAC" "$PARTNER_UDID"; do
    line="$(event_comments "$device" "$(log_name "$device" "$1-comments")" "$CAL_TITLE" "$1: $(label "$device") reads the thread")"
    echo "$line" | grep -qF "key=$CAL_KEY" && echo "$line" | grep -q "$CAL_COMMENT" && echo "$line" | grep -q "$CAL_REPLY" \
      || fail "$1: $(label "$device") did not get the same record back with both comments. Probe: $line"
  done
}
other_event_is() { # other_event_is <step> <there|gone>
  local line
  line="$(event_comments "$PARTNER_UDID" "$(log_name "$PARTNER_UDID" "$1-other")" "$OTHER_TITLE" "$1: Partner looks for the ShareCal calendar's event")"
  if [ "$2" = "there" ]; then
    echo "$line" | grep -q " key=" || fail "$1: the ShareCal calendar's event is gone from the partner. Probe: $line"
  else
    echo "$line" | grep -q "count=0 (no persisted mirror)" || fail "$1: the partner still has the ShareCal calendar's event. Probe: $line"
  fi
  echo "$line"
}

# ---------- 0. Build, check who is signed in, install ----------
build_smoke_app "${1:-}"
[ "${1:-}" = "--skip-build" ] || build_mac_app
log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null
if [ "${SKIP_ICLOUD_PRECHECK:-0}" != "1" ]; then
  icloud_precheck "$OWNER_UDID" "Owner" owner
  icloud_precheck "$PARTNER_UDID" "Partner" partner
fi

OWNER_ID=$(read_default "$OWNER_UDID" currentMemberID)
PARTNER_ID=$(read_default "$PARTNER_UDID" currentMemberID)
[ "$OWNER_ID" != "(none)" ] && [ "$PARTNER_ID" != "(none)" ] \
  && [ "$(read_default "$OWNER_UDID" partnerShareOwnerID)" = "$PARTNER_ID" ] \
  && [ "$(read_default "$PARTNER_UDID" partnerShareOwnerID)" = "$OWNER_ID" ] \
  || fail "Owner and Partner are not paired; run Scripts/dev-pairing-smoke.sh first"

wait_for_mac_agent
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  xcrun simctl install "$udid" "$APP_PATH"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
done

# ---------- 1. The Mac joins ----------
# A run that stopped halfway leaves the throwaway calendar's name in the selection my devices
# share, and a new calendar of a deleted one's name is never checked by itself: clear it.
log "Owner: clearing what an earlier run left of the throwaway calendar..."
flip "$OWNER_UDID" "start-clear" -ShareCalUncheckSmokeCalendar false -ShareCalSeedSmokeCalendarEvent "Leftover Event" >/dev/null
log "Owner: an event in the ShareCal calendar, and a sync..."
launch_app "$OWNER_UDID" "same-start-owner" -ShareCalRemoveSmokeCalendar \
  -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$OTHER_TITLE" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "owner's first sync" >/dev/null

log "Mac: carrying on with what is already in iCloud..."
launch_app "$MAC" "same-start-mac" -ShareCalRecoverExistingICloudData
JOINED=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag recoverExistingICloudData result" $DIAG_TIMEOUT "the Mac joins" | tail -1)
echo "$JOINED" | grep -q "phase=idle partner=$PARTNER_ID hasStartedPairing=1" \
  || fail "the Mac did not take over the pairing. Log: $JOINED"
CAL_KEY=$(other_event_is "join" there | sed -n 's/.* key=//p' | tail -1)
for device in "$MAC" "$PARTNER_UDID"; do
  line="$(record_probe "$device" "$(log_name "$device" "join")" "join: $(label "$device") reads the ShareCal event's record")"
  echo "$line" | grep -q " twins=0 cloud=\[live;" || fail "join: the Mac started another record for the same event. Probe: $line"
done
log "The Mac is paired and uses the record the Owner started ✓"

# ---------- 2. A calendar made and checked on one device is shared from both, once ----------
CAL_TITLE="Two Devices Event $RANDOM"
CAL_COMMENT="owner-on-two-devices-$RANDOM"
CAL_REPLY="partner-on-two-devices-$RANDOM"
log "Mac: a second calendar with an event ('$CAL_TITLE')..."
flip "$MAC" "made" -ShareCalCheckSmokeCalendar true -ShareCalSeedSmokeCalendarEvent "$CAL_TITLE" >/dev/null
# The selection reaches the iPhone in seconds, the calendar takes iCloud minutes. Until the
# iPhone has checked it, it must not look unchecked there (pairing-sync-integrity decision 0028).
log "Owner: syncs before the calendar is here, then flips another switch as soon as it is..."
switch_follows "$OWNER_UDID" "made" true -ShareCalProbeLateSmokeCalendar >/dev/null
switch_follows "$MAC" "made" true >/dev/null
log "Owner: comments on the event..."
launch_app "$OWNER_UDID" "same-seed-owner" -ShareCalAddEventComment "$CAL_COMMENT" -ShareCalEventCommentTitle "$CAL_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "owner comments on the event" >/dev/null
event_comments "$PARTNER_UDID" "same-seed-partner1" "$CAL_TITLE" "partner imports the event" >/dev/null
launch_app "$PARTNER_UDID" "same-seed-partner2" -ShareCalAddEventComment "$CAL_REPLY" -ShareCalEventCommentTitle "$CAL_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "partner replies" >/dev/null
CAL_KEY=$(event_comments "$PARTNER_UDID" "same-seed-partner3" "$CAL_TITLE" "partner reads the thread" | sed -n 's/.* key=//p')
[ -n "$CAL_KEY" ] || fail "the event has no record on the partner"
switch_follows "$MAC" "checked" true >/dev/null
agree_on "checked" shared "$OWNER_UDID" "$MAC"
comments_are_back "checked"

# ---------- 3. Uncheck and check again, from either device (pairing-sync-integrity decision 0026) ----------
uncheck_and_recheck() { # uncheck_and_recheck <step> <device that acts> <device that follows>
  log "$1: $(label "$2") unchecks the calendar..."
  flip "$2" "$1-off" -ShareCalUncheckSmokeCalendar false >/dev/null
  switch_follows "$3" "$1-off" false >/dev/null
  agree_on "$1-off" withdrawn "$2" "$3"
  other_event_is "$1-off" there >/dev/null
  log "$1: $(label "$2") checks it again..."
  flip "$2" "$1-on" -ShareCalCheckSmokeCalendar true >/dev/null
  switch_follows "$3" "$1-on" true >/dev/null
  agree_on "$1-on" shared "$2" "$3"
  comments_are_back "$1-on"
}
uncheck_and_recheck "owner" "$OWNER_UDID" "$MAC"
uncheck_and_recheck "mac" "$MAC" "$OWNER_UDID"

# ---------- 4. Uncheck the last calendar, from either device ----------
# With nothing left the app goes back to its own ShareCal calendar, on each device by
# itself; what my other device must learn is that this one was unchecked.
uncheck_last() { # uncheck_last <step> <device that acts> <device that follows>
  local line
  log "$1: only this calendar is checked, on both devices..."
  flip "$OWNER_UDID" "$1-only" -ShareCalCheckOnlySmokeCalendar true >/dev/null
  line="$(switch_follows "$MAC" "$1-only" true)"
  echo "$line" | grep -q "selectedCount=1 " || fail "$1: the Mac kept other calendars checked. Log: $line"
  agree_on "$1-only" shared "$OWNER_UDID" "$MAC"
  other_event_is "$1-only" gone >/dev/null
  log "$1: $(label "$2") unchecks the last calendar..."
  line="$(flip "$2" "$1-none" -ShareCalUncheckSmokeCalendar false)"
  echo "$line" | grep -q "relayedCalendars=0" || fail "$1: the empty selection was not relayed. Log: $line"
  switch_follows "$3" "$1-none" false >/dev/null
  agree_on "$1-none" withdrawn "$2" "$3"
  other_event_is "$1-none" there >/dev/null
}
uncheck_last "owner-last" "$OWNER_UDID" "$MAC"
uncheck_last "mac-last" "$MAC" "$OWNER_UDID"

# ---------- 4b. Uncheck on the iPhone and delete the calendar before it syncs ----------
# iCloud takes minutes to delete it on the Mac, which must not put the event back meanwhile
# (pairing-sync-integrity decision 0027).
log "deleted: Owner checks the calendar again, then unchecks and deletes it at once..."
flip "$OWNER_UDID" "deleted-before" -ShareCalCheckSmokeCalendar true >/dev/null
switch_follows "$MAC" "deleted-before" true >/dev/null
agree_on "deleted-before" shared "$OWNER_UDID" "$MAC"
flip "$OWNER_UDID" "deleted" -ShareCalUncheckAndDeleteSmokeCalendar false >/dev/null
agree_on "deleted" withdrawn "$OWNER_UDID" "$MAC"

# ---------- 5. The zone my partner sees, set on either device (calendar-ux-fixes decision 0008) ----------
# zone_is <step> <mode> <zone in the cloud> <what the partner shows> <device that acted> <device that follows>:
# both of my devices have the mode, and further syncs of either leave the record alone.
zone_is() {
  local step="$1" mode="$2" zone="$3" shown="$4" acted="$5" follows="$6" line first now device round
  line="$(zone_line "$follows" "$step-follows")"
  echo "$line" | grep -qF " mode=$mode " || fail "$step: $(label "$follows") did not take over mode=$mode. Log: ${line##* mode=}"
  first="$(echo "$line" | zone_in_cloud)"
  [[ "$first" == "timeZoneIdentifier=$zone "* ]] || fail "$step: the cloud should say $zone. It says: $first"
  for round in 1 2; do
    for device in "$acted" "$follows"; do
      line="$(zone_line "$device" "$step-again$round")"
      echo "$line" | grep -qF " mode=$mode " || fail "$step: $(label "$device") lost mode=$mode. Log: ${line##* mode=}"
      now="$(echo "$line" | zone_in_cloud)"
      [ "$now" = "$first" ] || fail "$step: $(label "$device") wrote the zone again: '$first' became '$now'"
    done
  done
  line="$(zone_line "$PARTNER_UDID" "$step-partner")"
  echo "$line" | grep -qF " partnerZone=$shown " || fail "$step: the partner should show $shown. Log: ${line##* mode=}"
  log "$step: Owner and Mac agree on $mode, the partner shows $shown, nothing was written twice ✓"
}
log "Zone: the iPhone follows its own zone..."
HERE="$(zone_line "$OWNER_UDID" "zone-follow" -ShareCalSetOwnZone following | zone_in_cloud | sed -n 's/^timeZoneIdentifier=\([^ ]*\) .*/\1/p')"
[ -n "$HERE" ] && [ "$HERE" != "none" ] || fail "the iPhone did not report its zone"
zone_is "zone-follow" following "$HERE" "synced:$HERE" "$OWNER_UDID" "$MAC"
log "Zone: the iPhone fixes London..."
zone_line "$OWNER_UDID" "zone-pin" -ShareCalSetOwnZone Europe/London >/dev/null
zone_is "zone-pin" pinned:Europe/London Europe/London synced:Europe/London "$OWNER_UDID" "$MAC"
log "Zone: the Mac turns it off..."
zone_line "$MAC" "zone-off" -ShareCalSetOwnZone off >/dev/null
zone_is "zone-off" off Europe/London stopped:Europe/London "$MAC" "$OWNER_UDID"

# ---------- 6. One invitation in two calendars of one name (pairing-sync-integrity decision 0024) ----------
# The two events only pass for one invitation: DEBUG builds take their UID from the notes,
# because EventKit lets no app choose one. Real invitations need a check by hand.
TWIN_TITLE="Twin Event $RANDOM"
twins() { # twins <device> <step> <action>: prints the app's line
  launch_app "$1" "$(log_name "$1" "$2")" -ShareCalTwins "$3" "$TWIN_TITLE"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag twins action=" $DIAG_TIMEOUT "$2: $(label "$1") does $3" | tail -1 | tr -d '\r'
}
twins_part() { sed -n "s/.* $1=\[\([^]]*\)\].*/\1/p"; }   # twins_part <starts|records>
# twins_are <step> <probe action> <count>: my devices keep exactly that many records, stop
# writing them, and the partner shows the same events. Prints when they start.
twins_are() {
  local step="$1" action="$2" count="$3" line round device starts="" records before=""
  for round in 1 2 3; do
    for device in "$OWNER_UDID" "$MAC"; do
      line="$(twins "$device" "$step-round$round" "$action")"
      echo "$line" | grep -q " own=$count shown=$count " || fail "$step: $(label "$device") should have $count, not more or fewer. Log: ${line##*ShareCalDiag }"
      records="$(echo "$line" | twins_part records)"
      starts="$(echo "$line" | twins_part starts)"
      [ "$round" -lt 3 ] || [ "$records" = "$before" ] || fail "$step: the records are still being rewritten: '$before' became '$records'"
      before="$records"
    done
  done
  line="$(twins "$PARTNER_UDID" "$step-partner" probe-partner)"
  echo "$line" | grep -qF " shown=$count starts=[$starts] " || fail "$step: the partner should show $count, starting at $starts. Log: ${line##*ShareCalDiag }"
  log "$step: $count record(s), the partner shows $count, nobody keeps writing ✓"
  echo "$starts"
}
log "Twins: the iPhone shares two calendars of one name with the same event, then the Mac does..."
twins "$OWNER_UDID" "twins-seed" seed >/dev/null
twins "$MAC" "twins-check" check >/dev/null
TWIN_START="$(twins_are "twins" probe-pair 2)"
TWIN_START="${TWIN_START%,*}"
log "Twins: the Mac moves one of them an hour later..."
twins "$MAC" "twins-move" move >/dev/null
MOVED="$(twins_are "twins-moved" probe-moved 2)"
[ "$MOVED" = "$TWIN_START,$((TWIN_START + 3600))" ] || fail "twins-moved: expected one event at $TWIN_START and one an hour later, got $MOVED"
log "Twins: the iPhone deletes the other one..."
twins "$OWNER_UDID" "twins-delete" delete >/dev/null
LEFT="$(twins_are "twins-deleted" probe-single 1)"
[ "$LEFT" = "$((TWIN_START + 3600))" ] || fail "twins-deleted: the moved event should be left, got $LEFT"

# ---------- 7. Clean up ----------
log "Owner: removing the throwaway calendars and event..."
launch_app "$OWNER_UDID" "same-cleanup-owner" -ShareCalRemoveSmokeCalendar \
  -ShareCalDeleteCalendarEventTitled "$OTHER_TITLE" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "ShareCalDiag removeSmokeCalendar succeeded count=2" $DIAG_TIMEOUT "owner removes the calendar" >/dev/null
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "owner syncs the cleanup" >/dev/null
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
launch_mac_app quit

log "✅ PASS with the Mac app as my second device: one record per event, a calendar made on the Mac is checked on the iPhone although it gets there after its selection, a calendar unchecked or checked again on the iPhone or the Mac follows on the other, its event leaves the partner and comes back with the comments, unchecking the last calendar reaches the other device both ways, so does unchecking one and deleting it at once, the zone my partner sees is one setting on both, and one invitation in two calendars of one name is two records, not four."
