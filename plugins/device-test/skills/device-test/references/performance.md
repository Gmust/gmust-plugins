# Performance

A run saves wall-clock time in five ways: the builds start right after checkout and run while the flows are planned,
Android and iOS then test at the same time, flows do not wait for things that are not there, the run/report/cleanup
glue is scripted, and new flows are not tried out before their recorded run (v1.4). Measurements are from the eval machine (macOS, 8 cores, 16 GB, Maestro 2.10.0,
Android emulator API 34, iPhone 16 simulator iOS 18.3.1, a small Expo SDK 54 test app).

## Where v1 spent its time

A v1 eval run with three scenarios per platform took 645 s: trust gate to flows 116 s, Android build + install ~16 s
and Maestro 181 s, iOS build + install ~83 s and Maestro 159 s, logs/redaction/report 88 s, all in sequence. Inside
Maestro (53 flows over all evals, ~930 s of commands): ~245 s waiting for an absent "Open in …" dialog (~7 s per
flow), ~196 s in failed checks waiting for their timeout (17 s each), ~170 s in taps (2.5–3 s each).

## Pipeline and critical path

```
trust gate → doctor (cache) → checkout.mjs ───────┬─ services.mjs start (Metro, backend)
                                                   ├─ run-platform android: build/install + prewarm ┐ wait for
                                                   ├─ run-platform ios:     build/install + prewarm ┘ flows/run.txt
                                                   └─ agent: plan, write + check flows → run.txt ──→ both: Maestro
report.mjs wait → repeats, conditions, old code → report.json → report.mjs build (end mark) → services.mjs stop
```

Four real runs on a mid-size Expo app (SDK 55, one Android emulator, 2026-12, 20–37 min each): the first build took
200 s, later ones 17–31 s; the pipelines waited 288–914 s for the flows. In two runs flows that later passed unchanged
had been tried out first: 227 s of 1389 s and 413 s of 1574 s for nothing. Hence: hand the flows over untried, repeat
only what failed, in one call with one login.

The critical path is preflight + max(planning, slowest build) + slowest platform's Maestro and logs + report. Measured with the
scripts on a 3-scenario run, low host load, 90 s of simulated planning: builds 10 s (Android) and 19 s (iOS), both
hidden inside planning (pipelines then idled 80–89 s for the flows); Maestro 92 s (Android) and 69 s (iOS) with 68 s
of overlap; preflight and report without agent thinking under 3 s each; 197 s from trust gate to cleanup. Add the
agent's own time (in the first v1.1 eval: trust gate 19 s, preflight 60 s, planning 99 s, report (then called finish) 118 s) and such a run
lands near 300–400 s.

## Both platforms at once

- One `scripts/run-platform.sh` per platform, started together (`steps/4-build.md`). Each has its own Maestro process
  (`--device <id>`), log directory `logs/<platform>/`, junit file `junit/<platform>.xml` and artifacts
  `artifacts/<platform>/`, and redacts only its own files, so one platform never writes into the other's output.
  A build failure, crash or timeout (`--timeout`, default 1200 s per build, flow wait or Maestro run) ends only that
  platform.
- One Metro and one backend serve both platforms (`scripts/services.mjs start`, pids in `logs/services.json`; the
  Android emulator reaches them through `adb reverse` or `10.0.2.2`, the iOS simulator through `localhost`). Maestro's
  iOS driver (XCTest runner) listens on a new localhost port for each Maestro process; Android's on-device driver is
  reached through the adb server (5037). `run-platform.sh` samples the Maestro process's localhost connections with
  `lsof`, and `report.md` lists Metro, backend and driver ports per platform, plus counts of "address already in use"
  and driver connection errors found in the logs.
- Evidence of parallelism: the Android and iOS `maestro` phases in `timings.json` overlap
  (`overlap.android_ios_maestro_seconds` > 0).
