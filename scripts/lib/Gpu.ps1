# GPU undervolt through an MSI Afterburner profile: the curve in [Profile1] of the NVIDIA profile file, applied with -Profile1.

$script:GpuConfigPath = Join-Path $PSScriptRoot '..\..\config\gpu.json'
$script:GpuLatin1 = [Text.Encoding]::GetEncoding(28591)   # one byte per character, so text edits keep every other byte
$script:GpuToleranceMHz = 0.5
$script:GpuCurvePoints = 127
$script:GpuCurveVersion = 0x00020000
$script:GpuHeaderBytes = 12
$script:GpuPointBytes = 12   # float32 mV, stock MHz, offset MHz

function Get-GpuConfig { Get-Content -LiteralPath $script:GpuConfigPath -Raw | ConvertFrom-Json }

$script:GpuMessages = @{
    badFormat          = 'The Afterburner curve has a format KafkaBoost does not know.'
    noProfile          = 'No saved curve found. In MSI Afterburner click Save, then 1.'
    noTargetPoint      = 'The curve has no point near the target voltage.'
    offsetOutOfRange   = 'The offset needed at the target voltage is outside the allowed range.'
    lowerPointsAbove   = 'A point below the target voltage is already faster than the target.'
}

function Stop-Gpu([string]$Code, $CodeArgs = @{}) {
    $e = New-Object System.Exception ([string]$script:GpuMessages[$Code])
    $e.Data['code'] = "msg.gpu.$Code"
    $e.Data['args'] = $CodeArgs
    throw $e
}

function ConvertFrom-GpuCfg([byte[]]$Bytes) { $script:GpuLatin1.GetString($Bytes) }
function ConvertTo-GpuCfgBytes([string]$Text) { , $script:GpuLatin1.GetBytes($Text) }

# the hex digits of VFCurve inside [Profile1] (never of another section)
function Find-GpuCurveHex([string]$Text) {
    $section = [regex]::Match($Text, '(?m)^\[Profile1\][ \t]*\r?$')
    if (-not $section.Success) { Stop-Gpu 'noProfile' }
    $start = $section.Index + $section.Length
    $next = ([regex]'(?m)^\[').Match($Text, $start)
    $end = if ($next.Success) { $next.Index } else { $Text.Length }
    $curve = ([regex]'(?m)^VFCurve=([0-9A-Fa-f]+)').Match($Text.Substring($start, $end - $start))
    if (-not $curve.Success) { Stop-Gpu 'noProfile' }
    return @{ index = $start + $curve.Groups[1].Index; hex = $curve.Groups[1].Value }
}

function ConvertFrom-GpuHex([string]$Hex) {
    $bytes = New-Object byte[] ([math]::Floor($Hex.Length / 2))
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16) }
    return , $bytes
}

function Assert-GpuCurveFormat([byte[]]$Bytes) {
    if ($Bytes.Length -lt $script:GpuHeaderBytes) { Stop-Gpu 'badFormat' @{ version = $null; count = 0 } }
    $version = [BitConverter]::ToUInt32($Bytes, 0)
    $count = [BitConverter]::ToUInt32($Bytes, 4)
    $complete = $Bytes.Length -ge $script:GpuHeaderBytes + $script:GpuCurvePoints * $script:GpuPointBytes
    if ($version -ne $script:GpuCurveVersion -or $count -ne $script:GpuCurvePoints -or [BitConverter]::ToUInt32($Bytes, 8) -ne 0 -or -not $complete) {
        Stop-Gpu 'badFormat' @{ version = ('0x{0:X8}' -f $version); count = [int]$count }
    }
}

function New-GpuPoint([double]$Mv, [double]$StockMHz, [double]$OffsetMHz) { [pscustomobject]@{ mv = $Mv; stockMHz = $StockMHz; offsetMHz = $OffsetMHz } }

