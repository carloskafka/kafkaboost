# The setup file: one versioned JSON the user keeps outside the system drive and uses to restore after a reinstall.
# It is untrusted input to an elevated app, so everything read from it is checked here. It holds tuning values only:
# no user name, no paths, no preset names typed by the user. Dot-source before lib\Legion.ps1.

$script:SetupFormat = 'kafkaboost-setup'
$script:SetupVersion = 1
$script:SetupModel = '83DE'
$script:SetupDataDir = Join-Path $env:ProgramData 'LegionTuningSetup'     # backups and the undo journal
$script:SetupModelReader = { (Get-CimInstance Win32_ComputerSystem).Model }
# admin-only folder, so a normal process cannot swap a backup that the elevated app later copies back
$script:SetupLock = { param($dir) $null = & icacls.exe $dir /setowner '*S-1-5-32-544'; Set-SensorsAcl $dir }

$script:SetupMessages = @{
    wrongModel  = 'This setup is only for the Lenovo Legion 83DE.'
    notFound    = 'The setup file was not found.'
    badFile     = 'This is not a KafkaBoost setup file, or it is damaged.'
    newerFile   = 'This setup file comes from a newer KafkaBoost.'
    exported    = 'Setup file saved.'
    exportedOnSystemDrive = 'Setup file saved on the system drive: copy it elsewhere before you format.'
    preview     = 'Preview of the setup file. Nothing was written.'
    applied     = 'Setup applied. To use the Legion preset, choose Custom mode.'
    appliedReboot = 'Setup applied. Restart Windows so the undervolt can work.'
    reverted    = 'Previous settings restored.'
    nothingToSave = 'Neither Legion Toolkit settings nor a ThrottleStop.ini were found.'
    noItems     = 'Choose at least one part to restore.'
    noThrottleStop = 'ThrottleStop was not found. Install it first (Optimizations).'
    vbsOn       = 'Virtualization-based security is on, so the undervolt would be ignored.'
    untested    = 'The file has tuning values that differ from the ones KafkaBoost tested.'
    tsWriteFailed = 'ThrottleStop.ini could not be written. The previous file is back; parts applied before it stay and can be undone.'
    noAfterburner = 'MSI Afterburner was not found. Install it first (Optimizations, GPU undervolt).'
    noProfile   = 'MSI Afterburner has no saved curve. Open it, click Save, then 1.'
    wrongGpu    = 'This GPU curve is only for the RTX 4090 Laptop.'
    gpuConsent  = 'The GPU curve needs your consent.'
    tweaksRisky = 'Some of the Windows settings lower security and need your consent.'
    tweaksFailed = 'These Windows settings could not be changed: {names}.'
    gpuOther    = 'MSI Afterburner already has another curve. Set it on the GPU undervolt page first.'
    appliedPartly = 'Some parts were applied and some were not.'
    appliedPartlyReboot = 'Some parts were applied and some were not. Restart Windows so the applied ones can work.'
    revertedPartly = 'Some parts were undone and some were not.'
    partError   = '{detail}'
    revertedReboot = 'Previous settings restored. Restart Windows to finish.'
    revertedVbsOff = 'Previous settings restored. Virtualization-based security is still off: turn it back on on the Restore page.'
    tsChanged   = 'ThrottleStop settings changed since KafkaBoost wrote them. Confirm to replace them with the backup.'
    nothing     = 'Nothing to undo.'
    changed     = 'Legion Toolkit settings changed since KafkaBoost wrote them. Confirm to replace them with the backup.'
    closeNeeded = 'Legion Toolkit is running and has to be closed first.'
    noLegion    = 'Legion Toolkit settings were not found. Install it and open its Custom mode settings once.'
    unknownShape = 'Legion Toolkit settings have a format KafkaBoost does not know. Nothing was written.'
    outOfRange  = 'A value in the setup file is outside what this laptop allows: {name}.'
    writeFailed = 'Legion Toolkit settings could not be written. The previous file is back.'
}

function New-SetupResult([string]$Name, $Data = $null, [hashtable]$CodeArgs = @{}, [bool]$Ok = $true) {
    $msg = $script:SetupMessages[$Name]
    foreach ($k in $CodeArgs.Keys) { $msg = $msg.Replace("{$k}", [string]$CodeArgs[$k]) }
    [pscustomobject]@{ ok = $Ok; code = "msg.setup.$Name"; args = $CodeArgs; message = $msg; data = $Data }
}

# A refusal travels as an exception and becomes a normal result in Invoke-SetupGuarded.
function Stop-Setup([string]$Name, [hashtable]$CodeArgs = @{}) {
    $e = New-Object System.InvalidOperationException($script:SetupMessages[$Name])
    $e.Data['setup'] = $Name; $e.Data['args'] = $CodeArgs
    throw $e
}

function Invoke-SetupGuarded([scriptblock]$Action) {
    try { & $Action }
    catch {
        $name = $_.Exception.Data['setup']
        if (-not $name) { throw }
        if ($_.Exception.Data['result']) { return $_.Exception.Data['result'] }      # another engine's own refusal
        New-SetupResult $name $null $_.Exception.Data['args'] $false
    }
}

function Assert-SetupModel {
    if ([string](& $script:SetupModelReader) -ne $script:SetupModel) { Stop-Setup 'wrongModel' }
}

function Write-SetupFile([string]$Path, [hashtable]$Items) {
    $doc = [ordered]@{ format = $script:SetupFormat; version = $script:SetupVersion; createdAt = (Get-Date).ToString('s'); model = $script:SetupModel; items = $Items }
    [IO.File]::WriteAllText($Path, ($doc | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
}

function Read-SetupFile([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { Stop-Setup 'notFound' }
    if ((Get-Item -LiteralPath $Path).Length -gt 1MB) { Stop-Setup 'badFile' }
    try { $doc = [IO.File]::ReadAllText($Path) | ConvertFrom-Json } catch { Stop-Setup 'badFile' }
    if ($doc.format -ne $script:SetupFormat -or -not ($doc.version -is [int] -or $doc.version -is [long]) -or -not $doc.items) { Stop-Setup 'badFile' }
    if ($doc.version -gt $script:SetupVersion) { Stop-Setup 'newerFile' }
    if ($doc.model -ne $script:SetupModel) { Stop-Setup 'wrongModel' }
    return $doc
}

function Initialize-SetupDataDir {
    if (Test-Path -LiteralPath $script:SetupDataDir) {
        if ((Get-Item -LiteralPath $script:SetupDataDir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$($script:SetupDataDir) is a link: refusing to use it." }
    } else { $null = New-Item -ItemType Directory -Force -Path $script:SetupDataDir }
    if (-not (& $script:SetupLock $script:SetupDataDir)) { throw "Could not protect $($script:SetupDataDir)" }
}
