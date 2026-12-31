# Steps 8–9: report, save, clean up

## 8. Report

1. `node <skill>/scripts/report.mjs build <run>` writes `report.draft.json`: platforms, one scenario per platform, condition and flow with all its attempts merged, baseline labels, `promotable_flows`, `prune_candidates`.
2. Write `<run>/report.json`: start from the draft, check every prefilled field, and add the judgments (status, status_reason, class, expected, actual, findings, observations and the rest below). Do it right after reading the results: the first build that finds report.json marks the end of the run.
3. `node <skill>/scripts/report.mjs build <run>` again: it renders report.md (findings and verdict from report.json, results per platform, timings, ports, repro commands) and sets `duration_seconds` and `timings`. Repeat it after every change to report.json.
4. `node <skill>/scripts/validate-json.mjs <skill>/references/report-schema.json <run>/report.json` must print `"errors": []`.

`status`, decided in this order:
1. `stopped_at_trust_gate`: step 0 declined or unanswered.
2. `skipped_no_runtime_changes`: step 1 found nothing runtime-relevant.
3. `runtime_unavailable`: no requested platform ready.
4. `failed`: any `blocker` or `major` finding of class `app_bug` or `build` (a confirmed app bug, a PR-caused build failure, a crash). `env` findings never make a run `failed`, nor does a bug labelled `pre-existing` that the change does not claim to fix.
5. `inconclusive`: some planned scenario has no verdict (unresolved `test_bug`, `env` failure on a tested platform, budget exhausted) and nothing failed; or the diff changes behavior and no scenario had an oracle other than `code_structure` (say "structural checks only" in `status_reason`); or `--baseline` ran and a flow with a `fixes:` line is not `fix_proven`.
6. `passed`: every scenario is `passed`, `flaky`, `outdated_flow` (with a passing updated flow), or `failed` as a `pre-existing` bug that the change does not claim to fix; name that bug in `status_reason`.

Fields:
- Run: `run_id`, `status_reason`, `target` (for PRs `branch` = `headRefName`; working tree: step 0), `focus`, `started_at` (UTC, when the lock was taken), `duration_seconds` (set by the build), `tested_sha`, `base_sha`, `carried_from` (always null), `verified_by` (`independent`, or `same_session` when this session wrote the change: rule 12).
- `backend`: configured mode; `url` = the base URL as the host sees it, the health URL's origin, null if nothing was started; when the platforms reach it through different hosts, also `urls: {"android": "http://10.0.2.2:<port>", "ios": "http://localhost:<port>"}`.
- `trust`: classification, level, fork, decision, with_secrets, build_time_files.
- `platforms[]`: status, device, `build_mode` (`full` when it was built), build_seconds, smoke, missing/hints when unavailable. `changed_files[]`: path, category, areas.
- `scenarios[]`: id, area, title, platform, `variant`, covers, oracle, `auth`, preconditions, result, class, attempts, `baseline`, `baseline_detail`, expected, actual, flow, evidence, repro. The id is `<platform>-<flow file stem>[@<condition>]` as in the draft and plan.md (a `retry-of` copy keeps the id of the flow it replaces); `flow` and `evidence` paths are relative to the run directory; `repro` is a complete command with absolute paths that runs from any directory (secrets as `"$NAME"`), assuming the run's Metro and backend are up.
- `findings[]`: severity, class `app_bug`|`build`|`env`, title, evidence, suspected cause as a hypothesis.
- `observations[]`, `open_questions[]`, `not_tested[]` (including files that match no app-map area), `auth_coverage` (which parts of login were exercised for real and which were stubbed, e.g. "OAuth provider page not tested"), `outdated_flows[]`, `setup_hints[]`.
- `promotable_flows[]`: from the draft, keep only the flows worth running again on later changes. `known_issue_proposals[]`: step 7. `prune_candidates[]`: set by the build.

**Chat summary**, at most 10 lines, in the user's language: status, pass/fail/flaky counts, each blocker in one line, what was not tested, open questions, the report path. Add what applies: "the old code was not checked", "debug build only", "checked by the session that wrote the code". Post a PR comment only if the user explicitly asks.

### Early stops

No `plan.md`. Fill `changed_files[]` from the facts of step 0; `trust.with_secrets: false`, because no PR code ran. Each requested platform (`--platform`, else config `platforms`, else both) gets the status below, the others `not_requested`, all with `build_mode: "none"`, `smoke: "not_run"`, `device: null`:

| Status | Requested platforms | `tested_sha` | Head fetched | Head checked out |
|---|---|---|---|---|
| `stopped_at_trust_gate` | `skipped` | `null` | no | no |
| `skipped_no_runtime_changes` | `skipped` | the head SHA (`headRefOid`; branch: `git rev-parse <branch>`; working tree: snapshot `sha`) | no | no |
| `runtime_unavailable` | `unavailable`, with doctor's `missing`/`hints` | `null` | yes (step 1, for doctor) | no |

Still mark the phases that ran (`report.mjs mark <run> preflight=start@<T0> trust_gate=start@<T0> trust_gate=end` unless that is done, then `preflight=end`) and run `report.mjs build <run>` after writing report.json: every run gets `timings.json` and report.md. Then release the lock (step 9).

## 9. Save and clean up

**Clean up first:** `node <skill>/scripts/services.mjs stop <run> --lock <state>/run.lock` (add `--keep-device` when asked). It stops the Metro and backend this run started and checks their ports are free, removes the `adb reverse` rules a pipeline added, shuts down devices whose `logs/boot-<platform>.json` says `started: true`, and releases the lock. On early stops it only releases the lock. Restore a locale you changed, and stop any `logcat`/`log stream` you started by hand. Keep the worktree, so the caches survive.

**Then ask one question**, with short names, not ids: what to keep for later runs, and which old runs to delete.
- `node <skill>/scripts/remember.mjs list --repo <repo>` lists failure patterns and passed flows that nobody saved yet, from this and earlier runs, and the login flow (`session.id`). After a yes: `node <skill>/scripts/remember.mjs save <ids the user agreed to> --repo <repo>` (add `--checkout <dir>` when the user works in a linked worktree). It writes `.device-test/known-issues.md`, copies the flows into `flowsDir` and lists them in the app map; it never overwrites a file. Offer the login flow together with flows that need it. The files are the user's to commit.
- `prune_candidates` in report.json: run folders beyond `keepRuns`, oldest first. After a yes delete only them, only under `.device-test/runs/`. Save first: deleted runs take their unsaved flows with them.

Nobody can answer (rule 11): save and delete nothing; the report lists both.
