#!/usr/bin/env bash
# Shared by the smoke scripts (dev-pairing, same-account, upgrade and zone-change): the test
# simulators, the build, launching the app with its console captured, and waiting for its
# log lines. Sourced, never run on its own.

OWNER_UDID="${OWNER_UDID:-AF9A93BC-6151-4C6D-B5F7-E4F5053351E2}"   # iPhone 17
PARTNER_UDID="${PARTNER_UDID:-244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6}" # iPhone 17 Pro
BUNDLE_ID="com.leeberty.CoupleCalendar"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED="$ROOT_DIR/build/dev-smoke"
APP_PATH="$DERIVED/Build/Products/Debug-iphonesimulator/OurDays.app"

# Console-wait timeouts (seconds), tunable via env. Defaults are generous because a
# CKShare between iCloud accounts in DIFFERENT storage regions (e.g. China GCBD ↔
# US/global) must coordinate across data centers, so share acceptance and the first
# cross-zone read can take minutes. Bump these (or export them higher) for cross-region
# accounts; same-region pairs complete much faster.
SHARE_URL_TIMEOUT="${SHARE_URL_TIMEOUT:-300}"     # create share + log invite URL
SYNC_TIMEOUT="${SYNC_TIMEOUT:-300}"               # a foreground sync to finish
ACCEPT_TIMEOUT="${ACCEPT_TIMEOUT:-900}"           # accept a share (cross-region sensitive)
IMPORT_TIMEOUT="${IMPORT_TIMEOUT:-900}"           # import partner's mirror after accept
PARTICIPANT_TIMEOUT="${PARTICIPANT_TIMEOUT:-900}" # see partner as accepted participant
DIAG_TIMEOUT="${DIAG_TIMEOUT:-900}"               # invitation/comment diagnostic round-trip

# Every log line carries the time since the script started, so a run's output shows
# where the minutes went. Both go to stderr: most waits run inside `$(...)`, where a
# failure message on stdout would be swallowed by the capture.
elapsed_stamp() { printf '+%dm%02ds' $((SECONDS / 60)) $((SECONDS % 60)); }
log() { printf '\n\033[1;36m[smoke %s]\033[0m %s\n' "$(elapsed_stamp)" "$*" >&2; }
fail() { printf '\n\033[1;31m[smoke FAILED %s]\033[0m %s\n' "$(elapsed_stamp)" "$*" >&2; exit 1; }

# A diagnostic that gave up logs one of these and never logs its success marker, so
# waiting out the full timeout (15 min by default) only delays the failure.
DIAG_FAILURE_RE='ShareCalDiag [A-Za-z]+ failed|ShareCalDiag acceptInvitation none-pending|ShareCal prepare pairing share probe failed|ShareCal failed to seed calendar event'
POLL_INTERVAL="${POLL_INTERVAL:-1}"               # seconds between console checks

# CONSOLE_CAPTURE=logstream captures the app's output with `simctl spawn log stream`
# instead of `simctl launch --console-pty`, for hosts where the pty stays empty.
CONSOLE_DIR="$DERIVED/console"
mkdir -p "$CONSOLE_DIR" 2>/dev/null || true

