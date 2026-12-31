#!/usr/bin/env bash
# One platform's device-test pipeline: optional build + install, then (once the flows are ready) every flow in ONE
# Maestro process (--device), a solo retry per failed flow, device logs, secret redaction, logs/<platform>/summary.json.
# Run one instance per platform; Android and iOS instances run at the same time. Start it before the flows exist
# (--flows-from) so the build overlaps planning.
# Prints one JSON line. Exit 0 when summary.json was written (failing flows are results, not errors),
# 1 on a real error ({"error":...}), 2 on bad usage.
set -u

usage() {
  cat <<'EOF'
Usage: run-platform.sh --platform android|ios --device ID --run DIR [options] (FLOW... | --flows-from FILE)

  --platform P          android or ios
  --device ID           adb serial or simulator UDID (passed to `maestro --device`)
  --run DIR             run directory (.device-test/runs/<run-id>); summary paths are relative to it
  --flows-from FILE     after the build, wait until FILE exists, then run the flows it lists (one path per line,
                        relative to FILE's directory or absolute; blank lines and # comments ignored)
  --app-id ID           app id (iOS: finds the process name for `log show`)
  --device-name NAME    AVD or simulator name, exported as DEVICE_NAME for --build (DEVICE_ID = --device)
  --build CMD           build + install command, run with bash in --cwd; output to logs/<platform>/build[-T].log
  --cwd DIR             working directory for --build (the worktree)
  --prewarm URL         fetch this Metro bundle URL while the build runs (first launch then does not wait for it)
  --built-sha-file F    after a successful build, write the worktree's HEAD SHA to F (native-built-sha-<platform>)
  --session FLOW        login flow: runs first in the same Maestro process (the base session and the smoke check),
                        once more alone if it fails, and before a retry of a flow that does not call it itself
  --secrets A,B         env var names: values are redacted from logs, artifacts and junit, and each one a flow
                        references as ${NAME} is passed to Maestro with -e (unless --strip-secrets); exit 1
                        before anything runs when one of them has no value in the environment
  -e NAME[=VALUE]       pass another variable to Maestro (value read from the environment when omitted)
  --strip-secrets       untrusted PR: no secret reaches the build or Maestro
  --metro-port N        Metro port this platform uses (recorded in summary.json)
  --backend-port N      backend port this platform uses (recorded in summary.json)
  --tag T               output-name suffix for a later attempt (e.g. attempt2: fixed flows and unchanged reruns);
                        implies --no-retry
  --settings LIST       run under other device settings: dark, large-text, reduced-motion (Android only), separated by
                        commas; restored at the end. A separate condition, not a later attempt: --variant is the list
                        (dark+large-text) unless given
  --variant NAME        another separate condition, e.g. release (with --build '<release build>'). report.mjs build
                        lists its flows as scenarios <id>@NAME; default --tag NAME; failed flows are rerun once
  --baseline            the old code is installed (checkout.mjs <base>, --build): results go to scenarios[].baseline;
                        default --tag base (base-NAME with a variant); failed flows are rerun once
  --animations MODE     Android: keep (default) the device's animation scales, or off = all three 0 for the run, which
                        React Native and Reanimated treat as the user's "Remove animations" (reduced motion)
  --no-retry            do not rerun failed flows
  --timeout SEC         limit for the build, the wait for flows, and each Maestro run (default 1200; 2400 for the wait)

For the run only (values logged before/during/after, restored at the end, also on early exit): what --settings names,
and on Android hide_error_dialogs 1 and with --animations off the three animation scales 0. ANR and crash dialogs are
then not shown; ANRs still land in logs/android/anr.log, crashes in crash.log. An ANR or crash dialog that was already
on screen is dismissed before each Maestro run (Wait, else Close app) and recorded in run.log and summary.json notes.
Outputs (relative to --run): junit/<platform>[-T].xml, junit/<platform>[-T]-<flow>-rerun.xml,
artifacts/<platform>[-T]/, artifacts/<platform>[-T]-<flow>-rerun/, logs/<platform>/ (run.log, build.log,
maestro*.txt, crash.log + anr.log | device-errors.log, summary[-T].json); all of them carry -T in a tagged run.
Stdout: {"platform","summary","status","flows","passed","failed","passed_on_retry","failed_twice","not_run"}
EOF
}

PLATFORM=""; DEVICE=""; RUN=""; APP_ID=""; DEVICE_NAME=""; BUILD=""; CWD="."; STRIP=0; SESSION=""; SECRETS=""
METRO_PORT=""; BACKEND_PORT=""; TAG=""; RETRY=1; TIMEOUT=1200; ENV_ARGS=(); ENV_NAMES=""; FLOWS=(); FLOWS_FROM=""
BUILT_SHA_FILE=""; PREWARM=""; ANIMATIONS=keep; WAIT_FLOWS=2400; SETTINGS=""; VARIANT=""; BASELINE=""; NO_RETRY=0
bad() { printf '{"error":"%s"}\n' "$1"; exit 2; }
# A value flag needs a value that is not another flag. A numeric flag needs a positive number as its reader takes it:
# --timeout an integer for the [ -ge ] checks (07 is 7; 1.5 is a shell error there), a port what report.mjs's
# Number() takes for summary.json (07, 1.5, 1e3).
val() { [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || bad "$1 needs a value"; }
num() { val "$@"; case "$1" in
    --timeout) [ "$2" -gt 0 ] 2>/dev/null ;;
    *) node -e 'process.exit(Number(process.argv[1]) > 0 ? 0 : 1)' -- "$2" 2>/dev/null ;;
  esac || bad "$1 needs a positive number"; }
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --platform) val "$@"; PLATFORM="$2"; shift 2 ;;
    --device) val "$@"; DEVICE="$2"; shift 2 ;;
    --run) val "$@"; RUN="$2"; shift 2 ;;
    --flows-from) val "$@"; FLOWS_FROM="$2"; shift 2 ;;
    --app-id) val "$@"; APP_ID="$2"; shift 2 ;;
    --device-name) val "$@"; DEVICE_NAME="$2"; shift 2 ;;
    --build) val "$@"; BUILD="$2"; shift 2 ;;
    --cwd) val "$@"; CWD="$2"; shift 2 ;;
    --built-sha-file) val "$@"; BUILT_SHA_FILE="$2"; shift 2 ;;
    --prewarm) val "$@"; PREWARM="$2"; shift 2 ;;
    --strip-secrets) STRIP=1; shift ;;
    --session) val "$@"; SESSION="$2"; shift 2 ;;
    -e) val "$@"; [ -n "$2" ] || bad "-e needs NAME or NAME=VALUE"
        case "$2" in *=*) ENV_ARGS+=(-e "$2") ;; *) ENV_ARGS+=(-e "$2=$(printenv "$2")") ;; esac
        ENV_NAMES="$ENV_NAMES${ENV_NAMES:+,}${2%%=*}"; shift 2 ;;
    --secrets) val "$@"; SECRETS="$2"; shift 2 ;;
    --metro-port) num "$@"; METRO_PORT="$2"; shift 2 ;;
    --backend-port) num "$@"; BACKEND_PORT="$2"; shift 2 ;;
    --tag) val "$@"; TAG="$2"; shift 2 ;;
    --settings) val "$@"; SETTINGS="$2"; shift 2 ;;
    --variant) val "$@"; VARIANT="$2"; shift 2 ;;
    --baseline) BASELINE=1; shift ;;
    --no-retry) NO_RETRY=1; shift ;;
    --animations) val "$@"; case "$2" in keep|off) ANIMATIONS="$2" ;; *) bad "--animations must be keep or off" ;; esac; shift 2 ;;
    --timeout) num "$@"; TIMEOUT="$2"; WAIT_FLOWS="$2"; shift 2 ;;
    --) shift; FLOWS+=("$@"); break ;;
    -*) bad "unknown argument: $1" ;;
    *) FLOWS+=("$1"); shift ;;
  esac
