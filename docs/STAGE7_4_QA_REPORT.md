# LiquidTaskbar Stage 7.4 — Comprehensive Verification & QA Report

**Executed On:** Final Stage 7.4 source revision and staged portable release package (`dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`, `SHA256: 4B3C5098D3C4D712D72E7FC3040A6165CDAD9C7E3E4BA0F5B2BEAA4284AA6F8A`)
**Session State:** Unlocked Windows 11 26H2 (`Build 26300.10248`), `DISPLAY1` (`1920x1080`, ~144 Hz, `96 DPI`), `DISPLAY6` (`1440x900`, `96 DPI`)
**Testing Time Limit Compliance:** All tests kept within the `<= 2 min` focused testing limit (`90s` soak burst + `30x`/`100x` stress + `2.5–4.0s` `60/120 Hz` drag sweeps); multi-hour soaks classified `OPTIONAL`.

---

## 1. Real-World Moving-Window & Responsiveness Verification

| Test | Result | Measured Output |
| --- | --- | --- |
| Slow window sweep (`~250 px/s`, `3.0s`, `task-3307`) | **PASS** | `178/180` (`59.3 Hz`), `chGap p50=14.3ms p95=22.4ms max=28.5ms`, `lag p50=15ms p95=18ms max=24ms`, `capUs p50=993us` |
| Normal window drag (`~650 px/s`, `3.0s`, `task-3307`) | **PASS** | `180/180` (`60.0 Hz`), `chGap p50=14.3ms p95=22.1ms max=25.6ms`, `lag p50=15ms p95=18ms max=21ms`, `ipc p50=3.2ms max=6.6ms`, `gpu p50=263us` |
| Fast reversal drag (`650ms` triangle, `3.0s`, `task-3307`) | **PASS** | `180/180` (`60.0 Hz`), `chGap p50=14.4ms p95=21.6ms max=25.9ms`, `lag p50=14ms p95=17ms max=19ms` |
| High-rate `120 Hz` drag scaling (`2.5s`, `task-3312`) | **PASS** | `283/300` (**`113.2 Hz`** sustained), `chGap p50=7.3ms p95=14.5ms max=24.4ms`, `lag p50=15ms p95=19ms max=23ms` |
| Large bright/dark adaptive ink (`task-3307`) | **PASS** | `whiteBgLightClass=True`, `blackBgLightClass=False`, `DXGI_DIAG_END=[true,"ok"]` |
| Canvas 2D fallback drag (`task-3312`) | **PASS** | `canvas={"w":753,"h":58,"ctx2d":true}`, `45` move steps across `1130ms`, `0` errors |
| Standalone release idle CPU (`4s`, `RelCpu`) | **PASS** | Full process-tree CPU `2.9%` (`mainWs=54.84MB`, `mainHandles=991`, `mainThreads=45`) |

---

## 2. Build, Watchdog & Full Regression Gate

| Suite / Check | Result | Key Metrics / Scope |
| --- | --- | --- |
| `npm run check` (`task-3307`) | **PASS** | `tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration` (`8/8`) |
| `cargo test` & `cargo build --bins` (`task-3307`) | **PASS** | `37` lib tests + `1` watchdog test passed (`38/38` runnable passed; `1` `#[ignore]` hardware DXGI popup probe previously run separately cleanly) |
| `.\build-release.ps1` + SHA256 freshness (`task-3316`) | **PASS** | `match=True`, `newerSrc=0`, `--release --features custom-protocol` |
| Standalone release `tauri.localhost` (`task-3316`) | **PASS** | `href=http://tauri.localhost/`, `diag=[true,"ok"]`, `wd.safeMode=false`, `relIpcMs=2.8ms` |
| `scripts/qa/smoke-release.ps1` (`task-3316`) | **PASS** | `RELEASE_SMOKE_PASSED` (clean exit `orphans=0`; `TerminateProcess` `145ms` recovery) |
| `scripts/qa/test-watchdog-failclosed.ps1` (`task-3316`) | **PASS** | `ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED` (`modals=0`) |
| `scripts/qa/test-watchdog-recovery.ps1` (`task-3316`) | **PASS** | `ALL_WATCHDOG_RECOVERY_TESTS_PASSED` (`7/7` cases) |
| `scripts/qa/stage721-renderer-stress.ps1` (`task-3312`) | **PASS** | `30` Canvas<->WebGL cycles (`cycles30Ms=27609, maxCtx=1, badFrames=0, lostLosses=1, restRestores=1, postCustFbo=753x58, consoleErrors=[]`) |
| `scripts/qa/stage721-interactive-multimon.ps1` (`task-3312`) | **PASS** | `DISPLAY1` + `DISPLAY6` fullscreen isolation, `openClose5x=524->60`, tooltips (`cnt=1:mon=True:clear=True`), media (`3/3`), resolution switch `1080<->900` |
| `scripts/qa/stage73-probes-bc-h.ps1` (`task-3320`) | **PASS** | `C_DRAWER_GEOM` `dockH=60`, `100x` stress `activeContexts=1 errs=[]`, `H_OUTSIDE_CLICK_75` `neverDismissed=0` |
| Live `BUG-728` AppBar `explorer.exe` restart (`task-3334`) | **PASS** | `wa=0,0,1920,1020 dockRect=0,972,1920,1032` before & after Explorer restart; Floating restore `wa=0,0,1920,1032` |
| `90s` focused resource soak (`task-3334`, [soak_results_74_90s.json](file:///D:/LiquidTaskbar/artifacts/stage7.4/soak_results_74_90s.json)) | **PASS** | `Idle 30s` `4.31%` -> `Interact 30s` `4.32%` (`losses=4/4`) -> `Soak t=30s` `ws=200.61MB, priv=75.73MB, h=1010(2418), t=44(99), ctx=1, capUs=3261, gpuUs=226` (handles/memory flat post-DXGI warmup) |
| Long multi-hour soaks (`30/60/120 min`) | **OPTIONAL / NOT TESTED** | Short `90s` soak + `30x`/`100x` stress verify leak-free short/medium execution; multi-hour thermal/driver drift requires manual prolonged observation. |
| Sleep/Resume (`BUG-729`) & Physical Mixed-DPI (`BUG-730`) | **NOT TESTED** | Sleep triggers lock screen; both monitors currently run `96 DPI`. |

---

## 3. Remaining Known Limitations
- Because `requestAnimationFrame` polls `get_backdrop_binary` continuously when the dock is visible (24 bytes per unchanged tick) rather than pausing completely when idle, standalone release full-tree idle CPU averages `~2.9%` (in trade for zero first-frame wake delay when a window begins moving).
- Short 90-second soak testing cannot prove multi-hour driver or memory stability; physical `sleep/resume` and mixed-DPI monitors (`!= 96 DPI`) remain unverified on this hardware.
- Native OS health verified clean (`procs=0`, `primaryTrayVis=True`, `secondaryTrayVis=True`, `abm=0`, `workArea=0,0,1920,1032`), no commits pushed to GitHub.
