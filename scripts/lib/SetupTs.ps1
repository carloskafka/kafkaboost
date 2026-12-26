# The 'throttlestop' item of the setup file: the tuning keys KafkaBoost manages, checked against hard bounds,
# merged into ThrottleStop.ini with a byte-exact backup. Dot-source AFTER lib\Tuning.ps1 and lib\SetupFile.ps1.

$script:TsDir = ''                                   # set by Steps.ps1 to the ThrottleStop folder
$script:TsTemplate = Join-Path $PSScriptRoot '..\..\config\ThrottleStop.settings.ini'
$script:TsProcess = { param($exe) Get-Process ThrottleStop -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe } }
$script:TsStop = { param($process) $process | Stop-Process -Force; Start-Sleep -Seconds 2 }     # our copy only
$script:TsStart = { param($exe) Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) }
$script:TsHypervisor = { [bool](Get-CimInstance Win32_ComputerSystem).HypervisorPresent }
$script:TsDisableVbs = { Disable-Vbs }
$script:TsTaskName = ''                              # set by Steps.ps1
# without the autostart task a restored undervolt would not load after the restart; returns $true when it was added
$script:TsTask = { param($dir)
    if (Get-ScheduledTask -TaskName $script:TsTaskName -ErrorAction SilentlyContinue) { return $false }
    $null = Register-ThrottleStopTask $dir $script:TsTaskName
    Start-ScheduledTask -TaskName $script:TsTaskName
    return $true
}
$script:TsTaskRemove = { Unregister-ScheduledTask -TaskName $script:TsTaskName -Confirm:$false -ErrorAction SilentlyContinue }

# ---------------------------------------------------------------- pure helpers (unit tested)

function Read-KeyValues([string]$Path) {
    $map = [ordered]@{}
    foreach ($l in Get-Content -LiteralPath $Path) { if ($l -match '^\s*([A-Za-z0-9_]+)=(.*)$' -and -not $map.Contains($Matches[1])) { $map[$Matches[1]] = $Matches[2].Trim() } }
    return $map
}

# the keys this item may hold, with the tested value of each
function Get-TsTested {
    $t = Read-KeyValues $script:TsTemplate
    if (-not $t.Contains('IccMaxNew20')) { $t['IccMaxNew20'] = $t['IccMaxNew00'] }
    return $t
}

function ConvertFrom-TsHex([string]$Value) {
    if ($Value -cnotmatch '^0x[0-9A-F]{8}$') { return $null }
    [Convert]::ToUInt32($Value.Substring(2), 16)
}

# FIVR plane and V/F point offsets: an 11 bit signed field in the top bits (see ConvertTo-FivrHex)
function ConvertFrom-TsOffset([uint32]$Number) {
    $f = [int]($Number -shr 21)
    if ($f -gt 1023) { $f -= 2048 }
    return [math]::Round($f / 1.024, 1)
}

function Get-TsBytes([uint32]$Number) { 0..3 | ForEach-Object { [int](($Number -shr (8 * $_)) -band 0xFF) } }

# $true when the value is inside what KafkaBoost accepts for that key
function Test-TsValue([string]$Key, [string]$Value, $Tested) {
    if ($Key -notmatch '^(FIVRVoltage(00|20|50)|VFPoint110|OneAD_E[AD]X0|Six50_EAX0|PowerLimitE[AD]X0|IccMaxNew(00|20))$') { return $Value -ceq $Tested[$Key] }
    $n = ConvertFrom-TsHex $Value
    if ($null -eq $n) { return $false }
    switch -Regex ($Key) {
        '^(FIVRVoltage|VFPoint)' {
            if ([long]$n % 0x200000) { return $false }
            $mv = ConvertFrom-TsOffset $n
            if ($Key -eq 'VFPoint110') { return ($mv -ge 0 -and $mv -le 100) }
            $floor = if ($Key -eq 'FIVRVoltage50') { -90 } else { -100 }
            return ($mv -ge $floor -and $mv -le 0)
        }
        '^OneAD' { return -not (Get-TsBytes $n | Where-Object { $_ -lt 8 -or $_ -gt 58 }) }
        '^Six50' { return ($n -ge 8 -and $n -le 41) }
        '^PowerLimit' {
            $base = ConvertFrom-TsHex $Tested[$Key]
            if (([long]$n - ([long]$n % 0x8000)) -ne ([long]$base - ([long]$base % 0x8000))) { return $false }    # flags and time window stay
            $watts = ([long]$n % 0x8000) / 8
            $top = if ($Key -eq 'PowerLimitEAX0') { 140 } else { 190 }
            return ($watts -ge 15 -and $watts -le $top)
        }
        default { return ($n -ge 0x100 -and $n -le 0x7FF) }      # IccMax in 0.25 A
    }
}

