# Steps 0–1: trust gate, lock, preflight

You leave this file with a run folder, the lock, `logs/doctor.json` and the list of platforms to test, or with an early
stop (`steps/8-9-report.md`, "Early stops").

## Places

- `<repo>`: the main checkout, also when you are called from a linked worktree (e.g. `.claude/worktrees/…`):
  `git worktree list --porcelain | sed -n '1s/^worktree //p'`. Config, app map, runs and state are shared from there.
- `<repo>/.device-test/`: `config.json` (`references/config-schema.json`), `app-map.json`
  (`references/app-map-schema.json`), `known-issues.md`, `runs/`.
- `<run>` = `<repo>/.device-test/runs/<run-id>`, always used as an absolute path. Holds `plan.md`, `flows/`, `junit/`,
  `artifacts/`, `logs/`, `summary.json`, `timings.json`, `report.json`, `report.md`. Local only.
- `<run-id>`: `pr<N>-<sha7>`, `<branch>-<sha7>` or `wt-<snapshot sha7>` (slashes → `-`). If that folder exists:
  `<run-id>-<n>`, the lowest free n = 2, 3, …; never rename or reuse an existing folder. The folder, `run.lock` and
  report.json use the same id.
- `<state>` = `<cache>/device-test/<repo-name>-<hash>`: this repo's local state. `<cache>` is `$XDG_CACHE_HOME` or
  `~/.cache` on macOS and Linux, `%LOCALAPPDATA%` on Windows. `<repo-name>` is the basename of `<repo>`, `<hash>` that
  path (one line) through `git hash-object --stdin | cut -c1-8`. Create it if it is missing. Holds `worktree/`,
  `run.lock`, `preflight.tsv`, `deps-key`, `prebuild-<platform>.json`; ignore other files.
- `<config>/device-test/trust.json`: `{"<origin remote URL>": "ask"|"members"|"all"}`. `<config>` is `$XDG_CONFIG_HOME`
  or `~/.config` on macOS and Linux, `%APPDATA%` on Windows.
- Trust is never read from the repo: a PR can change committed files, including `.device-test/config.json`.
- Add `.device-test/runs/` to `.git/info/exclude`.
- Ask the user once whether to commit `config.json`, `app-map.json` and `known-issues.md`. Recommended: the team shares them.

## 0. Trust gate

It runs on every run and for every new head SHA; nothing about it is ever cached. Running a PR means executing its code
here: the emulator, simulator and builds all run natively, with no sandbox.

**a. Start time.** Print `date -u +%Y-%m-%dT%H:%M:%SZ` and keep it as `<T0>`.

**b. Facts** (nothing here runs PR code; verified with gh 2.92):
- PR: `gh pr view <n> --json number,url,title,body,author,isCrossRepository,headRefName,headRefOid,baseRefOid,files`. The run-id comes from `headRefOid`. Read build-time files without checking out: `gh pr diff <n>`.
- Branch: head `git rev-parse <branch>`, base `git merge-base origin/HEAD <branch>`, files `git diff --name-status <base> <branch>`. No `gh` calls.
- Working tree: `node <skill>/scripts/snapshot.mjs --repo <the checkout you were called from>` (add `--base <rev>` when the caller names one). It commits HEAD plus staged, unstaged and untracked files to an unreferenced commit, without touching the user's files, index, branch or stash, and prints `sha`, `head`, `base`, `branch`, `dirty`, `files` (the diff to test) and `untracked`.
  - If it prints `error`, stop there and show it: never start a run without a `sha`.
  - `sha` is the head SHA everywhere below and `tested_sha`; `base` is `base_sha`. So installs, prebuild checks and builds see the uncommitted changes.
  - If `untracked` lists what looks like a credential file, name it and ask before going on; nobody can answer → stop with `inconclusive`.
  - Report: `target` = `{"type": "working-tree", "branch", "dirty", "head_sha": <head>}`, trust `own`.
  - Stale check later: the same content on the same HEAD gives the same SHA, so run it again and compare with `tested_sha`.

**c. Lock and run folder.** Take the lock before writing anything, and release it at every exit, early stops included.
`run.lock` is `{"run_id","started_at","state"}`. If it says `"state": "running"` and `started_at` is less than
2 × `budgetMinutes` (+ 30 min for a cold build) ago, stop: another run is active. Otherwise overwrite it with your
run-id, the current UTC time (ISO 8601) and `"state": "running"`. Release it by rewriting `"state": "released"` (step 9
does it; never delete the file). If you take over a lock that still says `running`, first run
`node <skill>/scripts/services.mjs stop <that run>`: it only stops processes that run really started.

