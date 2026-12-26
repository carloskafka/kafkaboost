# GPU undervolt through an MSI Afterburner profile: the curve in [Profile1] of the NVIDIA profile file, applied with -Profile1.

$script:GpuConfigPath = Join-Path $PSScriptRoot '..\..\config\gpu.json'
$script:GpuLatin1 = [Text.Encoding]::GetEncoding(28591)   # one byte per character, so text edits keep every other byte
$script:GpuToleranceMHz = 0.5
$script:GpuCurvePoints = 127
$script:GpuCurveVersion = 0x00020000
$script:GpuHeaderBytes = 12
$script:GpuPointBytes = 12   # float32 mV, stock MHz, offset MHz

function Get-GpuConfig { Get-Content -LiteralPath $script:GpuConfigPath -Raw | ConvertFrom-Json }

$script:GpuInstallDir = $null   # default: the config folder under Program Files (x86)
$script:GpuDataDir = Join-Path ([string]$env:ProgramData) 'LegionTuning\gpu'

# seams: every side effect outside the data folder goes through one of these (the tests replace them all)
$script:GpuAdapter = { @(Get-CimInstance Win32_VideoController | ForEach-Object { [string]$_.Name }) }
$script:GpuProcesses = { @(Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension((Get-GpuConfig).exe)) -ErrorAction SilentlyContinue | Select-Object Id, Path) }
$script:GpuStop = { param($process) Stop-Process -Id $process.Id -Force -ErrorAction Stop }
$script:GpuStart = { param($exe) Start-Process -FilePath $exe -ArgumentList '-Profile1' -WorkingDirectory (Split-Path -Parent $exe) }
$script:GpuWriter = { param($path, $bytes) [IO.File]::WriteAllBytes($path, $bytes) }
$script:GpuWait = { param($milliseconds) Start-Sleep -Milliseconds $milliseconds }
$script:GpuLock = { param($dir) Set-SensorsAcl $dir }
$script:GpuTask = @{
    Get      = { param($name) Get-AppAutostart $name }
    Register = { param($name, $exe, $arguments, $delay) $null = Register-AppAutostart $name $exe $arguments $delay }
    Remove   = { param($name) Unregister-AppAutostart $name }
}

$script:GpuMessages = @{
    badFormat          = 'The Afterburner curve has a format KafkaBoost does not know.'
    noProfile          = 'No saved curve found. In MSI Afterburner click Save, then 1.'
    noTargetPoint      = 'The curve has no point near the target voltage.'
    offsetOutOfRange   = 'The offset needed at the target voltage is outside the allowed range.'
    lowerPointsAbove   = 'A point below the target voltage is already faster than the target.'
    state              = 'GPU undervolt state read.'
    preview            = 'Preview of the new curve. Nothing was written.'
    applied            = 'Profile written and apply command sent to MSI Afterburner.'
    rolledBack         = 'The previous Afterburner profile was restored.'
    'rollback.nothing' = 'Nothing to roll back.'
    'startup.statusOn' = 'The curve is applied when Windows starts.'
    'startup.statusOff' = 'The curve is not applied when Windows starts.'
    'startup.on'       = 'The curve will be applied when Windows starts.'
    'startup.off'      = 'The startup task was removed.'
    'startup.notApplied' = 'Apply the curve before turning on start with Windows.'
    riskyNeedsConsent  = 'Changing the GPU curve is risky and needs your agreement.'
    autoTuningConsent  = 'Confirm that NVIDIA automatic tuning is off.'
    needsAdmin         = 'Administrator rights are required for this step. Restart the app as administrator.'
    unsupported        = 'This feature was only made for the RTX 4090 Laptop GPU.'
    notInstalled       = 'MSI Afterburner is not installed.'
    severalProfiles    = 'Several NVIDIA profile files were found, so none is touched.'
    overwriteNeeded    = 'Profile 1 already holds another curve. It is only replaced with your agreement.'
    closeNeeded        = 'MSI Afterburner has to be closed first.'
    foreignAfterburner = 'Another copy of MSI Afterburner is running. Close it yourself.'
    closeFailed        = 'MSI Afterburner could not be closed.'
    applyFailed        = 'The curve was not applied. The previous profile is back.'
    restoreFailed      = 'The previous profile could not be written back.'
    changedSinceApply  = 'Profile 1 changed since the curve was applied. Restoring drops that change.'
    rollbackFailed     = 'The rollback did not finish.'
    failed             = 'The GPU step failed.'
}

