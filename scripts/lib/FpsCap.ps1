# Automatic FPS cap through RivaTuner Statistics Server (RTSS): detection is off (EnableHooking=0) in the Global profile and in
# every competitive profile, and only games the user marked as single-player get Limit=60. Data lives in config\fpscap.json.
# Needs Cs2.ps1 (Steam libraries) and Gpu.ps1 (Latin-1 text, protected data folder) to be dot-sourced first.

$script:FpsConfigPath = Join-Path $PSScriptRoot '..\..\config\fpscap.json'
function Get-FpsConfig { Get-Content -LiteralPath $script:FpsConfigPath -Raw | ConvertFrom-Json }

$script:FpsRtssDir = $null   # default: the config folder under Program Files (x86)
$script:FpsDataDir = Join-Path ([string]$env:ProgramData) 'LegionTuningFps'
$script:FpsScanDepth = 6   # deep enough for <game>\<project>\Binaries\Win64 and a marker folder below it
$script:FpsBinaryFolders = 'Binaries', 'Win64', 'Win32', 'bin', 'x64', 'x86', 'Release', 'Shipping', 'Retail'
$script:FpsCheckLimit = 5   # checks in a row that may fail before the watch gives up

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
    badClass          = 'Say whether the game is offline, online, anti-cheat or unsure.'
    denied            = 'That program name is too generic for a profile.'
    competitive       = 'Competitive games are never given a cap.'
    antiCheat         = 'This game uses anti-cheat, so it is never given a cap.'
    unreadable        = 'The game folder could not be read, so no cap is set.'
    changedSinceApply = 'A profile changed since KafkaBoost wrote it. Replacing it drops that change.'
    writeFailed       = 'A profile could not be written. Every change was undone.'
    untrustedData     = 'The KafkaBoost backup folder can be changed by others, so nothing in it is used.'
    badState          = 'The saved frame cap data cannot be read, so nothing was changed.'
    failed            = 'The frame cap step failed.'
    watched           = 'The frame cap watch ended.'
    rtssStopped       = 'RivaTuner was closed.'
    rtssNotOurs       = 'RivaTuner was not started by KafkaBoost, so it was left as it is.'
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
    $text = [IO.File]::ReadAllText($Path)   # a locked file is a passing problem, unlike text that does not parse
    try { return $text | ConvertFrom-Json } catch { Stop-Fps 'badState' @{ detail = $_.Exception.Message } }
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
    if ($null -eq $Bytes) {
        if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
        return
    }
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

# RivaTuner and its helper programs: everything started from its folder
function Get-FpsInstalled($Config) {
    $folder = (Get-FpsRtssDir $Config) + '\'
    @(& $script:FpsProcesses | Where-Object { $_.Path -and $_.Path.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) })
}

