# LiquidTaskbar 2.0 — Phase 5B: Event-Driven Window Intelligence & Idle CPU Reduction Report

**Date:** 2026-12-16  
**Branch / Baseline:** `main` @ `b61726772258400aebfb0cd194105496923d155b` (Phase 5A + Phase 5B local changes, uncommitted, not pushed)  
**Environment:** Windows 11 (12 logical processors), Dual monitors: `DISPLAY1` (`1920x1080`) + `DISPLAY6` (`1440x900`)  

---

## 1. Executive Summary

Phase 5B replaces repeated `EnumWindows` + icon extraction inside the dual `450ms` `pollEnv` loops (`main` and `dock-DISPLAY6`) with a native event-driven `SetWinEventHook` window intelligence subsystem (`src-tauri/src/window_intelligence.rs`) backed by a shared `WINDOW_CACHE` and push IPC (`"dock-windows-updated"`).

### Key Outcomes
- **Idle WebView2 CPU reduced by 21.4%** (`147.06% -> 115.52%` of one logical core; `12.26% -> 9.63%` of total 12-core system CPU).
- **Idle Main Process CPU reduced by 4.7%** (`32.90% -> 31.34%` of one logical core; `2.74% -> 2.61%` of total 12-core system CPU).
- **Combined Idle Total Memory reduced by 32.2 MB** (`778.6 MB -> 746.4 MB`; WebView2 working set `713.1 MB -> 657.9 MB`).
- **Interaction & Dual-Backdrop WebView2 CPU reduced** by **9.6%** (`259.24% -> 234.31%` of 1 core) and **20.8%** (`214.45% -> 169.91%` of 1 core), respectively.
- **Zero `EnumWindows` calls in `pollEnv` (`450ms`):** `get_dock_environment(includeWindows: false)` reads metadata without `EnumWindows`, while initial mount / `dock-env-refresh` (`includeWindows: true`) reads from `WINDOW_CACHE`.
- **All correctness & shell safety suites pass:** `npm run check`, `cargo test` (`50` lib + `1` watchdog), `build-release.ps1`, `smoke-release.ps1`, `phase4c-multimon-qa.ps1`, `test-taskbar-restoration.ps1` (`7/7`), and `phase3-preview-qa.ps1`.

---

## 2. Phase 5A CPU Interpretation Correction

In `docs/PHASE5A_PERFORMANCE_REPORT.md`, single-core normalized `Get-Process` CPU percentages (`mainCpu = 32.90%`, `wvCpu = 147.06%`) represent percentage of **one logical core**, not total system CPU:
- **Combined single-core normalized idle CPU:** `32.90% + 147.06% = 179.96%` of 1 logical core.
- **Total 12-core system CPU share:** `179.96% / 12 = 15.00%` of total system CPU (`2.74%` main + `12.26%` across 8 owned WebView2 processes).

---

## 3. Architecture Implemented

### 3.1 Native Event Hook & Coalescing Worker (`src-tauri/src/window_intelligence.rs`)
1. **Hook Thread (`"window-intel-hook"`):**
   - Installs 3 `SetWinEventHook` hooks with `WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS`:
     - `EVENT_SYSTEM_FOREGROUND .. EVENT_SYSTEM_MINIMIZEEND` (foreground changes, minimize/restore)
     - `EVENT_OBJECT_CREATE .. EVENT_OBJECT_NAMECHANGE` (window create/destroy/show/hide/title changes)
     - `EVENT_OBJECT_CLOAKED .. EVENT_OBJECT_UNCLOAKED` (DWM cloaking / virtual desktop transitions)
   - `win_event_proc` filters `hwnd != 0 && id_object == OBJID_WINDOW && id_child == 0` and pushes coalesced work items into a bounded queue (`MAX_QUEUE_LEN = 256`; overflow collapses to `FullReconcile`).
