# The 'gpu' and 'tweaks' parts of the setup file. Neither writes anything itself: the GPU curve goes through
# lib\Gpu.ps1 and the Windows settings through lib\Tweaks.ps1, with their own checks, backups and consents.
# The file carries no curve and no values, only "the KafkaBoost curve was on" and a list of tweak ids.

$script:SetupGpu = @{
    Config   = { Get-GpuConfig }
    State    = { Get-GpuState }
    Preview  = { Get-GpuPreview }
    Apply    = { Invoke-GpuApply -AllowRisky -AutoTuningOff -CloseAfterburner }
    Startup  = { param($mode) Set-GpuStartup $mode -AllowRisky }
    Rollback = { param($overwrite) Invoke-GpuRollback -CloseAfterburner -Overwrite:$overwrite }
}
$script:SetupTweaks = @{
    Catalog = { @((Get-TweakCatalog).tweaks) }
    List    = { @(Get-TweakStatuses) }
    Set     = { param($id, $on) Set-Tweak $id $on -AllowRisky }
    Safety  = { $null = New-KbRestorePoint 'KafkaBoost: before setup restore' }
}

function Get-SetupJournal([string]$Name) {
    $p = Join-Path $script:SetupDataDir "$Name.journal.json"
    if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json }
}
function Set-SetupJournal([string]$Name, $Value) {
    $Value | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $script:SetupDataDir "$Name.journal.json") -Encoding ASCII
}
function Remove-SetupJournal([string]$Name) { Remove-Item -LiteralPath (Join-Path $script:SetupDataDir "$Name.journal.json") -Force -ErrorAction SilentlyContinue }

# a refusal of the GPU engine is shown as it is (its own code and text)
function Assert-SetupGpuResult($Result) {
    if ($Result.ok) { return }
    $e = New-Object System.InvalidOperationException([string]$Result.message)
    $e.Data['setup'] = 'gpu'; $e.Data['result'] = $Result
    throw $e
}

# ---------------------------------------------------------------- GPU

function Get-SetupGpuState {
    $s = & $script:SetupGpu.State
    Assert-SetupGpuResult $s
    return $s.data
}

function Test-SetupGpuAvailable { (& $script:SetupGpu.State).data.applied -eq 'commandSent' }

function Get-SetupGpuExport {
    $config = & $script:SetupGpu.Config
    [pscustomobject]@{ targetMHz = [int]$config.targetMHz; targetMv = [int]$config.targetMv; startup = [bool](Get-SetupGpuState).startup }
}

# only the curve this KafkaBoost makes: a file cannot ask for another frequency or voltage
function Assert-SetupGpuItem($Item) {
    if (-not $Item -or $Item.startup -isnot [bool]) { Stop-Setup 'badFile' }
    $config = & $script:SetupGpu.Config
    if ("$($Item.targetMHz)" -ne "$($config.targetMHz)" -or "$($Item.targetMv)" -ne "$($config.targetMv)") { Stop-Setup 'outOfRange' @{ name = 'gpu' } }
}

function Assert-SetupGpuReady {
    $s = Get-SetupGpuState
    if ($s.supported -eq $false) { Stop-Setup 'wrongGpu' }
    if (-not $s.installed) { Stop-Setup 'noAfterburner' }
    if (@('stock', 'target', 'other') -notcontains $s.profile) { Stop-Setup 'noProfile' }
    if ($s.applied -ne 'commandSent') {       # everything the GPU engine would refuse is refused before any part is written
        $p = & $script:SetupGpu.Preview
        Assert-SetupGpuResult $p
        if ($p.data.needsOverwrite) { Stop-Setup 'gpuOther' }
    }
    return $s
}

function Get-SetupGpuPreview($Item) {
    Assert-SetupGpuItem $Item
    $s = Assert-SetupGpuReady
    $curve = "$($Item.targetMHz) MHz / $($Item.targetMv) mV"
    [pscustomobject]@{ rows = @(
            [pscustomobject]@{ key = 'curve'; current = $(if ($s.applied -eq 'commandSent') { $curve } else { '-' }); new = $curve }
            [pscustomobject]@{ key = 'startup'; current = "$([bool]$s.startup)".ToLower(); new = "$($Item.startup)".ToLower() })
        canUndo = [bool](Get-SetupJournal 'gpu') }
}

function Test-SetupGpuApply($Item, $Consent) {
    Assert-SetupGpuItem $Item
    $null = Assert-SetupGpuReady
    if (-not $Consent.gpu) { Stop-Setup 'gpuConsent' }
}

function Invoke-SetupGpuApply($Item, $Consent) {
    Test-SetupGpuApply $Item $Consent
    Initialize-SetupDataDir
    $s = Get-SetupGpuState
    $old = Get-SetupJournal 'gpu'
    $journal = @{ applied = [bool]$old.applied; startupWasOn = $(if ($old) { [bool]$old.startupWasOn } else { [bool]$s.startup }) }
    if ($s.applied -ne 'commandSent') {
        Assert-SetupGpuResult (& $script:SetupGpu.Apply)
        $journal.applied = $true
    }
    $startup = $Item.startup -and -not $s.startup
    if ($journal.applied -or $startup -or $old) { Set-SetupJournal 'gpu' $journal }      # nothing to undo when nothing changed
    if ($startup) { Assert-SetupGpuResult (& $script:SetupGpu.Startup 'on') }
    return $false
}

