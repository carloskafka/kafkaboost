# Pester tests for scripts\lib\SetupFile.ps1 and scripts\lib\Legion.ps1 (Pester 3.4 and 5).
Describe 'Legion preset in the setup file' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Setup.ps1')
        . (Join-Path $root 'scripts\lib\SetupFile.ps1')
        . (Join-Path $root 'scripts\lib\Legion.ps1')
        . (Join-Path $root 'scripts\lib\SetupTs.ps1')
        . (Join-Path $root 'scripts\lib\SetupExtras.ps1')
        . (Join-Path $root 'scripts\lib\SetupRun.ps1')

        function New-Limit($v, $min, $max, $steps = @()) { @{ Value = $v; Min = $min; Max = $max; Step = 1; Steps = $steps; DefaultValue = $v } }
        function New-Godmode([int]$pl1 = 65, $fan = @(1, 2, 3, 4, 5, 6, 7, 9, 9, 10)) {
            $table = @{ FSTM = 1; FSID = 0; FSTL = 10 }
            foreach ($i in 0..9) { $table["FSS$i"] = $fan[$i] }
            @{ ActivePresetId = 'aaaa'; Presets = @{ aaaa = @{ Name = 'Mine'; Overrides = @{}; CPULongTermPowerLimit = (New-Limit $pl1 30 140)
                CPUPeakPowerLimit = $null; GPUConfigurableTGP = (New-Limit 100 0 0 @(80, 100, 120)); FanTable = $table; FanFullSpeed = $false } } }
        }
        function Enter-Sandbox {
            $script:dir = New-Sandbox
            $script:TsTask = { $false }
            $script:TsTaskRemove = { $script:events += 'task removed' }
            $script:SetupGpu.State = { [pscustomobject]@{ ok = $true; data = [pscustomobject]@{ applied = $null } } }
            $script:SetupTweaks.List = { @() }
            $script:TsDir = Join-Path $script:dir 'nothing'
            $script:LegionFile = Join-Path $script:dir 'godmode.json'
            $script:SetupDataDir = Join-Path $script:dir 'data'
            $script:SetupLock = { $true }
            $script:SetupModelReader = { '83DE' }
            $script:running = $false; $script:events = @()
            $script:LegionProcess = { if ($script:running) { [pscustomobject]@{ Path = 'C:\x\llt.exe' } } }
            $script:LegionStop = { $script:running = $false; $script:events += 'stop' }
            $script:LegionStart = { param($exe) $script:events += "start $exe" }
            New-Godmode | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:LegionFile -Encoding ASCII
            $script:file = Join-Path $script:dir 'setup.json'
        }
        function Edit-Godmode([scriptblock]$change) {
            $j = Get-Content $script:LegionFile -Raw | ConvertFrom-Json
            & $change $j
            $j | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:LegionFile -Encoding ASCII
        }
        function Get-Json { Get-Content $script:LegionFile -Raw | ConvertFrom-Json }
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'exports the values and the fan curve, without the preset name' {
        Enter-Sandbox
        Assert-Equal (Export-Setup $script:file).ok $true 'ok'
        $text = Get-Content $script:file -Raw
        if ($text -match 'Mine') { throw 'the preset name must not be exported' }
        $item = ($text | ConvertFrom-Json).items.legion
        Assert-Equal ($item.fan -join ',') '1,2,3,4,5,6,7,9,9,10' 'fan'
        Assert-Equal $item.values.CPULongTermPowerLimit 65 'PL1'
    }

    It 'adds a separate KafkaBoost preset and keeps the others; activates only when asked' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Edit-Godmode { param($j) $j.Presets.aaaa.FanTable.FSS7 = 8; $j.Presets.aaaa.CPULongTermPowerLimit.Value = 70 }
        $r = Invoke-SetupApply $script:file
        Assert-Equal $r.code 'msg.setup.applied' 'code'
        $j = Get-Json
        Assert-Equal $j.ActivePresetId 'aaaa' 'not activated'
        Assert-Equal $j.Presets.aaaa.CPULongTermPowerLimit.Value 70 'other preset untouched'
        $p = $j.Presets.$script:LegionPresetId
        Assert-Equal $p.Name 'KafkaBoost' 'name'
        Assert-Equal $p.CPULongTermPowerLimit.Value 65 'value from file'
        Assert-Equal $p.FanTable.FSS7 9 'fan from file'
        $null = Invoke-SetupApply $script:file -Activate
        Assert-Equal (Get-Json).ActivePresetId $script:LegionPresetId 'activated'
    }

    It 'undo restores the original file byte for byte, even after two applies' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $original = (Get-FileHash $script:LegionFile).Hash
        $null = Invoke-SetupApply $script:file
        $null = Invoke-SetupApply $script:file -Activate
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.reverted' 'code'
        Assert-Equal (Get-FileHash $script:LegionFile).Hash $original 'bytes'
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.nothing' 'second undo'
    }

    It 'undo needs consent when Legion Toolkit changed the file afterwards' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $null = Invoke-SetupApply $script:file
        Edit-Godmode { param($j) $j.Presets.aaaa.CPULongTermPowerLimit.Value = 80 }
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.changed' 'refused'
        Assert-Equal (Invoke-SetupRevert -Overwrite).code 'msg.setup.reverted' 'with consent'
    }

    It 'undo still warns when the user edited between two applies' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $null = Invoke-SetupApply $script:file
        Edit-Godmode { param($j) $j.Presets.aaaa.CPULongTermPowerLimit.Value = 80 }
        $null = Invoke-SetupApply $script:file
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.changed' 'refused'
    }

    It 'returns one result, and writes nothing when the backup folder cannot be protected' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $hash = (Get-FileHash $script:LegionFile).Hash
        $script:SetupLock = { $false }
        $failed = $false
        try { $null = Invoke-SetupApply $script:file } catch { $failed = $true }
        Assert-Equal $failed $true 'refused'
        Assert-Equal (Get-FileHash $script:LegionFile).Hash $hash 'unchanged'
        $script:SetupLock = { $true }
        Assert-Equal @(Invoke-SetupApply $script:file).Count 1 'apply returns one object'
        Assert-Equal @(Invoke-SetupRevert).Count 1 'revert returns one object'
    }

    It 'closes a running Legion Toolkit only with consent and starts it again' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $hash = (Get-FileHash $script:LegionFile).Hash
        $script:running = $true
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.closeNeeded' 'no consent'
        Assert-Equal (Get-FileHash $script:LegionFile).Hash $hash 'unchanged'
        Assert-Equal (Invoke-SetupApply $script:file -CloseLegion).code 'msg.setup.applied' 'with consent'
        Assert-Equal ($script:events -join ',') 'stop,start C:\x\llt.exe' 'stopped then started'
    }

    It 'refuses values this laptop does not allow, and writes nothing' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $good = Get-Content $script:file -Raw
        $hash = (Get-FileHash $script:LegionFile).Hash
        $cases = @(
            { param($d) $d.items.legion.values.CPULongTermPowerLimit = 500 },
            { param($d) $d.items.legion.values.GPUConfigurableTGP = 110 },
            { param($d) $d.items.legion.fan = @(10, 9, 8, 7, 6, 5, 4, 3, 2, 1) },
            { param($d) $d.items.legion.fan = @(1, 2, 3) },
            { param($d) $d.items.legion.values | Add-Member -NotePropertyName 'Name' -NotePropertyValue 1 })
        foreach ($c in $cases) {
            $d = $good | ConvertFrom-Json; & $c $d
            $d | ConvertTo-Json -Depth 10 | Set-Content $script:file -Encoding ASCII
            Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.outOfRange' "$c"
        }
        Assert-Equal (Get-FileHash $script:LegionFile).Hash $hash 'unchanged'
    }

    It 'refuses another laptop, a damaged file, a newer file and an unknown Legion format' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $good = Get-Content $script:file -Raw
        $script:SetupModelReader = { '82WK' }
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.wrongModel' 'model'
        $script:SetupModelReader = { '83DE' }
        Set-Content $script:file 'not json'
        Assert-Equal (Get-SetupPreview $script:file).code 'msg.setup.badFile' 'damaged'
        Set-Content $script:file ($good -replace '"version":\s*1', '"version": 2')
        Assert-Equal (Get-SetupPreview $script:file).code 'msg.setup.newerFile' 'newer'
        Set-Content $script:file $good
        Set-Content $script:LegionFile '{"Something":1}'
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.unknownShape' 'shape'
    }

    It 'previews current against new values without writing' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Edit-Godmode { param($j) $j.Presets.aaaa.FanTable.FSS7 = 8 }
        $hash = (Get-FileHash $script:LegionFile).Hash
        $r = Get-SetupPreview $script:file
        $fan = $r.data.items[0].rows | Where-Object { $_.key -eq 'fan' }
        Assert-Equal $fan.current '1 2 3 4 5 6 7 8 9 10' 'current fan'
        Assert-Equal $fan.new '1 2 3 4 5 6 7 9 9 10' 'new fan'
        Assert-Equal (Get-FileHash $script:LegionFile).Hash $hash 'unchanged'
    }
}
