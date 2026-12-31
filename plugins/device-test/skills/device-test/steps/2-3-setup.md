# Steps 2–3: setup and app map

Only when `.device-test/config.json` is missing or `--setup` is set. Otherwise just check it:
`node <skill>/scripts/validate-json.mjs <skill>/references/config-schema.json <repo>/.device-test/config.json`.

## 2. Setup

Detect first. Ask only about what you could not detect, all in one message, not one question at a time.

Detect:
- project type and app root (`references/project-types.md`);
- app ids, build commands, package manager;
- backend usage: API base URLs in env files and HTTP clients (fetch, axios, GraphQL clients), BaaS configs (Firebase, Supabase), a backend in the repo, login screens;
- deep link scheme and any existing Maestro flows;
- build inputs: `node <skill>/scripts/build-inputs.mjs scan <appRoot>` lists the env vars the build config reads (with the docs that mention them; read those sections) and git-ignored files such as `google-services.json`, which a worktree lacks. Names only, never values.

Then ask about the rest:
- **Build inputs:** which scanned env vars and local files a working test build needs (config `buildEnv`, `localFiles`). Propose the ones `app.config.*` or the setup docs require.
- **Backend:** `none` | `local` (start command, health URL) | `staging` (URL) | `mock`.
- **Login:** is it required, and which env vars hold the test credentials (names, not values)?
- **Login shortcut**, for when login is only a precondition, in priority order:
  1. a dev-only deep link or launch argument that injects a test session;
  2. a backend test mode;
  3. a UI login once per run, then reuse the app state across flows (no `clearState`).
- **Login as a test subject:** how each method can be exercised.
  - Email/password: through the UI.
  - OTP: fixed test codes (e.g. Firebase Auth test phone numbers). A mail/SMS catcher API (Mailpit, a staging inbox) is not supported.
  - Captcha: the provider's test keys in the test env.
  - OAuth (Google, Apple): test up to the provider sheet, then the callback through a deep link with a test token. The provider page itself is not tested.
  - Biometrics: simulator or emulator enrollment.
- **Test data and side effects:** a reset command or endpoint; which accounts are shared and which are disposable; actions that must never run on shared accounts (delete account, change password, mass notifications).
- **Seed data** or other preconditions.
- **Third-party flows to avoid or stub:** payments, SMS/OTP, push.
- **Release build** (optional, `releaseBuild` per platform, for `--release`): propose the command from `references/project-types.md`; it must use the test backend, never production.
- **Default platforms.**

Networking: from the Android emulator, the host's localhost is `10.0.2.2` (or use `adb -s <serial> reverse tcp:<port> tcp:<port>`). The iOS simulator reaches the host as `localhost`. Make sure the test build's env points at an address the device can reach.

Show the resulting config and write it after the user confirms. Example (an Expo app with a local backend):

```json
{
  "appRoot": ".",
  "projectType": "expo-prebuild",
  "packageManager": "npm",
  "android": { "appId": "com.example.app",
               "build": "npx expo run:android --variant debug --no-bundler --device ${DEVICE_NAME}",
               "releaseBuild": "npx expo run:android --variant release --no-bundler --device ${DEVICE_NAME}" },
  "ios": { "appId": "com.example.app", "build": "npx expo run:ios --configuration Debug --no-bundler --device ${DEVICE_ID}", "simulator": "iPhone 16" },
  "metro": { "start": "CI=1 npx expo start --port 8081", "port": 8081 },
  "backend": { "mode": "local", "start": "npm run server", "healthUrl": "http://localhost:4000/health" },
  "auth": { "required": true, "methods": ["email_password"],
            "secrets": ["TEST_USER_EMAIL", "TEST_USER_PASSWORD", "TEST_SESSION_TOKEN"],
            "shortcut": { "type": "deeplink", "value": "myapp://dev/session?token=${TEST_SESSION_TOKEN}" } },
  "data": { "reset": null, "sharedAccounts": ["TEST_USER_EMAIL"], "forbiddenOnShared": [] },
  "avoid": [], "permissions": [], "flowsDir": ".maestro",
  "budgetMinutes": 30, "maxScenariosPerPlatform": 5, "keepRuns": 20
}
```

In `build`, `${DEVICE_NAME}` is the AVD or simulator name and `${DEVICE_ID}` the adb serial or simulator UDID (`expo run:android --device` takes the AVD name, not the serial). The command runs in the worktree root. Env vars only the build needs may stand in front of it (`GOOGLE_SERVICES_JSON=./google-services.json npx …`); an Expo prebuild gets them too. For native or Flutter projects `build` can be any command. If it produces an artifact instead of installing, set `artifact` and install it yourself (`adb -s <serial> install -r <apk>`, `xcrun simctl install <udid> <app>`).

## 3. App map

The app map splits the app into logical areas, so a diff maps to what needs testing. Build it from these sources, in order:

1. **The router.** expo-router file tree; React Navigation navigator registrations (recipes in `references/project-types.md`). Android manifests/navigation graphs, iOS storyboards/SwiftUI and Flutter routes are not read: use feature folders and ask the user to confirm.
2. **The deep link config** (`expo.scheme`, React Navigation `linking`).
3. **Feature folders** (`features/`, `modules/`, `screens/`).
4. **Shared layers** (API client, store, design system, a backend in the repo), which several areas depend on.

One entry per area:

```json
{
  "id": "profile",
  "name": "Profile",
  "paths": ["src/app/(app)/profile.tsx", "src/app/(app)/profile/**"],
  "routes": ["/profile", "/profile/edit"],
  "reach": { "deepLink": null, "steps": ["open the session deep link", "tap the Profile tab"] },
  "preconditions": ["logged in"],
  "flows": [".maestro/edit-profile.yaml"],
  "sharedDeps": ["src/lib/api.ts", "src/lib/store.tsx"]
}
```

Show the map as a short list and let the user rename, merge or split areas before writing it. Later runs: propose an update, rather than guessing silently, when the diff touches routing files, adds screens, or changes runtime files that match no area.
