# task-loop

A Claude Code skill (and plugin) that takes a task through plan → implement → clean-context review rounds → "ready to commit", and then **asks you** before committing. It builds on [dual-review](../dual-review/README.md), from the same marketplace.

```
/task-loop pr 123            # address unresolved review comments on PR #123
/task-loop issue 45          # implement a GitHub issue
/task-loop PROJ-812          # Jira issue (needs the Atlassian MCP in Claude Code)
/task-loop "add email validation to the signup form"
/task-loop pr 123 --depth quick --worktree
/task-loop issue 45 --budget 30            # stop review rounds after 30 minutes of agent time
/task-loop stats                          # where the time goes, over your earlier runs
```

Installed as a plugin, the command is `/task-loop:task-loop` (or `/task-loop` when no other command has that name).

## Flow

```
preflight → intake → plan → acceptance tests → choose depth → implement → checks
  → run it         the project's verify skill or a device check, before any review;
                   only what they can't check goes to you, with steps
  → review rounds  each in a NEW fresh session; a follow-up round only for unverified changes
  → summary + proposed commit message → "Commit?" (never pushes, unless --push-branch)
```

### Depth

After the plan, task-loop recommends a review depth from what the change touches and asks you to confirm or pick another. Pass `--depth` to skip the question; in an unattended run it takes the recommendation.

| Depth | Round 1 | Round 2 | Later rounds | For |
|---|---|---|---|---|
| `quick` | dual-review, quick | only to re-check unverified changes | none | docs, tests, renames, nit-level PR comments, small local fixes |
| `standard` | dual-review, standard | only to re-check unverified changes: a quick dual-review | the same (max 3 rounds by default) | most features and bug fixes |
| `deep` | dual-review, deep | `/code-review high`, always | a deep dual-review, only if a round left unverified changes (max 3 rounds by default) | auth, payments, keys or crypto, on-chain code, migrations, CI, installers, concurrency, 1,000+ lines, and paths your repo marks as risky |

Until 1.2.0, `standard` always ran `/code-review medium` as round 2 and `deep` ran a second deep dual-review every time. Fresh reviewers have already verified a round that reports `VERIFIED`, so another one is expected to find little, and at `quick` and `standard` round 2 now runs only when round 1 left changes nobody verified. The idea comes from a December 2026 thread by Claude Code's creator (fewer fixed steps, more checking by running); it isn't measured on this repository's bench yet. `--second-opinion` brings the `/code-review medium` round back at `quick` and `standard`. Run `/task-loop stats` after a few tasks to see what your rounds actually find.

The recommendation is `deep` for anything on that list or on the repository's own risk list (below), `quick` for docs, tests and small local edits under ~200 lines, and `standard` otherwise.

- **Acceptance tests first.** Before any code, task-loop writes the tests that define done for each requirement (end-to-end, property, or, for a refactor or migration, a differential old-vs-new test), runs them to see new behaviour fail for the expected reason, and records a hash of each file in `acceptance.md`. They are listed with the depth question, so you review a few tests instead of the whole diff later. After that they are frozen: the implementation makes them pass without editing them, review sessions are told not to touch them and check the hashes, and the final report says whether they changed. Changing one needs your OK. Docs-only and copy-only tasks skip this.
- **The repository decides the floor.** Paths marked "Human review required" in `AGENTS.md`, paths in `CODEOWNERS`, and the areas `REVIEW.md` calls Important make the recommendation `deep`; task-loop wrote the code, so it doesn't pick a lower tier for them. It checks again after implementing, in case the change reached a risky path the plan didn't, and the summary names those paths as needing a human reviewer before merge. You can still pick a lower depth.

