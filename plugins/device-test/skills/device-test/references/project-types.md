# Project types

Expo and bare React Native are supported end to end. Native Android, native iOS and Flutter can run through
configurable `build` commands, but their routers are not read for the app map.

## Detection

| Signal | projectType |
|---|---|
| `expo` in package.json deps, no committed `android/` or `ios/` (both in .gitignore) | `expo-prebuild` (CNG) |
| same, plus `expo-dev-client` in deps | `expo-dev-client` |
| `expo` in deps and committed `android/` + `ios/` | `expo-bare` |
| `react-native` in deps, no `expo`, committed native dirs | `react-native` |
| `build.gradle(.kts)` + `AndroidManifest.xml`, no package.json | `native-android` |
| `*.xcodeproj`/`*.xcworkspace`, no package.json | `native-ios` |
| `pubspec.yaml` with `flutter:` | `flutter` |

In monorepos, the app root is the directory with the app's package.json (search `apps/*`, `packages/*`).
Package manager: `package-lock.json` → npm, `yarn.lock` → yarn, `pnpm-lock.yaml` → pnpm, `bun.lock(b)` → bun.

Frozen installs: `npm ci`, `yarn install --immutable` (Berry) or `yarn install --frozen-lockfile` (v1),
`pnpm install --frozen-lockfile`, `bun install --frozen-lockfile`.

App ids: Expo `app.json`/`app.config.*` → `expo.android.package`, `expo.ios.bundleIdentifier`. Bare: `applicationId`
in `android/app/build.gradle`, `PRODUCT_BUNDLE_IDENTIFIER` in the Xcode project. For dynamic `app.config.js`, run
`npx expo config --json --type public` in the worktree (after the trust gate: it executes project code).

## Expo (prebuild / dev client / bare)

Verified with Expo CLI from SDK 54 and SDK 58 (`npx expo run:android --help`, `npx expo run:ios --help`).

```sh
# build + install + launch, without starting Metro (the skill runs Metro itself)
npx expo run:android --variant debug --no-bundler --device "<AVD name>"
npx expo run:ios --configuration Debug --no-bundler --device "<simulator UDID or name>"
```

- `run:android --device` takes the **device name** (the AVD name for emulators), not the adb serial.
  `run:ios --device` takes a name or UDID; use the UDID.
- `expo run:*` runs `expo prebuild` when native dirs are missing. When the change touches a prebuild trigger (below),
  the generated project must be made again, or the persistent worktree keeps a stale one (ignored dirs survive
  `git clean -fd`). `checkout.mjs` decides this. With both platforms it runs `expo prebuild --clean --platform <platform>` for
  each that needs it, one after the other, before the pipelines start: a prebuild of one platform also reads and rewrites
  `android/**/*.gradle` and `ios/Podfile` of the other (SDK 54, `renameTemplateAppName.js`), and two at once failed with
  "Was it removed mid-operation?". With one platform it puts the prebuild in front of the build command. The CLIs of SDK 54–58 all accept `--clean`; from SDK 57 on it is the default (`--no-clean` opts out).
- Build-only alternatives: `npx expo run:ios --configuration Debug --device generic --output <dir>` (newer SDKs),
  `./gradlew assembleDebug` in `android/`, then `adb install -r` / `xcrun simctl install`.
- Each Expo SDK needs a minimum Xcode (SDK 54: Xcode ≥ 16.1; SDK 55: ≥ 26.2; SDK 56–58: ≥ 26.4, per Expo's
  `@expo/sdk-compatibility` data; `doctor.sh --repo` checks this). With an older Xcode, iOS builds fail inside `expo-modules-*` with Swift errors
  (failure-patterns.md, "data races"): report `env` with the required version.
- Local Expo modules (`modules/*`): their podspec `platforms` must not exceed the app's iOS deployment target, or
  autolinking skips the pod and the app fails with `Cannot find native module` on iOS only.

### Prebuild triggers (Expo CNG: `expo-prebuild`, `expo-dev-client`)

After a prebuild, a record of what the project was generated from stays in `android/.device-test-prebuild.json` or
`ios/.device-test-prebuild.json`. `checkout.mjs` compares it with the new commit and prebuilds that platform when any of
these differ, or when there is no record:
- `app.json`, `app.config.*`, and the files they name or import: icons, splash images, fonts, local plugins;
- config plugins: `plugins/**`, `app.plugin.*`, `with*.js|ts` in the app root;
- native dependencies of package.json (with an `android/` or `ios/` dir, a `*.podspec`, `expo-module.config.json` or a
  config plugin): added, removed, or another installed version;
- `expo-module.config.json` of local modules, and `*.podspec` (iOS only);
- the list of files under a local module's `android/` or `ios/`: added, removed or renamed;
- the content of the config's `localFiles`;
- a `buildEnv` variable that the app config or a plugin reads: set, unset or changed (values are not stored, only four
  hex digits of a hash).

Edits to existing Kotlin/Swift sources of a local module need no prebuild: the generated project already references
them, and the incremental native build recompiles them (verified with Expo SDK 54: edited Kotlin and Swift files of a
local module took effect on both platforms without a prebuild). To force a prebuild, delete the record.

### Release builds (`--release`, config `releaseBuild`)

```sh
npx expo run:android --variant release --no-bundler --device "<AVD name>"
npx expo run:ios --configuration Release --no-bundler --device "<simulator UDID>"
```

