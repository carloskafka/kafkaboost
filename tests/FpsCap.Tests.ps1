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
            Set-Content (Join-Path $script:Steam "steamapps\appmanifest_$AppId.acf") "`"AppState`"`n{`n`t`"name`"`t`t`"$Dir Name`"`n`t`"installdir`"`t`t`"$Dir`"`n}" -Encoding ASCII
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
            $script:FpsExclusive = { param($body) $script:Locked = $true; try { & $body } finally { $script:Locked = $false } }
        }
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
}
