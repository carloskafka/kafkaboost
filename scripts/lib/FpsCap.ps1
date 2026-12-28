# Automatic FPS cap through RivaTuner Statistics Server (RTSS): detection is off (EnableHooking=0) in the Global profile and in
# every competitive profile, and only games the user marked as single-player get Limit=60. Data lives in config\fpscap.json.
# Needs Cs2.ps1 (Steam libraries) and Gpu.ps1 (Latin-1 text, protected data folder) to be dot-sourced first.

$script:FpsConfigPath = Join-Path $PSScriptRoot '..\..\config\fpscap.json'
function Get-FpsConfig { Get-Content -LiteralPath $script:FpsConfigPath -Raw | ConvertFrom-Json }

$script:FpsRtssDir = $null   # default: the config folder under Program Files (x86)
$script:FpsDataDir = Join-Path ([string]$env:ProgramData) 'LegionTuningFps'

# seams: every side effect outside the data folder goes through one of these (the tests replace them all)
$script:FpsProcesses = {
    @(Get-Process | ForEach-Object {
            [pscustomobject]@{ Id = $_.Id; Name = "$($_.ProcessName).exe"; Path = $_.Path; StartTime = $(if ($_.ProcessName -eq 'RTSS') { $_.StartTime }) }
        })
}
$script:FpsStop = { param($process) Stop-Process -Id $process.Id -Force -ErrorAction Stop }
$script:FpsStart = { param($exe) Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) -PassThru }
$script:FpsWriter = { param($path, $bytes) [IO.File]::WriteAllBytes($path, $bytes) }
$script:FpsWait = { param($milliseconds) Start-Sleep -Milliseconds $milliseconds }
$script:FpsSteamRoots = { Get-SteamRoots }

$script:FpsMessages = @{
    state             = 'Frame cap state read.'
    preview           = 'Preview of the profile changes. Nothing was written.'
    scanned           = 'Installed Steam games listed.'
    enabled           = 'RivaTuner detection is off globally and for every competitive game.'
    marked            = 'The game profile was written. It applies the next time you start the game.'
    reverted          = 'The previous RivaTuner profiles were restored.'
    'revert.nothing'  = 'Nothing to undo.'
    needsAdmin        = 'Administrator rights are required for this step. Restart the app as administrator.'
    notInstalled      = 'RivaTuner Statistics Server is not installed.'
    closeNeeded       = 'RivaTuner has to be closed first.'
    foreignRtss       = 'Another copy of RivaTuner is running. Close it yourself.'
    closeFailed       = 'RivaTuner could not be closed.'
    notEnabled        = 'Turn the automatic frame cap on first.'
    badExe            = 'That is not the file name of a program.'
    denied            = 'That program name is too generic for a profile.'
    competitive       = 'Competitive games are never given a cap.'
    antiCheat         = 'This game uses anti-cheat, so it is never given a cap.'
    unreadable        = 'The game folder could not be read, so no cap is set.'
    changedSinceApply = 'A profile changed since KafkaBoost wrote it. Replacing it drops that change.'
    writeFailed       = 'A profile could not be written. Every change was undone.'
    untrustedData     = 'The KafkaBoost backup folder can be changed by others, so nothing in it is used.'
    badState          = 'The saved frame cap data cannot be read, so nothing was changed.'
    failed            = 'The frame cap step failed.'
}

function Stop-Fps([string]$Code, $CodeArgs = @{}) {
    $e = New-Object System.Exception ([string]$script:FpsMessages[$Code])
    $e.Data['code'] = "msg.fpscap.$Code"
    $e.Data['args'] = $CodeArgs
    throw $e
}

# ---- profile text (pure)

function Find-FpsSection([string]$Text, [string]$Section) {
    $header = [regex]::Match($Text, "(?m)^\[$([regex]::Escape($Section))\][ \t]*(?=\r?$)")
    if (-not $header.Success) { return $null }
    $start = $header.Index + $header.Length
    $next = ([regex]'(?m)^\[').Match($Text, $start)
    $end = if ($next.Success) { $next.Index } else { $Text.Length }
    return @{ start = $start; body = $Text.Substring($start, $end - $start) }
}

