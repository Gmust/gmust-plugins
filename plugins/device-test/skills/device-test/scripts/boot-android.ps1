# Boot (or reuse) an Android emulator on Windows and wait for a full boot. Prints one JSON object on stdout.
# Same flags and output as boot-android.sh. Exit 0 on success, 1 on a real error ({"error":...}), 2 on bad usage.
# UNTESTED ON WINDOWS: see README.md.

$ErrorActionPreference = 'SilentlyContinue'
$avd = $null; $serial = $null; $watch = $false; $timeout = 300

function Fail([string]$msg, [int]$code = 1) { Write-Output (@{ error = $msg } | ConvertTo-Json -Compress); exit $code }
# A value flag needs a value that is not another flag; --timeout needs a positive number (07 and 1.5 too: it is read
# with [int] as in v1.1).
function Need([string]$flag, $v) { if ($null -eq $v -or "$v".StartsWith('--')) { Fail "$flag needs a value" 2 } }
function NeedNum([string]$flag, $v) { Need $flag $v; $n = 0.0; if (-not ([double]::TryParse("$v", [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and $n -gt 0)) { Fail "$flag needs a positive number" 2 } }

$i = 0
while ($i -lt $args.Count) {
  switch ($args[$i]) {
    { $_ -in @('-h', '--help', '-Help', '/?') } {
      @'
Usage: boot-android.ps1 [--avd NAME | --serial SERIAL] [--watch] [--timeout SEC]

  --avd NAME       AVD to use (default: first AVD from `emulator -list-avds`)
  --serial SERIAL  Use an already connected device/emulator (never started or stopped by us)
  --watch          Show the emulator window (default: headless, -no-window)
  --timeout SEC    Max seconds to wait for sys.boot_completed (default 300)

Output: {"serial","avd","api","release","started","pid","headless","boot_seconds","log"}
Stop an emulator you started with: adb -s <serial> emu kill
'@
      exit 0
    }
    '--avd' { Need $_ ($args[$i + 1]); $avd = $args[$i + 1]; $i += 2; continue }
    '--serial' { Need $_ ($args[$i + 1]); $serial = $args[$i + 1]; $i += 2; continue }
    '--watch' { $watch = $true; $i += 1; continue }
    '--timeout' { NeedNum $_ ($args[$i + 1]); $timeout = [int]$args[$i + 1]; $i += 2; continue }
    default { Write-Output (@{ error = "unknown argument: $($args[$i])" } | ConvertTo-Json -Compress); exit 2 }
  }
}

$sdk = $null
foreach ($d in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)) { if ($d -and (Test-Path $d)) { $sdk = $d; break } }
if (-not $sdk -and -not ($env:ANDROID_HOME -or $env:ANDROID_SDK_ROOT)) {
  $adbCmd = Get-Command adb -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($adbCmd) { $sdk = Split-Path (Split-Path $adbCmd.Source -Parent) -Parent }
  elseif (Test-Path (Join-Path $env:LOCALAPPDATA 'Android\Sdk')) { $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
}
$adb = if ($sdk) { Join-Path $sdk 'platform-tools\adb.exe' } else { $null }
$emu = if ($sdk) { Join-Path $sdk 'emulator\emulator.exe' } else { $null }
if (-not $adb -or -not (Test-Path $adb)) { Fail 'Android SDK not found (run doctor.ps1)' }

function Emulators { @(& $adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_ -match '^emulator-\S+\tdevice$' } | ForEach-Object { ($_ -split '\t')[0] }) }
function AvdOf([string]$s) { "$((& $adb -s $s emu avd name 2>$null | Select-Object -First 1))".Trim() }
function BootDone([string]$s) { "$((& $adb -s $s shell getprop sys.boot_completed 2>$null))".Trim() -eq '1' }

$start = Get-Date; $started = $false; $procId = $null; $log = $null
function Elapsed { [int]((Get-Date) - $start).TotalSeconds }

if ($serial) {
  $all = @(& $adb devices | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\t')[0] })
  if ($all -notcontains $serial) { Fail "device $serial is not connected" }
  $avd = AvdOf $serial
} else {
  if (-not (Test-Path $emu)) { Fail "emulator binary not found in $sdk\emulator" }
  $known = @(& $emu -list-avds 2>$null | Where-Object { $_ -and $_ -notmatch '^INFO' })
  if (-not $avd) { $avd = $known | Select-Object -First 1 }
  if (-not $avd) { Fail 'no AVD found; create one (see references/setup.md)' }
  if ($known -notcontains $avd) { Fail "AVD $avd does not exist" }
  foreach ($s in Emulators) { if ((AvdOf $s) -eq $avd) { $serial = $s; break } }
  if (-not $serial) {
    $before = Emulators
    $log = Join-Path $env:TEMP "device-test-emulator-$avd.log"
    $flags = @('-avd', $avd, '-no-snapshot-save', '-no-audio', '-no-boot-anim')
    if (-not $watch) { $flags += '-no-window' }
    $p = Start-Process -FilePath $emu -ArgumentList $flags -PassThru -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError "$log.err"
    $procId = $p.Id; $started = $true
    while (-not $serial) {
      if ($p.HasExited) { Fail "emulator exited early; see $log" }
      if ((Elapsed) -gt $timeout) { Fail "timeout waiting for emulator to appear in adb; see $log" }
      $now = @(& $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '^emulator-' } | ForEach-Object { ($_ -split '\t')[0] })
      foreach ($s in $now) { if ($before -notcontains $s) { $serial = $s; break } }
      Start-Sleep -Seconds 2
    }
  }
}

while (-not (BootDone $serial)) {
  if ((Elapsed) -gt $timeout) { Fail "timeout after ${timeout}s waiting for sys.boot_completed on $serial" }
  Start-Sleep -Seconds 3
}
& $adb -s $serial shell input keyevent 82 *> $null

$headless = $null
if ($started) { $headless = -not $watch }
$api = "$((& $adb -s $serial shell getprop ro.build.version.sdk 2>$null))".Trim()
$release = "$((& $adb -s $serial shell getprop ro.build.version.release 2>$null))".Trim()
Write-Output ([ordered]@{ serial = $serial; avd = $avd; api = $api; release = $release; started = $started; pid = $procId; headless = $headless; boot_seconds = (Elapsed); log = $log } | ConvertTo-Json -Compress)
exit 0
