# LiquidTaskbar 2.0 — Phase 2: QA & Verification Report

**Test Environment:** Windows 11 64-bit (`DISPLAY1` 1920x1080 primary, `DISPLAY6` 1440x900 secondary), unlocked interactive session, all suites executed **after the final Phase 2 source edit**.

---

## 1. Suite Verification Matrix

| Check / Suite | Command | Status | Observed Result |
|---|---|---|---|
| **TS, Vite, LUT, Shader, Migration & Motion Unit Gate** | `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`830ms`), `test:lut`, `test:webgl` (`12` smoothstep bounds valid), `test:migration` (`8/8`), `test:motion` all exited `0`. |
| **Rust Unit Tests** | `cargo test` | **PASS** | `37 passed, 0 failed, 1 #[ignore]` (`benchmark_dxgi_vs_gdi_and_exclusion`) + `1 passed` (`taskbar_watchdog`). |
| **Phase 2 Before/After Calibration & 60 Hz Drag Telemetry** | `phase2-optical-qa.ps1 -Tag before` / `-Tag after` | **PASS** | All 12 visual scenarios + `mode_none` / `mode_blur` captured; GPU time unchanged (`52us -> 53us` in drag snapshot; `67us` final sample); `143.3 Hz` presentation rate; `activeContexts=1`, `fbo=851x58`. |
| **Phase 1 Motion, Profiles, Reduced Motion & Canvas Fallback** | `phase1-motion-qa.ps1` | **PASS** | Legacy upgrade OK; Expressive `1.20x / -6px / 8.5px`, `0px` sibling layout reflow; Balanced `1.1393x`; Subtle `1.08x` persisted; Launch bounce settled `endRunning=False`; Reduced Motion `1.039x / maxTx=0`; Canvas hover `1.20x / -6px`. |
| **Stage 7.3 Drawer Geometry, 100x Stress & Outside Click** | `stage73-probes-bc-h.ps1` | **PASS** | `dockH=60`, `drawerH=443.11px`, `clippedTop=false`, `clippedScroll=false`, `hideShow100Vis=True`, `activeContexts=1`, `errs=[]`, `orphans=0`. |
| **Stage 7.2.1 WebGL Context Loss & 30 Hz Stress** | `stage721-renderer-stress.ps1` | **PASS** | `cycles30Ms=27784`, `maxCtx=1`, `badFrames=0`, `lostLosses=1`, `restRestores=1`, `restActive=1`, `consoleErrors=[]`. |
| **Portable Release Packaging & Smoke Test** | `build-release.ps1` + `smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED`: clean shutdown restored taskbar (`abm=0`, `workArea=0,0,1920,1032`, `orphans=0`); `TerminateProcess` recovered in `141ms`. |
| **Multi-Monitor Interactive Suite** | `stage721-interactive-multimon.ps1` | **NOT TESTED** | Not rerun separately after Phase 2 shader/CSS edits (verified in Phase 1 prior to shader/CSS changes; zero monitor geometry or Win32 shell changes occurred in Phase 2). |
| **Watchdog Fail-Closed & Recovery Injection Suites** | `test-watchdog-failclosed.ps1`, `test-watchdog-recovery.ps1` | **NOT TESTED** | Not rerun separately in Phase 2 (`win32_shell.rs` & `taskbar_watchdog.rs` untouched; packaged clean shutdown + `TerminateProcess` smoke passed in `smoke-release.ps1`). |

---

## 2. Performance & GPU Resource Comparison (Before vs. After)

| Metric (measured during 120-frame continuous window drag behind dock) | Phase 1 Baseline | Phase 2 Material | Delta / Notes |
|---|---:|---:|---|
| Presentation pump rate (`dragHz`) | `142.3 Hz` (`1512` ticks) | `143.3 Hz` (`1528` ticks) | Preserved (`+1.0 Hz`) |
| Changed frames delivered (`changed`) | `356` (`22` skips) | `360` (`9` skips) | Stage 7.4 DXGI throughput intact |
| WebGL active context count (`activeContexts`) | `1` (`creations=2, disposals=1`) | `1` (`creations=2, disposals=1`) | Zero extra context creation or leak |
| FBO count / size (`fboW x fboH`) | `3` FBOs (`851x58`) | `3` FBOs (`851x58`) | Zero extra FBOs added |
| GPU elapsed (`EXT_disjoint_timer_query`, post-drag `gpuUs`) | `52 us` (steady sample `262 us`) | `53 us` (steady sample `67 us`) | `~1 us` within timer jitter; zero new passes |
| Frontend CPU `submitTotalUs` | `100 us` | `100 us` | Unchanged |
| Native capture latency (`captureUs`, `512x48`) | `2430 us` (`2.4 ms`) | `1381 us` (`1.4 ms`) | Stage 7.4 DXGI capture untouched |

*Timer note:* GPU timing uses asynchronous `EXT_disjoint_timer_query` (`pendingQueries` polling with `GPU_DISJOINT_EXT` check, `gpuTimerSupported=true`); values reflect completed async frames without synchronous pipeline stalls.

---

## 3. Remaining Known Limitations

1. **Multi-monitor & injection watchdogs:** `stage721-interactive-multimon.ps1` and the individual failure-injection suites (`test-watchdog-failclosed.ps1`, `test-watchdog-recovery.ps1`) were not re-executed specifically after the final Phase 2 shader/CSS edits (all native Rust Win32/watchdog code remained unchanged from verified Phase 1 and `smoke-release.ps1` passed on the final Phase 2 release binary).
2. **Canvas Fallback Feature Parity:** Canvas 2D fallback intentionally renders raster diffusion + CSS optical highlights without the WebGL shader's `tirGroove` / GLSL specular sweep when hardware WebGL is unavailable or forcibly disabled.