# Launches the app with its stdout captured to a log file. DEBUG builds print
# every sync/sharing log line, which is far more reliable than `log show`
# (info-level OSLog lines are not persisted on simulators).
launch_app() { # launch_app <udid> <console-log-name> [args...]
  local udid="$1" logname="$2"; shift 2
  # Seed the profile in the app's OWN UserDefaults so the first-run nickname /
  # existing-iCloud-data sheets never block automation. (seed_defaults writes the
  # device-level domain, which iOS does not reliably merge as the app's fallback.)
  # SMOKE_FRESH_INSTALL=1 skips the seeding: the reinstall step must look exactly like a
  # user's fresh install so the recovery path has to bring the nickname back itself.
  local profile_name="SmokeUser"
  [ "$udid" = "$OWNER_UDID" ] && profile_name="SmokeOwner"
  [ "$udid" = "$PARTNER_UDID" ] && profile_name="SmokePartner"
  local seed_args=(-ShareCalSeedProfileName "$profile_name")
  [ "${SMOKE_FRESH_INSTALL:-0}" = "1" ] && seed_args=()
  if [ "$udid" = "mac" ]; then   # same-account-smoke.sh: the owner's Mac
    launch_mac_app "$logname" "$@"
    return
  fi
  xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
  sleep 1
  CONSOLE_LOG="$CONSOLE_DIR/$logname.log"
  : > "$CONSOLE_LOG"
  if [ "${CONSOLE_CAPTURE:-pty}" = "logstream" ]; then
    # Some hosts get 0 bytes from --console-pty; stream the app's unified log instead.
    pkill -f "simctl spawn $udid log stream" 2>/dev/null || true
    (xcrun simctl spawn "$udid" log stream --level info --style compact \
       --predicate 'process == "OurDays"' > "$CONSOLE_LOG" 2>&1 &)
    sleep 2
    xcrun simctl launch "$udid" "$BUNDLE_ID" \
      ${seed_args[@]+"${seed_args[@]}"} "$@" >/dev/null 2>&1
  else
    (xcrun simctl launch --console-pty "$udid" "$BUNDLE_ID" \
       ${seed_args[@]+"${seed_args[@]}"} "$@" > "$CONSOLE_LOG" 2>&1 &)
  fi
}

wait_for_console() { # wait_for_console <console-log> <pattern> <timeout-seconds> <description>
  local logfile="$1" pattern="$2" timeout="$3" description="$4"
  local deadline=$((SECONDS + timeout))
  until [ "$SECONDS" -ge "$deadline" ]; do
    if grep -qE "$pattern" "$logfile" 2>/dev/null; then
      grep -E "$pattern" "$logfile" | tail -2
      return 0
    fi
    if grep -qE "$DIAG_FAILURE_RE" "$logfile" 2>/dev/null; then
      grep -E "$DIAG_FAILURE_RE" "$logfile" | tail -2 >&2
      fail "the app reported a failure while waiting for: $description (see $logfile)"
    fi
    sleep "$POLL_INTERVAL"
  done
  { echo "--- last console lines ($logfile) ---"; tail -5 "$logfile" 2>/dev/null; } >&2
  fail "timed out waiting for: $description"
}

# Reads from the app container's plist — the authoritative store for values the
# app wrote. (`simctl spawn defaults read` shows the device-level domain, which
# is only a fallback layer of the app's UserDefaults search list.)
read_default() { # read_default <udid> <key>
  local plist
  plist="$(xcrun simctl get_app_container "$1" "$BUNDLE_ID" data 2>/dev/null)/Library/Preferences/$BUNDLE_ID.plist"
  # plutil prints "missing file/key" errors on *stdout*, so test the exit code
  # instead of relying on `|| echo`.
  local value
  if value="$(plutil -extract "$2" raw "$plist" 2>/dev/null)"; then
    echo "$value"
  else
    echo "(none)"
  fi
}

# The project's Debug configuration is LOCAL_SIGNING (CloudKit disabled), so the
# smoke build overrides entitlements + compilation conditions on the command
# line to produce a Development-environment CloudKit build.
# `build-for-testing` also builds the UI-test runner, so dev-pairing-smoke.sh's two XCUITest
# steps start straight away (`test-without-building`) instead of each re-running the build.
# With --skip-build nothing is known about the test products, so those steps fall back
# to a plain `test`, which builds whatever is missing.
UI_TEST_ACTION="test"
build_smoke_app() { # build_smoke_app [--skip-build]
  if [ "${1:-}" != "--skip-build" ]; then
    log "Building Debug app and UI tests (Development CloudKit overrides)..."
    xcodebuild -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
      -configuration Debug -destination "platform=iOS Simulator,id=$OWNER_UDID" \
      -derivedDataPath "$DERIVED" \
      OURDAYS_APP_ENTITLEMENTS=OurDays/App/OurDays.entitlements \
      "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
      build-for-testing -quiet
    UI_TEST_ACTION="test-without-building"
  fi
  [ -d "$APP_PATH" ] || fail "app not found at $APP_PATH"
}

