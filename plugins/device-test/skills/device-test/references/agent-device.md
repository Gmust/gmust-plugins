# agent-device (optional, for exploring only)

`agent-device` (Callstack, MIT, recommended in Expo's docs: docs.expo.dev/agents/agent-device) lets an agent read and
operate an app on an emulator or simulator through short text snapshots. This skill can use it in **one** place: looking
up labels and ids before the flows are written (`steps/5-plan.md`, "Where labels come from"). `ui-snapshot.mjs` starts
Maestro's driver for every call, which takes several seconds; agent-device keeps a session open.

**Verdicts stay with Maestro** (hard rule 6). agent-device can replay a subset of Maestro YAML, but do not use that for a
recorded run: another engine with other waits is another test.

Status: commands checked against `agent-device help` 0.22.17 (2026-12). Not tried on a device with this skill yet.

## Install

The user installs it (hard rule 2), Node 22.12 or newer: `npm install -g agent-device`. Check: `agent-device --version`.
Not installed → use `ui-snapshot.mjs`, no need to mention it.

## Looking up elements

Only while the device is free: after the build is installed, before `run.txt` is written, or between pipelines.

```sh
agent-device open <appId> --platform android --serial <serial> --session device-test   # iOS: --platform ios --udid <udid>
agent-device press @e12 --settle --session device-test         # tap, wait for quiet, print what changed
agent-device snapshot -i --session device-test                 # interactive elements only
agent-device wait text "Saved" --session device-test
agent-device close --session device-test                       # always, before any Maestro run; closes the app too
```

- `open` prints the first snapshot. Refs such as `@e12` die with the next change of the screen: take ids and labels into the flow, never refs.
- Sign in with the session flow (Maestro) first. Do not type secrets with agent-device: its logs and recordings are outside this skill's redaction.
- React Native overlay (LogBox): `agent-device react-native dismiss-overlay`. In a flow the banner still needs its own step (`references/failure-patterns.md`).
- An id in a snapshot is a testID → `id:` in Maestro. A label → `text:`, escaped as a regular expression.

## Limits

- One tool at a time on a device: both drive it through the system's test interface, and agent-device installs its own helper and, on emulators, a test keyboard for the session. `close` ends that. If a Maestro run fails to start its driver afterwards, check that no session is open.
- Do not change device settings with it (`agent-device settings …`): `run-platform.sh --settings` does that and restores them.
- Do not let it boot or shut down devices; `boot-android.sh`, `boot-ios.sh` and `services.mjs stop` keep track of who started what.

## Is it worth it here?

The vendor reports about half the tokens and a third less time for its own examples; that is not a measurement of this
skill. To find out, use it for one change and `ui-snapshot.mjs` for a similar one, and compare the `plan` phase in
`timings.json` and the number of flow mistakes (`test_bug`) in the reports.