- The JS is bundled into the app: no Metro, no LogBox, no dev menu, `__DEV__` is false, dev-only login links are gone.
- `EXPO_PUBLIC_*` values are fixed at build time: they must be the test environment's, never production's.
- Expo's template signs the Android release variant with the debug key, so it installs over the debug build. With another
  key the install fails (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`): uninstall the app first.
- `expo run:android` builds only the device's CPU type for debug variants, but all of them for release, so the first
  release build is slow. Not tried here: `ORG_GRADLE_PROJECT_reactNativeArchitectures=arm64-v8a` in front of the command
  (`x86_64` on Intel) limits it.

### Metro

```sh
CI=1 npx expo start --port 8081          # from the worktree; CI=1 keeps it non-interactive
curl -sf http://localhost:8081/status     # "packager-status:running"
```

- Start Metro **before** `expo run:*`. With nothing on 8081, SDK 54's `expo run:ios --no-bundler` started its own Metro
  and kept running; with Metro already up it only builds, installs and exits. Debug builds load JS from Metro at launch.
- If `expo start` says `Port 8081 is running this app in another window`, a Metro for this project is already up (reuse
  it if it serves the worktree); in CI mode it does not offer another port and exits.
- Prewarm the bundle so the first flow does not time out. The path is package.json `main` without the extension:
  `curl -sf "http://localhost:8081/node_modules/expo-router/entry.bundle?platform=<android|ios>&dev=true&minify=false" -o /dev/null`
  for expo-router apps (`main: "expo-router/entry"`), `/index.bundle?...` for `main: "index.js"`. A wrong path returns 404.
  A cold bundle took ~20 s here (1,100 modules).
- Android emulator: debug builds reach Metro at `10.0.2.2:8081`; if the app shows "Unable to load script", run
  `adb -s <serial> reverse tcp:8081 tcp:8081`.
- `expo run:*` opens the app with `<scheme>://expo-development-client/?url=...` after installing, even without
  `expo-dev-client`. Ignore that first screen: flows start with `launchApp`.
- Projects with `expo-dev-client` open a launcher first: open the app with
  `<scheme>://expo-development-client/?url=http%3A%2F%2F<host>%3A8081` (`host` = `10.0.2.2` on the Android emulator,
  `localhost` on iOS).
- Build times measured on a small Expo test app (M-series Mac, 8 cores): Android cold 11 min, warm Gradle cache 6 min; iOS cold
  15+ min (pods + compile), incremental 47 s.

## Bare React Native

```sh
npx react-native run-android --mode debug --no-packager   # or: cd android && ./gradlew assembleDebug
cd ios && pod install && cd .. && npx react-native run-ios --mode Debug --no-packager --udid <UDID>
npx react-native start --port 8081
```

Check the exact flags with `npx react-native run-android --help` in the project: they changed between RN versions
(`--variant` → `--mode`). If unsure, use Gradle/xcodebuild directly and install the artifact.

## What counts as `native` (changed-file category)

The list only sorts changed files; the skill always builds (after a JS-only change an incremental build took 17–31 s on a
mid-size Expo app). A change is native when it touches any of:
- `android/**`, `ios/**`, `*.gradle`, `*.gradle.kts`, `gradle.properties`, `Podfile`, `Podfile.lock`, `*.podspec`
- `modules/**/android/**`, `modules/**/ios/**`, `expo-module.config.json` (local Expo modules)
- `app.json` / `app.config.*` fields other than pure JS config (plugins, permissions, scheme, ids, splash, icons)
- package.json dependencies that contain native code (have `android/`, `ios/`, a `*.podspec`, or an Expo config plugin)
- `patches/**` that patch a native dependency

`babel.config.*` and `metro.config.*` are `config/deps`: JS-side, but they change what is bundled.

## App map: reading the router

### expo-router
- Routes are files under `app/` (or `src/app/`). `_layout.tsx` defines navigators; `(group)` folders do not appear in
  the URL; `[id].tsx` is a dynamic segment; `+not-found.tsx`, `+html.tsx` are special.
- One area per top-level feature (a group or a top-level folder), not per file.
- Guards: a `_layout.tsx` that returns `<Redirect>` without a session means "logged in" is a precondition.
- Deep links: `<scheme>://<path>` where `scheme` is `expo.scheme` in app.json. Groups are dropped from the path.
- List routes: `find app src/app -name '*.tsx' 2>/dev/null | grep -v '/_'`.

### React Navigation
- Find navigators: `grep -rn "create\(Native\)\?\(Stack\|BottomTab\|Drawer\|MaterialTopTab\)Navigator" src`.
- Screens: `<Stack.Screen name="Checkout" component={CheckoutScreen} />` → area by feature folder of the component.
- Static config (v7): `createNativeStackNavigator({ screens: { Checkout: CheckoutScreen } })`.
- Deep links: the `linking` prop on `NavigationContainer` (`prefixes`, `config.screens`); screens without a mapping
  need `steps` instead of `deepLink`.
- Auth: conditional screens (`isSignedIn ? <App/> : <Auth/>`) mark the precondition.

### Not read
Android manifest activities and navigation graphs, iOS storyboards / SwiftUI NavigationStack, Flutter GoRouter.
For these projects, build the map from feature folders and ask the user to confirm it.
