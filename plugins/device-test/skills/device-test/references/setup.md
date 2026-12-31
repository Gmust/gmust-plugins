# Setup per OS

device-test never installs system software. Show the user the commands for their OS and what `doctor` reported
missing. Everything below is run by the user.

| Need | macOS | Linux | Windows |
|---|---|---|---|
| Android | yes | yes | yes |
| iOS simulator | yes (Xcode) | no | no |
| Maestro | `curl -fsSL "https://get.maestro.mobile.dev" \| bash` or Homebrew | same curl script | native install (below), not WSL |
| Java | 17+ (`JAVA_HOME` set) | 17+ | 17+ |

## Java 17+

Maestro and Android builds need a JDK 17 or newer, with `JAVA_HOME` pointing at it.
- macOS: `brew install openjdk@17` (then follow brew's `JAVA_HOME` hint), or Android Studio's bundled JBR:
  `export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`.
- Linux: `sudo apt install openjdk-17-jdk` (Debian/Ubuntu) or SDKMAN (`sdk install java 17-tem`).
- Windows: install Temurin 17 (`winget install EclipseAdoptium.Temurin.17.JDK`) and set `JAVA_HOME`.
- Check: `java -version`.

## Android SDK and an emulator

1. Install Android Studio (it installs the SDK, platform-tools and emulator), or the command-line tools only.
2. Set the SDK path:
   - macOS: `export ANDROID_HOME="$HOME/Library/Android/sdk"`
   - Linux: `export ANDROID_HOME="$HOME/Android/Sdk"`
   - Windows (PowerShell): `[Environment]::SetEnvironmentVariable("ANDROID_HOME", "$env:LOCALAPPDATA\Android\Sdk", "User")`
   - Add `$ANDROID_HOME/platform-tools` and `$ANDROID_HOME/emulator` to `PATH`.
3. Install an image and create an AVD (Apple Silicon / ARM: `arm64-v8a`; Intel/AMD: `x86_64`):
   ```sh
   sdkmanager "platform-tools" "emulator" "system-images;android-35;google_apis;arm64-v8a"
   avdmanager create avd -n Pixel_API_35 -k "system-images;android-35;google_apis;arm64-v8a" -d pixel_8
   ```
   `sdkmanager`/`avdmanager` live in `$ANDROID_HOME/cmdline-tools/latest/bin`.
4. Linux: VM acceleration uses KVM. Check it with `$ANDROID_HOME/emulator/emulator -accel-check` ("KVM … is installed and
   usable"); for permissions, follow your distribution's KVM install instructions.
   Windows: enable "Windows Hypervisor Platform" in Windows Features.
5. Check: `emulator -list-avds`, then `scripts/boot-android.sh` / `scripts/boot-android.ps1`.

## Xcode and iOS simulators (macOS only)

1. Install Xcode from the App Store or developer.apple.com. Use the version your framework supports
   (Expo: `npx expo-doctor` and Expo's SDK reference list the required Xcode).
2. `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`
3. `xcodebuild -runFirstLaunch`
4. Install a simulator runtime: `xcodebuild -downloadPlatform iOS`
5. CocoaPods for React Native/Expo: `brew install cocoapods` (or `gem install cocoapods`).
6. Check: `xcrun simctl list devices available`, then `scripts/boot-ios.sh`.

## Maestro

- macOS / Linux: `curl -fsSL "https://get.maestro.mobile.dev" | bash`, then add `$HOME/.maestro/bin` to `PATH`.
  Homebrew alternative: `brew tap mobile-dev-inc/tap && brew install mobile-dev-inc/tap/maestro`.
- Windows: install natively (not in WSL: WSL cannot see the Windows emulator's adb by default). Download the
  latest `maestro.zip` from the GitHub releases of `mobile-dev-inc/maestro`, extract it (e.g. to
  `%USERPROFILE%\maestro`), and add its `bin` folder to `PATH`. Requires Java 17+.
- Check: `maestro --version`.

## GitHub CLI (for PR targets)

`brew install gh` / `winget install GitHub.cli` / distro package, then `gh auth login`.
Branch and `--working-tree` targets work without it.

## Machine size for both platforms at once

device-test runs Android and iOS at the same time when the machine has at least 8 CPU cores and 16 GB of RAM
(`doctor.sh` field `host.parallel`; threshold and override in `references/performance.md`). Smaller machines run
one platform after the other. Close heavy apps before a run: an emulator, a simulator and two builds share the RAM.

## After installing

Run `scripts/doctor.sh` (or `scripts/doctor.ps1`) again and check that the platform `status` is `ready`.
