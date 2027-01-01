#!/usr/bin/env bash
# Automated two-simulator pairing smoke test against the CloudKit Development
# environment. Prerequisites:
#   - Owner simulator signed in to an iCloud account on the Apple Developer team
#   - Partner simulator signed in to another team iCloud account
#   - Both simulators booted (the script boots them if needed)
# Usage: Scripts/dev-pairing-smoke.sh [--skip-build]
#   SKIP_ICLOUD_PRECHECK=1 skips the cloudd AuthTokenError (2011) precheck.
#   An expired session is re-signed in automatically by Scripts/sim-icloud-relogin.sh
#   when that simulator's Apple ID is in the Keychain (AUTO_ICLOUD_RELOGIN=0 disables).
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"

# ---------- 0. Build & install ----------
build_smoke_app "${1:-}"

log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null

# ---------- 0b. iCloud token precheck ----------
if [ "${SKIP_ICLOUD_PRECHECK:-0}" != "1" ]; then
  log "Checking simulators' iCloud tokens (cloudd log, last $ICLOUD_PRECHECK_WINDOW)..."
  icloud_precheck "$OWNER_UDID" "Owner" owner
  icloud_precheck "$PARTNER_UDID" "Partner" partner
fi

# ---------- 0c. Clear what earlier runs left behind ----------
# Both test accounts are reused by every run, and their iCloud data survives the
# uninstall below: comments and invitations piled up (the joint thread grew by two
# comments per run until its input field scrolled off screen), and a run that failed
# halfway left its throwaway events in the calendar. Each side deletes the comment and
# invitation records in its own private zone, which is where both partners' writes on
# its events live, plus the leftover events. It runs before the reset so the pairing
# flow starts from a fresh install that never saw the old records.
log "Clearing comments, invitations and leftover events from earlier runs..."
purge_test_data "$OWNER_UDID" "owner-purge" "Owner"
purge_test_data "$PARTNER_UDID" "partner-purge" "Partner"

# ---------- 1-6. Pair the two, both ways ----------
log_app_info
pair_devices

# ---------- 7. Verify the partner's calendar UI renders the owner's event ----------
# The checks above prove the pairing/sync STATE is correct (stored fields + log lines).
# This step proves the SwiftUI calendar actually DRAWS the owner's synced event, i.e.
# the background sync reaches the UI. It relaunches the partner app (install-over-install
# preserves the paired SwiftData cache + UserDefaults) and runs a single XCUITest gated
# by SHARECAL_SMOKE_UI so the ordinary UI suite stays green on an unpaired simulator.
log "Partner: verifying calendar UI renders owner's synced event (XCUITest)..."
UI_RESULT="$DERIVED/ui-verify.xcresult"
TEST_RUNNER_SHARECAL_SMOKE_UI=1 run_ui_test "$PARTNER_UDID" testPairedPartnerCalendarShowsOwnerEvent "$UI_RESULT" \
  || fail "partner calendar UI did not render the owner's synced event (see $UI_RESULT)"
log "Partner calendar UI rendered the owner's synced event (screenshot in $UI_RESULT)."

# ---------- 8. Joint event: owner invites, partner accepts ----------
# Exercises req2 (invitation sync) + sets up req1 (joint event). The owner seeds an
# invitation matching its smoke event; the partner syncs, accepts (real EventKit event so
# it isn't auto-canceled), and uploads the acceptance.
log "Owner: seeding invitation for the smoke event..."
launch_app "$OWNER_UDID" "owner-seed-invite" -ShareCalSeedInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedInvitation succeeded" $DIAG_TIMEOUT "owner seeds invitation"

log "Partner: accepting the invitation (creates joint event)..."
launch_app "$PARTNER_UDID" "partner-accept-invite" -ShareCalAcceptInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag acceptInvitation succeeded" $DIAG_TIMEOUT "partner accepts invitation"

# ---------- 9. Joint comment symmetry: owner comments → partner sees → replies → owner sees ----------
OWNER_COMMENT="owner-hello-$RANDOM"
PARTNER_COMMENT="partner-reply-$RANDOM"

log "Owner: commenting on the joint event ('$OWNER_COMMENT')..."
launch_app "$OWNER_UDID" "owner-comment" -ShareCalAddJointComment "$OWNER_COMMENT"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addJointComment succeeded" $DIAG_TIMEOUT "owner adds joint comment"

log "Partner: probing joint comments (must see the owner's comment)..."
launch_app "$PARTNER_UDID" "partner-probe1" -ShareCalProbeJointComments
PARTNER_PROBE1=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag jointComments count=" $DIAG_TIMEOUT "partner probes joint comments")
echo "$PARTNER_PROBE1" | grep -q "$OWNER_COMMENT" \
  || fail "partner did NOT see the owner's joint comment ('$OWNER_COMMENT'). Probe: $PARTNER_PROBE1"
log "Partner sees the owner's comment ✓"

log "Partner: replying on the joint event ('$PARTNER_COMMENT')..."
launch_app "$PARTNER_UDID" "partner-reply" -ShareCalAddJointComment "$PARTNER_COMMENT"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addJointComment succeeded" $DIAG_TIMEOUT "partner adds joint reply"

