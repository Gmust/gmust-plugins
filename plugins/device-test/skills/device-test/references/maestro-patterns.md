# Maestro patterns

Verified against Maestro CLI 2.10 (`maestro --help`, `maestro test --help`, `maestro hierarchy --help`) and the
official docs (docs.maestro.dev).

## Running flows (the only source of a verdict)

Normally `scripts/run-platform.sh` runs them (`steps/6-run.md`): all flows of a platform in one Maestro process, one solo
retry per failed flow, logs, redaction, `summary.json`. The commands below are what it runs, and what to use by hand.

```sh
mkdir -p <run>/junit                       # Maestro does not create the --output directory
maestro --device <serial|udid> test <run>/flows/<name>.yaml \
  --format junit --output <run>/junit/<platform>-<name>.xml \
  --test-output-dir <run>/artifacts/<platform>-<name> \
  -e TEST_USER_EMAIL="$TEST_USER_EMAIL" -e TEST_USER_PASSWORD="$TEST_USER_PASSWORD"
```

- `--device` (alias `--udid`) works before or after `test`. Use the serial from `boot-android.sh` or the UDID from `boot-ios.sh`.
- `--format` accepts `JUNIT`, `HTML`, `HTML-DETAILED`, `NOOP` (case-insensitive); `--output` is the report file. The JUnit
  `<failure>` element carries Maestro's one-line reason (e.g. `Element not found: Text matching regex: Save`).
- `--test-output-dir` receives everything for that run, under `<dir>/<timestamp>/<flow name>/`: `takeScreenshot/<name>.png`,
  on failure `screenshots/` and `screen-hierarchy/` of the failing step, `commands.json` (status per command),
  `logs/maestro.log`, `logs/device-logcat.txt` (Android).
- `--debug-output <dir>` also exists (with `--flatten-debug-output`), but when it is set the artifacts go there instead of
  `--test-output-dir`. Use only `--test-output-dir`.
- Pass secrets with `-e NAME="$NAME"`, never literal values. In repro commands write `"$NAME"`, not the value.
- Maestro still writes resolved values (secrets passed with `-e` or `MAESTRO_*` env vars, typed passwords) in clear text
  into `commands.json` (`defineVariablesCommand.env`) and `logs/maestro.log`. Redact after each run (`steps/7-judge.md`, "Secrets in artifacts").
  Step descriptions (and failure screenshot names) still show the literal `${NAME}`: that does not mean the variable was
  unresolved.
  Windows: `Get-ChildItem -Recurse -File <run> | % { $c = Get-Content $_ -Raw; $v = [Environment]::GetEnvironmentVariable($n);
  $o = if ($v.Length -ge 4) { 'IgnoreCase' } else { 'None' }; if ($v -and [regex]::IsMatch($c, [regex]::Escape($v), $o)) {
  Set-Content $_ ([regex]::Replace($c, [regex]::Escape($v), "[REDACTED:$n]", $o)) } }` for each secret name `$n`
  (case-insensitive like the scripts; values under 4 characters exactly).
- Validate a flow before running it: `maestro check-syntax <flow.yaml>`.
- Exit code 0 = all flows passed, 1 = a flow failed (or the report file could not be written).
- Several flows in one process (verified live with 2.10): `maestro --device <id> test a.yaml b.yaml …` runs them in the
  given order, keeps going after a failure, and writes one junit file with one `<testcase>` per flow. The testcase `file=`
  is the path relative to Maestro's working directory (so flow file names must be unique in a run); artifacts go to
  `<test-output-dir>/<timestamp>/<flow name>/`. This saves the JVM and driver start per flow (~10 s each here).
- A failing step's hierarchy JSON can be filtered offline: `node <skill>/scripts/ui-snapshot.mjs --input <file>.json`.

## Flow skeleton

A login subflow that runs once per platform (`run-platform.sh --session`), for an app with a dev-only deep-link login:

```yaml
appId: com.example.app
---
- launchApp
- extendedWaitUntil:            # cold start: the JS bundle loads from Metro
    visible:
      id: login-screen
    timeout: 60000
- openLink: myapp://dev/session?token=${TEST_SESSION_TOKEN}   # login shortcut, when allowed
# iOS may ask `Open in “<App>”?`. Check the link's target first: if it is there, the link opened and there is no dialog.
- runFlow:
    when:
      platform: iOS
      visible:
        id: home-screen
    commands:
      - evalScript: ${output.sessionLinkOpened = true}
- runFlow:
    when:
      platform: iOS
      true: ${!output.sessionLinkOpened}
      visible: 'Open in .*'
    commands:
      - tapOn: Open
- extendedWaitUntil:            # the link replaces the screen right away
    visible:
      id: home-screen
    timeout: 5000
```

A scenario flow that reuses that session (the `# device-test` lines prefill report.json, see "Header lines"):

