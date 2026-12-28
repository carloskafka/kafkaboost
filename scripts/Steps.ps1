#Requires -Version 5.1
<#
.SYNOPSIS  Runs ONE step and reports it as machine-readable lines for the Electron app.
.DESCRIPTION
  Output protocol (stdout, one per line):
    LOG: <text>
    RESULT: <json {ok, message, code, args, data}>      (code/args = language-neutral i18n key + values; message = English fallback)
  Steps: detect | backup | get | vbs | apply | task | verify | health | fix | autostart | rollback | paths | cleanbackups | tweaks-list | tweak-preview | tweak-set | tweaks-recommended | cleanup-scan | cleanup-run | restore-list | restore-create | restore-open | sensors-state | sensors-get | sensors-read | hwinfo-state | hwinfo-check | hwinfo-get | hwinfo-start | hwinfo-stop | rammap-state | rammap-get | rammap-run | rammap-auto | rammap-history | memory-watch | cs2-state | cs2-gpu | cs2-autoexec | gpu-state | gpu-preview | gpu-apply | gpu-rollback | gpu-startup | fpscap-state | fpscap-scan | fpscap-preview | fpscap-enable | fpscap-mark | fpscap-revert | fpscap-watch | fpscap-stop | telemetry | session | advice
#>
param(
    [Parameter(Mandatory)][ValidateSet('setup-export', 'setup-preview', 'setup-apply', 'setup-revert', 'detect', 'backup', 'get', 'vbs', 'apply', 'task', 'verify', 'health', 'fix', 'autostart', 'rollback', 'paths', 'cleanbackups', 'tweaks-list', 'tweak-preview', 'tweak-set', 'tweaks-recommended', 'cleanup-scan', 'cleanup-run', 'restore-list', 'restore-create', 'restore-open', 'sensors-state', 'sensors-get', 'sensors-read', 'hwinfo-state', 'hwinfo-check', 'hwinfo-get', 'hwinfo-start', 'hwinfo-stop', 'rammap-state', 'rammap-get', 'rammap-run', 'rammap-auto', 'rammap-history', 'memory-watch', 'cs2-state', 'cs2-gpu', 'cs2-autoexec', 'gpu-state', 'gpu-preview', 'gpu-apply', 'gpu-rollback', 'gpu-startup', 'fpscap-state', 'fpscap-scan', 'fpscap-preview', 'fpscap-enable', 'fpscap-mark', 'fpscap-revert', 'fpscap-watch', 'fpscap-stop', 'telemetry', 'session', 'advice')][string]$Step,
    [string]$InstallDir,
    [string]$ZipPath,
    [string]$SettingsFile,
    [string]$TaskName,
    [switch]$DisableVBS,
    [switch]$RestoreVbs,
    [ValidateSet('status', 'on', 'off')][string]$Mode = 'status',   # autostart and gpu-startup steps
    [string]$AppExe,
    [string]$AppArgs,
    [string]$TweakId,
    [string]$TweakIds,         # tweak-preview: comma separated tweak ids (empty = the ones Apply recommended would apply)
    [ValidateSet('on', 'off')][string]$TweakMode = 'on',   # tweak-set step
    [switch]$AllowRisky,
    [switch]$GpuAutoTuningOff,      # gpu-apply: the user confirmed NVIDIA automatic tuning is off
    [switch]$GpuCloseAfterburner,   # gpu-apply / gpu-rollback: the user agreed to close MSI Afterburner
    [switch]$GpuOverwrite,          # gpu-apply / gpu-rollback: the user agreed to replace the curve in profile 1
    [string]$FpsExe,           # fpscap-preview / fpscap-mark: the game's file name (no folder)
    [string]$FpsPath,          # fpscap-mark: the game's full path, checked for anti-cheat before a cap (main process only)
    [string]$FpsName,          # fpscap-mark: the name shown for the game
    [string]$FpsClass,         # fpscap-preview / fpscap-mark: offline | online | anticheat | unsure
    [switch]$FpsCloseRtss,     # fpscap-enable / mark / revert: the user agreed to close RivaTuner
    [switch]$FpsOverwrite,     # fpscap-enable / mark / revert: the user agreed to replace profiles changed since our write
    [int]$FpsParentPid,        # fpscap-watch: the app's process id; the watch ends when it is gone (stop file: -SessionStopFile)
    [string]$CleanupIds,       # cleanup-run: comma separated target ids
    [string]$RestoreName,      # restore-create: description of the point
    [switch]$NoSafetyPoint,    # tweak-set / tweaks-recommended: do not create the safety restore point first
    [switch]$Download,         # get step: fetch ThrottleStop from TechPowerUp when it is not on the PC (the user agreed in the app); hwinfo-get: the user agreed to download HWiNFO
    [string]$HwinfoVersion,    # hwinfo-get: the version the user was shown and agreed to (refused when the page offers another)
    [switch]$UpdateIni,        # hwinfo-start: turn SensorsSM=1 on in the user's own HWiNFO64.INI (a timestamped .bak is made first)
    [string]$RammapAction,     # rammap-run: an action id from config\rammap.json (the switch itself is never taken from the caller)
    [int]$RammapAutoPct = 50,  # rammap-auto: clean when standby memory is at least this percent of the total (clamped 20-90)
    [int]$RammapAutoCooldownMin = 10,   # rammap-auto: minutes between two auto cleans (clamped 5-60)
    [string]$Cs2Exe,         # cs2-*: a cs2.exe the user picked (otherwise Steam is searched, read-only)
    [ValidateSet('on', 'off')][string]$Cs2Mode = 'on',   # cs2-gpu: apply / revert; cs2-autoexec: write / restore
    [string]$Cs2Options,       # cs2-autoexec on: comma separated option ids from config\cs2.json
    [string]$Cs2FpsMax,        # cs2-autoexec on: the number for the fps_max option
    [string]$SetupFile,        # setup-*: the setup file the user picked (the app's main process passes it, never the page)
    [switch]$LegionClose,      # setup-apply / setup-revert: the user agreed to close Lenovo Legion Toolkit
    [switch]$LegionActivate,   # setup-apply: make the KafkaBoost preset the active one
    [switch]$SetupOverwrite,   # setup-revert: the user agreed to replace settings changed since the apply
    [string]$SetupItems,       # setup-apply: comma separated parts to restore (legion,throttlestop); empty = all in the file
    [switch]$SetupDisableVbs,  # setup-apply: the user agreed to turn VBS off (WSL2 and Docker stop working)
    [switch]$SetupUntested,    # setup-apply: the user agreed to tuning values KafkaBoost has not tested
    [switch]$SetupGpuConsent,  # setup-apply / setup-revert: the user agreed to change the GPU curve (NVIDIA auto tuning off, Afterburner closed)
    [switch]$SetupRisky,       # setup-apply: the user agreed to Windows settings that lower security
    [string]$SessionStopFile,  # session: recording ends when this file appears
    [int]$SessionIntervalSec = 5,
    [int]$SessionMaxSec = 21600,
    [string]$AdviceHistoryFile # advice: JSON array of finished session results (written by the app)
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $SettingsFile) { $SettingsFile = Join-Path $root '..\config\ThrottleStop.settings.ini' }
. (Join-Path $root 'lib\Tuning.ps1')
. (Join-Path $root 'lib\Health.ps1')
. (Join-Path $root 'lib\Tweaks.ps1')
. (Join-Path $root 'lib\Cleanup.ps1')
. (Join-Path $root 'lib\Restore.ps1')
. (Join-Path $root 'lib\Sensors.ps1')
. (Join-Path $root 'lib\Gpu.ps1')
. (Join-Path $root 'lib\SetupFile.ps1')
. (Join-Path $root 'lib\Legion.ps1')
. (Join-Path $root 'lib\SetupTs.ps1')
function Add-TuningSummary($Report, [string]$Dir) {
    $ini = Join-Path $Dir 'ThrottleStop.ini'
    if (Test-Path -LiteralPath $ini) { $Report | Add-Member -NotePropertyName tuning -NotePropertyValue (Get-TsSummary @(Get-Content -LiteralPath $ini)) }
}
. (Join-Path $root 'lib\SetupExtras.ps1')
. (Join-Path $root 'lib\SetupRun.ps1')
. (Join-Path $root 'lib\Hwinfo.ps1')
. (Join-Path $root 'lib\Rammap.ps1')
. (Join-Path $root 'lib\Cs2.ps1')
. (Join-Path $root 'lib\FpsCap.ps1')
. (Join-Path $root 'lib\Session.ps1')
. (Join-Path $root 'lib\Advice.ps1')
$defaults = Get-Defaults
if (-not $InstallDir) { $InstallDir = $defaults.installDir }
if (-not $TaskName)   { $TaskName   = $defaults.taskName }
$InstallDir = Resolve-InstallDir $InstallDir $TaskName   # ThrottleStop may live elsewhere than the default folder

