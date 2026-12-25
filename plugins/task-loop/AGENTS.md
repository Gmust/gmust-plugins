# task-loop

## Purpose and boundary
`/task-loop`: the orchestrator in [skills/task-loop/SKILL.md](skills/task-loop/SKILL.md),
the clean-context review session in [agents/task-loop-reviewer.md](agents/task-loop-reviewer.md),
the commit guard [skills/task-loop/scripts/guard-git.sh](skills/task-loop/scripts/guard-git.sh),
the time table, budget check and `stats` in [skills/task-loop/scripts/timing.sh](skills/task-loop/scripts/timing.sh),
registered by [hooks/hooks.json](hooks/hooks.json) in the plugin and by the
skill's and agent's frontmatter in a standalone install. It runs
[dual-review](../dual-review/AGENTS.md) in every review round and never
reaches into its files. Never reference files of the setup plugin from here.

## Checks
```sh
sh plugins/task-loop/tests/guard-git.test.sh && sh plugins/task-loop/tests/timing.test.sh
```
POSIX `sh`, `git`, `sed`, `awk`; no `jq`. Behavior is not covered by any
automated check: run the scenarios in [evaluation.md](evaluation.md) on a
disposable branch. `claude plugin validate plugins/task-loop` checks the manifest.

## Constraints
- Claude Code only: it needs subagents, nested subagents (dual-review inside the
  review session) and the Skill tool.
- Never commits, pushes, switches branches or posts on its own; the only commit
  is after the user's yes. `--push-branch` is that yes given up front, for one
  branch only: preflight creates `task-loop/<id>` before the lock, and Phase 7
  commits there and runs `git push -u origin task-loop/<id>`, never `--force`,
  never another branch, never a merge or a pull request. It refuses fork pull
  requests, pushes only when `git rev-list` shows nothing but its own commit, and
  unattended only trusted authors' requirements outside CI config and risky paths.
  These are instructions: the guard is off once the lock is removed. Keep the guard's block list and the README's claim
  about it in step, and add a test for every pattern.
- The guard reads the hook input with `sed`, not `jq`, and must keep LF line
  endings: with CRLF, `sh` exits 2 and the hook blocks every command.
- Plugin agents can't carry hooks, so in the plugin the review session is
  recognised by `agent_type` (`task-loop:task-loop-reviewer`); the standalone
  agent keeps its own frontmatter hook.
- One source for two installs: the plugin and a zip of this folder run by
  `install.sh` / `install.ps1`; keep `agents/` and `skills/task-loop/` beside them.
- `timing.sh` is the only reader of `timings.log` and of the `depth`, `phase` and
  `rounds` lines in `state.md`; the skill, `references/templates.md` and the
  script change together, and `tests/timing.test.sh` passes under mawk, gawk,
  BWK awk and busybox. Code that needs `$1`, `$2`, … lives in the script, never
  in `SKILL.md` (Claude Code substitutes them there).
- Acceptance tests are frozen by a `git hash-object` hash in `acceptance.md`, not
  by a hook. The orchestrator, the review agent and `references/templates.md`
  all rely on that file's format; change them together.
- The depth floor comes from the target repository's own risk list (AGENTS.md
  "Human review required", CODEOWNERS, REVIEW.md). Never ship a built-in list of
  someone else's paths.
- The agent name differs by install: `task-loop-reviewer` from a personal
  install, `task-loop:task-loop-reviewer` from the plugin. The skill accepts both.
