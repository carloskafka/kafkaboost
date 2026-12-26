# Pester tests for scripts\lib\Gpu.ps1. A synthetic Afterburner profile in a temp folder stands in for the real one and every
# side effect goes through a script-variable seam: no GPU, Afterburner folder, scheduled task or ProgramData is touched.

Describe 'GPU undervolt' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Setup.ps1')
        . (Join-Path $PSScriptRoot '..\scripts\lib\Sensors.ps1')
        . (Join-Path $PSScriptRoot '..\scripts\lib\Gpu.ps1')

        # 127 points every 6.25 mV from 450 mV (point 56 is 800 mV); the stock clock reaches 1950 MHz at 825 mV
        function Get-FakeMv([int]$i) { 450 + 6.25 * $i }
        function Get-FakeStock([int]$i) { [math]::Max(210, 1950 + ((Get-FakeMv $i) - 825) * 6) }
        function New-FakeOffsets([string]$Kind = 'stock') {
            $o = New-Object 'double[]' 127
            if ($Kind -eq 'target') { for ($i = 56; $i -lt 127; $i++) { $o[$i] = 1950 - (Get-FakeStock $i) } }
            if ($Kind -eq 'other') { for ($i = 0; $i -lt 127; $i++) { $o[$i] = 15 } }
            return , $o
        }
        function New-FakeBlob([double[]]$Offsets, [uint32]$Version = 0x00020000, [uint32]$Count = 127, [hashtable]$Stock = @{}, [double]$MvShift = 0) {
            $b = New-Object System.IO.MemoryStream
            $w = New-Object System.IO.BinaryWriter $b
            $w.Write($Version); $w.Write($Count); $w.Write([uint32]0)
            for ($i = 0; $i -lt $Count; $i++) {
                $mv = Get-FakeMv $i; if ($i -ge 56) { $mv += $MvShift }
                $clock = if ($Stock.ContainsKey($i)) { $Stock[$i] } else { Get-FakeStock $i }
                $w.Write([single]$mv); $w.Write([single]$clock); $w.Write([single]$Offsets[$i])
            }
            while ($b.Length -lt 3224) { $w.Write([byte]($b.Length % 251)) }
            return (([BitConverter]::ToString($b.ToArray()) -replace '-', '') + 'h')
        }
        function New-FakeCfgText([string]$Profile1Blob) {
            $other = New-FakeBlob (New-FakeOffsets 'other')
            return "[Startup]`r`nFormat=2`r`nVFCurve=$other`r`n[Profile1]`r`nCoreClkBoost=0`r`nVFCurve=$Profile1Blob`r`n[Profile2]`r`nVFCurve=$other`r`n"
        }
        function Get-FakeText([string]$Kind = 'stock') { New-FakeCfgText (New-FakeBlob (New-FakeOffsets $Kind)) }
        function Get-GpuErrorData([scriptblock]$Block) { try { & $Block | Out-Null } catch { return $_.Exception.Data }; throw 'expected an error' }
        function Get-Hex([byte[]]$Bytes) { [BitConverter]::ToString($Bytes) }
        $script:Cfg = Get-GpuConfig

        function Test-Admin { $script:Admin }                 # never the real check
        function Set-SensorsAcl([string]$Dir) { $true }       # never the real icacls
        function Add-Call([string]$Name) { [void]$script:Calls.Add($Name) }
        function New-FakeProcess([string]$Path) { [pscustomobject]@{ Id = 1234; Path = $Path } }
        function Set-ProfileText([string]$Text) { [IO.File]::WriteAllBytes($script:Profile1Path, [Text.Encoding]::ASCII.GetBytes($Text)) }
        function Get-ProfileHex { Get-Hex ([IO.File]::ReadAllBytes($script:Profile1Path)) }
        function Get-ProfileText { [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($script:Profile1Path)) }
        function Get-Backups { @(Get-ChildItem -LiteralPath $script:GpuDataDir -Filter 'original*.cfg' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) }
        # a fresh fake PC; every seam of Gpu.ps1 is replaced
        function New-GpuSandbox([string]$Slot = 'stock') {
            $root = New-Sandbox
            $script:GpuInstallDir = Join-Path $root 'MSI Afterburner'
            $script:GpuDataDir = Join-Path $root 'data'
            $profiles = Join-Path $script:GpuInstallDir 'Profiles'
            New-Item -ItemType Directory -Force $profiles | Out-Null
            $script:Exe = Join-Path $script:GpuInstallDir 'MSIAfterburner.exe'
            Set-Content $script:Exe 'fake' -Encoding ASCII     # never executed
            $script:Profile1Path = Join-Path $profiles 'VEN_10DE&DEV_2717&SUBSYS_1.cfg'
            Set-ProfileText (Get-FakeText $Slot)
            $script:Admin = $true
            $script:Calls = New-Object System.Collections.ArrayList
            $script:Running = New-Object System.Collections.ArrayList
            $script:Tasks = @{}
            $script:GpuAdapter = { 'NVIDIA GeForce RTX 4090 Laptop GPU' }
            $script:GpuProcesses = { $script:Running.ToArray() }
            $script:GpuStop = { param($p) Add-Call 'stop'; $script:Running.Clear() }
            $script:GpuStart = { param($exe) Add-Call 'start'; [void]$script:Running.Add((New-FakeProcess $exe)) }
            $script:GpuWriter = { param($path, $bytes) Add-Call 'write'; [IO.File]::WriteAllBytes($path, $bytes) }
            $script:GpuWait = { param($ms) }
            $script:GpuLock = { param($dir) $true }
            $script:GpuTask = @{
                Get      = { param($name) $script:Tasks.ContainsKey($name) }
                Register = { param($name, $exe, $arguments, $delay) Add-Call 'task-register'; $script:Tasks[$name] = @{ exe = $exe; arguments = $arguments; delay = $delay } }
                Remove   = { param($name) Add-Call 'task-remove'; $script:Tasks.Remove($name) }
            }
        }
        function Invoke-Apply([switch]$CloseAfterburner, [switch]$Overwrite) {
            Invoke-GpuApply -AllowRisky -AutoTuningOff -CloseAfterburner:$CloseAfterburner -Overwrite:$Overwrite
        }
    }

    It 'MVP1-B01 converts the profile bytes to text and back unchanged' {
        $bytes = [byte[]]((0..255) + [Text.Encoding]::ASCII.GetBytes((Get-FakeText)))
        $back = ConvertTo-GpuCfgBytes (ConvertFrom-GpuCfg $bytes)
        Assert-Equal (Get-Hex $back) (Get-Hex $bytes) 'bytes'
    }

    It 'MVP1-B02 changes only the offsets inside [Profile1]' {
        $text = Get-FakeText
        $new = (New-GpuTargetCurve (Get-GpuVfCurve $text) $Cfg).points
        $out = Set-GpuVfCurve $text $new
        $before = $text -split "`r`n"; $after = $out -split "`r`n"
        Assert-Equal $after.Count $before.Count 'line count'
        $changed = @(0..($before.Count - 1) | Where-Object { $before[$_] -cne $after[$_] })
        Assert-Equal ($changed -join ',') '5' 'only the Profile1 VFCurve line'
        Assert-Equal $after[5].Length $before[5].Length 'line length'
        $head = 'VFCurve='.Length + 24
        Assert-Equal $after[5].Substring(0, $head) $before[5].Substring(0, $head) 'header'
        $tail = 'VFCurve='.Length + 1536 * 2
        Assert-Equal $after[5].Substring($tail) $before[5].Substring($tail) 'trailing bytes and h'
        Assert-Equal ([math]::Round((Get-GpuVfCurve $out)[56].offsetMHz)) 150 'new offset'
    }

    It 'MVP1-B03 refuses another header version or point count' {
        $v = Get-GpuErrorData { Get-GpuVfCurve (New-FakeCfgText (New-FakeBlob (New-FakeOffsets) -Version 0x00010000)) }
        Assert-Equal $v['code'] 'msg.gpu.badFormat' 'version code'
        Assert-Equal $v['args'].version '0x00010000' 'version'
        $c = Get-GpuErrorData { Get-GpuVfCurve (New-FakeCfgText (New-FakeBlob (New-FakeOffsets) -Count 126)) }
        Assert-Equal $c['code'] 'msg.gpu.badFormat' 'count code'
        Assert-Equal $c['args'].count 126 'count'
    }

    It 'MVP1-B04 puts 1950 MHz on the first point at 799 mV or more and flat above' {
        $points = Get-GpuVfCurve (Get-FakeText)
        $t = New-GpuTargetCurve $points $Cfg
        Assert-Equal $t.targetIndex 56 'target index'
        Assert-Equal $t.targetMv 800 'target mV'
        Assert-Equal ([math]::Round($t.offsetAtTargetMHz)) 150 'offset at target'
        $wrong = @(56..126 | Where-Object { [math]::Abs($t.points[$_].stockMHz + $t.points[$_].offsetMHz - 1950) -gt 0.5 })
        Assert-Equal $wrong.Count 0 'flat at 1950'
        $touched = @(0..55 | Where-Object { $t.points[$_].offsetMHz -ne $points[$_].offsetMHz })
        Assert-Equal $touched.Count 0 'lower points untouched'
        Assert-Equal $points[56].offsetMHz 0 'input not mutated'
    }

    It 'MVP1-B05 accepts 0 to 150 MHz at the target point only' {
        $build = { param($stock) New-GpuTargetCurve (Get-GpuVfCurve (New-FakeCfgText (New-FakeBlob (New-FakeOffsets) -Stock @{ 56 = $stock }))) $Cfg }
        foreach ($bad in 1951, 1799) {
            $e = Get-GpuErrorData { & $build $bad }
            Assert-Equal $e['code'] 'msg.gpu.offsetOutOfRange' "code for stock $bad"
            Assert-Equal $e['args'].offset (1950 - $bad) 'offset'
            Assert-Equal $e['args'].mv 800 'mv'
        }
        Assert-Equal ([math]::Round((& $build 1800).offsetAtTargetMHz)) 150 '150 is valid'
        Assert-Equal ([math]::Round((& $build 1950).offsetAtTargetMHz)) 0 '0 is valid'
    }

    It 'MVP1-B06 refuses a lower point faster than the target' {
        $o = New-FakeOffsets; $o[49] = 500
        $e = Get-GpuErrorData { New-GpuTargetCurve (Get-GpuVfCurve (New-FakeCfgText (New-FakeBlob $o))) $Cfg }
        Assert-Equal $e['code'] 'msg.gpu.lowerPointsAbove' 'code'
        Assert-Equal $e['args'].mv 756 'mv'
    }

    It 'MVP1-B07 refuses a curve with no point between 799 and 806 mV' {
        $e = Get-GpuErrorData { New-GpuTargetCurve (Get-GpuVfCurve (New-FakeCfgText (New-FakeBlob (New-FakeOffsets) -MvShift 10))) $Cfg }
        Assert-Equal $e['code'] 'msg.gpu.noTargetPoint' 'code'
        Assert-Equal $e['args'].mv 799 'mv'
    }

    It 'MVP1-B08 classifies the slot as target, stock or other' {
        $near = New-FakeOffsets 'target'; $near[56] += 0.4; $near[10] = 15
        foreach ($case in @(@((New-FakeOffsets 'target'), 'target'), @($near, 'target'), @((New-FakeOffsets), 'stock'), @((New-FakeOffsets 'other'), 'other'))) {
            $points = Get-GpuVfCurve (New-FakeCfgText (New-FakeBlob $case[0]))
            Assert-Equal (Get-GpuSlotKind $points $Cfg) $case[1] 'kind'
            Assert-Equal (Test-GpuIsTarget $points $Cfg) ($case[1] -eq 'target') 'is target'
        }
    }

    It 'MVP1-B09 picks only the single NVIDIA profile file' {
        New-GpuSandbox
        $dir = Split-Path $script:Profile1Path
        Remove-Item -LiteralPath $script:Profile1Path
        foreach ($n in 'Profile1.cfg', 'MSIAfterburner.cfg', 'VEN_8086&DEV_1.cfg') { Set-Content -LiteralPath (Join-Path $dir $n) 'x' }
        $none = Get-GpuErrorData { Find-GpuProfileFile $dir $Cfg.profilePattern }
        Assert-Equal $none['code'] 'msg.gpu.noProfile' 'none'
        Set-ProfileText (Get-FakeText)
        Assert-Equal (Find-GpuProfileFile $dir $Cfg.profilePattern) $script:Profile1Path 'the NVIDIA one'
        Set-Content -LiteralPath (Join-Path $dir 'VEN_10DE&DEV_9999.cfg') 'x'
        $two = Get-GpuErrorData { Find-GpuProfileFile $dir $Cfg.profilePattern }
        Assert-Equal $two['code'] 'msg.gpu.severalProfiles' 'several'
        Assert-Equal $two['args'].count 2 'count'
        $script:GpuInstallDir = $null                         # the default is resolved on use, not when the file is loaded
        Assert-Equal (Get-GpuExe $Cfg) (Join-Path ([string]${env:ProgramFiles(x86)}) 'MSI Afterburner\MSIAfterburner.exe') 'default folder'
    }

    It 'MVP1-B10 asks before overwriting a curve of the user' {
        New-GpuSandbox 'other'
        $hex = Get-ProfileHex
        $r = Invoke-Apply
        Assert-Equal $r.code 'msg.gpu.overwriteNeeded' 'code'
        Assert-Equal $r.ok $false 'ok'
        Assert-Equal (Get-ProfileHex) $hex 'file unchanged'
        Assert-Equal (Get-Backups).Count 0 'no backup'
        Assert-Equal (Invoke-Apply -Overwrite).code 'msg.gpu.applied' 'with consent'
    }

    It 'MVP1-B11 refuses without both consents, risk first' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        Assert-Equal (Invoke-GpuApply).code 'msg.gpu.riskyNeedsConsent' 'no consent'
        Assert-Equal (Invoke-GpuApply -AutoTuningOff).code 'msg.gpu.riskyNeedsConsent' 'risk missing'
        Assert-Equal (Invoke-GpuApply -AllowRisky).code 'msg.gpu.autoTuningConsent' 'auto tuning missing'
        Assert-Equal (Get-ProfileHex) $hex 'file unchanged'
        Assert-Equal $script:Calls.Count 0 'no side effect'
    }

    It 'MVP1-B12 backs up the file once and never overwrites that backup' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        $r = Invoke-Apply
        Assert-Equal $r.ok $true 'ok'
        Assert-Equal $r.code 'msg.gpu.applied' 'code'
        Assert-Equal "$($r.args.mhz)@$($r.args.mv)" '1950@800' 'args'
        Assert-Equal $r.data.verification 'commandSent' 'verification'
        $backup = Join-Path $script:GpuDataDir 'original.cfg'
        Assert-Equal (Get-Hex ([IO.File]::ReadAllBytes($backup))) $hex 'backup is the file before'
        Assert-Equal (Invoke-Apply -CloseAfterburner).ok $true 'second apply'
        Assert-Equal (Get-Hex ([IO.File]::ReadAllBytes($backup))) $hex 'backup unchanged'
    }

    It 'MVP1-B13 stores a stock copy when the slot already holds the target' {
        New-GpuSandbox 'target'
        Assert-Equal (Invoke-Apply).ok $true 'ok'
        $backup = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes((Join-Path $script:GpuDataDir 'original.cfg')))
        Assert-Equal ($backup -ceq (Get-FakeText 'stock')) $true 'all Profile1 offsets zero, rest identical'
    }

    It 'MVP1-B14 restores the file when the write fails' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        $script:Failed = $false
        $script:GpuWriter = {
            param($path, $bytes)
            if (-not $script:Failed) { $script:Failed = $true; [IO.File]::WriteAllBytes($path, [byte[]](1, 2, 3)); throw 'disk full' }
            [IO.File]::WriteAllBytes($path, $bytes)
        }
        $r = Invoke-Apply
        Assert-Equal $r.code 'msg.gpu.applyFailed' 'code'
        Assert-Equal $r.args.detail 'disk full' 'detail'
        Assert-Equal (Get-ProfileHex) $hex 'restored'
        Assert-Equal ($script:Calls -join ',') 'start' 'Profile1 restarted'
        Assert-Equal (Get-Backups).Count 0 'backup of this run removed'
        Assert-Equal (Test-Path (Join-Path $script:GpuDataDir 'state.json')) $false 'no state left'
    }

    It 'MVP1-B15 stops, restores and restarts when the curve read back differs' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        [void]$script:Running.Add((New-FakeProcess $script:Exe))
        $script:Starts = 0
        $script:GpuStart = {
            param($exe)
            Add-Call 'start'; [void]$script:Running.Add((New-FakeProcess $exe))
            $script:Starts++
            if ($script:Starts -eq 1) { Set-ProfileText (Get-FakeText 'stock') }
        }
        $script:GpuWriter = {
            param($path, $bytes)
            Add-Call $(if ((Get-Hex $bytes) -eq $script:Before) { 'restore' } else { 'write' })
            [IO.File]::WriteAllBytes($path, $bytes)
        }
        $script:Before = $hex
        $r = Invoke-Apply -CloseAfterburner
        Assert-Equal $r.code 'msg.gpu.applyFailed' 'code'
        Assert-Equal ($script:Calls -join ',') 'stop,write,start,stop,restore,start' 'order'
        Assert-Equal (Get-ProfileHex) $hex 'restored'
    }

    It 'MVP1-B16 stops only our own Afterburner' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        foreach ($path in 'C:\Elsewhere\MSIAfterburner.exe', $null) {
            $script:Running.Clear(); [void]$script:Running.Add((New-FakeProcess $path))
            Assert-Equal (Invoke-Apply -CloseAfterburner).code 'msg.gpu.foreignAfterburner' "path '$path'"
        }
        $script:Running.Clear(); [void]$script:Running.Add((New-FakeProcess $script:Exe))
        Assert-Equal (Invoke-Apply).code 'msg.gpu.closeNeeded' 'no consent to close'
        Assert-Equal $script:Calls.Count 0 'no stop, no write'
        $script:GpuStop = { param($p) Add-Call 'stop' }
        Assert-Equal (Invoke-Apply -CloseAfterburner).code 'msg.gpu.closeFailed' 'still running'
        Assert-Equal ($script:Calls -join ',') 'stop' 'no write'
        Assert-Equal (Get-ProfileHex) $hex 'file unchanged'
    }

    It 'MVP1-B17 checks the file again after closing Afterburner' {
        New-GpuSandbox
        [void]$script:Running.Add((New-FakeProcess $script:Exe))
        $script:GpuStop = { param($p) $script:Running.Clear(); Set-ProfileText (Get-FakeText 'other') }
        Assert-Equal (Invoke-Apply -CloseAfterburner).code 'msg.gpu.overwriteNeeded' 'rechecked'
        Assert-Equal $script:Calls.Count 0 'no write'

        New-GpuSandbox
        [void]$script:Running.Add((New-FakeProcess $script:Exe))
        $script:GpuStop = { param($p) $script:Running.Clear(); Set-ProfileText ((Get-FakeText) -replace 'Format=2', 'Format=3') }
        Assert-Equal (Invoke-Apply -CloseAfterburner).ok $true 'ok'
        Assert-Equal ((Get-ProfileText) -match 'Format=3') $true 'new bytes kept'
    }

    It 'MVP1-B18 rolls back to the backup byte for byte' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        $null = Invoke-Apply
        $null = Set-GpuStartup -Mode on -AllowRisky
        $script:Calls.Clear()
        $r = Invoke-GpuRollback -CloseAfterburner
        Assert-Equal $r.code 'msg.gpu.rolledBack' 'code'
        Assert-Equal (Get-ProfileHex) $hex 'byte for byte'
        Assert-Equal ($script:Calls -join ',') 'task-remove,stop,write,start' 'order'
        Assert-Equal $script:Tasks.Count 0 'task removed'
        $names = @(Get-Backups)
        Assert-Equal $names.Count 1 'one archived backup'
        Assert-Equal ($names[0] -match '^original\.[0-9_]+\.cfg$') $true 'stamped name'
        Assert-Equal (Test-Path (Join-Path $script:GpuDataDir 'state.json')) $false 'state deleted'
    }

    It 'MVP1-B19 has nothing to roll back without a backup, as often as asked' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        foreach ($n in 1, 2) {
            $r = Invoke-GpuRollback
            Assert-Equal $r.code 'msg.gpu.rollback.nothing' "code $n"
            Assert-Equal $r.ok $true "ok $n"
        }
        Assert-Equal (Get-ProfileHex) $hex 'file unchanged'
        Assert-Equal ($script:Calls -join ',') 'task-remove,task-remove' 'only the task removal'
    }

    It 'MVP1-B20 asks before dropping changes made after the apply' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        $null = Invoke-Apply
        Set-ProfileText (Get-FakeText 'other')
        $edited = Get-ProfileHex
        $script:Calls.Clear()
        Assert-Equal (Invoke-GpuRollback -CloseAfterburner).code 'msg.gpu.changedSinceApply' 'code'
        Assert-Equal (Get-ProfileHex) $edited 'nothing written'
        Assert-Equal ($script:Calls -join ',') 'task-remove' 'no stop, no write'
        Assert-Equal (Invoke-GpuRollback -CloseAfterburner -Overwrite).code 'msg.gpu.rolledBack' 'with consent'
        Assert-Equal (Get-ProfileHex) $hex 'restored'
    }

    It 'MVP1-B21 keeps the backup when the restore fails' {
        New-GpuSandbox
        $null = Invoke-Apply
        $script:GpuWriter = { param($path, $bytes) throw 'access denied' }
        $r = Invoke-GpuRollback -CloseAfterburner
        Assert-Equal $r.code 'msg.gpu.restoreFailed' 'code'
        Assert-Equal $r.args.detail 'access denied' 'detail'
        Assert-Equal $r.args.backup (Join-Path $script:GpuDataDir 'original.cfg') 'backup path'
        Assert-Equal (Test-Path -LiteralPath $r.args.backup) $true 'backup kept'
    }

    It 'MVP1-B22 registers one delayed startup task, only for an applied curve and on request' {
        New-GpuSandbox
        Assert-Equal (Set-GpuStartup -Mode on).code 'msg.gpu.riskyNeedsConsent' 'consent'
        Assert-Equal (Set-GpuStartup -Mode on -AllowRisky).code 'msg.gpu.startup.notApplied' 'no state'
        $null = Invoke-Apply
        foreach ($n in 1, 2) { Assert-Equal (Set-GpuStartup -Mode on -AllowRisky).code 'msg.gpu.startup.on' "on $n" }
        Assert-Equal $script:Tasks.Count 1 'one task'
        $task = $script:Tasks['KafkaBoost_GpuUndervolt']
        Assert-Equal "$($task.exe) $($task.arguments) $($task.delay)" "$($script:Exe) -Profile1 PT30S" 'task'
        $on = Set-GpuStartup -Mode status
        Assert-Equal "$($on.code) $($on.data.enabled)" 'msg.gpu.startup.statusOn True' 'status on'
        Assert-Equal (Set-GpuStartup -Mode off).code 'msg.gpu.startup.off' 'off'
        Assert-Equal $script:Tasks.Count 0 'removed'
        Assert-Equal (Set-GpuStartup -Mode status).code 'msg.gpu.startup.statusOff' 'status off'
        Set-ProfileText (Get-FakeText 'other')
        Assert-Equal (Set-GpuStartup -Mode on -AllowRisky).code 'msg.gpu.startup.notApplied' 'slot changed'
    }

    It 'MVP1-B23 reports an unreadable profile as missing information' {
        New-GpuSandbox
        $fresh = Get-GpuState
        Assert-Equal $fresh.code 'msg.gpu.state' 'code'
        Assert-Equal "$($fresh.data.supported) $($fresh.data.installed) $($fresh.data.profile) $($fresh.data.backup) $($fresh.data.startup)" 'True True stock False False' 'fresh'
        Assert-Equal ($null -eq $fresh.data.applied) $true 'nothing applied'
        Assert-Equal (($fresh.data | ConvertTo-Json -Compress) -like '*"applied":null*') $true 'no state is JSON null'
        $null = Invoke-Apply
        Assert-Equal (Get-GpuState).data.applied 'commandSent' 'applied'
        Set-ProfileText (Get-FakeText 'other')
        Assert-Equal (Get-GpuState).data.applied 'changed' 'changed'
        $lock = [IO.File]::Open($script:Profile1Path, 'Open', 'Read', 'None')
        try { $d = (Get-GpuState).data } finally { $lock.Dispose() }
        Assert-Equal ($null -eq $d.profile) $true 'profile is null'
        Assert-Equal ($null -eq $d.applied) $true 'applied is null'
        $json = $d | ConvertTo-Json -Compress
        Assert-Equal ($json -like '*"profile":null*' -and $json -like '*"applied":null*') $true "unreadable is JSON null: $json"
        Remove-Item -LiteralPath $script:Profile1Path
        Assert-Equal (Get-GpuState).data.profile 'missing' 'no file'
        $script:GpuAdapter = { throw 'no WMI' }
        $blind = (Get-GpuState).data | ConvertTo-Json -Compress
        Assert-Equal ($blind -like '*"supported":null*' -and $blind -like '*"gpuName":null*') $true "unknown GPU is JSON null: $blind"
    }

    It 'MVP1-B24 previews the curve without writing anything' {
        New-GpuSandbox
        $hex = Get-ProfileHex
        $r = Get-GpuPreview
        Assert-Equal $r.code 'msg.gpu.preview' 'code'
        $d = $r.data
        Assert-Equal "$($d.targetMHz) $($d.targetMv) $([math]::Round($d.offsetAtTargetMHz)) $($d.alreadyTarget) $($d.needsOverwrite)" '1950 800 150 False False' 'flags'
        Assert-Equal $d.points.Count 127 'points'
        Assert-Equal "$($d.points[56].mv) $($d.points[56].stockMHz) $($d.points[56].currentOffsetMHz) $($d.points[56].newOffsetMHz) $($d.points[56].newMHz)" '800 1800 0 150 1950' 'target point'
        Assert-Equal (Get-ProfileHex) $hex 'file unchanged'
        Assert-Equal (Test-Path -LiteralPath $script:GpuDataDir) $false 'no data folder'
        Assert-Equal $script:Calls.Count 0 'no side effect'
        Set-ProfileText (Get-FakeText 'other')
        Assert-Equal (Get-GpuPreview).data.needsOverwrite $true 'user curve'
        $script:GpuAdapter = { 'Intel UHD Graphics' }
        $u = Get-GpuPreview
        Assert-Equal "$($u.code) $($u.args.gpu)" 'msg.gpu.unsupported Intel UHD Graphics' 'other GPU'
        $script:GpuAdapter = { 'NVIDIA GeForce RTX 4090 Laptop GPU' }
        Remove-Item -LiteralPath $script:Exe
        Assert-Equal (Get-GpuPreview).code 'msg.gpu.notInstalled' 'no Afterburner'
    }

    It 'MVP1-B25 needs administrator rights only to change something' {
        New-GpuSandbox
        $script:Admin = $false
        Assert-Equal (Invoke-Apply).code 'msg.gpu.needsAdmin' 'apply'
        Assert-Equal (Invoke-GpuRollback).code 'msg.gpu.needsAdmin' 'rollback'
        Assert-Equal (Set-GpuStartup -Mode on -AllowRisky).code 'msg.gpu.needsAdmin' 'startup on'
        Assert-Equal (Set-GpuStartup -Mode off).code 'msg.gpu.needsAdmin' 'startup off'
        Assert-Equal $script:Calls.Count 0 'no side effect'
        $state = Get-GpuState
        Assert-Equal "$($state.ok) $($state.data.admin)" 'True False' 'state'
        Assert-Equal (Get-GpuPreview).ok $true 'preview'
        Assert-Equal (Set-GpuStartup -Mode status).ok $true 'status'
    }
}
