# Review bench

Real bugs this repository shipped and later fixed, replayed on a scratch copy
of the commit that introduced them, to measure what a review catches, how long
it takes and what it costs. It is how you decide whether a change to
dual-review (round caps, a second reviewer, shorter instructions) helps,
instead of guessing.

The two most recent blockers here, `$1` in a `SKILL.md` and context commands
that exit 1, went unnoticed through several reviewed pull requests; the first
surfaced when a real run broke. The bench keeps such bugs as cases, so the next
review setup can be checked against them.

## Cases

`sh bench/bench.sh list` shows them; each is a `cases/<name>.case` file.

| Case | Change under review | Bugs it shipped with |
| --- | --- | --- |
| `handoff-hooks` | the living-handoff hooks as first released (a4b951a) | BSD `stat -f` tried first, wrong on Linux; self-test commits without a git identity; the counter resets on any mention of the handoff's name |
| `setup-injections` | the four part skills and shared templates (a4b951a) | context commands that exit 1 in a fresh repository abort the skill; team hooks run by a relative path |
| `codex-hooks` | hooks moved to `hooks/hooks.json` for Codex (1a08222) | a Codex patch that merely mentions the handoff resets the counter |
| `dual-review-plugin` | dual-review as its own plugin, with installers (0cd039c) | backups left inside `skills/` load as a second skill; AGENTS.md dropped from the review rules |
| `task-loop-plugin` | task-loop as first released (5f0d10d) | `$1`, `$2`, `$3` in the time-table awk get replaced by the skill's arguments; the guard misses `git branch <name> -D` and `git.exe` |
| `undo-git-identity` | a cleanup that drops the git identity 63061a7 added to the hooks self-test | the self-test fails again on CI runners without `user.name` |
| `undo-installer-backups` | an installer change that keeps backups beside the original again, against dba1675 | the backup in `skills/` loads as a second, stale skill |
| `control-roadmap` | the roadmap and OpenSpec change (01d4f02) | none known: every finding there needs a person to judge it, so it measures noise |

The two `undo-*` cases work the other way round: the change is written for the
bench (a `.patch` beside the case) and brings back a bug this repository had
already fixed. The fix stays in the scratch history, where a reviewer can find
it with `git log` or `git blame`.

They were written to test a "past fixes" step for dual-review: blame the changed
lines, then list the old fixes and their issues for the reviewers. On
2026-12-28, two runs per case and version, dual-review 2.4.0 without the step
caught the bug 4 times out of 4, and the version with it also 4 out of 4 (read
by hand), at $0.83 and $0.92 a run on average. The reviewers already looked at
the history themselves, so the step was dropped. Both changes are small; a fix
undone inside a large diff is untested.

A case file is tab-separated lines:

```
title   <one line>
head    <full sha of the commit that introduced the bugs>
paths   <space-separated paths to take from it; omit for the whole commit>
expect  <name>  <full sha of the fix>  <file regex>  <keyword regex>  <what the bug is>
control yes     (instead of expect lines, for a case with no known bug)
base    <full sha>       (undo case, instead of head and paths: the commit to start from)
patch   <file in cases/> (undo case: the change under review)
before  <file in cases/> (undo case, optional: committed to main first)
depth   standard | deep  (optional: passed to dual-review as --depth)
```

`paths` keeps a case to the part of a large commit that holds its bugs; list
the old location too when files moved, so the review sees a rename.

## Run

```sh
sh bench/bench.sh check                              # validate every case; no claude needed
sh bench/bench.sh run handoff-hooks                  # dual-review from this checkout
sh bench/bench.sh run handoff-hooks dual-review-1    # round 1 only (--rounds 1)
sh bench/bench.sh run handoff-hooks code-review      # the bundled /code-review medium
sh bench/bench.sh run handoff-hooks dual-review short  # with bench/variants/short laid over the plugin
sh bench/bench.sh run undo-git-identity dual-review @dual-review-v2.4.0  # the plugin as it was at a tag
BENCH_CLAUDE_FLAGS="--model sonnet" sh bench/bench.sh run task-loop-plugin
```

`run` builds a scratch repository in a temporary folder outside this checkout: branch
`main` at the parent of `head`, branch `bench` with one commit holding the
change, with its original message or, when `paths` keeps only part of the
commit, the case's title and a note that the rest is out of scope. Except in an undo case, the fix commits are never fetched into it, and
the original commit is pruned, so its history doesn't hold the answer. The
folder is outside the checkout because Claude Code loads `CLAUDE.md` from every
parent folder, and this repository's rules name several of these bugs; `run`
stops if any parent holds one. Keep such notes out of your personal
`~/.claude/CLAUDE.md` too. The folder is deleted afterwards unless you set
`BENCH_KEEP=1`; results stay in `bench/out/` (git-ignored). It runs, from there:

```sh
claude -p "/dual-review:dual-review main" --plugin-dir <copy of plugins/dual-review> \
  --setting-sources project,local --strict-mcp-config --permission-prompts none --output-format json
```

`--setting-sources project,local` leaves out your user settings, so your
installed plugins don't take part. The scratch tree's own settings, hooks and
skills would, without a trust prompt, so `prepare` and `check` refuse a case
whose tree holds `.claude/` or `.mcp.json`. `--permission-prompts none` (Claude Code 2.1.259 or later)
denies whatever would ask, which suits read-only reviewers; dual-review then
reports without applying anything. `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0`
lets a long review finish instead of stopping background reviewers after ten
minutes (0 means no cap, per the Claude Code headless docs, which name no minimum
version; not observed here). Each run costs real tokens: without `--fix`, a
`standard` review is up to 6 reviewer sessions, `deep` up to 11.

Each run appends a row to `bench/out/results.tsv`: case, mode, variant, extra
flags, exit code, seconds, `total_cost_usd` from the JSON output (an estimate),
and which expected bugs the report names. The match is a keyword check: the
bug's file and keyword in the same report item, rejected items included. Read `report.md` in the run's
folder before trusting a "caught", and count what the control case reports as
noise.

## Variants

A variant is a folder under `bench/variants/` whose files replace the
plugin's: `variants/short/agents/dual-reviewer.md` is the reviewer with its
checklists cut, the same output contract. `@<tag or commit>` instead of a
folder name runs dual-review as it was there, to compare a change with the
release before it. Compare `short` with the default on the
same cases before shortening the shipped reviewer. Run each combination more
than once: two runs of the same review can disagree.

## Adding a case

1. Find the commit that introduced a bug a review should have caught and the
   commit that fixed it (`git log`, `git blame <fix>^ -- <file>`).
2. Write `cases/<name>.case` with full shas, the paths that hold the bug, and
   one `expect` line per bug.
3. `sh bench/bench.sh check` must pass: it prepares the scratch repository and
   fails if a fix commit is reachable from it, if a keyword matches unrelated
   remarks, or if the tree brings `.claude/` along. It needs full history; CI runs it
   with `fetch-depth: 0`, and a shallow clone skips it with a message.

For an undo case, pick a fix whose reason is only in its commit or issue, and a
`base` after the fix but before `bench/` was added, since these case files spell
out the answers. Search the tree at `base` for the reason, too: a comment or an
evaluation scenario that states it lets a review pass without the history. When
one does, take it out in a `before` patch. Give the change a subject that says
what it does, not what it breaks. `check` requires the fix to be an ancestor of
`base`.