log "Owner: probing joint comments (must see BOTH comments = symmetric thread)..."
launch_app "$OWNER_UDID" "owner-probe2" -ShareCalProbeJointComments
OWNER_PROBE2=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag jointComments count=" $DIAG_TIMEOUT "owner probes joint comments")
echo "$OWNER_PROBE2" | grep -q "$OWNER_COMMENT" \
  || fail "owner lost its own joint comment ('$OWNER_COMMENT'). Probe: $OWNER_PROBE2"
echo "$OWNER_PROBE2" | grep -q "$PARTNER_COMMENT" \
  || fail "owner did NOT see the partner's reply ('$PARTNER_COMMENT') — thread is NOT symmetric. Probe: $OWNER_PROBE2"
log "Owner sees BOTH comments ✓ (joint comment thread is symmetric)"

# ---------- 9b. Own-event thread: owner comments FIRST on its own fresh event → partner sees → replies → owner sees ----------
# A comment on my own event is keyed by the mirrorKey (== the persisted record's id on both
# devices), so the owner can start the thread before the mirror has synced; the mirror lands
# on the following sync and the partner finds the comment under the imported event. The
# partner's reply goes into the owner's shared zone, and the owner reads it back.
# A title of its own per run: the comment diags pick the first event (and cloud mirror)
# with this title, and mirrors from earlier runs outside the sync window are never
# tombstoned, so a shared title can resolve to an old run's event.
OWN_EVENT_TITLE="Own Comment Event $RANDOM"
OWN_COMMENT="own-first-$RANDOM"
OWN_REPLY="partner-on-own-$RANDOM"

log "Owner: creating a fresh own event and commenting on it right away ('$OWN_COMMENT')..."
launch_app "$OWNER_UDID" "owner-own-comment" \
  -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$OWN_EVENT_TITLE" \
  -ShareCalAddEventComment "$OWN_COMMENT" -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
OWN_ADD=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "owner comments on its own event")
echo "$OWN_ADD" | grep -q "via=own" \
  || fail "owner's comment did not take the own-event (display mirror) path. Log: $OWN_ADD"

log "Partner: probing '$OWN_EVENT_TITLE' comments (must see the owner's comment)..."
launch_app "$PARTNER_UDID" "partner-own-probe1" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
PARTNER_OWN_PROBE1=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "partner probes the owner's own-event thread")
echo "$PARTNER_OWN_PROBE1" | grep -q "$OWN_COMMENT" \
  || fail "partner did NOT see the owner's comment on the owner's own event ('$OWN_COMMENT'). Probe: $PARTNER_OWN_PROBE1"
log "Partner sees the owner's own-event comment ✓"

log "Partner: replying on the owner's event ('$OWN_REPLY')..."
launch_app "$PARTNER_UDID" "partner-own-reply" -ShareCalAddEventComment "$OWN_REPLY" -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
OWN_REPLY_ADD=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "partner replies on the owner's event")
echo "$OWN_REPLY_ADD" | grep -q "via=persisted" \
  || fail "partner's reply did not resolve the imported (persisted) mirror. Log: $OWN_REPLY_ADD"

log "Owner: probing '$OWN_EVENT_TITLE' comments (must see BOTH comments)..."
launch_app "$OWNER_UDID" "owner-own-probe2" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
OWNER_OWN_PROBE2=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "owner probes its own-event thread")
echo "$OWNER_OWN_PROBE2" | grep -q "$OWN_COMMENT" \
  || fail "owner lost its own comment ('$OWN_COMMENT') on its own event. Probe: $OWNER_OWN_PROBE2"
echo "$OWNER_OWN_PROBE2" | grep -q "$OWN_REPLY" \
  || fail "owner did NOT see the partner's reply ('$OWN_REPLY') on its own event. Probe: $OWNER_OWN_PROBE2"
log "Owner sees BOTH comments on its own event ✓ (own-event thread is symmetric)"

# ---------- 9c. Reschedule: the owner moves the commented event one hour later ----------
# The record is named after the event's start time; a moved one-off event keeps its first
# name (EventMirrorKeyPolicy.keptKeysForRescheduledEvents), so both comments stay on it.
log "Owner: moving '$OWN_EVENT_TITLE' one hour later (the next probe syncs it)..."
launch_app "$OWNER_UDID" "owner-own-move" -ShareCalMoveCalendarEventTitled "$OWN_EVENT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag moveCalendarEvent succeeded title=.* count=1" $DIAG_TIMEOUT \
  "owner moves its commented event" >/dev/null

log "Owner: probing '$OWN_EVENT_TITLE' comments after the move (must still see BOTH)..."
launch_app "$OWNER_UDID" "owner-own-probe3" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
OWNER_OWN_PROBE3=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "owner probes after the move")
echo "$OWNER_OWN_PROBE3" | grep -q "$OWN_COMMENT" && echo "$OWNER_OWN_PROBE3" | grep -q "$OWN_REPLY" \
  || fail "owner lost comments after moving its event. Probe: $OWNER_OWN_PROBE3"