function Get-FpsKeyMatch([string]$Body, [string]$Key) {
    [regex]::Match($Body, "(?m)^$([regex]::Escape($Key))[ \t]*=[ \t]*([^\r\n]*)")
}

function Get-FpsIniValue([string]$Text, [string]$Section, [string]$Key) {
    $found = Find-FpsSection $Text $Section
    if (-not $found) { return $null }
    $match = Get-FpsKeyMatch $found.body $Key
    if ($match.Success) { return $match.Groups[1].Value.Trim() }
    return $null
}

# changes one value and keeps every other character; a missing key or section is added
function Set-FpsIniValue([string]$Text, [string]$Section, [string]$Key, $Value) {
    $found = Find-FpsSection $Text $Section
    if (-not $found) {
        $gap = if ($Text -and -not $Text.EndsWith("`n")) { "`r`n" } else { '' }
        return "$Text$gap[$Section]`r`n$Key`t= $Value`r`n"
    }
    $match = Get-FpsKeyMatch $found.body $Key
    if (-not $match.Success) { return $Text.Insert($found.start, "`r`n$Key`t= $Value") }
    $group = $match.Groups[1]
    return $Text.Remove($found.start + $group.Index, $group.Length).Insert($found.start + $group.Index, [string]$Value)
}

# ---- paths and profile values

function Get-FpsRtssDir($Config) {
    if ($script:FpsRtssDir) { return $script:FpsRtssDir }
    Join-Path ([string]${env:ProgramFiles(x86)}) $Config.folder
}
function Get-FpsExePath($Config) { Join-Path (Get-FpsRtssDir $Config) $Config.exe }
function Get-FpsProfilePath($Config, [string]$File) { Join-Path (Join-Path (Get-FpsRtssDir $Config) $Config.profileDir) $File }
function Get-FpsProfileName([string]$Exe) { "$Exe.cfg" }

function New-FpsValue([string]$Section, [string]$Key, [string]$Value) { [pscustomobject]@{ section = $Section; key = $Key; value = $Value } }
function Get-FpsExcludedValues { New-FpsValue 'Hooking' 'EnableHooking' '0' }
function Get-FpsCappedValues($Config) {
    New-FpsValue 'Hooking' 'EnableHooking' '1'
    New-FpsValue 'Framerate' 'Limit' $Config.cap
}
function Test-FpsCappedClass([string]$Class) { $Class -in 'offline', 'online' }

function Get-FpsBytes([string]$Path) { if (Test-Path -LiteralPath $Path -PathType Leaf) { return , [IO.File]::ReadAllBytes($Path) } }
# a real $null for a missing file: an empty result would be saved as {} by Windows PowerShell
function ConvertTo-FpsBase64($Bytes) {
    if ($null -eq $Bytes) { return $null }
    [Convert]::ToBase64String([byte[]]$Bytes)
}
function ConvertFrom-FpsBase64($Text) { if ($null -ne $Text) { return , [Convert]::FromBase64String($Text) } }

# ---- saved data: the games the user marked and, per profile, the bytes before and after our write

function Get-FpsStatePath { Join-Path $script:FpsDataDir 'state.json' }

function Assert-FpsItemTrusted([string]$Path) {
    $link = (Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint
    if ($link -or -not (& $script:GpuTrusted $Path)) { Stop-Fps 'untrustedData' @{ path = $Path } }
}

# this data is written back into Program Files by an elevated process, so others must not be able to change it
function Assert-FpsDataTrusted {
    if (-not (Test-Path -LiteralPath $script:FpsDataDir)) { return }
    Assert-FpsItemTrusted $script:FpsDataDir
    foreach ($item in Get-ChildItem -LiteralPath $script:FpsDataDir -Force) { Assert-FpsItemTrusted $item.FullName }
}

function Initialize-FpsDataDir {
    Assert-FpsDataTrusted
    $null = New-Item -ItemType Directory -Force -Path $script:FpsDataDir
    if (-not (& $script:GpuLock $script:FpsDataDir)) { throw "Could not protect $script:FpsDataDir" }
}

function Write-FpsJson([string]$Path, $Value) {
    Initialize-FpsDataDir
    Write-GpuDataFile $Path ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 6 -Compress)))
}