```yaml
appId: com.example.app
name: profile-shows-display-name
# device-test area: profile
# device-test oracle: pr_description: "the profile header shows the display name"
# device-test auth: shortcut
---
- launchApp:
    stopApp: false             # keep the running app and its session
- extendedWaitUntil:            # screen change after launch
    visible:
      id: home-screen
    timeout: 5000
- tapOn:
    id: tab-profile
- takeScreenshot: profile
- extendedWaitUntil:            # already on screen: fail in 3 s, not 17 s
    visible:
      id: profile-name
      text: Ada Lovelace
    timeout: 3000
```

A flow that needs a clean state (no leftover data from earlier flows, logged out) declares why and restarts the app
through the session subflow:

```yaml
# device-test clean-state: needs an empty draft list
---
- runFlow: subflows/session.yaml
```

An app that keeps its session only in memory logs out on every restart, so each clean-state flow costs one more
session run; summary.json reports "1 base + N declared clean-state + M for retries".

## Header lines

Comments of the form `# device-test <key>: <text>` above the `---`. Only device-test reads them; they do not count as a
change of the flow.

| Key | Meaning |
|---|---|
| `area`, `title`, `covers`, `oracle: <source>: <ref>`, `auth`, `expected` | Copied into the report draft. Copied repo flows need none: `report.mjs build` fills `area` from the app map's `flows` (null plus an observation when no area lists the flow), `covers` from `name:`, `oracle` `existing_test` with the repo path, and `auth` (`shortcut` when the flow runs the session subflow, `real_ui` when it types a secret, else `none`) |
| `clean-state: <why>` | The flow restarts the app on purpose. summary.json lists flows that do it without this line |
| `draft: <why>` | Never passed yet: the main run does not repeat it by itself |
| `fixes: <what was broken>` | The flow shows a bug this change claims to fix: `--baseline` expects it to fail on the old code |
| `condition: <settings>` | Only makes sense under this condition (`--settings <settings>`, joined with `+` when several). `remember.mjs save` writes it |
| `retry-of: <flow file, as listed in run.txt>` | A fixed copy under a new file name: its attempts count for the flow it replaces. Fixing the file in place needs no line. Never on `flows/updated/` |

## Flow-authoring rules