log "Partner: probing '$OWN_EVENT_TITLE' comments after the move (must still see BOTH)..."
launch_app "$PARTNER_UDID" "partner-own-probe3" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
PARTNER_OWN_PROBE3=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "partner probes after the move")
echo "$PARTNER_OWN_PROBE3" | grep -q "$OWN_COMMENT" && echo "$PARTNER_OWN_PROBE3" | grep -q "$OWN_REPLY" \
  || fail "partner lost comments after the owner moved the event. Probe: $PARTNER_OWN_PROBE3"
log "Both sides keep BOTH comments after the move ✓"

# ---------- 9c2. Edit: each side edits its own comment; the new body shows on BOTH sides ----------
# Same routes as the delete below: the partner's reply lives in the OWNER's zone (written
# via the shared DB), the owner's comment in its private zone. A following sync must not
# put the old body back (CommentEditPolicy.merged), and the other side sees it marked edited.
OWN_REPLY_EDITED="partner-edited-$RANDOM"
log "Partner: editing its reply ('$OWN_REPLY' -> '$OWN_REPLY_EDITED')..."
launch_app "$PARTNER_UDID" "partner-own-edit" -ShareCalEditEventComment "$OWN_REPLY" \
  -ShareCalEditEventCommentBody "$OWN_REPLY_EDITED" -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag editEventComment succeeded .*keptEditAfterSync=true" $DIAG_TIMEOUT \
  "partner edits its reply (and the edit survives a sync)" >/dev/null

log "Owner: probing '$OWN_EVENT_TITLE' comments (must see the edited reply, marked edited)..."
launch_app "$OWNER_UDID" "owner-own-probe-edit" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
OWNER_EDIT_PROBE=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "owner probes after the partner's edit")
echo "$OWNER_EDIT_PROBE" | grep -q "edited=\[[^]]*$OWN_REPLY_EDITED" \
  || fail "owner does not see the partner's edited reply ('$OWN_REPLY_EDITED') marked edited. Probe: $OWNER_EDIT_PROBE"
echo "$OWNER_EDIT_PROBE" | grep -q "$OWN_REPLY" \
  && fail "owner still sees the partner's old reply body ('$OWN_REPLY'). Probe: $OWNER_EDIT_PROBE"

OWN_COMMENT_EDITED="owner-edited-$RANDOM"
log "Owner: editing its own comment ('$OWN_COMMENT' -> '$OWN_COMMENT_EDITED')..."
launch_app "$OWNER_UDID" "owner-own-edit" -ShareCalEditEventComment "$OWN_COMMENT" \
  -ShareCalEditEventCommentBody "$OWN_COMMENT_EDITED" -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag editEventComment succeeded .*keptEditAfterSync=true" $DIAG_TIMEOUT \
  "owner edits its comment (and the edit survives a sync)" >/dev/null

log "Partner: probing '$OWN_EVENT_TITLE' comments (must see both edited bodies)..."
launch_app "$PARTNER_UDID" "partner-own-probe-edit" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
PARTNER_EDIT_PROBE=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "partner probes after the owner's edit")
echo "$PARTNER_EDIT_PROBE" | grep -q "edited=\[[^]]*$OWN_COMMENT_EDITED" \
  || fail "partner does not see the owner's edited comment ('$OWN_COMMENT_EDITED') marked edited. Probe: $PARTNER_EDIT_PROBE"
echo "$PARTNER_EDIT_PROBE" | grep -q "$OWN_REPLY_EDITED" \
  || fail "partner lost its own edited reply ('$OWN_REPLY_EDITED'). Probe: $PARTNER_EDIT_PROBE"
log "Edited comments show the new body on both sides and survive sync ✓"
OWN_REPLY="$OWN_REPLY_EDITED"
OWN_COMMENT="$OWN_COMMENT_EDITED"

# ---------- 9d. Delete: each side deletes its own comment; it disappears on BOTH sides ----------
# A delete is a soft delete (deletedAt) written to the comment's own record in the event
# owner's zone. The partner's reply lives in the OWNER's zone (written via the shared DB),
# so this covers both routes; a following sync must not bring either back (comment-visibility decision 0007).
log "Partner: deleting its reply ('$OWN_REPLY')..."
launch_app "$PARTNER_UDID" "partner-own-delete" -ShareCalDeleteEventComment "$OWN_REPLY" -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteEventComment succeeded .*stillDeletedAfterSync=true" $DIAG_TIMEOUT \
  "partner deletes its reply (and it stays deleted after a sync)" >/dev/null

log "Owner: probing '$OWN_EVENT_TITLE' comments (the reply must be gone, own comment kept)..."
launch_app "$OWNER_UDID" "owner-own-probe4" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
OWNER_OWN_PROBE4=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "owner probes after the partner's delete")
echo "$OWNER_OWN_PROBE4" | grep -q "$OWN_REPLY" \
  && fail "owner still sees the partner's deleted reply ('$OWN_REPLY'). Probe: $OWNER_OWN_PROBE4"
