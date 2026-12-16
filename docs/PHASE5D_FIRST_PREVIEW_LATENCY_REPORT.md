# LiquidTaskbar 2.0 — Phase 5D: First-Preview Latency Optimization Report

**Date:** 2026-12-16  
**Initial Git Baseline:** Branch `main`, `HEAD` `5ff1a36fd53ee94f6a4a0105f1072c0e8679963d` (`298` commits, `21` ahead / `0` behind `origin/main`, clean working tree)  
**Environment:** Windows 11 64-bit, `12` logical processors, Dual monitors: `DISPLAY1` (`1920x1080`) + `DISPLAY6` (`1440x900`)  
**Push Policy:** Local working tree only — not pushed, no history rewrites.

---

## 1. Stage 0 & Stage 1 — Initialization Timeline & Root-Cause Findings

Using monotonic `std::time::Instant` instrumentation (`dwm_preview::mark_preview_stage` / `get_preview_latency_diag`), we decomposed first-preview latency across 9 stages (`hover_eligible -> dwell_complete -> create_request -> native_build_start -> native_build_done -> window_shown -> react_ready -> session_consumed -> dwm_registered`):

1. **Ordering Race Discovered in Phase 5C:** Initially, `usePreviewStateMachine.ts` called `cache_preview_session` concurrently with `emitTo` *after* `position_and_show_preview_window`. When a lazy-created `PreviewWindowApp` mounted before `cache_preview_session` landed, `get_latest_preview_session()` returned `null`, causing missed/delayed first-hover renders (`Run 2: 3329.99 ms`, `Runs 3-5: null`).
2. **Stage Decomposition (Strategy A — Ordering Fixed, No Prewarming, N=3 completed runs out of 5):**
   - `hover_eligible -> dwell_complete` (`HOVER_ACTIVATION_DELAY_MS`): `302.2–305.1 ms`
   - `dwell_complete -> create_request`: `21.2–29.8 ms`
   - `native_build_start -> native_build_done` (`WebviewWindowBuilder::build`): `99.2–120.8 ms`
   - `native_build_done -> window_shown`: `10.7–11.9 ms`
   - `window_shown -> react_ready` (WebView2 navigation + React hydration): `49.0–58.8 ms`
   - `react_ready -> dwm_registered`: `40.1–59.3 ms`
   - **Total (`hover_eligible -> dwm_registered`):** `533.84 ms` (Run 2), `566.25 ms` (Run 4), `568.05 ms` (Run 1) — `228.73–264.02 ms` post-dwell.
3. **Focus/MouseLeave Side Effect During Prewarm:** When `ensure_preview_window` built `"preview"` during the `300 ms` dwell without `.focused(false)`, `main` dock lost hover and cancelled `openTimerRef` on `5/5` runs. Adding `.focused(false)` eliminated the hover cancellation (`5/5` runs succeeded).

---

## 2. Stage 2 — Prewarming Strategy Comparison

| Strategy | Startup Memory Impact | Pre-Hover Idle Procs | First-Preview Latency | Trade-off / Verdict |
|---|---|---|---|---|
| **A. No Prewarming (Ordering Fixed)** | Zero (`490–514 MB` WV2 WS) | `7` | `533.8–568.1 ms` | Leaves `~110 ms` native build on critical path |
| **B. Background Init After Startup** | **Undoes Phase 5C** (`+50–75 MB` WV2 WS) | `8` | `~350 ms` | Rejected (spawns 3rd renderer even if never hovered) |
| **C. Interaction-Triggered Prewarming** | **Zero** (`490.3 MB` WV2 WS) | **`7`** (`8` only on dock icon hover) | **`401.6–468.8 ms`** (p50 `440.9 ms`) | **Selected** (hides native build inside 300ms hover dwell) |
| **D. Lightweight Native-Only Prep** | Minimal | `7` | `~530+ ms` | Negligible benefit (`dwm_preview` host is `<5 ms`) |

---

## 3. Stage 3 — Selected Implementation (Strategy C)

1. **`src-tauri/src/lib.rs`:**
   - Added `.focused(false)` to `ensure_preview_window` so creating `"preview"` during hover dwell never steals focus or cancels `openTimerRef`.
   - Added `#[tauri::command] async fn prewarm_preview_window(app)` running `ensure_preview_window` on `spawn_blocking` (reusing `PREVIEW_CREATE_LOCK` and `is_shutdown_in_progress()`).
   - Registered `mark_preview_stage` and `get_preview_latency_diag` commands.
2. **`src-tauri/src/dwm_preview.rs`:**
   - Added monotonic `LatencyTraceState` (`mark_preview_stage`, `get_preview_latency_diag`), recording `dwm_registered` once `DwmRegisterThumbnail` + `DwmUpdateThumbnailProperties` succeed.
3. **`src/motion/usePreviewStateMachine.ts`:**
   - Calls `cache_preview_session` *before* `position_and_show_preview_window` so `PreviewWindowApp` always finds the active session on mount.
   - Fires `prewarm_preview_window` once when `onHoverAppIcon` starts the `300 ms` `HOVER_ACTIVATION_DELAY_MS` dwell.
4. **`scripts/qa/phase3-preview-qa.ps1`:**
   - Added `scrollIntoView({ inline: 'center', block: 'nearest' })` in `Get-LiveIcon` when the dock overflows horizontally (`>1920px`).

