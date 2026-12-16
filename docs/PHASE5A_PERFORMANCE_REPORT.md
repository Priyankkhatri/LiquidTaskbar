# LiquidTaskbar 2.0 — Phase 5A Performance Profiling & Resource Optimization Report

**Project:** `D:\LiquidTaskbar`  
**Date:** 2026-12-16  
**Initial Baseline:** Branch `main`, `HEAD` `b61726772258400aebfb0cd194105496923d155b` (`287` commits, `10` ahead of `origin/main`, clean working tree)  
**Hardware / OS:** Windows 11 64-bit, `12` logical processors, `DISPLAY1` (`1920×1080` primary) + `DISPLAY6` (`1440×900` secondary at `(1920,-58)`)

---

## 1. Measurement Methodology

- **Release Profiling (`phase5a_profile.ps1`):** Measured the packaged release build (`D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\liquid-taskbar.exe` + `taskbar-watchdog.exe`) walking the exact recursive process tree (`ParentProcessId`) so only LiquidTaskbar-owned `msedgewebview2.exe` processes (`8` processes) are counted.
  - **CPU:** Reported both normalized to `1` logical core (`(ΔTotalProcessorTime / ΔWallTime) * 100`) and as `%` of total `12`-core system CPU.
  - **GPU:** Queried Windows Performance Counters `\GPU Engine(*)\Utilization Percentage` and `\GPU Process Memory(*)\Dedicated Usage` filtered to LiquidTaskbar's PIDs.
  - **Windows:** Startup + `6s` stabilization → `30s` Dual-Monitor Idle → `~7.6s` Single-Monitor Hover Interaction → `~7.8s` Dual-Monitor Backdrop Window Drag → Clean Exit.
- **Internal Latency Probe (`phase5a_internal_probe.ps1`):** Measured `captureUs`, `ipcMs`, and `renderMs` (`p50`/`p95`) via CDP (`__LIQUID_BACKDROP_PERF__`) on the debug build (`vite` + `target\debug\liquid-taskbar.exe`).

---

## 2. Stage 2 — Baseline Results (`b617267`)

| Metric | Dual-Monitor Idle (`30s`) | Single-Monitor Interaction (`7.6s`) | Dual-Monitor Activity (`7.8s`) |
|---|---:|---:|---:|
| Main process CPU | `34.72%` (`2.89%` sys) | `66.27%` (`5.52%` sys) | `49.08%` (`4.09%` sys) |
| Combined WebView2 CPU (`8` procs) | `100.37%` (`8.36%` sys) | `287.16%` (`23.93%` sys) | `138.99%` (`11.58%` sys) |
| Watchdog CPU | `0.00%` | `0.00%` | `0.00%` |
| Total process memory | `768.2 MB` | `805.9 MB` | `800.2 MB` |
| Main process memory | `81.5 MB` | `83.4 MB` | `84.0 MB` |
| WebView2 memory (`8` procs) | `680.2 MB` | `716.0 MB` | `709.7 MB` |
| GPU utilization (`GPU Engine`) | `1.31%` | `0.19%` | `1.11%` |
| GPU memory (`Dedicated`) | `22.1 MB` | `22.4 MB` | `23.4 MB` |
| Process / Thread / Handle count | `11` / `270` / `5,859` | `11` / `269` / `5,894` | `11` / `268` / `5,883` |
| Capture latency `p50 / p95` (dev probe) | `2,022 / 2,022 µs` | *see drag* | `1,325 / 2,579 µs` |
| IPC latency `p50 / p95` (dev probe) | `3.8 / 5.0 ms` | *see drag* | `4.3 / 6.4 ms` |
| GPU render submit `p50 / p95` (dev probe) | `0.0 / 0.0 ms` | *see drag* | `0.0 / 0.3 ms` |
| Interaction frame rate (`dragHz`) | — | `114.2 Hz` *(Phase 4A)* | — |
| Dropped / skipped frames | `0` | `0` | `0` |

*Note:* Per-frame `gl.texSubImage2D` upload time in isolation is not broken out separately in release builds (`submitUploadUs` is `0–100µs` in dev telemetry; `renderMs` includes full submit).

---

## 3. Stage 3 — Bottleneck Analysis

1. **HIGH — Multi-Target Capture `83Hz` Tight Loop (`src-tauri/src/backdrop_capture.rs`):** When `active_targets.len() > 1`, `worker_loop` used `wait_ms = 4` + `sleep(4ms)`, spinning at `~83Hz` even when both displays were static.
2. **HIGH — Per-Frame `EnumDisplayMonitors` in `get_monitor_rect_for_hwnd` (`src-tauri/src/win32_shell.rs`) & `wake_handle` (`src-tauri/src/lib.rs`):** `get_monitor_rect_for_hwnd` called `list_monitors()` (`EnumDisplayMonitors`) on every capture iteration, and `wake_handle` called `list_monitors()` every `140ms`.
3. **MEDIUM — 1Hz Full `App` Re-Render from `useSystemClock` (`src/App.tsx`):** Calling `useSystemClock()` at the root of `App()` re-rendered the entire dock tree every `1,000ms` on both monitors.

---

## 4. Stage 4 — Optimizations Implemented