# Simulator iCloud sessions expire on their own (Apple-side token policy; nothing
# local extends them). When that happens cloudd logs `AuthTokenError (2011)` for
# every CloudKit call and the app never logs a share URL, so the run only fails
# after the first console-wait timeout (~5-10 min). Look at cloudd's recent log
# first and fail fast with a re-login hint instead. The check is skipped when
# cloudd has no recent activity (fresh boot). SKIP_ICLOUD_PRECHECK=1 bypasses it.
ICLOUD_PRECHECK_WINDOW="${ICLOUD_PRECHECK_WINDOW:-15m}"
icloud_precheck() { # icloud_precheck <udid> <label> <role>
  local udid="$1" label="$2" role="$3" last
  last=$(xcrun simctl spawn "$udid" log show --last "$ICLOUD_PRECHECK_WINDOW" \
           --style compact --predicate 'process == "cloudd"' 2>/dev/null \
         | grep -E 'AuthTokenError|Finished' | tail -1 || true)
  if [ -z "$last" ]; then
    log "$label: no cloudd activity in the last $ICLOUD_PRECHECK_WINDOW, skipping iCloud token check."
  elif printf '%s' "$last" | grep -q AuthTokenError; then
    # With the role's Apple ID stored in the Keychain (Scripts/sim-icloud-relogin.sh
    # store <role>), sign out and back in through Settings automatically.
    # AUTO_ICLOUD_RELOGIN=0 turns this off.
    if [ "${AUTO_ICLOUD_RELOGIN:-1}" = "1" ] \
       && security find-generic-password -s "OurDays smoke simulator iCloud ($role)" >/dev/null 2>&1; then
      log "$label simulator's iCloud session has expired (cloudd: AuthTokenError 2011); signing it out and back in..."
      OWNER_UDID="$OWNER_UDID" PARTNER_UDID="$PARTNER_UDID" SIM_ICLOUD_DERIVED="$DERIVED" \
        "$ROOT_DIR/Scripts/sim-icloud-relogin.sh" "$role" \
        || fail "$label simulator: automatic iCloud re-login failed (see above). Sign in by hand in Settings, then rerun."
    else
      fail "$label simulator's iCloud session has expired (cloudd: AuthTokenError 2011). Run Scripts/sim-icloud-relogin.sh $role (after a one-time 'Scripts/sim-icloud-relogin.sh store $role'), or sign in again in Settings by hand, then rerun. Last line: $last"
    fi
  else
    log "$label: cloudd completed a CloudKit operation recently, iCloud token looks valid."
  fi
}

# The record of the throwaway calendar's event, set by the caller: CAL_KEY (its mirror
# key) and CAL_TITLE.
record_probe() { # record_probe <udid> <console-log-name> <description>
  launch_app "$1" "$2" -ShareCalProbeEventRecord "$CAL_KEY"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventRecord (key=|failed)" $DIAG_TIMEOUT "$3" | tail -1 | tr -d '\r'
}
assert_record_shared() { # assert_record_shared <probe line> <who>
  local copy
  for copy in cloud local; do
    echo "$1" | grep -qF "$copy=[live;visibility=fullDetails;title=$CAL_TITLE;calendar=OurDays Smoke Calendar;location=Smoke Location;notes=Smoke Notes;" \
      || fail "$2: the $copy copy is not the full event. Probe: $1"
  done
}
assert_record_withdrawn() { # assert_record_withdrawn <probe line> <who>
  local copy
  for copy in cloud local; do
    echo "$1" | grep -qF "$copy=[deleted;visibility=hidden;title=Busy;calendar=;location=;notes=;url=]" \
      || fail "$2: the $copy copy still says something about the event. Probe: $1"
  done
}
event_comments() { # event_comments <udid> <console-log-name> <title> <description>
  launch_app "$1" "$2" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$3"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "$4" | tail -1 | tr -d '\r'
}