1. **Dialogs that may be absent:** `runFlow` + `when`, never `optional: true`. `when` takes several conditions (`platform`,
   `visible`, `notVisible`, `true`), all of which must hold; they are checked in that order and the first false one stops
   the check. Why: a skipped `optional: true` step or a `when: visible` for an absent element waits up to 7 s
   (Maestro's optional lookup timeout); v1 lost ~7 s per flow this way, 26% of all Maestro time. `platform` is free:
   Android skips an iOS-only `when` in milliseconds. On iOS, check something fast first: an element that is present
   returns at the first hierarchy read (~0.1–0.5 s), so check the screen you expect when the dialog is absent (session
   pattern above: 0.15–0.5 s per flow measured on iOS 18.3.1 with both platforms running).
2. **Checks for elements that should already be on screen:** `extendedWaitUntil` with an explicit `timeout`: 3000 for a
   result of the last tap, 5000 for a screen change. `assertVisible` cannot take a timeout and waits 17 s before it
   fails; `extendedWaitUntil` without `timeout` also waits 17 s. `notVisible` returns as soon as the element is gone.
3. **Longer waits only where the app loads something,** each with a comment saying what: network results 15000 (without a
   latency oracle), cold start 60000 (a debug build loads its JS bundle from Metro: 4–11 s alone, 20–31 s with both
   platforms running). `extendedWaitUntil` returns as soon as the element appears, so a long timeout costs nothing
   when the app is fine.
4. **Log in once:** later flows `launchApp: {stopApp: false}`; restart only for a declared clean state (above). Each
   restart of a debug build reloads the JS bundle.
5. **Taps** cost 1–3 s each because Maestro waits for the screen to settle before and after (troubleshooting.md,
   "Slow taps"). Do not add `waitForAnimationToEnd` after every tap.

6. **Do not assume the start screen.** `launchApp: {stopApp: false}` keeps the app wherever the previous flow, passed or
   failed, left it. Start by navigating (tap the tab the flow needs, or open its deep link), never by asserting Home.
7. **Read labels from a snapshot,** not from the source: an accessibility label can include state ("Show pets as a list,
   off"), so match `Show pets as a list.*` or use an id.
8. **Swipes:** give a carousel a short trial first; if five swipes do not move it, stop and look at one snapshot.

## Selectors

- Priority: `id:` (testID / resource-id / accessibilityIdentifier) → `text:` → `point:` (coordinates, last resort; say so in the report).
- `text` and `id` are **case-insensitive regular expressions** matched against the whole value (verified: `GMAIL`
  matches "Gmail"): escape `( ) $ . * + ? [ ]` (`Inbox \(3\)`, `\$4\.50`). For a case-sensitive check:
  `- copyTextFrom: {id: login-email}` then `- assertTrue: ${maestro.copiedText === 'exact value'}`.
- In React Native, `testID` maps to `resource-id` on Android and `accessibilityIdentifier` on iOS, so `id:` works on both.
- iOS merges the texts inside an accessible element (`Pressable`, button) into one label (`"Notebook, $4.50"`), while
  Android exposes each `Text`. A text selector that passes on Android can fail on iOS: prefer `id:` or `Notebook.*`.
- Reusable steps (e.g. the login shortcut) go in a subflow: `- runFlow: subflows/session.yaml` (path relative to the flow).
- A selector can combine fields: `{id: order-total, text: \$12\.00}`.
- Prefer asserting exact values from the oracle (e.g. `\$12\.00`), not "some text exists".

## Waiting

From Maestro 2.10 source (`Orchestra.kt`, tag `cli-2.10.0`) and live runs:
- Element lookups (`tapOn`, `assertVisible`, `copyTextFrom`, `extendedWaitUntil` without `timeout`) wait up to 17 s
  (`lookupTimeoutMs = 17000`); optional steps and `when: visible`/`notVisible` conditions up to 7 s
  (`optionalLookupTimeoutMs = 7000`). Neither can be set per command, except `extendedWaitUntil`'s `timeout`.
- Both budgets shrink by the time since the last UI action (tap, input, launch, openLink): a check right after an action
  gets the full wait, one after a long non-UI wait gets less.
- Use `extendedWaitUntil: {visible: ..., timeout: <ms>}` (rules above). Never `sleep`-style waits.
- `waitForAnimationToEnd` after transitions with long animations (it counts as a UI action).

## App state

- `launchApp` (default `stopApp: true`) restarts the app but keeps its data.
- `launchApp: {clearState: true}` wipes app data first (Android `pm clear`; iOS app container). Use it for login-as-subject
  scenarios. Do not use it in flows that rely on a UI login done once per run.
- `clearKeychain: true` (iOS) also clears the whole simulator keychain.
- Permissions: `launchApp` allows all permissions by default. To test a denial: `launchApp: {permissions: {all: deny}}`
  or per permission (`camera: deny`, `notifications: unset`, `android.permission.ACCESS_FINE_LOCATION: deny`).
- Launch arguments: `launchApp: {arguments: {key: value}}` (useful for a launch-argument login shortcut).

### Process death (Android)

Android may end an app in the background and start it again when the user returns. `killApp` does the same (`adb shell am
kill`, which only works on an app in the background; docs.maestro.dev, killApp). Pattern, after the step whose result
must survive:

```yaml
- pressKey: Home
- killApp
- launchApp:
    stopApp: false             # a clean stop first would throw the saved state away
- extendedWaitUntil:            # cold start
    visible:
      id: home-screen
    timeout: 60000
```

A React Native app normally starts again at its first screen, because JS state is gone. Check: no crash, still signed
in, saved data there. Coming back to the same screen or keeping a draft needs an oracle that says so.

### A race or a crash that happens only sometimes

Put the trigger into `repeat: {times: 5, commands: […]}` with the check inside, so one run gives it several chances. A
flow that proves a fix must fail on the old code (`--baseline`).

### Rotation

`setOrientation: LANDSCAPE_LEFT`, the check, `setOrientation: PORTRAIT`. Only when the app allows it (Expo: `orientation`
in the app config is not `portrait`).

## Deep links

- `openLink: myapp://path` or `openLink: {link: ..., autoVerify: true}` (Android web links; skips the app chooser).
- The `Open in “<App Name>”?` dialog (curly quotes) is iOS only: the system asks before an app opens another app's custom
  URL scheme (typically a link tapped in Safari). Android never shows it, and an iOS-only `when` skips at once there.
  With Maestro's `openLink` it was seen once while building v1 but could not be reproduced on the iOS 18.3.1 simulator
  (app in the foreground, right after a fresh install, app not running): treat the trigger as unconfirmed and keep the
  conditional handling, which costs < 1 s when the dialog is absent. A dialog left open by a failed run blocks the next
  flows: dismiss it (`tapOn: Open`) first.
- Wait for the first screen before `openLink`: React Native ignores links that arrive while it is still starting.

## Keyboard and input

- `inputText` types into the focused field: `tapOn` the field first.
- `hideKeyboard` before tapping elements near the bottom. It can fail on iOS ("Couldn't hide the keyboard"); skip it
  when the target is above the keyboard.
- `eraseText` to clear a prefilled field.

## Evidence

- `takeScreenshot: <name>` at every key assertion (written under `--test-output-dir`, see above).
- On failure Maestro saves the failing step's screenshot and hierarchy there too.
- Do not use `startRecording` by default: videos are large and cost a lot to inspect.

## Hierarchy (exploration only)

- `maestro --device <id> hierarchy` prints the full JSON tree; `--compact` prints CSV. Both are large: use
  `scripts/ui-snapshot.mjs`, which prints one line per element with id, text, role and bounds.
- Each call takes several seconds (it starts the Maestro driver).

## Things that look like selectors but are not

- `label:` on a command is a step description for reports, not a selector: `tapOn: {label: "x"}` alone taps (0,0).
- `setClipboard` sets Maestro's own clipboard (used by `pasteText`), not the device clipboard.
