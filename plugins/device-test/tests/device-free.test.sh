#!/usr/bin/env bash
# Device-free checks of the three fixes in device-test 1.4.1: the flow list of a pipeline, one prebuild step before the
# pipelines, and the wording of the flaky class. maestro, adb, npx and npm are stubs; it needs bash, node and git.
# Usage: device-free.test.sh [WORKDIR]   Exit 0 only when every check passes.
set -u
SKILL=$(cd "$(dirname "$0")/../skills/device-test" && pwd -P); S="$SKILL/scripts"
W=${1:-$(mktemp -d "${TMPDIR:-/tmp}/device-free.XXXXXX")}; mkdir -p "$W"; W=$(cd "$W" && pwd -P)
P=0; F=0
is() { if [ "$2" = "$3" ]; then P=$((P+1)); echo "PASS $1"; else F=$((F+1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
has() { case "$2" in *"$3"*) is "$1" yes yes ;; *) is "$1" "$2" "...$3..." ;; esac; }
j() { node -e 'let o;try{o=JSON.parse(process.argv[1])}catch{console.log("BAD JSON");process.exit()}let v;try{v=eval("o"+process.argv[2])}catch(e){v="ERR "+e.message}console.log(v===undefined?"":typeof v==="string"?v:JSON.stringify(v))' "$1" "$2"; }
G() { git -c user.name=t -c user.email=t@example.test "$@"; }
B="$W/bin"; mkdir -p "$B" "$W/sdk/platform-tools"; export PATH="$B:$PATH" ANDROID_HOME="$W/sdk" LOGF="$W/calls"
printf '#!/bin/sh\nexit 0\n' > "$B/maestro"; printf '#!/bin/sh\necho device\n' > "$W/sdk/platform-tools/adb"
chmod +x "$B/maestro" "$W/sdk/platform-tools/adb"

# ===== 1. run-platform.sh --flows-from: a missing folder is an error at once, not a wait for /run.txt =====
# --timeout 6 also limits the wait for the list, so this ends on a script that has the bug.
pipe() { "$S/run-platform.sh" --platform android --device e --run "$1" --flows-from "$1/flows/run.txt" --timeout 6; }
mkdir -p "$W/r1"; t0=$(date +%s); out=$(pipe "$W/r1" 2>/dev/null); rc=$?; dt=$(( $(date +%s) - t0 ))
is "no flows folder: exit 1" "$rc" 1
has "no flows folder: the error names the option" "$out" '"error":"no directory for --flows-from'
is "no flows folder: fails within 3 s" "$([ $dt -le 3 ] && echo yes || echo "${dt}s")" yes
mkdir -p "$W/r2/flows"; out=$(pipe "$W/r2" 2>/dev/null); rc=$?
is "folder there, list not yet: waits for the right file" "$rc $(grep -o "no flow list after 6s: [^\"]*" "$W/r2/logs/android/summary.json")" "0 no flow list after 6s: $W/r2/flows/run.txt"
mk=$(grep -n 'mkdir -p <run>/flows' "$SKILL/steps/4-build.md" | head -1 | cut -d: -f1); np=$(grep -n '^nohup .*run-platform.sh' "$SKILL/steps/4-build.md" | head -1 | cut -d: -f1)
is "step 4 creates the folder before the first pipeline" "$([ -n "$mk" ] && [ "$mk" -lt "$np" ] && echo yes)" yes

# ===== 2. checkout.mjs: with two platforms every prebuild is over before a pipeline can start =====
# The stub behaves like the Expo CLI: a prebuild of one platform also goes through the files of the other one.
cat > "$B/npx" <<'X'
#!/bin/bash
log() { echo "$*" >> "$LOGF"; }
case "$*" in
  *prebuild*)
    p="$*"; p=${p##*--platform }; p=${p%% *}
    log "start $p v=${APP_V:-none} secret=${TEST_PW:-none}"
    mkdir "$LOGF.busy" 2>/dev/null || log "OVERLAP prebuild $p"
    [ ! -e "$LOGF.building" ] || log "OVERLAP $p with a build"
    sleep 1
    if [ "$p" = "${PREBUILD_FAIL:-}" ]; then echo "boom in $p"; rmdir "$LOGF.busy"; exit 7; fi
    # The real one edits package.json too.
    echo '{"name":"a","dependencies":{"added-by-prebuild":"1"}}' > package.json
    rm -rf "$p"; mkdir -p "$p"; echo gen > "$p/gen"; rmdir "$LOGF.busy" 2>/dev/null; log "end $p" ;;
  *run:*) : > "$LOGF.building"; log "build $*"; sleep 1; rm -f "$LOGF.building" ;;
esac
X
printf '#!/bin/sh\nmkdir -p node_modules\n' > "$B/npm"; chmod +x "$B/npx" "$B/npm"
R="$W/repo"; mkdir -p "$R/assets" "$R/modules/m/ios"; cd "$R" || exit 1; G init -q -b main
echo '{"name":"a","dependencies":{}}' > package.json; echo lock > package-lock.json; echo i > assets/icon.png
echo '{"expo":{"icon":"./assets/icon.png"}}' > app.json; echo pod > modules/m/ios/m.podspec; printf 'node_modules\n/android\n/ios\n' > .gitignore
G add -A; G commit -qm c1; C1=$(git rev-parse HEAD)
cat > "$W/c.json" <<'X'
{"appRoot":".","projectType":"expo-prebuild","packageManager":"npm","auth":{"secrets":["TEST_PW"]},
 "android":{"appId":"a","build":"APP_V=droid npx expo run:android","releaseBuild":"npx expo run:android --variant release"},
 "ios":{"appId":"a","build":"APP_V=apple npx expo run:ios"}}
