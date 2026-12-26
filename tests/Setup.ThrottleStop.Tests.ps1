# Pester tests for scripts\lib\SetupTs.ps1 and scripts\lib\SetupRun.ps1 (Pester 3.4 and 5).
Describe 'ThrottleStop part of the setup file' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Setup.ps1')
        foreach ($f in 'SetupFile', 'Legion', 'SetupTs', 'SetupExtras', 'SetupRun') { . (Join-Path $root "scripts\lib\$f.ps1") }

        function Enter-Sandbox {
            $script:dir = New-Sandbox
            $script:TsTask = { $false }
            $script:TsTaskRemove = { $script:events += 'task removed' }
            $script:SetupGpu.State = { [pscustomobject]@{ ok = $true; data = [pscustomobject]@{ applied = $null } } }
            $script:SetupTweaks.List = { @() }
            $script:TsDir = $script:dir
            $script:LegionFile = Join-Path $script:dir 'no-godmode.json'
            $script:SetupDataDir = Join-Path $script:dir 'data'
            $script:SetupLock = { $true }
            $script:SetupModelReader = { '83DE' }
            $script:events = @(); $script:running = $false; $script:hv = $false
            $script:TsProcess = { param($exe) if ($script:running) { 'proc' } }
            $script:TsStop = { param($p) $script:events += 'stop' }
            $script:TsStart = { param($exe) $script:events += 'start' }
            $script:TsHypervisor = { $script:hv }
            $script:TsDisableVbs = { $script:events += 'vbs off' }
            Set-Content (Join-Path $script:dir 'ThrottleStop.exe') 'x'
            Set-Content (Join-Path $script:dir 'ThrottleStop.ini') (@('[ThrottleStop]', 'Other=keep') + @(Get-Content $script:TsTemplate | Where-Object { $_ -match '^\w+=' }))
            $script:file = Join-Path $script:dir 'setup.json'
        }
        function Set-Key($key, $value) {
            $p = Join-Path $script:dir 'ThrottleStop.ini'
            Set-Content $p (@(Get-Content $p | Where-Object { $_ -notlike "$key=*" }) + "$key=$value")
        }
        function Get-Key($key) { (Read-KeyValues (Join-Path $script:dir 'ThrottleStop.ini'))[$key] }
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'decodes the offsets, ratios, power and current the way the template means them' {
        Enter-Sandbox
        Assert-Equal (Format-TsValue 'FIVRVoltage00' '0xF3400000') '-99.6 mV' 'core'
        Assert-Equal (Format-TsValue 'PowerLimitEAX0' '0x00DF8208') '65 W' 'PL1'
        Assert-Equal (Format-TsValue 'IccMaxNew00' '0x00000410') '260 A' 'IccMax'
        Assert-Equal (Format-TsValue 'OneAD_EAX0' '0x34343636') '54 54 52 52 x' 'ratios'
    }

    It 'the repository template is inside the bounds' {
        Enter-Sandbox
        $t = Get-TsTested
        foreach ($k in $t.Keys) { Assert-Equal (Test-TsValue $k $t[$k] $t) $true $k }
    }

    It 'exports only the managed keys' {
        Enter-Sandbox
        Assert-Equal (Export-Setup $script:file).ok $true 'ok'
        $v = (Get-Content $script:file -Raw | ConvertFrom-Json).items.throttlestop.values
        Assert-Equal $v.FIVRVoltage00 '0xF3400000' 'core'
        if ($v.Other) { throw 'unmanaged keys must not be exported' }
    }

    It 'applies the file, restarts ThrottleStop and undoes byte for byte' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Set-Key 'PowerLimitEAX0' '0x00DF8258'
        $hash = (Get-FileHash (Join-Path $script:dir 'ThrottleStop.ini')).Hash
        $script:running = $true
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.applied' 'code'
        Assert-Equal (Get-Key 'PowerLimitEAX0') '0x00DF8208' 'written'
        Assert-Equal (Get-Key 'Other') 'keep' 'unmanaged key kept'
        Assert-Equal ($script:events -join ',') 'stop,start' 'restarted'
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.reverted' 'undo'
        Assert-Equal (Get-FileHash (Join-Path $script:dir 'ThrottleStop.ini')).Hash $hash 'bytes'
    }

    It 'asks before untested values and before turning VBS off, writing nothing meanwhile' {
        Enter-Sandbox
        Set-Key 'PowerLimitEAX0' '0x00DF8258'
        $null = Export-Setup $script:file
        Set-Key 'PowerLimitEAX0' '0x00DF8208'
        $script:hv = $true
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.untested' 'untested'
        Assert-Equal (Invoke-SetupApply $script:file -Untested).code 'msg.setup.vbsOn' 'vbs'
        Assert-Equal (Get-Key 'PowerLimitEAX0') '0x00DF8208' 'unchanged'
        Assert-Equal $script:events.Count 0 'nothing run'
        Assert-Equal (Invoke-SetupApply $script:file -Untested -DisableVbs).code 'msg.setup.appliedReboot' 'applied'
        Assert-Equal ($script:events -join ',') 'vbs off' 'vbs turned off'
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.revertedVbsOff' 'undo says VBS stays off'
    }

    It 'adds the autostart task when it is missing, and undo removes it' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $script:TsTask = { $script:events += 'task added'; $true }
        $null = Invoke-SetupApply $script:file
        $script:TsTask = { $false }
        $null = Invoke-SetupApply $script:file
        $null = Invoke-SetupRevert
        Assert-Equal ($script:events -join ',') 'task added,task removed' 'task'
    }

    It 'refuses values outside the bounds' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $good = Get-Content $script:file -Raw
        $cases = @{ FIVRVoltage00 = '0xEC000000'; FIVRVoltage20 = '0x0CC00000'; OneAD_EAX0 = '0x3C3C3C3C'; PowerLimitEAX0 = '0x00DF87D0'
                    PowerLimitEDX0 = '0x000082A8'; IccMaxNew00 = '0x00000FFF'; SaveOnExit = '3'; Evil = '1' }
        foreach ($k in $cases.Keys) {
            $d = $good | ConvertFrom-Json
            $d.items.throttlestop.values | Add-Member -NotePropertyName $k -NotePropertyValue $cases[$k] -Force
            $d | ConvertTo-Json -Depth 10 | Set-Content $script:file -Encoding ASCII
            Assert-Equal (Get-SetupPreview $script:file).data.items[0].problem 'msg.setup.outOfRange' $k
            Assert-Equal (Invoke-SetupApply $script:file -Untested).code 'msg.setup.outOfRange' $k
        }
    }

    It 'undo warns only when a managed key was changed afterwards' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $null = Invoke-SetupApply $script:file
        Set-Key 'Other' 'moved window'
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.reverted' 'unmanaged change is fine'
        $null = Invoke-SetupApply $script:file
        Set-Key 'PowerLimitEAX0' '0x00DF8258'
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.tsChanged' 'refused'
        Assert-Equal (Invoke-SetupRevert -Overwrite).code 'msg.setup.reverted' 'with consent'
    }

    It 'saves the Legion preset even when ThrottleStop cannot be saved, and says so' {
        Enter-Sandbox
        $script:LegionFile = Join-Path $script:dir 'godmode.json'
        $table = @{}; foreach ($i in 0..9) { $table["FSS$i"] = 5 }
        @{ ActivePresetId = 'a'; Presets = @{ a = @{ Name = 'n'; FanTable = $table; FanFullSpeed = $false; CPULongTermPowerLimit = @{ Value = 65; Min = 30; Max = 140; Steps = @() } } } } |
            ConvertTo-Json -Depth 10 | Set-Content $script:LegionFile -Encoding ASCII
        Set-Key 'UnlockVoltage00' '0'
        $r = Export-Setup $script:file
        Assert-Equal $r.ok $true 'saved'
        Assert-Equal ($r.data.items -join ',') 'legion' 'only legion'
        Assert-Equal $r.data.skipped[0].id 'throttlestop' 'reported'
        Assert-Equal $r.data.skipped[0].code 'msg.setup.outOfRange' 'reason'
    }

    It 'reports a failed ini write as ThrottleStop and leaves the file as it was' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $hash = (Get-FileHash (Join-Path $script:dir 'ThrottleStop.ini')).Hash
        function Merge-ThrottleStopSettings { throw 'disk' }
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.tsWriteFailed' 'code'
        Assert-Equal (Get-FileHash (Join-Path $script:dir 'ThrottleStop.ini')).Hash $hash 'unchanged'
    }

    It 'shows a part this PC cannot take, and refuses to apply it' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Remove-Item (Join-Path $script:dir 'ThrottleStop.exe')
        $r = Get-SetupPreview $script:file
        Assert-Equal $r.data.items[0].problem 'msg.setup.noThrottleStop' 'problem'
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.noThrottleStop' 'refused'
        Assert-Equal (Invoke-SetupApply $script:file -Items 'legion').code 'msg.setup.noItems' 'nothing chosen'
    }
}

Describe 'Get-TsSummary' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Setup.ps1')
        . (Join-Path $root 'scripts\lib\SetupTs.ps1')
    }
    It 'words the undervolt, turbo ratios and power limits of an INI' {
        $s = Get-TsSummary (Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\config\ThrottleStop.settings.ini'))
        Assert-Equal $s.undervolt '-100 / -100 / -90 mV' 'undervolt'
        Assert-Equal $s.boostP '54x / 52x' 'boostP'
        Assert-Equal $s.boostE '36x' 'boostE'
        Assert-Equal $s.power '65 W / 85 W' 'power'
        Assert-Equal ($null -eq (Get-TsSummary @('Nothing=1'))) $true 'no known keys'
    }
}
