#!/usr/bin/env bash
# Boot (or reuse) an Android emulator and wait for a full boot. Prints one JSON object on stdout.
# Exit 0 on success, 1 on a real error (JSON {"error":...}), 2 on bad usage.
set -u

usage() {
  cat <<'EOF'
Usage: boot-android.sh [--avd NAME | --serial SERIAL] [--watch] [--timeout SEC]

  --avd NAME       AVD to use (default: first AVD from `emulator -list-avds`)
  --serial SERIAL  Use an already connected device/emulator (never started or stopped by us)
  --watch          Show the emulator window (default: headless, -no-window)
  --timeout SEC    Max seconds to wait for sys.boot_completed (default 300)

Reuses a running emulator of the same AVD (started=false). Otherwise starts one with
-no-snapshot-save -no-audio -no-boot-anim (started=true). Output:
  {"serial","avd","api","release","started","pid","headless","boot_seconds","log"}
api/release are read from the device (getprop), not the AVD name.
Stop an emulator you started with: adb -s <serial> emu kill
EOF
}

AVD=""; SERIAL=""; WATCH=0; TIMEOUT=300
bad() { printf '{"error":"%s"}\n' "$1"; exit 2; }
# A value flag needs a value that is not another flag; --timeout needs a positive integer as the [ -gt ] check
# below reads it (07 is 7; 1.5 or 1e3 are shell errors there, so they are rejected here).
val() { [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || bad "$1 needs a value"; }
num() { val "$@"; [ "$2" -gt 0 ] 2>/dev/null || bad "$1 needs a positive number"; }
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --avd) val "$@"; AVD="$2"; shift 2 ;;
    --serial) val "$@"; SERIAL="$2"; shift 2 ;;
    --watch) WATCH=1; shift ;;
    --timeout) num "$@"; TIMEOUT="$2"; shift 2 ;;
    *) echo "{\"error\":\"unknown argument: $1\"}"; exit 2 ;;
  esac
done

fail() { printf '{"error":"%s"}\n' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"; exit 1; }

SDK=""
for d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do [ -n "$d" ] && [ -d "$d" ] && { SDK="$d"; break; }; done
if [ -z "$SDK" ] && [ -z "${ANDROID_HOME:-}${ANDROID_SDK_ROOT:-}" ]; then
  if command -v adb >/dev/null 2>&1; then SDK=$(cd "$(dirname "$(command -v adb)")/.." && pwd)
  else for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do [ -d "$d" ] && { SDK="$d"; break; }; done; fi
fi
ADB="$SDK/platform-tools/adb"; EMU="$SDK/emulator/emulator"
[ -n "$SDK" ] && [ -x "$ADB" ] || fail "Android SDK not found (run doctor.sh)"

boot_done() { [ "$("$ADB" -s "$1" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; }
avd_of() { "$ADB" -s "$1" emu avd name 2>/dev/null | head -1 | tr -d '\r'; }
emulators() { "$ADB" devices 2>/dev/null | awk 'NR>1 && $1 ~ /^emulator-/ && $2=="device" {print $1}'; }

START=$(date +%s); STARTED=false; PID=null; LOG=""

if [ -n "$SERIAL" ]; then
  "$ADB" devices | awk 'NR>1 {print $1}' | grep -qx "$SERIAL" || fail "device $SERIAL is not connected"
  AVD=$(avd_of "$SERIAL")
else
  [ -x "$EMU" ] || fail "emulator binary not found in $SDK/emulator"
  [ -z "$AVD" ] && AVD=$("$EMU" -list-avds 2>/dev/null | grep -v '^INFO' | head -1)
  [ -z "$AVD" ] && fail "no AVD found; create one (see references/setup.md)"
  "$EMU" -list-avds 2>/dev/null | grep -qx "$AVD" || fail "AVD $AVD does not exist"
  for s in $(emulators); do [ "$(avd_of "$s")" = "$AVD" ] && { SERIAL="$s"; break; }; done
  if [ -z "$SERIAL" ]; then
    BEFORE=$(emulators)
    TMP="${TMPDIR:-/tmp}"; LOG="${TMP%/}/device-test-emulator-$AVD.log"
    FLAGS=(-avd "$AVD" -no-snapshot-save -no-audio -no-boot-anim)
    [ $WATCH -eq 0 ] && FLAGS+=(-no-window)
    nohup "$EMU" "${FLAGS[@]}" >"$LOG" 2>&1 &
    PID=$!; STARTED=true
    while [ -z "$SERIAL" ]; do
      kill -0 "$PID" 2>/dev/null || fail "emulator exited early; see $LOG"
      [ $(( $(date +%s) - START )) -gt "$TIMEOUT" ] && fail "timeout waiting for emulator to appear in adb; see $LOG"
      for s in $(emulators) $("$ADB" devices | awk 'NR>1 && $1 ~ /^emulator-/ {print $1}'); do
        echo "$BEFORE" | grep -qx "$s" || { SERIAL="$s"; break; }
      done
      sleep 2
    done
  fi
fi

until boot_done "$SERIAL"; do
  [ $(( $(date +%s) - START )) -gt "$TIMEOUT" ] && fail "timeout after ${TIMEOUT}s waiting for sys.boot_completed on $SERIAL"
  sleep 3
done
"$ADB" -s "$SERIAL" shell input keyevent 82 >/dev/null 2>&1 || true  # dismiss the lock screen

API=$("$ADB" -s "$SERIAL" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r')
RELEASE=$("$ADB" -s "$SERIAL" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')
printf '{"serial":"%s","avd":"%s","api":"%s","release":"%s","started":%s,"pid":%s,"headless":%s,"boot_seconds":%d,"log":%s}\n' \
  "$SERIAL" "$AVD" "$API" "$RELEASE" "$STARTED" "$PID" "$($STARTED || { echo null; exit; }; [ $WATCH -eq 0 ] && echo true || echo false)" \
  $(( $(date +%s) - START )) "$([ -n "$LOG" ] && printf '"%s"' "$LOG" || echo null)"