function Read-FpsJson([string]$Path) {
    Assert-FpsDataTrusted
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return [IO.File]::ReadAllText($Path) | ConvertFrom-Json } catch { Stop-Fps 'badState' @{ detail = $_.Exception.Message } }
}

function Get-FpsSaved {
    $saved = Read-FpsJson (Get-FpsStatePath)
    $state = @{ games = @(); files = @() }
    if ($saved) { $state.games = @($saved.games); $state.files = @($saved.files) }
    foreach ($file in $state.files) {
        if ($file.name -notmatch '^[^\\/:*?"<>|]+$') { Stop-Fps 'badState' @{ detail = [string]$file.name } }
    }
    return $state
}

function Save-FpsState($State) {
    if ($State.games.Count -or $State.files.Count) { Write-FpsJson (Get-FpsStatePath) $State; return }
    Remove-Item -LiteralPath (Get-FpsStatePath) -ErrorAction SilentlyContinue
}

function Get-FpsRecord($State, [string]$File) { $State.files | Where-Object { $_.name -eq $File } | Select-Object -First 1 }
function Test-FpsEnabled($Config, $State) { [bool](Get-FpsRecord $State $Config.globalProfile) }

# unchanged means: still what we wrote, or what was there before
function Test-FpsUntouched($Config, $Record) {
    $now = ConvertTo-FpsBase64 (Get-FpsBytes (Get-FpsProfilePath $Config $Record.name))
    return $now -ceq $Record.written -or $now -ceq $Record.original
}

# ---- the write list (preview shows exactly this)

# our own files are rebuilt from the original, so nothing from an earlier answer survives
function Get-FpsBaseBytes($Config, $State, [string]$File) {
    $record = Get-FpsRecord $State $File
    $bytes = if ($record) { ConvertFrom-FpsBase64 $record.original } else { Get-FpsBytes (Get-FpsProfilePath $Config $File) }
    if ($null -ne $bytes) { return , [byte[]]$bytes }
    $templates = Join-Path (Get-FpsRtssDir $Config) $Config.templateDir
    $template = Join-Path $templates $File
    if (-not (Test-Path -LiteralPath $template)) { $template = Join-Path $templates $Config.globalProfile }
    return , [IO.File]::ReadAllBytes($template)
}

function New-FpsChange($Config, $State, [string]$File, $Values) {
    $current = Get-FpsBytes (Get-FpsProfilePath $Config $File)
    $currentText = if ($null -ne $current) { ConvertFrom-GpuCfg $current } else { '' }
    $text = ConvertFrom-GpuCfg (Get-FpsBaseBytes $Config $State $File)
    $rows = foreach ($value in $Values) {
        $text = Set-FpsIniValue $text $value.section $value.key $value.value
        @{ section = $value.section; key = $value.key; old = (Get-FpsIniValue $currentText $value.section $value.key); new = $value.value }
    }
    [pscustomobject]@{ file = $File; current = $current; bytes = (ConvertTo-GpuCfgBytes $text); values = @($rows) }
}

function Get-FpsEnableChanges($Config, $State) {
    New-FpsChange $Config $State $Config.globalProfile (Get-FpsExcludedValues)
    foreach ($exe in $Config.competitive) { New-FpsChange $Config $State (Get-FpsProfileName $exe) (Get-FpsExcludedValues) }
}

function Get-FpsGameChange($Config, $State, [string]$Exe, [string]$Class) {
    $values = if (Test-FpsCappedClass $Class) { Get-FpsCappedValues $Config } else { Get-FpsExcludedValues }
    New-FpsChange $Config $State (Get-FpsProfileName $Exe) $values
}

# ---- all-or-nothing writes