- Cost: the platforms compete for CPU and RAM. Under heavy host load (load average 10–20, 11 GB swap) the first
  Android cold start of a debug build took 31 s with iOS running, against 10 s alone; at low load the whole Android
  session flow took a few seconds. Android also showed a "System UI isn't responding" dialog under that load, which
  blocked flows until `run-platform.sh` started hiding error dialogs (below).

### Capacity threshold and sequential mode

`doctor.sh` reports `host.cpus`, `host.memory_gb` (macOS `sysctl hw.ncpu hw.memsize`; Linux `nproc`,
`/proc/meminfo`) and `host.parallel.ok`: true when both platforms are ready and the machine has at least 8 CPU cores
and 16 GB of RAM (an emulator ~2–5 GB, a simulator ~1.5 GB, Gradle and xcodebuild, two Maestro JVMs). Override with
`DEVICE_TEST_PARALLEL_MIN_CPUS` / `DEVICE_TEST_PARALLEL_MIN_MEMORY_GB`. When it is false, or the user passes
`--sequential`, the skill runs the two pipelines one after the other and records why with
`report.mjs mark <run> --mode sequential --reason "<reason>"`; `report.md` shows the mode and the reason.

### Device settings for the run

`run-platform.sh` reads, sets and restores (also on early exit) these settings, logging all values before/during/after in
`logs/<platform>/run.log` and summary.json `device_settings`:
- `--settings dark`: Android `cmd uimode night`, iOS `simctl ui appearance`. `large-text`: Android `font_scale` 1.3, iOS
  `content_size` extra-extra-extra-large. When the current value cannot be read, or the device does not take the new
  one, the script stops with an error instead of testing the wrong thing. It stops the app after the change
  (`--app-id`), because a running app may keep the old text size and motion setting;
- `window_animation_scale`, `transition_animation_scale`, `animator_duration_scale` → 0 only with `--settings
  reduced-motion` or `--animations off`
  (an unset key is restored with `settings delete`). Up to v1.3 this was always on. It saved no measurable tap time
  (troubleshooting.md, "Slow taps") and put React Native apps into reduced motion, which is not what most users see;
- `hide_error_dialogs` → 1: ANR and crash dialogs are not shown. Verified on the emulator: an app frozen with
  `kill -STOP` and tapped showed "… isn't responding" with the default and no dialog with 1, while `am_anr` was still
  logged. `run-platform.sh` copies `am_anr` events to `logs/android/anr.log`; crashes still land in `crash.log`.

## Scripts

- `checkout.mjs`: worktree at a commit, local files, frozen install, prebuild decision, build commands.
- `run-platform.sh` (`.ps1` on Windows, untested): optional `--build` (after success `logs/<platform>/installed-sha`
  holds the commit that is on the device) and `--prewarm`, then waits for `--flows-from <run>/flows/run.txt`; the session flow (`--session`, the base run and the
  smoke check, retried once alone if it fails) and every flow in one Maestro process; one solo retry per failed flow
  (after the session when the flow does not call it); device logs; redaction; Android settings restored. Writes
  `logs/<platform>/summary.json`: per flow its status (`passed`, `passed_on_retry`, `failed_twice`, `failed`,
  `not_run`), content hash (with its subflows, without comments), duration, failure message, clean-state declaration,
  attempts with junit, artifacts, commands.json, and
  for failed attempts the screenshot, view hierarchy, Maestro log and device log; session runs and smoke; timing
  stats; ports; device settings; log error counts; the commit, and for `--settings`, `--variant` and `--baseline` runs
  the condition. Such runs write `summary-<tag>.json`.
- `services.mjs`: `start` (Metro, backend, pids), `stop` (process trees, ports, adb reverse rules a pipeline added,
  devices the run started, the lock). The rules from before the run come from the untagged Android pipeline's
  `summary.json` `adb_reverse_before`: a `--tag` pipeline starts later and would count the main pipeline's
  `tcp:<metro port>` as pre-existing.
