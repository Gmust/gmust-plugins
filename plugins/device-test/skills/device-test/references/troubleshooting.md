# Troubleshooting

Rules still apply: never wipe, shut down or reconfigure a device you did not start, never kill processes you did not
start, never run sudo. When a fix needs one of those, stop and tell the user.

## Emulator won't boot

- `boot-android.sh` returns `{"error":"emulator exited early; see <log>"}`: read the tail of that log.
  - `HAX`/`hypervisor` / `KVM` errors: hardware acceleration is off (check with `emulator -accel-check`; Linux: KVM; Windows: Windows Hypervisor
    Platform). The user must enable it.
  - `Another emulator instance is running with the current AVD`: an instance of this AVD is already running outside
    adb's view, or a stale lock remains after a crash. Ask the user; do not delete `*.lock` files yourself.
  - GPU errors on headless Linux: retry with `-gpu swiftshader_indirect` (pass through by starting the emulator
    manually) and report it.
- Timeout waiting for `sys.boot_completed`: cold boots on slow machines can exceed 5 minutes. Retry once with
  `--timeout 600`. If it still fails, report `env`.
- The emulator boots but the screen stays locked: `adb -s <serial> shell input keyevent 82`.

## adb device offline / unauthorized

- `adb devices` shows `offline`: `adb -s <serial> reconnect`; if it persists and you started the emulator, kill it
  (`adb -s <serial> emu kill`) and boot again.
- `unauthorized` (physical devices only): the user must accept the RSA prompt on the device.
- Several adb servers (Android Studio vs SDK path): use the adb from the same SDK as the emulator (`doctor` prints `sdk`).

## Simulator stuck booting

- `boot-ios.sh` times out: check `xcrun simctl list devices | grep Booted`.
- If you booted it: `xcrun simctl shutdown <udid>` and boot again.
- Data migration on first boot after an Xcode update can take minutes: `xcrun simctl bootstatus <udid> -d` shows it.
- `xcrun simctl erase <udid>` wipes the simulator: only with the user's permission, and never for one you did not create.

## Metro port conflicts

- `expo start` says port 8081 is in use: check what listens (`lsof -nP -iTCP:8081 -sTCP:LISTEN`; Windows:
  `Get-NetTCPConnection -LocalPort 8081 -State Listen`).
  - If it is a Metro serving **another** project, the app will load the wrong JS. Do not kill it. Start Metro on
    another port (`--port 8082`) and point the app to it: Android `adb -s <serial> reverse tcp:8081 tcp:8082`;
    iOS debug builds read the port at build time (`RCT_METRO_PORT`), so ask the user to stop the other Metro.
  - If it is Metro from your own earlier run in the same worktree, reuse it.
- Check that Metro serves the worktree: `curl -s http://localhost:8081/status` → `packager-status:running`.

## Maestro driver errors

- `maestro` cannot find a device: `maestro list-devices`; pass `--device <serial|udid>` explicitly.
- iOS: "XCTest driver" or "failed to connect to the driver" → rerun once with `--reinstall-driver`.
- Android: `Unable to launch app` → check the installed package id (`adb shell pm list packages`).
- Several devices booted: always pass `--device`, otherwise Maestro may pick the wrong one.
- Very slow first command on iOS: the driver is being installed; it is faster on the next flows.

## Slow taps

Each `tapOn` costs 1–3 s even when the element is there (v1: 2.5–3 s per tap on Android, ~170 s per eval set). Why,
from Maestro 2.10 source (`Maestro.tap`, the drivers' `waitForAppToSettle`) and live runs:
- **Maestro waits for the screen to settle**, before the tap and again after it: Android checks whether the window is
  updating (up to 750 ms), then compares view hierarchies (up to 10 reads, 200 ms apart); iOS compares screenshots for
  up to 3 s, then falls back to comparing hierarchies. Each hierarchy read is itself 0.1–0.5 s.
- **Endless animations keep the screen from settling:** spinners, skeleton shimmer, Lottie loops, auto-playing
  carousels, a blinking custom cursor. Every tap on such a screen then waits for the full settle budget. Look for them
  in the failing or slow step's screenshot, or compare two `ui-snapshot.mjs` calls.
- **Android animation scales** are left alone unless `run-platform.sh` gets `--animations off`. On a small Expo test app this did
  not change tap time (3.1/2.5/2.2 s with scales 0 vs 3.1/2.3/2.4 s with scales 1): they are no speed
  switch. They do change the app: React Native and Reanimated read them as reduced motion, and a debug build may show
  a warning banner over the tab bar.
- **`waitToSettleTimeoutMs`** on `tapOn` caps the settle wait (best effort). On iOS the 3 s screenshot check still runs
  first; on that app's Android screens `waitToSettleTimeoutMs: 500` made no difference (3.0/2.4/2.4 s). Use it
  only on a screen with an endless animation, and never on a tap whose result the next step reads at once (navigation,
  a network call): the next step would race the screen change. Follow such a tap with `extendedWaitUntil` instead.
- **App-side E2E flag (optional, the user's decision):** a build flag or launch argument (e.g. `EXPO_PUBLIC_E2E=1`,
  `launchApp: {arguments: {e2e: true}}`) that turns endless animations into static frames during tests. The skill
  never changes app code; suggest it in `observations[]` when slow taps dominate a run. It is an option, not a
  requirement.

## Backend

- Health URL never answers: read the backend's own log (start it with output redirected to `<run>/logs/backend.log`).
- The app reaches a different service than expected: check what owns the port before starting (see Metro above).

## Logs

- Android: `adb -s <serial> logcat -d --pid=$(adb -s <serial> shell pidof -s <appId>) | tail -200`
  and crashes: `adb -s <serial> logcat -d -b crash | tail -100`.
- iOS: `xcrun simctl spawn <udid> log show --last 5m --predicate 'process == "<ProcessName>"' | tail -200`,
  or stream during the run: `xcrun simctl spawn <udid> log stream --level info --predicate 'process == "<ProcessName>"'`.
  `<ProcessName>` is the app's executable name (Expo: the `name` in app.json without spaces).
- Metro: the output of `expo start` redirected to `<run>/logs/metro.log`.
