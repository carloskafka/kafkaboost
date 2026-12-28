# Lessons learned and constraints

Read this before changing anything.

## Constraints (from the user)
- **VBS/hypervisor stays off** while the undervolt is wanted. FIVR writes are locked otherwise. This breaks WSL2 and
  Docker (WSL2) until `scripts/maintenance/restore_vbs.ps1` is run and the PC rebooted; the undervolt then stops working.
- No disassembly or repaste, no capping the VM's RAM. The laptop is plugged in while gaming.
- 13th/14th-gen Vmin-shift / degradation: change offsets in small steps, validate with a game, a CPU benchmark and a
  WHEA check, and keep a margin. Prefer capping boost clocks over chasing negative offsets.

## Stability finding
- WHEA event 19 (corrected "Internal parity error", processor core, APIC 33) was logged on 2026-09-26 and
  2026-10-10 14:56. That is a warning that -100 mV is near this chip's limit. **Do not deepen the undervolt.** If it
  returns, go to -80/-80/-70 mV. Forum values of -135..-160 mV belong to other chips.
- Event 37 (firmware throttle) is **not** zero: about 16/day since February, 96 on 2026-10-10. Do not assume the
  throttling was purely thermal PROCHOT.

## How to drive ThrottleStop
- **ThrottleStop runs elevated.** A normal process cannot send it window messages (UIPI), so automation needs an
  elevated PowerShell (UAC prompt). Pattern: enumerate child windows, locate controls by window-relative x,y, use
  `SendMessageTimeout` (a plain `SendMessage` can hang), `WM_CHAR` to type, `BM_CLICK` to press buttons. The model cannot
  view images directly; a window screenshot written by the app itself is the safe way to check a UI.
- **Boost caps** live in FIVR -> *Turbo Groups*. The "Performance Cores" radio switches to the single E-core group.
- **Saving:** ThrottleStop writes ratios and limits on a **clean exit** (send `WM_CLOSE`; `SaveOnExit=2`). Edit the INI by
  hand only with ThrottleStop *stopped*, otherwise the exit rewrites your edit.
- **Power limits:** the cause of "70/100 W never applies" was the **"Disable Controls"** checkbox in the TPL window
  (`NoSetPL`). Unchecked + PL1 65 / PL2 85 works. HWiNFO's "PL1/PL2 (Static)" rows keep showing 140/190 W because they are
  not the live MSR; use the "Power Limit Exceeded" flags to see enforcement.
- Keep ThrottleStop running: the scheduled task `ThrottleStop_Autostart` runs at logon plus a 5-minute watchdog and never
  starts a second copy.

## Installer pitfalls
- An early draft stopped **every** `ThrottleStop.exe` and killed the live instance for 1-2 minutes. The library now stops only
  the copy whose `Path` equals the install dir's exe (`Merge-ThrottleStopSettings`).
- `$PSScriptRoot` in a `param()` default is empty in Windows PowerShell 5.1 without `[CmdletBinding()]`; resolve it in the
  script body instead (see `Steps.ps1`).
  This broke `install.cmd` (it starts the script with `-File`) on 2026-10-12: Join-Path failed on an empty path. Tests that called the script with `&` missed it, so `tests/` now also launch the entry scripts with `powershell -File` and scan for the pattern.
- `perf_logger.ps1` needs a UTF-8 **BOM** and pt-BR performance-counter names.

## HWiNFO and monitoring
- Never start `HWiNFO64.exe` with command-line arguments: the free version shows an error dialog.
- Shared-memory logging needs `SensorsSM=1` in `HWiNFO64.INI` (`config/HWiNFO64.INI`). The extra "CPU Package" and
  "CPU IA Cores" sensors read about 2-10 C hotter than the DTS ones and caught the 100 C spikes.
- HWMonitor's Max column is cumulative since it was opened; reopen it for fresh maxima.

