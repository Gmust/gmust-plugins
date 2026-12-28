#!/bin/sh
# Review bench: replay bugs this repository shipped and later fixed, and see
# whether a review catches them. See bench/README.md.
#
#   sh bench/bench.sh list
#   sh bench/bench.sh check                      validate every case (no claude needed)
#   sh bench/bench.sh prepare <case> <dir>       scratch repository for one case
#   sh bench/bench.sh run <case> [mode] [variant]
#        mode:    dual-review (default) | dual-review-1 (round 1 only) | code-review
#        variant: default | a folder under bench/variants/ laid over plugins/dual-review
#                 | @<git ref>: plugins/dual-review as it was at that tag or commit
#   sh bench/bench.sh score <case> <report.md>   which expected bugs a report names
#
# A scratch repository holds only the commit before the bug and one commit with
# the change: the fix commits are never fetched, so a reviewer can't find them.
# An "undo" case (base + patch) is the opposite: the change brings back a bug whose
# fix is in the history, and finding it there is the point.
# Extra claude flags: BENCH_CLAUDE_FLAGS="--model opus". BENCH_KEEP=1 keeps the
# scratch folder. POSIX sh, git, awk;
# run needs claude and python3, and tar for @<git ref>.

set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel) || exit 2
cases="$here/cases"
tab=$(printf '\t')

die() { echo "bench: $*" >&2; exit 2; }

case_file() {
  f="$cases/$1.case"
  [ -f "$f" ] || die "no case '$1' (see: sh bench/bench.sh list)"
  printf '%s' "$f"
}

# field <case file> <key>: the value of the first "<key><TAB>value" line
field() { awk -F '\t' -v k="$2" '$1 == k { sub(/^[^\t]*\t/, ""); print; exit }' "$1"; }

shallow() { [ "$(git -C "$root" rev-parse --is-shallow-repository)" = true ]; }

prepare() { # <case> <dir>
  cf=$(case_file "$1")
  dir=$2
  [ ! -e "$dir" ] || die "$dir already exists"
  head=$(field "$cf" head)
  paths=$(field "$cf" paths)
  patch=$(field "$cf" patch)
  before=$(field "$cf" before)
  if [ -n "$patch" ]; then
    base=$(field "$cf" base)
  else
    base=$(git -C "$root" rev-parse --verify -q "$head^") || die "$1: $head has no parent here (shallow clone? git fetch --unshallow)"
  fi
  git init -q "$dir" || die "git init failed"
  g() { git -C "$dir" -c user.name=bench -c user.email=bench@example.invalid -c commit.gpgsign=false "$@"; }
  g fetch -q --no-tags "$root" "$base" || die "$1: cannot fetch $base"
  g checkout -q -B main FETCH_HEAD
  if [ -n "$before" ]; then
    g apply --index "$cases/$before" || die "$1: $before does not apply to $base"
    g commit -q -m "Shorten comments"
  fi
  g checkout -q -b bench
  if [ -n "$patch" ]; then
    g apply --index "$cases/$patch" || die "$1: $patch does not apply to $base"
  else
    g fetch -q --no-tags "$root" "$head" || die "$1: cannot fetch $head"
  fi
  if [ -n "$patch" ]; then
    :
  elif [ -z "$paths" ]; then
    g read-tree -u --reset "$head"
  else
    # shellcheck disable=SC2086  # paths are space-separated by design
    for p in $paths; do
      if git -C "$root" cat-file -e "$head:$p" 2>/dev/null; then g checkout -q "$head" -- "$p"; fi
    done
    # shellcheck disable=SC2086
    g diff --no-renames --name-only --diff-filter=D "$base" "$head" -- $paths | while IFS= read -r gone; do
      g rm -q --ignore-unmatch -- "$gone"
    done
  fi
  if [ -n "$patch" ]; then
    field "$cf" title > "$dir/.git/bench-message"
  elif [ -z "$paths" ]; then
    git -C "$root" log -1 --format=%B "$head" > "$dir/.git/bench-message"
  else
    # The original message describes the whole commit; with only part of it here,
    # reviewers would spend findings on what is missing.
    printf '%s\n\nPart of a larger commit. Only these paths are here; the rest is out of scope:\n%s\n' \
      "$(field "$cf" title)" "$paths" > "$dir/.git/bench-message"
  fi
  g commit -q --allow-empty -F "$dir/.git/bench-message"
  rm -f "$dir/.git/bench-message" "$dir/.git/FETCH_HEAD"
  g reflog expire --expire=now --all
  g gc -q --prune=now
  if [ -z "$patch" ] && git -C "$dir" cat-file -e "$head" 2>/dev/null; then die "$1: the original commit is still in the scratch repository"; fi
  # claude -p runs a project's hooks, MCP servers and skills without a trust prompt,
  # so a case must not bring any along. A .claude symlink has no trailing slash, and
  # .Claude is the same folder on macOS and Windows.
  for b in main bench; do
    if git -C "$dir" -c core.quotePath=false ls-tree -r --name-only "$b" | grep -Eiq '(^|/)\.claude(/|$)|(^|/)\.mcp\.json$'; then
      die "$1: branch $b holds .claude/ or .mcp.json, which claude -p would run"
    fi
  done
}

