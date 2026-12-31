# Failure patterns (global library)

Check this file and the project's `.device-test/known-issues.md` before classifying a failure.
Each entry: symptom → class → fix. Classes are defined in `steps/7-judge.md`.
Entries marked *(seen)* were hit while building and evaluating this skill.

### iOS build: "sending 'x' risks causing data races" in expo-modules-* *(seen)*
- Symptom: `xcodebuild` exits 65; the first error is a Swift concurrency error inside `node_modules/expo-modules-*`, not in app code.
- Class: env (report as a `build` finding only if the PR bumped the Expo SDK)
- Why: the installed Xcode is older than the Expo SDK requires (e.g. SDK 58 needs Xcode ≥ 26.4).
- Fix: tell the user which Xcode the SDK needs (`npx expo-doctor`, Expo's SDK compatibility table). Never install Xcode yourself.

### `expo run:android --device <serial>`: "Could not find device with name" *(seen)*
- Symptom: build stops right after prebuild with `CommandError: Could not find device with name: emulator-5554`.
- Class: test_bug (our command)
- Fix: pass the AVD name (`boot-android.sh` output field `avd`), not the adb serial.

### `npm ci` fails with ERESOLVE *(seen)*
- Symptom: `npm error ERESOLVE could not resolve`, e.g. `react-dom@19.x` wants a newer `react`.
- Class: `build` finding (blocker) if the PR touched package.json or the lockfile; otherwise env (the base branch is broken too; check it).
- Fix (hypothesis for the report): add the missing peer at the SDK-compatible version (`npx expo install react-dom`). Never pass `--force` or `--legacy-peer-deps` silently; if you must, record it as a deviation in the report.

### Backend or Metro port already in use *(seen)*
- Symptom: `EADDRINUSE` when starting the backend or Metro; or health check passes but answers from a different service.
- Class: env
- Fix: never kill a process you did not start. Check the port with `lsof -nP -iTCP:<port> -sTCP:LISTEN` (Windows: `Get-NetTCPConnection -LocalPort <port>`) before starting. Use another port if the project supports it; otherwise report `env` and stop that platform.

### Maestro text selector with parentheses never matches *(seen)*
- Symptom: `tapOn: "Inbox (3)"` fails although the screenshot shows `Inbox (3)`.
- Class: test_bug
- Fix: Maestro text selectors are regular expressions. Escape: `Inbox \(3\)`, or use `id:`.

### iOS deep link shows `Open in “<App>”?` *(seen)*
- Symptom: after `openLink`, the next step fails; ui-snapshot shows labels `Open in “<App Name>”?`, `Cancel`, `Open`.
  A dialog left over from an earlier failed run blocks every later flow, even after `launchApp`.
- Class: test_bug
- Fix: after `openLink`, handle it conditionally (`runFlow` + `when: {platform: iOS, visible: 'Open in .*'}`, `tapOn: Open`),
  never with `optional: true`; check the link's target screen first so an absent dialog costs < 1 s (session pattern in
  maestro-patterns.md). Do not copy the docs'
  `'Open in "App"'` pattern: iOS uses curly quotes, so straight quotes never match. Dismiss a stuck dialog with a one-step
  flow (`tapOn: Open`) before rerunning.

### `openLink` right after `launchApp` is ignored *(seen)*
- Symptom: the flow stays on the first screen (e.g. login) after `openLink`; logcat shows
  `Tried to access onNewIntent while context is not ready`.
- Class: test_bug
- Fix: wait for the first screen (`extendedWaitUntil`, timeout 60000, commented as startup) before `openLink`.

### iOS: text selector misses a row that Android finds *(seen)*
- Symptom: `tapOn: Notebook` passes on Android but fails on iOS; ui-snapshot shows `label: "Notebook, $4.50"` on the row.
- Class: test_bug
- Why: iOS merges the texts inside an accessible `Pressable`/button into one label; Maestro regexes must match the whole value.
- Fix: `id:` (testID), or a pattern such as `Notebook.*`.

### `hideKeyboard` fails on iOS *(seen)*
- Symptom: `Couldn't hide the keyboard. This can happen if the app uses a custom input...`
- Class: test_bug
- Fix: drop `hideKeyboard` when the next target is above the keyboard; otherwise tap a non-input element, or
  `pressKey: Enter` when the field submits.