- **Clean sessions.** Each review round is a new `task-loop-reviewer` subagent. It starts with an empty context: no conversation history, no implementation notes, only `task.md` (what was asked) and the diff. It never runs as a fork, because a fork would inherit the author's conversation.
- **Inside a round.** dual-review runs as `/dual-review <base> --fix --depth <level>` with `task.md` as the focus note, so it covers exactly the task's changes, at task-loop's depth rather than its own risk-based pick, applies the agreed fixes and verifies them with its own fresh reviewers. Nesting is main → task-loop-reviewer → dual-reviewer, two of the three levels Claude Code allows by default. `/code-review` runs in a round of its own, on the tree that already includes the earlier rounds' fixes.
- **No wasted rounds.** A round whose only changes are dual-review's verified fixes reports `VERIFIED` and doesn't trigger another round. Only unverified changes (code-review fixes, or a dual-review verify that didn't approve) report `FIXED` and get a follow-up round. `--budget <minutes>` caps the agent's time: before each round task-loop checks the minutes used so far (not counting time spent waiting for you), asks whether to go on once it is over, and stops in an unattended run.
- **Main session** = the orchestrator that plans and implements. It doesn't override reviewer fixes, except when one contradicts a requirement. Then it asks you.
- **Manual checks.** If the plan says something can't be verified automatically (UI, device or emulator, external service, secrets), Claude stops and asks you to run it right after implementing, before round 1, so any fix for what you find gets reviewed too. If a review round later changes what you checked, it asks you to run those steps again. In an unattended run it records them as not checked, and the summary lists them.
- **No surprise commits.** While a run is active, a hook blocks `git commit/push/pull/merge/rebase/reset/checkout/switch/restore/clean`, `git stash` except the read-only `create|list|show` (dual-review snapshots with `git stash create`), branch deletion, moves and forced resets (the flag can sit anywhere among the arguments), every `gh api` call (task-loop's only `gh api` call, in intake, runs before the lock), and the write subcommands of `gh pr|issue|release|repo|gist|workflow|run|label|secret|variable|cache|project|ssh-key|gpg-key` (including `release delete-asset` and repository deploy keys and autolinks). Multi-line commands are understood, including bash `\` and PowerShell backtick line continuations, and so are `git.exe` and `gh.exe`, bare or by quoted full path, in both the main session and the reviewer. It sees only Bash/PowerShell commands: MCP writes (Jira, GitHub connectors) are covered by the skill's instructions, not by the hook. At the end, Claude asks. Only on your yes does it release the lock and commit the task's files, listed explicitly. It never pushes, except the one `task-loop/<id>` branch with `--push-branch`, where an unattended run also commits without asking.
- **Where the time goes.** Every phase and round is timed in `.task-loop/<id>/timings.log`, and the final summary shows a table: intake, plan, implement, running the change (`run`), waiting for you (`manual`), each review round, final. `/task-loop stats` sums up your earlier runs in the repository: median time per depth and phase, and for each review round how often it ran, what it reported and how many fixes it applied. Use it to pick depths and to see whether a round earns its time.
- **Models.** At `quick`, the review session and both dual-review reviewers run on `sonnet`. At `standard` and `deep` they use their default models, normally your session's. `--models a,b` overrides dual-review's two reviewers at any depth.
- **Worktree mode.** `--worktree` creates `.claude/worktrees/task-loop-<id>` from your current commit (or checks out the PR branch there), moves the session into it with Claude Code's EnterWorktree tool, and runs everything there, review sessions included. Your main checkout stays free while a long run works. A fresh worktree has no gitignored files such as `.env`; task-loop tells you if the checks need them. At the end it tells you the branch and offers to leave the worktree; it never deletes it without asking.
- **Run it before review.** Right after implementing, at every depth, task-loop follows the repository's own verify skill (`.claude/skills/verify/SKILL.md`, or Claude Code's `verify`) for any runtime change: exercise the change, try something that should fail, keep the output. Then a device-testing skill, if you have one ([device-test](../device-test/README.md) from this marketplace is one). The review sessions get what it showed, as evidence. Bugs that only show when the thing runs (a script whose arguments get rewritten, a command that fails in an empty repository) slip past reading, so they are caught before the reviewers spend a round. You get steps only for what neither could check.
- **Resumable.** State lives in `.task-loop/<id>/` (`task.md`, `plan.md`, `acceptance.md`, `impl.md`, `review-N.md`, `manual.md`, `summary.md`, `state.md`). On the first run in a repo, the skill adds `.task-loop/` to `.git/info/exclude` (local, not committed), so it never shows up in `git status`.

## Requirements

- A recent Claude Code: `/code-review` must be invocable by Claude (v2.1.246+), and nested subagents must be on (the default).
- [dual-review](../dual-review/README.md) 2.3.0 or later: earlier versions set `disable-model-invocation: true`, which stops Claude from invoking it. Every install mode works: copied skill, plugin (`dual-review:dual-review`), or `--as-code-review`. In the last case task-loop reaches the bundled review through its `/review` alias. The installer warns if dual-review is missing or still has the flag.
- `gh`, authenticated, for PR and issue sources.
- Windows: Git for Windows. Claude Code runs hook commands through Git Bash.
- A local session, by default. task-loop is built and tested for Claude Code on your machine. Cloud sessions don't get your `~/.claude/settings.json`, and Projects threads don't load a repository's `.claude/settings.json` hooks, so don't count on the commit guard there (Anthropic, *Rethinking Claude Code best practices*, Dec 2026). For a cloud or scheduled run, where nobody answers and uncommitted work can be lost with the session, pass `--push-branch` (below); that run's rules, not the hook, are then what keeps it off other branches. It also needs a permission mode that lets it edit and run commands with nobody to approve them: `claude -p "/task-loop:task-loop issue 45 --push-branch" --permission-mode auto --permission-prompts none` (the last flag needs 2.1.259 or later), or `acceptEdits` plus allow rules for your check command, `git switch -c task-loop/*`, `git add *`, `git commit *`, `git push -u origin task-loop/*` and, for GitHub issues and PRs, `gh api repos/*` and `gh api graphql *` (these can also write; without them an issue's author can't be checked, so the run commits but doesn't push). This follows the Claude Code docs; it hasn't been observed end to end.
- `${CLAUDE_SKILL_DIR}` in skill text and `allowed-tools`, used for the time table, budget and stats. The Claude Code skills docs describe it without a minimum version.