echo "$OWNER_OWN_PROBE4" | grep -q "$OWN_COMMENT" \
  || fail "owner lost its own comment when the partner deleted theirs. Probe: $OWNER_OWN_PROBE4"

log "Owner: deleting its own comment ('$OWN_COMMENT')..."
launch_app "$OWNER_UDID" "owner-own-delete" -ShareCalDeleteEventComment "$OWN_COMMENT" -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteEventComment succeeded .*stillDeletedAfterSync=true" $DIAG_TIMEOUT \
  "owner deletes its comment (and it stays deleted after a sync)" >/dev/null

log "Partner: probing '$OWN_EVENT_TITLE' comments (both must be gone)..."
launch_app "$PARTNER_UDID" "partner-own-probe4" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$OWN_EVENT_TITLE"
PARTNER_OWN_PROBE4=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "partner probes after both deletes")
echo "$PARTNER_OWN_PROBE4" | grep -q "count=0" \
  || fail "partner still sees deleted comments. Probe: $PARTNER_OWN_PROBE4"
log "Deleted comments disappear on both sides and stay deleted after sync ✓"
# Delete it while it is still inside the sync window, so its mirror is tombstoned
# instead of piling up in the owner's zone run after run.
launch_app "$OWNER_UDID" "owner-own-cleanup" -ShareCalDeleteCalendarEventTitled "$OWN_EVENT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteCalendarEvent succeeded title=.* count=[1-9]" $DIAG_TIMEOUT \
  "owner deletes its own-comment event" >/dev/null

# ---------- 9d. Repeating series: "all future events" moved one hour later ----------
# Moving a series shifts every occurrence date, and moving it from a later occurrence makes
# EventKit start a new series with a new event identifier. The uploaded records keep their
# names either way (EventMirrorKeyPolicy.keptKeysForRescheduledEvents), so the comments on
# the fourth occurrence stay on it.
SERIES_TITLE="Series Comment Event $RANDOM"
SERIES_COMMENT="series-first-$RANDOM"
SERIES_REPLY="partner-on-series-$RANDOM"
series_probe() { # series_probe <udid> <console-log-name> <description>
  launch_app "$1" "$2" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$SERIES_TITLE" \
    -ShareCalEventCommentOccurrence 3
  local probe
  probe=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "$3")
  echo "$probe" | grep -q "$SERIES_COMMENT" && echo "$probe" | grep -q "$SERIES_REPLY" \
    || fail "$3: comments on the series' fourth occurrence are gone. Probe: $probe"
  echo "$probe"
}

log "Owner: creating a daily series and commenting on its fourth occurrence ('$SERIES_COMMENT')..."
launch_app "$OWNER_UDID" "owner-series-comment" \
  -ShareCalSeedDailySeriesTitled "$SERIES_TITLE" \
  -ShareCalAddEventComment "$SERIES_COMMENT" -ShareCalEventCommentTitle "$SERIES_TITLE" \
  -ShareCalEventCommentOccurrence 3
SERIES_ADD=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment (succeeded|failed)" $DIAG_TIMEOUT "owner comments on the series' fourth occurrence")
echo "$SERIES_ADD" | grep -q "addEventComment succeeded" || fail "owner could not comment on the series. Log: $SERIES_ADD"

# The reply diag reads the partner's local copy, so the series has to be imported first.
log "Partner: probing the series (must see the owner's comment on the fourth occurrence)..."
launch_app "$PARTNER_UDID" "partner-series-probe0" -ShareCalProbeEventComments \
  -ShareCalEventCommentTitle "$SERIES_TITLE" -ShareCalEventCommentOccurrence 3
PARTNER_SERIES_PROBE0=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "partner imports the series")
echo "$PARTNER_SERIES_PROBE0" | grep -q "$SERIES_COMMENT" \
  || fail "partner did NOT see the owner's comment on the series' fourth occurrence. Probe: $PARTNER_SERIES_PROBE0"

log "Partner: replying on the same occurrence ('$SERIES_REPLY')..."
launch_app "$PARTNER_UDID" "partner-series-reply" \
  -ShareCalAddEventComment "$SERIES_REPLY" -ShareCalEventCommentTitle "$SERIES_TITLE" \
  -ShareCalEventCommentOccurrence 3
SERIES_REPLY_ADD=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment (succeeded|failed)" $DIAG_TIMEOUT "partner replies on the series' fourth occurrence")
echo "$SERIES_REPLY_ADD" | grep -q "addEventComment succeeded" || fail "partner could not reply on the series. Log: $SERIES_REPLY_ADD"
SERIES_KEY_BEFORE=$(series_probe "$OWNER_UDID" "owner-series-probe1" "owner before the move" | sed -n 's/.* key=//p' | tail -1 | tr -d '\r')
[ -n "$SERIES_KEY_BEFORE" ] || fail "the series' fourth occurrence has no commented record before the move"