function Write-FpsProfile([string]$Path, $Bytes) {
    if ($null -eq $Bytes) { Remove-Item -LiteralPath $Path -ErrorAction SilentlyContinue; return }
    $null = & $script:FpsWriter $Path ([byte[]]$Bytes)
    if ((ConvertTo-FpsBase64 (Get-FpsBytes $Path)) -cne (ConvertTo-FpsBase64 $Bytes)) { throw "$Path does not read back as written." }
}

function Assert-FpsUnedited($Config, $State, [string[]]$Files, [switch]$Overwrite) {
    if ($Overwrite) { return }
    $edited = @($Files | Where-Object { $record = Get-FpsRecord $State $_; $record -and -not (Test-FpsUntouched $Config $record) })
    if ($edited.Count) { Stop-Fps 'changedSinceApply' @{ files = ($edited -join ', ') } }
}

function New-FpsRecord($State, $Change) {
    $record = Get-FpsRecord $State $Change.file
    $original = if ($record) { $record.original } else { ConvertTo-FpsBase64 $Change.current }
    [pscustomobject]@{ name = $Change.file; original = $original; written = (ConvertTo-FpsBase64 $Change.bytes) }
}

# the state is saved first, so a crash in the middle still leaves the originals to revert to
function Write-FpsChanges($Config, $State, $Changes, $Games) {
    $names = @($Changes | ForEach-Object { $_.file })
    $next = @{
        games = @($Games)
        files = @($State.files | Where-Object { $names -notcontains $_.name }) + @($Changes | ForEach-Object { New-FpsRecord $State $_ })
    }
    Save-FpsState $next
    try { foreach ($change in $Changes) { Write-FpsProfile (Get-FpsProfilePath $Config $change.file) $change.bytes } }
    catch {
        $detail = $_.Exception.Message
        foreach ($change in $Changes) {
            $path = Get-FpsProfilePath $Config $change.file
            if ((ConvertTo-FpsBase64 (Get-FpsBytes $path)) -cne (ConvertTo-FpsBase64 $change.current)) { Write-FpsProfile $path $change.current }
        }
        Save-FpsState $State
        Stop-Fps 'writeFailed' @{ detail = $detail }
    }
}

# ---- RivaTuner processes

function Get-FpsRunning($Config) { @(& $script:FpsProcesses | Where-Object { $_.Name -eq $Config.exe }) }

function Close-FpsProcess($Config, $Processes) {
    try { foreach ($process in $Processes) { $null = & $script:FpsStop $process } } catch { Stop-Fps 'closeFailed' }
    $ids = @($Processes | ForEach-Object { $_.Id })
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if (-not @(Get-FpsRunning $Config | Where-Object { $ids -contains $_.Id }).Count) { return }
        $null = & $script:FpsWait 500
    }
    Stop-Fps 'closeFailed'
}

# profiles are only written with RivaTuner closed; only the installed copy is ever closed
function Close-FpsForWrite($Config, [bool]$Allowed) {
    $running = @(Get-FpsRunning $Config)
    if (-not $running.Count) { return }
    $exe = Get-FpsExePath $Config
    if (@($running | Where-Object { $_.Path -ne $exe }).Count) { Stop-Fps 'foreignRtss' }
    if (-not $Allowed) { Stop-Fps 'closeNeeded' }
    Close-FpsProcess $Config $running
}

# ---- engine: each public function returns { ok, code, args, data, message } and never throws

function New-FpsResult([bool]$Ok, [string]$Code, $CodeArgs = @{}, $Data = $null) {
    [pscustomobject]@{ ok = $Ok; code = "msg.fpscap.$Code"; args = $CodeArgs; data = $Data; message = [string]$script:FpsMessages[$Code] }
}

function Invoke-FpsGuarded([scriptblock]$Action) {
    $ErrorActionPreference = 'Stop'
    try { & $Action }
    catch {
        $code = [string]$_.Exception.Data['code'] -replace '^msg\.fpscap\.', ''
        if ($code) { New-FpsResult $false $code $_.Exception.Data['args'] } else { New-FpsResult $false 'failed' @{ detail = $_.Exception.Message } }
    }
}