X
CO() { local sha=$1; shift; TEST_PW=hunter2 node "$S/checkout.mjs" "$sha" --repo "$R" --worktree "$W/wt" --state "$W/state" --config "$W/c.json" --log "$W/logs/install.log" "$@"; }
calls() { tr '\n' , < "$LOGF"; }
# The two build commands at the same time, as the two pipelines run them.
both() { local o=$1 a i; (cd "$W/wt" && bash -c "$(j "$o" .build.android)") > "$W/a.out" 2>&1 & a=$!; (cd "$W/wt" && bash -c "$(j "$o" .build.ios)") > "$W/i.out" 2>&1 & i=$!; wait $a; ra=$?; wait $i; ri=$?; }

: > "$LOGF"; o=$(CO "$C1" --platforms android,ios); both "$o"
is "both need a prebuild: no overlap" "$(grep -c OVERLAP "$LOGF")" 0
is "both need a prebuild: each platform once" "$(grep -c '^start android' "$LOGF")$(grep -c '^start ios' "$LOGF")" 11
is "every prebuild ends before the first build" "$(awk '/^end/{e=NR} /^build/&&!b{b=NR} END{print (e && b && e<b) ? "yes" : "no"}' "$LOGF")" yes
is "each prebuild gets the env of its own build command" "$(grep -o 'start.* v=[a-z]*' "$LOGF" | sort | tr '\n' ,)" "start android v=droid,start ios v=apple,"
is "reasons are still reported" "$(j "$o" '.prebuild.android.length')$(j "$o" '.prebuild.ios.length')" 11
is "the build commands are the config's own" "$(j "$o" .build.android)|$(j "$o" .build.ios)|$(j "$o" .release_build.android)" "APP_V=droid npx expo run:android|APP_V=apple npx expo run:ios|npx expo run:android --variant release"
: > "$LOGF"; o=$(CO "$C1" --platforms android,ios); is "same commit: no prebuild" "$(calls)$(j "$o" .prebuild)" '{"android":[],"ios":[]}'
echo pod2 > modules/m/ios/m.podspec; G commit -qam pod; C2=$(git rev-parse HEAD)
: > "$LOGF"; o=$(CO "$C2" --platforms android,ios); both "$o"; is "only iOS needs one: it is over before the Android build" "$(grep -c OVERLAP "$LOGF") $(grep -c '^start' "$LOGF") $(head -2 "$LOGF" | cut -d' ' -f1,2 | tr '\n' ,)" "0 1 start ios,end ios,"

echo i2 > assets/icon.png; G commit -qam icon; C3=$(git rev-parse HEAD)
: > "$LOGF"; o=$(PREBUILD_FAIL=ios CO "$C3" --platforms android,ios); rc=$?; both "$o"
is "iOS prebuild fails: checkout still succeeds" "$rc$(j "$o" .error)" 0
is "iOS prebuild fails: Android builds" "$ra $(grep -c 'build expo run:android' "$LOGF")" "0 1"
is "iOS prebuild fails: the iOS pipeline fails, shows why, and does not prebuild again" "$([ $ri -ne 0 ] && echo failed) $(grep -c 'boom in ios' "$W/i.out") $(grep -c '^start ios' "$LOGF")$(grep -c 'run:ios' "$LOGF")" "failed 1 10"
: > "$LOGF"; o=$(CO "$C3" --platforms android,ios); is "next time only the failed one runs again" "$(cut -d' ' -f1,2 "$LOGF" | tr '\n' ,)" "start ios,end ios,"
echo i3 > assets/icon.png; G commit -qam icon3; C4=$(git rev-parse HEAD)
: > "$LOGF"; o=$(CO "$C4" --platforms android,ios --untrusted); is "untrusted: no secret reaches a prebuild" "$(grep -c '^start' "$LOGF") $(grep -c hunter2 "$LOGF")" "2 0"
echo i4 > assets/icon.png; G commit -qam icon4; C5=$(git rev-parse HEAD)
: > "$LOGF"; o=$(CO "$C5" --platforms android); is "one platform: the prebuild stays in front of its build" "$(calls)$(j "$o" .build.android | grep -c 'expo prebuild --clean --platform android')" 1
is "documented in step 4 and project-types.md" "$(grep -l 'before the pipelines start' "$SKILL/steps/4-build.md" "$SKILL/references/project-types.md" | wc -l | tr -d ' ')" 2

# ===== 3. steps/7-judge.md: the recorded attempts decide the class =====
c=$(sed -n '/^## Classes/,/^## Findings/p' "$SKILL/steps/7-judge.md" | tr '\n' ' ')
has "attempts decide, not the code" "$c" "The recorded attempts decide the class, not your reading of the code"
is "no exception for a known trigger" "$(echo "$c" | grep -c 'unless you know what triggers it')" 0
f=$(echo "$c" | sed 's/.*- `flaky`:/- `flaky`:/; s/- \*\*Depends on state.*//'); d=$(echo "$c" | sed 's/.*- \*\*Depends on state/- **Depends on state/; s/- `test_bug`:.*//')
has "flaky: an observation goes with it" "$f" 'observations[]'
has "depends on state: only when reproduced" "$d" "only when you reproduced the trigger"
has "depends on state: a flow of its own that failed twice" "$d" "failed twice"
has "depends on state: otherwise flaky" "$d" 'stays `flaky`'

echo "$P passed, $F failed (work dir: $W)"; [ $F -eq 0 ]