log "Owner: moving the series one hour later from its third occurrence on..."
launch_app "$OWNER_UDID" "owner-series-split" -ShareCalMoveSeriesTitled "$SERIES_TITLE"
SERIES_SPLIT=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag moveSeries (succeeded|failed)" $DIAG_TIMEOUT "owner moves all future events")
echo "$SERIES_SPLIT" | grep -q "moveSeries succeeded" || fail "could not move the series. Log: $SERIES_SPLIT"
log "EventKit identifiers around the split: $SERIES_SPLIT"
SERIES_KEY_OWNER=$(series_probe "$OWNER_UDID" "owner-series-probe2" "owner after all future events moved" | sed -n 's/.* key=//p' | tail -1 | tr -d '\r')
[ "$SERIES_KEY_OWNER" = "$SERIES_KEY_BEFORE" ] \
  || fail "the fourth occurrence changed its record: '$SERIES_KEY_BEFORE' -> '$SERIES_KEY_OWNER'"
series_probe "$PARTNER_UDID" "partner-series-probe2" "partner after all future events moved" >/dev/null
log "Both sides keep the comments after all future events moved ✓"

log "Owner: moving the later series one more hour as a whole..."
launch_app "$OWNER_UDID" "owner-series-move" -ShareCalMoveSeriesTitled "$SERIES_TITLE"
SERIES_MOVE=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag moveSeries (succeeded|failed)" $DIAG_TIMEOUT "owner moves the whole later series")
echo "$SERIES_MOVE" | grep -q "moveSeries succeeded" || fail "could not move the later series. Log: $SERIES_MOVE"
log "EventKit identifiers around the whole-series move: $SERIES_MOVE"
SERIES_KEY_OWNER=$(series_probe "$OWNER_UDID" "owner-series-probe3" "owner after the whole series moved" | sed -n 's/.* key=//p' | tail -1 | tr -d '\r')
[ "$SERIES_KEY_OWNER" = "$SERIES_KEY_BEFORE" ] \
  || fail "the fourth occurrence changed its record: '$SERIES_KEY_BEFORE' -> '$SERIES_KEY_OWNER'"
series_probe "$PARTNER_UDID" "partner-series-probe3" "partner after the whole series moved" >/dev/null
log "Both sides keep the comments after the whole series moved ✓"
launch_app "$OWNER_UDID" "owner-series-cleanup" -ShareCalDeleteSeriesTitled "$SERIES_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteSeries succeeded title=.* count=[1-9]" $DIAG_TIMEOUT \
  "owner deletes the series" >/dev/null

# ---------- 9e. Unchecking a calendar takes its uploaded events back ----------
# A second calendar on the owner, checked in Settings, with one event (title, location,
# notes) and a comment from each side. Unchecking it must clear the event from the cloud
# and from the partner, leave the still-checked ShareCal calendar alone, and checking it
# again must bring the same record back with both comments (pairing-sync-integrity decision 0026).
CAL_TITLE="Unchecked Calendar Event $RANDOM"
CAL_COMMENT="owner-on-unchecked-$RANDOM"
CAL_REPLY="partner-on-unchecked-$RANDOM"
# In the ShareCal calendar. The partner has events of its own called "ShareCal E2E Smoke
# Test", so looking for that title would prove nothing.
CAL_OTHER_TITLE="Own Comment Event $RANDOM$RANDOM"
log "Owner: creating a second calendar, checking it, and commenting on its event..."
launch_app "$OWNER_UDID" "owner-calendar-seed" \
  -ShareCalSeedSmokeCalendarEvent "$CAL_TITLE" \
  -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$CAL_OTHER_TITLE" \
  -ShareCalAddEventComment "$CAL_COMMENT" -ShareCalEventCommentTitle "$CAL_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "owner comments on the second calendar's event" >/dev/null
event_comments "$PARTNER_UDID" "partner-calendar-import" "$CAL_TITLE" "partner imports the second calendar's event" >/dev/null
launch_app "$PARTNER_UDID" "partner-calendar-reply" -ShareCalAddEventComment "$CAL_REPLY" -ShareCalEventCommentTitle "$CAL_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "partner replies on the second calendar's event" >/dev/null
CAL_KEY=$(event_comments "$PARTNER_UDID" "partner-calendar-before" "$CAL_TITLE" "partner reads the thread before the unchecking" | sed -n 's/.* key=//p')
[ -n "$CAL_KEY" ] || fail "the second calendar's event has no record on the partner"
assert_record_shared "$(record_probe "$PARTNER_UDID" "partner-calendar-record1" "partner reads the event record before the unchecking")" "partner before the unchecking"
log "Partner sees the event with its title, location and notes ✓"