function Stop-Gpu([string]$Code, $CodeArgs = @{}) {
    $e = New-Object System.Exception ([string]$script:GpuMessages[$Code])
    $e.Data['code'] = "msg.gpu.$Code"
    $e.Data['args'] = $CodeArgs
    throw $e
}

function ConvertFrom-GpuCfg([byte[]]$Bytes) { $script:GpuLatin1.GetString($Bytes) }
function ConvertTo-GpuCfgBytes([string]$Text) { , $script:GpuLatin1.GetBytes($Text) }

# the hex digits of VFCurve inside [Profile1] (never of another section)
function Find-GpuCurveHex([string]$Text) {
    $section = [regex]::Match($Text, '(?m)^\[Profile1\][ \t]*\r?$')
    if (-not $section.Success) { Stop-Gpu 'noProfile' }
    $start = $section.Index + $section.Length
    $next = ([regex]'(?m)^\[').Match($Text, $start)
    $end = if ($next.Success) { $next.Index } else { $Text.Length }
    $curve = ([regex]'(?m)^VFCurve=([0-9A-Fa-f]+)').Match($Text.Substring($start, $end - $start))
    if (-not $curve.Success) { Stop-Gpu 'noProfile' }
    return @{ index = $start + $curve.Groups[1].Index; hex = $curve.Groups[1].Value }
}

function ConvertFrom-GpuHex([string]$Hex) {
    $bytes = New-Object byte[] ([math]::Floor($Hex.Length / 2))
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16) }
    return , $bytes
}

function Assert-GpuCurveFormat([byte[]]$Bytes) {
    if ($Bytes.Length -lt $script:GpuHeaderBytes) { Stop-Gpu 'badFormat' @{ version = $null; count = 0 } }
    $version = [BitConverter]::ToUInt32($Bytes, 0)
    $count = [BitConverter]::ToUInt32($Bytes, 4)
    $complete = $Bytes.Length -ge $script:GpuHeaderBytes + $script:GpuCurvePoints * $script:GpuPointBytes
    if ($version -ne $script:GpuCurveVersion -or $count -ne $script:GpuCurvePoints -or [BitConverter]::ToUInt32($Bytes, 8) -ne 0 -or -not $complete) {
        Stop-Gpu 'badFormat' @{ version = ('0x{0:X8}' -f $version); count = [int]$count }
    }
}

function New-GpuPoint([double]$Mv, [double]$StockMHz, [double]$OffsetMHz) { [pscustomobject]@{ mv = $Mv; stockMHz = $StockMHz; offsetMHz = $OffsetMHz } }

function Get-GpuVfCurve([string]$Text) {
    $bytes = ConvertFrom-GpuHex (Find-GpuCurveHex $Text).hex
    Assert-GpuCurveFormat $bytes
    $points = for ($i = 0; $i -lt $script:GpuCurvePoints; $i++) {
        $at = $script:GpuHeaderBytes + $i * $script:GpuPointBytes
        New-GpuPoint ([BitConverter]::ToSingle($bytes, $at)) ([BitConverter]::ToSingle($bytes, $at + 4)) ([BitConverter]::ToSingle($bytes, $at + 8))
    }
    return , @($points)
}

# first point at targetMv or more, or -1 when that point is already above maxMv
function Find-GpuTargetIndex($Points, $Config) {
    for ($i = 0; $i -lt $Points.Count; $i++) {
        if ($Points[$i].mv -ge $Config.targetMv) { if ($Points[$i].mv -le $Config.maxMv) { return $i } else { return -1 } }
    }
    return -1
}

# target clock from the target point up; lower points stay as they are
function New-GpuTargetCurve($Points, $Config) {
    $at = Find-GpuTargetIndex $Points $Config
    if ($at -lt 0) { Stop-Gpu 'noTargetPoint' @{ mv = $Config.targetMv } }
    $mv = [int][math]::Round($Points[$at].mv)
    $offset = $Config.targetMHz - $Points[$at].stockMHz
    if ($offset -lt - $script:GpuToleranceMHz -or $offset -gt $Config.maxOffsetMHz + $script:GpuToleranceMHz) {
        Stop-Gpu 'offsetOutOfRange' @{ offset = [int][math]::Round($offset); mv = $mv }
    }
    $new = for ($i = 0; $i -lt $Points.Count; $i++) {
        $p = $Points[$i]
        if ($i -lt $at) {
            if ($p.stockMHz + $p.offsetMHz -gt $Config.targetMHz + $script:GpuToleranceMHz) { Stop-Gpu 'lowerPointsAbove' @{ mv = [int][math]::Round($p.mv) } }
            New-GpuPoint $p.mv $p.stockMHz $p.offsetMHz
        } else { New-GpuPoint $p.mv $p.stockMHz ($Config.targetMHz - $p.stockMHz) }
    }
    return [pscustomobject]@{ targetIndex = $at; targetMv = $mv; offsetAtTargetMHz = $offset; points = @($new) }
}

