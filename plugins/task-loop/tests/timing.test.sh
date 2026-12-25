#!/bin/sh
# Tests for scripts/timing.sh. Run from anywhere: sh tests/timing.test.sh
# AWK=mawk (or gawk, original-awk, "busybox awk") runs them with that awk.
set -u
here=$(cd "$(dirname "$0")" && pwd)
script="$here/../skills/task-loop/scripts/timing.sh"
fail=0
pass=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }

tmp=$(mktemp -d)
bin="$tmp/bin"
mkdir -p "$bin"
trap 'rm -rf "$tmp"' EXIT INT TERM
if [ -n "${AWK:-}" ]; then
  printf '#!/bin/sh\nexec %s "$@"\n' "$AWK" > "$bin/awk"
  chmod +x "$bin/awk"
  PATH="$bin:$PATH"
fi

run() { sh "$script" "$@" 2>"$tmp/err"; }
expect_eq() { # $1 = name, $2 = want, $3 = got
  if [ "$2" = "$3" ]; then ok; else bad "$1"; printf '  want: %s\n  got:  %s\n' "$2" "$3"; fi
}

# --- table: order of first start, repeated label summed, unfinished label left out
t="$tmp/run1"; mkdir -p "$t"
cat > "$t/timings.log" <<'EOF'
intake start 1000
intake end 1030
plan start 1030
plan end 1150
implement start 1150
implement end 1750
manual start 1750
manual end 1810
review-1 start 1810
review-1 end 2410
manual start 2410
manual end 2440
final start 2440
EOF
got=$(run table "$t")
want=$(printf '%s\n' \
  'intake       0m 30s' \
  'plan         2m 00s' \
  'implement   10m 00s' \
  'manual       1m 30s' \
  'review-1    10m 00s' \
  'total       24m 00s')
expect_eq "table sums repeated labels and skips unfinished ones" "$want" "$got"

# --- table: missing log fails, empty log is a zero total
run table "$tmp/nope" >/dev/null; rc=$?
expect_eq "table on a missing log exits 2" 2 "$rc"
grep -q 'cannot read' "$tmp/err" && ok || bad "table on a missing log says why"
e="$tmp/empty"; mkdir -p "$e"; : > "$e/timings.log"
expect_eq "table on an empty log" 'total        0m 00s' "$(run table "$e")"
run table >/dev/null; rc=$?
expect_eq "table without a folder exits 2" 2 "$rc"

# --- elapsed: manual left out, run counted, a phase cut off by a crash adds nothing
now=$(date +%s)
el="$tmp/el"; mkdir -p "$el"
{
  echo "implement start $((now - 900))"
  echo "implement end $((now - 600))"
  echo "manual start $((now - 600))"
  echo "manual end $((now - 300))"
  echo "run start $((now - 300))"
  echo "run end $((now - 240))"
  echo "review-1 start $((now - 39000))"
} > "$el/timings.log"
got=$(run elapsed "$el")
expect_eq "elapsed counts finished phases except manual" 360 "$got"
expect_eq "elapsed on an empty log" 0 "$(run elapsed "$e")"
run elapsed "$tmp/nope" >/dev/null; rc=$?
expect_eq "elapsed on a missing log exits 2" 2 "$rc"

# --- stats: two finished standard runs, one quick, one aborted
mk() { # $1 = id, $2 = depth, $3 = phase, $4 = rounds, $5 = total minutes, $6 = implement, $7 = review, $8 = manual
  d="$tmp/repo/.task-loop/$1"; mkdir -p "$d"
  printf 'id: %s\ndepth: %s (recommended: %s)\nphase: %s\nrounds: %s\n' "$1" "$2" "$2" "$3" "$4" > "$d/state.md"
  s=0
  {
    echo "implement start $s"; s=$((s + $6 * 60)); echo "implement end $s"
    echo "review-1 start $s"; s=$((s + $7 * 60)); echo "review-1 end $s"
    echo "manual start $s"; s=$((s + $8 * 60)); echo "manual end $s"
    echo "run start $s"; s=$((s + 60)); echo "run end $s"
    rest=$(($5 - $6 - $7 - $8 - 1))
    echo "final start $s"; s=$((s + rest * 60)); echo "final end $s"
  } > "$d/timings.log"
}
mk a standard done '1:dual-review/standard VERIFIED(3) 2:dual-review/quick CLEAN' 20 6 10 2
mk b standard done '1:dual-review/standard FIXED(2) 2:dual-review/quick VERIFIED(1)' 30 8 16 4
mk c quick done '1:dual-review/quick CLEAN' 8 3 4 0
mk d deep aborted '1:dual-review/deep FIXED(1)' 50 10 30 5
mkdir -p "$tmp/repo/.claude/worktrees/task-loop-e/.task-loop"
cp -R "$tmp/repo/.task-loop/c" "$tmp/repo/.claude/worktrees/task-loop-e/.task-loop/e"
out=$(cd "$tmp/repo" && sh "$script" stats 2>&1)
printf '%s\n' "$out" | grep -q '^task-loop stats: 5 runs in ' && ok || bad "stats counts runs in .task-loop and worktrees: $out"
printf '%s\n' "$out" | grep -Eq '^standard +2 +25\.0 +7\.0 +1\.0 +13\.0 +3\.0$' && ok || bad "stats: standard medians"
printf '%s\n' "$out" | grep -Eq '^quick +2 +8\.0 +3\.0 +1\.0 +4\.0 +0\.0$' && ok || bad "stats: quick medians"
printf '%s\n' "$out" | grep -Eq '^deep ' && bad "stats: an aborted run has no time row" || ok
printf '%s\n' "$out" | grep -Eq '^1 +dual-review/standard +2 +0 +1 +1 +0 +5$' && ok || bad "stats: round 1 standard row"
printf '%s\n' "$out" | grep -Eq '^2 +dual-review/quick +2 +1 +1 +0 +0 +1$' && ok || bad "stats: round 2 quick row"
printf '%s\n' "$out" | grep -Eq '^1 +dual-review/deep +1 +0 +0 +1 +0 +1$' && ok || bad "stats: rounds of an aborted run still count"
empty_out=$(cd "$tmp" && sh "$script" stats 2>&1)
printf '%s\n' "$empty_out" | grep -q 'no runs found' && ok || bad "stats with no runs: $empty_out"

run bogus >/dev/null; rc=$?
expect_eq "unknown command exits 2" 2 "$rc"

if [ "$fail" -ne 0 ]; then
  echo "$fail failed, $pass passed"
  printf '%s\n' "${out:-}"
  exit 1
fi
echo "timing: OK ($pass checks${AWK:+, $AWK})"