# the app and the watcher are separate processes: both change profiles or RivaTuner only while holding this
$script:FpsExclusive = {
    param($body)
    $mutex = New-Object Threading.Mutex $false, 'Global\KafkaBoostFpsCap'
    try {
        try { $null = $mutex.WaitOne() } catch [Threading.AbandonedMutexException] { Write-Verbose 'the previous owner ended' }
        try { & $body } finally { $mutex.ReleaseMutex() }
    } finally { $mutex.Dispose() }
}

function Assert-FpsAdmin { if (-not (Test-Admin)) { Stop-Fps 'needsAdmin' } }
function Assert-FpsInstalled($Config) { if (-not (Test-Path -LiteralPath (Get-FpsExePath $Config))) { Stop-Fps 'notInstalled' } }

function Invoke-FpsChange([scriptblock]$Edit) {
    Invoke-FpsGuarded {
        Assert-FpsAdmin
        $config = Get-FpsConfig
        & $script:FpsExclusive { & $Edit $config (Get-FpsSaved) }
    }
}

function Get-FpsState {
    Invoke-FpsGuarded {
        $config = Get-FpsConfig
        $state = Get-FpsSaved
        New-FpsResult $true 'state' @{} @{
            installed = Test-Path -LiteralPath (Get-FpsExePath $config)
            running   = [bool]@(Get-FpsRunning $config).Count
            enabled   = Test-FpsEnabled $config $state
            games     = @($state.games)
            admin     = [bool](Test-Admin)
        }
    }
}

# without -Exe: what turning the feature on writes; with it: what marking that game writes
function Get-FpsPreview([string]$Exe, [string]$Class = 'offline') {
    Invoke-FpsGuarded {
        $config = Get-FpsConfig
        Assert-FpsInstalled $config
        $state = Get-FpsSaved
        $changes = if ($Exe) { Assert-FpsExeName $Exe; Get-FpsGameChange $config $state $Exe $Class } else { Get-FpsEnableChanges $config $state }
        New-FpsResult $true 'preview' @{} @{ files = @($changes | ForEach-Object { @{ file = $_.file; values = $_.values } }) }
    }
}

function Invoke-FpsEnable([switch]$CloseRtss, [switch]$Overwrite) {
    Invoke-FpsChange {
        param($config, $state)
        Assert-FpsInstalled $config
        Close-FpsForWrite $config $CloseRtss
        $changes = @(Get-FpsEnableChanges $config $state)
        Assert-FpsUnedited $config $state @($changes | ForEach-Object { $_.file }) -Overwrite:$Overwrite
        Write-FpsChanges $config $state $changes $state.games
        New-FpsResult $true 'enabled' @{} @{ files = @($changes | ForEach-Object { $_.file }) }
    }
}

# ---- marking a game

function Assert-FpsExeName([string]$Exe) { if ($Exe -notmatch '^[^\\/:*?"<>|]+\.exe$') { Stop-Fps 'badExe' } }

# the Steam game folder, or the folder of the exe
function Get-FpsGameFolder([string]$Path) {
    if ($Path -match '^(.*\\steamapps\\common\\[^\\]+)\\') { return $Matches[1] }
    Split-Path -Parent $Path
}

function Test-FpsAntiCheat($Config, [string]$Folder) {
    foreach ($item in Get-ChildItem -LiteralPath $Folder -Recurse -Depth 3 -Force -ErrorAction Stop) {
        foreach ($marker in $Config.antiCheatMarkers) { if ($item.Name -like "*$marker*") { return $true } }
    }
    return $false
}