function Test-GpuIsTarget($Points, $Config) {
    $at = Find-GpuTargetIndex $Points $Config
    if ($at -lt 0) { return $false }
    $off = @($Points[$at..($Points.Count - 1)] | Where-Object { [math]::Abs($_.stockMHz + $_.offsetMHz - $Config.targetMHz) -gt $script:GpuToleranceMHz })
    return ($off.Count -eq 0)
}

function Get-GpuSlotKind($Points, $Config) {
    if (Test-GpuIsTarget $Points $Config) { return 'target' }
    if (@($Points | Where-Object { [math]::Abs($_.offsetMHz) -gt $script:GpuToleranceMHz }).Count -eq 0) { return 'stock' }
    return 'other'
}

# rewrites only the offset digits of the points that changed
function Set-GpuVfCurve([string]$Text, $Points) {
    $curve = Find-GpuCurveHex $Text
    $old = Get-GpuVfCurve $Text
    $hex = New-Object Text.StringBuilder $curve.hex
    for ($i = 0; $i -lt $Points.Count; $i++) {
        if ([single]$Points[$i].offsetMHz -eq [single]$old[$i].offsetMHz) { continue }
        $at = ($script:GpuHeaderBytes + $i * $script:GpuPointBytes + 8) * 2
        $new = [BitConverter]::ToString([BitConverter]::GetBytes([single]$Points[$i].offsetMHz)) -replace '-', ''
        [void]$hex.Remove($at, 8).Insert($at, $new)
    }
    return $Text.Substring(0, $curve.index) + $hex.ToString() + $Text.Substring($curve.index + $curve.hex.Length)
}

# ---- engine: each public function returns { ok, code, args, data, message } and never throws

function New-GpuResult([bool]$Ok, [string]$Code, $CodeArgs = @{}, $Data = $null) {
    [pscustomobject]@{ ok = $Ok; code = "msg.gpu.$Code"; args = $CodeArgs; data = $Data; message = [string]$script:GpuMessages[$Code] }
}

function Invoke-GpuGuarded([string]$Fallback, [scriptblock]$Action) {
    $ErrorActionPreference = 'Stop'
    try { & $Action } catch {
        $code = [string]$_.Exception.Data['code']
        if ($code) { New-GpuResult $false ($code -replace '^msg\.gpu\.', '') $_.Exception.Data['args'] }
        else { New-GpuResult $false $Fallback @{ detail = $_.Exception.Message } }
    }
}

function Get-GpuInstallDir($Config) {
    if ($script:GpuInstallDir) { return $script:GpuInstallDir }
    Join-Path ([string]${env:ProgramFiles(x86)}) $Config.folder
}
function Get-GpuExe($Config) { Join-Path (Get-GpuInstallDir $Config) $Config.exe }
function Get-GpuBackupPath { Join-Path $script:GpuDataDir 'original.cfg' }
function Get-GpuStatePath { Join-Path $script:GpuDataDir 'state.json' }

function Assert-GpuAdmin { if (-not (Test-Admin)) { Stop-Gpu 'needsAdmin' } }
function Assert-GpuRiskAccepted([switch]$AllowRisky) { if (-not $AllowRisky) { Stop-Gpu 'riskyNeedsConsent' } }

function Assert-GpuSupported($Config) {
    $names = @(& $script:GpuAdapter)
    if (-not ($names -like "*$($Config.gpuName)*")) { Stop-Gpu 'unsupported' @{ gpu = ($names -join ', ') } }
}

function Assert-GpuInstalled($Config) { if (-not (Test-Path -LiteralPath (Get-GpuExe $Config))) { Stop-Gpu 'notInstalled' } }

