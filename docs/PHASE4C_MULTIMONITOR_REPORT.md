# LiquidTaskbar 2.0 — Phase 4C Multi-Monitor Dock Architecture Report

**Project:** `D:\LiquidTaskbar`  
**Date:** 2026-12-16  
**Baseline:** `main` @ `90787455875fd42a20fd485202196d95580915eb`  
**Hardware:** `DISPLAY1` (`1920×1080` primary) + `DISPLAY6` (`1440×900` secondary), Windows 11 64-bit

---

## 1. Architecture & Monitor Identity Strategy

1. **Stable Monitor Identity (`MonitorSummary` in `src-tauri/src/win32_shell.rs`):**
   - `list_monitors()` uses `MONITORINFOEXW` to collect each display's stable Win32 device name (`\\.\DISPLAY1`, `\\.\DISPLAY6`), monitor bounds (`rcMonitor`), work area (`rcWork`), `is_primary`, and deterministic Tauri window label (`"main"` for primary; `"dock-<sanitized_device>"`, e.g. `"dock-DISPLAY6"`, for secondary displays).
2. **Per-Monitor Dock Registry (`DOCK_INSTANCES`):**
   - Replaced single-dock assumptions with `DOCK_INSTANCES: Mutex<HashMap<isize, DockInstanceState>>` keyed by each dock's `HWND`, storing `label`, `device_name`, `is_primary`, `appbar_registered`, and `last_layout`.
   - Each dock positions on its own monitor via `get_monitor_rect_for_hwnd(hwnd)` (`MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)`).
