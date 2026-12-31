# Step 6: run

Order: the recorded run (a), repeats (b), other conditions (c), release build (d), the old code last (e), because after
it the worktree and the device hold another version. Judge failures with `steps/7-judge.md`.

**Hands off the device while a pipeline runs**: no taps, no `adb input`, no `ui-snapshot`. A dialog that blocks a flow
fails it, and the repeat shows whether it was transient. Between pipelines you may dismiss a system dialog; record each
action (UTC time, command, why) in `<run>/logs/manual-actions.log` and in `observations[]`.

## a. Hand the flows over

Write the list of flow files, one per line, relative to `<run>/flows/`, to `run.tmp`, then `mv` it to `run.txt`, so no
pipeline reads half a list. Then `node <skill>/scripts/report.mjs mark <run> plan=end` and wait:
`node <skill>/scripts/report.mjs wait <run>`. It returns when every started pipeline is done, after at most 20 minutes.
Run it in the background if your shell tool stops long commands (Claude Code: after 10 minutes at most), or repeat it
with `--timeout 540`.

Before each Maestro run `run-platform.sh` closes an ANR or crash dialog that is already on screen (summary.json
`notes`); for the run it hides new ones (ANRs land in `logs/android/anr.log`, crashes in `crash.log`). A flow without a
`draft:` line that fails is repeated once by itself, alone and unchanged.

## b. Repeat what failed

`node <skill>/scripts/report.mjs build <run>`, then read each failure of a `draft:` flow (`steps/7-judge.md`, "Results"):
- a mistake in the flow → fix the file in place;
- anything else → leave it unchanged: it needs the identical rerun. Never report `app_bug` without that rerun.

Put all fixed and all unchanged flows into ONE call, so login runs once:

```sh
<skill>/scripts/run-platform.sh --platform android --device <serial> --app-id <android.appId> --run <run> \
  --session <run>/flows/subflows/session.yaml --secrets <auth.secrets, comma-separated> \
  --tag attempt2 <run>/flows/a.yaml <run>/flows/b.yaml
```

A call lasts one login plus the flows. If that can be longer than your shell tool allows, start it with `nohup … &` and
wait with `node <skill>/scripts/report.mjs wait <run> --platforms android --tag attempt2`.

`report.mjs build <run>` then compares the flows' content: failed and then passed unchanged = `flaky`; passed after a
fix = `test_bug`, result `passed`; failed twice unchanged = a candidate for `app_bug`. A flow mistake gets at most two
more fixes (`--tag attempt3`, `attempt4`). `attempts` counts every run of the scenario. With one platform after the other,
the second one starts with the fixed flows.

## c. Other conditions

For the conditions planned in step 5, with flows that pass by now or that only make sense there: the same call with `--settings large-text` (or
`dark`, `reduced-motion`, `dark,large-text`) instead of `--tag`. The script sets them, restarts the app, repeats a
failed flow once and puts the device back. Keep `--session`. Results are scenarios of their own, `<id>@large-text`.
After fixing a flow there, repeat the call with `--tag large-text-2` added: it counts as the next attempt.

- A failure only there is a real finding for the people who use that setting when they cannot finish the action or cannot read what the oracle asks for. Say the condition in the title.
- With large text everything moves down. A check that fails only because its element is now below the edge of the screen is a flow mistake (add `scrollUntilVisible`), not a finding.
- Assertions do not see clipped text or poor contrast. For `dark` and `large-text`, look at no more than two of the run's screenshots, scaled down first (`sips -Z 900 <png> --out <copy>` on macOS). What you see there is an observation, not a verdict.
- Locale: no switch in the script. Set it by hand between pipelines, log it, and restore it.

## d. Release build (`--release`, or when the user agrees)

Debug builds run other timing, show LogBox and load JS from Metro. Repeat only crash, race and animation scenarios:
the same call with `--cwd <state>/worktree --variant release --build "$(node -p 'require("<run>/logs/checkout.json").release_build.android')"` instead of `--tag`. Results are `<id>@release`.