# ---------- Pairing (dev-pairing-smoke.sh, upgrade-smoke.sh) ----------
# Share acceptance is the cross-region-sensitive step. CloudKit can reject the accept
# with a transient serverRejectedRequest (HTTP 502 ServerHTTPError, CKError code 15)
# when the request has to hop between storage regions (China GCBD ↔ US/global). That
# class is retryable, so re-issue the accept a few times before giving up.
ACCEPT_MAX_ATTEMPTS="${ACCEPT_MAX_ATTEMPTS:-4}"   # total tries per accept (1 + retries)
ACCEPT_RETRY_BACKOFF="${ACCEPT_RETRY_BACKOFF:-15}" # seconds to wait between attempts

# Launches the accept-share diagnostic and waits for `acceptShare succeeded`, retrying
# the whole launch on a transient CloudKit serverRejectedRequest / 502 ServerHTTPError.
# A non-transient acceptShare failure (e.g. permissionFailure) fails immediately so we
# never paper over a real bug. Leaves CONSOLE_LOG pointing at the winning attempt's log
# so the caller's follow-up wait_for_console (import, participants) reads the right file.
accept_share_with_retry() { # accept_share_with_retry <udid> <console-log-name> <share-url> <description>
  local udid="$1" logname="$2" url="$3" description="$4"
  # Markers that classify a failed accept as a retryable cross-region server hiccup.
  local transient_re='http status code 5[0-9][0-9]|ServerHTTPError|rawValue: 15|15/2001'
  # The second marker is the share-metadata fetch failing before the accept even starts.
  local accept_failure_re='acceptShare failed|ShareCal accept share probe failed'
  local attempt=1
  while [ "$attempt" -le "$ACCEPT_MAX_ATTEMPTS" ]; do
    log "Accepting share (attempt $attempt/$ACCEPT_MAX_ATTEMPTS): $description"
    launch_app "$udid" "$logname" -ShareCalAcceptShareURL "$url"
    local logfile="$CONSOLE_LOG" deadline=$((SECONDS + ACCEPT_TIMEOUT))
    while [ "$SECONDS" -lt "$deadline" ]; do
      if grep -qE "acceptShare succeeded" "$logfile" 2>/dev/null; then
        grep -E "acceptShare succeeded" "$logfile" | tail -1
        return 0
      fi
      if grep -qE "$accept_failure_re" "$logfile" 2>/dev/null; then
        local failline; failline="$(grep -E "$accept_failure_re" "$logfile" | tail -1)"
        if echo "$failline" | grep -qE "$transient_re"; then
          echo "--- transient CloudKit error (will retry) ---"; echo "$failline"
          break # break the poll loop → relaunch and retry
        fi
        echo "--- non-transient acceptShare failure ---"; echo "$failline"
        fail "share acceptance failed with a non-retryable error: $description"
      fi
      sleep "$POLL_INTERVAL"
    done
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "--- attempt $attempt produced no success/failure marker in ${ACCEPT_TIMEOUT}s ---"
      tail -5 "$logfile" 2>/dev/null
    fi
    attempt=$((attempt + 1))
    [ "$attempt" -le "$ACCEPT_MAX_ATTEMPTS" ] && sleep "$ACCEPT_RETRY_BACKOFF"
  done
  echo "--- last console lines ($CONSOLE_LOG) ---"; tail -8 "$CONSOLE_LOG" 2>/dev/null
  fail "share acceptance did not succeed after $ACCEPT_MAX_ATTEMPTS attempts: $description"
}

seed_defaults() { # skip first-run sheets that would otherwise block automation
  local udid="$1" name="$2"
  xcrun simctl spawn "$udid" defaults write "$BUNDLE_ID" currentDisplayName "$name"
  xcrun simctl spawn "$udid" defaults write "$BUNDLE_ID" hasCompletedInitialProfilePrompt -bool YES
  xcrun simctl spawn "$udid" defaults write "$BUNDLE_ID" hasResolvedExistingICloudDataPrompt -bool YES
}

