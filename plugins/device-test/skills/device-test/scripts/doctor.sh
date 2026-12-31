#!/usr/bin/env bash
# Preflight for device-test on macOS and Linux. Prints one JSON object on stdout.
# Exit 0 even when tools are missing (that is a finding, not an error). Exit 2 on bad usage.
set -u

usage() {
  cat <<'EOF'
Usage: doctor.sh [--cache FILE] [--repo DIR [--rev REV] [--app-root DIR]] [--help]

Checks the local mobile toolchain and prints JSON:
  os, android{status,sdk,adb,emulator,avds,devices,missing,hints},
  ios{status,xcode,simulators[{name,udid,runtime,state}],host_keyboard,missing,hints},
  maestro, java, node, gh{installed,authenticated},
  host{cpus,memory_gb,parallel{ok,reason,min_cpus,min_memory_gb}}, cache{hit,key,file} (with --cache)

status is "ready" or "unavailable". Android SDK lookup order: ANDROID_HOME, ANDROID_SDK_ROOT
(if either is set, only that one is used), then adb on PATH, then the default SDK location.

--cache FILE  reuse the toolchain results saved in FILE when the key matches; otherwise probe and save.
              Key = versions of Maestro, emulator, Xcode, Java, Node + the git blob ids of the lockfiles
              (package-lock.json, yarn.lock, pnpm-lock.yaml, bun.lock(b), Podfile.lock, package.json,
              gradle lockfiles) at REV in DIR (default HEAD). Devices, simulator states, the Mac keyboard
              layout and the DerivedData volume are always checked live. The trust gate is never cached.
--repo also checks Xcode against the minimum for the Expo SDK in <--app-root, default .>/package.json at REV; a too old
              Xcode makes iOS unavailable (missing: "xcode>=<version>").
host.parallel: ok when the machine has at least DEVICE_TEST_PARALLEL_MIN_CPUS cores (default 8) and
DEVICE_TEST_PARALLEL_MIN_MEMORY_GB GB of RAM (default 16) and both platforms are ready.
EOF
}

CACHE=""; REPO=""; REV="HEAD"; APP_ROOT="."
bad() { printf '{"error":"%s"}\n' "$1"; exit 2; }
# A value flag needs a value that is not another flag (`--cache --repo X` must not write a cache file named --repo).
val() { [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || bad "$1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --cache) val "$@"; CACHE="$2"; shift 2 ;;
    --repo) val "$@"; REPO="$2"; shift 2 ;;
    --rev) val "$@"; REV="$2"; shift 2 ;;
    --app-root) val "$@"; APP_ROOT="$2"; shift 2 ;;
    *) echo "{\"error\":\"unknown argument: $1\"}"; exit 2 ;;
  esac
done

esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
str() { if [ -n "$1" ]; then printf '"%s"' "$(esc "$1")"; else printf 'null'; fi; }
arr() { # newline-separated values -> JSON array of strings
  local first=1 out="[" line
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    [ $first -eq 1 ] && first=0 || out+=","
    out+="\"$(esc "$line")\""
  done <<< "${1:-}"
  printf '%s]' "$out"
}

case "$(uname -s)" in
  Darwin) OS=macos ;;
  Linux) OS=linux ;;
  *) OS=unknown ;;
esac