# a cap needs proof: the exe is there, its folder can be read and shows no anti-cheat
function Assert-FpsCapAllowed($Config, [string]$Exe, [string]$Path) {
    if ($Config.competitive -contains $Exe) { Stop-Fps 'competitive' }
    if (-not $Path -or (Split-Path -Leaf $Path) -ne $Exe -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { Stop-Fps 'unreadable' }
    try { $found = Test-FpsAntiCheat $Config (Get-FpsGameFolder $Path) } catch { Stop-Fps 'unreadable' @{ detail = $_.Exception.Message } }
    if ($found) { Stop-Fps 'antiCheat' }
}

function Set-FpsGame([string]$Exe, [string]$Path, [string]$Name, [ValidateSet('offline', 'online', 'anticheat', 'unsure')][string]$Class,
    [switch]$CloseRtss, [switch]$Overwrite) {
    Invoke-FpsChange {
        param($config, $state)
        if (-not (Test-FpsEnabled $config $state)) { Stop-Fps 'notEnabled' }
        Assert-FpsInstalled $config
        Assert-FpsExeName $Exe
        if ($config.denied -contains $Exe) { Stop-Fps 'denied' }
        if (Test-FpsCappedClass $Class) { Assert-FpsCapAllowed $config $Exe $Path }
        Close-FpsForWrite $config $CloseRtss
        $change = Get-FpsGameChange $config $state $Exe $Class
        Assert-FpsUnedited $config $state @($change.file) -Overwrite:$Overwrite
        $game = [pscustomobject]@{ exe = $Exe; path = $Path; name = $Name; class = $Class }
        Write-FpsChanges $config $state @($change) (@($state.games | Where-Object { $_.exe -ne $Exe }) + $game)
        $running = [bool]@(& $script:FpsProcesses | Where-Object { $_.Name -eq $Exe }).Count
        New-FpsResult $true 'marked' @{ exe = $Exe } @{ class = $Class; appliesNextStart = $running }
    }
}

function Invoke-FpsRevert([switch]$CloseRtss, [switch]$Overwrite) {
    Invoke-FpsChange {
        param($config, $state)
        if (-not $state.files.Count) { return New-FpsResult $true 'revert.nothing' }
        Close-FpsForWrite $config $CloseRtss
        Assert-FpsUnedited $config $state @($state.files | ForEach-Object { $_.name }) -Overwrite:$Overwrite
        foreach ($record in $state.files) { Write-FpsProfile (Get-FpsProfilePath $config $record.name) (ConvertFrom-FpsBase64 $record.original) }
        Remove-Item -LiteralPath (Get-FpsStatePath)
        New-FpsResult $true 'reverted'
    }
}

# ---- installed Steam games (read only)

function Test-FpsIgnoredExe($Config, [string]$Exe) {
    if ($Config.denied -contains $Exe) { return $true }
    foreach ($pattern in $Config.ignore) { if ($Exe -like "*$pattern*") { return $true } }
    return $false
}

function Get-FpsSteamGame($Config, [string]$Library, [string]$Manifest) {
    $name = [regex]::Match($Manifest, '"name"\s+"([^"]*)"').Groups[1].Value
    $dir = [regex]::Match($Manifest, '"installdir"\s+"([^"]*)"').Groups[1].Value
    if (-not $dir -or $dir -match '[\\/:]|^\.') { return }
    $folder = Join-Path $Library "steamapps\common\$dir"
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { return }
    $exes = @(Get-ChildItem -LiteralPath $folder -Recurse -Depth 2 -File -Filter '*.exe' -ErrorAction SilentlyContinue |
            Where-Object { -not (Test-FpsIgnoredExe $Config $_.Name) } | ForEach-Object { @{ exe = $_.Name; path = $_.FullName } })
    $antiCheat = try { Test-FpsAntiCheat $Config $folder } catch { $null }
    @{ name = $name; dir = $folder; exes = $exes; antiCheat = $antiCheat }
}

function Get-FpsGames {
    Invoke-FpsGuarded {
        $config = Get-FpsConfig
        $games = foreach ($library in Get-SteamLibraries @(& $script:FpsSteamRoots)) {
            Get-ChildItem -Path (Join-Path $library 'steamapps\appmanifest_*.acf') -File -ErrorAction SilentlyContinue |
                ForEach-Object { Get-FpsSteamGame $config $library ([IO.File]::ReadAllText($_.FullName)) }
        }
        New-FpsResult $true 'scanned' @{} @{ games = @($games) }
    }
}