function Find-GpuProfileFile([string]$Dir, [string]$Pattern) {
    $found = @(if (Test-Path -LiteralPath $Dir) { Get-ChildItem -LiteralPath $Dir -File | Where-Object { $_.Name -like $Pattern } })
    if ($found.Count -eq 0) { Stop-Gpu 'noProfile' }
    if ($found.Count -gt 1) { Stop-Gpu 'severalProfiles' @{ count = $found.Count } }
    return $found[0].FullName
}

function Find-GpuSlotPath($Config) { Find-GpuProfileFile (Join-Path (Get-GpuInstallDir $Config) $Config.profileDir) $Config.profilePattern }

function Read-GpuSlot([string]$Path, $Config) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $text = ConvertFrom-GpuCfg $bytes
    $points = Get-GpuVfCurve $text
    return [pscustomobject]@{ path = $Path; bytes = $bytes; text = $text; points = $points; kind = (Get-GpuSlotKind $points $Config) }
}

function Open-GpuSlot($Config) {
    Assert-GpuSupported $Config
    Assert-GpuInstalled $Config
    Read-GpuSlot (Find-GpuSlotPath $Config) $Config
}

function Get-GpuSavedState {
    if (Test-Path -LiteralPath (Get-GpuStatePath)) { Get-Content -LiteralPath (Get-GpuStatePath) -Raw | ConvertFrom-Json }
}

function Test-GpuSameOffsets($Points, $Offsets) {
    for ($i = 0; $i -lt $Points.Count; $i++) {
        if ([math]::Abs($Points[$i].offsetMHz - $Offsets[$i]) -gt $script:GpuToleranceMHz) { return $false }
    }
    return $true
}

function Test-GpuMatchesState($Points, $State) { [bool]$State -and (Test-GpuSameOffsets $Points $State.offsets) }

function Get-GpuRunning { @(& $script:GpuProcesses) }   # callers wrap it in @(): one process would unroll

# closes only the Afterburner we detected; any other or unreadable path refuses
function Close-GpuAfterburner($Config, [bool]$Allowed) {
    $running = @(Get-GpuRunning)
    if (-not $running.Count) { return }
    $exe = Get-GpuExe $Config
    if (@($running | Where-Object { $_.Path -ne $exe }).Count) { Stop-Gpu 'foreignAfterburner' }
    if (-not $Allowed) { Stop-Gpu 'closeNeeded' }
    try { foreach ($process in $running) { $null = & $script:GpuStop $process } } catch { Stop-Gpu 'closeFailed' }
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if (-not @(Get-GpuRunning).Count) { return }
        $null = & $script:GpuWait 500
    }
    Stop-Gpu 'closeFailed'
}

function Start-GpuProfile($Config) { $null = & $script:GpuStart (Get-GpuExe $Config) }

# ---- state and preview (read only)

# a real $null for "no reading": an empty pipeline result would reach the app as {} instead of null
function Get-GpuReading([scriptblock]$Read) {
    try { $value = & $Read } catch { return $null }
    if ($null -eq $value) { return $null }
    return $value
}

# profile: missing | stock | target | other; anything unreadable is $null
function Get-GpuSlotReading($Config) {
    try {
        $slot = Read-GpuSlot (Find-GpuSlotPath $Config) $Config
        return @{ profile = $slot.kind; points = $slot.points }
    } catch {
        $missing = $_.Exception.Data['code'] -eq 'msg.gpu.noProfile'
        return @{ profile = $(if ($missing) { 'missing' } else { $null }); points = $null }
    }
}

function Get-GpuState {
    Invoke-GpuGuarded 'failed' {
        $config = Get-GpuConfig
        $names = @(Get-GpuReading { & $script:GpuAdapter } | Where-Object { $_ })
        $match = @($names -like "*$($config.gpuName)*")
        $slot = Get-GpuSlotReading $config
        $applied = Get-GpuReading {
            $state = Get-GpuSavedState
            if ($state -and $slot.points) { if (Test-GpuMatchesState $slot.points $state) { 'commandSent' } else { 'changed' } }
        }
        New-GpuResult $true 'state' @{} @{
            supported          = $(if ($names.Count) { [bool]$match.Count } else { $null })
            gpuName            = $(if ($match.Count) { $match[0] } else { $names[0] })
            installed          = Get-GpuReading { Test-Path -LiteralPath (Get-GpuExe $config) }
            profile            = $slot.profile
            applied            = $applied
            backup             = Get-GpuReading { Test-Path -LiteralPath (Get-GpuBackupPath) }
            startup            = Get-GpuReading { [bool](& $script:GpuTask.Get $config.taskName) }
            afterburnerRunning = Get-GpuReading { [bool]@(Get-GpuRunning).Count }
            admin              = [bool](Test-Admin)
        }
    }
}

