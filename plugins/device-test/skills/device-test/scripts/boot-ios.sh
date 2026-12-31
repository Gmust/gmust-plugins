#!/usr/bin/env bash
# Boot (or reuse) an iOS simulator and wait for a full boot. macOS only. Prints one JSON object on stdout.
# Exit 0 on success, 1 on a real error (JSON {"error":...}), 2 on bad usage.
set -u

usage() {
  cat <<'EOF'
Usage: boot-ios.sh [--simulator NAME [--runtime "iOS 18.3"] | --udid UDID] [--watch] [--timeout SEC]

  --simulator NAME  Simulator name, e.g. "iPhone 16" (default: first available iPhone)
  --runtime RT      Pick NAME on this runtime (default: an already booted one, else the newest runtime)
  --udid UDID       Exact simulator UDID
  --watch           Open Simulator.app on this device (default: headless)
  --timeout SEC     Max seconds to wait for the boot (default 300)

Reuses a booted simulator (started=false); otherwise boots it with `xcrun simctl boot`
and waits with `xcrun simctl bootstatus <udid>` (started=true). Output:
  {"udid","name","runtime","os_version","started","boot_seconds"}
os_version is the exact runtime version from the device (e.g. 18.3.1); runtime is the list label (iOS 18.3).
Shut down a simulator you started with: xcrun simctl shutdown <udid>
EOF
}

NAME=""; RUNTIME=""; UDID=""; WATCH=0; TIMEOUT=300
bad() { printf '{"error":"%s"}\n' "$1"; exit 2; }
# A value flag needs a value that is not another flag; --timeout needs a positive integer as the [ -gt ] check
# below reads it (07 is 7; 1.5 or 1e3 are shell errors there, so they are rejected here).
val() { [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || bad "$1 needs a value"; }
num() { val "$@"; [ "$2" -gt 0 ] 2>/dev/null || bad "$1 needs a positive number"; }
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --simulator) val "$@"; NAME="$2"; shift 2 ;;
    --runtime) val "$@"; RUNTIME="$2"; shift 2 ;;
    --udid) val "$@"; UDID="$2"; shift 2 ;;
    --watch) WATCH=1; shift ;;
    --timeout) num "$@"; TIMEOUT="$2"; shift 2 ;;
    *) echo "{\"error\":\"unknown argument: $1\"}"; exit 2 ;;
  esac
done

fail() { printf '{"error":"%s"}\n' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"; exit 1; }
[ "$(uname -s)" = Darwin ] || fail "iOS simulators need macOS"
command -v xcrun >/dev/null 2>&1 || fail "xcrun not found; install Xcode"

# Lines: runtime<TAB>name<TAB>udid<TAB>state, iPhones only, newest runtime last.
LIST=$(xcrun simctl list devices available 2>/dev/null | awk '
  /^-- iOS / { rt=$0; gsub(/^-- | --$/, "", rt); next }
  /^-- / { rt=""; next }
  rt != "" && match($0, /\([0-9A-F-]{36}\)/) {
    line=$0; sub(/^ +/, "", line); match(line, /\([0-9A-F-]{36}\)/)
    name=substr(line, 1, RSTART-2); udid=substr(line, RSTART+1, 36)
    state=substr(line, RSTART+RLENGTH); gsub(/^ *\(|\) *$/, "", state)
    print rt "\t" name "\t" udid "\t" state
  }')
[ -n "$LIST" ] || fail "no available simulators (xcrun simctl list devices available)"

if [ -n "$UDID" ]; then
  ROW=$(printf '%s\n' "$LIST" | awk -F'\t' -v u="$UDID" '$3==u' | head -1)
  [ -n "$ROW" ] || fail "simulator $UDID not found"
else
  CANDIDATES=$(printf '%s\n' "$LIST" | awk -F'\t' -v n="$NAME" -v r="$RUNTIME" \
    '(n=="" ? $2 ~ /^iPhone/ : $2==n) && (r=="" || $1==r)')
  [ -n "$CANDIDATES" ] || fail "no simulator named '${NAME:-iPhone*}'${RUNTIME:+ on $RUNTIME}"
  ROW=$(printf '%s\n' "$CANDIDATES" | awk -F'\t' '$4=="Booted"' | head -1)
  [ -z "$ROW" ] && ROW=$(printf '%s\n' "$CANDIDATES" | sort -t$'\t' -k1,1V | tail -1)
fi
IFS=$'\t' read -r RT SIM_NAME UDID STATE <<< "$ROW"

START=$(date +%s); STARTED=false
if [ "$STATE" != Booted ]; then
  xcrun simctl boot "$UDID" >/dev/null 2>&1 || fail "xcrun simctl boot $UDID failed"
  STARTED=true
fi
# bootstatus blocks until the device is fully booted; poll it so the timeout is enforced without coreutils.
xcrun simctl bootstatus "$UDID" >/dev/null 2>&1 &
BS=$!
while kill -0 "$BS" 2>/dev/null; do
  if [ $(( $(date +%s) - START )) -gt "$TIMEOUT" ]; then kill "$BS" 2>/dev/null; fail "timeout after ${TIMEOUT}s waiting for $UDID to boot"; fi
  sleep 2
done
wait "$BS" || fail "xcrun simctl bootstatus $UDID failed"
[ $WATCH -eq 1 ] && open -a Simulator --args -CurrentDeviceUDID "$UDID" >/dev/null 2>&1

OS_VERSION=$(xcrun simctl getenv "$UDID" SIMULATOR_RUNTIME_VERSION 2>/dev/null)
printf '{"udid":"%s","name":"%s","runtime":"%s","os_version":"%s","started":%s,"boot_seconds":%d}\n' \
  "$UDID" "$(printf '%s' "$SIM_NAME" | sed 's/"/\\"/g')" "$RT" "$OS_VERSION" "$STARTED" $(( $(date +%s) - START ))
