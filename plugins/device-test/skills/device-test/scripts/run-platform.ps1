# One platform's device-test pipeline on Windows (Android only: iOS needs macOS). Same flags, outputs and
# summary.json as run-platform.sh; see `run-platform.sh --help`. UNTESTED ON WINDOWS (run with stubs under pwsh on
# Linux only): see README.md.
# Exit 0 when summary.json was written, 1 on a real error ({"error":...}), 2 on bad usage.

$ErrorActionPreference = 'Continue'
function Fail([string]$msg, [int]$code = 1) { Write-Output (@{ error = $msg } | ConvertTo-Json -Compress); exit $code }
# A value flag needs a value that is not another flag; a numeric flag needs a positive number (07 and 1.5 too: --timeout
# is read with [int] as in v1.1, a port by report.mjs's Number(); as in the .sh scripts).
function Need([string]$flag, $v) { if ($null -eq $v -or "$v".StartsWith('--')) { Fail "$flag needs a value" 2 } }
function NeedNum([string]$flag, $v) { Need $flag $v; $n = 0.0; if (-not ([double]::TryParse("$v", [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and $n -gt 0)) { Fail "$flag needs a positive number" 2 } }

$platform = $null; $device = $null; $run = $null; $appId = ''; $deviceName = ''; $build = $null; $cwd = '.'
$strip = $false; $session = $null; $secrets = ''; $metroPort = ''; $backendPort = ''; $tag = ''; $retry = $true; $animations = 'keep'
$settings = ''; $variant = ''; $baseline = ''; $noRetry = $false; $waitFlows = 2400
$timeout = 1200; $envArgs = @(); $envNames = @(); $flows = @(); $flowsFrom = $null; $builtShaFile = $null; $prewarm = $null
$i = 0
while ($i -lt $args.Count) {
  $a = $args[$i]
  switch ($a) {
    { $_ -in @('-h', '--help') } { Write-Output 'Usage: run-platform.ps1 --platform android --device ID --run DIR [options] (FLOW... | --flows-from FILE); options as in run-platform.sh --help'; exit 0 }
    '--platform' { Need $a ($args[$i + 1]); $platform = $args[$i + 1]; $i += 2; continue }
    '--device' { Need $a ($args[$i + 1]); $device = $args[$i + 1]; $i += 2; continue }
    '--run' { Need $a ($args[$i + 1]); $run = $args[$i + 1]; $i += 2; continue }
    '--flows-from' { Need $a ($args[$i + 1]); $flowsFrom = $args[$i + 1]; $i += 2; continue }
    '--app-id' { Need $a ($args[$i + 1]); $appId = $args[$i + 1]; $i += 2; continue }
    '--device-name' { Need $a ($args[$i + 1]); $deviceName = $args[$i + 1]; $i += 2; continue }
    '--build' { Need $a ($args[$i + 1]); $build = $args[$i + 1]; $i += 2; continue }
    '--cwd' { Need $a ($args[$i + 1]); $cwd = $args[$i + 1]; $i += 2; continue }
    '--built-sha-file' { Need $a ($args[$i + 1]); $builtShaFile = $args[$i + 1]; $i += 2; continue }
    '--prewarm' { Need $a ($args[$i + 1]); $prewarm = $args[$i + 1]; $i += 2; continue }
    '--strip-secrets' { $strip = $true; $i += 1; continue }
    '--session' { Need $a ($args[$i + 1]); $session = $args[$i + 1]; $i += 2; continue }
    '-e' {
      Need $a ($args[$i + 1]); $v = $args[$i + 1]; if (-not $v) { Fail '-e needs NAME or NAME=VALUE' 2 }
      if ($v -match '=') { $envArgs += @('-e', $v) } else { $envArgs += @('-e', "$v=$([Environment]::GetEnvironmentVariable($v))") }
      $envNames += ($v -split '=')[0]; $i += 2; continue
    }
    '--secrets' { Need $a ($args[$i + 1]); $secrets = $args[$i + 1]; $i += 2; continue }
    '--metro-port' { NeedNum $a ($args[$i + 1]); $metroPort = $args[$i + 1]; $i += 2; continue }
    '--backend-port' { NeedNum $a ($args[$i + 1]); $backendPort = $args[$i + 1]; $i += 2; continue }
    '--tag' { Need $a ($args[$i + 1]); $tag = $args[$i + 1]; $i += 2; continue }
    '--settings' { Need $a ($args[$i + 1]); $settings = $args[$i + 1]; $i += 2; continue }
    '--variant' { Need $a ($args[$i + 1]); $variant = $args[$i + 1]; $i += 2; continue }
    '--baseline' { $baseline = '1'; $i += 1; continue }
    '--animations' { Need $a ($args[$i + 1]); $animations = $args[$i + 1]; if ($animations -notin @('keep', 'off')) { Fail '--animations must be keep or off' 2 }; $i += 2; continue }
    '--no-retry' { $noRetry = $true; $i += 1; continue }
    '--timeout' { NeedNum $a ($args[$i + 1]); $timeout = [int]$args[$i + 1]; $waitFlows = $timeout; $i += 2; continue }
    default { if ($a.StartsWith('-')) { Fail "unknown argument: $a" 2 }; $flows += $a; $i += 1 }
  }
}
if ($platform -ne 'android') { Fail '--platform must be android on Windows (iOS needs macOS)' 2 }
if (-not $device) { Fail '--device is required' 2 }
if (-not $run) { Fail '--run is required' 2 }
if ($flows.Count -eq 0 -and -not $flowsFrom) { Fail 'no flow files given (FLOW... or --flows-from)' 2 }
if ($flows.Count -gt 0 -and $flowsFrom) { Fail 'give FLOW... or --flows-from, not both' 2 }
foreach ($x in ($settings -split ',' | Where-Object { $_ })) {
  if ($x -notin @('dark', 'large-text', 'reduced-motion')) { Fail "--settings: unknown setting $x (dark, large-text, reduced-motion)" 2 }
  if ($x -eq 'reduced-motion') { $animations = 'off' }
}
if (-not $variant) { $variant = $settings -replace ',', '+' }
if ($variant -cmatch '[^a-z0-9+-]') { Fail '--variant takes a-z, 0-9, + and -' 2 }
# A plain --tag is a later attempt; a variant or the old code is a condition of its own, with its own solo retries.
if ($variant -or $baseline) { if (-not $tag) { $tag = (@($(if ($baseline) { 'base' }), $variant) | Where-Object { $_ }) -join '-' } } elseif ($tag) { $retry = $false }
if ($noRetry) { $retry = $false }
if (-not (Get-Command maestro -ErrorAction SilentlyContinue)) { Fail 'maestro not found on PATH' }
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Fail 'node not found on PATH' }
# A secret without a value would silently escape redaction (env file not loaded): stop before anything runs.
foreach ($n in ($secrets -split ',' | Where-Object { $_ })) { if (-not [Environment]::GetEnvironmentVariable($n)) { Fail "no value in the environment for secret ${n}: load the env file (nothing was run)" } }
New-Item -ItemType Directory -Force -Path $run | Out-Null
$run = (Resolve-Path $run).Path
if ($flowsFrom) { $flowsFrom = [IO.Path]::GetFullPath($flowsFrom) }
if ($builtShaFile) { $builtShaFile = [IO.Path]::GetFullPath($builtShaFile) }

$skill = Split-Path $PSScriptRoot -Parent
$sfx = if ($tag) { "-$tag" } else { '' }
$logd = Join-Path $run "logs\$platform"
New-Item -ItemType Directory -Force -Path $logd, (Join-Path $run 'junit'), (Join-Path $run 'artifacts') | Out-Null
$log = Join-Path $logd "run$sfx.log"; $state = Join-Path $logd "state$sfx.tsv"; Set-Content -Path $state -Value $null
Remove-Item (Join-Path $logd "summary$sfx.json") -ErrorAction SilentlyContinue   # a repeated pipeline: `wait` must not read the old result
function Ts { '{0:F3}' -f ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000.0) }
function Log([string]$m) { Add-Content -Path $log -Value "$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')) $m" }
function State { Add-Content -Path $state -Value ($args -join "`t") }
State meta platform $platform; State meta device $device; State meta device_name $deviceName; State meta app_id $appId
State meta tag $tag; State meta metro_port $metroPort; State meta backend_port $backendPort; State meta secrets $secrets
State meta started (Ts); State meta variant $variant; State meta baseline $baseline