# the applied values of a ThrottleStop.ini in words, for the Tune overview ($null when none of them is there)
function Get-TsSummary([string[]]$Lines) {
    $v = @{}
    foreach ($line in $Lines) { if ($line -match '^([A-Za-z0-9_]+)=(.*)$' -and -not $v.ContainsKey($Matches[1])) { $v[$Matches[1]] = $Matches[2].Trim() } }
    $mv = @(foreach ($k in 'FIVRVoltage00', 'FIVRVoltage20', 'FIVRVoltage50') { if ($v[$k]) { $n = ConvertFrom-TsHex $v[$k]; if ($null -ne $n) { [int][math]::Round((ConvertFrom-TsOffset $n)) } } })
    $ratios = @(foreach ($k in 'OneAD_EAX0', 'OneAD_EDX0') { if ($v[$k]) { $n = ConvertFrom-TsHex $v[$k]; if ($null -ne $n) { Get-TsBytes $n } } })
    $one = { param($k) if ($v[$k]) { Format-TsValue $k $v[$k] } }
    $out = [ordered]@{
        undervolt = $(if ($mv.Count) { ($mv -join ' / ') + ' mV' })
        boostP    = $(if ($ratios.Count) { @($ratios | Sort-Object -Unique -Descending | ForEach-Object { "${_}x" }) -join ' / ' })
        boostE    = (& $one 'Six50_EAX0') -replace ' x$', 'x'
        power     = @((& $one 'PowerLimitEAX0'), (& $one 'PowerLimitEDX0') | Where-Object { $_ }) -join ' / '
    }
    if (-not ($out.Values | Where-Object { $_ })) { return $null }
    [pscustomobject]$out
}

# what a value means, for the preview
function Format-TsValue([string]$Key, [string]$Value) {
    $n = ConvertFrom-TsHex $Value
    if ($null -eq $n) { return $Value }
    switch -Regex ($Key) {
        '^(FIVRVoltage|VFPoint)' { return "$((ConvertFrom-TsOffset $n).ToString([Globalization.CultureInfo]::InvariantCulture)) mV" }
        '^OneAD' { return (@(Get-TsBytes $n) -join ' ') + ' x' }
        '^Six50' { return "$n x" }
        '^PowerLimit' { return "$([int](([long]$n % 0x8000) / 8)) W" }
        '^IccMax' { return "$([int]($n / 4)) A" }
    }
    return $Value
}

function Assert-TsItem($Item) {
    if (-not $Item -or -not $Item.values -or -not @($Item.values.PSObject.Properties).Count) { Stop-Setup 'badFile' }
    $tested = Get-TsTested
    foreach ($p in $Item.values.PSObject.Properties) {
        if (-not $tested.Contains($p.Name) -or $p.Value -isnot [string] -or -not (Test-TsValue $p.Name $p.Value $tested)) { Stop-Setup 'outOfRange' @{ name = $p.Name } }
    }
}

function Test-TsUntested($Item) {
    $tested = Get-TsTested
    [bool]($Item.values.PSObject.Properties | Where-Object { $_.Value -cne $tested[$_.Name] })
}

# ---------------------------------------------------------------- files

function Get-TsIni { Join-Path $script:TsDir 'ThrottleStop.ini' }
function Get-TsExe { Join-Path $script:TsDir 'ThrottleStop.exe' }
function Get-TsBackupPath { Join-Path $script:SetupDataDir 'throttlestop.ini.before' }
function Get-TsJournalPath { Join-Path $script:SetupDataDir 'throttlestop.journal.json' }

function Get-TsCurrent {
    $out = [ordered]@{}
    if (Test-Path -LiteralPath (Get-TsIni)) {
        $ini = Read-KeyValues (Get-TsIni)
        foreach ($k in (Get-TsTested).Keys) { if ($ini.Contains($k)) { $out[$k] = $ini[$k] } }
    }
    return $out
}

function Read-TsJournal {
    $p = Get-TsJournalPath
    if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json }
}

# ThrottleStop rewrites its ini in normal use, so only the keys we wrote count as "changed"
function Test-TsEdited($Journal) {
    if (-not $Journal -or $Journal.changed) { return $true }
    $now = Get-TsCurrent
    [bool]($Journal.values.PSObject.Properties | Where-Object { $now[$_.Name] -cne $_.Value })
}

# stops our ThrottleStop (it saves its ini on a clean exit), runs the action, starts it again if it was running
function Invoke-WithTsStopped([scriptblock]$Action) {
    $exe = Get-TsExe
    $p = & $script:TsProcess $exe
    if ($p) { & $script:TsStop $p }
    try { & $Action } finally { if ($p) { & $script:TsStart $exe } }
}

# ---------------------------------------------------------------- the 'throttlestop' item (called by lib\SetupRun.ps1)

function Test-TsAvailable { Test-Path -LiteralPath (Get-TsIni) }
function Test-TsUndo { Test-Path -LiteralPath (Get-TsJournalPath) }