---

## 4. Stage 4 — Before / After Comparison (Release Build)

### A. Five Fresh-Launch First-Preview Measurements (`phase5d_stage1_measure.ps1`, N=5)
*(Note: With N=5 samples, p50 is the 3rd sorted value and p95 is reported as the sample maximum `468.76 ms`.)*

| Run | `hover -> dwm_registered` | `dwell -> dwm_registered` | `subsequent` | Pre-Hover WV2 Procs / WS | Post-Hover WV2 Procs / WS |
|---:|---:|---:|---:|---|---|
| 1 | `424.17 ms` | `120.92 ms` | `336 ms` | `7` / `520.2 MB` | `8` / `694.8 MB` |
| 2 | `463.78 ms` | `162.27 ms` | `338 ms` | `7` / `524.6 MB` | `8` / `702.7 MB` |
| 3 | `440.90 ms` | `140.70 ms` | `360 ms` | `7` / `520.3 MB` | `8` / `700.1 MB` |
| 4 | `401.56 ms` | `100.02 ms` | `2011 ms` *(re-dwell)* | `7` / `512.2 MB` | `8` / `702.7 MB` |
| 5 | `468.76 ms` | `164.91 ms` | `351 ms` | `7` / `521.9 MB` | `8` / `709.8 MB` |
| **Summary** | **p50: `440.90 ms`, max: `468.76 ms`** | **p50: `140.70 ms`** | **median: `351 ms`** | **`7` / `~520 MB`** | **`8` / `~702 MB`** |

### B. Apples-to-Apples Release Profile (`phase5c_baseline_profile.ps1`)

| Metric | Phase 5C | Phase 5D | Delta |
|---|---:|---:|---:|
| **Startup time (`dualDocksMs`)** | `1180 ms` | `1010 ms` | **-170 ms (-14.4%)** |
| **Startup WebView2 working set** | `512.5 MB` | `490.3 MB` | **-22.2 MB (-4.3%)** |
| **Pre-hover total startup memory** | `598.8 MB` | `575.4 MB` | **-23.4 MB (-3.9%)** |
| **First-preview latency (UIA visible)** | `1315 ms` | **`556 ms`** | **-759 ms (-57.7%)** |
| **First-preview latency (internal `dwm_registered`, N=5 p50)** | — | **`440.90 ms`** | Matches/beats pre-5C `454 ms` |
| **Subsequent-preview latency** | `344 ms` | `450 ms` (`336–360 ms` in 5-run) | Warm retention fast path |
| **WebView2 process count (startup / post-hover)** | `7` / `8` | **`7` / `8`** | Startup savings preserved |
| **Idle CPU (Main / WV2, 1-core)** | `15.52%` / `123.85%` | `15.87%` / `105.54%` | Main `+2.3%`, WV2 `-14.8%` |
| **Memory after preview (`PREVIEW_HIDDEN_15S`)** | `822.0 MB` | `843.4 MB` | `+21.4 MB` |
| **GPU dedicated memory (startup / idle)** | `31.4 MB` / `30.9 MB` | `40.8 MB` / `41.3 MB` | `+9.4 MB` / `+10.4 MB` |
| **DWM registrations / unregistrations (`phase3-preview-qa`)** | `40 / 40` | **`36 / 36`** (`finalActive=0`) | Zero leaked thumbnails |

---

## 5. Stage 5 — Regression Verification Results

| Check / Suite | Result | Observed Evidence |
|---|---|---|
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`353ms`), `test:lut`, `test:webgl`, `test:migration` (`8/8`), `test:motion` |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `50 passed, 0 failed, 2 ignored`; Watchdog: `1 passed` |
| `.\build-release.ps1` | **PASS** | `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`exitCode=0`, `TerminateProcess` `146ms`, `orphans=0`) |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS** | `prevVis=True`, `insideStayedOpen=True`, `escBefore=True escAfter=False`, `outBefore=True outAfter=False`, `closedWinGone=True siblingAlive=True`, `finalActive=0 finalReg=36 finalUnreg=36` |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS** | `PHASE4C_MULTIMON_QA_PASSED` (`dockCount=2`, `tray1Vis=False`, `tray2Vis=False`, `TerminateProcess` `554ms`, `orphans=0`) |
| `scripts/qa/test-taskbar-restoration.ps1` | **PASS** | `7/7` scenarios (`TEST1..TEST7`, `TEST2` `59ms`, `TEST5` `reHidden=True`, `TEST7` `5/5`, `orphans=0`) |

---

## 6. Remaining Limitations & Readiness Assessment

1. **Sample Size:** Five fresh-launch latency samples characterize typical behavior (`401.56–468.76 ms`), not a long-tail p99 distribution.
2. **GPU Dedicated Memory:** Startup/idle GPU dedicated memory measured `~40.8–41.3 MB` vs `~30.9–31.4 MB` in Phase 5C.
3. **Readiness:** Phase 5D successfully restores first-preview responsiveness (`440.90 ms` p50 `dwm_registered`, `556 ms` UIA visible vs `1315 ms` in Phase 5C) while preserving Phase 5C's `7`-process startup/pre-hover memory footprint (`490.3 MB` WV2 WS, `575.4 MB` total WS). Ready for checkpointing.