done
case "$PLATFORM" in android|ios) ;; *) bad "--platform must be android or ios" ;; esac
[ -n "$DEVICE" ] || bad "--device is required"
[ -n "$RUN" ] || bad "--run is required"
[ ${#FLOWS[@]} -gt 0 ] || [ -n "$FLOWS_FROM" ] || bad "no flow files given (FLOW... or --flows-from)"
[ ${#FLOWS[@]} -eq 0 ] || [ -z "$FLOWS_FROM" ] || bad "give FLOW... or --flows-from, not both"
for s in ${SETTINGS//,/ }; do
  case "$s" in
    dark|large-text) ;;
    reduced-motion) [ "$PLATFORM" = android ] || bad "--settings reduced-motion is Android only"; ANIMATIONS=off ;;
    *) bad "--settings: unknown setting $s (dark, large-text, reduced-motion)" ;;
  esac
done
[ -n "$VARIANT" ] || VARIANT="${SETTINGS//,/+}"
case "$VARIANT" in *[!a-z0-9+-]*) bad "--variant takes a-z, 0-9, + and -" ;; esac
# A plain --tag is a later attempt; a variant or the old code is a condition of its own, with its own solo retries.
if [ -n "$VARIANT$BASELINE" ]; then TAG="${TAG:-${BASELINE:+base}${BASELINE:+${VARIANT:+-}}$VARIANT}"; elif [ -n "$TAG" ]; then RETRY=0; fi
[ $NO_RETRY -eq 0 ] || RETRY=0
fail() { printf '{"error":"%s"}\n' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"; exit 1; }
command -v maestro >/dev/null 2>&1 || fail "maestro not found on PATH"
command -v node >/dev/null 2>&1 || fail "node not found on PATH"
# A secret without a value would silently escape redaction (env file not sourced): stop before anything runs.
for n in ${SECRETS//,/ }; do [ -n "$(printenv "$n")" ] || fail "no value in the environment for secret $n: source the env file (nothing was run)"; done
mkdir -p "$RUN" 2>/dev/null || fail "cannot create $RUN"
RUN="$(cd "$RUN" && pwd)"
abs() { (cd "$(dirname "$1")" 2>/dev/null && printf '%s/%s' "$(pwd)" "$(basename "$1")"); }
[ -z "$FLOWS_FROM" ] || FLOWS_FROM="$(abs "$FLOWS_FROM")" || fail "no directory for --flows-from: create <run>/flows/ first"
[ -z "$BUILT_SHA_FILE" ] || BUILT_SHA_FILE="$(abs "$BUILT_SHA_FILE")" || fail "no directory for --built-sha-file"

SKILL="$(cd "$(dirname "$0")/.." && pwd)"
SFX="${TAG:+-$TAG}"
LOGD="$RUN/logs/$PLATFORM"; mkdir -p "$LOGD" "$RUN/junit" "$RUN/artifacts"
LOG="$LOGD/run$SFX.log"; STATE="$LOGD/state$SFX.tsv"; : > "$STATE"
rm -f "$LOGD/summary$SFX.json"   # a repeated pipeline (after a pause): `report.mjs wait` must not read the old result
ts() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG"; }
state() { local IFS=$'\t'; printf '%s\n' "$*" >> "$STATE"; }
state meta platform "$PLATFORM"; state meta device "$DEVICE"; state meta device_name "$DEVICE_NAME"
state meta app_id "$APP_ID"; state meta tag "$TAG"; state meta metro_port "$METRO_PORT"
state meta backend_port "$BACKEND_PORT"; state meta secrets "$SECRETS"; state meta started "$(ts)"
state meta variant "$VARIANT"; state meta baseline "$BASELINE"
log "run-platform $PLATFORM on $DEVICE${TAG:+, tag $TAG}"

# Stop a process tree (npx/gradle/xcodebuild wrappers have nested workers).
killtree() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do killtree "$c"; done; kill "$1" 2>/dev/null; }
# Wait for PID; stop it after TIMEOUT seconds. Sets WAIT_EXIT and WAIT_TIMED_OUT.
wait_limited() {
  local pid=$1 start; start=$(date +%s); WAIT_TIMED_OUT=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ $(( $(date +%s) - start )) -ge "$TIMEOUT" ]; then killtree "$pid"; WAIT_TIMED_OUT=1; break; fi
    sleep 1
  done
  wait "$pid" 2>/dev/null; WAIT_EXIT=$?
}

# --- Android: device settings for the run, restored at the end (also on early exit) ---
ADB=""
if [ "$PLATFORM" = android ]; then
  for d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do [ -n "$d" ] && [ -x "$d/platform-tools/adb" ] && { ADB="$d/platform-tools/adb"; break; }; done
  [ -n "$ADB" ] || ADB=$(command -v adb 2>/dev/null) || true
  [ -n "$ADB" ] || fail "adb not found"
  "$ADB" -s "$DEVICE" get-state >/dev/null 2>&1 || fail "device $DEVICE is not connected"
fi
# key=value for the run. hide_error_dialogs: a "System UI isn't responding" dialog blocked whole flows under load.
RUN_SETTINGS=""; ASKED=""
if [ "$PLATFORM" = android ]; then
  RUN_SETTINGS="hide_error_dialogs=1"
  # Scales 0 change what a React Native app does (reduced motion), so only on request.
  [ "$ANIMATIONS" = keep ] || RUN_SETTINGS="window_animation_scale=0 transition_animation_scale=0 animator_duration_scale=0 $RUN_SETTINGS"
fi
# 1.3 and extra-extra-extra-large are about the same step: the largest text size below the accessibility sizes.
case ",$SETTINGS," in *,dark,*) if [ "$PLATFORM" = android ]; then ASKED="night_mode=yes"; else ASKED="appearance=dark"; fi ;; esac
case ",$SETTINGS," in *,large-text,*) if [ "$PLATFORM" = android ]; then ASKED="$ASKED font_scale=1.3"; else ASKED="$ASKED content_size=extra-extra-extra-large"; fi ;; esac
RUN_SETTINGS="${RUN_SETTINGS}${ASKED:+ $ASKED}"
get_setting() {
  case "$1" in
    night_mode) "$ADB" -s "$DEVICE" shell cmd uimode night 2>/dev/null | sed -n 's/^Night mode: *//p' ;;
    font_scale) "$ADB" -s "$DEVICE" shell settings get system font_scale 2>/dev/null ;;
    appearance|content_size) xcrun simctl ui "$DEVICE" "$1" 2>/dev/null ;;
    *) "$ADB" -s "$DEVICE" shell settings get global "$1" 2>/dev/null ;;
  esac | tr -d '\r\n '
}
put_setting() {
  local ns=global
  case "$1" in
    night_mode) "$ADB" -s "$DEVICE" shell cmd uimode night "$2" ;;
    appearance|content_size) xcrun simctl ui "$DEVICE" "$1" "$2" ;;
    *) [ "$1" != font_scale ] || ns=system
       if [ -z "$2" ] || [ "$2" = null ]; then "$ADB" -s "$DEVICE" shell settings delete $ns "$1"
       else "$ADB" -s "$DEVICE" shell settings put $ns "$1" "$2"; fi ;;
  esac >/dev/null 2>&1
}
settings_now() { local p k out=""; for p in $RUN_SETTINGS; do k=${p%%=*}; out="$out$k=$(get_setting "$k") "; done; printf '%s' "${out% }"; }
# A running app may keep the old text size and motion setting: it must not run across a change.
stop_app() {
  [ -n "$SETTINGS" ] && [ -n "$APP_ID" ] || return 0
  if [ "$PLATFORM" = android ]; then "$ADB" -s "$DEVICE" shell am force-stop "$APP_ID"; else xcrun simctl terminate "$DEVICE" "$APP_ID"; fi >/dev/null 2>&1
}
SETTINGS_BEFORE=""
restore_settings() {
  [ -n "$SETTINGS_BEFORE" ] || return 0
  local p after
  for p in $SETTINGS_BEFORE; do put_setting "${p%%=*}" "${p#*=}"; done
  SETTINGS_BEFORE=""
  stop_app
  after=$(settings_now); log "device settings after: $after"; state settings after "$after"
}
trap restore_settings EXIT
trap 'exit 143' TERM INT
if [ -n "$RUN_SETTINGS" ]; then
  before=$(settings_now)
  # Never change what cannot be put back.
  for p in $before; do case "$p" in night_mode=|appearance=|appearance=un*|content_size=|content_size=un*) fail "cannot read ${p%%=*} of $DEVICE: --settings is not supported there (nothing was changed)" ;; esac; done
  SETTINGS_BEFORE=$before; log "device settings before: $before"; state settings before "$before"
  for p in $RUN_SETTINGS; do put_setting "${p%%=*}" "${p#*=}"; done
  during=$(settings_now); log "device settings during: $during"; state settings during "$during"
  for p in $ASKED; do case " $during " in *" $p "*) ;; *) fail "$DEVICE did not take $p (now: $during)" ;; esac; done
  stop_app
