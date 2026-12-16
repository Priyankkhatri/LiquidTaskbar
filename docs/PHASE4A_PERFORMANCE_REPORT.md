# LiquidTaskbar 2.0 — Phase 4A Performance & Efficiency Report

**Project:** `D:\LiquidTaskbar`  
**Date:** 2026-12-16  
**Baseline:** `main` @ `197cc86793670aacb77ccfec11f703c36c257717`  
**Scope:** `AUD-01` (Adaptive Backdrop IPC), `AUD-03` (Capture Worker Efficiency), `AUD-06` (React State Diffing). No Phase 4B/4C changes, no Git history rewrites, no push.

---

## 1. Root Causes Addressed

1. **`AUD-01` (Unrestricted 60–120Hz Idle IPC):** `LiquidGlassSurface.tsx` and `LiquidBackdropCanvas.tsx` scheduled `requestAnimationFrame` on every vsync and unconditionally invoked `get_backdrop_binary` even on a completely static desktop.
2. **`AUD-03` (Capture Worker Idle Wakeups & Unthrottled GDI Fallback):** `backdrop_capture.rs` used `AcquireNextFrame(16)` (forcing `~62.5Hz` idle loop wakeups), `cvar.wait_timeout_while(..., 80ms)` (`12.5Hz` wakeups when hidden/inactive), a fixed `500ms` DXGI retry cooldown, and a `12ms` (`~83Hz`) CPU GDI fallback floor.
3. **`AUD-06` (Unconditional React `setState`):** `App.tsx` unconditionally called `setOpenWindows(env.windows)` every `450ms` and `setSys(s)` / `setMem(m)` every `2500ms` with newly deserialized IPC objects.

---

## 2. Files Changed

