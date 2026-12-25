#!/bin/sh
# Stop: refuse to end the turn while files changed *this session* are newer than the handoff.
# stop_hook_active guard → blocks at most once per turn.
. "$(dirname "$0")/_common.sh"
# Codex requires JSON on stdout for every exit 0 of Stop; {} lets the turn end in both clients
pass() { printf '{}\n'; exit 0; }
[ "$(printf '%s' "$input" | jq -r '.stop_hook_active // false')" = "true" ] && pass
cd "$cwd" 2>/dev/null || pass
[ -f "$hf" ] || pass
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || pass

since=$(mtime "$marker"); since="${since:-0}"
hand=$(mtime "$hf")
# files changed in the working tree, staged, or committed here since the session started. The
# reflog tells commits made in this checkout from ones a pull or a branch switch brought in.
# NUL-safe for odd paths; the flags undo log.showSignature and log.showRoot settings.
changed() {
  git ls-files -m -o --exclude-standard -z
  git diff --cached --name-only --relative -z
  [ "$since" -gt 0 ] && git log -g -E --grep-reflog='^(commit|cherry-pick|revert)' --since="$since" \
    --no-merges --no-show-signature --root --name-only --relative --format= -z 2>/dev/null
}
newest=$(changed | sort -zu | grep -zvxF -- "$hf" | xargs -0 sh -c '
  for f do shift; [ -f "$f" ] && set -- "$@" "./$f"; done
  [ $# -eq 0 ] || stat -c %Y "$@" 2>/dev/null || stat -f %m "$@" 2>/dev/null' _ | sort -n | tail -1)
lint=$(handoff_lint "$hf")
if [ -n "$lint" ]; then
  jq -n --arg hf "$hf" --arg l "$(printf '%s' "$lint" | tr '\n' ';')" '{decision:"block",reason:("\($hf) fails lint: \($l). Fix it before stopping.")}'; exit 0
fi
[ -n "$newest" ] || pass
[ "$newest" -gt "$hand" ] && [ "$newest" -ge "$since" ] || pass

jq -n --arg hf "$hf" '{decision:"block",reason:("Files changed this session after \($hf) was last written. Update the snapshot (done/wip/next with evidence) before stopping. If nothing meaningful changed, touch the file.")}'
