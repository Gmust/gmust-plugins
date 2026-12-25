#!/bin/sh
# task-loop timings: reads .task-loop/<id>/timings.log (and state.md for stats).
#
#   timing.sh table   <task dir>   time per phase and round, then the total
#   timing.sh elapsed <task dir>   seconds this run has used so far, not counting
#                                  "manual" (waiting for the user); only finished
#                                  phases count, so a crash adds no downtime
#   timing.sh stats   [dir ...]    medians and round outcomes over finished runs;
#                                  default dirs: .task-loop and
#                                  .claude/worktrees/*/.task-loop
#
# timings.log has one line per event: "<label> start|end <unix seconds>".
# A label can occur more than once (run and manual can come again after a review round);
# its pairs are summed. table and elapsed exit 2 when the log can't be read.
# Read-only. POSIX sh + awk; LF line endings (see .gitattributes).
# Kept out of SKILL.md: Claude Code replaces $1, $2, ... there with the skill's
# arguments, code blocks included.

usage() {
  echo "usage: timing.sh table|elapsed <task dir> | timing.sh stats [dir ...]" >&2
  exit 2
}

need_log() {
  [ -n "${1:-}" ] || usage
  if [ ! -r "$1/timings.log" ]; then
    echo "cannot read $1/timings.log" >&2
    exit 2
  fi
}

case "${1:-}" in
  table)
    need_log "${2:-}"
    awk '
      $2 == "start" { if (!($1 in seen)) { seen[$1] = 1; order[++n] = $1 } open[$1] = $3 }
      $2 == "end" && ($1 in open) { d[$1] += $3 - open[$1]; delete open[$1]; done[$1] = 1 }
      END {
        for (i = 1; i <= n; i++) {
          k = order[i]
          if (k in done) { t += d[k]; printf "%-10s %3dm %02ds\n", k, int(d[k] / 60), d[k] % 60 }
        }
        printf "%-10s %3dm %02ds\n", "total", int(t / 60), t % 60
      }' "$2/timings.log"
    ;;
  elapsed)
    need_log "${2:-}"
    awk '
      $1 == "manual" { next }
      $2 == "start" { open[$1] = $3 }
      $2 == "end" && ($1 in open) { t += $3 - open[$1]; delete open[$1] }
      END { print t + 0 }' "$2/timings.log"
    ;;
  stats)
    shift
    if [ "$#" -eq 0 ]; then
      set -- .task-loop
      for w in .claude/worktrees/*/.task-loop; do [ -d "$w" ] && set -- "$@" "$w"; done
    fi
    tmp=$(mktemp) || exit 2
    trap 'rm -f "$tmp"' EXIT INT TERM
    runs=0
    for root in "$@"; do
      for dir in "$root"/*/; do
        dir=${dir%/}
        [ -f "$dir/state.md" ] || continue
        runs=$((runs + 1))
        # One record per run: "run <depth> <phase>", then "round ..." and "time ..." lines.
        awk '
          /^depth:/ { depth = $2 }
          /^phase:/ { phase = $2 }
          /^rounds:/ {
            for (i = 2; i <= NF; i++) {
              if ($i ~ /^[0-9]+:/) { split($i, a, ":"); r = a[1]; kind = a[2]; continue }
              st = $i; fixes = 0
              if (st ~ /\(/) { fixes = st; sub(/^[^(]*\(/, "", fixes); sub(/\).*/, "", fixes); sub(/\(.*/, "", st) }
              if (kind != "") rounds[++m] = r " " kind " " st " " fixes
              kind = ""
            }
          }
          END {
            if (depth == "") depth = "unknown"
            if (phase == "") phase = "unknown"
            print "run", depth, phase
            for (i = 1; i <= m; i++) print "round", depth, phase, rounds[i]
          }' "$dir/state.md" >> "$tmp"
        if [ -r "$dir/timings.log" ]; then
          awk '
            $2 == "start" { open[$1] = $3 }
            $2 == "end" && ($1 in open) {
              d = $3 - open[$1]; delete open[$1]; total += d
              if ($1 == "implement") impl += d
              else if ($1 ~ /^review-/) rev += d
              else if ($1 == "run") ran += d
              else if ($1 == "manual") man += d
            }
            END { print "time", total + 0, impl + 0, ran + 0, rev + 0, man + 0 }' "$dir/timings.log" >> "$tmp"
        else
          echo "time -" >> "$tmp"
        fi
      done
    done
    if [ "$runs" -eq 0 ]; then
      echo "task-loop stats: no runs found in $*"
      exit 0
    fi
    awk -v where="$*" '
      function median(list,    n, v, i, j, x) {
        n = split(list, v, " ")
        if (n == 0) return "-"
        for (i = 2; i <= n; i++) { x = v[i] + 0; for (j = i - 1; j >= 1 && v[j] + 0 > x; j--) v[j + 1] = v[j]; v[j + 1] = x }
        x = (n % 2) ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
        return sprintf("%.1f", x / 60)
      }
      $1 == "run" { runs++; depth = $2; phase = $3; status[phase]++; if (phase == "done" && !(depth in seen)) { seen[depth] = 1; order[++nd] = depth } next }
      $1 == "time" {
        if (phase != "done" || $2 == "-") next
        cnt[depth]++
        tot[depth] = tot[depth] " " $2; imp[depth] = imp[depth] " " $3
        run[depth] = run[depth] " " $4; rev[depth] = rev[depth] " " $5; man[depth] = man[depth] " " $6
        next
      }
      $1 == "round" {
        key = $4 " " $5
        if (!(key in rseen)) { rseen[key] = 1; rorder[++nr] = key }
        rn[key]++; rs[key, $6]++; rf[key] += $7
      }
      END {
        line = ""
        for (p in status) line = line (line == "" ? "" : ", ") p " " status[p]
        printf "task-loop stats: %d runs in %s (%s)\n\n", runs, where, line
        if (nd > 0) {
          print "Finished runs, median minutes (manual = waiting for you):"
          printf "%-9s %5s %7s %10s %7s %7s %7s\n", "depth", "runs", "total", "implement", "run", "review", "manual"
          for (i = 1; i <= nd; i++) {
            k = order[i]
            if (!(k in cnt)) continue
            printf "%-9s %5d %7s %10s %7s %7s %7s\n", k, cnt[k], median(tot[k]), median(imp[k]), median(run[k]), median(rev[k]), median(man[k])
          }
          print ""
        }
        if (nr > 0) {
          print "Review rounds (all runs): how often each ran, what it reported, fixes applied:"
          printf "%-5s %-26s %5s %6s %9s %6s %8s %6s\n", "round", "kind", "runs", "CLEAN", "VERIFIED", "FIXED", "BLOCKED", "fixes"
          for (i = 1; i <= nr; i++) {
            k = rorder[i]; split(k, a, " ")
            printf "%-5s %-26s %5d %6d %9d %6d %8d %6d\n", a[1], a[2], rn[k], rs[k, "CLEAN"], rs[k, "VERIFIED"], rs[k, "FIXED"], rs[k, "BLOCKED"], rf[k]
          }
        }
      }' "$tmp"
    ;;
  *)
    usage
    ;;
esac