### First flow times out on a cold start *(seen)*
- Symptom: the first flow after a build (or under heavy CPU load) fails on its first step; the screenshot is blank white
  or shows "Bundling…"; an identical rerun passes.
- Class: flaky (cause: env). Prevent it instead of rerunning: prewarm Metro (project-types.md, "Metro"), and start every
  flow with `extendedWaitUntil` on the first screen (timeout 60000: with both platforms running a cold start took 31 s), not a bare `tapOn`.

### Element hidden behind the keyboard
- Symptom: `tapOn` fails; the element is visible in the screenshot under the keyboard, or the tap lands on a key.
- Class: test_bug
- Fix: `hideKeyboard` before the tap. On iOS, if `hideKeyboard` fails, tap a non-interactive title instead.

### Red screen / LogBox error in a debug build
- Symptom: assertions fail; the screenshot shows a red full-screen error or a LogBox banner with an error.
- Class: app_bug if the error comes from app code touched by the PR (read the Metro log tail); env if it is "Unable to load script" / "Could not connect to development server".
- Fix (env): Metro is down or unreachable. Android emulator: run `adb -s <serial> reverse tcp:8081 tcp:8081`.

### React Native: a warning banner covers the bottom of the screen *(seen)*
- Symptom: after a cold start of a debug build, taps on the tab bar or on links at the bottom do nothing; the hierarchy
  or screenshot shows `Open debugger to view warnings.`.
- Class: test_bug (release builds have no banner)
- Fix: a subflow after each cold start: `runFlow` with `when: {visible: "Open debugger to view warnings\\."}`, tap the
  banner's close button at its right end (it has no id or label: coordinates), then wait until the text is gone. The
  warning itself (Metro log) goes to `observations[]`. A common source: Reanimated warns when animations are off.

### A toast covers the control a flow taps next *(seen)*
- Symptom: a tap on a header control right after a create, update or delete does nothing; the screenshot shows a toast
  over it.
- Class: test_bug
- Fix: `extendedWaitUntil: {notVisible: "<toast text>", timeout: 10000}` before the tap.

### Android emulator app cannot reach the backend
- Symptom: network errors only on Android; the backend log shows no request.
- Class: env (or app config)
- Fix: the emulator reaches the host as `10.0.2.2`, not `localhost`. Either the test build's env must use `10.0.2.2`, or run `adb -s <serial> reverse tcp:<port> tcp:<port>` so `localhost` works.

### "System UI isn't responding" / launcher ANR right after boot *(seen)*
- Symptom: a flow fails at its first wait; the screenshot shows an ANR dialog over the app. Seen during parallel builds:
  it blocked the session flow for 60 s and the next flow too.
- Class: flaky (cause: env). Never an app bug unless the ANR names the app's own package.
- Also seen after an emulator sat idle for ~19 hours: the dialog was already up, so hiding new ones did not help.
  `run-platform.sh` now dismisses it before each Maestro run; if a note says it is still on screen, reboot the emulator
  (only one this run started) and rerun.
- Prevention: `run-platform.sh` sets `hide_error_dialogs` to 1 for the run (restored at the end): the system still
  records the ANR (`am_anr` in `logs/android/anr.log`) but shows no dialog. Do not tap the dialog by hand while a
  pipeline runs (`steps/6-run.md`, "Hands off the device").

### `launchApp` fails: app not installed / wrong id
- Symptom: `Unable to launch app <appId>`.
- Class: env (config)
- Fix: compare `appId` with what was installed (`adb shell pm list packages | grep <part>`, `xcrun simctl listapps <udid>`). Build variants often add a suffix (`.debug`, `.dev`).

### Maestro iOS driver does not start
- Symptom: `maestro test` hangs or fails before the first step on iOS with an XCTest/driver error.
- Class: env
- Fix: rerun once with `--reinstall-driver`; if it still fails, shut down and boot the simulator (only if you started it).

### Expo dev client launcher instead of the app
- Symptom: screenshot shows the Expo dev launcher (server list) instead of the app.
- Class: test_bug
- Fix: projects with `expo-dev-client` need the app opened with its dev URL. Start the flow with `openLink: <scheme>://expo-development-client/?url=http%3A%2F%2F<host>%3A8081` (host: `10.0.2.2` on the Android emulator, `localhost` on iOS).