function Get-GpuPreview {
    Invoke-GpuGuarded 'failed' {
        $config = Get-GpuConfig
        $slot = Open-GpuSlot $config
        $target = New-GpuTargetCurve $slot.points $config
        $points = for ($i = 0; $i -lt $slot.points.Count; $i++) {
            $old = $slot.points[$i]
            $new = $target.points[$i]
            @{ mv = $old.mv; stockMHz = $old.stockMHz; currentOffsetMHz = $old.offsetMHz; newOffsetMHz = $new.offsetMHz; newMHz = $new.stockMHz + $new.offsetMHz }
        }
        New-GpuResult $true 'preview' @{ mhz = $config.targetMHz; mv = $target.targetMv } @{
            targetMHz         = $config.targetMHz
            targetMv          = $target.targetMv
            offsetAtTargetMHz = $target.offsetAtTargetMHz
            alreadyTarget     = $slot.kind -eq 'target'
            needsOverwrite    = $slot.kind -eq 'other'
            points            = @($points)
        }
    }
}

# ---- apply

function Assert-GpuOverwriteAllowed($Slot, [switch]$Overwrite) { if ($Slot.kind -eq 'other' -and -not $Overwrite) { Stop-Gpu 'overwriteNeeded' } }

function Initialize-GpuDataDir {
    $null = New-Item -ItemType Directory -Force -Path $script:GpuDataDir
    if (-not (& $script:GpuLock $script:GpuDataDir)) { throw "Could not protect $script:GpuDataDir" }
}

# the first backup is kept for ever; a slot that already holds the target is backed up as stock. Returns $true when made now.
function New-GpuBackup($Slot) {
    Initialize-GpuDataDir
    if (Test-Path -LiteralPath (Get-GpuBackupPath)) { return $false }
    $bytes = $Slot.bytes
    if ($Slot.kind -eq 'target') {
        $stock = @($Slot.points | ForEach-Object { New-GpuPoint $_.mv $_.stockMHz 0 })
        $bytes = ConvertTo-GpuCfgBytes (Set-GpuVfCurve $Slot.text $stock)
    }
    [IO.File]::WriteAllBytes((Get-GpuBackupPath), $bytes)
    return $true
}

function Assert-GpuWritten([string]$Path, $Points) {
    $read = Get-GpuVfCurve (ConvertFrom-GpuCfg ([IO.File]::ReadAllBytes($Path)))
    if (-not (Test-GpuSameOffsets $read @($Points | ForEach-Object { $_.offsetMHz }))) { throw 'The curve read back differs from the one written.' }
}

function Undo-GpuApply($Config, $Slot, [bool]$Started, [bool]$MadeBackup, [string]$PreviousState) {
    try {
        if ($Started) { Close-GpuAfterburner $Config $true }
        $null = & $script:GpuWriter $Slot.path $Slot.bytes
    } catch { Stop-Gpu 'restoreFailed' @{ detail = $_.Exception.Message; backup = (Get-GpuBackupPath) } }
    if ($PreviousState) { [IO.File]::WriteAllText((Get-GpuStatePath), $PreviousState) }
    else { Remove-Item -LiteralPath (Get-GpuStatePath) -ErrorAction SilentlyContinue }
    if ($MadeBackup) { Remove-Item -LiteralPath (Get-GpuBackupPath) }
    Start-GpuProfile $Config
}

function Write-GpuCurve($Config, $Slot, $Target) {
    $previousState = if (Test-Path -LiteralPath (Get-GpuStatePath)) { [IO.File]::ReadAllText((Get-GpuStatePath)) }
    $madeBackup = New-GpuBackup $Slot
    $started = $false
    try {
        [IO.File]::WriteAllText((Get-GpuStatePath), (@{ offsets = @($Target.points | ForEach-Object { $_.offsetMHz }) } | ConvertTo-Json -Compress))
        $null = & $script:GpuWriter $Slot.path (ConvertTo-GpuCfgBytes (Set-GpuVfCurve $Slot.text $Target.points))
        Start-GpuProfile $Config
        $started = $true
        $null = & $script:GpuWait 3000
        Assert-GpuWritten $Slot.path $Target.points
    } catch {
        $detail = $_.Exception.Message
        Undo-GpuApply $Config $Slot $started $madeBackup $previousState
        Stop-Gpu 'applyFailed' @{ detail = $detail }
    }
}