**d. Classify the change's author:**
- `own`: the user's own branch or `--working-tree`;
- `member`: `gh api repos/{owner}/{repo}/pulls/<n> --jq .author_association` is OWNER, MEMBER or COLLABORATOR and the PR is not from a fork;
- `untrusted`: anything else, including any fork (`isCrossRepository` is `true`).

**e. Decide** by the level for `git remote get-url origin` in `trust.json` (default `ask`):
- `ask`: before any non-`own` PR, ask the user. Show the author, whether it is a fork, and the touched files that execute at build or install time (package.json scripts, .npmrc, Gradle files, Podfile, podspecs, Expo config plugins, app.config.*, babel or metro config, any script those call). These are `trust.build_time_files`; native sources that are only compiled (Kotlin, Swift) are not.
- `members`: run `own` and `member` PRs without asking. Ask for `untrusted`.
- `all`: never ask. Warn once when this level is set.

When the user says "don't ask again for this repo", write `members` to `trust.json`. Write `all` only if they explicitly include forks.

Record `trust.decision`: `auto` when the level let the run go ahead without a question, `approved`/`declined` after asking, `no_answer` when nobody could answer. After a no or no answer: early stop `stopped_at_trust_gate`. Do not fetch, check out, install or build.

For `untrusted` PRs that the user approves, pass no secrets and no env file unless the user adds `--with-secrets`, and warn that build scripts can read them. Every PR process then runs without the secret env vars (`--untrusted` and `--strip-secrets` in the commands of step 4; by hand: `env -u NAME … <cmd>`, Windows `Remove-Item Env:NAME`). `trust.with_secrets` records whether secrets reached PR code (true by default for `own`/`member`). For unknown contributors, suggest CI as the safer path: GitHub runs fork PRs on isolated runners without secrets.

**f. Mark it:** `node <skill>/scripts/report.mjs mark <run> preflight=start@<T0> trust_gate=start@<T0> trust_gate=end`.

## 1. Preflight

**a. Is there anything to run?** Give each changed file one category (if several fit, the first in this list):
`native`, `config/deps`, `navigation`, `state/logic`, `backend`, `ui`, `non-runtime` (docs, tests, CI config, markdown).
If everything is `non-runtime`, stop early with `skipped_no_runtime_changes`: no fetch, checkout, install, build or boot.

**b. Fetch the head once** (`git fetch origin pull/<n>/head`; it runs no PR code), so its lockfiles can be read.

**c. Toolchain:** `<skill>/scripts/doctor.sh --cache <state>/preflight.tsv --repo <repo> --rev <head sha> --app-root <appRoot> > <run>/logs/doctor.json` (macOS, Linux; create `<run>/logs` first; without a config leave `--app-root` out) or `<skill>/scripts/doctor.ps1` (Windows, no cache). On a cache hit it skips the slow toolchain probes but still checks Xcode against the Expo SDK's minimum, devices, simulators, the Mac keyboard layout and the DerivedData volume live. Output (real, macOS):

```json
{"os":"macos",
 "android":{"status":"ready","sdk":"/Users/me/Library/Android/sdk","adb":"35.0.2","emulator":true,"avds":["Medium_Phone_API_35"],"devices":[],"missing":[],"hints":[]},
 "ios":{"status":"ready","xcode":"26.0.1","simulators":[{"name":"iPhone 16","udid":"E09A…","runtime":"iOS 18.3","state":"Shutdown"}],"host_keyboard":"U.S.","missing":[],"hints":[]},
 "maestro":"2.10.0","java":"17.0.17","node":"24.18.0","gh":{"installed":true,"authenticated":true},
 "host":{"cpus":8,"memory_gb":16,"parallel":{"ok":true,"reason":"8 CPU cores >= 8 and 16 GB RAM >= 16 GB","min_cpus":8,"min_memory_gb":16}},
 "cache":{"hit":true,"key":"31d8e20f…","file":"…/preflight.tsv"}}
```

**d. Platforms** = requested ∩ `status: "ready"`. Pass doctor's `hints` on to the user; an iOS hint about the Mac keyboard layout means typed text may be garbled (record it in `setup_hints`). iOS is `unavailable` on Windows and Linux; say so plainly. If no requested platform is ready: early stop `runtime_unavailable`, copy `missing`/`hints` into `platforms[]` and `setup_hints`, and point to `references/setup.md` for this OS. `host.parallel.ok` decides in step 4 whether both platforms run at once.

**e. Setup:** without `.device-test/config.json`, or with `--setup`, do `steps/2-3-setup.md` now.

**f. Build inputs besides the commit:** `node <skill>/scripts/build-inputs.mjs check --config <repo>/.device-test/config.json --repo <repo>`. With `ok: false`, name the missing env vars and files and ask; if nobody can answer, report `inconclusive` and stop. A build without them can succeed and still give a broken app.

Next: `steps/4-build.md`.
