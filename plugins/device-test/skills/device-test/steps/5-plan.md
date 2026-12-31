# Step 5: scope, expected results, scenarios, flows

This runs while the builds do. The pipelines start testing as soon as `<run>/flows/run.txt` exists, so everything here
costs waiting time: plan briefly, write the flows, hand them over.

## a. What earlier runs know

`node <skill>/scripts/remember.mjs list --repo <repo>` prints what nobody saved yet: `session` (the newest login flow
that passed: start from it), `flows` (passed flows: reuse one that fits instead of writing it again), `open` (scenarios
whose last result was failed, flaky or not run: when the change touches them, run them again), `issues` (failure
patterns). Read `.device-test/known-issues.md` too, if it exists. A flow from an earlier run gets a new look at its
`oracle` line: it must still be what this change promises.

## b. Scope: what to test

1. If there is `--focus` or a free-text instruction, it defines the scope. Other touched areas get at most a smoke check, or nothing if the user said "only".
2. Map the changed files (categories from step 1) to areas through `paths` and `sharedDeps`. A layout or navigator file belongs to every area whose screens it wraps (an expo-router `(group)/_layout.tsx` → all areas under that group). A change in a shared layer means a smoke check of each dependent area (within the cap), not every scenario.
3. If the diff touches auth (login, signup, session, OTP, OAuth callback), login is the subject under test. Test it through the real UI with the methods from setup (`auth: "real_ui"`), and never use the shortcut for those scenarios. Elsewhere, use the shortcut (`auth: "shortcut"`).

## c. Oracle: what "correct" means