function Log($m) { Write-Output "LOG: $m" }
function Done($ok, $msg, $data = $null, $code = $null, $cargs = $null) {
    Write-Output ("RESULT: " + (@{ ok = [bool]$ok; message = $msg; code = $code; args = $cargs; data = $data } | ConvertTo-Json -Depth 8 -Compress))
}
function Complete-GpuStep($r) { Log "$($r.code): $($r.message)"; Done $r.ok $r.message $r.data $r.code $r.args }

try {
    $readOnly = ($Step -in 'detect', 'verify', 'health', 'paths', 'cleanbackups', 'tweaks-list', 'tweak-preview', 'tweak-set', 'tweaks-recommended', 'cleanup-scan', 'restore-list', 'restore-open', 'sensors-state', 'sensors-get', 'sensors-read', 'hwinfo-state', 'hwinfo-check', 'rammap-state', 'rammap-history', 'memory-watch', 'telemetry', 'session', 'advice', 'cs2-state', 'cs2-gpu', 'cs2-autoexec', 'setup-export', 'setup-preview') -or ($Step -eq 'autostart' -and $Mode -eq 'status')
    if ($Step -in 'rammap-get', 'rammap-run', 'rammap-auto' -and -not (Test-Admin)) { Done $false 'Administrator rights are required for this step. Restart the app as administrator.' $null 'msg.rammap.needsAdmin' @{}; return }
    if ($Step -in 'hwinfo-get', 'hwinfo-start', 'hwinfo-stop' -and -not (Test-Admin)) { Done $false 'Administrator rights are required for this step. Restart the app as administrator.' $null 'msg.hwinfo.needsAdmin' @{}; return }
    if (-not $readOnly -and $Step -notlike 'gpu-*' -and $Step -notlike 'fpscap-*' -and -not (Test-Admin)) { throw 'Administrator rights are required for this step. Restart the app as administrator.' }
    if (Test-Path -LiteralPath $SettingsFile) { $SettingsFile = (Resolve-Path -LiteralPath $SettingsFile).Path }
    switch ($Step) {
        'detect' {
            $hw = Get-HardwareInfo $InstallDir $TaskName
            Log "$($hw.manufacturer) $($hw.model) - $($hw.cpu)"
            Log $hw.osVersion
            if (-not $hw.cpuSupported) { Done $false 'This CPU is not an i9-14900HX. The tuning values are specific to that chip, so the app will not apply them.' $hw 'msg.detect.unsupported' @{}; return }
            if ($hw.modelVerified) { Done $true "Supported: $($hw.manufacturer) $($hw.model) with i9-14900HX." $hw 'msg.detect.supported' @{ manufacturer = $hw.manufacturer; model = $hw.model } }
            else { Done $true "Supported CPU (i9-14900HX), but the model is $($hw.model), not the verified 83DE. Proceed with care." $hw 'msg.detect.modelUnverified' @{ model = $hw.model } }
        }
        'backup' {
            $ini = Join-Path $InstallDir 'ThrottleStop.ini'
            if (Test-Path -LiteralPath $ini) {
                $bak = "$ini.bak_$(Get-Date -Format yyyyMMdd_HHmmss)"; Copy-Item -LiteralPath $ini $bak
                Log "backup: $bak"; Done $true 'ThrottleStop.ini backed up.' @{ file = $bak } 'msg.backup.done' @{}
            } else { Log 'no ThrottleStop.ini yet'; Done $true 'Nothing to back up yet (fresh install).' $null 'msg.backup.none' @{} }
        }
        'get' {
            $exe = Install-ThrottleStopBinaries $InstallDir $ZipPath -Download:$Download
            Log $exe; Done $true 'ThrottleStop is ready.' @{ exe = $exe } 'msg.get.ready' @{}
        }
        'vbs' {
            if ($DisableVBS) { Disable-Vbs; Log 'hypervisorlaunchtype=off, VBS=0, HVCI=0'; Done $true 'VBS/hypervisor disabled. Reboot required (also switch Memory integrity off in Windows Security).' $null 'msg.vbs.disabled' @{} }
            else { Log 'skipped by user'; Done $true 'Left unchanged. If the voltage controls stay locked, run this step again with VBS disabled.' $null 'msg.vbs.unchanged' @{} }
        }
        'apply' {
            Log "settings: $SettingsFile"
            $n = Merge-ThrottleStopSettings $InstallDir $SettingsFile
            Done $true "$n settings written to ThrottleStop.ini." @{ keys = $n } 'msg.apply.done' @{ keys = $n }
        }
        'task' {
            $u = Register-ThrottleStopTask $InstallDir $TaskName
            $exe = Join-Path $InstallDir 'ThrottleStop.exe'
            if (-not (Get-Process ThrottleStop -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })) { Start-Process -FilePath $exe -WorkingDirectory $InstallDir; Log 'ThrottleStop started' }
            Save-Baseline $InstallDir; Log 'baseline saved (Windows build at setup time)'
            Done $true "Autostart + 5-minute watchdog registered for $u." $null 'msg.task.done' @{ user = $u }
        }
        'verify' {
            $res = Test-Tuning $InstallDir $SettingsFile $TaskName
            $res | ForEach-Object { Log ("{0}: {1} ({2})" -f $_.name, $(if ($_.ok) { 'OK' } else { 'FAIL' }), $_.detail) }
            $bad = @($res | Where-Object { -not $_.ok }).Count
            if ($bad) { Done $false "$bad check(s) need attention." $res 'msg.verify.bad' @{ count = $bad } } else { Done $true 'Everything checks out.' $res 'msg.verify.ok' @{} }
        }
        'health' {
            $h = Get-HealthReport $InstallDir $SettingsFile $TaskName
            Add-TuningSummary $h $InstallDir
            $h.checks | ForEach-Object { Log ("{0}: {1} - {2}" -f $_.name, $(if ($_.ok) { 'OK' } else { 'ATTENTION' }), $_.detail) }
            $msg = switch ($h.verdict) { 'ok' { 'Your PC is still optimized.' } 'warn' { 'Mostly fine, one thing needs a look.' } default { 'The optimization is not fully in place.' } }
            Done ($h.verdict -ne 'fail') $msg $h ('msg.health.' + $h.verdict) @{}
        }
        'telemetry' {
            $tm = Get-TelemetrySnapshot
            Done $true $(if ($tm.available) { 'HWiNFO shared memory read.' } else { 'No live readings: HWiNFO is not sharing its sensors with this process.' }) $tm $(if ($tm.available) { 'msg.telemetry.ok' } else { 'msg.telemetry.unavailable' }) @{}
        }
        'session' {
            if (-not (Get-TelemetrySnapshot).available) { Done $false 'No live readings: HWiNFO is not sharing its sensors with this process.' $null 'msg.session.noSensors' @{}; return }
            $started = Get-Date
            $smp = Invoke-SessionRecording ([math]::Max(1, [math]::Min(60, $SessionIntervalSec))) $SessionStopFile ([math]::Max(10, $SessionMaxSec)) -OnSample { param($x) Write-Output ('LOG: SAMPLE ' + ($x | ConvertTo-Json -Compress)) }
            $sum = New-SessionSummary $smp
            $wh = Get-WheaSince $started
            $data = @{ summary = $sum; whea = $wh; startedAt = $started.ToString('s'); endedAt = (Get-Date).ToString('s') }
            Done $true 'Session recorded.' $data 'msg.session.done' @{ samples = $sum.samples }
        }
        'advice' {
            $hist = @()
            if ($AdviceHistoryFile -and (Test-Path -LiteralPath $AdviceHistoryFile)) { try { $hist = @(Get-Content -LiteralPath $AdviceHistoryFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $hist = @() } }
            $cap = Get-TurboCapMHz (Get-Content -LiteralPath $SettingsFile)
            $a = Get-BoostAdvice $hist ([int]$cap)
            Log "advice: $($a.verdict) ($($a.reason)), $($a.loadedSessions) loaded session(s)"
            Done $true "Advice: $($a.verdict)." $a ('msg.advice.' + $a.verdict) @{ reason = $a.reason }
        }
        'cs2-state' {
            $o = Get-Cs2Overview $Cs2Exe
            Log $(if ($o.found) { "cs2.exe: $($o.exe) ($($o.source))" } else { 'cs2.exe was not found' })
            Done $true $(if ($o.found) { 'Counter-Strike 2 found.' } else { 'Counter-Strike 2 was not found through Steam.' }) $o $(if ($o.found) { 'msg.cs2.found' } else { 'msg.cs2.notFound' }) @{}
        }
        'cs2-gpu' {
            $r = Set-Cs2GpuPreference $Cs2Exe ($Cs2Mode -eq 'on')
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r.data $r.code $r.args
        }
        'cs2-autoexec' {
            $r = if ($Cs2Mode -eq 'on') { Write-Cs2Autoexec $Cs2Exe @($Cs2Options -split '[,\s]+' | Where-Object { $_ }) $Cs2FpsMax } else { Restore-Cs2Autoexec $Cs2Exe }
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r.data $r.code $r.args
        }
        'fix' {
            $l = Invoke-Fix $InstallDir $SettingsFile $TaskName -DisableVbs:$DisableVBS
            $l | ForEach-Object { Log $_ }
            $h = Get-HealthReport $InstallDir $SettingsFile $TaskName
            Add-TuningSummary $h $InstallDir
            if ($h.verdict -eq 'ok') { Done $true 'Fixed. Your PC is optimized again.' $h 'msg.fix.ok' @{} }
            else { Done ($h.verdict -ne 'fail') 'Applied what was possible; some items still need attention (see the list).' $h 'msg.fix.partial' @{} }
        }
        'autostart' {
            $appTask = $defaults.appTaskName
            switch ($Mode) {
                'on'  { $uu = Register-AppAutostart $appTask $AppExe $AppArgs; Log "task $appTask registered for $uu"; Done $true 'The app now starts hidden in the system tray at logon.' @{ enabled = $true } 'msg.autostart.on' @{} }
                'off' { Unregister-AppAutostart $appTask; Log "task $appTask removed"; Done $true 'The app no longer starts with Windows.' @{ enabled = $false } 'msg.autostart.off' @{} }
                default {
                    $e = Get-AppAutostart $appTask
                    Done $true $(if ($e) { 'Starts with Windows.' } else { 'Does not start with Windows.' }) @{ enabled = $e } $(if ($e) { 'msg.autostart.statusOn' } else { 'msg.autostart.statusOff' }) @{}
                }
            }
        }
        'paths' {
            $exists = Test-Path -LiteralPath (Join-Path $InstallDir 'ThrottleStop.exe')
            Done $true $InstallDir @{ installDir = $InstallDir; found = $exists } 'msg.paths.ok' @{ dir = $InstallDir }
        }
        'cleanbackups' {
            $n = Remove-OldBackups $InstallDir 3
            Log "removed $n old backup(s) in $InstallDir"
            Done $true "Deleted $n old backup(s); the newest 3 were kept." @{ count = $n } 'msg.backups.deleted' @{ count = $n }
        }
        'tweaks-list' {
            $list = @(Get-TweakStatuses)
            Done $true "$($list.Count) tweaks." @{ tweaks = $list; admin = (Test-Admin); build = (Get-WindowsBuild) } 'msg.tweaks.listed' @{ count = $list.Count }
        }
        'tweak-preview' {
            $ids = @($TweakIds -split '[,\s]+' | Where-Object { $_ })
            if (-not $ids.Count) { $ids = @(Get-RecommendedTweaks | ForEach-Object { $_.id }) }
            $pv = @(Get-TweakPreview $ids)
            Done $true "$($pv.Count) tweak(s) previewed." @{ tweaks = $pv; admin = (Test-Admin); build = (Get-WindowsBuild) } 'msg.tweaks.previewed' @{ count = $pv.Count }
        }
        'tweak-set' {
            if (-not $TweakId) { throw 'tweak-set needs -TweakId.' }
            $sp = $null
            if ($TweakMode -eq 'on' -and -not $NoSafetyPoint -and (Test-FirstTweak)) { $sp = New-KbRestorePoint 'KafkaBoost: before the first tweak'; Log "restore point: $($sp.code)" }
            $r = Set-Tweak $TweakId ($TweakMode -eq 'on') -AllowRisky:$AllowRisky
            if ($sp) { $r | Add-Member -NotePropertyName restorePoint -NotePropertyValue $sp.code -Force }
            Log "$TweakId -> $TweakMode : $(if ($r.ok) { 'ok' } else { $r.error })"
            Done $r.ok $(if ($r.ok) { "Tweak $TweakId $(if ($TweakMode -eq 'on') { 'applied' } else { 'reverted' })." } else { $r.error }) $r $r.code @{ id = $TweakId }
        }
        'tweaks-recommended' {
            $sp = $null
            if (-not $NoSafetyPoint) { $sp = New-KbRestorePoint 'KafkaBoost: before Apply recommended'; Log "restore point: $($sp.code)" }
            $rs = @(Set-RecommendedTweaks)
            $bad = @($rs | Where-Object { -not $_.ok }).Count
            $rs | ForEach-Object { Log "$($_.id): $(if ($_.ok) { 'applied' } else { $_.error })" }
            Done ($bad -eq 0) "$($rs.Count - $bad) applied, $bad failed." @{ results = $rs; restorePoint = $(if ($sp) { $sp.code } else { $null }) } $(if ($bad) { 'msg.tweaks.recommendedPartial' } else { 'msg.tweaks.recommendedOk' }) @{ ok = ($rs.Count - $bad); failed = $bad }
        }
        'cleanup-scan' {
            $sizes = @(Get-CleanupSizes)
            $total = [int64]0; foreach ($s in $sizes) { if (-not $s.danger) { $total += $s.bytes } }
            Done $true "$([math]::Round($total / 1MB)) MB can be cleaned." @{ targets = $sizes; admin = (Test-Admin) } 'msg.cleanup.scanned' @{ mb = [math]::Round($total / 1MB) }
        }
        'cleanup-run' {
            $ids = @($CleanupIds -split '[,\s]+' | Where-Object { $_ })
            if (-not $ids.Count) { throw 'cleanup-run needs -CleanupIds.' }
            $res = @(Invoke-Cleanup $ids)
            $bytes = [int64]0; $files = 0; $skipped = 0
            foreach ($r in $res) { $bytes += $r.bytes; $files += $r.files; $skipped += $r.skipped; Log "$($r.id): $($r.files) files, $([math]::Round($r.bytes / 1MB, 1)) MB, $($r.skipped) skipped" }
            Done $true "Freed $([math]::Round($bytes / 1MB, 1)) MB ($files files, $skipped skipped)." @{ results = $res; bytes = $bytes; files = $files; skipped = $skipped } 'msg.cleanup.done' @{ mb = [math]::Round($bytes / 1MB, 1); files = $files; skipped = $skipped }
        }
        'restore-list' {
            if (-not (Test-Admin)) { Done $true 'Administrator rights are needed to read the restore points.' @{ admin = $false; points = @() } 'msg.restore.needsAdmin' @{}; return }
            try { $pts = @(Get-KbRestorePoints) } catch { Done $true 'System Protection looks off, or Windows returned no restore points.' @{ admin = $true; points = @() } 'msg.restore.none' @{}; return }
            Done $true "$($pts.Count) restore point(s)." @{ admin = $true; points = $pts } 'msg.restore.listed' @{ count = $pts.Count }
        }
        'restore-create' {
            $name = if ($RestoreName) { $RestoreName.Substring(0, [math]::Min(100, $RestoreName.Length)) } else { 'KafkaBoost' }
            $r = New-KbRestorePoint $name
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r $r.code @{}
        }
        'restore-open' {
            Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\rstrui.exe')
            Done $true 'System Restore opened.' $null 'msg.restore.opened' @{}
        }
        'sensors-state' {
            $st = Get-SensorState
            Done $true $(if ($st.installed) { "$($st.name) $($st.version) is installed." } else { "$($st.name) $($st.version) is not installed." }) $st $(if ($st.installed) { 'msg.sensors.installed' } else { 'msg.sensors.missing' }) @{ version = $st.version }
        }
        'sensors-get' {
            if (-not (Test-Admin)) { Done $false 'Administrator rights are required to install the sensor library.' $null 'msg.sensors.getNeedsAdmin' @{}; return }
            $cfg = Get-SensorConfig
            Log "downloading $($cfg.name) $($cfg.version) ($($cfg.url))"
            try { $r = Install-SensorSupport $cfg } catch {
                Log $_.Exception.Message
                Done $false $_.Exception.Message $null $(if ($_.Exception.Message -like 'SHA-256 mismatch*') { 'msg.sensors.hashMismatch' } else { 'msg.sensors.getFailed' }) @{ detail = $_.Exception.Message }
                return
            }
            Log "unpacked $($r.files) files to $($r.dir)"
            Done $true "$($cfg.name) $($cfg.version) installed." $r 'msg.sensors.installed' @{ version = $cfg.version }
        }
        'sensors-read' {
            $r = Get-SensorSnapshot
            Done $r.ok $r.message $r.data $r.code @{ detail = $r.message }
        }
        'hwinfo-state' {
            $st = Get-HwinfoState
            Done $true $(if ($st.installed) { "HWiNFO $($st.version) found ($($st.source))." } else { 'HWiNFO is not on this PC.' }) $st $(if ($st.installed) { 'msg.hwinfo.state.installed' } else { 'msg.hwinfo.state.missing' }) @{ version = $st.version }
        }
        'hwinfo-check' {
            $cfg = Get-HwinfoConfig
            try { $rel = Get-HwinfoRelease $cfg } catch {
                $c = $_.Exception.Data['code']; Log $_.Exception.Message
                Done $false $_.Exception.Message $null $(if ($c) { $c } else { 'msg.hwinfo.networkFailed' }) @{ detail = $_.Exception.Message }
                return
            }
            Done $true "HWiNFO $($rel.version) is the current portable build." $rel 'msg.hwinfo.checked' @{ version = $rel.version }
        }
        'hwinfo-get' {
            if (-not $Download -and -not $ZipPath) { Done $false 'Downloading HWiNFO needs your agreement in the app.' $null 'msg.hwinfo.consentNeeded' @{}; return }
            $cfg = Get-HwinfoConfig
            if ($HwinfoVersion -and $HwinfoVersion -notmatch '^[0-9]+\.[0-9]+$') { throw 'Bad -HwinfoVersion.' }
            if ($ZipPath) { Log "using $ZipPath (no download)" } else { Log "downloading HWiNFO from $($cfg.downloadPage)" }
            try { $r = Install-Hwinfo $cfg $HwinfoVersion $ZipPath } catch {
                $c = $_.Exception.Data['code']; $a = $_.Exception.Data['args']; Log $_.Exception.Message
                Done $false $_.Exception.Message $null $(if ($c) { $c } else { 'msg.hwinfo.getFailed' }) $(if ($a) { $a } else { @{ detail = $_.Exception.Message } })
                return
            }
            Log "signature OK ($($r.signer)); unpacked to $($r.dir); INI: $($r.ini)"
            Done $true "HWiNFO $($r.version) installed." $r 'msg.hwinfo.installed' @{ version = $r.version }
        }
        'hwinfo-start' {
            $r = Start-HwinfoApp (Get-HwinfoConfig) -UpdateIni:$UpdateIni
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r.data $r.code @{ detail = $r.message }
        }
        'hwinfo-stop' {
            $r = Stop-HwinfoApp
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r.data $r.code @{}
        }
        'rammap-state' {
            $cfg = Get-RammapConfig
            $st = Get-RammapState $cfg
            Done $true $(if ($st.installed) { 'RAMMap found.' } else { 'RAMMap is not on this PC.' }) @{ state = $st; memory = (Get-RammapMemory); actions = @($cfg.actions); source = [string]$cfg.zipUrl; signer = [string]$cfg.signer; license = [string]$cfg.license } $(if ($st.installed) { 'msg.rammap.state.installed' } else { 'msg.rammap.state.missing' }) @{}
        }
        'rammap-get' {
            if (-not $Download -and -not $ZipPath) { Done $false 'Downloading RAMMap needs your agreement in the app.' $null 'msg.rammap.consentNeeded' @{}; return }
            $cfg = Get-RammapConfig
            try { $r = Install-Rammap $cfg $ZipPath } catch {
                $c = $_.Exception.Data['code']; $a = $_.Exception.Data['args']
                Done $false $_.Exception.Message $null $(if ($c) { $c } else { 'msg.rammap.getFailed' }) $(if ($a) { $a } else { @{ detail = $_.Exception.Message } })
                return
            }
            Done $true 'RAMMap installed.' $r 'msg.rammap.installed' @{ version = $r.version }
        }
        'rammap-run' {
            $r = Invoke-RammapAction $RammapAction (Get-RammapConfig)
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r.data $r.code @{ detail = $r.message }
        }
        'rammap-auto' {
            $r = Invoke-RammapAutoClean $RammapAutoPct $RammapAutoCooldownMin (Get-RammapConfig)
            Log "$($r.code): $($r.message)"
            Done $r.ok $r.message $r.data $r.code @{ detail = $r.message }
        }
        'memory-watch' {
            # read-only live view for the Memory page: one reading per interval until the stop file appears (the app writes it when the page is left)
            $n = Watch-RammapMemory ([math]::Max(1, [math]::Min(60, $SessionIntervalSec))) $SessionStopFile ([math]::Max(10, [math]::Min(3600, $SessionMaxSec))) -OnSample { param($x) Write-Output ('LOG: MEM ' + ($x | ConvertTo-Json -Compress)) }
            Done $true "$n reading(s)." @{ samples = $n } 'msg.memory.watched' @{ samples = $n }
        }
        'rammap-history' {
            $h = @(Get-RammapHistory)
            Done $true "$($h.Count) record(s)." @{ history = $h } 'msg.rammap.history' @{ count = $h.Count }
        }
        'setup-export' { $script:TsDir = $InstallDir; $script:TsTaskName = $TaskName; Complete-GpuStep (Export-Setup $SetupFile) }
        'setup-preview' { $script:TsDir = $InstallDir; $script:TsTaskName = $TaskName; Complete-GpuStep (Get-SetupPreview $SetupFile) }
        'setup-apply' { $script:TsDir = $InstallDir; $script:TsTaskName = $TaskName; Complete-GpuStep (Invoke-SetupApply $SetupFile -Items $SetupItems -CloseLegion:$LegionClose -Activate:$LegionActivate -DisableVbs:$SetupDisableVbs -Untested:$SetupUntested -Gpu:$SetupGpuConsent -Risky:$SetupRisky) }
        'setup-revert' { $script:TsDir = $InstallDir; $script:TsTaskName = $TaskName; Complete-GpuStep (Invoke-SetupRevert -CloseLegion:$LegionClose -Overwrite:$SetupOverwrite -Gpu:$SetupGpuConsent) }
        'gpu-state' { Complete-GpuStep (Get-GpuState) }
        'gpu-preview' { Complete-GpuStep (Get-GpuPreview) }
        'gpu-apply' { Complete-GpuStep (Invoke-GpuApply -AllowRisky:$AllowRisky -AutoTuningOff:$GpuAutoTuningOff -CloseAfterburner:$GpuCloseAfterburner -Overwrite:$GpuOverwrite) }
        'gpu-rollback' { Complete-GpuStep (Invoke-GpuRollback -CloseAfterburner:$GpuCloseAfterburner -Overwrite:$GpuOverwrite) }
        'gpu-startup' { Complete-GpuStep (Set-GpuStartup -Mode $Mode -AllowRisky:$AllowRisky) }
        'fpscap-state' { Complete-GpuStep (Get-FpsState) }
        'fpscap-scan' { Complete-GpuStep (Get-FpsGames) }
        'fpscap-preview' { Complete-GpuStep (Get-FpsPreview -Exe $FpsExe -Class $(if ($FpsClass) { $FpsClass } else { 'offline' })) }
        'fpscap-enable' { Complete-GpuStep (Invoke-FpsEnable -CloseRtss:$FpsCloseRtss -Overwrite:$FpsOverwrite) }
        'fpscap-mark' { Complete-GpuStep (Set-FpsGame -Exe $FpsExe -Path $FpsPath -Name $FpsName -Class $FpsClass -CloseRtss:$FpsCloseRtss -Overwrite:$FpsOverwrite) }
        'fpscap-revert' { Complete-GpuStep (Invoke-FpsRevert -CloseRtss:$FpsCloseRtss -Overwrite:$FpsOverwrite) }
        'fpscap-watch' {
            # runs while the feature is on: keeps RivaTuner open except while a competitive game runs
            Complete-GpuStep (Watch-Fps ([math]::Max(1, [math]::Min(60, $SessionIntervalSec))) $SessionStopFile $FpsParentPid -OnEvent { param($e) Write-Output ('LOG: FPS ' + ($e | ConvertTo-Json -Compress)) })
        }
        'fpscap-stop' { Complete-GpuStep (Stop-FpsRtss) }
        'rollback' {
            $l = Invoke-Rollback $InstallDir $TaskName -RestoreVbs:$RestoreVbs
            $l | ForEach-Object { Log $_ }
            Done $true 'Rolled back.' $l 'msg.rollback.done' @{}
        }
    }
} catch { Done $false $_.Exception.Message }