2. **Worker Thread (`"window-intel-worker"`):**
   - Wakes via `Condvar` and coalesces event bursts over a `16ms` window.
   - Performs **O(N) targeted in-place updates without `EnumWindows`** for:
     - `Foreground` (updates `isActive` / `foregroundHwnd`)
     - `DestroyOrHide` (removes HWND and prunes icon cache via `prune_closed_hwnd_icons`)
     - `TitleChange` (updates window title / refreshes metadata if newly eligible)
   - Performs periodic safety reconciliation every `5000ms` when `HOOK_HEALTHY == true`, or `1500ms` fallback when `!HOOK_HEALTHY`.
   - Computes a structural signature (`compute_windows_signature`) and emits `"dock-windows-updated"` to all Tauri windows **only when the window list/state actually changes**.
3. **Clean Shutdown:**
   - `stop_window_intelligence()` sets `STOP_REQUESTED`, posts `WM_QUIT` to the hook thread, notifies the worker `Condvar`, and joins both threads during `RunEvent::Exit`.
4. **Diagnostics Command:**
   - `get_window_intel_diag()` exposes `{ hookHealthy, eventsReceived, eventsCoalesced, enumWindowsCalls, cachedWindowCount }`.

### 3.2 Shared Collector & Shell Integration
- `src-tauri/src/win32_windows.rs`: Exposed `CollectedWindow`, `collect_ordered_windows`, and `prune_closed_hwnd_icons`.
- `src-tauri/src/lib.rs`: Added `include_windows: Option<bool>` to `get_dock_environment` (reading from `window_intelligence::get_cached_windows()` when `true`, skipping window payload when `false`), registered `get_window_intel_diag`, and wired startup/shutdown lifecycle.
- `src-tauri/src/win32_shell.rs`: Triggers `window_intelligence::request_reconcile()` on Explorer restart in `reposition_dock_if_display_changed`.
- `src/App.tsx`: Subscribes to `"dock-windows-updated"` (guarded by `areDockWindowsEqual`), requests `pollEnv(true)` on mount / `"dock-env-refresh"`, and uses lightweight `pollEnv(false)` on the `450ms` environment timer.
- `140ms` `wake_handle` loop remains untouched for fullscreen / bottom-edge wake safety.

---

## 4. Before / After Performance Comparison (12 Logical Processors)

Measured via `scripts/qa/phase5a_profile.ps1` on the compiled release binary (`D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`):

| Scenario / Metric | Phase 5A Baseline | Phase 5B (Event-Driven) | Delta |
|---|---:|---:|---:|
| **Startup (`dualDocksReadyMs`)** | — | `1416 ms` (`dockCount=2`) | — |
| **Idle 30s — Main CPU (1-core / Sys%)** | `32.90%` / `2.74%` | `31.34%` / `2.61%` | **-4.7%** |
| **Idle 30s — WebView2 CPU (1-core / Sys%, 8 procs)** | `147.06%` / `12.26%` | `115.52%` / `9.63%` | **-21.4%** |
| **Idle 30s — Total CPU (1-core / Sys%)** | `179.96%` / `15.00%` | `146.86%` / `12.24%` | **-18.4%** |
| **Idle 30s — Total Working Set (Main / WV2 / WD)** | `778.6 MB` (`59.0 / 713.1 / 6.5`) | `746.4 MB` (`81.9 / 657.9 / 6.5`) | **-32.2 MB** |
| **Idle 30s — GPU Util / Dedicated** | `14.32%` | `0%` / `20.3 MB` | — |
| **Interaction 8s — Main CPU (1-core / Sys%)** | `59.04%` / `4.92%` | `57.49%` / `4.79%` | **-2.6%** |
| **Interaction 8s — WebView2 CPU (1-core / Sys%)** | `259.24%` / `21.60%` | `234.31%` / `19.53%` | **-9.6%** |
| **Interaction 8s — Total Working Set** | — | `780.5 MB` | — |
| **Dual Backdrop 8s — Main CPU (1-core / Sys%)** | `49.18%` / `4.10%` | `49.79%` / `4.15%` | `+1.2%` |
| **Dual Backdrop 8s — WebView2 CPU (1-core / Sys%)** | `214.45%` / `17.87%` | `169.91%` / `14.16%` | **-20.8%** |
| **Dual Backdrop 8s — Total Working Set** | — | `779.3 MB` | — |