function Test-SetupGpuUndo { [bool](Get-SetupJournal 'gpu') }
function Test-SetupGpuRevert($Consent) {
    if (-not $Consent.gpu) { Stop-Setup 'gpuConsent' }
    if ((Get-SetupJournal 'gpu').applied -and (Get-SetupGpuState).applied -eq 'changed' -and -not $Consent.overwrite) { Stop-Setup 'changed' }
}

# only what the restore did: a curve that was already on stays on
function Invoke-SetupGpuRevert($Consent) {
    $j = Get-SetupJournal 'gpu'
    if ($j.applied) { Assert-SetupGpuResult (& $script:SetupGpu.Rollback ([bool]$Consent.overwrite)) }
    elseif (-not $j.startupWasOn) { Assert-SetupGpuResult (& $script:SetupGpu.Startup 'off') }
    Remove-SetupJournal 'gpu'
}

# ---------------------------------------------------------------- Windows tweaks

function Get-SetupActiveTweaks { @(& $script:SetupTweaks.List | Where-Object { $_.status -eq 'active' } | ForEach-Object { $_.id }) }
function Test-SetupTweaksAvailable { [bool]@(Get-SetupActiveTweaks).Count }
function Get-SetupTweaksExport { [pscustomobject]@{ ids = @(Get-SetupActiveTweaks) } }

function Assert-SetupTweaksItem($Item) {
    if (-not $Item -or -not @($Item.ids).Count) { Stop-Setup 'badFile' }
    $known = @(& $script:SetupTweaks.Catalog | ForEach-Object { $_.id })
    foreach ($id in @($Item.ids)) { if ($id -isnot [string] -or $known -cnotcontains $id) { Stop-Setup 'outOfRange' @{ name = "tweak $id" } } }
}

# the ids of the file that are not on yet and exist for this Windows build
function Get-SetupPendingTweaks($Item) {
    $status = @{}
    foreach ($t in & $script:SetupTweaks.List) { $status[$t.id] = $t.status }
    @(@($Item.ids) | Where-Object { $status[$_] -ne 'active' -and $status[$_] -ne 'unavailable' } | ForEach-Object { [pscustomobject]@{ id = $_; status = $status[$_] } })
}

function Get-SetupTweaksPreview($Item) {
    Assert-SetupTweaksItem $Item
    $rows = @(Get-SetupPendingTweaks $Item | ForEach-Object { [pscustomobject]@{ key = $_.id; current = "$($_.status)"; new = 'active' } })
    [pscustomobject]@{ rows = $rows; canUndo = (Test-SetupTweaksUndo) }
}

function Test-SetupTweaksApply($Item, $Consent) {
    Assert-SetupTweaksItem $Item
    $pending = @(Get-SetupPendingTweaks $Item | ForEach-Object { $_.id })
    $risky = @(& $script:SetupTweaks.Catalog | Where-Object { $_.risk -eq 'risky' -and $pending -contains $_.id })
    if ($risky.Count -and -not $Consent.risky) { Stop-Setup 'tweaksRisky' }
}

function Invoke-SetupTweaksApply($Item, $Consent) {
    Test-SetupTweaksApply $Item $Consent
    $pending = @(Get-SetupPendingTweaks $Item | ForEach-Object { $_.id })
    if (-not $pending.Count) { return $false }
    Initialize-SetupDataDir
    $null = & $script:SetupTweaks.Safety
    $done = @((Get-SetupJournal 'tweaks').ids | Where-Object { $_ })
    $failed = @(); $reboot = $false
    foreach ($id in $pending) {
        $r = & $script:SetupTweaks.Set $id $true
        if (-not $r.ok) { $failed += $id; continue }
        if ($r.needsReboot) { $reboot = $true }
        $done = @($done | Where-Object { $_ -ne $id }) + $id
        Set-SetupJournal 'tweaks' @{ ids = $done }          # after each one, so an interruption can still be undone
    }
    if ($failed.Count) {
        $e = New-Object System.InvalidOperationException('tweaks')
        $e.Data['setup'] = 'tweaksFailed'; $e.Data['args'] = @{ names = ($failed -join ', ') }; $e.Data['reboot'] = $reboot
        throw $e
    }
    return $reboot
}

function Test-SetupTweaksUndo { [bool](Get-SetupJournal 'tweaks') }

function Invoke-SetupTweaksRevert($Consent) {
    $left = @((Get-SetupJournal 'tweaks').ids | Where-Object { $_ })
    [array]::Reverse($left)
    $failed = @(); $reboot = $false
    foreach ($id in $left) {
        $r = & $script:SetupTweaks.Set $id $false
        if (-not $r.ok) { $failed += $id } elseif ($r.needsReboot) { $reboot = $true }
    }
    if ($failed.Count) {
        Set-SetupJournal 'tweaks' @{ ids = $failed }
        $e = New-Object System.InvalidOperationException('tweaks')
        $e.Data['setup'] = 'tweaksFailed'; $e.Data['args'] = @{ names = ($failed -join ', ') }; $e.Data['reboot'] = $reboot
        throw $e
    }
    Remove-SetupJournal 'tweaks'
    return $reboot
}
