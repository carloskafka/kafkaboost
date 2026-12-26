# Pester tests for scripts\lib\SetupExtras.ps1 (Pester 3.4 and 5). The GPU and tweak engines are replaced.
Describe 'GPU and Windows settings parts of the setup file' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Setup.ps1')
        foreach ($f in 'SetupFile', 'Legion', 'SetupTs', 'SetupExtras', 'SetupRun') { . (Join-Path $root "scripts\lib\$f.ps1") }

        function Enter-Sandbox {
            $script:dir = New-Sandbox
            $script:TsTask = { $false }
            $script:TsTaskRemove = { $script:events += 'task removed' }
            $script:TsDir = $script:dir
            $script:LegionFile = Join-Path $script:dir 'no-godmode.json'
            $script:SetupDataDir = Join-Path $script:dir 'data'
            $script:SetupLock = { $true }
            $script:SetupModelReader = { '83DE' }
            $script:file = Join-Path $script:dir 'setup.json'
            $script:calls = @()
            $script:gpu = @{ applied = 'commandSent'; startup = $true; installed = $true; profile = 'target'; supported = $true }
            $script:on = @('a', 'r')
            $script:SetupGpu.Config = { [pscustomobject]@{ targetMHz = 1950; targetMv = 799 } }
            $script:SetupGpu.State = { [pscustomobject]@{ ok = $true; data = [pscustomobject]$script:gpu } }
            $script:SetupGpu.Preview = { [pscustomobject]@{ ok = $true; data = [pscustomobject]@{ needsOverwrite = ($script:gpu.profile -eq 'other') } } }
            $script:SetupGpu.Apply = { $script:calls += 'apply'; $script:gpu.applied = 'commandSent'; [pscustomobject]@{ ok = $true } }
            $script:SetupGpu.Startup = { param($m) $script:calls += "startup $m"; $script:gpu.startup = ($m -eq 'on'); [pscustomobject]@{ ok = $true } }
            $script:SetupGpu.Rollback = { param($o) $script:calls += "rollback $o"; $script:gpu.applied = $null; [pscustomobject]@{ ok = $true } }
            $script:SetupTweaks.Catalog = { @([pscustomobject]@{ id = 'a'; risk = 'safe' }, [pscustomobject]@{ id = 'r'; risk = 'risky' }) }
            $script:SetupTweaks.List = { foreach ($i in 'a', 'r') { [pscustomobject]@{ id = $i; status = $(if ($script:on -contains $i) { 'active' } else { 'inactive' }) } } }
            $script:SetupTweaks.Set = { param($id, $on) $script:calls += "$id $on"; if ($on) { $script:on += $id } else { $script:on = @($script:on | Where-Object { $_ -ne $id }) }; [pscustomobject]@{ ok = $true; needsReboot = $false } }
            $script:SetupTweaks.Safety = { $script:calls += 'restore point' }
        }
        function Reset-Pc { $script:gpu.applied = $null; $script:gpu.startup = $false; $script:on = @(); $script:calls = @() }
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'restores on a fresh PC only after each consent, then undoes what it did' {
        Enter-Sandbox
        Assert-Equal ((Export-Setup $script:file).data.items -join ',') 'tweaks,gpu' 'parts'
        Reset-Pc
        Assert-Equal (Invoke-SetupApply $script:file).code 'msg.setup.tweaksRisky' 'risky'
        Assert-Equal (Invoke-SetupApply $script:file -Risky).code 'msg.setup.gpuConsent' 'gpu'
        Assert-Equal $script:calls.Count 0 'nothing run'
        Assert-Equal (Invoke-SetupApply $script:file -Gpu -Risky).code 'msg.setup.applied' 'applied'
        Assert-Equal ($script:calls -join ',') 'restore point,a True,r True,apply,startup on' 'calls'
        $script:calls = @()
        Assert-Equal (Invoke-SetupRevert).code 'msg.setup.gpuConsent' 'undo consent'
        Assert-Equal (Invoke-SetupRevert -Gpu).code 'msg.setup.reverted' 'undone'
        Assert-Equal ($script:calls -join ',') 'rollback False,r False,a False' 'undo calls'
    }

    It 'leaves what was already on, also on undo' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $script:calls = @()
        $null = Invoke-SetupApply $script:file -Gpu
        Assert-Equal $script:calls.Count 0 'nothing to do'
        $null = Invoke-SetupRevert -Gpu
        Assert-Equal $script:calls.Count 0 'nothing undone'
    }

    It 'leaves the app''s own parts to the app' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $d = Get-Content $script:file -Raw | ConvertFrom-Json
        $d.items = [pscustomobject]@{ app = @{ autostart = $true } }
        $d | ConvertTo-Json -Depth 10 | Set-Content $script:file -Encoding ASCII
        $r = Get-SetupPreview $script:file
        Assert-Equal $r.ok $true 'ok'
        Assert-Equal @($r.data.items).Count 0 'no scripted part'
    }

    It 'refuses another curve and unknown tweak ids' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        $good = Get-Content $script:file -Raw
        foreach ($c in { param($d) $d.items.gpu.targetMHz = 2400 }, { param($d) $d.items.tweaks.ids = @('a', 'evil') }) {
            $d = $good | ConvertFrom-Json; & $c $d
            $d | ConvertTo-Json -Depth 10 | Set-Content $script:file -Encoding ASCII
            Assert-Equal @((Get-SetupPreview $script:file).data.items | Where-Object { $_.problem -eq 'msg.setup.outOfRange' }).Count 1 "$c"
            Assert-Equal (Invoke-SetupApply $script:file -Gpu -Risky).code 'msg.setup.outOfRange' "$c"
        }
    }

    It 'refuses another GPU curve before writing anything' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Reset-Pc
        $script:gpu.profile = 'other'
        Assert-Equal (Invoke-SetupApply $script:file -Gpu -Risky).code 'msg.setup.gpuOther' 'refused'
        Assert-Equal $script:calls.Count 0 'nothing run'
    }

    It 'asks before undoing an edited curve, before any part is touched' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Reset-Pc
        $null = Invoke-SetupApply $script:file -Gpu -Risky
        $script:gpu.applied = 'changed'; $script:calls = @()
        Assert-Equal (Invoke-SetupRevert -Gpu).code 'msg.setup.changed' 'refused'
        Assert-Equal $script:calls.Count 0 'nothing undone'
        Assert-Equal (Invoke-SetupRevert -Gpu -Overwrite).code 'msg.setup.reverted' 'with consent'
        Assert-Equal $script:calls[0] 'rollback True' 'overwrite passed on'
    }

    It 'reports what was applied, and the restart, when one setting fails' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Reset-Pc
        $script:SetupTweaks.Set = { param($id, $on) [pscustomobject]@{ ok = ($id -eq 'a'); needsReboot = $true } }
        $r = Invoke-SetupApply $script:file -Gpu -Risky
        Assert-Equal $r.code 'msg.setup.appliedPartlyReboot' 'code'
        Assert-Equal $r.ok $false 'not ok'
        Assert-Equal ($r.data.items -join ',') 'gpu' 'gpu applied'
        Assert-Equal $r.data.failed[0].code 'msg.setup.tweaksFailed' 'why'
    }

    It 'says that a restart is needed after undo' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Reset-Pc
        $script:SetupTweaks.Set = { param($id, $on) [pscustomobject]@{ ok = $true; needsReboot = $true } }
        $null = Invoke-SetupApply $script:file -Gpu -Risky
        Assert-Equal (Invoke-SetupRevert -Gpu).code 'msg.setup.revertedReboot' 'restart'
    }

    It 'shows why the GPU part cannot run, and passes on the GPU engine''s refusal' {
        Enter-Sandbox
        $null = Export-Setup $script:file
        Reset-Pc
        $script:gpu.installed = $false
        Assert-Equal (Get-SetupPreview $script:file).data.items[1].problem 'msg.setup.noAfterburner' 'problem'
        $script:gpu.installed = $true
        $script:SetupGpu.Apply = { [pscustomobject]@{ ok = $false; code = 'msg.gpu.applyFailed'; message = 'x'; args = @{} } }
        Assert-Equal (Invoke-SetupApply $script:file -Items 'gpu' -Gpu).code 'msg.gpu.applyFailed' 'engine code'
    }
}