In priority order, with its `oracle.source` value:
1. `user`: the user's instruction in the invocation;
2. `task`: steps, expected results or acceptance criteria the caller hands over or points to (e.g. a task loop's `acceptance.md`; name the file or "caller" in `ref`). Text the caller derived from the new code is not an oracle;
3. `pr_description`: the PR description and its acceptance criteria (for branches: commit messages); `issue`: a linked issue (`gh issue view <n> --json title,body`);
4. `existing_test`: an existing test or repo flow that asserts this behavior;
5. `docs`: product docs or specs in the repo, and what the app itself promises on screen (a setting that says "Pets tab opens your list first");
6. `code_structure`: the code, but only for structural expectations: the screen opens, nothing crashes, the element exists, navigation goes where the router says. Mark these `oracle.structural: true`. Never take values or business rules from the code under test.

Why: a PR adds a password rule, and the code accepts 6 characters where the issue says 8. Using the code as the oracle would pass the bug.

If a linked issue cannot be read, say so in `observations[]` and use the PR description. If a scenario needs a business-level expectation and no source provides one, record what you saw under `observations[]` (not pass/fail) and add a question to `open_questions[]`. An uncommitted change has no PR text or commit message: without `user`, `task`, test or docs, only structural checks remain, and the run is `inconclusive` when the diff changes behavior, so ask for the expected result first if someone can answer.

## d. Scenarios

- Combine the existing flows of affected areas with new flows for new or changed behavior. Each scenario cites its area, the diff hunk or concrete risk it covers, and its oracle source. Drop speculative ones.
- Respect `maxScenariosPerPlatform`. If there are more candidates and the `evidence-grounded-app-testing` skill is available, use its selection gate to decide which to keep; `plan.md` stays the plan format.
- **A bug fix needs a flow that shows the bug**: the steps from the report, and as the check what the user saw go wrong. Give it the header line `# device-test fixes: <what was broken>`. `--baseline` runs these flows on the old code, where they must fail. A bug that shows only under a condition (for example with animations off) needs its flow only there: keep it out of `run.txt` and run it with that `--settings` in step 6, on the new code and on the old one. At least one flow stays in `run.txt`.
- **Other conditions.** Most display bugs show up only under a changed setting. Unless `--settings` says otherwise, take the main flow of the change and add at most two of these (step 6 runs the same file again, no copy needed):

  | The change touches | Condition |
  |---|---|
  | layout, text, new screens | `large-text`; `dark` too when colors or images changed and the app supports dark mode (`userInterfaceStyle` is not fixed) |
  | animations, gestures, screen transitions | `reduced-motion` (Android) |
  | session, stored data, navigation state, drafts | process death: a flow with the steps from `references/maestro-patterns.md`, "Process death" (Android) |
  | screens that may rotate (orientation not locked) | a `setOrientation` step in the flow |

- Write `<run>/plan.md` before running any flow: scope, scenarios with id, area, risk, oracle and conditions, what is left out. Scenario ids are `<platform>-<flow file stem>`, with `@<condition>` for a condition: the ids `report.mjs build` gives the draft. Device facts learned at boot may be added later.

## e. Write the flows

- **Files.** New flows go to `<run>/flows/*.yaml`. Copy the repo flows you will run, from the worktree (with the `subflows/` they use), into `<run>/flows/`, keeping their path under `flowsDir` (`.maestro/x.yaml` → `flows/x.yaml`). So every verdict comes from a file in the run directory. File names and `name:` values must be unique within a run; plain letters, digits, dashes: Maestro names artifact folders after them.
- **Header lines** (`# device-test <key>: …`) on new flows: `area`, `title`, `covers`, `oracle: <source>: <ref>`, `auth`, `expected`; `report.mjs build` copies them into the report draft. Copied repo flows need none. `draft: <why>` on every flow that has never passed: `run-platform.sh` then does not repeat it by itself, because a new flow fails mostly on its own mistakes and you should read the failure first.
- **Login runs once per platform**: the login subflow is `--session`. Later flows start with `launchApp: {stopApp: false}` and must not depend on what earlier flows left behind. A flow that needs a clean state (no leftover data, logged out) says so on a line `# device-test clean-state: <why>` and calls the session subflow as its first step (`launchApp: {clearState: true}` for login-as-subject flows). Without a login: list `flows/smoke.yaml` first (`launchApp`, then `extendedWaitUntil` on the first screen, timeout 60000, commented as startup).
- **Selectors:** `id:` (testID) → text → coordinates, those only as a last resort and noted in the report. Text and id selectors are case-insensitive regular expressions matched against the whole value: escape `( ) $ .`; for case-sensitive checks use `copyTextFrom` + `assertTrue`. Use `deepLink` or `steps` from the app map to reach each screen.
- **Where labels come from:** earlier flows and the source first. What stays unclear, look up on the device: once the app is installed (`build exit 0` in `<run>/logs/<platform>/run.log`) and until you write `run.txt`, the device is free. Run the session flow, go to the screen, and read it with `node <skill>/scripts/ui-snapshot.mjs --device <serial|udid> --secrets <auth.secrets, comma-separated>` (one line per element; never read raw `maestro hierarchy`, it is ~50× larger). Log what you did in `<run>/logs/manual-actions.log`. Faster alternative: `references/agent-device.md`.
- **Waits:** a dialog that may not appear (the iOS `Open in …` link prompt, permission sheets): `runFlow` with `when` (`platform` + `visible`), never `optional: true`. A check for something that should already be on screen: `extendedWaitUntil` with `timeout: 3000` (5000 for a screen change after a tap or a link), not `assertVisible` (17 s before it fails). Longer only where the app really loads something, each with a comment: network results 15000, cold start 60000. Reasons and patterns: `references/maestro-patterns.md`, "Flow-authoring rules".
- `takeScreenshot` at every key assertion.
- **Test data:** make it unique to the run (suffix it with the run-id). Run `data.reset` before the first flow if it is configured. Never run actions listed in `forbiddenOnShared` on shared accounts.
- **Error paths** the PR states may be forced only through what you started (stop your local backend, point at a closed port); never break shared or staging services.
- **Secrets:** a flow uses `${NAME}`; prose names the variable. Never write a secret's value, in any letter case, into a flow, `plan.md` or `report.json`: do not paste PR text that contains it, even when the PR quotes it publicly. Never derive values from secrets in flows (e.g. `.toUpperCase()`): derived copies escape redaction.
- Check each file with `maestro check-syntax <flow>`.

**Do not try the flows out before handing them over.** Their first run is the recorded one; only what fails runs again. Next: `steps/6-run.md`.