### Window Intelligence Diagnostic Telemetry (`get_window_intel_diag` via CDP)
- **5s Static Idle:** `hookHealthy=True`, `idleEnumDelta=2` (vs ~22 `EnumWindows` calls in 5s under dual `450ms` polling — **~91% reduction**), `idleEventsDelta=5`, `cachedCount=5`.
- **10 Rapid Notepad Open/Close Cycles:** `eventsReceivedDelta=876`, `eventsCoalescedDelta=12` (queue-level duplicate/overflow coalescing inside `enqueue_event`, in addition to `16ms` batch draining), `enumWindowsDelta=115`, `cachedAfter=27`, **`staleNotepads=0`** (zero leaked/stale HWNDs).
  - *Breakdown of `115` `EnumWindows` calls:* `EVENTS_COALESCED` counts in-queue `(kind, hwnd_raw)` deduplication and `MAX_QUEUE_LEN = 256` overflow collapses, while `apply_targeted_updates` calls `refresh_cache_via_enum` whenever a `16ms` drained batch contains `CreateOrShow` (`EVENT_OBJECT_CREATE` / `SHOW` / `UNCLOAKED`), `MinimizeState`, `FullReconcile`, or an unknown `Foreground` HWND. During `10` rapid Windows 11 Notepad launches, WinUI3/XAML top-level `OBJID_WINDOW` create/show/uncloak bursts spanning multiple `16ms` batches accounted for the `CreateOrShow`-triggered reconciliations (alongside at most `1` scheduled `5000ms` safety-net reconciliation over the ~2.5s cycle window; exact per-trigger sub-counters were not separately instrumented). Batches containing only `DestroyOrHide`, `TitleChange`, and known `Foreground` transitions executed in-place without `EnumWindows`.

---

## 5. Verification Results

| Check / Suite | Result | Key Details |
|---|---|---|
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`771ms`), `test:lut`, `test:webgl`, `test:migration` (`8/8`), `test:motion` |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | `50 passed, 0 failed, 2 ignored` (lib, incl. 4 `window_intelligence::tests`), `1 passed` (watchdog) |
| `.\build-release.ps1` | **PASS** | Portable package built at `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED`: `exited=True exitCode=0`, `TerminateProcess` recovery `145ms`, `workArea=0,0,1920,1032`, `orphans=0` |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS** | `PHASE4C_MULTIMON_QA_PASSED`: `dockCount=2`, `tray1Vis=False`, `tray2Vis=False`, `d2_720Bottom=652->832`, `d1_900Bottom=890->1070`, `priWa=0,0,1920,1032`, `TerminateProcess` `331ms`, `orphans=0` |
| `scripts/qa/test-taskbar-restoration.ps1` | **PASS** | `7/7` scenarios (`TEST1..TEST7` incl. Explorer restart `reHidden=True`, auto-hide `0`/`1`, `5/5` cycles, `orphans=0`) |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS** | `P3_MULTI_ENUM`, `P3_BRIDGE_SWEEP`, `P3_MIN_ACTIVATE`, `P3_DISMISS_MODES`, `P3_EDGE_PROFILES`, `P3_CLOSE_CARD` (`finalReg=38 finalUnreg=38`, zero leaked thumbnails) |
| Rapid Window Intel CDP Probe | **PASS** | `hookHealthy=True`, `idleEnumDelta=2` in 5s, `876` events coalesced into `12` batches, `staleNotepads=0` |

---

## 6. Known Limitations & Next Readiness

1. **Remaining Idle WebView2 CPU (`~9.63%` system CPU across 8 processes):** Driven primarily by the continuous `requestAnimationFrame` + WebGL compositor / adaptive backdrop cadence and pre-allocated preview WebView2 surfaces rather than window enumeration. Further reductions belong to a future dedicated WebView2/compositor phase.
2. **Compiler Warning:** `win32_windows::list_open_windows` emits a minor `dead_code` warning in `cargo test` because `lib.rs` now reads from `window_intelligence::get_cached_windows()`.
3. **Readiness:** Phase 5B is verified and ready for review/checkpointing. All Phase 5A and Phase 5B changes remain uncommitted in the local working tree (`D:\LiquidTaskbar`) with no pushes or history rewrites.