- No `releaseBuild` in the config: propose one (`references/project-types.md`, "Release builds") and ask; nobody can answer → list it in `not_tested[]`.
- A dev-only login shortcut does not exist there: the session flow must sign in through the UI.
- Without `--release`: when the change fixes a crash, a race or an animation, say in the chat summary that only the debug build was checked.

## e. The old code (`--baseline`)

Run on `base_sha` only:
- scenarios that failed twice on the new code, when what they check existed before the change (did this change break it?);
- flows with a `fixes:` line that passed (do they fail without the fix?).

Not flows for screens or elements the change adds: they fail there for that reason alone. No `base_sha`: skip and say so.

```sh
node <skill>/scripts/services.mjs stop <run> --keep-device
node <skill>/scripts/checkout.mjs <base_sha> … as in step 4, --log <run>/logs/install-base.log > <run>/logs/checkout-base.json
node <skill>/scripts/services.mjs start <run> … as in step 4
<skill>/scripts/run-platform.sh … as in b, without --tag: --baseline --cwd <state>/worktree \
  --build "$(node -p 'require("<run>/logs/checkout-base.json").build.android')" <run>/flows/a.yaml
```

- A scenario that failed, or a fix that shows, only under a condition: add the same `--settings` (or `--variant`), so the old code runs under it too.
- The old app must not start on data the new one wrote: the session flow needs `clearState: true`, else clear the app before this build (`adb -s <serial> shell pm clear <appId>`, iOS `xcrun simctl uninstall <udid> <appId>`).
- `report.mjs build <run>` fills `scenarios[].baseline`:

  | New code | Old code | `baseline` | Meaning |
  |---|---|---|---|
  | fails | passes | `regression` | this change broke it |
  | fails | fails the same way | `pre-existing` | the bug is older than this change |
  | passes | fails | `fix_proven` | the flow shows the bug, and the change fixes it |
  | passes | passes | `fix_not_proven` | the flow does not show the bug: it proves nothing about the fix |
  | – | only sometimes, differently, or not run | `unclear` | read `baseline_detail` |

- **Read `baseline_detail.actual`.** The failure on the old code must be the check that shows the bug, not an earlier step or a login problem. Otherwise it is `unclear`.
- **One crash fails the flows after it.** An error screen left by a flow stays for the next one. The solo repeat starts after a fresh login: go by its result and message. A flow that failed only in the first pass, behind someone else's error screen, did not fail.
- **An expectation about the log** ("no `addViewAt` in the log") is not part of a flow's result. Search the `device_log` of every attempt on both versions, set `baseline` yourself, and put the counts into `baseline_detail.note`.
- **A race** may show on the old code only sometimes. When at least one failure there is the bug itself (its message on screen or in the log) and the new code passed all its repeats, that is as much proof as a race allows: set `fix_proven` and give the counts ("old code: 1 of 2 runs, new code: 0 of 1").
- `fix_not_proven` or `unclear`: improve the flow once (check what the user saw; for a race put the trigger into a `repeat`), run it here with `--baseline --tag base-2`, and when it now fails, go back to the new code (the same commands with the head SHA) and run it there with `--tag attempt3`. Still no failure on the old code → the fix is unproven, and the run is `inconclusive`.
- `warnings` in the output of `report.mjs build` name runs on a wrong commit. Take them seriously.
- Without `--baseline`: when a scenario failed or the change is a fix, say in the chat summary that the old code was not checked.

## Resuming after a pause

A pipeline gives up when `run.txt` does not appear within 40 minutes (or its `--timeout`): summary status `not_run`,
note `no flow list after …`. Continue the same run while `tested_sha` is still the target's SHA; otherwise finish it as
`inconclusive` and start a new one.
1. Rewrite `run.lock` with the current time. Check Metro (`/status`) and the backend; if they are gone, run `services.mjs stop <run> --keep-device`, then `services.mjs start` again.
2. Check the device. Idle for more than 2 hours and started by this run → stop it (`adb -s <serial> emu kill`, `xcrun simctl shutdown <udid>`) and boot it again into `logs/boot-<platform>.json`: an idle emulator comes back with "System UI isn't responding". Otherwise leave that file alone: its `started: true` tells cleanup what to shut down.
3. Start the same pipeline command again. Its build is incremental, and it replaces the old summary.
4. Record the pause in `observations[]`.