function Close-FpsProcess($Processes) {
    # a process can end by itself before the stop: only what is still running afterwards counts
    foreach ($process in $Processes) { try { $null = & $script:FpsStop $process } catch { Write-Verbose $_.Exception.Message } }
    $ids = @($Processes | ForEach-Object { $_.Id })
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if (-not @(& $script:FpsProcesses | Where-Object { $ids -contains $_.Id }).Count) { return }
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
    Close-FpsProcess (Get-FpsInstalled $Config)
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
        $changes = if ($Exe) { Assert-FpsGameAnswer $config $Exe $Class; Get-FpsGameChange $config $state $Exe $Class } else { Get-FpsEnableChanges $config $state }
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

# what a game may be marked as, whatever the folder shows
function Assert-FpsGameAnswer($Config, [string]$Exe, [string]$Class) {
    if ($Exe -notmatch '^[^\\/:*?"<>|]+\.exe$') { Stop-Fps 'badExe' }
    if ($Config.denied -contains $Exe) { Stop-Fps 'denied' }
    if ($Class -notin 'offline', 'online', 'anticheat', 'unsure') { Stop-Fps 'badClass' }
    if ((Test-FpsCappedClass $Class) -and $Config.competitive -contains $Exe) { Stop-Fps 'competitive' }
}

function Test-FpsStopFolder([string]$Folder) {
    if (-not $Folder -or $Folder.TrimEnd('\') -eq ([IO.Path]::GetPathRoot($Folder)).TrimEnd('\')) { return $true }
    $libraries = @(Get-SteamLibraries @(& $script:FpsSteamRoots) | ForEach-Object { $_; "$_\steamapps"; "$_\steamapps\common" })
    # shared folders hold vendor folders of their own (for example %LOCALAPPDATA%\BattlEye), so the walk ends there
    $shared = $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:PUBLIC, "$env:SystemDrive\Users",
        $env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, ([IO.Path]::GetTempPath().TrimEnd('\'))
    return (@($shared) + $libraries) -contains $Folder
}

# the Steam game folder, or the first folder above the exe that is not a folder for binaries
function Get-FpsGameFolder([string]$Path) {
    if ($Path -match '^(.*\\steamapps\\common\\[^\\]+)\\') { return $Matches[1] }
    $folder = Split-Path -Parent $Path
    while ($script:FpsBinaryFolders -contains (Split-Path -Leaf $folder) -and -not (Test-FpsStopFolder (Split-Path -Parent $folder))) {
        $folder = Split-Path -Parent $folder
    }
    return $folder
}

function Test-FpsMarker($Config, $Items) {
    foreach ($item in $Items) {
        foreach ($marker in $Config.antiCheatMarkers) { if ($item.Name -like "*$marker*") { return $true } }
    }
    return $false
}

# everything below the game folder, and what lies directly in each folder above it (not inside its neighbours)
function Test-FpsAntiCheat($Config, [string]$Folder) {
    if (Test-FpsStopFolder $Folder) { throw "$Folder is not a game folder." }
    if (Test-FpsMarker $Config (Get-ChildItem -LiteralPath $Folder -Recurse -Depth $script:FpsScanDepth -Force -ErrorAction Stop)) { return $true }
    if ($Folder -match '\\steamapps\\common\\') { return $false }
    for ($above = Split-Path -Parent $Folder; -not (Test-FpsStopFolder $above); $above = Split-Path -Parent $above) {
        if (Test-FpsMarker $Config (Get-ChildItem -LiteralPath $above -Force -ErrorAction Stop)) { return $true }
    }
    return $false
}

# why a game may not be capped: a cap needs proof that the exe is there and its folders show no anti-cheat
function Get-FpsCapDenial($Config, [string]$Exe, [string]$Path) {
    if (-not $Path -or (Split-Path -Leaf $Path) -ne $Exe -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 'unreadable' }
    try { if (Test-FpsAntiCheat $Config (Get-FpsGameFolder $Path)) { return 'antiCheat' } } catch { return 'unreadable' }
}

function Get-FpsGame($State, [string]$Exe) { $State.games | Where-Object { $_.exe -eq $Exe } | Select-Object -First 1 }

function Save-FpsGame($Config, $State, $Change, $Game) {
    Write-FpsChanges $Config $State @($Change) (@($State.games | Where-Object { $_.exe -ne $Game.exe }) + $Game)
}

# takes a cap away without asking: RivaTuner is closed and the game gets a profile that keeps it out
function Disable-FpsCap($Config, $State, $Game, [string]$Denial) {
    $class = if ($Denial -eq 'antiCheat') { 'anticheat' } else { 'unsure' }
    Close-FpsProcess (Get-FpsInstalled $Config)
    $excluded = [pscustomobject]@{ exe = $Game.exe; path = $Game.path; name = $Game.name; class = $class }
    Save-FpsGame $Config $State (Get-FpsGameChange $Config $State $Game.exe $class) $excluded
}

function Set-FpsGame([string]$Exe, [string]$Path, [string]$Name, [string]$Class,
    [switch]$CloseRtss, [switch]$Overwrite) {
    Invoke-FpsChange {
        param($config, $state)
        if (-not (Test-FpsEnabled $config $state)) { Stop-Fps 'notEnabled' }
        Assert-FpsInstalled $config
        Assert-FpsGameAnswer $config $Exe $Class
        if (Test-FpsCappedClass $Class) {
            $denial = Get-FpsCapDenial $config $Exe $Path
            if ($denial) {
                $marked = Get-FpsGame $state $Exe
                if ($marked -and (Test-FpsCappedClass $marked.class)) { Disable-FpsCap $config $state $marked $denial }
                Stop-Fps $denial
            }
        }
        Close-FpsForWrite $config $CloseRtss
        $change = Get-FpsGameChange $config $state $Exe $Class
        Assert-FpsUnedited $config $state @($change.file) -Overwrite:$Overwrite
        $game = [pscustomobject]@{ exe = $Exe; path = $Path; name = $Name; class = $Class }
        Save-FpsGame $config $state $change $game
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

# Steam installs tools and runtimes like games
function Test-FpsExcludedApp($Config, [string]$AppId, [string]$Name) {
    if ($Config.excludedAppIds -contains $AppId) { return $true }
    return [bool]@($Config.excludedAppNames | Where-Object { $Name -like $_ }).Count
}

# every installed app of every Steam library, from its manifest
function Get-FpsSteamApps($Config) {
    foreach ($library in Get-SteamLibraries @(& $script:FpsSteamRoots)) {
        foreach ($file in Get-ChildItem -Path (Join-Path $library 'steamapps\appmanifest_*.acf') -File -ErrorAction SilentlyContinue) {
            try { $manifest = [IO.File]::ReadAllText($file.FullName) } catch { Write-Verbose $_.Exception.Message; continue }   # Steam rewrites them
            $dir = [regex]::Match($manifest, '"installdir"\s+"([^"]*)"').Groups[1].Value
            if (-not $dir -or $dir -match '[\\/:]|^\.') { continue }
            $name = [regex]::Match($manifest, '"name"\s+"([^"]*)"').Groups[1].Value
            $id = [regex]::Match($manifest, '"appid"\s+"(\d+)"').Groups[1].Value
            @{ name = $name; folder = Join-Path $library "steamapps\common\$dir"; excluded = Test-FpsExcludedApp $Config $id $name }
        }
    }
}

function Get-FpsSteamGame($Config, $App) {
    if (-not (Test-Path -LiteralPath $App.folder -PathType Container)) { return }
    $exes = @(Get-ChildItem -LiteralPath $App.folder -Recurse -Depth $script:FpsScanDepth -File -Filter '*.exe' -ErrorAction SilentlyContinue |
            Where-Object { -not (Test-FpsIgnoredExe $Config $_.Name) } | ForEach-Object { @{ exe = $_.Name; path = $_.FullName } })
    $antiCheat = try { Test-FpsAntiCheat $Config $App.folder } catch { $null }
    @{ name = $App.name; dir = $App.folder; exes = $exes; antiCheat = $antiCheat }
}

function Get-FpsGames {
    Invoke-FpsGuarded {
        $config = Get-FpsConfig
        $games = Get-FpsSteamApps $config | Where-Object { -not $_.excluded } | ForEach-Object { Get-FpsSteamGame $config $_ }
        New-FpsResult $true 'scanned' @{} @{ games = @($games) }
    }
}

# ---- keeping RivaTuner running

function Get-FpsOwnerPath { Join-Path $script:FpsDataDir 'rtss.json' }

function Start-FpsRtss($Config) {
    $process = & $script:FpsStart (Get-FpsExePath $Config)
    try { Write-FpsJson (Get-FpsOwnerPath) @{ id = $process.Id; start = $process.StartTime.ToFileTimeUtc() } }
    catch {
        Close-FpsProcess (Get-FpsInstalled $Config)
        throw
    }
}

# the process we started: same id, same start time (ids are reused) and the installed path
function Get-FpsOwned($Config) {
    $owner = Read-FpsJson (Get-FpsOwnerPath)
    if (-not $owner) { return }
    $exe = Get-FpsExePath $Config
    $sameId = @(Get-FpsRunning $Config | Where-Object { $_.Id -eq $owner.id })
    if (@($sameId | Where-Object { -not $_.Path -or -not $_.StartTime }).Count) { throw 'The RivaTuner process cannot be read.' }
    $sameId | Where-Object { $_.Path -eq $exe -and $_.StartTime.ToFileTimeUtc() -eq $owner.start }
}

function Stop-FpsOwned($Config) {
    $owned = @(Get-FpsOwned $Config)
    if ($owned.Count) { Close-FpsProcess (Get-FpsInstalled $Config) }
    Remove-Item -LiteralPath (Get-FpsOwnerPath) -ErrorAction SilentlyContinue
    return [bool]$owned.Count
}

function Stop-FpsRtss {
    Invoke-FpsChange {
        param($config, $state)
        New-FpsResult $true $(if (Stop-FpsOwned $config) { 'rtssStopped' } else { 'rtssNotOurs' })
    }
}

# ---- watch

function Send-FpsEvent($Watch, [string]$Name, [hashtable]$Data = @{}) { & $Watch.onEvent (@{ event = $Name } + $Data) | Out-Host }

function Get-FpsCompetitive($Config, $State) {
    @($Config.competitive) + @($State.games | Where-Object { $_.class -eq 'anticheat' } | ForEach-Object { $_.exe })
}

function Test-FpsValues($Config, [string]$File, $Values) {
    $bytes = Get-FpsBytes (Get-FpsProfilePath $Config $File)
    if ($null -eq $bytes) { return $false }
    $text = ConvertFrom-GpuCfg $bytes
    foreach ($value in $Values) { if ((Get-FpsIniValue $text $value.section $value.key) -ne $value.value) { return $false } }
    return $true
}

# the profiles that keep RivaTuner away from programs, plus the cap of every marked game that is running
function Get-FpsDiffering($Config, $State, $Processes) {
    $excluded = @($Config.competitive) + @($State.games | Where-Object { -not (Test-FpsCappedClass $_.class) } | ForEach-Object { $_.exe })
    $files = @($Config.globalProfile) + @($excluded | Select-Object -Unique | ForEach-Object { Get-FpsProfileName $_ })
    $blocking = @($files | Where-Object { -not (Test-FpsValues $Config $_ (Get-FpsExcludedValues)) })
    $names = @($Processes | ForEach-Object { $_.Name })
    $uncapped = @($State.games | Where-Object { (Test-FpsCappedClass $_.class) -and $names -contains $_.exe } |
            ForEach-Object { Get-FpsProfileName $_.exe } | Where-Object { -not (Test-FpsValues $Config $_ (Get-FpsCappedValues $Config)) })
    return @{ blocking = $blocking; all = $blocking + $uncapped }
}

function Send-FpsDiffering($Watch, [string[]]$Files) {
    $joined = $Files -join ', '
    if ($joined -ne $Watch.differs) { Send-FpsEvent $Watch 'differs' @{ files = $joined } }
    $Watch.differs = $joined
}

function Test-FpsUnder([string]$Path, [string[]]$Folders) {
    [bool]@($Folders | Where-Object { $Path.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count
}

function Send-FpsUnknown($Config, $State, $Watch, $Processes) {
    $known = @(Get-FpsCompetitive $Config $State) + @($State.games | ForEach-Object { $_.exe })
    foreach ($process in $Processes) {
        $name = $process.Name
        if (-not $process.Path -or $known -contains $name -or $Watch.seen[$name] -or (Test-FpsIgnoredExe $Config $name)) { continue }
        if (-not (Test-FpsUnder $process.Path $Watch.libraries) -or (Test-FpsUnder $process.Path $Watch.tools)) { continue }
        $Watch.seen[$name] = $true
        Send-FpsEvent $Watch 'unknown' @{ exe = $name; path = $process.Path }
    }
}

# closes any installed copy, whoever started it; $true when there was something to close
function Close-FpsInstalled($Config) {
    $installed = @(Get-FpsInstalled $Config)
    if (-not $installed.Count) { return $false }
    Close-FpsProcess $installed
    Remove-Item -LiteralPath (Get-FpsOwnerPath) -ErrorAction SilentlyContinue
    return $true
}

function Close-FpsForGame($Config, $Watch, [string]$Exe) {
    if (-not $Watch.competitive) {
        Send-FpsEvent $Watch 'competitive' @{ exe = $Exe }
        $Watch.differs = ''   # said again after the game if it still holds
    }
    $Watch.competitive = $true
    $Watch.startFailed = $false
    try { $closed = Close-FpsInstalled $Config } catch {
        if (-not $Watch.closeFailed) { Send-FpsEvent $Watch 'closeFailed' }
        $Watch.closeFailed = $true
        return
    }
    if ($closed) { Send-FpsEvent $Watch 'stopped' }
}

# marked games are checked again when the watch starts and each time they start; returns the saved data as it then is
function Update-FpsCaps($Config, $State, $Watch, $Processes) {
    $names = @($Processes | ForEach-Object { $_.Name })
    $running = @()
    $Watch.unreadable = @()
    foreach ($game in @($State.games | Where-Object { Test-FpsCappedClass $_.class })) {
        $started = $names -contains $game.exe
        if ($started) { $running += $game.exe }
        if ($Watch.checked -and -not ($started -and $Watch.running -notcontains $game.exe)) { continue }
        $denial = Get-FpsCapDenial $Config $game.exe $game.path
        if (-not $denial) { continue }
        if ($denial -eq 'unreadable') {   # may pass: the class stays, and the next check looks again
            if ($started) { $Watch.unreadable += $game.exe; $running = @($running | Where-Object { $_ -ne $game.exe }) }
            continue
        }
        $wasRunning = [bool]@(Get-FpsRunning $Config).Count
        Disable-FpsCap $Config $State $game $denial
        Send-FpsEvent $Watch 'antiCheat' @{ exe = $game.exe; reason = $denial }
        if ($wasRunning) { Send-FpsEvent $Watch 'stopped' }
        $State = Get-FpsSaved
    }
    $Watch.checked = $true
    $Watch.running = $running
    return $State
}

function Restore-FpsRunning($Config, $Watch) {
    try { Start-FpsRtss $Config } catch {
        $Watch.startFailed = $true
        Send-FpsEvent $Watch 'startFailed' @{ detail = $_.Exception.Message }
        return
    }
    Send-FpsEvent $Watch $(if ($Watch.competitive) { 'rtssReturned' } else { 'started' })
}

function Get-FpsPlayed($Watch, $Processes) { @($Processes | Where-Object { $Watch.competitors -contains $_.Name }) }

function Invoke-FpsTick($Config, $State, $Watch, $Processes) {
    # known before anything can fail, and closed for before the slow checks
    $Watch.competitors = @(Get-FpsCompetitive $Config $State)
    $playing = Get-FpsPlayed $Watch $Processes
    if (-not $playing) {
        $State = Update-FpsCaps $Config $State $Watch $Processes
        $Watch.competitors = @(Get-FpsCompetitive $Config $State) + $Watch.unreadable
        $playing = Get-FpsPlayed $Watch $Processes
    }
    Send-FpsUnknown $Config $State $Watch $Processes
    if ($playing) { Close-FpsForGame $Config $Watch $playing[0].Name; return }
    $differing = Get-FpsDiffering $Config $State $Processes
    Send-FpsDiffering $Watch $differing.all
    if (-not $differing.blocking.Count -and -not $Watch.startFailed -and -not @(Get-FpsRunning $Config).Count) {
        $late = Get-FpsPlayed $Watch @(& $script:FpsProcesses)   # a game may have started while this check waited and read
        if ($late) { Close-FpsForGame $Config $Watch $late[0].Name; return }
        Restore-FpsRunning $Config $Watch
    }
    $Watch.competitive = $false
    $Watch.closeFailed = $false
}

function New-FpsWatch($Config, [scriptblock]$OnEvent) {
    @{
        onEvent     = $OnEvent
        libraries   = @(Get-SteamLibraries @(& $script:FpsSteamRoots) | ForEach-Object { Join-Path $_ 'steamapps\common\' })
        tools       = @(Get-FpsSteamApps $Config | Where-Object { $_.excluded } | ForEach-Object { "$($_.folder)\" })
        seen        = @{}
        differs     = ''
        competitive = $false
        startFailed = $false
        closeFailed = $false
        checked     = $false
        running     = @()
        competitors = @($Config.competitive)
        unreadable  = @()
    }
}

# one check: $false when the watch has to end
function Step-FpsWatch($Config, $Watch, [string]$StopFile, [int]$ParentPid) {
    if ($StopFile -and (Test-Path -LiteralPath $StopFile)) { return $false }
    $processes = @(& $script:FpsProcesses)
    if ($ParentPid -and -not @($processes | Where-Object { $_.Id -eq $ParentPid }).Count) { return $false }
    & $script:FpsExclusive {
        $state = Get-FpsSaved
        if (-not (Test-FpsEnabled $Config $state)) { return $false }
        Invoke-FpsTick $Config $state $Watch $processes
        return $true
    }
}

function Test-FpsPlaying($Watch) { [bool](Get-FpsPlayed $Watch @(& $script:FpsProcesses)) }

# a record a killed watch left behind that no longer points to a running RivaTuner is dropped
function Repair-FpsOwner($Config) {
    try { if (@(Get-FpsOwned $Config).Count) { return } }
    catch { if ($_.Exception.Data['code'] -ne 'msg.fpscap.badState') { return } }   # only a record that says nothing is dropped unread
    Remove-Item -LiteralPath (Get-FpsOwnerPath) -ErrorAction SilentlyContinue
}

# a failed check is tried again, unless the saved data cannot be used or it keeps failing
function Resolve-FpsCheckError($Config, $Watch, $ErrorRecord, [int]$Failures) {
    if ($ErrorRecord.Exception.Data['code'] -in 'msg.fpscap.badState', 'msg.fpscap.untrustedData' -or $Failures -ge $script:FpsCheckLimit) { throw $ErrorRecord }
    if ($Failures -eq 1) { Send-FpsEvent $Watch 'error' @{ detail = $ErrorRecord.Exception.Message } }
    try { & $script:FpsExclusive { if ((Test-FpsPlaying $Watch) -and (Close-FpsInstalled $Config)) { Send-FpsEvent $Watch 'stopped' } } }
    catch { Write-Verbose $_.Exception.Message }   # the next check tries again
}

# ours is always closed; during a competitive game, or when ownership cannot be read, any installed copy is
function Stop-FpsWatch($Config, $Watch) {
    try {
        & $script:FpsExclusive {
            $closed = if (Test-FpsPlaying $Watch) { Close-FpsInstalled $Config }
            else { try { Stop-FpsOwned $Config } catch { Close-FpsInstalled $Config } }
            if ($closed) { Send-FpsEvent $Watch 'stopped' }
        }
    } catch {
        # reported, not thrown: an error that ended the watch must stay the result
        if (-not $Watch.closeFailed) { Send-FpsEvent $Watch 'closeFailed' @{ detail = $_.Exception.Message } }
    }
}

# keeps RivaTuner running while the feature is on, except while a competitive game runs
function Watch-Fps([int]$IntervalSec = 5, [string]$StopFile, [int]$ParentPid, [scriptblock]$OnEvent = {}) {
    Invoke-FpsGuarded {
        Assert-FpsAdmin
        $config = Get-FpsConfig
        Assert-FpsInstalled $config
        if (-not (Test-FpsEnabled $config (Get-FpsSaved))) { Stop-Fps 'notEnabled' }
        $watch = New-FpsWatch $config $OnEvent
        & $script:FpsExclusive { Repair-FpsOwner $config }
        $failures = 0
        try {
            while ($true) {
                try {
                    if (-not (Step-FpsWatch $config $watch $StopFile $ParentPid)) { break }
                    $failures = 0
                } catch { $failures++; Resolve-FpsCheckError $config $watch $_ $failures }
                $null = & $script:FpsWait ($IntervalSec * 1000)
            }
        } finally { Stop-FpsWatch $config $watch }
        New-FpsResult $true 'watched'
    }
}