$adb = $null
foreach ($d in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)) { if ($d -and (Test-Path (Join-Path $d 'platform-tools\adb.exe'))) { $adb = Join-Path $d 'platform-tools\adb.exe'; break } }
if (-not $adb) { $c = Get-Command adb -ErrorAction SilentlyContinue; if ($c) { $adb = $c.Source } }
if (-not $adb) { Fail 'adb not found' }

# Device settings for the run (restored at the end): ANR/crash dialogs hidden; animation scales 0 with --animations off
# or --settings reduced-motion; night mode and text size with --settings.
$runSettings = [ordered]@{ hide_error_dialogs = '1' }; $asked = [ordered]@{}
if ($animations -eq 'off') { foreach ($k in 'window_animation_scale', 'transition_animation_scale', 'animator_duration_scale') { $runSettings[$k] = '0' } }
if (($settings -split ',') -contains 'dark') { $asked['night_mode'] = 'yes' }
if (($settings -split ',') -contains 'large-text') { $asked['font_scale'] = '1.3' }
foreach ($k in $asked.Keys) { $runSettings[$k] = $asked[$k] }
function Get-Setting([string]$k) {
  if ($k -eq 'night_mode') { return ("$(& $adb -s $device shell cmd uimode night 2>$null)" -replace '^Night mode:\s*', '').Trim() }
  $ns = if ($k -eq 'font_scale') { 'system' } else { 'global' }
  "$(& $adb -s $device shell settings get $ns $k 2>$null)".Trim()
}
function Put-Setting([string]$k, [string]$v) {
  if ($k -eq 'night_mode') { & $adb -s $device shell cmd uimode night $v 2>$null | Out-Null; return }
  $ns = if ($k -eq 'font_scale') { 'system' } else { 'global' }
  if (-not $v -or $v -eq 'null') { & $adb -s $device shell settings delete $ns $k 2>$null | Out-Null } else { & $adb -s $device shell settings put $ns $k $v 2>$null | Out-Null }
}
function SettingsNow { ($runSettings.Keys | ForEach-Object { "$_=$(Get-Setting $_)" }) -join ' ' }
# A running app may keep the old text size and motion setting: it must not run across a change.
function Stop-App { if ($settings -and $appId) { & $adb -s $device shell am force-stop $appId 2>$null | Out-Null } }
$script:settingsBefore = $null
function Restore-Settings {
  if (-not $script:settingsBefore) { return }
  foreach ($p in ($script:settingsBefore -split ' ')) { $k, $v = $p -split '=', 2; Put-Setting $k $v }
  $script:settingsBefore = $null
  Stop-App
  $after = SettingsNow; Log "device settings after: $after"; State settings after $after
}
$before = SettingsNow
if ($before -match '(^| )night_mode=( |$)') { Fail "cannot read night_mode of ${device}: --settings is not supported there (nothing was changed)" }
$script:settingsBefore = $before
Log "device settings before: $before"; State settings before $before
foreach ($k in $runSettings.Keys) { Put-Setting $k $runSettings[$k] }
$during = SettingsNow; Log "device settings during: $during"; State settings during $during
foreach ($k in $asked.Keys) { if ((Get-Setting $k) -ne $asked[$k]) { Restore-Settings; Fail "$device did not take $k=$($asked[$k]) (now: $during)" } }
Stop-App
State meta reverse_before ((& $adb -s $device reverse --list 2>$null | ForEach-Object { ($_ -split '\s+')[1] }) -join ',')
function Summarize {
  Restore-Settings
  State meta ended (Ts)
  $nodeArgs = @("$skill/scripts/report.mjs", 'summarize', $run, $platform); if ($tag) { $nodeArgs += @('--tag', $tag) }
  & node @nodeArgs
}
# Runs a process with a time limit; returns @(exitCode, timedOut).
function Run-Limited([string]$file, [string[]]$argList, [string]$out, [string]$dir) {
  $p = Start-Process -FilePath $file -ArgumentList $argList -WorkingDirectory $dir -RedirectStandardOutput $out -RedirectStandardError "$out.err" -NoNewWindow -PassThru
  if (-not $p.WaitForExit($timeout * 1000)) { & taskkill /T /F /PID $p.Id | Out-Null; return @(124, 1) }
  Get-Content "$out.err" -ErrorAction SilentlyContinue | Add-Content $out; Remove-Item "$out.err" -ErrorAction SilentlyContinue
  return @($p.ExitCode, 0)
}

