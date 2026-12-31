# Step 7: judge

## Results

`node <skill>/scripts/report.mjs build <run>`, then read `<run>/summary.json` through
`jq '.platforms[] | {platform, tag, status, counts, session, flows: [.flows[] | {name, status, failure_message}]}'`
and the prefilled `<run>/report.draft.json`. Open per-flow artifacts only for failed flows: each failed attempt lists its
`screenshot`, `hierarchy`, `log` and `device_log`. Read log tails, never whole logs. The scripts already collected the
Android crash log (since the run started) or the iOS errors and faults of the app's process; you add the Metro log tail
(JS errors, LogBox). Read step statuses with
`jq -c '[.[] | {c: (.command | keys[0]), s: .metadata.status}]' commands.json`, never the raw file. Copied repo flows
keep their `name:`, so artifact paths may contain spaces: quote them.

**Look at the app in this order**, and climb only as far as the question needs; screenshots cost the most:
1. Maestro's assertions and failure message.
2. The filtered hierarchy: `node <skill>/scripts/ui-snapshot.mjs --input <hierarchy file>` for a failed step, `--device <id>` live.
3. A screenshot, scaled down first (`sips -Z 900 <png> --out <copy>` on macOS), only for what the steps above don't explain, or for content with no hierarchy (canvas, maps, video, some WebViews).

Every screenshot stays on disk as evidence for humans. Saving costs nothing; looking costs tokens.

## Platform status

- `build_failed` (with the log tail): a finding (`class: "build"`, severity blocker), unless it is an environment problem (`references/failure-patterns.md`). That platform stops.
- **Smoke** = the session flow, repeated once alone if it fails (`session.smoke`): `passed`; `passed_on_retry` (record `platforms[].smoke: "passed"` and an observation with the first failure's cause; the platform goes on); `failed_twice` (record `"failed"`; summary status `smoke_failed`, no flow ran for a verdict: its scenarios are `not_run` with attempts 0; class `app_bug` if the change's code crashes, else `env`).

## Classes

Check `references/failure-patterns.md` and `.device-test/known-issues.md` first. `result` comes from the last attempt;
`class` records the diagnosis of any failure on the way (e.g. `test_bug` with `result: "passed"`), else null. The draft
prefills both from the attempts; you decide.

**The recorded attempts decide the class, not your reading of the code.** What the code suggests is a hypothesis: write it
into `actual` and `observations[]`.

- `app_bug`: the app behaves wrongly against the oracle, and the identical rerun fails the same way. `result: "failed"`, `attempts` at least 2, plus a finding.
- `flaky`: it failed, then passed on the identical rerun. `result: "flaky"`, also when the code seems to explain the failure (cold cache, first launch, a short timeout). Put the suspected cause into `actual` and into an entry in `observations[]`, with whether users could hit it; when no oracle defines the expected latency or state, add an open question. It is not a finding.
- **Depends on state, not chance:** only when you reproduced the trigger: a flow of its own, with all steps from launch, that failed twice. That flow is a separate scenario: `app_bug` with an oracle; without one `not_run`, plus an open question, and the run is `inconclusive`, not `passed`. Without such a flow, or when it passes once, the failure stays `flaky`.
- `test_bug`: a bad selector or timing in your flow. Fix the flow, never the app. Only the final attempt counts; if it still fails, the scenario is `not_run` and listed in `not_tested`.
- `env`: device, build, backend, or tooling. A device or tool quirk with a flow workaround (system dialog, `hideKeyboard`) is a `test_bug`; when no workaround works within the attempts, the scenario is `not_run` with class `env`. Environment problems go to `observations[]`/`setup_hints[]`, not `findings[]`, unless they block a whole platform (then a finding with class `env`, severity `blocker`, and the run is `inconclusive`). Scenarios planned for a platform that never ran are `not_run` (attempts 0) and also listed in `not_tested[]`.
- `outdated_flow`: an existing repo flow fails where the change intentionally altered the UI or behavior (renamed button, new step), and the oracle confirms it. Not a bug. Do not edit the flow in the repo. Put an updated version, with a new file name and `name:`, in `<run>/flows/updated/` (reference subflows as `../subflows/…`), run it, and list it once per repo flow in `outdated_flows[]`. The old flow's scenario has `result` and `class` `outdated_flow` (after its identical rerun, which rules out a flake); the updated flow is a separate scenario that carries pass/fail. Never give it a `retry-of` line.

Process death: a React Native app normally starts again at its first screen. Expect no crash, still signed in, saved data
there. Whether it should return to the same screen or keep a draft is an open question unless an oracle says so.

## Findings

- Severity: `blocker` = a crash, a build failure, or a stated acceptance criterion of the change fails; `major` = wrong behavior elsewhere in a touched area; `minor` = cosmetic or copy issues.
- The suspected cause is a hypothesis with a location, not a fix.
- With `--baseline`: a `pre-existing` bug is reported, but does not make the run `failed`, unless it is what the change claims to fix. Say in the title that it is older.

## New failure patterns

When you diagnose a pattern that is in neither library, put an entry into `known_issue_proposals[]`; step 9 asks whether
to save it. One string per entry, in this form:

```md
### Button hidden behind keyboard
- Symptom: tapOn fails; the element is visible in the screenshot under the keyboard
- Class: test_bug
- Fix: `hideKeyboard` before the tap
- Seen: pr123 (2026-11-20)
```

## Secrets in artifacts

No secret value may remain anywhere in the run directory. Maestro writes resolved values (`-e` secrets, typed passwords)
in clear text into `commands.json` and `logs/maestro.log`. `run-platform.sh` redacts its output before writing
summary.json, and `report.mjs build` sweeps the whole run directory for the pipelines' `--secrets`, the config's
`auth.secrets` and its own `--secrets`. Both exit 1 with a JSON `error`, and run or write nothing, when one of those
names has no value in the environment: load the env file and repeat. A file that cannot be swept is an error too: the
others are swept, `error` names it, and there is no report until `build` can sweep it. The sweeps replace each value, also as JSON, XML
and URLs write it, case-insensitively with `[REDACTED:NAME]` (shorter than 4 characters: only in its own letter case); a
flow that still contained a value then no longer runs as written. What you ran by hand (exploration), redact right after:
`node <skill>/scripts/report.mjs redact --secrets <names> <files or folders>` (prints counts, never a value).

Next: `steps/8-9-report.md`.