log "Owner: unchecking the second calendar..."
launch_app "$OWNER_UDID" "owner-calendar-uncheck" -ShareCalUncheckSmokeCalendar
wait_for_console "$CONSOLE_LOG" "ShareCalDiag selectSmokeCalendar succeeded selected=false keptAfterSync=true" $DIAG_TIMEOUT "owner unchecks the calendar and syncs" >/dev/null
assert_record_withdrawn "$(record_probe "$OWNER_UDID" "owner-calendar-record2" "owner reads the event record after the unchecking")" "owner after the unchecking"
assert_record_withdrawn "$(record_probe "$PARTNER_UDID" "partner-calendar-record2" "partner reads the event record after the unchecking")" "partner after the unchecking"
CAL_GONE=$(event_comments "$PARTNER_UDID" "partner-calendar-gone" "$CAL_TITLE" "partner looks for the event after the unchecking")
echo "$CAL_GONE" | grep -q "count=0 (no persisted mirror)" || fail "partner still finds the event by its title. Probe: $CAL_GONE"
CAL_OTHER=$(event_comments "$PARTNER_UDID" "partner-calendar-other" "$CAL_OTHER_TITLE" "partner looks for the still-checked calendar's event")
echo "$CAL_OTHER" | grep -q " key=" || fail "unchecking one calendar took another calendar's event away. Probe: $CAL_OTHER"
log "The event is gone from the partner and its content from the cloud; the other calendar stays ✓"

log "Owner: checking the second calendar again..."
launch_app "$OWNER_UDID" "owner-calendar-recheck" -ShareCalCheckSmokeCalendar
wait_for_console "$CONSOLE_LOG" "ShareCalDiag selectSmokeCalendar succeeded selected=true keptAfterSync=true" $DIAG_TIMEOUT "owner checks the calendar again and syncs" >/dev/null
assert_record_shared "$(record_probe "$PARTNER_UDID" "partner-calendar-record3" "partner reads the event record after the rechecking")" "partner after the rechecking"
for side in owner partner; do
  [ "$side" = owner ] && udid="$OWNER_UDID" || udid="$PARTNER_UDID"
  CAL_BACK=$(event_comments "$udid" "$side-calendar-back" "$CAL_TITLE" "$side reads the thread after the rechecking")
  echo "$CAL_BACK" | grep -qF "key=$CAL_KEY" || fail "$side: the event came back under another record. Probe: $CAL_BACK"
  echo "$CAL_BACK" | grep -q "$CAL_COMMENT" && echo "$CAL_BACK" | grep -q "$CAL_REPLY" \
    || fail "$side: comments did not come back with the event. Probe: $CAL_BACK"
done
log "The same record is back on both sides with both comments ✓"

# A calendar that is gone looks the same whether it was unchecked or its account was removed,
# so the unchecking must be remembered (pairing-sync-integrity decision 0027).
log "Owner: unchecking the second calendar and deleting it before the next sync..."
launch_app "$OWNER_UDID" "owner-calendar-delete" -ShareCalUncheckAndDeleteSmokeCalendar \
  -ShareCalDeleteCalendarEventTitled "$CAL_OTHER_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag selectSmokeCalendar succeeded selected=false keptAfterSync=true" $DIAG_TIMEOUT "owner unchecks and deletes the calendar, then syncs" >/dev/null
assert_record_withdrawn "$(record_probe "$OWNER_UDID" "owner-calendar-record4" "owner reads the event record after the deletion")" "owner after deleting the unchecked calendar"
assert_record_withdrawn "$(record_probe "$PARTNER_UDID" "partner-calendar-record4" "partner reads the event record after the deletion")" "partner after the owner deleted the unchecked calendar"
log "Unchecked and deleted at once, the calendar's event is gone from the partner too ✓"

# ---------- 10. Joint event UI: tapping the green block opens the comment thread ----------
# Steps 8-9 prove the comment DATA pipeline; this proves the partner can actually REACH it
# from the calendar UI — the green joint block must be tappable and open the comment thread
# (regression guard for making the block a Button instead of an offset .onTapGesture).
log "Partner: verifying the joint event opens its comment thread on tap (XCUITest)..."
JOINT_UI_RESULT="$DERIVED/joint-comment-ui.xcresult"
TEST_RUNNER_SHARECAL_SMOKE_UI=1 run_ui_test "$PARTNER_UDID" testPairedPartnerCanOpenJointEventCommentThread "$JOINT_UI_RESULT" \
  || fail "partner could not open the joint event's comment thread from the UI (see $JOINT_UI_RESULT)"
log "Partner opened the joint event comment thread from the UI (screenshot in $JOINT_UI_RESULT)."

# ---------- 11. Withdraw: owner invites again → partner sees pending → owner withdraws → partner sees canceled ----------
# Exercises the sender-side withdrawal (InvitationService.cancel + upload to the creator's
# zone) and the partner's import applying the terminal `canceled` over its `pending` copy.
# Runs after the UI steps: the second invitation shares the smoke event's title and, once
# canceled, sorts above the accepted row in the invites list, which would mislead the
# title-based tap in step 10's XCUITest.
log "Owner: seeding a second invitation (to be withdrawn)..."
launch_app "$OWNER_UDID" "owner-seed-invite2" -ShareCalSeedInvitation
SEED2=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedInvitation succeeded" $DIAG_TIMEOUT "owner seeds second invitation")
WITHDRAW_ID=$(echo "$SEED2" | sed -n 's/.*seedInvitation succeeded id=\([^ ]*\).*/\1/p' | tail -1)
[ -n "$WITHDRAW_ID" ] || fail "could not parse the seeded invitation id from: $SEED2"