### JUnit report file not written *(seen)*
- Symptom: `maestro test ... --output <run>/junit/x.xml` prints `FileNotFoundException ... (No such file or directory)` and exits 1, even if the flow passed.
- Class: test_bug (our command)
- Fix: create the `junit/` directory before running Maestro.

### `expo run:ios --no-bundler` starts its own Metro *(seen, SDK 54)*
- Symptom: after an iOS build, `expo start` fails with `Port 8081 is running this app in another window` and, in CI mode, exits.
- Class: env (our ordering)
- Fix: start Metro first; with Metro already listening, `expo run:ios --no-bundler` only builds, installs and exits.

### `Cannot find native module '<Name>'` on iOS only *(seen)*
- Symptom: red screen / JS error `Cannot find native module`; Android works; the pod is missing from `ios/Podfile.lock`.
- Class: app_bug if the PR added or changed the module (report the podspec as the suspected cause); otherwise env.
- Why: the module's podspec requires a higher iOS version than the app's deployment target (e.g. `:ios => '16.4'` vs 15.1),
  and Expo autolinking skips it silently.
- Fix (hypothesis): lower the podspec platform or raise the app's deployment target, then `pod install`.

### Assertion on letter case never fails (or never passes) *(seen)*
- Symptom: `assertVisible: {text: "[A-Z]+"}` matches lower-case text, or a pattern meant to reject upper case always fails.
- Class: test_bug
- Why: Maestro text/id selectors are case-insensitive.
- Fix: `copyTextFrom` the element, then `assertTrue: ${maestro.copiedText === '…'}`.

### iOS: typed text loses Latin letters (Mac keyboard layout) *(seen)*
- Symptom: `inputText` into a field (most visibly a secure password field) on the iOS simulator types fewer characters or
  none; login fails with valid credentials; the same flow passes on Android. `doctor.sh` hints that the Mac keyboard
  layout is non-Latin (e.g. `Ukrainian-PC`).
- Class: env
- Why: with the simulator's hardware keyboard connected (the default), typing goes through the Mac's current input
  source.
- Fix: the user switches the Mac input source to ABC/U.S. for the run, or turns off Simulator → I/O → Keyboard →
  Connect Hardware Keyboard. Both change the user's setup: ask; never do it yourself.

### iOS build exits 65 within seconds: DerivedData on a missing volume *(seen)*
- Symptom: `xcodebuild` fails in a few seconds before compiling; the log mentions the DerivedData path; `doctor.sh` lists
  `xcode-derived-data` as missing.
- Class: env (iOS `unavailable`)
- Why: Xcode → Settings → Locations → Derived Data points to a custom path on a volume that is not mounted.
- Fix: the user mounts the volume or sets Derived Data back to Default. Do not change Xcode settings yourself.

### Android: blank white screen right after `launchApp: {clearState: true}` *(seen)*
- Symptom: one flow sees a blank screen; logcat shows `Destroy timeout of remove-task` / `failed to attach` for the new
  process; an identical rerun passes.
- Class: flaky (cause: env, a relaunch race after `pm clear` under load)
- Fix: keep the `extendedWaitUntil` on the first screen (timeout 60000); if it persists, wait a few seconds after
  `clearState` with `waitForAnimationToEnd`.

### A check takes 17 s to fail *(seen)*
- Symptom: a failing `assertVisible` (or `extendedWaitUntil` without `timeout`) takes ~17 s; commands.json shows
  `assertConditionCommand` FAILED with duration ~16,800 ms.
- Class: not a failure class by itself (the check's own result decides); it only costs time.
- Fix: for elements that should already be on screen use `extendedWaitUntil` with `timeout: 3000`
  (maestro-patterns.md, "Flow-authoring rules").

### Every flow waits ~7 s at a conditional or optional step *(seen)*
- Symptom: commands.json shows a `runFlowCommand` SKIPPED after ~7,000 ms (a `when: visible` for an absent dialog), or an
  `optional: true` step that did not find its element after ~7 s, in every flow.
- Class: not a failure; time only.
- Fix: add `platform` to the `when`, and on iOS check the expected screen first (maestro-patterns.md, rule 1).