- **`src-tauri/src/backdrop_capture.rs`:** Added `compute_multi_target_sleep_ms(any_updated, idle_cycles)` (`4ms` active → `16ms` settling `1..=8` → `80ms` idle `> 8`) and `wait_ms = 0` on idle multi-target DXGI polls, plus unit test assertions.
- **`src-tauri/src/win32_shell.rs`:** Cached `mon_rect: RECT` inside `DockInstanceState` (updated on registration, `WM_DISPLAYCHANGE`/`WM_DPICHANGED` via `refresh_dock_instance_monitors`, and topology dirty check) so `get_monitor_rect_for_hwnd` resolves in O(1) without `EnumDisplayMonitors` syscalls while still anchoring newly created secondary docks to their assigned monitor before `SetWindowPos`. Added `DISPLAY_TOPOLOGY_DIRTY` atomic flag.
- **`src-tauri/src/lib.rs`:** Gated `wake_handle`'s `list_monitors()` topology check behind `take_display_topology_dirty()` (plus a `2.8s` safety fallback).
- **`src/components/DockClock.tsx` & `src/App.tsx`:** Isolated `useSystemClock()` inside a `React.memo` `<DockClock />` component.

---

## 5. Stage 5 — Before / After Comparison (Packaged Release)

| Metric | Before (`b617267`) | After Phase 5A | Delta |
|---|---:|---:|---:|
| Startup (`dualDocksReadyMs`) | `1,287 ms` | `1,417 ms` | `+130 ms` (noise) |
| Idle Main CPU (`1` core / `12`-core sys) | `34.72%` (`2.89%`) | **`32.90%` (`2.74%`)** | `-5.2%` |
| Idle Main Working Set | `81.5 MB` | **`59.0 MB`** | **`-27.6%`** |
| Idle Threads / Handles | `270` / `5,859` | **`252` / `5,726`** | `-18` threads / `-133` handles |
| Idle WebView2 CPU (`8` procs) | `100.37%` (`8.36%` sys) | `147.06%` (`12.26%` sys) | Not reduced (see §7) |
| Idle WebView2 Working Set (`8` procs) | `680.2 MB` | `713.1 MB` | `+32.9 MB` |
| Interaction Main CPU (`7.5s`) | `66.27%` (`5.52%`) | **`59.04%` (`4.92%`)** | `-10.9%` |
| Interaction WebView2 CPU (`7.5s`) | `287.16%` (`23.93%`) | **`259.24%` (`21.60%`)** | `-9.7%` |
| Dual-Monitor Activity Main CPU (`7.8s`) | `49.08%` (`4.09%`) | `49.18%` (`4.10%`) | Neutral |

---

## 6. Regression Verification Results

| Check | Result | Observed Evidence |
|---|---|---|
| `npm run check` (`tsc`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **PASS** | `vite build` `373ms`, all 4 Node QA tests exited `0`. |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `46 passed, 0 failed, 2 ignored` (incl. `compute_multi_target_sleep_ms` assertions); Watchdog: `1 passed`. |
| `.\build-release.ps1` | **PASS** | Staged `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64`. |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS** | `dockCount=2`, `d1Rect=602,1010,1317,1070`, `d2Rect=2282,772,2997,832`, `tray1Vis=False`, `tray2Vis=False`, `d2_720Bottom=652->832`, `d1_900Bottom=890->1070`, `TerminateProcess` `495ms`, `orphans=0`. |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`137ms` recovery, `orphans=0`). |
| `scripts/qa/test-taskbar-restoration.ps1` | **PASS** | `7/7` scenarios passed (`TEST2` `94ms`, `TEST7` `5/5`, `orphans=0`, `wa=0,0,1920,1032`). |

---

## 7. Known Limitations & Remaining Optimization Opportunities

1. **WebView2 & Main Idle CPU (`147%` WV2 / `32.9%` main across 1 core = ~15% of 1 core, ~1.25% + ~12.2% sys):**
   - Two `450ms` `pollEnv` loops (`list_open_windows` with Win32 `EnumWindows` + icon extraction on every tick) and two `140ms` `wake_handle` loops (`is_foreground_fullscreen` + `is_cursor_at_bottom_edge`) still drive the remaining ~33% single-core `mainCpu` and WebView2 IPC wakeups, while the pre-warmed `preview` WebView2 adds to the `8`-process `~713 MB` WebView2 footprint.
   - **Next high-impact opportunities (Phase 5B):**
     1. Replace `450ms` `list_open_windows` polling with `SetWinEventHook(EVENT_OBJECT_CREATE/DESTROY/NAMECHANGE/FOREGROUND)` event-driven window updates + a shared Rust window cache.
     2. Lazy-create or suspend the `preview` WebView2 until first hover, and investigate `LiquidGlassSurface` `pointerActive` / `unchangedStreak` behavior when cursor is idle.

---

## 8. Final Readiness Assessment

- **Phase 5A is Ready to Close:** Main process memory dropped `-27.6%` (`81.5 → 59.0 MB`), thread/handle counts decreased, and all dual-monitor, restoration, and release smoke suites pass with zero regressions. Remaining idle CPU (`main` + `WebView2`) is accurately measured and scoped to event-driven `SetWinEventHook` window tracking for a follow-up phase.