## Install

### As a plugin (recommended)

task-loop is a plugin in the `gmust-plugins` marketplace, and it depends on the dual-review plugin from the same marketplace (installed with it):

```
/plugin marketplace add Gmust/gmust-plugins
/plugin install task-loop@gmust-plugins
```

Update later with `/plugin marketplace update gmust-plugins`, then `claude plugin update task-loop@gmust-plugins`. In the plugin, the commit guard is a plugin hook (`hooks/hooks.json`), because plugin agents can't carry their own hooks; it recognises review sessions by their agent type.

### Standalone (copies into `~/.claude`)

```sh
./install.sh            # macOS / Linux / Git Bash
./install.sh --uninstall
```
```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
```

This copies `skills/task-loop` to `~/.claude/skills/` and `agents/task-loop-reviewer.md` to `~/.claude/agents/`. Restart Claude Code afterwards. A project-level copy (`<repo>/.claude/skills/task-loop` plus `<repo>/.claude/agents/task-loop-reviewer.md`) works too; the hook looks there first.

Switching from the standalone install to the plugin: run `./install.sh --uninstall` first, so you don't end up with two `/task-loop` commands.

`guard-git.sh` must have LF line endings. `.gitattributes` enforces that for clones, both installers strip CR, and the standalone hooks strip CR before running it, so a copy committed into a project and checked out with CRLF on Windows still works. With CRLF, `sh` fails with exit 2, and a hook that exits 2 blocks every command. If the guard file is missing, the hook allows everything rather than blocking everything.

## Options