function Invoke-GpuApply([switch]$AllowRisky, [switch]$AutoTuningOff, [switch]$CloseAfterburner, [switch]$Overwrite) {
    Invoke-GpuGuarded 'applyFailed' {
        Assert-GpuRiskAccepted -AllowRisky:$AllowRisky
        if (-not $AutoTuningOff) { Stop-Gpu 'autoTuningConsent' }
        Assert-GpuAdmin
        $config = Get-GpuConfig
        $slot = Open-GpuSlot $config
        Assert-GpuOverwriteAllowed $slot -Overwrite:$Overwrite
        $null = New-GpuTargetCurve $slot.points $config
        Close-GpuAfterburner $config $CloseAfterburner
        # closing can rewrite the file, so every check runs again on what is there now
        $slot = Read-GpuSlot $slot.path $config
        Assert-GpuOverwriteAllowed $slot -Overwrite:$Overwrite
        $target = New-GpuTargetCurve $slot.points $config
        Write-GpuCurve $config $slot $target
        New-GpuResult $true 'applied' @{ mhz = $config.targetMHz; mv = $target.targetMv } @{ verification = 'commandSent' }
    }
}

# ---- rollback

# a slot that cannot be read counts as changed, so a damaged file can still be restored with consent
function Assert-GpuUnchanged([string]$Path, $Config, [switch]$Overwrite) {
    if ($Overwrite) { return }
    $unchanged = Get-GpuReading { Test-GpuMatchesState (Read-GpuSlot $Path $Config).points (Get-GpuSavedState) }
    if (-not $unchanged) { Stop-Gpu 'changedSinceApply' }
}

function Restore-GpuBackup([string]$Path) {
    try { $null = & $script:GpuWriter $Path ([IO.File]::ReadAllBytes((Get-GpuBackupPath))) }
    catch { Stop-Gpu 'restoreFailed' @{ detail = $_.Exception.Message; backup = (Get-GpuBackupPath) } }
}

function Invoke-GpuRollback([switch]$CloseAfterburner, [switch]$Overwrite) {
    Invoke-GpuGuarded 'rollbackFailed' {
        Assert-GpuAdmin
        $config = Get-GpuConfig
        $null = & $script:GpuTask.Remove $config.taskName
        if (-not (Test-Path -LiteralPath (Get-GpuBackupPath))) { return New-GpuResult $true 'rollback.nothing' }
        Assert-GpuInstalled $config
        $path = Find-GpuSlotPath $config
        Assert-GpuUnchanged $path $config -Overwrite:$Overwrite
        Close-GpuAfterburner $config $CloseAfterburner
        Assert-GpuUnchanged $path $config -Overwrite:$Overwrite
        Restore-GpuBackup $path
        Start-GpuProfile $config
        Move-Item -LiteralPath (Get-GpuBackupPath) -Destination (Join-Path $script:GpuDataDir "original.$(Get-Date -Format yyyyMMdd_HHmmss_fff).cfg")
        Remove-Item -LiteralPath (Get-GpuStatePath) -ErrorAction SilentlyContinue
        New-GpuResult $true 'rolledBack'
    }
}

# ---- start with Windows

function Set-GpuStartup([ValidateSet('status', 'on', 'off')][string]$Mode = 'status', [switch]$AllowRisky) {
    Invoke-GpuGuarded 'failed' {
        $config = Get-GpuConfig
        if ($Mode -eq 'status') {
            $enabled = [bool](& $script:GpuTask.Get $config.taskName)
            return New-GpuResult $true $(if ($enabled) { 'startup.statusOn' } else { 'startup.statusOff' }) @{} @{ enabled = $enabled }
        }
        if ($Mode -eq 'on') { Assert-GpuRiskAccepted -AllowRisky:$AllowRisky }
        Assert-GpuAdmin
        if ($Mode -eq 'on') {
            if (-not (Test-GpuMatchesState (Open-GpuSlot $config).points (Get-GpuSavedState))) { Stop-Gpu 'startup.notApplied' }
            $null = & $script:GpuTask.Register $config.taskName (Get-GpuExe $config) '-Profile1' $config.delay
        } else { $null = & $script:GpuTask.Remove $config.taskName }
        New-GpuResult $true "startup.$Mode" @{} @{ enabled = ($Mode -eq 'on') }
    }
}
