# device-test preflight for Windows (PowerShell 5.1+). Prints one JSON object on stdout.
# Same output shape as doctor.sh. Exit 0 even when tools are missing; exit 2 on bad usage.
# UNTESTED ON WINDOWS: see README.md.

$ErrorActionPreference = 'SilentlyContinue'

foreach ($a in $args) {
  if ($a -in @('-h', '--help', '-Help', '/?')) {
    @'
Usage: doctor.ps1 [--help]

Checks the local mobile toolchain and prints JSON:
  os, android{status,sdk,adb,emulator,avds,devices,missing,hints},
  ios{status,xcode,simulators,missing,hints}  (always unavailable on Windows),
  maestro, java, node, gh{installed,authenticated}

Android SDK lookup order: ANDROID_HOME, ANDROID_SDK_ROOT (if either is set, only that one is used),
then adb on PATH, then %LOCALAPPDATA%\Android\Sdk.
'@
    exit 0
  }
  Write-Output (@{ error = "unknown argument: $a" } | ConvertTo-Json -Compress)
  exit 2
}

function Find-Cmd([string]$name) {
  $c = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  return $null
}
function First-Match([string[]]$lines, [string]$pattern) {
  foreach ($l in $lines) { if ($l -match $pattern) { return $Matches[1] } }
  return $null
}

$commonMissing = @(); $commonHints = @()

# Java 17+
$javaExe = Find-Cmd 'java'
if ($env:JAVA_HOME -and (Test-Path (Join-Path $env:JAVA_HOME 'bin\java.exe'))) { $javaExe = Join-Path $env:JAVA_HOME 'bin\java.exe' }
$javaVer = $null
if ($javaExe) { $javaVer = First-Match (& $javaExe -version 2>&1 | ForEach-Object { "$_" }) 'version "([^"]+)"' }
$javaMajor = 0
if ($javaVer) { [int]::TryParse(($javaVer -split '\.')[0], [ref]$javaMajor) | Out-Null }
if ($javaMajor -lt 17) { $commonMissing += 'java17'; $commonHints += 'Install a JDK 17+ and set JAVA_HOME (see references/setup.md)' }

# Maestro (installed natively on Windows, not in WSL)
$maestroVer = $null
if (Find-Cmd 'maestro') { $maestroVer = First-Match (& maestro --version 2>$null | ForEach-Object { "$_" }) '^(\d+\.\d+\.\d+)' }
if (-not $maestroVer) { $commonMissing += 'maestro'; $commonHints += 'Install Maestro natively (not in WSL): see references/setup.md' }

$nodeVer = $null
if (Find-Cmd 'node') { $nodeVer = ((& node --version 2>$null) -replace '^v', '') }
$ghInstalled = [bool](Find-Cmd 'gh')
$ghAuth = $false
if ($ghInstalled) { & gh auth status *> $null; $ghAuth = ($LASTEXITCODE -eq 0) }

# Android
$aMissing = @() + $commonMissing; $aHints = @() + $commonHints
$sdk = $null
if ($env:ANDROID_HOME -or $env:ANDROID_SDK_ROOT) {
  foreach ($d in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)) { if ($d -and (Test-Path $d)) { $sdk = $d; break } }
  if (-not $sdk) { $aHints += "ANDROID_HOME/ANDROID_SDK_ROOT is set to a missing directory ($($env:ANDROID_HOME)$($env:ANDROID_SDK_ROOT))" }
} elseif (Find-Cmd 'adb') {
  $sdk = Split-Path (Split-Path (Find-Cmd 'adb') -Parent) -Parent
} elseif (Test-Path (Join-Path $env:LOCALAPPDATA 'Android\Sdk')) {
  $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
}
$adb = $null; $emu = $null; $adbVer = $null; $avds = @(); $devices = @()
if ($sdk -and (Test-Path (Join-Path $sdk 'platform-tools\adb.exe'))) { $adb = Join-Path $sdk 'platform-tools\adb.exe' }
if ($sdk -and (Test-Path (Join-Path $sdk 'emulator\emulator.exe'))) { $emu = Join-Path $sdk 'emulator\emulator.exe' }
if ($adb) {
  $adbVer = First-Match (& $adb version 2>$null | ForEach-Object { "$_" }) '^Version ([0-9.]+)'
  $devices = @(& $adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_ -match '\tdevice$' } | ForEach-Object { ($_ -split '\t')[0] })
} else {
  $aMissing += 'android-sdk'; $aHints += 'Install the Android SDK (Android Studio or cmdline-tools) and set ANDROID_HOME (see references/setup.md)'
}
if ($emu) {
  $avds = @(& $emu -list-avds 2>$null | Where-Object { $_ -and $_ -notmatch '^INFO' })
} elseif ($adb) {
  $aMissing += 'android-emulator'; $aHints += 'Install the emulator package: sdkmanager "emulator"'
}
if ($emu -and $avds.Count -eq 0 -and $devices.Count -eq 0) {
  $aMissing += 'avd'; $aHints += 'Create an AVD: avdmanager create avd -n Pixel_API_35 -k "system-images;android-35;google_apis;x86_64"'
}
$aStatus = 'ready'; if ($aMissing.Count -gt 0) { $aStatus = 'unavailable' }

$out = [ordered]@{
  os      = 'windows'
  android = [ordered]@{ status = $aStatus; sdk = $sdk; adb = $adbVer; emulator = [bool]$emu; avds = @($avds); devices = @($devices); missing = @($aMissing); hints = @($aHints) }
  ios     = [ordered]@{ status = 'unavailable'; xcode = $null; simulators = @(); missing = @('macos'); hints = @('iOS simulators need macOS with Xcode; iOS is unavailable on Windows') }
  maestro = $maestroVer
  java    = $javaVer
  node    = $nodeVer
  gh      = [ordered]@{ installed = $ghInstalled; authenticated = $ghAuth }
}
Write-Output ($out | ConvertTo-Json -Depth 5 -Compress)
exit 0