function Get-GpuVfCurve([string]$Text) {
    $bytes = ConvertFrom-GpuHex (Find-GpuCurveHex $Text).hex
    Assert-GpuCurveFormat $bytes
    $points = for ($i = 0; $i -lt $script:GpuCurvePoints; $i++) {
        $at = $script:GpuHeaderBytes + $i * $script:GpuPointBytes
        New-GpuPoint ([BitConverter]::ToSingle($bytes, $at)) ([BitConverter]::ToSingle($bytes, $at + 4)) ([BitConverter]::ToSingle($bytes, $at + 8))
    }
    return , @($points)
}

# first point at targetMv or more, or -1 when that point is already above maxMv
function Find-GpuTargetIndex($Points, $Config) {
    for ($i = 0; $i -lt $Points.Count; $i++) {
        if ($Points[$i].mv -ge $Config.targetMv) { if ($Points[$i].mv -le $Config.maxMv) { return $i } else { return -1 } }
    }
    return -1
}

# target clock from the target point up; lower points stay as they are
function New-GpuTargetCurve($Points, $Config) {
    $at = Find-GpuTargetIndex $Points $Config
    if ($at -lt 0) { Stop-Gpu 'noTargetPoint' @{ mv = $Config.targetMv } }
    $mv = [int][math]::Round($Points[$at].mv)
    $offset = $Config.targetMHz - $Points[$at].stockMHz
    if ($offset -lt - $script:GpuToleranceMHz -or $offset -gt $Config.maxOffsetMHz + $script:GpuToleranceMHz) {
        Stop-Gpu 'offsetOutOfRange' @{ offset = [int][math]::Round($offset); mv = $mv }
    }
    $new = for ($i = 0; $i -lt $Points.Count; $i++) {
        $p = $Points[$i]
        if ($i -lt $at) {
            if ($p.stockMHz + $p.offsetMHz -gt $Config.targetMHz + $script:GpuToleranceMHz) { Stop-Gpu 'lowerPointsAbove' @{ mv = [int][math]::Round($p.mv) } }
            New-GpuPoint $p.mv $p.stockMHz $p.offsetMHz
        } else { New-GpuPoint $p.mv $p.stockMHz ($Config.targetMHz - $p.stockMHz) }
    }
    return [pscustomobject]@{ targetIndex = $at; targetMv = $mv; offsetAtTargetMHz = $offset; points = @($new) }
}

function Test-GpuIsTarget($Points, $Config) {
    $at = Find-GpuTargetIndex $Points $Config
    if ($at -lt 0) { return $false }
    $off = @($Points[$at..($Points.Count - 1)] | Where-Object { [math]::Abs($_.stockMHz + $_.offsetMHz - $Config.targetMHz) -gt $script:GpuToleranceMHz })
    return ($off.Count -eq 0)
}

function Get-GpuSlotKind($Points, $Config) {
    if (Test-GpuIsTarget $Points $Config) { return 'target' }
    if (@($Points | Where-Object { [math]::Abs($_.offsetMHz) -gt $script:GpuToleranceMHz }).Count -eq 0) { return 'stock' }
    return 'other'
}

# rewrites only the offset digits of the points that changed
function Set-GpuVfCurve([string]$Text, $Points) {
    $curve = Find-GpuCurveHex $Text
    $old = Get-GpuVfCurve $Text
    $hex = New-Object Text.StringBuilder $curve.hex
    for ($i = 0; $i -lt $Points.Count; $i++) {
        if ([single]$Points[$i].offsetMHz -eq [single]$old[$i].offsetMHz) { continue }
        $at = ($script:GpuHeaderBytes + $i * $script:GpuPointBytes + 8) * 2
        $new = [BitConverter]::ToString([BitConverter]::GetBytes([single]$Points[$i].offsetMHz)) -replace '-', ''
        [void]$hex.Remove($at, 8).Insert($at, $new)
    }
    return $Text.Substring(0, $curve.index) + $hex.ToString() + $Text.Substring($curve.index + $curve.hex.Length)
}
