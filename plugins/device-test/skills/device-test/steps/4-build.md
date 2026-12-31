# Step 4: check out, install, start the builds

Everything here runs from the skill's own worktree, `<state>/worktree`. Never install, prebuild or build in the user's
checkout, and never put the worktree inside the repo folder: Metro and other file watchers would pick up a second copy.

## a. Check out and install

```sh
node <skill>/scripts/checkout.mjs <head sha> --repo <repo> --worktree <state>/worktree --state <state> \
  --config <repo>/.device-test/config.json --platforms <android,ios> --log <run>/logs/install.log > <run>/logs/checkout.json
```

A cold install or a prebuild (with `pod install`) takes minutes: allow it 10, or run it in the background. Add `--untrusted` for an untrusted PR without
`--with-secrets`. The script moves the worktree to the commit (ignored folders such as node_modules and generated
android/ios stay, so builds are incremental), copies the config's `localFiles` (untrusted: removes earlier copies, PR
code could read them), installs with the frozen-lockfile command only when lockfiles, package.json files, patches or
Node changed, and decides whether an Expo project must be generated again (`references/project-types.md`, "Prebuild
triggers"). It prints:

- `install`: whether it ran, and why. `error` with a `log_tail`: a `build` finding (blocker) if the change touched package files, else `env`.
- `prebuild.<platform>`: the reasons, empty when the generated project still fits. With more than one platform the script runs the needed prebuilds itself, one after the other, so all are over before the pipelines start: a prebuild also changes files of the other platform. Never run `expo prebuild` next to a pipeline. Output: `<run>/logs/install-prebuild-<platform>.log`.
- `build.<platform>`: the command for step d. When that platform's prebuild failed, it prints the log and fails, and the other platform goes on. With a single platform the prebuild stands in front of it. `release_build.<platform>` likewise.

Then `node <skill>/scripts/report.mjs mark <run> preflight=end plan=start`.

## b. Boot

Boot the devices in one command and save the output, cleanup reads it:
`<skill>/scripts/boot-android.sh --avd <avd> > <run>/logs/boot-android.json & <skill>/scripts/boot-ios.sh --simulator "<name>" > <run>/logs/boot-ios.json & wait` (Windows: `boot-android.ps1`).

Outputs: `{"serial","avd","api","release","started","pid","headless","boot_seconds","log"}` and `{"udid","name","runtime","os_version","started","boot_seconds"}`. Take OS versions for expectations and the report from `api`/`release`/`os_version` (read from the device), never from AVD or runtime labels: `Medium_Phone_API_35` ran API 34, and the "iOS 18.3" runtime is 18.3.1. Add `--runtime "iOS 18.3"` when several simulators share a name (doctor lists them). Both reuse a running device (`started: false`) and wait for a full boot. Headless unless `--watch`.

## c. Metro and backend

One of each serves both platforms:
`node <skill>/scripts/services.mjs start <run> --cwd <state>/worktree --metro '<metro.start>' --metro-port <port> --backend '<backend.start>' --health <healthUrl>` (leave out what the config does not have; add `--strip-secrets <auth.secrets>` for untrusted PRs).

It refuses a busy port, starts both detached with output to `<run>/logs/metro.log` and `backend.log`, records their pids in `<run>/logs/services.json` (cleanup reads them) and waits until they answer. Never point the app at production.

## d. One pipeline per platform, in the background

Each pipeline builds and installs, waits for the flow list, then runs all flows of its platform in one Maestro process.
Start them in ONE command, with `nohup … &` so they outlive the tool call. The env file with the credentials must be
loaded in that shell.

```sh
mkdir -p <run>/flows/subflows   # the pipelines watch <run>/flows for run.txt and stop with an error without it
nohup <skill>/scripts/run-platform.sh --platform android --device <serial> --device-name <avd> --app-id <android.appId> \
  --run <run> --cwd <state>/worktree --build "$(node -p 'require("<run>/logs/checkout.json").build.android')" \
  --prewarm '<bundle URL for android>' --flows-from <run>/flows/run.txt --session <run>/flows/subflows/session.yaml \
  --secrets <auth.secrets, comma-separated> --metro-port <port> --backend-port <port> > <run>/logs/run-android.json 2>&1 &
nohup <skill>/scripts/run-platform.sh --platform ios --device <udid> --device-name "<simulator>" --app-id <ios.appId> \
  … same options with build.ios and the ios bundle URL … > <run>/logs/run-ios.json 2>&1 &
```

- `--prewarm`: the bundle URL from `references/project-types.md`, "Metro".
- `--session`: the login flow you will write in step 5. It runs first and is the smoke check.
- Each platform has its own Maestro process, log directory (`logs/<platform>/`) and junit file; a build failure, crash or timeout on one never stops the other.
- `run-platform.sh` passes to Maestro (`-e`) only the `--secrets` the flows reference as `${NAME}`, and redacts all of them. Untrusted PRs without `--with-secrets`: add `--strip-secrets`.
- **One after the other** when `--sequential` is set or doctor's `host.parallel.ok` is false: start the Android pipeline, plan, hand the flows over, `node <skill>/scripts/report.mjs wait <run> --platforms android`, then start the iOS pipeline and `wait … --platforms ios`. Record why: `node <skill>/scripts/report.mjs mark <run> --mode sequential --reason "<host.parallel.reason, or --sequential>"`.

Go on with `steps/5-plan.md` at once; do not wait for the builds.