log "Partner: probing invitations (must see $WITHDRAW_ID as pending)..."
launch_app "$PARTNER_UDID" "partner-probe-invites1" -ShareCalProbeInvitations
PARTNER_INVITES1=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag invitations count=" $DIAG_TIMEOUT "partner probes invitations")
echo "$PARTNER_INVITES1" | grep -q "$WITHDRAW_ID:pending" \
  || fail "partner did NOT receive the second invitation as pending. Probe: $PARTNER_INVITES1"
log "Partner sees the second invitation as pending ✓"

log "Owner: withdrawing invitation $WITHDRAW_ID..."
launch_app "$OWNER_UDID" "owner-withdraw-invite" -ShareCalWithdrawInvitation "$WITHDRAW_ID"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag withdrawInvitation succeeded" $DIAG_TIMEOUT "owner withdraws invitation"

log "Partner: probing invitations (must now see $WITHDRAW_ID as canceled)..."
launch_app "$PARTNER_UDID" "partner-probe-invites2" -ShareCalProbeInvitations
PARTNER_INVITES2=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag invitations count=" $DIAG_TIMEOUT "partner probes invitations after withdrawal")
echo "$PARTNER_INVITES2" | grep -q "$WITHDRAW_ID:canceled" \
  || fail "partner still does NOT see the withdrawn invitation as canceled. Probe: $PARTNER_INVITES2"
log "Partner sees the withdrawn invitation as canceled ✓"

# ---------- 11b. Incremental read: real record deletions reach the partner ----------
# Everything above travels as changed records (a deleted event or comment is a
# `deletedAt` write). Here the owner hard-deletes its tombstoned event records, so the
# partner's next read gets record DELETIONS in a delta. It must drop exactly those and
# keep every other event: the partner's list shrinks by the number deleted, not to zero.
shared_mirror_count() { # shared_mirror_count <console-log>: the last sync's imported partner records
  grep -E "cloudSharedMirrorsFetched count=" "$1" 2>/dev/null | tail -1 | sed -n 's/.*cloudSharedMirrorsFetched count=\([0-9]*\).*/\1/p'
}
log "Partner: syncing to count the owner's event records before the deletion..."
launch_app "$PARTNER_UDID" "partner-predelete" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "partner pre-deletion sync" >/dev/null
MIRRORS_BEFORE=$(shared_mirror_count "$CONSOLE_LOG")
[ -n "$MIRRORS_BEFORE" ] || fail "could not read the partner's count of owner events before the deletion"
xcrun simctl terminate "$PARTNER_UDID" "$BUNDLE_ID" 2>/dev/null || true

log "Owner: hard-deleting its tombstoned event records from the cloud..."
launch_app "$OWNER_UDID" "owner-hard-delete" -ShareCalHardDeleteOwnTombstones
HARD_DELETE=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag hardDeleteOwnTombstones succeeded records=[1-9]" $DIAG_TIMEOUT \
  "owner hard-deletes tombstoned event records (at least one)")
log "Owner: ${HARD_DELETE##*hardDeleteOwnTombstones succeeded }"

log "Partner: syncing (the delta must carry the deletions and nothing else may go)..."
launch_app "$PARTNER_UDID" "partner-postdelete" -ShareCalForceSync
DELETION_LINE=$(wait_for_console "$CONSOLE_LOG" "fetchZoneChanges .*scope=shared mode=delta .* deleted=[1-9]" $SYNC_TIMEOUT \
  "partner's incremental read reports the deleted records")
MIRRORS_DELETED=$(echo "$DELETION_LINE" | sed -n 's/.* deleted=\([0-9]*\) .*/\1/p' | tail -1)
MIRRORS_EXPECTED=$((MIRRORS_BEFORE - MIRRORS_DELETED))
[ "$MIRRORS_EXPECTED" -ge 1 ] \
  || fail "the deletion left the partner no owner events to keep (before=$MIRRORS_BEFORE deleted=$MIRRORS_DELETED); the step cannot prove the rest survives"
MIRRORS_AFTER=""
for _ in $(seq 1 60); do
  MIRRORS_AFTER=$(shared_mirror_count "$CONSOLE_LOG")
  [ "$MIRRORS_AFTER" = "$MIRRORS_EXPECTED" ] && break
  sleep 1
done
[ "$MIRRORS_AFTER" = "$MIRRORS_EXPECTED" ] \
  || fail "after $MIRRORS_DELETED deletions the partner holds $MIRRORS_AFTER owner events, expected $MIRRORS_EXPECTED (before=$MIRRORS_BEFORE)"
log "Partner dropped the $MIRRORS_DELETED deleted records and kept the other $MIRRORS_AFTER ✓"

# ---------- 12. Delete & reinstall: the owner recovers everything from iCloud ----------
# A user who deletes the app loses only the local cache + UserDefaults; every paired record
# survives in CloudKit. This proves the 「发现旧的 iCloud 数据 → 继续使用」 path (run through
# its diagnostic twin) restores the pairing, the nickname and the imported data on a truly
# fresh install, and that an event deleted WHILE the app was gone is tombstoned for the
# partner (OwnMirrorReconciliationPolicy) instead of living on as a ghost.
log "Owner: syncing once so the next launch's automatic sync is throttled..."
launch_app "$OWNER_UDID" "owner-presync" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "owner pre-delete sync"