# The app's success markers are info-level Logger lines; without this they are
# memory-only and invisible to `log show`.
log_app_info() {
  local udid
  for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
    xcrun simctl spawn "$udid" log config --mode "level:info,persist:info" \
      --subsystem com.leeberty.CoupleCalendar 2>/dev/null || true
  done
}
purge_test_data() { # purge_test_data <udid> <console-log-name> <label>
  xcrun simctl install "$1" "$APP_PATH"
  xcrun simctl privacy "$1" grant calendar "$BUNDLE_ID" 2>/dev/null || true
  launch_app "$1" "$2" -ShareCalPurgeSmokeTestData
  local purged
  purged=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag purgeSmokeTestData succeeded" $SYNC_TIMEOUT "$3 clears earlier runs' test data")
  log "$3: ${purged##*purgeSmokeTestData succeeded }"
  xcrun simctl terminate "$1" "$BUNDLE_ID" 2>/dev/null || true
}

# Installs $APP_PATH afresh on both simulators and pairs them. Leaves OWNER_ID and
# PARTNER_ID, the two member IDs.
pair_devices() {
  log "Resetting app state on both simulators (uninstall + reinstall)..."
  xcrun simctl uninstall "$OWNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl uninstall "$PARTNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl install "$OWNER_UDID" "$APP_PATH"
  xcrun simctl install "$PARTNER_UDID" "$APP_PATH"
  xcrun simctl privacy "$OWNER_UDID" grant calendar "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl privacy "$PARTNER_UDID" grant calendar "$BUNDLE_ID" 2>/dev/null || true
  seed_defaults "$OWNER_UDID" "SmokeOwner"
  seed_defaults "$PARTNER_UDID" "SmokePartner"

  # 1. Owner: seed event + create share, capture invite URL
  log "Owner: seeding test event and preparing pairing share..."
  launch_app "$OWNER_UDID" "owner-prepare" -ShareCalSeedCalendarEvent -ShareCalPreparePairingShare
  URL_LINE=$(wait_for_console "$CONSOLE_LOG" "ShareCalPairingShareURL:" $SHARE_URL_TIMEOUT "owner share URL")
  SHARE_URL=$(echo "$URL_LINE" | grep -oE 'https://[^" ]+' | tail -1)
  [ -n "$SHARE_URL" ] && [ "$SHARE_URL" != "missing" ] || fail "no share URL captured"
  log "Share URL: $SHARE_URL"

  # The first automatic sync ran before pairing state existed, so force one more
  # sync to upload the seeded event mirror before the partner looks for it.
  log "Owner: syncing to upload the seeded event mirror..."
  launch_app "$OWNER_UDID" "owner-upload" -ShareCalForceSync
  wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "owner mirror upload sync"

  # 2. Partner: accept share via URL (no system prompt)
  log "Partner: accepting owner's share..."
  accept_share_with_retry "$PARTNER_UDID" "partner-accept" "$SHARE_URL" "partner share acceptance"
  wait_for_console "$CONSOLE_LOG" "fetchSharedEventMirrors fetched records=[1-9]" $IMPORT_TIMEOUT \
    "partner importing owner's event mirror"

  # 3. Partner: share back
  log "Partner: preparing reverse share..."
  launch_app "$PARTNER_UDID" "partner-prepare" \
    -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "Partner Smoke Event" \
    -ShareCalPreparePairingShare
  URL_LINE2=$(wait_for_console "$CONSOLE_LOG" "ShareCalPairingShareURL:" $SHARE_URL_TIMEOUT "partner share URL")
  SHARE_URL2=$(echo "$URL_LINE2" | grep -oE 'https://[^" ]+' | tail -1)
  [ -n "$SHARE_URL2" ] && [ "$SHARE_URL2" != "missing" ] || fail "no reverse share URL captured"
  log "Reverse share URL: $SHARE_URL2"

  log "Partner: syncing to upload its event mirror..."
  launch_app "$PARTNER_UDID" "partner-upload" -ShareCalForceSync
  wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "partner mirror upload sync"

  # 4. Owner: accept reverse share, verify mutual pairing
  log "Owner: accepting partner's share..."
  accept_share_with_retry "$OWNER_UDID" "owner-accept" "$SHARE_URL2" "owner share acceptance"
  wait_for_console "$CONSOLE_LOG" "fetchSharedEventMirrors fetched records=[1-9]" $IMPORT_TIMEOUT \
    "owner importing partner's event mirror"
  wait_for_console "$CONSOLE_LOG" "fetchOutgoingShareParticipantIDs succeeded count=1" $PARTICIPANT_TIMEOUT \
    "owner sees partner as accepted participant (userRecordID available)"

  # 5. Partner: one more sync so it sees the owner joined its share
  log "Partner: final sync to confirm mutual state..."
  launch_app "$PARTNER_UDID" "partner-final" -ShareCalForceSync
  wait_for_console "$CONSOLE_LOG" "fetchOutgoingShareParticipantIDs succeeded count=1" $PARTICIPANT_TIMEOUT \
    "partner sees owner as accepted participant"
  xcrun simctl terminate "$OWNER_UDID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl terminate "$PARTNER_UDID" "$BUNDLE_ID" 2>/dev/null || true

  # 6. Verify stored pairing identities
  # Settings can be lost on their way to the disk (once something on the Mac restarted the
  # simulators' settings service at that very second). The next sync puts them back, so only
  # an app that stays wrong after one more fails.
  log "Verifying stored pairing state..."
  local round udid
  for round in 1 2; do
    OWNER_ID=$(read_default "$OWNER_UDID" currentMemberID)
    OWNER_PARTNER=$(read_default "$OWNER_UDID" partnerShareOwnerID)
    PARTNER_ID=$(read_default "$PARTNER_UDID" currentMemberID)
    PARTNER_PARTNER=$(read_default "$PARTNER_UDID" partnerShareOwnerID)
    echo "Owner   memberID=$OWNER_ID partner=$OWNER_PARTNER"
    echo "Partner memberID=$PARTNER_ID partner=$PARTNER_PARTNER"
    [ "$OWNER_PARTNER" = "$PARTNER_ID" ] && [ "$PARTNER_PARTNER" = "$OWNER_ID" ] && [ "$OWNER_ID" != "(none)" ] && return 0
    [ "$round" = 1 ] || break
    log "They don't match yet; one more sync on both..."
    for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
      launch_app "$udid" "pairing-again-$udid" -ShareCalForceSync
      wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "one more sync after pairing"
      xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
      sleep 3
    done
  done
  fail "the two devices don't hold each other's member ID"
}