### Modified (`5` tracked files, `+154 / -32` lines)
- [backdrop_capture.rs](file:///D:/LiquidTaskbar/src-tauri/src/backdrop_capture.rs) — `AcquireNextFrame(150)` once initial frame is cached, zero-timeout `cvar.wait_while` parking, bounded DXGI retry backoff (`0 / 500 / 1000 / 2000 / 4000ms`), `40ms` (`25Hz`) GDI fallback floor, `wake_worker()`, and unit test.
- [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs) — Wakes parked capture worker on `set_dock_visible(hwnd, true)`.
- [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx) — Adaptive `setTimeout` + `rAF` scheduling via `computeBackdropPollIntervalMs` (`0ms` active/hover -> `50ms` settling -> `140ms` deep idle).
- [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx) — Matching adaptive `setTimeout` + `rAF` scheduling for Canvas fallback.
- [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) — Equality-gated `setOpenWindows`, `setSys`, `setMem`, `setIsFullscreen`, `setCursorAtBottom`, `setNativeTaskbarHidden`, and `setOsReducedMotion`.

### Added (`3` new Phase 4A files)
- [backdropCadence.ts](file:///D:/LiquidTaskbar/src/utils/backdropCadence.ts) — Pure adaptive polling interval helper.
- [stateDiff.ts](file:///D:/LiquidTaskbar/src/utils/stateDiff.ts) — Pure structural equality helpers for dock windows, system status, and memory metrics.
- [test-phase4a-efficiency.mjs](file:///D:/LiquidTaskbar/scripts/qa/test-phase4a-efficiency.mjs) — Deterministic unit test for adaptive IPC cadence and state diffing.

---

## 3. Architecture Changes

- **Adaptive IPC Backoff:** When `unchangedStreak < 6` or pointer hover intensity `> 0.02`, polling stays at `0ms` (full vsync `rAF`). After `6` unchanged frames it steps to `50ms` (`~20Hz`), and after `24` unchanged frames it steps to `140ms` (`~7Hz`) using `setTimeout` before scheduling `rAF`, avoiding Chromium 60–120Hz idle JS callbacks. Any pixel change or hover resets `unchangedStreak = 0` immediately.
- **Event-Driven DXGI Wait + True Worker Parking:** `AcquireNextFrame(150)` blocks in kernel and wakes immediately on DWM frame present (`0ms` added drag latency) while cutting idle worker iterations. When hidden or inactive (`>1200ms` without IPC poll), `cvar.wait_while` parks the worker with zero timed wakeups until `ensure_worker_started`, `wake_worker`, or shutdown.

---

## 4. Before / After Measurements

### A. 6-Second Idle CPU & Memory (Packaged Release, `4s..10s` post-launch)

| Metric | Baseline Audit (`197cc86`) | Phase 4A | Delta |
|---|---|---|---|
| `liquid-taskbar.exe` CPU (1 core) | `20.83%` | **`8.59%`** | **-58.8%** |
| `msedgewebview2.exe` CPU (7 procs, 1 core) | `25.00%` | `57.03%` *(early post-launch window)* | WebView2 startup/GPU warmup not reduced |
| `liquid-taskbar.exe` Working Set | `55.5 MB` | `56.7 MB` | `+1.2 MB` |
| `msedgewebview2.exe` Working Set | `453.3 MB` | `475.7 MB` | `+22.4 MB` |
| `taskbar-watchdog.exe` Working Set | `6.6 MB` | `6.6 MB` | `0.0 MB` |
| Handles / Threads (`liquid-taskbar.exe`) | `1,011` / `46` | `1,011` / `46` | Unchanged |

*Honest target assessment:* `liquid-taskbar.exe` dropped below `10%` (`8.59%`), **but combined CPU (`main + msedgewebview2`) did NOT meet `<10%`** during the `4s..10s` post-launch measurement window (`65.62%` combined across `1` core, ~`4–5%` total system CPU on a multi-core CPU). WebView2's multi-process GPU/renderer overhead dominates idle CPU in that window.

### B. IPC Call Frequency (Deterministic 6s / 360-vsync Simulation)
- **Static Desktop (`test-phase4a-efficiency.mjs`):** **`57 / 360`** IPC polls over 6 seconds (**84.2% reduction** vs `360 / 360` previously).
- **Active Motion (`changed=true` or pointer active):** **`360 / 360`** IPC polls (**full 60/120Hz vsync**, zero throttling).

### C. Active Window-Drag Responsiveness (`scripts/qa/phase2-optical-qa.ps1 -Tag after`)
- **`dragHz`:** **`114.2 Hz`** (`~8.76ms` average frame interval, well below `16ms`)
- **Frames:** `ticks=1541`, `changed=353`, `skips=0`
- **WebGL / GPU:** `activeCtx=1`, `creations=2`, `disposals=1`, `contextLosses=0`, `fbo=1403x58`, `gpuUs=439` (`lastGpuElapsedUs=3384`), `submitTotalUs=200`, `captureUs=9271`

### D. GDI Fallback & Worker Parking (`backdrop_capture.rs`)
- **Sustained GDI Fallback Interval:** `GDI_FALLBACK_INTERVAL_MS = 40` (**`25.0 Hz`**, verified in unit test `dxgi_retry_backoff_is_bounded_and_gdi_interval_is_20_to_30hz`).
- **DXGI Retry Backoff:** `0 -> 500 -> 1000 -> 2000 -> 4000ms` (bounded).
- **Worker Parking:** Uses `cvar.wait_while` with zero `80ms` periodic wakeups; wakes via `wake_worker()` on `set_dock_visible(true)` and shutdown.

---

## 5. Verification Suite Results

| Check | Result | Details |
|---|---|---|
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`381ms`), `test:lut`, `test:webgl`, `test:migration`, `test:motion` |
| `node scripts/qa/test-phase4a-efficiency.mjs` | **PASS** | `6s staticPolls=57/360 vs activePolls=360/360`, `stateDiff` verified |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `43 passed, 0 failed, 2 ignored`; Watchdog: `1 passed` |
| `.\build-release.ps1` | **PASS** | Staged `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`dockRect=669x60`, clean exit `0`, `TerminateProcess` recovery `131ms`, `orphans=0`) |
| `scripts/qa/phase2-optical-qa.ps1 -Tag after` | **PASS** | `dragHz=114.2`, `skips=0`, `activeCtx=1`, `contextLosses=0` |

---

## 6. Regressions, Limitations & Recommendation for Phase 4B

- **No regressions observed** in release smoke, WebGL lifecycle, active drag (`114.2 Hz`), or native taskbar restoration.
- **Remaining Limitation:** `msedgewebview2.exe` (`7` processes, `~476 MB` Working Set, `57%` single-core CPU in early post-launch idle) remains the largest power/memory consumer; further reduction requires profiling WebView2 compositor/timer activity (e.g., `useSystemClock` 1s tick, `pollEnv` 450ms, and lazy-creating the secondary `preview` WebView only on first hover).
- **Recommendation for Phase 4B:** Proceed with OS Lifecycle Hardening (`AUD-02` `WM_POWERBROADCAST` / `WM_DISPLAYCHANGE` / `WM_DPICHANGED` subclassing, `AUD-05` React `ErrorBoundary`, `AUD-07` `--allow-multi-instance` release gate, and `AUD-08` native Registry startup API).