- `report.mjs`: `mark` (agent phases), `summarize` and `redact` (called by run-platform), `wait` (until both summaries exist),
  `build` (final redaction sweep of the whole run directory, `<run>/summary.json`, `<run>/timings.json`, report.md with
  the findings and verdict rendered from report.json, report.json `duration_seconds` + `timings`, or
  `report.draft.json`). `build` redacts the names from the pipelines' summaries, the config's `auth.secrets`
  (`<run>/../../config.json`) and `--secrets`. `run-platform.sh` and `build` exit 1 with a JSON error, before running
  or writing anything, when one of those names has no value in the environment (env file not sourced): a missing
  value would otherwise leave its secret unredacted. All redaction (`run-platform.sh`, `build`, `ui-snapshot.mjs
  --secrets`) is case-insensitive for ASCII letters, so an upper-cased copy of an email in quoted PR text is caught; a
  value shorter than 4 characters is replaced only exactly, so it cannot wipe ordinary words.
- `report.mjs build`, draft (v1.2): one scenario per platform and flow. A flow's main run, its retry, `--tag` runs of
  the same file and a fixed copy declaring `# device-test retry-of: <flow file>` merge, attempts in order (untagged
  pipeline first, then tagged ones by start time); `flows/updated/` flows stay separate. v1.4: the content hashes decide
  `flaky` (failed, then passed unchanged) and `test_bug` (passed after a change); a condition is a scenario of its own
  (`<id>@<condition>`); `--baseline` runs fill `baseline` and `baseline_detail`; `warnings` name runs on a wrong commit. A copied repo flow (its path
  under `flows/` is a `flowsDir` flow listed in `app-map.json` or present in the repo) gets `area` (first app-map area
  whose `flows` lists it, else null plus an observation), `covers` (its `name:`), `oracle`
  `{source: existing_test, ref: <repo path>, structural: false}` and `auth` (`shortcut`: runs the session subflow;
  `real_ui`: `inputText` of a secret; else `none`) unless its `# device-test` lines set them.
- `report.mjs build`, old runs (v1.2): `prune_candidates` in the draft, report.json and report.md = the folders in
  `.device-test/runs/` beyond config `keepRuns` (default 20), oldest first by start time (report.json `started_at`,
  else the earliest timings.json mark, unknown first), then folder name; the current run always counts as kept. The
  script deletes nothing (step 9 asks).
- `remember.mjs`: `list` and `save` of failure patterns and flows from the run folders (step 5 and step 9).
- Value flags (v1.2): in every script a value flag with no value or with a value starting with `--` prints one
  `{"error": …}` line, exits 2 and writes nothing; `--timeout` and the port flags need a positive integer.
  `report.mjs mark --reason` takes any text (`--reason --sequential`).

## timings.json

```json
{"run_id": "pr42-…", "mode": "parallel", "mode_reason": null,
 "marks": {"preflight": {"start": "…", "end": "…"}, "trust_gate": {…}, "plan": {…}, "report": {"end": "…"}},
 "phases": [
   {"phase": "preflight", "platform": null, "start": "<ISO>", "end": "<ISO>", "seconds": 61.2, "includes": "trust gate, doctor, checkout, dependency install"},
   {"phase": "trust_gate", …}, {"phase": "plan", …, "includes": "… (overlaps the builds)"},
   {"phase": "build_install", "platform": "android", …}, {"phase": "wait_flows", "platform": "android", …},
   {"phase": "maestro", "platform": "android", "start": …, "end": …, "seconds": 92.3, "maestro_runs": 3, "junit_seconds": 75.6},
   {"phase": "logs", "platform": "android", "start": …, "end": …, "seconds": 2.4, "includes": "device logs, redaction of this platform's files (run-platform.sh)"},
   {"phase": "report", "platform": null, "start": "<last pipeline end>", "end": "<marks.report.end>", "seconds": 41.0,
    "includes": "reading summary.json, judgments, report.json, redaction sweep of the run directory, report build; …"}],
 "concurrency": "Phases are wall-clock intervals and may overlap …",
 "plan_build_overlap_seconds": {"android": 10.2, "ios": 19.3},
 "platforms": {"android": {"flows": 3, "median_tap_ms": 2564, "failed_check_ms": 5686, "junit_seconds": 75.6,
                           "session_runs": "1 base + 2 declared clean-state + 1 for retries = 4", "smoke": "passed",
                           "maestro_wall_seconds": 92.3, "null_reasons": {}}},
 "overlap": {"android_ios_maestro_seconds": 68.4},
 "preflight_cache": {"hit": true, "key": "…", "file": "…"},
 "redaction": {"secrets": ["TEST_USER_EMAIL", …], "files_checked": 97, "files_redacted": 0},
 "total": {"start": …, "end": "<marks.report.end>", "seconds": 196.9}}
```