# --- Cheap version probes (they form the cache key) ---
JAVA_BIN=java
[ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/java" ] && JAVA_BIN="$JAVA_HOME/bin/java"
JAVA_VER=""
command -v "$JAVA_BIN" >/dev/null 2>&1 && JAVA_VER=$("$JAVA_BIN" -version 2>&1 | sed -n 's/.*version "\([^"]*\)".*/\1/p' | head -1)
JAVA_MAJOR=${JAVA_VER%%.*}
NODE_VER=""
command -v node >/dev/null 2>&1 && NODE_VER=$(node --version 2>/dev/null | sed 's/^v//')
MAESTRO_VER=""
if command -v maestro >/dev/null 2>&1; then
  # `maestro --version` starts a JVM (~2 s); the install's lib/maestro-cli-<version>.jar names the same version.
  M=$(command -v maestro); MDIR=$(cd "$(dirname "$M")/.." 2>/dev/null && pwd)
  MAESTRO_VER=$(ls "$MDIR"/lib/maestro-cli-*.jar 2>/dev/null | sed -n 's/.*maestro-cli-\([0-9][0-9.]*\)\.jar$/\1/p' | head -1)
  [ -n "$MAESTRO_VER" ] || MAESTRO_VER=$(maestro --version 2>/dev/null | grep -Eo '^[0-9]+\.[0-9]+\.[0-9]+' | tail -1)
fi
SDK=""; SDK_BAD=""
if [ -n "${ANDROID_HOME:-}" ] || [ -n "${ANDROID_SDK_ROOT:-}" ]; then
  for d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
    [ -n "$d" ] && [ -d "$d" ] && { SDK="$d"; break; }
  done
  [ -z "$SDK" ] && SDK_BAD="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
elif command -v adb >/dev/null 2>&1; then
  SDK=$(cd "$(dirname "$(command -v adb)")/.." && pwd)
else
  for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    [ -d "$d" ] && { SDK="$d"; break; }
  done
fi
ADB=""; EMU=""
[ -n "$SDK" ] && [ -x "$SDK/platform-tools/adb" ] && ADB="$SDK/platform-tools/adb"
[ -n "$SDK" ] && [ -x "$SDK/emulator/emulator" ] && EMU="$SDK/emulator/emulator"
EMU_VER=""; [ -n "$EMU" ] && EMU_VER=$("$EMU" -version 2>/dev/null | sed -n 's/.*emulator version \([0-9.]*\).*/\1/p' | head -1)
XCODE_VER=""; [ "$OS" = macos ] && XCODE_VER=$(xcodebuild -version 2>/dev/null | sed -n 's/^Xcode \(.*\)/\1/p')

# --- Cache: key from the versions above and the lockfiles at REV ---
CACHE_HIT=false; KEY=""; ADB_VER=""; AVDS=""; GH_INSTALLED=false; GH_AUTH=false
if [ -n "$CACHE" ]; then
  LOCKS=""
  # An unreadable REV (head not fetched yet) must never produce a hit for another commit's lockfiles.
  [ -n "$REPO" ] && { git -C "$REPO" rev-parse -q --verify "$REV^{commit}" >/dev/null 2>&1 || LOCKS="lockfiles=unreadable:$REV"; }
  [ -n "$REPO" ] && [ -z "$LOCKS" ] && LOCKS=$(git -C "$REPO" ls-tree -r "$REV" 2>/dev/null | awk '{ p=$4; for (i=5; i<=NF; i++) p=p " " $i }
    p ~ /(^|\/)(package-lock\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?|Podfile\.lock|package\.json|gradle\.lockfile|buildscript-gradle\.lockfile)$/ && p !~ /node_modules\// { print p "=" $3 }')
  KEY=$(printf 'maestro=%s\nemulator=%s\nxcode=%s\njava=%s\nnode=%s\nsdk=%s\n%s\n' "$MAESTRO_VER" "$EMU_VER" "$XCODE_VER" "$JAVA_VER" "$NODE_VER" "$SDK" "$LOCKS" | git hash-object --stdin 2>/dev/null || true)
  if [ -n "$KEY" ] && [ -f "$CACHE" ] && [ "$(sed -n 's/^key	//p' "$CACHE" | head -1)" = "$KEY" ]; then
    CACHE_HIT=true
    # Whitelisted fields only (never `source` a cache file).
    while IFS=$'\t' read -r k v; do
      case "$k" in
        ADB_VER) ADB_VER=$v ;; AVDS) AVDS=$(printf '%s' "$v" | tr ',' '\n') ;;
        GH_INSTALLED) GH_INSTALLED=$v ;; GH_AUTH) GH_AUTH=$v ;;
      esac
    done < "$CACHE"
  fi
fi

