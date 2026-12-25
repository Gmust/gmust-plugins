# shared by hooks; sourced, not executed
input=$(cat)
hf="${HANDOFF_FILE:-docs/HANDOFF.yaml}"
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty'); cwd="${cwd:-.}"
# a session started (or cd'd) into a subdirectory still finds the handoff at the git root
[ -f "$cwd/$hf" ] || cwd=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$cwd")
sid=$(printf '%s' "$input" | jq -r '.session_id // "default"')
marker="${TMPDIR:-/tmp}/handoff-session-$sid"
counter="${TMPDIR:-/tmp}/handoff-counter-$sid"
mtime() { stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1" 2>/dev/null; }  # GNU first: BSD-style -f succeeds on GNU with fs info
# git ground truth: recent commits + dirty tree, ~50 tokens; empty outside git
git_truth() {
  (cd "$cwd" 2>/dev/null && git rev-parse --is-inside-work-tree >/dev/null 2>&1) || return 0
  printf -- '--- git\n'; (cd "$cwd" && git log --oneline -5 2>/dev/null; git status --short 2>/dev/null | head -20)
}
# handoff content problems, one per line; empty = ok
handoff_lint() {
  # next may be one line, a list or a block; empty, null, ~, "" and a bare comment don't count
  awk '
    function empty(v) {
      sub(/^#.*/, "", v); sub(/[ \t]+#.*/, "", v); gsub(/^[ \t]+|[ \t\r]+$/, "", v)
      return v ~ /^(-|~|null|Null|NULL|""|\047\047|\[[ \t]*\]|\{[ \t]*\})?$/
    }
    /^next:/ { v = $0; sub(/^next:/, "", v); block = (v ~ /^[ \t]*[|>][-+0-9]*[ \t]*(#.*)?\r?$/)
      if (!block && !empty(v)) ok = 1
      open = 1; next }
    open && /^[^ \t#-]/ { open = 0 }
    open { v = $0; if (block) { if (v ~ /^[ \t]+[^ \t\r]/) ok = 1; next }
      sub(/^[ \t]*(-[ \t]+)*/, "", v); if (!empty(v)) ok = 1 }
    END { exit !ok }' "$1" || echo "next is empty/null"
  [ "$(wc -l < "$1")" -le 40 ] || echo "over 40 lines"
}