## Other findings
- The HWiNFO label ("Legion Pro 7 16IRX9H") and the original notes ("Legion Pro 5 16IRX9 class", type 83DE) disagree.
  Confirm the exact MTM before assuming model-specific limits.
- Lenovo's own limits (Legion Balance Mode) were PL1 80 W / PL2 119 W dynamic, 140/190 W static, PL4 246 W.
- LatencyMon is secondary: the newest distinct report shows interrupt-to-process 6432 us, ISR 705 us (Wdf01000), DPC 1583 us;
  several saved reports were byte-identical copies, so check hashes before trusting "new" captures.

## GPU undervolt: undo by hand

Use this if the app cannot roll back, or games or the driver crash and the curve comes back at every sign-in. These steps were not tested on hardware. Run PowerShell as administrator.

1. Delete the startup task: `Unregister-ScheduledTask -TaskName KafkaBoost_GpuUndervolt -Confirm:$false`.
2. Close MSI Afterburner (from its tray icon).
3. Copy the backup `%ProgramData%\LegionTuningGpu\original.cfg` (after an earlier rollback it is named `original.<stamp>.cfg`; or a `before.<stamp>.cfg`) **over** the existing `VEN_10DE&DEV_*.cfg` in `C:\Program Files (x86)\MSI Afterburner\Profiles`, keeping that file name. Quote the path, because of the `&`. This replaces every profile slot in the file.
4. Apply the restored profile 1: `& 'C:\Program Files (x86)\MSI Afterburner\MSIAfterburner.exe' -Profile1`.

Roll back before you uninstall KafkaBoost: uninstalling leaves the startup task.

## Automatic FPS cap: RivaTuner closes after the game starts

KafkaBoost notices a competitive game once it is running, so RivaTuner stays open for the first few seconds (about 5 in a test with a small program). If a game's anti-cheat must never see it, close RivaTuner before you launch.

## Automatic FPS cap: undo by hand

Use this if the undo step cannot run. These steps were not tested. Run PowerShell as administrator.

1. In the app, *Tune > Frame caps > Undo all changes* does this for you. By hand: quit KafkaBoost, then close RivaTuner from its tray icon.
2. In `C:\Program Files (x86)\RivaTuner Statistics Server\Profiles`, `%ProgramData%\LegionTuningFps\state.json` lists under `files` every profile KafkaBoost wrote.
3. For an entry with `original` = `null`, delete that file. Otherwise decode `original` (Base64) over it: `[IO.File]::WriteAllBytes('<profile path>', [Convert]::FromBase64String('<original>'))`.
4. Delete `state.json`. Start RivaTuner again if you use it: with the old `Global` profile its detection is as before.

## Test protocol, stop conditions and rollback

Carried over from the original review plan, because they are still the right way to change anything:

1. **Snapshot first.** Copy `ThrottleStop.ini` (the installer does this) and note the BIOS version, Lenovo mode and VBS state.
   Keep the laptop on AC and in the same Lenovo mode for every comparison.
2. **Matched runs.** Same route, duration, AC power, background load (VM/Docker/WSL) and ambient conditions; log with
   `scripts/monitoring/hwinfo_logger.ps1`; reset or note HWiNFO/HWMonitor Max values for each run.
3. **One variable per run.** Never combine voltage, boost cap, power limit and Lenovo mode in the same test.
4. **Stop at once** on any new WHEA error, BSOD/restart, freeze, calculation error or unexplained app crash, and revert the
   last change. A brief 90-93 C peak is fine; repeated thermal-throttle periods during the game segment are a failed result.
5. **Keep a change only if** two matched runs show no new WHEA/instability, less sustained throttling, no clock collapse at the
   stutter points, and stable or better frametimes (no more than 3 % regression in median 1 % lows).
6. **Rollback:** revert only the last change through the ThrottleStop UI, or run the app's *Roll back CPU tuning* (restores the
   newest `ThrottleStop.ini.bak_*`, removes the task). For undervolt instability go to offsets of zero rather than back to the
   old aggressive INI (about -140 mV).