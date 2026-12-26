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
}
