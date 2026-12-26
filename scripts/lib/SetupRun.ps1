# The four setup steps over the parts of a setup file. Every part is checked, including its consents, before the
# first one is written. Dot-source after lib\SetupFile.ps1, lib\Legion.ps1 and lib\SetupTs.ps1.

$script:SetupParts = [ordered]@{
    tweaks       = @{ available = { Test-SetupTweaksAvailable }; export = { Get-SetupTweaksExport }; preview = { param($i) Get-SetupTweaksPreview $i }
                      check = { param($i, $c) Test-SetupTweaksApply $i $c }; apply = { param($i, $c) Invoke-SetupTweaksApply $i $c }
                      canUndo = { Test-SetupTweaksUndo }; checkUndo = { param($c) }; undo = { param($c) Invoke-SetupTweaksRevert $c } }
    legion       = @{ available = { Test-LegionAvailable }; export = { Get-LegionExport }; preview = { param($i) Get-LegionPreview $i }
                      check = { param($i, $c) Test-LegionApply $i $c }; apply = { param($i, $c) $null = Invoke-LegionApply $i $c; $false }
                      canUndo = { Test-LegionUndo }; checkUndo = { param($c) Test-LegionRevert $c }; undo = { param($c) $null = Invoke-LegionRevert $c } }
    throttlestop = @{ available = { Test-TsAvailable }; export = { Get-TsExport }; preview = { param($i) Get-TsPreview $i }
                      check = { param($i, $c) Test-TsApply $i $c }; apply = { param($i, $c) Invoke-TsApply $i $c }
                      canUndo = { Test-TsUndo }; checkUndo = { param($c) Test-TsRevert $c }; undo = { param($c) Invoke-TsRevert $c } }
    gpu          = @{ available = { Test-SetupGpuAvailable }; export = { Get-SetupGpuExport }; preview = { param($i) Get-SetupGpuPreview $i }
                      check = { param($i, $c) Test-SetupGpuApply $i $c }; apply = { param($i, $c) Invoke-SetupGpuApply $i $c }
                      canUndo = { Test-SetupGpuUndo }; checkUndo = { param($c) Test-SetupGpuRevert $c }; undo = { param($c) Invoke-SetupGpuRevert $c } }
}

function Get-SetupParts($Doc) {
    $all = @($Doc.items.PSObject.Properties | ForEach-Object { $_.Name })
    $names = @($all | Where-Object { @('app', 'apps') -notcontains $_ })      # the app's own parts, handled by app\src\setup.js
    if (-not $all.Count -or ($names | Where-Object { -not $script:SetupParts.Contains($_) })) { Stop-Setup 'badFile' }
    @($script:SetupParts.Keys | Where-Object { $names -contains $_ })
}

# Runs the action for every part. A part that fails is reported and the others still run; when nothing at all
# worked, the first failure is the result.
function Invoke-SetupEach([string[]]$Parts, [scriptblock]$Action) {
    $done = @(); $failed = @(); $reboot = $false; $vbsOff = $false; $first = $null
    foreach ($name in $Parts) {
        try {
            $out = @(& $Action $name)
            if ($out | Where-Object { $_ -is [bool] -and $_ }) { $reboot = $true }
            if ($out | Where-Object { $_ -is [string] -and $_ -eq 'vbsOff' }) { $vbsOff = $true }
            $done += $name
        } catch {
            if (-not $first) { $first = $_ }
            if ($_.Exception.Data['reboot']) { $reboot = $true }
            $why = $_.Exception.Data['result']
            $failed += [pscustomobject]@{ id = $name
                code = $(if ($why) { $why.code } elseif ($_.Exception.Data['setup']) { "msg.setup.$($_.Exception.Data['setup'])" } else { 'msg.setup.partError' })
                args = $(if ($why) { $why.args } elseif ($_.Exception.Data['setup']) { $_.Exception.Data['args'] } else { @{ detail = $_.Exception.Message } }) }
        }
    }
    if (-not $done.Count -and -not $reboot -and $first) { throw $first.Exception }
    [pscustomobject]@{ done = @($done); failed = @($failed); reboot = $reboot; vbsOff = $vbsOff }
}