# --- Slower toolchain probes (skipped on a cache hit) ---
if [ "$CACHE_HIT" != true ]; then
  [ -n "$ADB" ] && ADB_VER=$("$ADB" version 2>/dev/null | sed -n 's/^Version \([0-9.]*\).*/\1/p' | head -1)
  [ -n "$EMU" ] && AVDS=$("$EMU" -list-avds 2>/dev/null | grep -v '^INFO')
  if command -v gh >/dev/null 2>&1; then
    GH_INSTALLED=true
    gh auth status >/dev/null 2>&1 && GH_AUTH=true
  fi
  if [ -n "$CACHE" ] && [ -n "$KEY" ]; then
    mkdir -p "$(dirname "$CACHE")" 2>/dev/null
    # An unwritable cache path only costs the cache; stdout stays one JSON object and stderr stays empty.
    { printf 'key\t%s\nsaved_at\t%s\nADB_VER\t%s\nAVDS\t%s\nGH_INSTALLED\t%s\nGH_AUTH\t%s\n' "$KEY" \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ADB_VER" "$(printf '%s' "$AVDS" | paste -sd, -)" "$GH_INSTALLED" "$GH_AUTH" > "$CACHE"; } 2>/dev/null
  fi
fi

common_missing=""; common_hints=""
if [ -z "$MAESTRO_VER" ]; then
  common_missing+=$'maestro\n'
  common_hints+=$'Install Maestro: curl -fsSL "https://get.maestro.mobile.dev" | bash (see references/setup.md)\n'
fi
if [ -z "$JAVA_VER" ] || [ "${JAVA_MAJOR:-0}" -lt 17 ] 2>/dev/null; then
  common_missing+=$'java17\n'
  common_hints+=$'Install a JDK 17+ and set JAVA_HOME (see references/setup.md)\n'
fi

# --- Android (devices are always live) ---
a_missing="$common_missing"; a_hints="$common_hints"; DEVICES=""
[ -n "$SDK_BAD" ] && a_hints+="ANDROID_HOME/ANDROID_SDK_ROOT is set to a missing directory ($SDK_BAD)"$'\n'
if [ -n "$ADB" ]; then
  DEVICES=$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')
else
  a_missing+=$'android-sdk\n'
  a_hints+=$'Install the Android SDK (Android Studio or cmdline-tools) and set ANDROID_HOME (see references/setup.md)\n'
fi
if [ -z "$EMU" ] && [ -n "$ADB" ]; then
  a_missing+=$'android-emulator\n'
  a_hints+=$'Install the emulator package: sdkmanager "emulator"\n'
fi
if [ -n "$EMU" ] && [ -z "$AVDS" ] && [ -z "$DEVICES" ]; then
  a_missing+=$'avd\n'
  a_hints+=$'Create an AVD: avdmanager create avd -n Pixel_API_35 -k "system-images;android-35;google_apis;arm64-v8a" (x86_64 on Intel)\n'
fi
A_STATUS=ready; [ -n "$a_missing" ] && A_STATUS=unavailable

# --- iOS (simulator states, keyboard layout and DerivedData are always live) ---
i_missing="$common_missing"; i_hints="$common_hints"; SIMS="[]"; HOST_KB=""
if [ "$OS" != macos ]; then
  i_missing="macos"$'\n'; i_hints="iOS simulators need macOS with Xcode; iOS is unavailable on $OS"$'\n'
elif [ -z "$XCODE_VER" ]; then
  i_missing+=$'xcode\n'
  i_hints+=$'Install Xcode, then: sudo xcode-select -s /Applications/Xcode.app && xcodebuild -runFirstLaunch (the user runs these)\n'
else
  # "-- iOS 18.3 --" headers, then "    iPhone 16 (UDID) (Shutdown)"
  SIMS=$(xcrun simctl list devices available 2>/dev/null | awk '
    /^-- iOS / { rt=$0; gsub(/^-- | --$/, "", rt); next }
    /^-- / { rt=""; next }
    rt != "" && /iPhone/ {
      line=$0; sub(/^ +/, "", line)
      if (match(line, /\([0-9A-F-]{36}\)/)) {
        name=substr(line, 1, RSTART-2); udid=substr(line, RSTART+1, 36)
        state=substr(line, RSTART+RLENGTH); gsub(/^ *\(|\) *$/, "", state)
        gsub(/"/, "\\\"", name)
        printf "%s{\"name\":\"%s\",\"udid\":\"%s\",\"runtime\":\"%s\",\"state\":\"%s\"}", sep, name, udid, rt, state
        sep=","
      }
    }' )
  SIMS="[$SIMS]"
  # Each Expo SDK needs a minimum Xcode (references/project-types.md); an older one fails inside expo-modules-* pods.
  if [ -n "$REPO" ]; then
    case "$APP_ROOT" in .|./|"") PKG=package.json ;; *) PKG="${APP_ROOT#./}"; PKG="${PKG%/}/package.json" ;; esac
    EXPO_SDK=$(git -C "$REPO" show "$REV:$PKG" 2>/dev/null | sed -n 's/^.*"expo"[[:space:]]*:[[:space:]]*"[^0-9"]*\([0-9][0-9]*\)[^"]*".*$/\1/p' | head -1)
    case "$EXPO_SDK" in 54) XC_MIN=16.1 ;; 55) XC_MIN=26.2 ;; 56|57|58) XC_MIN=26.4 ;; *) XC_MIN="" ;; esac
    if [ -n "$XC_MIN" ] && ! printf '%s %s\n' "$XCODE_VER" "$XC_MIN" | awk '{ split($1,a,"."); split($2,b,"."); for (i=1;i<=3;i++) { if (a[i]+0 > b[i]+0) exit 0; if (a[i]+0 < b[i]+0) exit 1 } exit 0 }'; then
      i_missing+="xcode>=$XC_MIN"$'\n'
      i_hints+="Expo SDK $EXPO_SDK needs Xcode $XC_MIN or newer; $XCODE_VER is installed"$'\n'
    fi
  fi
  # A custom DerivedData location on a missing volume makes every xcodebuild fail (exit 65).
  DD=$(defaults read com.apple.dt.Xcode IDECustomDerivedDataLocation 2>/dev/null)
  if [ -n "$DD" ] && [ ! -d "$DD" ] && [ ! -w "$(dirname "$DD")" ]; then
    i_missing+=$'xcode-derived-data\n'
    i_hints+="Xcode DerivedData is set to $DD, which does not exist (unmounted volume?). Mount it, or set Xcode > Settings > Locations > Derived Data to Default"$'\n'
  fi
  # The simulator types through the Mac's keyboard layout (hardware keyboard connected by default):
  # a non-Latin layout makes Maestro's inputText drop or change Latin characters.
  HOST_KB=$(defaults read ~/Library/Preferences/com.apple.HIToolbox AppleSelectedInputSources 2>/dev/null \
    | sed -n 's/.*"KeyboardLayout Name" = "\{0,1\}\([^";]*\)"\{0,1\};/\1/p' | head -1)
  case "$HOST_KB" in
    ""|ABC*|U.S.*|US*|British*|Australian*|Canadian*|Irish*|Colemak*|Dvorak*) ;;
    *) i_hints+="Mac keyboard layout is '$HOST_KB': text typed into the iOS simulator may lose Latin characters. Switch the Mac input source to ABC/U.S. during the run (references/failure-patterns.md)"$'\n' ;;
  esac
  if [ "$SIMS" = "[]" ]; then
    i_missing+=$'ios-simulator\n'
    i_hints+=$'Install an iOS simulator runtime: xcodebuild -downloadPlatform iOS\n'
  fi