| | |
|---|---|
| `--depth quick\|standard\|deep` | Review depth (see Depth). Without it, task-loop recommends one after the plan and asks. |
| `--models a,b` | Models for dual-review's reviewers A and B, e.g. `opus,sonnet`. Default: `sonnet,sonnet` at quick, the agents' defaults otherwise. |
| `--worktree` | Work in `.claude/worktrees/task-loop-<id>` instead of your checkout (see Worktree mode). |
| `--confirm-plan` | Always stop after the plan for your OK. Without it, Claude stops only for costly open questions or hard-to-undo steps (migrations, deletions, API breaks, major upgrades). |
| `--max-rounds N` | Total review rounds; overrides the depth's default (quick 2, standard 3, deep 3). Minimum 1. |
| `--second-opinion` | At `quick` and `standard`, also run `/code-review medium` right after round 1, every time, with one more round allowed to check its fixes (deep already has `/code-review high`). |
| `--budget MIN` | Agent-time budget in minutes, checked before each review round; time spent waiting for you doesn't count. Over it, task-loop asks whether to continue; unattended, it stops and reports. |
| `--push-branch` | Work on a new branch `task-loop/<id>`, and at the end commit there and push that one branch, also when nobody can answer (a scheduled or cloud run). Your own branch never gets the commit; nothing is merged and no pull request is opened. An unfinished run gets a `WIP:` commit, so the work isn't lost. Refused for a pull request from a fork, whose commits would land on `origin` and run its workflows. An unattended run commits but doesn't push when a requirement comes from someone who isn't an owner, member or collaborator, or when the change touches CI config or risky paths. Commits your starting branch hasn't pushed yet block the push too. Needs a remote named `origin`. |
| `resume [id]` | Continue a run from its last finished phase. |
| `abort [id]` | Stop a run, release the commit lock, and leave the working tree as is. |
| `stats` | Medians and round outcomes over the runs in this repository's `.task-loop/` (and worktrees). Reads only those folders. |

## Troubleshooting

- **"blocked … while a task-loop run is active"** with no run going: a crashed run left `.task-loop/lock`. Run `/task-loop abort` or delete the file.
- **Round report says BLOCKED: nested subagents disabled.** You have `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1`. Raise it to 2 or more, or let Claude fall back to running `/dual-review` from the main session.
- **Stops in preflight with "dual-review not found".** It isn't installed, or your version still has `disable-model-invocation: true`. Update dual-review (or delete that line from its `SKILL.md`) and restart Claude Code.
- **"code-review unavailable"** in round 2. You set `skillOverrides: { "code-review": "user-invocable-only" }`. Remove that override, or run `/code-review` yourself before committing.
- **`/code-review` without a level now uses `medium` or `high`.** task-loop passes an effort level to `/code-review`, and Claude Code reuses the last level for later runs where you don't type one. Type the level you want, e.g. `/code-review low`, to reset it.
- **The summary has no time table, or wrong times (1.1.1 and earlier).** The table's `awk` command used `$1`, `$2`, `$3`, and Claude Code replaces those with the skill's arguments, so a run started with two or more arguments after `/task-loop` broke it (arguments are split like a shell command line, so a quoted phrase counts as one). Fixed in 1.1.2: `/plugin marketplace update gmust-plugins`, then `claude plugin update task-loop@gmust-plugins`, and restart Claude Code; for a standalone install, re-run `./install.sh` (or `install.ps1` on Windows) from the 1.1.2 folder and restart.
- **A review comment didn't become a requirement (1.1.3 and later).** Only threads with a comment from the repository's owner, members, collaborators or the PR's author do. Others are listed as "from an outside contributor", and the plan asks you whether to take them; an unattended run leaves them out and names them in the summary.
- **A run still takes too long.** Run `/task-loop stats` to see which phase or round takes the time. Then pick a lower depth at the question, pass `--depth quick`, cap the rounds with `--max-rounds 1`, or set `--budget`.
- **Round 2 no longer runs `/code-review` at `standard` (1.2.0 and later).** It runs only when round 1 left unverified changes. Pass `--second-opinion` to have it every time.
- **Why not `isolation: worktree` for the reviewer?** A worktree branches from the default branch and wouldn't contain your uncommitted changes. The reviewer has to work on the same tree, which is why the orchestrator never edits while a review round runs.

## Tests

```sh
sh tests/guard-git.test.sh
sh tests/timing.test.sh      # AWK=mawk (gawk, original-awk, "busybox awk") to try another awk
```