function Get-TsExport {
    $now = Get-TsCurrent
    $item = [pscustomobject]@{ values = [pscustomobject]$now }
    Assert-TsItem $item          # never save what a restore would refuse
    return $item
}

function Get-TsPreview($Item) {
    Assert-TsItem $Item
    if (-not (Test-Path -LiteralPath (Get-TsExe))) { Stop-Setup 'noThrottleStop' }
    $now = Get-TsCurrent
    $rows = foreach ($p in $Item.values.PSObject.Properties) {
        [pscustomobject]@{ key = $p.Name; current = $(if ($now.Contains($p.Name)) { Format-TsValue $p.Name $now[$p.Name] } else { '-' }); new = (Format-TsValue $p.Name $p.Value) }
    }
    [pscustomobject]@{ rows = @($rows); running = [bool](& $script:TsProcess (Get-TsExe)); canUndo = (Test-TsUndo)
        vbsOn = [bool](& $script:TsHypervisor); untested = (Test-TsUntested $Item) }
}

function Test-TsApply($Item, $Consent) {
    Assert-TsItem $Item
    if (-not (Test-Path -LiteralPath (Get-TsExe))) { Stop-Setup 'noThrottleStop' }
    if ((Test-TsUntested $Item) -and -not $Consent.untested) { Stop-Setup 'untested' }
    if ((& $script:TsHypervisor) -and -not $Consent.disableVbs) { Stop-Setup 'vbsOn' }
}

# returns $true when Windows has to restart
function Invoke-TsApply($Item, $Consent) {
    Test-TsApply $Item $Consent
    Initialize-SetupDataDir
    Invoke-WithTsStopped {
        $ini = Get-TsIni
        $old = Read-TsJournal
        $existed = if ($old) { [bool]$old.existed } else { Test-Path -LiteralPath $ini }
        $edited = if ($old) { Test-TsEdited $old } else { $false }
        if (-not $old -and $existed) { Copy-Item -LiteralPath $ini -Destination (Get-TsBackupPath) -Force }
        $before = if (Test-Path -LiteralPath $ini) { [IO.File]::ReadAllBytes($ini) } else { $null }
        $wanted = Join-Path $script:SetupDataDir 'throttlestop.apply.ini'
        Set-Content -LiteralPath $wanted -Value @($Item.values.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -Encoding ASCII
        try {
            $null = Merge-ThrottleStopSettings $script:TsDir $wanted
            $now = Get-TsCurrent
            if ($Item.values.PSObject.Properties | Where-Object { $now[$_.Name] -cne $_.Value }) { throw 'verify' }
        } catch {
            if ($before) { [IO.File]::WriteAllBytes($ini, $before) } else { Remove-Item -LiteralPath $ini -Force -ErrorAction SilentlyContinue }
            Stop-Setup 'tsWriteFailed'
        } finally { Remove-Item -LiteralPath $wanted -Force -ErrorAction SilentlyContinue }
        $journal = @{ ini = $ini; existed = $existed; changed = [bool]$edited; values = $Item.values; taskAdded = [bool]$old.taskAdded; vbsDisabled = [bool]$old.vbsDisabled }
        $journal | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Get-TsJournalPath) -Encoding ASCII
    }
    if (@(& $script:TsTask $script:TsDir) -contains $true) {       # after the restart of ThrottleStop, so it is not started twice
        $journal = Read-TsJournal
        $journal.taskAdded = $true
        $journal | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Get-TsJournalPath) -Encoding ASCII
    }
    if (& $script:TsHypervisor) {
        $null = & $script:TsDisableVbs
        $journal = Read-TsJournal
        $journal.vbsDisabled = $true
        $journal | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Get-TsJournalPath) -Encoding ASCII
        return $true
    }
    return $false
}

function Test-TsRevert($Consent) {
    if (-not $Consent.overwrite -and (Test-TsEdited (Read-TsJournal))) { Stop-Setup 'tsChanged' }
}

# The original ini back byte for byte (or no ini, if there was none). VBS stays as it is (the Restore page handles it);
# returns 'vbsOff' when the restore had turned it off, so the result can say so.
function Invoke-TsRevert($Consent) {
    $script:TsDir = Split-Path -Parent (Read-TsJournal).ini      # the folder that was written, even if another one is in use now
    Invoke-WithTsStopped {
        $old = Read-TsJournal
        if ($old.taskAdded) { $null = & $script:TsTaskRemove }
        if ($old.vbsDisabled) { 'vbsOff' }
        if ($old.existed) { Copy-Item -LiteralPath (Get-TsBackupPath) -Destination (Get-TsIni) -Force }
        else { Remove-Item -LiteralPath (Get-TsIni) -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath (Get-TsBackupPath), (Get-TsJournalPath) -Force -ErrorAction SilentlyContinue
    }
}