fi
I_STATUS=ready; [ -n "$i_missing" ] && I_STATUS=unavailable

# --- Host capacity: can it run an emulator, a simulator and both builds at once? (references/performance.md) ---
CPUS=""; MEM_GB=""
if [ "$OS" = macos ]; then
  CPUS=$(sysctl -n hw.ncpu 2>/dev/null); m=$(sysctl -n hw.memsize 2>/dev/null); [ -n "$m" ] && MEM_GB=$(( (m + 536870912) / 1073741824 ))
elif [ "$OS" = linux ]; then
  CPUS=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null)
  m=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null); [ -n "$m" ] && MEM_GB=$(( (m + 524288) / 1048576 ))
fi
MIN_CPUS=${DEVICE_TEST_PARALLEL_MIN_CPUS:-8}; MIN_MEM=${DEVICE_TEST_PARALLEL_MIN_MEMORY_GB:-16}
PAR_OK=false; PAR_REASON=""
if [ "$A_STATUS" != ready ] || [ "$I_STATUS" != ready ]; then PAR_REASON="only one platform is ready"
elif [ -z "$CPUS" ] || [ -z "$MEM_GB" ]; then PAR_REASON="could not read CPU count or memory size"
elif [ "$CPUS" -lt "$MIN_CPUS" ]; then PAR_REASON="$CPUS CPU cores < $MIN_CPUS needed to host both devices and builds"
elif [ "$MEM_GB" -lt "$MIN_MEM" ]; then PAR_REASON="$MEM_GB GB RAM < $MIN_MEM GB needed to host both devices and builds"
else PAR_OK=true; PAR_REASON="$CPUS CPU cores >= $MIN_CPUS and $MEM_GB GB RAM >= $MIN_MEM GB"; fi

printf '{"os":"%s",' "$OS"
printf '"android":{"status":"%s","sdk":%s,"adb":%s,"emulator":%s,"avds":%s,"devices":%s,"missing":%s,"hints":%s},' \
  "$A_STATUS" "$(str "$SDK")" "$(str "$ADB_VER")" "$([ -n "$EMU" ] && echo true || echo false)" \
  "$(arr "$AVDS")" "$(arr "$DEVICES")" "$(arr "$a_missing")" "$(arr "$a_hints")"
printf '"ios":{"status":"%s","xcode":%s,"simulators":%s,"host_keyboard":%s,"missing":%s,"hints":%s},' \
  "$I_STATUS" "$(str "$XCODE_VER")" "$SIMS" "$(str "$HOST_KB")" "$(arr "$i_missing")" "$(arr "$i_hints")"
printf '"maestro":%s,"java":%s,"node":%s,"gh":{"installed":%s,"authenticated":%s},' \
  "$(str "$MAESTRO_VER")" "$(str "$JAVA_VER")" "$(str "$NODE_VER")" "$GH_INSTALLED" "$GH_AUTH"
printf '"host":{"cpus":%s,"memory_gb":%s,"parallel":{"ok":%s,"reason":%s,"min_cpus":%s,"min_memory_gb":%s}}' \
  "${CPUS:-null}" "${MEM_GB:-null}" "$PAR_OK" "$(str "$PAR_REASON")" "$MIN_CPUS" "$MIN_MEM"
if [ -n "$CACHE" ]; then
  printf ',"cache":{"hit":%s,"key":%s,"file":%s}' "$CACHE_HIT" "$(str "$KEY")" "$(str "$CACHE")"
fi
printf '}\n'