# ---------- UI tests ----------
# What the test itself reads goes in front of the call, as TEST_RUNNER_<name>=<value>.
run_ui_test() { # run_ui_test <udid> <test> <result bundle>
  rm -rf "$3"
  xcodebuild "$UI_TEST_ACTION" \
    -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
    -configuration Debug -destination "platform=iOS Simulator,id=$1" \
    -parallel-testing-enabled NO \
    -derivedDataPath "$DERIVED" \
    -resultBundlePath "$3" \
    -only-testing:"OurDaysUITests/OurDaysUITests/$2" \
    OURDAYS_APP_ENTITLEMENTS=OurDays/App/OurDays.entitlements \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
    -quiet
}

# ---------- The zone my partner sees ----------
label() {
  case "$1" in
    "$OWNER_UDID") echo "Owner" ;;
    "$PARTNER_UDID") echo "Partner" ;;
    *) echo "Mac" ;;
  esac
}
log_name() { echo "${LOG_PREFIX:-smoke}-$2-$(label "$1" | tr '[:upper:]' '[:lower:]')"; } # log_name <device> <step>
# zone_line <device> <step> [launch argument...]: sets the zone or only reads it, syncs, and
# prints the app's line.
zone_line() {
  local device="$1" step="$2" line; shift 2
  [ $# -gt 0 ] || set -- -ShareCalProbeOwnZone
  launch_app "$device" "$(log_name "$device" "$step")" "$@"
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag ownZone " $DIAG_TIMEOUT "$step: $(label "$device") reads the zone settings" | tail -1 | tr -d '\r')"
  [[ "$line" != *" sync=failed" ]] || fail "$step: $(label "$device")'s sync failed. Log: ${line##* mode=}"
  echo "$line"
}
zone_in_cloud() { sed -n 's/.*ShareCalDiag ownZone \(.*\) me=.*/\1/p'; }   # the record's two fields
