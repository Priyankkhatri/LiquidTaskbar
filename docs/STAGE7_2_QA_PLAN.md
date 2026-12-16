# LiquidTaskbar Stage 7.2 — Reproducible QA & Verification Results

## 1. Post-Final-Edit Checks (Executed After `BUG-727` Fix, `task-2685` / `Verify727`)

- **`npm run check` (`PASS`):** `tsc --noEmit` + `vite build` (`437.03 kB` in `579ms`) + `test:lut` + `test:webgl` (`6` smoothstep checks) + `test:migration` (`8/8` cases).
- **`cargo test` (`PASS`):** `33 passed; 0 failed` (`src\lib.rs`) + `1 passed; 0 failed` (`src\bin\taskbar_watchdog.rs`) = `34 passed; 0 failed`.
- **`cargo build --bins` & `.\build-release.ps1` (`PASS`):** Built with `--features custom-protocol`; staged `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` (`liquid-taskbar.exe` `21,830,714` bytes, `taskbar-watchdog.exe` `1,283,208` bytes, `LiquidTaskbar-win64.zip` `6,344,451` bytes).
- **Standalone Release Protocol & React Mount Check (`Verify727`, `PASS`):** CDP `url=http://tauri.localhost/`, `title=LiquidTaskbar`, `winRect=(602,1010,1317,1070)` (dynamic `715x60` instead of `760x62` placeholder).
- **`scripts/qa/smoke-release.ps1` (`RELEASE_SMOKE_PASSED`):** `pid=10516 dockRect=715x60 trayHidden=True abm=0`; clean shutdown `exited=True exitCode=0 trayRestored=True orphans=0`; `TerminateProcess` recovery `recovered=True elapsedMs=142 workArea=0,0,1920,1032`.
- **`scripts/qa/test-watchdog-failclosed.ps1` (`ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED`):** Cases 1–10 all passed with `modals=0` (`Case 4` timeout `watchdogs=0`; `Case 7/10` inherited-handle recovery `131ms`; `Case 8` respawn recovery; `Case 9` `WM_CLOSE` `orphans=0`).
- **`scripts/qa/test-watchdog-recovery.ps1` (`ALL_WATCHDOG_RECOVERY_TESTS_PASSED`):** Cases 1–7 all passed (`orphans=0`, `abmState=0`, `workArea=0,0,1920,1032`).
- **`BUG-722` Safe-Mode Live Non-Overlap (`case1-missing`, `PASS`):** `dockRect=(602,956,1317,1016)` vs `trayRect=(0,1032,1920,1080)`, `trayVis=True noOverlap=True clearancePx=16 watchdogs=0`.

## 2. Unlocked-Desktop UIA & 25-Minute Soak Runs (`BUG-720`–`BUG-726` Source Revision, Pre-`BUG-727` Fix)

- **Note on Execution Window:** `task-2581` and `task-2586` ran and passed 100% on the complete `BUG-720`–`BUG-726` source revision prior to adding the 3-file `BUG-727` (`custom-protocol` + startup `get_watchdog_status` sync) fix. Re-running those interactive desktop UIA probes after `BUG-727` (`task-2696`) was **BLOCKED by Windows Lock Screen (`LogonUI.exe` active)** (`exitCode 1`).
- **`scripts/qa/stage72-repro-probes.ps1` (`task-2581`):** `PROBE_723_20x_Switch: mode=webgl creations=42 disposals=41 active=1 losses=0`; `PROBE_721_Tooltip_After_Hide: preTips=0 duringHideTips=0 postReturnSameButtonTips=1`; `BUG-724 SingleInstance Guard: secondExited=True exitCode=0 liveMainCount=1`.
- **`scripts/qa/stage71-after-verify.ps1` & `stage7-repro-and-perf.ps1` (`task-2581`):** `STAGE71_AFTER_COMPLETE`; `STAGE7_AUDIT_COMPLETE` (`Idle 1.54%`, `Hover Sweep 3.21%`, `BUG-706 passed=True`, `BUG-704 appbarBottom=1020 restoredFloatingBottom=1032`, `30s` `priv 42.08->42.63MB h=395->395 cpu=2.28%`).
- **`scripts/qa/test-stage6.3-regression.ps1` (`task-2581`):** `STAGE63_REGRESSION_PASSED` on `DISPLAY1` (`1920×1080`) + `DISPLAY6` (`1440×900`, `Shell_SecondaryTrayWnd=True`), `excluded=17`, fullscreen restore `129ms`, `33` UIA controls.
- **`scripts/qa/stage71-extended-soak.ps1` (`task-2586`, `25m08s`):**
  - **5m Idle:** `avgCpu=1.72%`, `ws 163.47->166.48MB`, `priv 42.45->44.7MB`, `h 393->397`, `t 25->26`, `ctx=1`, `fbo=713x58`.
  - **5m Interaction:** `avgCpu=2.09%`, `failures=0` (`hoverSweeps=144, tooltipActivations=120, contextMenusDismissed=72, themeSwitches=144, rendererSwitches=48, webglLosses=36, hideShows=28, customizerToggles=24, bgChanges=144`), `losses=45/45` cumulative, `priv 47.85->58.05MB`, `h 392->392`.
  - **15m Continuous Soak:** `avgCpu=1.58%`, `priv 57.76->57.08MB` (`-0.68MB`), `h 392->394` (`tree 1772->1775`), `t 24->25` (`76->76`), `activeContexts=1`, `capUs=5859..11144`, `gpuUs=43..256` -> `STAGE71_EXTENDED_SOAK_COMPLETE`.

## 3. Open Hardware-Untested Edge Scenarios
- Live physical `explorer.exe` crash/kill restart, live Windows sleep/resume transition, physical primary monitor hot-swap, and physical mixed-DPI scaling (`!= 96 DPI`) remain verified at the Rust unit-test level (`34/34`), not triggered physically on hardware.
