# Lenovo Legion Toolkit Custom mode preset: save it into the setup file, put it back as a separate "KafkaBoost"
# preset, and undo. Dot-source AFTER lib\SetupFile.ps1.
# Legion Toolkit keeps godmode.json in memory, so it is written only while the app is closed (with consent).

$script:LegionFile = Join-Path $env:LOCALAPPDATA 'LenovoLegionToolkit\godmode.json'
$script:LegionPresetId = '6b61666b-6162-6f6f-7374-000000000001'
$script:LegionPresetName = 'KafkaBoost'
$script:LegionProcess = { Get-Process -Name 'Lenovo Legion Toolkit' -ErrorAction SilentlyContinue | Select-Object -First 1 }
$script:LegionStop = { param($p) $p | Stop-Process -Force; Start-Sleep -Seconds 2 }
$script:LegionStart = { param($exe) Start-Process -FilePath $exe }
# the numeric settings carried over; each is an object with a Value in godmode.json (or null when the laptop lacks it)
$script:LegionKeys = 'CPULongTermPowerLimit', 'CPUShortTermPowerLimit', 'CPUCrossLoadingPowerLimit', 'CPUPL2Tau', 'CPUTemperatureLimit',
    'GPUPowerBoost', 'GPUConfigurableTGP', 'GPUTemperatureLimit', 'GPUTotalProcessingPowerTargetOnAcOffsetFromBaseline', 'GPUToCPUDynamicBoost'

# ---------------------------------------------------------------- pure helpers (unit tested)

function ConvertFrom-LegionJson([string]$Text) {
    try { $j = $Text | ConvertFrom-Json } catch { Stop-Setup 'unknownShape' }
    if (-not $j.ActivePresetId -or -not $j.Presets) { Stop-Setup 'unknownShape' }
    $active = $j.Presets.($j.ActivePresetId)
    if (-not $active -or -not $active.FanTable -or $null -eq $active.FanTable.FSS9) { Stop-Setup 'unknownShape' }
    return $j
}

# What the setup file carries for one preset: numbers only, never the preset's name.
function ConvertTo-LegionItem($Preset) {
    $values = [ordered]@{}
    foreach ($k in $script:LegionKeys) { if ($Preset.$k -and $null -ne $Preset.$k.Value) { $values[$k] = [int]$Preset.$k.Value } }
    [ordered]@{ values = $values; fan = @(0..9 | ForEach-Object { [int]$Preset.FanTable."FSS$_" }); fanFullSpeed = [bool]$Preset.FanFullSpeed }
}

# Refuses (out of range) anything this laptop's own preset would not allow. $Target is the active preset here.
function Assert-LegionItem($Item, $Target) {
    if (-not $Item -or -not $Item.values) { Stop-Setup 'badFile' }
    foreach ($p in $Item.values.PSObject.Properties) {
        $t = if ($script:LegionKeys -contains $p.Name) { $Target.($p.Name) } else { $null }
        if (-not $t -or -not ($p.Value -is [int] -or $p.Value -is [long])) { Stop-Setup 'outOfRange' @{ name = $p.Name } }
        $steps = @($t.Steps | Where-Object { $null -ne $_ })
        $ok = if ($steps.Count) { $steps -contains $p.Value } else { $p.Value -ge $t.Min -and $p.Value -le $t.Max }
        if (-not $ok) { Stop-Setup 'outOfRange' @{ name = $p.Name } }
    }
    $fan = @($Item.fan)
    $last = 1
    if ($fan.Count -ne 10) { Stop-Setup 'outOfRange' @{ name = 'fan' } }
    foreach ($v in $fan) {
        if (-not ($v -is [int] -or $v -is [long]) -or $v -lt $last -or $v -gt 10) { Stop-Setup 'outOfRange' @{ name = 'fan' } }
        $last = $v
    }
    if ($Item.fanFullSpeed -isnot [bool]) { Stop-Setup 'badFile' }
}

# Current (active preset) against the file, one row per setting that the file carries.
function Get-LegionRows($Item, $Target) {
    $rows = @()
    foreach ($p in $Item.values.PSObject.Properties) { $rows += [pscustomobject]@{ key = $p.Name; current = "$($Target.($p.Name).Value)"; new = "$($p.Value)" } }
    $rows += [pscustomobject]@{ key = 'fan'; current = ((0..9 | ForEach-Object { $Target.FanTable."FSS$_" }) -join ' '); new = (@($Item.fan) -join ' ') }
    $rows += [pscustomobject]@{ key = 'fanFullSpeed'; current = "$([bool]$Target.FanFullSpeed)".ToLower(); new = "$([bool]$Item.fanFullSpeed)".ToLower() }
    return $rows
}

# Adds or replaces the KafkaBoost preset: a copy of the active one (this laptop's limits) with the file's values on top.
function Set-LegionPreset($Json, $Item, [bool]$Activate) {
    $preset = $Json.Presets.($Json.ActivePresetId) | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $preset.Name = $script:LegionPresetName
    foreach ($p in $Item.values.PSObject.Properties) { $preset.($p.Name).Value = [int]$p.Value }
    foreach ($i in 0..9) { $preset.FanTable."FSS$i" = [int]@($Item.fan)[$i] }
    $preset.FanFullSpeed = [bool]$Item.fanFullSpeed
    $Json.Presets | Add-Member -NotePropertyName $script:LegionPresetId -NotePropertyValue $preset -Force
    if ($Activate) { $Json.ActivePresetId = $script:LegionPresetId }
    return $Json
}