try {
  $prewarmJob = $null
  if ($prewarm) { $prewarmJob = Start-Job { param($u) $t0 = Get-Date; try { $c = (Invoke-WebRequest -UseBasicParsing $u).StatusCode } catch { $c = 0 }; @($c, ((Get-Date) - $t0).TotalSeconds) } -ArgumentList $prewarm }
  if ($build) {
    $t0 = Ts; Log "build: $build (cwd $cwd)"
    $env:DEVICE_ID = $device; $env:DEVICE_NAME = $deviceName
    $saved = @{}
    if ($strip) { foreach ($n in ($secrets -split ',' | Where-Object { $_ })) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); Remove-Item "Env:$n" -ErrorAction SilentlyContinue } }
    $r = Run-Limited 'cmd.exe' @('/c', $build) (Join-Path $logd "build$sfx.log") $cwd
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    State phase build_install $t0 (Ts); State build exit $r[0]; State build timed_out $r[1]
    Log "build exit $($r[0])"
    if ($r[0] -ne 0) { Summarize; exit 0 }
    if ($builtShaFile) { (& git -C $cwd rev-parse HEAD) | Set-Content $builtShaFile }
    "$(& git -C $cwd rev-parse HEAD 2>$null)" | Set-Content (Join-Path $logd 'installed-sha')
  }
  # The commit on the device: the last successful build of this run (pipelines without --build test the same app).
  $installed = Join-Path $logd 'installed-sha'
  if (Test-Path $installed) { State meta sha "$(Get-Content $installed -TotalCount 1)" }
  if ($prewarmJob) { $pw = Receive-Job -Wait $prewarmJob; State prewarm $pw[0] (Ts) (Ts) }

  # hide_error_dialogs only stops new dialogs: close one that is already up (Wait, else Close app), as run-platform.sh does.
  function Error-Dialog { $m = [regex]::Match("$(& $adb -s $device shell dumpsys window windows 2>$null)", 'Application (Not Responding|Error): [A-Za-z0-9._:]+'); if ($m.Success) { $m.Value } }
  function Clear-ErrorDialogs {
    foreach ($n in 1..3) {
      $d = Error-Dialog; if (-not $d) { return }
      $xml = "$(& $adb -s $device exec-out uiautomator dump /dev/tty 2>$null)"; $hit = $null
      foreach ($id in 'aerr_wait', 'aerr_close') {
        foreach ($node in [regex]::Matches($xml, '<node [^>]*>')) {
          $b = [regex]::Match($node.Value, 'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"')
          if (-not $hit -and $b.Success -and $node.Value.Contains("resource-id=`"android:id/$id`"")) { $hit = @($id, [int](([int]$b.Groups[1].Value + [int]$b.Groups[3].Value) / 2), [int](([int]$b.Groups[2].Value + [int]$b.Groups[4].Value) / 2)) }
        }
      }
      if (-not $hit) { break }
      & $adb -s $device shell input tap $hit[1] $hit[2] 2>$null | Out-Null
      Log "system dialog '$d' dismissed before Maestro ($($hit[0]))"; State note "system dialog '$d' was on screen before Maestro; dismissed ($($hit[0]))"
      Start-Sleep -Seconds 2
    }
    $d = Error-Dialog; if ($d) { Log "system dialog '$d' is still on screen"; State note "system dialog '$d' is still on screen: flows may fail behind it (class env)" }
  }
  Clear-ErrorDialogs

  if ($flowsFrom) {
    $t0 = Ts; $deadline = (Get-Date).AddSeconds($waitFlows)
    while (-not (Test-Path $flowsFrom)) {
      if ((Get-Date) -gt $deadline) { State phase wait_flows $t0 (Ts); State note "no flow list after ${waitFlows}s: $flowsFrom"; Summarize; exit 0 }
      Start-Sleep -Seconds 1
    }
    State phase wait_flows $t0 (Ts)
    $base = Split-Path $flowsFrom -Parent
    $flows = @(Get-Content $flowsFrom | ForEach-Object { ($_ -replace '#.*', '').Trim() } | Where-Object { $_ } | ForEach-Object { if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path $base $_ } })
  }
  foreach ($f in $flows) { if (-not (Test-Path $f)) { State note "flow not found: $f"; Summarize; exit 1 } }
  $flows = @($flows | ForEach-Object { (Resolve-Path $_).Path })
  if ($session) { if (-not (Test-Path $session)) { State note "session flow not found: $session"; Summarize; exit 1 }; $session = (Resolve-Path $session).Path }
  $all = @($flows + @($session | Where-Object { $_ }))
  $dups = @($all | ForEach-Object { Split-Path $_ -Leaf } | Group-Object | Where-Object Count -gt 1)
  if ($dups.Count) { State note "flow file names must be unique in one run: $($dups[0].Name)"; Summarize; exit 2 }
  $names = @($all | ForEach-Object {
    $m = Select-String -Path $_ -Pattern '^name:\s*(.+)$' | Select-Object -First 1
    if ($m) { $m.Matches[0].Groups[1].Value.Trim() } else { [IO.Path]::GetFileNameWithoutExtension($_) } } | Group-Object | Where-Object Count -gt 1)
  if ($names.Count) { State note "flow names must be unique in one run: $($names[0].Name)"; Summarize; exit 2 }
  State meta session "$session"
  foreach ($f in $flows) { State flow $f }
  # Content hashes tell an identical rerun (flaky) from a fixed flow (test_bug) in report.mjs build.
  foreach ($l in @(& node "$skill/scripts/report.mjs" hash @all)) { $h, $f = $l -split "`t", 2; State hash $f $h }
  # Pass to Maestro only the secrets the flows reference as ${NAME}; redact all of them.
  if (-not $strip -and $secrets) {
    $used = @($all | ForEach-Object { Split-Path $_ -Parent } | Sort-Object -Unique | ForEach-Object { Get-ChildItem -Recurse -File -Path $_ -Include *.yaml, *.yml } | Select-String -Pattern '\$\{([A-Za-z_][A-Za-z0-9_]*)\}' -AllMatches | ForEach-Object { $_.Matches } | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    foreach ($n in ($secrets -split ',' | Where-Object { $_ })) {
      if ($envNames -contains $n -or $used -notcontains $n) { continue }
      $envArgs += @('-e', "$n=$([Environment]::GetEnvironmentVariable($n))"); $envNames += $n
    }
  }
  State meta env ($envNames -join ',')
  $devTime = "$(& $adb -s $device shell "date +'%m-%d %H:%M:%S.000'" 2>$null)".Trim()

  function Run-Maestro([string]$kind, [string]$flow, [string]$junit, [string]$art, [string]$out, [string[]]$files) {
    Clear-ErrorDialogs
    $t0 = Ts
    $argList = @('--device', $device, 'test') + ($files | ForEach-Object { "`"$_`"" }) + @('--format', 'junit', '--output', "`"$junit`"", '--test-output-dir', "`"$art`"") + $envArgs
    $r = Run-Limited 'maestro' $argList $out (Get-Location).Path
    State run $kind $flow $junit $art $out $r[0] $t0 (Ts) $r[1]
    Log "maestro $kind $flow exit $($r[0])"
  }
  function Passed([string]$junit, [string]$f) {
    if (-not (Test-Path $junit)) { return $false }
    (Get-Content $junit -Raw) -match ('file="([^"]*[\\/])?' + [regex]::Escape((Split-Path $f -Leaf)) + '"[^>]*status="SUCCESS"')
  }
  $tMaestro = Ts
  $list = @(); if ($session) { $list += $session }; $list += $flows
  $junit = Join-Path $run "junit\$platform$sfx.xml"
  Run-Maestro 'main' '' $junit (Join-Path $run "artifacts\$platform$sfx") (Join-Path $logd "maestro$sfx.txt") $list
  $smokeOk = $true
  if ($session -and -not (Passed $junit $session)) {
    $b = [IO.Path]::GetFileNameWithoutExtension($session); $rj = Join-Path $run "junit\$platform$sfx-$b-rerun.xml"
    Run-Maestro 'session_retry' $session $rj (Join-Path $run "artifacts\$platform$sfx-$b-rerun") (Join-Path $logd "maestro$sfx-$b-rerun.txt") @($session)
    $smokeOk = Passed $rj $session
  }
  if ($retry -and $smokeOk) {
    foreach ($f in $flows) {
      if (Passed $junit $f) { continue }
      # A new flow that never passed yet fails mostly on its own mistakes: the agent reads the failure first.
      if (-not $variant -and -not $baseline -and (Select-String -Path $f -Pattern '^#\s*device-test\s+draft:' -Quiet)) { Log "no automatic retry for draft flow $(Split-Path $f -Leaf)"; continue }
      $b = [IO.Path]::GetFileNameWithoutExtension($f)
      $r = @(); if ($session -and -not (Select-String -Path $f -SimpleMatch (Split-Path $session -Leaf) -Quiet)) { $r += $session }; $r += $f
      Run-Maestro 'retry' $f (Join-Path $run "junit\$platform$sfx-$b-rerun.xml") (Join-Path $run "artifacts\$platform$sfx-$b-rerun") (Join-Path $logd "maestro$sfx-$b-rerun.txt") $r
    }
  }
  State phase maestro $tMaestro (Ts)

  $tLogs = Ts
  & $adb -s $device logcat -d -b crash -T $devTime 2>&1 | Set-Content (Join-Path $logd "crash$sfx.log")
  State log crash (Join-Path $logd "crash$sfx.log") "adb logcat -b crash since $devTime"
  & $adb -s $device logcat -d -b events -T $devTime 2>$null | Select-String -SimpleMatch ' am_anr ' | ForEach-Object { $_.Line } | Set-Content (Join-Path $logd "anr$sfx.log")
  State log anr (Join-Path $logd "anr$sfx.log") "am_anr events since $devTime (ANR dialogs are hidden during the run)"
  # Redact this platform's own files only (the other platform may still be writing its own).
  $targets = @(Get-ChildItem -Recurse -File -Path $logd) + @(Get-ChildItem -File -Path (Join-Path $run 'junit') -Filter "$platform$sfx*.xml") +
    @(Get-ChildItem -Directory -Path (Join-Path $run 'artifacts') -Filter "$platform$sfx*" | Get-ChildItem -Recurse -File)
  # Case-insensitive, as in run-platform.sh; values shorter than 4 characters only exactly.
  foreach ($n in ($secrets -split ',' | Where-Object { $_ })) {
    $v = [Environment]::GetEnvironmentVariable($n); if (-not $v) { continue }
    $re = [regex]::Escape($v); $ro = if ($v.Length -ge 4) { 'IgnoreCase, CultureInvariant' } else { 'None' }
    foreach ($t in $targets) {
      $c = [IO.File]::ReadAllText($t.FullName, [Text.Encoding]::GetEncoding(28591))
      if ([regex]::IsMatch($c, $re, $ro)) { [IO.File]::WriteAllText($t.FullName, [regex]::Replace($c, $re, "[REDACTED:$n]", $ro), [Text.Encoding]::GetEncoding(28591)) }
    }
  }
  State phase logs $tLogs (Ts)
  Summarize
} finally {
  Restore-Settings
}