new_scratch() { mktemp -d "${TMPDIR:-/tmp}/gmust-bench.XXXXXX"; }

# Claude Code loads CLAUDE.md from every parent folder; this repository's own
# AGENTS.md names several of the expected bugs, so nothing above may hold one.
clean_parents() { # <dir>
  up=$(cd "$1" && pwd -P) || return 1
  while :; do
    for f in CLAUDE.md CLAUDE.local.md AGENTS.md .git .claude/CLAUDE.md; do
      if [ -e "$up/$f" ]; then echo "$up/$f would reach the reviewers; set TMPDIR to a folder outside any project"; return 1; fi
    done
    [ "$up" != / ] || return 0
    up=$(dirname "$up")
  done
}

score() { # <case> <report file>: prints "caught <names>" and "missed <names>"
  cf=$(case_file "$1")
  awk -F '\t' '$1 == "expect" { print $2 "\t" $4 "\t" $5 }' "$cf" | while IFS="$tab" read -r name file_re key_re; do
    # A report item starts at an unindented list bullet, numbered line, heading, table row or
    # finding; nested bullets and later paragraphs belong to it. The file and the keyword must show up in the same item.
    # The patterns go in through the environment: awk -v would eat their backslashes.
    hit=$(BENCH_F="$file_re" BENCH_K="$key_re" awk '
      BEGIN { f = tolower(ENVIRON["BENCH_F"]); k = tolower(ENVIRON["BENCH_K"]) }
      function check() { if (chunk != "" && tolower(chunk) ~ f && tolower(chunk) ~ k) found = 1; chunk = "" }
      /^([-*] |#+ |[0-9]+[.)] |[*]*F[0-9]+ |FINDING |[|])/ { check() }
      { chunk = chunk "\n" $0 }
      END { check(); print found ? "yes" : "no" }' "$2")
    printf '%s %s\n' "$hit" "$name"
  done
}

check_case() { # <case name>: prints problems, returns 1 if any
  cf="$cases/$1.case"
  bad=0
  problem() { echo "  $1: $2"; bad=1; }
  head=$(field "$cf" head)
  [ -n "$(field "$cf" title)" ] || problem "$1" "no title"
  patch=$(field "$cf" patch)
  if [ -n "$patch" ]; then
    # from here on "head" is the commit the patch applies to
    head=$(field "$cf" base)
    for p in $patch $(field "$cf" before); do
      [ -f "$cases/$p" ] || { problem "$1" "no file $p"; return 1; }
    done
    if git -C "$root" cat-file -e "$head:bench" 2>/dev/null; then problem "$1" "base already holds bench/, which spells out the answers"; fi
  elif [ -n "$(field "$cf" base)" ]; then
    problem "$1" "base without a patch line"; return 1
  fi
  case "$head" in *[!0-9a-f]*|"") problem "$1" "head (or base) must be a full sha" ;; esac
  [ "${#head}" -eq 40 ] || problem "$1" "head must be a full 40-character sha"
  git -C "$root" cat-file -e "$head^{commit}" 2>/dev/null || { problem "$1" "head $head not in this repository"; return 1; }
  base=$(git -C "$root" rev-parse --verify -q "$head^") || { problem "$1" "head has no parent"; return 1; }
  paths=$(field "$cf" paths)
  # shellcheck disable=SC2086
  for p in $paths; do
    git -C "$root" cat-file -e "$head:$p" 2>/dev/null || git -C "$root" cat-file -e "$base:$p" 2>/dev/null || problem "$1" "path $p is in neither $head nor its parent"
  done
  # shellcheck disable=SC2086
  changed=$(git -C "$root" diff --no-renames --name-only "$base" "$head" -- $paths)
  [ -z "$patch" ] || changed=$(git -C "$root" apply --numstat "$cases/$patch" | cut -f3)
  [ -n "$changed" ] || problem "$1" "the change is empty"
  n=$(awk -F '\t' '$1 == "expect"' "$cf" | wc -l | tr -d ' ')
  control=$(field "$cf" control)
  if [ "$control" = yes ]; then
    [ "$n" -eq 0 ] || problem "$1" "a control case has no expect lines"
  else
    [ "$n" -gt 0 ] || problem "$1" "no expect lines (or mark it: control<TAB>yes)"
  fi
  fixes=$(awk -F '\t' '$1 == "expect" && NF != 6 { print "bad" } $1 == "expect" && NF == 6 { print $3 "\t" $4 }' "$cf")
  if printf '%s\n' "$fixes" | grep -qx bad; then problem "$1" "an expect line needs 6 tab-separated fields"; fi
  printf '%s\n' "$fixes" | while IFS="$tab" read -r fix file_re; do
    [ -n "$fix" ] && [ "$fix" != bad ] || continue
    [ "${#fix}" -eq 40 ] || echo "  $1: fixed-in $fix must be a full sha"
    if [ -n "$patch" ]; then
      git -C "$root" merge-base --is-ancestor "$fix" "$head" 2>/dev/null || echo "  $1: $fix is not in the history of base"
    else
      git -C "$root" merge-base --is-ancestor "$head" "$fix" 2>/dev/null || echo "  $1: $fix is not a later commit than head"
    fi
    printf '%s\n' "$changed" | grep -Eq -e "$file_re" || echo "  $1: no changed file matches $file_re"
  done | grep . && bad=1
  # Patterns must fit the bug, not any remark about the file.
  awk -F '\t' '$1 == "expect" { print $2 "\t" $5 "\t" $6 }' "$cf" | while IFS="$tab" read -r name key_re what; do
    printf '%s\n' "$what" | grep -Eiq -e "$key_re" || echo "  $1: the keywords of $name don't match its own description"
  done | grep . && bad=1
  scratch=$(new_scratch) || return 1
  printf '%s\n' "$changed" | while IFS= read -r file; do
    for noise in "status message is unclear" "variable name is misleading" "author header missing" \
      "may fail on Windows" "keep a backup" "mention AGENTS.md" "arguments are not validated" "the body is long"; do
      printf -- '- %s:1 %s\n' "$file" "$noise"
    done
  done > "$scratch/noise.md"
  score "$1" "$scratch/noise.md" | sed -n "s/^yes \(.*\)/  $1: the keywords of \1 match unrelated remarks/p" | grep . && bad=1
  clean_parents "$scratch" || bad=1
  if (prepare "$1" "$scratch/repo") 2>"$scratch/err"; then
    git -C "$scratch/repo" diff --quiet main bench -- && problem "$1" "the scratch change is empty"
    awk -F '\t' '$1 == "expect" { print $3 }' "$cf" | while IFS= read -r fix; do
      if git -C "$scratch/repo" cat-file -e "$fix" 2>/dev/null; then
        [ -n "$patch" ] || echo "  $1: fix $fix leaked into the scratch repository"
      elif [ -n "$patch" ]; then echo "  $1: fix $fix is missing from the scratch history"; fi
    done | grep . && bad=1
  else
    problem "$1" "prepare failed: $(cat "$scratch/err")"
  fi
  rm -rf "$scratch"
  return "$bad"
}

cmd=${1:-}
[ "$#" -gt 0 ] && shift
case "$cmd" in
  list)
    for f in "$cases"/*.case; do
      n=$(basename "$f" .case)
      printf '%-20s %s\n' "$n" "$(field "$f" title)"
    done
    ;;
  check)
    if shallow; then
      [ "${BENCH_REQUIRE_HISTORY:-}" = 1 ] && die "shallow clone: the cases need full history (fetch-depth: 0)"
      echo "bench: skipped, shallow clone (git fetch --unshallow to check the cases)"
      exit 0
    fi
    total=0; failed=0
    for f in "$cases"/*.case; do
      total=$((total + 1))
      check_case "$(basename "$f" .case)" || failed=$((failed + 1))
    done
    [ "$failed" -eq 0 ] || { echo "bench: $failed of $total cases have problems"; exit 1; }
    echo "bench: OK ($total cases)"
    ;;
  prepare)
    [ "$#" -eq 2 ] || die "usage: prepare <case> <dir>"
    prepare "$1" "$2"
    git -C "$2" --no-pager diff --stat main bench -- | tail -1
    echo "Review the change on branch bench against main in $2"
    ;;
  score)
    [ "$#" -eq 2 ] || die "usage: score <case> <report file>"
    score "$1" "$2"
    ;;
  run)
    [ "$#" -ge 1 ] || die "usage: run <case> [mode] [variant]"
    name=$1; mode=${2:-dual-review}; variant=${3:-default}
    case_file "$name" >/dev/null
    command -v claude >/dev/null || die "claude not found"
    command -v python3 >/dev/null || die "python3 not found"
    stamp=$(date +%Y%m%d-%H%M%S)
    out="$here/out/$name-$mode-$(printf '%s' "$variant" | tr '/@' '__')-$stamp"
    mkdir -p "$out"
    scratch=$(new_scratch) || die "mktemp failed"
    trap '[ -n "${BENCH_KEEP:-}" ] || rm -rf "$scratch"' EXIT
    trap 'exit 130' INT TERM
    clean_parents "$scratch" || exit 2
    prepare "$name" "$scratch/repo"
    set --
    case "$mode" in
      dual-review|dual-review-1)
        case "$variant" in
          @*)
            mkdir "$scratch/old"
            git -C "$root" archive "${variant#@}" plugins/dual-review > "$scratch/old.tar" || die "no plugins/dual-review at ${variant#@} (a tag? git fetch --tags)"
            tar -xf "$scratch/old.tar" -C "$scratch/old" && mv "$scratch/old/plugins/dual-review" "$scratch/plugin" || die "cannot unpack ${variant#@}"
            ;;
          *) cp -R "$root/plugins/dual-review" "$scratch/plugin" ;;
        esac
        if [ "$variant" != default ] && [ "${variant#@}" = "$variant" ]; then
          [ -d "$here/variants/$variant" ] || die "no variant $variant in bench/variants/"
          cp -R "$here/variants/$variant/." "$scratch/plugin/"
        fi
        set -- --plugin-dir "$scratch/plugin"
        prompt="/dual-review:dual-review main"
        depth=$(field "$cases/$name.case" depth)
        [ -z "$depth" ] || prompt="$prompt --depth $depth"
        [ "$mode" = dual-review-1 ] && prompt="$prompt --rounds 1"
        ;;
      code-review)
        [ "$variant" = default ] || die "variants apply to dual-review only"
        prompt="/code-review medium"
        ;;
      *) die "unknown mode $mode" ;;
    esac
    echo "bench: $name, $mode, $variant → $out"
    start=$(date +%s)
    # shellcheck disable=SC2086  # BENCH_CLAUDE_FLAGS is split on purpose
    (cd "$scratch/repo" && CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 claude -p "$prompt" "$@" \
      --setting-sources project,local --strict-mcp-config --permission-prompts none --output-format json \
      ${BENCH_CLAUDE_FLAGS:-}) > "$out/result.json" 2> "$out/stderr.txt"
    rc=$?
    seconds=$(( $(date +%s) - start ))
    python3 -I - "$out/result.json" "$out/report.md" <<'PY' > "$out/cost.txt"
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception as e:
    open(sys.argv[2], "w").write("")
    print("-")
    sys.exit(0)
open(sys.argv[2], "w").write(str(data.get("result") or ""))
cost = data.get("total_cost_usd")
print("error" if data.get("is_error") else ("-" if cost is None else "%.2f" % cost))
PY
    cost=$(cat "$out/cost.txt")
    score "$name" "$out/report.md" > "$out/score.txt"
    caught=$(awk '$1 == "yes" { printf "%s%s", s, $2; s = "," }' "$out/score.txt")
    missed=$(awk '$1 == "no" { printf "%s%s", s, $2; s = "," }' "$out/score.txt")
    n_yes=$(grep -c '^yes ' "$out/score.txt"); n_all=$(grep -c '' "$out/score.txt")
    results="$here/out/results.tsv"
    [ -f "$results" ] || printf 'date\tcase\tmode\tvariant\tflags\texit\tseconds\tcost_usd\tcaught\tcaught_names\tmissed_names\tout\n' > "$results"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s/%s\t%s\t%s\t%s\n' "$stamp" "$name" "$mode" "$variant" "${BENCH_CLAUDE_FLAGS:-}" "$rc" "$seconds" "$cost" "$n_yes" "$n_all" "${caught:--}" "${missed:--}" "$out" >> "$results"
    echo "bench: exit $rc, ${seconds}s, cost $cost, caught $n_yes/$n_all${caught:+ ($caught)}${missed:+, missed $missed}"
    echo "bench: the score is a keyword match; read $out/report.md before you trust it"
    ;;
  *)
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