# ---------------------------------------------------------------- files and the running app

function Get-LegionBackupPath { Join-Path $script:SetupDataDir 'legion.godmode.before.json' }
function Get-LegionJournalPath { Join-Path $script:SetupDataDir 'legion.journal.json' }
function Get-FileSha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

function Read-LegionJournal {
    $p = Get-LegionJournalPath
    if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json }
}

function Read-LegionSettings {
    if (-not (Test-Path -LiteralPath $script:LegionFile)) { Stop-Setup 'noLegion' }
    ConvertFrom-LegionJson ([IO.File]::ReadAllText($script:LegionFile))
}

# Closes the app (only with consent), runs the action, and starts it again even when the action failed.
function Invoke-WithLegionClosed([bool]$Close, [scriptblock]$Action) {
    $p = & $script:LegionProcess
    if (-not $p) { return (& $Action) }
    if (-not $Close) { Stop-Setup 'closeNeeded' }
    $exe = $p.Path
    & $script:LegionStop $p
    if (& $script:LegionProcess) { Stop-Setup 'closeNeeded' }
    try { & $Action } finally { if ($exe) { & $script:LegionStart $exe } }
}

# ---------------------------------------------------------------- steps

function Export-Setup([string]$Path) {
    Invoke-SetupGuarded {
        Assert-SetupModel
        $j = Read-LegionSettings
        Write-SetupFile $Path @{ legion = (ConvertTo-LegionItem $j.Presets.($j.ActivePresetId)) }
        $onSystem = [IO.Path]::GetPathRoot($Path) -eq "$env:SystemDrive\"
        New-SetupResult $(if ($onSystem) { 'exportedOnSystemDrive' } else { 'exported' }) ([pscustomobject]@{ items = @('legion') })
    }
}

function Get-SetupPreview([string]$Path) {
    Invoke-SetupGuarded {
        Assert-SetupModel
        $doc = Read-SetupFile $Path
        $j = Read-LegionSettings
        $target = $j.Presets.($j.ActivePresetId)
        Assert-LegionItem $doc.items.legion $target
        New-SetupResult 'preview' ([pscustomobject]@{
            createdAt = "$($doc.createdAt)"; rows = @(Get-LegionRows $doc.items.legion $target)
            legionRunning = [bool](& $script:LegionProcess); canUndo = (Test-Path -LiteralPath (Get-LegionBackupPath))
        })
    }
}

function Invoke-SetupApply([string]$Path, [switch]$CloseLegion, [switch]$Activate) {
    Invoke-SetupGuarded {
        Assert-SetupModel
        $doc = Read-SetupFile $Path
        $check = Read-LegionSettings
        Assert-LegionItem $doc.items.legion $check.Presets.($check.ActivePresetId)
        Invoke-WithLegionClosed ([bool]$CloseLegion) {
            $j = Read-LegionSettings          # again: the app saves on exit
            Assert-LegionItem $doc.items.legion $j.Presets.($j.ActivePresetId)
            Initialize-SetupDataDir
            $backup = Get-LegionBackupPath
            $edited = $false      # sticky: the user's own changes since our last write would be lost by an undo
            if (Test-Path -LiteralPath $backup) {
                $old = Read-LegionJournal
                $edited = -not $old -or $old.changed -or (Get-FileSha $script:LegionFile) -ne $old.sha
            } else { Copy-Item -LiteralPath $script:LegionFile -Destination $backup }   # the first one is the original
            $before = [IO.File]::ReadAllBytes($script:LegionFile)
            $tmp = "$($script:LegionFile).kafkaboost.tmp"
            try {
                $out = Set-LegionPreset $j $doc.items.legion ([bool]$Activate) | ConvertTo-Json -Depth 10
                [IO.File]::WriteAllText($tmp, $out, (New-Object Text.UTF8Encoding($false)))
                Move-Item -LiteralPath $tmp -Destination $script:LegionFile -Force
                $null = Read-LegionSettings
            } catch {
                [IO.File]::WriteAllBytes($script:LegionFile, $before)
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                Stop-Setup 'writeFailed'
            }
            @{ sha = (Get-FileSha $script:LegionFile); changed = [bool]$edited } | ConvertTo-Json | Set-Content -LiteralPath (Get-LegionJournalPath) -Encoding ASCII
            New-SetupResult 'applied' ([pscustomobject]@{ activated = [bool]$Activate; canUndo = $true })
        }
    }
}

# Puts the original godmode.json back byte for byte. Legion Toolkit rewrites the file in normal use, so a changed
# file needs -Overwrite.
function Invoke-SetupRevert([switch]$CloseLegion, [switch]$Overwrite) {
    Invoke-SetupGuarded {
        $backup = Get-LegionBackupPath
        if (-not (Test-Path -LiteralPath $backup)) { return (New-SetupResult 'nothing') }
        Initialize-SetupDataDir
        Invoke-WithLegionClosed ([bool]$CloseLegion) {
            $journal = Get-LegionJournalPath
            $done = Read-LegionJournal
            if (-not $Overwrite -and (Test-Path -LiteralPath $script:LegionFile) -and (-not $done -or $done.changed -or (Get-FileSha $script:LegionFile) -ne $done.sha)) { Stop-Setup 'changed' }
            Copy-Item -LiteralPath $backup -Destination $script:LegionFile -Force
            Remove-Item -LiteralPath $backup, $journal -Force -ErrorAction SilentlyContinue
            New-SetupResult 'reverted'
        }
    }
}