fi
[ "$PLATFORM" != android ] || state meta reverse_before "$("$ADB" -s "$DEVICE" reverse --list 2>/dev/null | awk '{print $2}' | paste -sd, -)"

summarize() {
  restore_settings
  state meta ended "$(ts)"
  node "$SKILL/scripts/report.mjs" summarize "$RUN" "$PLATFORM" ${TAG:+--tag "$TAG"}
}

# --- Prewarm this platform's JS bundle in the background while the build runs ---
PREWARM_PID=""
if [ -n "$PREWARM" ]; then
  ( t0=$(ts); code=$(curl -s -o /dev/null -w '%{http_code}' "$PREWARM"); state prewarm "$code" "$t0" "$(ts)" ) &
  PREWARM_PID=$!
fi

# --- Build + install ---
if [ -n "$BUILD" ]; then
  t0=$(ts); log "build: $BUILD (cwd $CWD)"
  (
    cd "$CWD" || exit 1
    export DEVICE_ID="$DEVICE" DEVICE_NAME="$DEVICE_NAME"
    if [ $STRIP -eq 1 ]; then for n in ${SECRETS//,/ }; do unset "$n"; done; fi
    exec bash -c "$BUILD"
  ) > "$LOGD/build$SFX.log" 2>&1 &
  wait_limited $!
  state phase build_install "$t0" "$(ts)"; state build exit "$WAIT_EXIT"; state build timed_out "$WAIT_TIMED_OUT"
  log "build exit $WAIT_EXIT$([ "$WAIT_TIMED_OUT" = 1 ] && echo ' (timed out)')"
  if [ "$WAIT_EXIT" -ne 0 ]; then summarize; exit 0; fi
  if [ -n "$BUILT_SHA_FILE" ]; then
    git -C "$CWD" rev-parse HEAD > "$BUILT_SHA_FILE" 2>/dev/null && log "native build of $(cat "$BUILT_SHA_FILE") recorded in $BUILT_SHA_FILE"
  fi
  git -C "$CWD" rev-parse HEAD > "$LOGD/installed-sha" 2>/dev/null || : > "$LOGD/installed-sha"
fi
# The commit on the device: the last successful build of this run (pipelines without --build test the same app).
state meta sha "$(cat "$LOGD/installed-sha" 2>/dev/null)"

[ -z "$PREWARM_PID" ] || wait "$PREWARM_PID"

# hide_error_dialogs only stops new dialogs. One that is already up (an emulator left idle for hours) covers the app and
# fails every flow, so tap its own button: "Wait" keeps the process; "Close app" only when there is no Wait.
error_dialog() { "$ADB" -s "$DEVICE" shell dumpsys window windows 2>/dev/null | tr -d '\r' | grep -oE 'Application (Not Responding|Error): [A-Za-z0-9._:]+' | head -1; }
clear_error_dialogs() {
  local n d xy
  for n in 1 2 3; do
    d=$(error_dialog); [ -n "$d" ] || return 0
    xy=$("$ADB" -s "$DEVICE" exec-out uiautomator dump /dev/tty 2>/dev/null | perl -0777 -ne '
      for my $id ("aerr_wait", "aerr_close") {
        for my $node (/<node [^>]*>/g) {
          next unless $node =~ /resource-id="android:id\/$id"/ && $node =~ /bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/;
          printf "%s %d %d", $id, ($1 + $3) / 2, ($2 + $4) / 2; exit;
        }
      }')
    [ -n "$xy" ] || break
    # shellcheck disable=SC2086
    set -- $xy; "$ADB" -s "$DEVICE" shell input tap "$2" "$3" >/dev/null 2>&1
    log "system dialog '$d' dismissed before Maestro ($1)"; state note "system dialog '$d' was on screen before Maestro; dismissed ($1)"
    sleep 2
  done
  d=$(error_dialog); [ -z "$d" ] && return 0
  log "system dialog '$d' is still on screen"; state note "system dialog '$d' is still on screen: flows may fail behind it (class env)"
}

# Also now: the agent tries its flows by hand while this pipeline waits.
[ "$PLATFORM" != android ] || clear_error_dialogs

# --- Wait for the flows (the agent plans and writes them while the build runs) ---
if [ -n "$FLOWS_FROM" ]; then
  t0=$(ts); start=$(date +%s)
  until [ -f "$FLOWS_FROM" ]; do
    if [ $(( $(date +%s) - start )) -ge "$WAIT_FLOWS" ]; then state phase wait_flows "$t0" "$(ts)"; state note "no flow list after ${WAIT_FLOWS}s: $FLOWS_FROM"; summarize; exit 0; fi
    sleep 1
  done
  state phase wait_flows "$t0" "$(ts)"
  base=$(dirname "$FLOWS_FROM")
  while IFS= read -r line || [ -n "$line" ]; do
    line=$(printf '%s' "$line" | sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [ -z "$line" ] && continue
    case "$line" in /*) FLOWS+=("$line") ;; *) FLOWS+=("$base/$line") ;; esac
  done < "$FLOWS_FROM"
  [ ${#FLOWS[@]} -gt 0 ] || { state note "flow list is empty: $FLOWS_FROM"; summarize; exit 0; }
  log "flows from $FLOWS_FROM: ${#FLOWS[@]}"
fi
for i in "${!FLOWS[@]}"; do [ -f "${FLOWS[$i]}" ] || { state note "flow not found: ${FLOWS[$i]}"; summarize; exit 1; }; FLOWS[$i]="$(abs "${FLOWS[$i]}")"; done
if [ -n "$SESSION" ]; then [ -f "$SESSION" ] || { state note "session flow not found: $SESSION"; summarize; exit 1; }; SESSION="$(abs "$SESSION")"; fi
DUP=$(for f in "${FLOWS[@]}" ${SESSION:+"$SESSION"}; do basename "$f"; done | sort | uniq -d | head -1)
[ -z "$DUP" ] || { state note "flow file names must be unique in one run (junit matches by file name): $DUP"; summarize; exit 2; }
# Maestro names each flow's artifact folder after its `name:` (else the file name): those must be unique too.
DUP=$(for f in "${FLOWS[@]}" ${SESSION:+"$SESSION"}; do n=$(sed -n 's/^name: *//p' "$f" | head -1); b=$(basename "$f"); echo "${n:-${b%.*}}"; done | sort | uniq -d | head -1)
[ -z "$DUP" ] || { state note "flow names must be unique in one run (artifact folders are named after them): $DUP"; summarize; exit 2; }
state meta session "$SESSION"
for f in "${FLOWS[@]}"; do state flow "$f"; done
# Content hashes tell an identical rerun (flaky) from a fixed flow (test_bug) in report.mjs build.
node "$SKILL/scripts/report.mjs" hash "${FLOWS[@]}" ${SESSION:+"$SESSION"} | while IFS=$'\t' read -r h f; do state hash "$f" "$h"; done

# Secrets: pass to Maestro only the ones the flows (and their subflows) reference; redact all of them.
if [ $STRIP -eq 0 ] && [ -n "$SECRETS" ]; then
  DIRS=$(for f in "${FLOWS[@]}" ${SESSION:+"$SESSION"}; do dirname "$f"; done | sort -u)
  USED=$(printf '%s\n' "$DIRS" | while IFS= read -r d; do grep -rhoE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' --include='*.yaml' --include='*.yml' "$d" 2>/dev/null; done | sort -u)
  for n in ${SECRETS//,/ }; do
    case ",$ENV_NAMES," in *",$n,"*) continue ;; esac
    printf '%s\n' "$USED" | grep -qxF "\${$n}" || continue
    ENV_ARGS+=(-e "$n=$(printenv "$n")"); ENV_NAMES="$ENV_NAMES${ENV_NAMES:+,}$n"
  done
fi
state meta env "$ENV_NAMES"
log "maestro env: ${ENV_NAMES:-none}"

# --- Log anchors: device time (Android) / host time (iOS) at the start of the Maestro phase ---
if [ "$PLATFORM" = android ]; then
  DEV_TIME=$("$ADB" -s "$DEVICE" shell "date +'%m-%d %H:%M:%S.000'" 2>/dev/null | tr -d '\r')
else
  HOST_TIME=$(date '+%Y-%m-%d %H:%M:%S')
fi

# Record the TCP ports the Maestro JVM talks to on this host (its driver connection), while it runs.
sample_ports() {
  local pid=$1 seen=" " p
  command -v lsof >/dev/null 2>&1 || { state note "lsof not available: driver ports not recorded"; return; }
  while kill -0 "$pid" 2>/dev/null; do
    for p in $(lsof -nP -a -p "$pid" -iTCP -sTCP:ESTABLISHED 2>/dev/null | awk 'NR>1 {split($9,a,"->"); n=split(a[2],b,":"); if (a[2] ~ /^(127\.0\.0\.1|\[::1\]|localhost)/) print b[n]}' | sort -u); do
      case "$seen" in *" $p "*) ;; *) seen="$seen$p "; state port driver "$p" ;; esac
    done
    sleep 2
  done
}

# run_maestro KIND FLOW_FOR_RETRY JUNIT ARTIFACTS STDOUT FILES...
run_maestro() {
  local kind=$1 flow=$2 junit=$3 art=$4 out=$5 t0; shift 5
  [ "$PLATFORM" != android ] || clear_error_dialogs
  t0=$(ts)
  maestro --device "$DEVICE" test "$@" --format junit --output "$junit" --test-output-dir "$art" \
    ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} > "$out" 2>&1 &
  local mpid=$!
  sample_ports "$mpid" & local spid=$!
  wait_limited "$mpid"
  kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
  state run "$kind" "$flow" "$junit" "$art" "$out" "$WAIT_EXIT" "$t0" "$(ts)" "$WAIT_TIMED_OUT"
  log "maestro $kind ${flow:+($flow) }exit $WAIT_EXIT$([ "$WAIT_TIMED_OUT" = 1 ] && echo ' (timed out)')"
}
# Maestro writes junit `file=` relative to its working directory; flow file names are unique in a run.
passed_in() { grep -F -e "/$(basename "$2")\"" -e "file=\"$(basename "$2")\"" "$1" 2>/dev/null | grep -q 'status="SUCCESS"'; }

# --- Maestro: base session + every flow in one process ---
T_MAESTRO=$(ts)
LIST=(); [ -n "$SESSION" ] && LIST+=("$SESSION"); LIST+=("${FLOWS[@]}")
JUNIT="$RUN/junit/$PLATFORM$SFX.xml"
run_maestro main "" "$JUNIT" "$RUN/artifacts/$PLATFORM$SFX" "$LOGD/maestro$SFX.txt" "${LIST[@]}"

# --- The session is the smoke check: retry it once alone; if it fails twice the platform stops ---
SMOKE_OK=1
if [ -n "$SESSION" ] && ! passed_in "$JUNIT" "$SESSION"; then
  b=$(basename "$SESSION"); b=${b%.*}
  R_JUNIT="$RUN/junit/$PLATFORM$SFX-$b-rerun.xml"
  run_maestro session_retry "$SESSION" "$R_JUNIT" "$RUN/artifacts/$PLATFORM$SFX-$b-rerun" "$LOGD/maestro$SFX-$b-rerun.txt" "$SESSION"
  passed_in "$R_JUNIT" "$SESSION" || { SMOKE_OK=0; log "session (smoke) failed twice: no flow retries"; }
fi

# --- One solo retry per failed flow (never the whole suite; not for flows marked `# device-test draft:`) ---
if [ $RETRY -eq 1 ] && [ $SMOKE_OK -eq 1 ]; then
  for f in "${FLOWS[@]}"; do
    passed_in "$JUNIT" "$f" && continue
    # A new flow that never passed yet fails mostly on its own mistakes: the agent reads the failure first.
    if [ -z "$VARIANT$BASELINE" ] && grep -qE '^#[[:space:]]*device-test[[:space:]]+draft:' "$f"; then log "no automatic retry for draft flow $(basename "$f")"; continue; fi
    b=$(basename "$f"); b=${b%.*}
    R=(); if [ -n "$SESSION" ] && ! grep -qF "$(basename "$SESSION")" "$f"; then R+=("$SESSION"); fi; R+=("$f")
    run_maestro retry "$f" "$RUN/junit/$PLATFORM$SFX-$b-rerun.xml" "$RUN/artifacts/$PLATFORM$SFX-$b-rerun" \
      "$LOGD/maestro$SFX-$b-rerun.txt" "${R[@]}"
  done
fi
state phase maestro "$T_MAESTRO" "$(ts)"

# --- Device logs ---
T_LOGS=$(ts)
if [ "$PLATFORM" = android ]; then
  "$ADB" -s "$DEVICE" logcat -d -b crash -T "$DEV_TIME" > "$LOGD/crash$SFX.log" 2>&1
  state log crash "$LOGD/crash$SFX.log" "adb logcat -b crash since $DEV_TIME (per-flow logcat is under artifacts)"
  "$ADB" -s "$DEVICE" logcat -d -b events -T "$DEV_TIME" 2>/dev/null | grep -F ' am_anr ' > "$LOGD/anr$SFX.log"
  state log anr "$LOGD/anr$SFX.log" "am_anr events since $DEV_TIME (ANR dialogs are hidden during the run)"
else
  PROC=""
  [ -n "$APP_ID" ] && PROC=$(xcrun simctl appinfo "$DEVICE" "$APP_ID" 2>/dev/null | sed -n 's/^ *CFBundleExecutable = "\{0,1\}\([^";]*\)"\{0,1\};/\1/p' | head -1)
  if [ -n "$PROC" ]; then
    xcrun simctl spawn "$DEVICE" log show --start "$HOST_TIME" --predicate "process == \"$PROC\" AND (messageType == error OR messageType == fault) AND NOT (subsystem BEGINSWITH \"com.apple.network\" OR subsystem BEGINSWITH \"com.apple.CFNetwork\" OR subsystem BEGINSWITH \"com.apple.dt\")" > "$LOGD/device-errors$SFX.log" 2>&1
    state log device_errors "$LOGD/device-errors$SFX.log" "log show errors/faults of $PROC since $HOST_TIME"
  else
    state note "iOS device log not collected: pass --app-id (process name comes from simctl appinfo)"
  fi
fi

# --- Redact secret values (Maestro writes -e values and typed text in clear text) ---
# Only this platform's own files: the other platform may still be writing its own. Case-insensitive (ASCII letters),
# so a case variant of a value (an upper-cased email in quoted PR text) is caught too; values shorter than 4
# characters only exactly, so they cannot wipe ordinary words.
REDACT_DIRS=("$LOGD" "$RUN/junit/$PLATFORM$SFX"*.xml "$RUN/artifacts/$PLATFORM$SFX"*)
for n in ${SECRETS//,/ }; do
  v=$(printenv "$n") || continue; [ -n "$v" ] || continue
  grep -rliF -- "$v" "${REDACT_DIRS[@]}" 2>/dev/null | while IFS= read -r f; do
    N=$n perl -pi -e '$v = $ENV{$ENV{N}}; length($v) < 4 ? s/\Q$v\E/[REDACTED:$ENV{N}]/g : s/\Q$v\E/[REDACTED:$ENV{N}]/gi' "$f"
  done
done
state phase logs "$T_LOGS" "$(ts)"
log "logs collected and redacted"

summarize