log "Owner: deleting the smoke event from the system calendar without syncing..."
# Launched within the 60 s automatic-sync throttle, so the deletion is NOT observed by
# this install; the reinstall must discover it from its own cloud mirrors.
launch_app "$OWNER_UDID" "owner-delete-event" -ShareCalDeleteCalendarEventTitled "ShareCal E2E Smoke Test"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteCalendarEvent succeeded title=.* count=[1-9]" $DIAG_TIMEOUT \
  "owner deletes the smoke event from the system calendar"
xcrun simctl terminate "$OWNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
grep -q "foregroundSync finished" "$CONSOLE_LOG" \
  && fail "the delete-event launch ran a sync, so the reinstall step cannot prove the ghost-event tombstone; rerun"
OWNER_NAME_BEFORE=$(read_default "$OWNER_UDID" currentDisplayName)

log "Owner: deleting and reinstalling the app (fresh install, no seeded defaults)..."
xcrun simctl uninstall "$OWNER_UDID" "$BUNDLE_ID"
xcrun simctl install "$OWNER_UDID" "$APP_PATH"
xcrun simctl privacy "$OWNER_UDID" grant calendar "$BUNDLE_ID" 2>/dev/null || true
# get_app_container can still point at the old container for a moment after
# uninstall; give it a few seconds before concluding the defaults survived.
for _ in $(seq 1 30); do
  [ "$(read_default "$OWNER_UDID" partnerShareOwnerID)" = "(none)" ] && break
  sleep 1
done
[ "$(read_default "$OWNER_UDID" partnerShareOwnerID)" = "(none)" ] \
  || fail "uninstall did not clear the owner's UserDefaults (partnerShareOwnerID=$(read_default "$OWNER_UDID" partnerShareOwnerID))"

log "Owner: recovering from existing iCloud data (the 「继续使用现有 iCloud 数据」 path)..."
SMOKE_FRESH_INSTALL=1 launch_app "$OWNER_UDID" "owner-recover" -ShareCalRecoverExistingICloudData
RECOVERY=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag recoverExistingICloudData result" $DIAG_TIMEOUT "owner recovers from iCloud")
echo "$RECOVERY" | grep -q "phase=idle" || fail "recovery sync did not finish cleanly: $RECOVERY"
echo "$RECOVERY" | grep -q "partner=$PARTNER_ID " || fail "recovery did not restore the pairing (expected partner=$PARTNER_ID): $RECOVERY"
echo "$RECOVERY" | grep -q "hasStartedPairing=1" || fail "recovery did not mark pairing as started: $RECOVERY"
echo "$RECOVERY" | grep -q "displayName=$OWNER_NAME_BEFORE " || fail "recovery did not restore the owner's nickname '$OWNER_NAME_BEFORE': $RECOVERY"
echo "$RECOVERY" | grep -qE "partnerMirrors=[1-9]" || fail "recovery did not import the partner's events: $RECOVERY"
echo "$RECOVERY" | grep -qE "comments=[1-9]" || fail "recovery did not bring the comments back: $RECOVERY"
echo "$RECOVERY" | grep -qE "invitations=[1-9]" || fail "recovery did not bring the invitations back: $RECOVERY"
grep -qE "cloudOwnMirrorsReconciled cloud=[1-9][0-9]* tombstones=[1-9]" "$CONSOLE_LOG" \
  || fail "the reinstall did not tombstone the event deleted while the app was gone (ghost event). Console: $(grep -E 'cloudOwnMirrorsReconciled|saveMirrorsForSync' "$CONSOLE_LOG" | tail -3)"
log "Owner recovered pairing, nickname, partner events, comments and invitations from iCloud, and tombstoned the ghost event ✓"
xcrun simctl terminate "$OWNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
# UserDefaults reach the plist a moment after the app is gone; the recovery is quick
# enough now that reading at once can see the file before that write.
for _ in $(seq 1 30); do
  [ "$(read_default "$OWNER_UDID" partnerShareOwnerID)" = "$PARTNER_ID" ] && break
  sleep 1
done
[ "$(read_default "$OWNER_UDID" partnerShareOwnerID)" = "$PARTNER_ID" ] || fail "recovered partnerShareOwnerID was not persisted"

xcrun simctl terminate "$OWNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl terminate "$PARTNER_UDID" "$BUNDLE_ID" 2>/dev/null || true

log "✅ PASS: mutual two-person pairing established, events synced both ways, the partner UI renders the owner's event, a withdrawn invitation reads canceled on the partner's side, a joint event's comment thread is shared symmetrically across both partners, a thread the owner starts on its own event reaches the partner and takes the reply, the joint block opens its comment thread on tap, unchecking a calendar takes its event back from the partner also when the calendar is deleted right after, and checking it again restores the event with its comments, and a delete-and-reinstall recovers the pairing from iCloud and tombstones the ghost event."
