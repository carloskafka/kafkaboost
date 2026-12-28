# Pester tests for scripts\lib\FpsCap.ps1. A fake RivaTuner folder, fake processes and a fake Steam library in a temp folder stand
# in for the real ones and every side effect goes through a script-variable seam: no RTSS file or process is touched.

Describe 'Auto FPS cap' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Setup.ps1')
        . (Join-Path $PSScriptRoot '..\scripts\lib\Sensors.ps1')
        . (Join-Path $PSScriptRoot '..\scripts\lib\Gpu.ps1')
        . (Join-Path $PSScriptRoot '..\scripts\lib\Cs2.ps1')
        . (Join-Path $PSScriptRoot '..\scripts\lib\FpsCap.ps1')
        $script:Cfg = Get-FpsConfig
        $script:DefaultExclusive = $script:FpsExclusive

        function Test-Admin { $script:Admin }                 # never the real check
        function Get-Text([string]$Path) { [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path)) }
        function Set-Text([string]$Path, [string]$Text) { [IO.File]::WriteAllBytes($Path, [Text.Encoding]::ASCII.GetBytes($Text)) }
        function Get-ProfilePath([string]$Name) { Join-Path $script:ProfileDir $Name }
        function Get-ProfileNames { @(Get-ChildItem -LiteralPath $script:ProfileDir -File | ForEach-Object { $_.Name } | Sort-Object) }
        function Get-Value([string]$Name, [string]$Section, [string]$Key) { Get-FpsIniValue (Get-Text (Get-ProfilePath $Name)) $Section $Key }
        function New-Rtss([string]$Path = $script:RtssExe, [int]$Id = 500) { [pscustomobject]@{ Id = $Id; Name = 'RTSS.exe'; Path = $Path; StartTime = [datetime]'2026-01-01' } }
        function New-Game([string]$Name, [string]$Path = $null, [int]$Id = 900) { [pscustomobject]@{ Id = $Id; Name = $Name; Path = $Path; StartTime = $null } }
        function Add-SteamGame([string]$Dir, [string[]]$Files, [int]$AppId = 1) {
            $common = Join-Path $script:Steam "steamapps\common\$Dir"
            foreach ($file in $Files) {
                $path = Join-Path $common $file
                New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
                Set-Content $path 'fake' -Encoding ASCII
            }
            Set-Content (Join-Path $script:Steam "steamapps\appmanifest_$AppId.acf") "`"AppState`"`n{`n`t`"appid`"`t`t`"$AppId`"`n`t`"name`"`t`t`"$Dir Name`"`n`t`"installdir`"`t`t`"$Dir`"`n}" -Encoding ASCII
            return $common
        }
        # a fresh fake PC; every seam of FpsCap.ps1 is replaced
        function New-FpsSandbox {
            $root = New-Sandbox
            $script:FpsRtssDir = Join-Path $root 'RivaTuner Statistics Server'
            $script:FpsDataDir = Join-Path $root 'data'
            $script:ProfileDir = Join-Path $script:FpsRtssDir 'Profiles'
            $templates = Join-Path $script:FpsRtssDir 'ProfileTemplates'
            New-Item -ItemType Directory -Force $script:ProfileDir, $templates | Out-Null
            $script:RtssExe = Join-Path $script:FpsRtssDir 'RTSS.exe'
            Set-Content $script:RtssExe 'fake' -Encoding ASCII   # never executed
            $script:GlobalTemplate = "[OSD]`r`nEnableOSD`t`t= 1`r`n`r`n[Framerate]`r`nLimit`t`t`t= 0`r`nLimitTime`t`t= 0`r`n`r`n[Hooking]`r`nEnableHooking`t`t= 1`r`n"
            Set-Text (Join-Path $templates 'Global') $script:GlobalTemplate
            Set-Text (Join-Path $templates 'r5apex.exe.cfg') "[Hooking]`r`nInjectionDelayTriggers`t= r5apex.exe"
            $script:Steam = Join-Path $root 'Steam'
            New-Item -ItemType Directory -Force (Join-Path $script:Steam 'steamapps\common') | Out-Null
            $script:Admin = $true
            $script:Calls = New-Object System.Collections.ArrayList
            $script:Running = New-Object System.Collections.ArrayList
            $script:GpuLock = { param($dir) $true }
            $script:GpuTrusted = { param($path) $true }   # temp folders belong to the test user
            $script:GpuDataWriter = { param($path, $bytes) [IO.File]::WriteAllBytes($path, $bytes) }
            $script:FpsSteamRoots = { $script:Steam }
            $script:FpsProcesses = { $script:Running.ToArray() }
            $script:FpsStop = { param($process) [void]$script:Calls.Add("stop $($process.Id)"); $script:Running.Remove($process) }
            $script:FpsStart = { param($exe) [void]$script:Calls.Add('start'); $p = New-Rtss $exe 700; [void]$script:Running.Add($p); $p }
            $script:FpsWriter = { param($path, $bytes) [void]$script:Calls.Add("write $(Split-Path -Leaf $path)"); [IO.File]::WriteAllBytes($path, $bytes) }
            $script:FpsWait = { param($milliseconds) }
            $script:Events = New-Object System.Collections.ArrayList
            $script:Ticks = @()
            $script:Stop = Join-Path $root 'stop'
            # each wait runs the next step of the test; after the last one the stop file appears
            $script:Tick = 0
            $script:FpsWait = { param($milliseconds)
                if ($milliseconds -lt 1000) { return }   # the short waits of a close are not watch ticks
                if ($script:Tick -lt $script:Ticks.Count) { & $script:Ticks[$script:Tick]; $script:Tick++ } else { Set-Content $script:Stop 'x' }
            }
            $script:FpsExclusive = { param($body) $script:Locked = $true; try { & $body } finally { $script:Locked = $false } }
        }
        function Invoke-Watch([scriptblock[]]$Ticks = @(), [int]$ParentPid = 0) {
            $script:Ticks = $Ticks
            Watch-Fps -IntervalSec 1 -StopFile $script:Stop -ParentPid $ParentPid -OnEvent { param($e) [void]$script:Events.Add($e) }
        }
        function Get-EventNames { @($script:Events | ForEach-Object { $_.event }) -join ',' }
        function Get-Count([string]$Call) { @($script:Calls | Where-Object { $_ -like $Call }).Count }
        function Start-Playing([string]$Exe, [string]$Path) { [void]$script:Running.Add((New-Game $Exe $Path)) }
        function Stop-Playing { foreach ($p in @($script:Running | Where-Object { $_.Name -ne 'RTSS.exe' })) { $script:Running.Remove($p) } }
        function Set-Marked([string]$Dir, [string]$Exe, [string]$Class = 'offline') {
            $common = Add-SteamGame $Dir @($Exe)
            Set-FpsGame -Exe $Exe -Path (Join-Path $common $Exe) -Name $Dir -Class $Class
        }
    }

    BeforeEach { New-FpsSandbox }

    It 'MVP1-F01 changes only the named key inside the named section' {
        $text = "[Framerate]`r`nLimitTime`t= 5`r`nLimit`t`t= 0`r`n[Other]`r`nLimit`t`t= 7`r`n"
        $new = Set-FpsIniValue $text 'Framerate' 'Limit' 60
        Assert-Equal $new "[Framerate]`r`nLimitTime`t= 5`r`nLimit`t`t= 60`r`n[Other]`r`nLimit`t`t= 7`r`n" 'text'
        Assert-Equal (Get-FpsIniValue $new 'Framerate' 'Limit') '60' 'read back'
        Assert-Equal ($null -eq (Get-FpsIniValue $new 'Hooking' 'Limit')) $true 'missing section'
    }

    It 'MVP1-F02 adds a missing key or section, also after a last line without newline' {
        $added = Set-FpsIniValue "[Hooking]`r`nCBTFlags`t= 0" 'Hooking' 'EnableHooking' 0
        Assert-Equal (Get-FpsIniValue $added 'Hooking' 'EnableHooking') '0' 'key'
        Assert-Equal (Get-FpsIniValue $added 'Hooking' 'CBTFlags') '0' 'old key'
        $section = Set-FpsIniValue "[Hooking]`r`nEnableHooking`t= 0" 'Framerate' 'Limit' 60
        Assert-Equal (Get-FpsIniValue $section 'Framerate' 'Limit') '60' 'section'
        Assert-Equal (Get-FpsIniValue $section 'Hooking' 'EnableHooking') '0' 'previous section'
        Assert-Equal (Get-FpsIniValue (Set-FpsIniValue '' 'Framerate' 'Limit' 60) 'Framerate' 'Limit') '60' 'empty file'
    }

    It 'MVP1-F03 state reports installed and running and writes nothing' {
        [void]$script:Running.Add((New-Rtss))
        $r = Get-FpsState
        Assert-Equal $r.code 'msg.fpscap.state' 'code'
        Assert-Equal $r.data.installed $true 'installed'
        Assert-Equal $r.data.running $true 'running'
        Assert-Equal $r.data.enabled $false 'enabled'
        Assert-Equal (Test-Path $script:FpsDataDir) $false 'no data folder'
        Assert-Equal $script:Calls.Count 0 'no calls'
    }

    It 'MVP1-F04 preview lists file, old and new values and writes nothing' {
        Set-Text (Get-ProfilePath 'cs2.exe.cfg') "[Hooking]`r`nEnableHooking`t= 1`r`n"
        $r = Get-FpsPreview
        Assert-Equal $r.ok $true 'ok'
        Assert-Equal @($r.data.files).Count ($script:Cfg.competitive.Count + 1) 'Global and every competitive exe'
        $cs2 = @($r.data.files | Where-Object { $_.file -eq 'cs2.exe.cfg' })[0]
        Assert-Equal $cs2.values[0].key 'EnableHooking' 'key'
        Assert-Equal $cs2.values[0].old '1' 'old'
        Assert-Equal $cs2.values[0].new '0' 'new'
        $game = @((Get-FpsPreview -Exe 'witcher3.exe' -Class 'offline').data.files)
        Assert-Equal $game.Count 1 'one profile for a game'
        Assert-Equal (($game[0].values | ForEach-Object { "$($_.key)=$($_.new)" }) -join ',') 'EnableHooking=1,Limit=60' 'game values'
        Assert-Equal $script:Calls.Count 0 'nothing written'
    }

    It 'MVP1-F05 enable turns detection off in Global and every competitive profile' {
        $r = Invoke-FpsEnable
        Assert-Equal $r.code 'msg.fpscap.enabled' 'code'
        foreach ($name in @('Global') + @($script:Cfg.competitive | ForEach-Object { "$_.cfg" })) {
            Assert-Equal (Get-Value $name 'Hooking' 'EnableHooking') '0' $name
        }
        Assert-Equal (Get-Value 'Global' 'OSD' 'EnableOSD') '1' 'Global comes from the template'
        Assert-Equal (Get-Value 'r5apex.exe.cfg' 'Hooking' 'InjectionDelayTriggers') 'r5apex.exe' 'a vendor template is kept'
        Assert-Equal (Get-FpsState).data.enabled $true 'enabled'
    }

    It 'MVP1-F06 a failing write undoes every write and stays off' {
        $original = "[Hooking]`r`nEnableHooking`t= 1`r`n"
        Set-Text (Get-ProfilePath 'cs2.exe.cfg') $original
        $script:FpsWriter = { param($path, $bytes) if ($path -like '*r5apex.exe.cfg') { throw 'disk full' }; [IO.File]::WriteAllBytes($path, $bytes) }
        $r = Invoke-FpsEnable
        Assert-Equal $r.code 'msg.fpscap.writeFailed' 'code'
        Assert-Equal ((Get-ProfileNames) -join ',') 'cs2.exe.cfg' 'created profiles are deleted'
        Assert-Equal (Get-Text (Get-ProfilePath 'cs2.exe.cfg')) $original 'restored'
        Assert-Equal (Get-FpsState).data.enabled $false 'off'
    }

    It 'MVP1-F07 a write that does not read back undoes everything' {
        $script:FpsWriter = { param($path, $bytes) if ($path -like '*cs2.exe.cfg') { $bytes = [byte[]](1, 2) }; [IO.File]::WriteAllBytes($path, $bytes) }
        Assert-Equal (Invoke-FpsEnable).code 'msg.fpscap.writeFailed' 'code'
        Assert-Equal @(Get-ProfileNames).Count 0 'nothing left'
    }

    It 'MVP1-F08 asks before closing RivaTuner and never closes another copy' {
        [void]$script:Running.Add((New-Rtss))
        Assert-Equal (Invoke-FpsEnable).code 'msg.fpscap.closeNeeded' 'consent'
        Assert-Equal $script:Calls.Count 0 'nothing done'
        Assert-Equal (Invoke-FpsEnable -CloseRtss).code 'msg.fpscap.enabled' 'closed with consent'
        Assert-Equal $script:Calls[0] 'stop 500' 'stopped first'
        $script:Running.Clear(); [void]$script:Running.Add((New-Rtss 'D:\other\RTSS.exe' 501))
        Assert-Equal (Invoke-FpsEnable -CloseRtss).code 'msg.fpscap.foreignRtss' 'foreign copy'
    }

    It 'MVP1-F09 refuses without admin rights or without RivaTuner' {
        $script:Admin = $false
        foreach ($r in (Invoke-FpsEnable), (Invoke-FpsRevert), (Set-FpsGame -Exe 'a.exe' -Class 'unsure')) { Assert-Equal $r.code 'msg.fpscap.needsAdmin' 'admin' }
        $script:Admin = $true
        Remove-Item $script:RtssExe
        Assert-Equal (Invoke-FpsEnable).code 'msg.fpscap.notInstalled' 'not installed'
        Assert-Equal @(Get-ProfileNames).Count 0 'nothing written'
    }

    It 'MVP1-F10 marking a single-player game caps only that game at 60' {
        $null = Invoke-FpsEnable
        $r = Set-Marked 'Witcher' 'witcher3.exe' 'online'
        Assert-Equal $r.code 'msg.fpscap.marked' 'code'
        Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Framerate' 'Limit') '60' 'limit'
        Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Hooking' 'EnableHooking') '1' 'hooked'
        Assert-Equal (Get-Value 'Global' 'Framerate' 'Limit') '0' 'Global keeps no cap'
        Assert-Equal $r.data.appliesNextStart $false 'not running'
        [void]$script:Running.Add((New-Game 'witcher3.exe'))
        Assert-Equal (Set-Marked 'Witcher' 'witcher3.exe').data.appliesNextStart $true 'running'
        $games = @((Get-FpsState).data.games)
        Assert-Equal $games.Count 1 'remembered once'
        Assert-Equal $games[0].class 'offline' 'answer can be changed'
    }

    It 'MVP1-F11 refuses a cap for competitive, generic and unsafe names' {
        $null = Invoke-FpsEnable
        foreach ($case in @(@('cs2.exe', 'msg.fpscap.competitive'), @('CS2.EXE', 'msg.fpscap.competitive'), @('game.exe', 'msg.fpscap.denied'), @('..\Global', 'msg.fpscap.badExe'), @('notes.txt', 'msg.fpscap.badExe'))) {
            Assert-Equal (Set-FpsGame -Exe $case[0] -Class 'offline').code $case[1] $case[0]
        }
        Assert-Equal (Get-Value 'cs2.exe.cfg' 'Hooking' 'EnableHooking') '0' 'still excluded'
    }

    It 'MVP1-F12 an anti-cheat marker or an unreadable game folder means never' {
        $null = Invoke-FpsEnable
        $common = Add-SteamGame 'Shooter' @('Binaries\Win64\shooter.exe', 'EasyAntiCheat\setup.exe')
        $exe = Join-Path $common 'Binaries\Win64\shooter.exe'
        Assert-Equal (Set-FpsGame -Exe 'shooter.exe' -Path $exe -Class 'offline').code 'msg.fpscap.antiCheat' 'marker'
        Assert-Equal (Set-FpsGame -Exe 'gone.exe' -Path (Join-Path $common 'gone.exe') -Class 'offline').code 'msg.fpscap.unreadable' 'missing exe'
        Assert-Equal (Set-FpsGame -Exe 'nopath.exe' -Class 'online').code 'msg.fpscap.unreadable' 'no path'
        Assert-Equal (Test-Path (Get-ProfilePath 'shooter.exe.cfg')) $false 'no profile'
    }

    It 'MVP1-F13 anti-cheat and unsure games get detection off and lose an earlier cap' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        foreach ($class in 'anticheat', 'unsure') {
            Assert-Equal (Set-FpsGame -Exe 'witcher3.exe' -Class $class).ok $true $class
            Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Hooking' 'EnableHooking') '0' 'excluded'
            Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Framerate' 'Limit') '0' 'no cap left'
        }
    }

    It 'MVP1-F14 refuses to mark while the feature is off' {
        Assert-Equal (Set-Marked 'Witcher' 'witcher3.exe').code 'msg.fpscap.notEnabled' 'code'
        Assert-Equal @(Get-ProfileNames).Count 0 'nothing written'
    }

    It 'MVP1-F15 revert restores previous bytes and deletes only profiles it created' {
        $global = "[Hooking]`r`nEnableHooking`t= 1`r`n"; $mine = "[Framerate]`r`nLimit`t= 120"
        Set-Text (Get-ProfilePath 'Global') $global
        Set-Text (Get-ProfilePath 'witcher3.exe.cfg') $mine
        Set-Text (Get-ProfilePath 'other.exe.cfg') $mine
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        $null = Set-Marked 'Witcher' 'witcher3.exe' 'unsure'
        Assert-Equal (Invoke-FpsRevert).code 'msg.fpscap.reverted' 'code'
        Assert-Equal ((Get-ProfileNames) -join ',') 'Global,other.exe.cfg,witcher3.exe.cfg' 'files'
        Assert-Equal (Get-Text (Get-ProfilePath 'Global')) $global 'Global'
        Assert-Equal (Get-Text (Get-ProfilePath 'witcher3.exe.cfg')) $mine 'game'
        Assert-Equal (Get-FpsState).data.enabled $false 'off'
        Assert-Equal (Invoke-FpsRevert).code 'msg.fpscap.revert.nothing' 'nothing left'
    }

    It 'MVP1-F16 a profile edited afterwards is not overwritten without consent' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        Set-Text (Get-ProfilePath 'witcher3.exe.cfg') "[Framerate]`r`nLimit`t= 90`r`n"
        $r = Invoke-FpsRevert
        Assert-Equal $r.code 'msg.fpscap.changedSinceApply' 'revert warns'
        Assert-Equal $r.args.files 'witcher3.exe.cfg' 'which'
        Assert-Equal (Get-Value 'Global' 'Hooking' 'EnableHooking') '0' 'nothing reverted'
        Assert-Equal (Set-Marked 'Witcher' 'witcher3.exe').code 'msg.fpscap.changedSinceApply' 'mark warns'
        Assert-Equal (Invoke-FpsRevert -Overwrite).code 'msg.fpscap.reverted' 'consent'
        Assert-Equal @(Get-ProfileNames).Count 0 'reverted'
    }

    It 'MVP1-F17 lists Steam games with their exe candidates, without helper programs' {
        $null = Add-SteamGame 'Witcher' @('bin\witcher3.exe', 'CrashReporter.exe', 'unins000.exe') 1
        $null = Add-SteamGame 'Shooter' @('shooter.exe', 'BattlEye\BEService.exe') 2
        $r = Get-FpsGames
        Assert-Equal $r.ok $true 'ok'
        $games = @($r.data.games | Sort-Object { $_.name })
        Assert-Equal $games.Count 2 'games'
        Assert-Equal $games[0].name 'Shooter Name' 'name'
        Assert-Equal $games[0].antiCheat $true 'marker'
        Assert-Equal ((@($games[1].exes) | ForEach-Object { $_.exe }) -join ',') 'witcher3.exe' 'candidates'
        Assert-Equal $games[1].antiCheat $false 'no marker'
    }

    It 'MVP1-F18 uses nothing from a data folder others can change' {
        $null = Invoke-FpsEnable
        $script:GpuTrusted = { param($path) $false }
        $script:Calls.Clear()
        Assert-Equal (Invoke-FpsRevert).code 'msg.fpscap.untrustedData' 'code'
        Assert-Equal $script:Calls.Count 0 'nothing written'
    }

    It 'MVP1-W01 starts RivaTuner, keeps it running and closes it when the watch ends' {
        $null = Invoke-FpsEnable
        $r = Invoke-Watch @( { $script:Running.Clear() }, { })
        Assert-Equal $r.code 'msg.fpscap.watched' 'code'
        Assert-Equal (Get-Count 'start') 2 'started again after it was closed'
        Assert-Equal (Get-Count 'stop 700') 1 'ours closed at the end'
        Assert-Equal (Get-EventNames) 'started,started,stopped' 'events'
    }

    It 'MVP1-W02 closes RivaTuner for a competitive game and starts it when none is left' {
        $null = Invoke-FpsEnable
        $null = Invoke-Watch @(
            { Start-Playing 'CS2.exe' }, { Start-Playing 'r5apex.exe' }, { $script:Running.RemoveAt(0) },
            { Stop-Playing; $script:Before = Get-Count 'start' }, { })
        Assert-Equal $script:Before 1 'never started while one runs'
        Assert-Equal (Get-EventNames) 'started,competitive,stopped,rtssReturned,stopped' 'events'
    }

    It 'MVP1-W03 closes any installed copy for a competitive game, never another one' {
        $null = Invoke-FpsEnable
        [void]$script:Running.Add((New-Rtss))
        [void]$script:Running.Add((New-Rtss 'D:\other\RTSS.exe' 501))
        Start-Playing 'cs2.exe'
        $null = Invoke-Watch
        Assert-Equal ($script:Calls -like 'stop*' -join ',') 'stop 500' 'only the installed copy'
        Assert-Equal (Get-Count 'start') 0 'not started'
    }

    It 'MVP1-W04 a game marked anti-cheat counts as competitive, an unsure one does not' {
        $null = Invoke-FpsEnable
        $null = Set-FpsGame -Exe 'guarded.exe' -Class 'anticheat'
        $null = Set-FpsGame -Exe 'maybe.exe' -Class 'unsure'
        $null = Invoke-Watch @( { Start-Playing 'maybe.exe' }, { $script:Before = Get-Count 'stop*'; Start-Playing 'guarded.exe' })
        Assert-Equal $script:Before 0 'unsure leaves it running'
        Assert-Equal (Get-EventNames) 'started,competitive,stopped' 'anti-cheat closes it'
    }

    It 'MVP1-W05 a RivaTuner the user started is not closed when the watch ends' {
        $null = Invoke-FpsEnable
        [void]$script:Running.Add((New-Rtss))
        $null = Invoke-Watch @( { })
        Assert-Equal $script:Calls.Count ($script:Cfg.competitive.Count + 1) 'only the enable writes'
    }

    It 'MVP1-W06 ends and closes its RivaTuner when the app is gone' {
        $null = Invoke-FpsEnable
        Start-Playing 'app.exe'
        $null = Invoke-Watch @( { Stop-Playing }, { $script:Late = $true }) -ParentPid 900
        Assert-Equal (Get-EventNames) 'started,stopped' 'events'
        Assert-Equal $script:Tick 1 'no tick after the parent is gone'
    }

    It 'MVP1-W07 does not start RivaTuner when a protection differs, and says so once' {
        $null = Invoke-FpsEnable
        Set-Text (Get-ProfilePath 'cs2.exe.cfg') "[Hooking]`r`nEnableHooking`t= 1`r`n"
        $null = Invoke-Watch @( { }, { })
        Assert-Equal (Get-Count 'start') 0 'not started'
        Assert-Equal (Get-EventNames) 'differs' 'once'
        Assert-Equal $script:Events[0].files 'cs2.exe.cfg' 'which'
    }

    It 'MVP1-W08 reports a marked game whose cap is gone' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        Set-Text (Get-ProfilePath 'witcher3.exe.cfg') "[Framerate]`r`nLimit`t= 0`r`n"
        $null = Invoke-Watch @( { Start-Playing 'witcher3.exe' }, { })
        Assert-Equal (Get-EventNames) 'started,differs,stopped' 'events'
    }

    It 'MVP1-W09 reports an unknown Steam program once and no helper or marked game' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        $common = Join-Path $script:Steam 'steamapps\common\New'
        $null = Invoke-Watch @(
            { Start-Playing 'new.exe' "$common\new.exe"; Start-Playing 'CrashReporter.exe' "$common\CrashReporter.exe"
                Start-Playing 'witcher3.exe' "$($script:Steam)\steamapps\common\Witcher\witcher3.exe"; Start-Playing 'notepad.exe' 'C:\Windows\notepad.exe' },
            { })
        $unknown = @($script:Events | Where-Object { $_.event -eq 'unknown' })
        Assert-Equal $unknown.Count 1 'once'
        Assert-Equal $unknown[0].exe 'new.exe' 'which'
    }

    It 'MVP1-W92 does not ask about programs of Steam tools and runtimes, by app id or by name' {
        $null = Invoke-FpsEnable
        $vr = Add-SteamGame 'OpenVR' @('vrserver.exe') 250820
        $proton = Add-SteamGame 'Proton 9.0' @('wine.exe') 3
        Set-Content (Join-Path $script:Steam 'steamapps\appmanifest_3.acf') "`"AppState`"`n{`n`t`"appid`"`t`t`"3`"`n`t`"name`"`t`t`"Proton 9.0`"`n`t`"installdir`"`t`t`"Proton 9.0`"`n}" -Encoding ASCII
        $script:Tools = "$vr\vrserver.exe", "$proton\wine.exe"
        $null = Invoke-Watch @({ foreach ($tool in $script:Tools) { Start-Playing (Split-Path -Leaf $tool) $tool } }, { })
        Assert-Equal @($script:Events | Where-Object { $_.event -eq 'unknown' }).Count 0 'not asked'
    }

    It 'MVP1-W93 closes for a game marked anti-cheat even when the check of the marked games fails' {
        $null = Invoke-FpsEnable
        $null = Set-FpsGame -Exe 'guarded.exe' -Class 'anticheat'
        function Update-FpsCaps { throw 'boom' }
        [void]$script:Running.Add((New-Rtss))
        Start-Playing 'guarded.exe'
        $null = Invoke-Watch
        Assert-Equal (Get-Count 'stop 500') 1 'closed'
    }

    It 'MVP1-W94 does not start RivaTuner for a game that opened while the watch waited for the lock' {
        $null = Invoke-FpsEnable
        $script:Locks = 0
        $script:FpsExclusive = { param($body) if (++$script:Locks -eq 2) { Start-Playing 'cs2.exe' }; & $body }
        $null = Invoke-Watch
        Assert-Equal (Get-Count 'start') 0 'not started'
    }

    It 'MVP1-W95 closes for a competitive game before the marked games are checked' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        function Get-FpsCapDenial { [void]$script:Calls.Add('check') }
        [void]$script:Running.Add((New-Rtss))
        Start-Playing 'cs2.exe'
        $null = Invoke-Watch
        Assert-Equal (Get-Count 'stop 500') 1 'closed'
        Assert-Equal (Get-Count 'check') 0 'no scan first'
    }

    It 'MVP1-W96 skips a Steam manifest it cannot read' {
        $null = Invoke-FpsEnable
        $null = Add-SteamGame 'Busy' @('busy.exe') 7
        $null = Add-SteamGame 'Free' @('free.exe') 8
        $lock = [IO.File]::Open((Join-Path $script:Steam 'steamapps\appmanifest_7.acf'), 'Open', 'Read', 'None')
        try { $watch = Invoke-Watch; $scan = Get-FpsGames } finally { $lock.Dispose() }
        Assert-Equal $watch.ok $true 'watch'
        Assert-Equal ((@($scan.data.games) | ForEach-Object { $_.name }) -join ',') 'Free Name' 'scan'
    }

    It 'MVP1-W97 keeps the ownership record while the process cannot be read' {
        $null = Invoke-FpsEnable
        Start-FpsRtss $script:Cfg
        $record = Join-Path $script:FpsDataDir 'rtss.json'
        $script:Running[0].StartTime = $null
        Repair-FpsOwner $script:Cfg
        Assert-Equal (Test-Path $record) $true 'no start time'
        $script:Running[0].Path = $null
        Repair-FpsOwner $script:Cfg
        Assert-Equal (Test-Path $record) $true 'no path'
        $script:FpsProcesses = { throw 'busy' }
        Repair-FpsOwner $script:Cfg
        Assert-Equal (Test-Path $record) $true 'no process list'
        $script:FpsProcesses = { $script:Running.ToArray() }
        $script:Running.Clear()
        Repair-FpsOwner $script:Cfg
        Assert-Equal (Test-Path $record) $false 'gone'
    }

    It 'MVP1-W98 keeps the class of a game it cannot read for a moment and keeps RivaTuner out meanwhile' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        $script:Unreadable = $false
        function Get-FpsCapDenial { if ($script:Unreadable) { 'unreadable' } }
        $null = Invoke-Watch @( { $script:Unreadable = $true; Start-Playing 'witcher3.exe' }, { $script:Unreadable = $false })
        Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Hooking' 'EnableHooking') '1' 'cap kept'
        Assert-Equal (Get-FpsSaved).games[0].class 'offline' 'class kept'
        Assert-Equal (Get-EventNames) 'started,competitive,stopped,rtssReturned,stopped' 'events'
    }

    It 'MVP1-W10 reports a failed start once and does not retry' {
        $null = Invoke-FpsEnable
        $script:FpsStart = { param($exe) [void]$script:Calls.Add('start'); throw 'blocked' }
        $r = Invoke-Watch @( { }, { })
        Assert-Equal $r.ok $true 'the watch goes on'
        Assert-Equal (Get-Count 'start') 1 'one try'
        Assert-Equal (Get-EventNames) 'startFailed' 'events'
    }

    It 'MVP1-W11 fpscap-stop closes only the RivaTuner KafkaBoost started' {
        $null = Invoke-FpsEnable
        [void]$script:Running.Add((New-Rtss))
        Assert-Equal (Stop-FpsRtss).code 'msg.fpscap.rtssNotOurs' 'not ours'
        $script:Running.Clear()
        Start-FpsRtss $script:Cfg
        Assert-Equal (Stop-FpsRtss).code 'msg.fpscap.rtssStopped' 'ours'
        Assert-Equal (Get-Count 'stop*') 1 'one close'
        Start-FpsRtss $script:Cfg
        $script:Running[0].StartTime = [datetime]'2026-02-02'
        Assert-Equal (Stop-FpsRtss).code 'msg.fpscap.rtssNotOurs' 'a reused process id is not ours'
    }

    It 'MVP1-W12 the watch writes and starts only while holding the shared lock' {
        $null = Invoke-FpsEnable
        $script:FpsStart = { param($exe) $script:StartedLocked = $script:Locked; New-Rtss $exe 700 }
        $script:FpsWriter = { param($path, $bytes) $script:WroteLocked = $script:Locked; [IO.File]::WriteAllBytes($path, $bytes) }
        $null = Set-FpsGame -Exe 'maybe.exe' -Class 'unsure'
        $null = Invoke-Watch
        Assert-Equal $script:WroteLocked $true 'write'
        Assert-Equal $script:StartedLocked $true 'start'
        Assert-Equal (& $script:DefaultExclusive { 'ran' }) 'ran' 'the real lock runs the body'
    }

    It 'MVP1-W13 needs the feature on, and ends when it is undone' {
        Assert-Equal (Invoke-Watch).code 'msg.fpscap.notEnabled' 'off'
        Assert-Equal $script:Calls.Count 0 'nothing'
        $null = Invoke-FpsEnable
        $null = Invoke-Watch @( { $null = Invoke-FpsRevert -CloseRtss }, { $script:Late = $true })
        Assert-Equal $script:Tick 1 'ended'
        Assert-Equal (Get-Count 'start') 1 'not started again'
    }

    It 'MVP1-F19 a profile that cannot be deleted fails the revert and keeps the undo record' {
        $null = Invoke-FpsEnable
        $lock = [IO.File]::Open((Get-ProfilePath 'Global'), 'Open', 'Read', 'None')
        try { $r = Invoke-FpsRevert -Overwrite } finally { $lock.Dispose() }
        Assert-Equal $r.ok $false 'failed'
        Assert-Equal (Test-Path (Join-Path $script:FpsDataDir 'state.json')) $true 'record kept'
        Assert-Equal (Invoke-FpsRevert -Overwrite).code 'msg.fpscap.reverted' 'works once released'
        Assert-Equal @(Get-ProfileNames).Count 0 'all deleted'
    }

    It 'MVP1-F20 refuses an unknown class and previews only what marking would write' {
        $null = Invoke-FpsEnable
        Assert-Equal (Set-FpsGame -Exe 'a.exe').code 'msg.fpscap.badClass' 'no class'
        Assert-Equal (Set-FpsGame -Exe 'a.exe' -Class 'maybe').code 'msg.fpscap.badClass' 'bad class'
        Assert-Equal (Get-FpsPreview -Exe 'a.exe' -Class 'maybe').code 'msg.fpscap.badClass' 'preview class'
        Assert-Equal (Get-FpsPreview -Exe 'cs2.exe').code 'msg.fpscap.competitive' 'preview competitive'
        Assert-Equal (Get-FpsPreview -Exe 'game.exe').code 'msg.fpscap.denied' 'preview generic'
        Assert-Equal (Get-FpsPreview -Exe 'cs2.exe' -Class 'unsure').ok $true 'an exclusion can be previewed'
    }

    It 'MVP1-W14 a RivaTuner that ends by itself while being closed does not end the watch' {
        $null = Invoke-FpsEnable
        $script:FpsStop = { param($process) $script:Running.Remove($process); throw 'no such process' }
        $r = Invoke-Watch @( { Start-Playing 'cs2.exe' }, { Stop-Playing }, { })
        Assert-Equal $r.ok $true 'alive'
        Assert-Equal (Get-EventNames) 'started,competitive,stopped,rtssReturned,stopped' 'events'
    }

    It 'MVP1-W15 a RivaTuner that cannot be closed is reported once and the watch goes on' {
        $null = Invoke-FpsEnable
        [void]$script:Running.Add((New-Rtss))
        $script:FpsStop = { param($process) throw 'access denied' }
        $r = Invoke-Watch @( { Start-Playing 'cs2.exe' }, { }, { $script:Late = $true })
        Assert-Equal $r.ok $true 'alive'
        Assert-Equal $script:Tick 3 'kept checking'
        Assert-Equal (Get-EventNames) 'competitive,closeFailed' 'once'
    }

    It 'MVP1-F21 finds anti-cheat up to the game root of a non-Steam game, not in a neighbour' {
        $null = Invoke-FpsEnable
        $games = Join-Path (Split-Path -Parent $script:Steam) 'Games'
        foreach ($file in 'X\Binaries\Win64\x.exe', 'X\EasyAntiCheat\eac.dll', 'Z\Project\Binaries\Win64\z.exe', 'Z\BattlEye\be.dll', 'Y\y.exe', 'Other\EasyAntiCheat\eac.dll') {
            $path = Join-Path $games $file
            New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
            Set-Content $path 'fake' -Encoding ASCII
        }
        Assert-Equal (Set-FpsGame -Exe 'x.exe' -Path (Join-Path $games 'X\Binaries\Win64\x.exe') -Class 'offline').code 'msg.fpscap.antiCheat' 'beside Binaries'
        Assert-Equal (Set-FpsGame -Exe 'z.exe' -Path (Join-Path $games 'Z\Project\Binaries\Win64\z.exe') -Class 'offline').code 'msg.fpscap.antiCheat' 'above the project'
        Assert-Equal (Set-FpsGame -Exe 'y.exe' -Path (Join-Path $games 'Y\y.exe') -Class 'offline').code 'msg.fpscap.marked' 'a neighbour game'
    }

    It 'MVP1-F22 marking again with anti-cheat present leaves no hooking profile' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        $null = Add-SteamGame 'Witcher' @('EasyAntiCheat\eac.dll')
        Assert-Equal (Set-Marked 'Witcher' 'witcher3.exe').code 'msg.fpscap.antiCheat' 'refused'
        Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Hooking' 'EnableHooking') '0' 'not hooked'
        Assert-Equal @((Get-FpsState).data.games)[0].class 'anticheat' 'remembered'
    }

    It 'MVP1-F24 does not list Steam tools and runtimes, by app id or by name' {
        $null = Add-SteamGame 'Witcher' @('witcher3.exe') 1
        $null = Add-SteamGame 'Renamed Redist' @('vc_x64.exe') 228980
        $null = Add-SteamGame 'SteamVR' @('vrserver.exe') 2
        $null = Add-SteamGame 'Proton 9.0' @('proton.exe') 3
        Set-Content (Join-Path $script:Steam 'steamapps\appmanifest_2.acf') "`"AppState`"`n{`n`t`"appid`"`t`t`"2`"`n`t`"name`"`t`t`"SteamVR`"`n`t`"installdir`"`t`t`"SteamVR`"`n}" -Encoding ASCII
        Set-Content (Join-Path $script:Steam 'steamapps\appmanifest_3.acf') "`"AppState`"`n{`n`t`"appid`"`t`t`"3`"`n`t`"name`"`t`t`"Proton 9.0`"`n`t`"installdir`"`t`t`"Proton 9.0`"`n}" -Encoding ASCII
        Assert-Equal ((@((Get-FpsGames).data.games) | ForEach-Object { $_.name }) -join ',') 'Witcher Name' 'games only'
    }

    It 'MVP1-W91 says again after a competitive game that a protecting profile differs' {
        $null = Invoke-FpsEnable
        Set-Text (Join-Path $script:ProfileDir 'cs2.exe.cfg') "[Hooking]`r`nEnableHooking`t`t= 1`r`n"
        $null = Invoke-Watch @({ Start-Playing 'cs2.exe' 'C:\g\cs2.exe' }, { Stop-Playing })
        Assert-Equal @($script:Events | Where-Object { $_.event -eq 'differs' }).Count 2 'sent again'
    }

    It 'MVP1-W90 says when the differing profiles are back to normal' {
        $null = Invoke-FpsEnable
        $profile = Join-Path $script:ProfileDir 'cs2.exe.cfg'
        $script:Ours = [IO.File]::ReadAllBytes($profile)
        Set-Text $profile "[Hooking]`r`nEnableHooking`t`t= 1`r`n"
        $null = Invoke-Watch @({ [IO.File]::WriteAllBytes((Join-Path $script:ProfileDir 'cs2.exe.cfg'), $script:Ours) })
        $differs = @($script:Events | Where-Object { $_.event -eq 'differs' })
        Assert-Equal (($differs | ForEach-Object { $_.files }) -join '|') 'cs2.exe.cfg|' 'raised then cleared'
    }

    It 'MVP1-F25 keeps games whose name only starts with Proton' {
        $id = 10
        foreach ($name in 'Proton Pulse', 'Proton 9.0', 'Proton Hotfix', 'Proton Experimental') {
            $null = Add-SteamGame $name @('a.exe') $id
            Set-Content (Join-Path $script:Steam "steamapps\appmanifest_$id.acf") "`"AppState`"`n{`n`t`"appid`"`t`t`"$id`"`n`t`"name`"`t`t`"$name`"`n`t`"installdir`"`t`t`"$name`"`n}" -Encoding ASCII
            $id++
        }
        Assert-Equal ((@((Get-FpsGames).data.games) | ForEach-Object { $_.name }) -join ',') 'Proton Pulse' 'games'
    }

    It 'MVP1-F23 finds the exe of an Unreal style Steam game' {
        $null = Add-SteamGame 'Deep' @('Project\Binaries\Win64\deep-Win64-Shipping.exe')
        Assert-Equal @(@((Get-FpsGames).data.games)[0].exes)[0].exe 'deep-Win64-Shipping.exe' 'found'
    }

    It 'MVP1-W16 checks marked games for anti-cheat when the watch starts' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        $null = Add-SteamGame 'Witcher' @('EasyAntiCheat\eac.dll')
        $script:FpsStart = { param($exe) $script:HookAtStart = Get-Value 'witcher3.exe.cfg' 'Hooking' 'EnableHooking'; $p = New-Rtss $exe 700; [void]$script:Running.Add($p); $p }
        $null = Invoke-Watch
        Assert-Equal $script:HookAtStart '0' 'excluded before RivaTuner starts'
        Assert-Equal (Get-EventNames) 'antiCheat,started,stopped' 'events'
        Assert-Equal $script:Events[0].exe 'witcher3.exe' 'which'
    }

    It 'MVP1-W17 checks a marked game again when it starts' {
        $null = Invoke-FpsEnable
        $null = Set-Marked 'Witcher' 'witcher3.exe'
        $null = Invoke-Watch @( { $null = Add-SteamGame 'Witcher' @('EasyAntiCheat\eac.dll'); Start-Playing 'witcher3.exe' }, { })
        Assert-Equal (Get-Value 'witcher3.exe.cfg' 'Hooking' 'EnableHooking') '0' 'excluded'
        Assert-Equal (Get-EventNames) 'started,antiCheat,stopped,competitive' 'events'
    }

    It 'MVP1-W18 stops a RivaTuner whose ownership cannot be recorded' {
        $null = Invoke-FpsEnable
        $script:GpuDataWriter = { param($path, $bytes) if ($path -like '*rtss.json*') { throw 'disk full' }; [IO.File]::WriteAllBytes($path, $bytes) }
        $null = Invoke-Watch
        Assert-Equal (Get-Count 'stop 700') 1 'stopped'
        Assert-Equal $script:Running.Count 0 'none left'
        Assert-Equal (Get-EventNames) 'startFailed' 'events'
    }

    It 'MVP1-W19 goes on after a check that fails once' {
        $null = Invoke-FpsEnable
        $script:Fails = 0
        $script:FpsProcesses = { if ($script:Fails -gt 0) { $script:Fails--; throw 'busy' }; $script:Running.ToArray() }
        $r = Invoke-Watch @( { $script:Fails = 1 }, { $script:Late = $true })
        Assert-Equal $r.ok $true 'alive'
        Assert-Equal $script:Tick 2 'kept checking'
        Assert-Equal (Get-EventNames) 'started,error,stopped' 'events'
    }

    It 'MVP1-W20 gives up after checks keep failing and closes its RivaTuner' {
        $null = Invoke-FpsEnable
        $script:Lock = $null
        try { $r = Invoke-Watch @( { $script:Lock = [IO.File]::Open((Join-Path $script:FpsDataDir 'state.json'), 'Open', 'Read', 'None') }, { }, { }, { }, { }, { }, { }) }
        finally { $script:Lock.Dispose() }
        Assert-Equal $r.ok $false 'ended'
        Assert-Equal (Get-Count 'stop 700') 1 'closed'
        Assert-Equal (Get-EventNames) 'started,error,stopped' 'events'
    }

    It 'MVP1-W21 ending during a competitive game closes a RivaTuner the user started' {
        $null = Invoke-FpsEnable
        [void]$script:Running.Add((New-Rtss))
        $r = Invoke-Watch @( { Set-Text (Join-Path $script:FpsDataDir 'state.json') '{'; Start-Playing 'cs2.exe' }, { })
        Assert-Equal $r.code 'msg.fpscap.badState' 'ended'
        Assert-Equal (Get-Count 'stop 500') 1 'closed'
    }

    It 'MVP1-W22 recovers from what a killed watch left behind' {
        $null = Invoke-FpsEnable
        Set-Text (Join-Path $script:FpsDataDir 'rtss.json') '{'
        [void]$script:Running.Add((New-Rtss))
        $r = Invoke-Watch
        Assert-Equal $r.ok $true 'unreadable record dropped'
        Assert-Equal (Get-Count 'stop*') 0 'not ours'
        $script:Running.Clear(); Remove-Item $script:Stop
        Start-FpsRtss $script:Cfg
        $null = Invoke-Watch
        Assert-Equal (Get-Count 'stop 700') 1 'left running by the killed watch, now closed'
    }

    It 'MVP1-W23 closes the helper programs of the installed RivaTuner with it' {
        $null = Invoke-FpsEnable
        $helper = { param($name, $dir, $id) [pscustomobject]@{ Id = $id; Name = $name; Path = (Join-Path $dir $name); StartTime = $null } }
        [void]$script:Running.Add((New-Rtss))
        [void]$script:Running.Add((& $helper 'RTSSHooksLoader64.exe' $script:FpsRtssDir 501))
        [void]$script:Running.Add((& $helper 'EncoderServer.exe' $script:FpsRtssDir 502))
        [void]$script:Running.Add((& $helper 'EncoderServer.exe' 'D:\other' 503))
        Start-Playing 'cs2.exe'
        $null = Invoke-Watch
        Assert-Equal (($script:Calls -like 'stop*' | Sort-Object) -join ',') 'stop 500,stop 501,stop 502' 'installed folder only'
    }
}