3. **Window-Scoped Tauri IPC (`src-tauri/src/lib.rs`):**
   - Commands (`configure_dock`, `set_dock_visible`, `get_dock_environment`, `get_backdrop_binary`, `get_backdrop_sample`, `position_and_show_preview_window`, `show_dock_tooltip`) accept `window: tauri::WebviewWindow` so both `"main"` and `"dock-*"` route to their own `HWND` and monitor automatically.
   - Added `"dock-*"` to [default.json](file:///D:/LiquidTaskbar/src-tauri/capabilities/default.json).

---

## 2. Native Shell, AppBar/Work-Area & Watchdog Integration

- **Windows Work-Area Semantics:** `SPI_GETWORKAREA` only queries the primary monitor, whereas `GetMonitorInfoW(hmon, &mut mi)` reads per-monitor `rcWork`, and `SPI_SETWORKAREA` with `pvParam = &mon_rect` updates the work area of the monitor containing that rect. `SHAppBarMessage(ABM_NEW / ABM_QUERYPOS / ABM_SETPOS)` reserves per-HWND AppBar edges independently.
- **Fail-Closed Hiding:** `set_native_taskbar_visible(false)` starts and handshakes `taskbar-watchdog.exe` (passing `--work-area` for primary and repeatable `--extra-work-area L,T,R,B` for secondary displays) before hiding `Shell_TrayWnd`. Secondary `Shell_SecondaryTrayWnd` windows are only hidden via `set_secondary_taskbar_visible_for_monitor(...)` **after** the replacement `"dock-*"` `WebviewWindow` is built, styled, and registered, and only if `is_native_taskbar_hidden()` is true.
- **Shutdown & Crash Recovery:** `restore_shell_on_termination()` unregisters AppBars across all `DOCK_INSTANCES`, restores all `Shell_TrayWnd` + `Shell_SecondaryTrayWnd` windows, and restores `SAVED_WORK_AREA` + `SECONDARY_WORK_AREAS`. `taskbar-watchdog.exe` restores all trays (`EnumWindows`) and all `--work-area` / `--extra-work-area` rects on forced termination.
- **Lock-Free Outside-Click Hook (`src-tauri/src/win32_windows.rs`):** Expanded to `DOCK_HOOK_SLOTS` (`4` lock-free atomic slots) so clicks on any monitor's dock do not trigger false outside-click dismissals.

---

## 3. Per-Monitor Lifecycle & Resource Ownership

- **Dynamic Reconciliation (`reconcile_secondary_docks` in `lib.rs`):** Creates secondary `"dock-*"` `WebviewWindow`s at startup and when `list_monitors()` topology changes; closes orphaned `"dock-*"` windows and restores their native taskbar/work area when a display disconnects.
- **Hybrid Single-Worker Backdrop Capture (`src-tauri/src/backdrop_capture.rs`):** Uses **one** shared `backdrop-capture` worker thread managing `target_slots: HashMap<isize, TargetCaptureSlot>` and `dxgi_by_mon: HashMap<(i32,i32,i32,i32), DxgiCapturer>`. Each monitor keeps its own cached `IDXGIOutputDuplication` without spawning extra capture threads.
- **Frontend Sync (`src/hooks/usePersistentState.ts`, `src/App.tsx`):** Added `storage` event synchronization so theme and pinned-app changes propagate across all dock windows; secondary docks (`?window=dock`) skip redundant global `set_native_taskbar_hidden` / `set_exclude_from_capture` calls.

---

## 4. QA Closure: Original Failures, Root Causes & Test-Harness Fixes

1. **`phase3-preview-qa.ps1` (`Expected QA Dummy window on dock`):**
   - **Root Cause:** Two test-harness issues: (a) `target\debug\liquid-taskbar.exe` had not been rebuilt after Phase 4C changes, and (b) `phase3-preview-qa.ps1` used a fixed `1300ms` sleep after spawning `qa_dummy_app.exe` instead of polling for `.dock-icon-btn` enumeration.
   - **Fix:** Rebuilt debug binary (`cargo build`) and replaced the fixed sleep with a bounded `5000ms` poll loop in [phase3-preview-qa.ps1](file:///D:/LiquidTaskbar/scripts/qa/phase3-preview-qa.ps1). **Zero application code changes were needed.**
2. **`test-taskbar-restoration.ps1` (`secActiveVis=True`):**
   - **Root Cause:** Test 3 previously asserted `Shell_SecondaryTrayWnd` stayed visible (pre-4C behavior).
   - **Fix:** Updated [test-taskbar-restoration.ps1](file:///D:/LiquidTaskbar/scripts/qa/test-taskbar-restoration.ps1) to assert `priActiveVis=False` and `secActiveVis=False` while both Phase 4C docks are active, and `priVis=True`, `secVis=True`, and `secWork=1920,-58,3360,794` restored after both normal exit and forced termination.
3. **`phase4c-multimon-qa.ps1` (`chg=0/0`):**
   - **Root Cause:** `chg=0/0` printed the Win32 `ChangeDisplaySettingsEx` return code (`0 == DISP_CHANGE_SUCCESSFUL`), which was ambiguous, and `[System.Windows.Forms.Screen]::AllScreens` cached stale bounds after mode switches.
   - **Fix:** Updated [phase4c-multimon-qa.ps1](file:///D:/LiquidTaskbar/scripts/qa/phase4c-multimon-qa.ps1) to label `dispChangeRc=0/0 (0=DISP_CHANGE_SUCCESSFUL)`, query live resolution via `EnumDisplaySettings(-1)`, assert live resolution + dock bottom coordinates (`d2_720Bottom=652`, `d1_900Bottom=890`), and verify `priWa=0,0,1920,1032`.

---

## 5. Final Regression Matrix

| Check | Classification | Observed Evidence |
|---|---|---|
| `npm run check` (`tsc`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **PASS: automated test** | `vite build` `556ms`, all 4 Node QA suites exited `0`. |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS: automated test** | Lib: `46 passed, 0 failed, 2 ignored`; Watchdog: `1 passed`. |
| `.\build-release.ps1` | **PASS: automated test** | Packaged `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64`. |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS: actual live verification** | `P4C_STARTUP: dockCount=2 d1Vis=True d1Rect=625,1010,1294,1070 \| d2Vis=True d2Rect=2305,772,2974,832 \| tray1Vis=False tray2Vis=False`; `P4C_RES_SEC: dispChangeRc=0/0 mon720=1280x720 d2_720Bottom=652 monBack=1440x900 d2_backBottom=832`; `P4C_RES_PRI: dispChangeRc=0/0 mon900=1600x900 d1_900Bottom=890 monBack=1920x1080 d1_backBottom=1070 priWa=0,0,1920,1032`; `P4C_FORCE_TERM: elapsedMs=251 tray1After=True tray2After=True orphans=0`. |
| `scripts/qa/test-taskbar-restoration.ps1` (7 scenarios) | **PASS: actual live verification** | `39s` total. `TEST1_NORMAL_EXIT` (`priVis=True secVis=True secWork=1920,-58,3360,794 orphans=0`), `TEST2_FORCED_TERM` (`elapsedMs=75 priVis=True secVis=True secWork=1920,-58,3360,794`), `TEST3_CONSISTENCY` (`priActiveVis=False secActiveVis=False secWorkRestored=1920,-58,3360,794`), `TEST4_WATCHDOG` (respawn + safe mode), `TEST5_EXPLORER_RESTART` (`reHidden=True afterPriVis=True afterSecVis=True orphans=0`), `TEST6_AUTOHIDE` (`off=0 on=1 restoredAbm=0`), `TEST7_5X_CYCLES` (`5/5 orphans=0`). |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS: actual live verification** | `35s` total. Multi-window grouping (`2` live thumbnails), pointer bridge (`npCount=17`), minimize/restore, Escape & outside-click dismissal, top/bottom edges, graceful close (`2->1`), `dockH=60->60`, zero FBO realloc, `finalActive=0 finalReg=40 finalUnreg=40`. |
| `scripts/qa/smoke-release.ps1` | **PASS: actual live verification** | `RELEASE_SMOKE_PASSED`: clean exit `0`, `TerminateProcess` recovery `139ms`, `workArea=0,0,1920,1032`, `orphans=0`. |
| Physical monitor unplug/reconnect, primary display switch, & mixed fractional DPI | **BLOCKED / UNVERIFIED ON HARDWARE** | Physical cable unplug/reconnect, OS primary monitor switching, and mixed fractional DPI hardware were not exercised in this automated run. |

---

## 6. Phase 4C Readiness Assessment

- **Phase 4C is Ready & Closed for Dual-Monitor (`1920×1080` + `1440×900`) Release:** All automated checks (`npm run check`, `cargo test`) and all four live Windows QA suites (`phase4c-multimon-qa.ps1`, `test-taskbar-restoration.ps1`, `phase3-preview-qa.ps1`, `smoke-release.ps1`) pass with zero regressions and zero application code changes required during QA closure.
- **Explicit Remaining Hardware Caveats:** Physical monitor unplug/reconnect, live primary monitor switching, and mixed fractional DPI scaling remain unverified on physical hardware.