Phases are wall-clock intervals with their own start and end, so concurrent phases overlap: `plan` (agent) overlaps
each platform's `build_install`, then the pipeline idles in `wait_flows` until the flow list exists; the platforms'
`maestro` phases overlap each other. Each pipeline ends with its `logs` phase (device logs and redaction of that
platform's files). The `report` phase runs from the end of the last pipeline (on an early stop: of the last agent
phase) to `marks.report.end`, which the first `report.mjs build` that finds report.json sets once; later rebuilds do
not move it (`report.mjs mark <run> report=end` moves it on purpose). `total`, and report.json `duration_seconds`, is
the first start to that mark; until it exists `total.seconds` is `null` with a reason. The sum of phase seconds is
larger than the total. Agent phases come from `report.mjs mark` (`<phase>=start|end[@ISO]`). Every value that cannot be derived is `null`
with a reason next to it (`reason`, `null_reasons`, `preflight_cache_reason`): an unmarked phase, an early stop with no
Maestro phase (`mode: "no platform ran"`), no commands.json, no taps. Platform stats come from Maestro's commands.json:
`median_tap_ms` over completed `tapOn*` commands, `failed_check_ms` = summed duration of failed leaf commands (not their
`runFlow` wrappers).

## Preflight cache

`doctor.sh --cache <cache>/…/preflight.tsv --repo <repo> --rev <head sha>`: the key is a hash of the Maestro, emulator,
Xcode, Java and Node versions, the SDK path, and the git blob ids of the lockfiles and package.json at the head SHA (an
unfetched SHA never matches). On a hit it reuses adb version, AVD list and gh status and says
`cache: {hit: true, key}`; devices, simulators, the Mac keyboard layout and the DerivedData volume are always checked
live, because they changed between v1 runs without any tool update. `checkout.mjs` skips the install when its own key
(`deps-key`: package manager, Node, lockfiles, package.json files, patches) matches the last successful one. The trust gate is never cached: it runs for every run and
every new head SHA, and `timings.json` shows its phase.

## Maestro wait facts (source: `maestro-orchestra/.../Orchestra.kt`, tag `cli-2.10.0`)

- `lookupTimeoutMs = 17000`, `optionalLookupTimeoutMs = 7000` (constructor defaults; the CLI's `MaestroCommandRunner`
  does not override them, and no flag or YAML field sets them).
- `runFlow`/`repeat`/`runScript` `when` conditions call `evaluateCondition` without a timeout, so `visible` waits up to
  7 s and there is no per-condition timeout. `platform` is checked first and returns at once.
- Every wait is `adjustedToLatestInteraction(t) = max(0, t - (now - time of the last UI action))`.
- `extendedWaitUntil` maps to an assert with `timeout` (17 s when omitted); `assertVisible` has no timeout field.
- Measured, iOS, dialog absent: `when: {platform: iOS, visible: 'Open in .*'}` right after `openLink` 7.2 s; the
  target-screen check first (maestro-patterns.md) 0.15–0.23 s per flow at low load and 0.40–0.53 s under heavy load, with both platforms running. Android: both
  steps skip in 1–65 ms. A failing `assertVisible`: 16.8–16.9 s in v1; a failing value check as `extendedWaitUntil`
  with `timeout: 3000`: 2.7–3.3 s (2.8–3.0 s at low load).