function Export-Setup([string]$Path) {
    Invoke-SetupGuarded {
        Assert-SetupModel
        $items = @{}; $skipped = @(); $first = $null
        foreach ($name in $script:SetupParts.Keys) {
            if (-not (& $script:SetupParts[$name].available)) { continue }
            try { $items[$name] = & $script:SetupParts[$name].export }
            catch {      # one part that cannot be saved must not stop the others; it is reported
                if (-not $_.Exception.Data['setup']) { throw }
                if (-not $first) { $first = $_ }
                $skipped += [pscustomobject]@{ id = $name; code = "msg.setup.$($_.Exception.Data['setup'])"; args = $_.Exception.Data['args'] }
            }
        }
        if (-not $items.Count) { if ($first) { throw $first.Exception }; Stop-Setup 'nothingToSave' }
        Write-SetupFile $Path $items
        $onSystem = [IO.Path]::GetPathRoot($Path) -eq "$env:SystemDrive\"
        New-SetupResult $(if ($onSystem) { 'exportedOnSystemDrive' } else { 'exported' }) ([pscustomobject]@{ items = @($script:SetupParts.Keys | Where-Object { $items.ContainsKey($_) }); skipped = @($skipped) })
    }
}

# A part this PC cannot take yet (app not installed) is shown with its reason; a bad value refuses the whole file.
function Get-SetupPreview([string]$Path) {
    Invoke-SetupGuarded {
        Assert-SetupModel
        $doc = Read-SetupFile $Path
        $parts = foreach ($name in Get-SetupParts $doc) {
            $view = $null; $problem = $null; $problemArgs = $null
            try { $view = & $script:SetupParts[$name].preview $doc.items.$name }
            catch {
                if (@('noLegion', 'noThrottleStop', 'noAfterburner', 'noProfile', 'wrongGpu', 'gpu', 'gpuOther', 'outOfRange', 'badFile') -notcontains $_.Exception.Data['setup']) { throw }
                $why = $_.Exception.Data['result']
                $problemArgs = $_.Exception.Data['args']
                $problem = if ($why) { $why.code } else { "msg.setup.$($_.Exception.Data['setup'])" }
            }
            [pscustomobject]@{ id = $name; problem = $problem; problemArgs = $problemArgs; rows = @($view.rows); vbsOn = [bool]$view.vbsOn; untested = [bool]$view.untested; canUndo = [bool]$view.canUndo }
        }
        New-SetupResult 'preview' ([pscustomobject]@{ createdAt = "$($doc.createdAt)"; items = @($parts | Where-Object { $_ }) })
    }
}

function Invoke-SetupApply([string]$Path, [string]$Items, [switch]$CloseLegion, [switch]$Activate, [switch]$DisableVbs, [switch]$Untested, [switch]$Gpu, [switch]$Risky) {
    Invoke-SetupGuarded {
        Assert-SetupModel
        $doc = Read-SetupFile $Path
        $parts = @(Get-SetupParts $doc)
        if ($Items) { $wanted = $Items -split ','; $parts = @($parts | Where-Object { $wanted -contains $_ }) }
        if (-not $parts.Count) { Stop-Setup 'noItems' }
        $consent = @{ close = [bool]$CloseLegion; activate = [bool]$Activate; disableVbs = [bool]$DisableVbs; untested = [bool]$Untested; gpu = [bool]$Gpu; risky = [bool]$Risky }
        foreach ($name in $parts) { $null = & $script:SetupParts[$name].check $doc.items.$name $consent }
        $run = Invoke-SetupEach $parts { param($name) & $script:SetupParts[$name].apply $doc.items.$name $consent }
        $code = if ($run.failed.Count) { 'appliedPartly' } elseif ($run.reboot) { 'appliedReboot' } else { 'applied' }
        if ($run.failed.Count -and $run.reboot) { $code = 'appliedPartlyReboot' }
        New-SetupResult $code ([pscustomobject]@{ items = $run.done; failed = $run.failed; reboot = $run.reboot }) @{} (-not $run.failed.Count)
    }
}

function Invoke-SetupRevert([switch]$CloseLegion, [switch]$Overwrite, [switch]$Gpu) {
    Invoke-SetupGuarded {
        $parts = @($script:SetupParts.Keys | Where-Object { & $script:SetupParts[$_].canUndo })
        if (-not $parts.Count) { return (New-SetupResult 'nothing') }
        Initialize-SetupDataDir
        $consent = @{ close = [bool]$CloseLegion; overwrite = [bool]$Overwrite; gpu = [bool]$Gpu }
        foreach ($name in $parts) { $null = & $script:SetupParts[$name].checkUndo $consent }
        [array]::Reverse($parts)
        $run = Invoke-SetupEach $parts { param($name) & $script:SetupParts[$name].undo $consent }
        $code = if ($run.failed.Count) { 'revertedPartly' } elseif ($run.vbsOff) { 'revertedVbsOff' } elseif ($run.reboot) { 'revertedReboot' } else { 'reverted' }
        New-SetupResult $code ([pscustomobject]@{ items = $run.done; failed = $run.failed; reboot = $run.reboot }) @{} (-not $run.failed.Count)
    }
}
