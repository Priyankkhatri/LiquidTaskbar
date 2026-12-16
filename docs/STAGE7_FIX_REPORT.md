# LiquidTaskbar Stage 7.0 — Fix Report & Root-Cause Summary

## 1. Executive Summary

- **Total Audit Findings:** **8**
  - **Confirmed Bugs:** **6** (`BUG-701`–`BUG-704` **P1 High**; `BUG-705`–`BUG-706` **P2 Medium**)
  - **Probable / Edge-Case Bugs:** **1** (`PROB-707` **P2 Medium**)
  - **Non-Bug Improvements:** **1** (`IMP-708` **P4 Improvement**)
  - **P0 Unrecoverable / Data-Loss Bugs Found:** **0**
- **Reproduced Live Before Fix:** `BUG-704` AppBar-to-Floating stuck work area (`appbarBottom=1020`, `restoredFloatingBottom=1020` instead of `1080`) and `BUG-706` un-dismissible `WS_EX_NOACTIVATE` context menu on sub-millisecond / unchanged-foreground outside clicks (`stillOpenAfterOutsideClick=2`).
- **Fixed & Verified:** **8 / 8** (zero regression to Stage 6.2/6.3 WebGL Acrylic material, 1.16x hover physics, or fail-closed watchdog recovery).

---

## 2. Detailed Root Causes & Applied Fixes

### `BUG-701` — Taskbar Restoration Ordering, Panic Mutex Re-Entrancy & Guard Shutdown Race (**P1**)
- **File:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs)
- **Root Cause:**
  1. `set_native_taskbar_visible(true)` previously stopped `taskbar-watchdog.exe` **before** calling `ShowWindow(Shell_TrayWnd, SW_SHOWNA)` and `restore_work_area()`.
  2. `restore_shell_on_termination()` blocked on `Mutex::lock()`, risking self-deadlock if a panic occurred while `watchdog_state` or `saved_work_area` was already locked on the same thread.
  3. `start_tray_guard()` looped without a shutdown flag, racing with `RunEvent::Exit`.
  4. `restore_work_area()` re-applied the captured rectangle without clamping against current primary monitor dimensions if display resolution shrank while running.
- **Fix:**
  - Added `SHUTDOWN_IN_PROGRESS` (`AtomicBool`) + `is_shutdown_in_progress()` gating `start_tray_guard()` and hide paths.
  - Updated `set_native_taskbar_visible(true)` to restore `Shell_TrayWnd` and clamped work area **first**, then stop the watchdog.
  - Added non-blocking `try_lock` recovery paths (`restore_work_area_inner(non_blocking)` / `stop_watchdog_inner(non_blocking)`) in `restore_shell_on_termination()`.
  - Added `clamp_work_area_to_monitor()` helper.
- **Tests Added:** `clamp_work_area_handles_shrunk_display`, `non_blocking_restore_does_not_deadlock_when_mutex_held` (`cargo test`).

### `BUG-702` — COM Refcount Leak, `reg.exe` Console Flash & Unchecked `MIB_IFTABLE` Bounds (**P1**)
- **File:** [win32_system.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_system.rs)
- **Root Cause:**
  1. `read_volume()` invoked `CoInitializeEx(None, COINIT_MULTITHREADED)` every 2.5s without balancing `CoUninitialize()`.
  2. `get_run_at_startup()` and `set_run_at_startup()` spawned `reg.exe` without `CREATE_NO_WINDOW`.
  3. `read_network_connected()` sliced `MIB_IFTABLE.table` using `dwNumEntries` without validating buffer byte size.
- **Fix:** Added scoped RAII `ComGuard` (balanced `CoUninitialize()` on `S_OK`/`S_FALSE`), added `.creation_flags(0x0800_0000)` to `reg.exe` invocations, and added `MIB_IFTABLE` size bounds validation.
- **Tests Added:** `repeated_system_status_polls_remain_balanced` (`cargo test`).

### `BUG-703` — High-Frequency `spotX` React Re-Renders, Missing `isLightBackdrop` Re-Composite & WebGL Guards (**P1**)
- **Files:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx), [LiquidGlassRenderer.ts](file:///D:/LiquidTaskbar/src/graphics/LiquidGlassRenderer.ts)
- **Root Cause:**
  1. `mousemove` over `.liquid-dock` invoked `setSpotX(...)` React state at pointer rate, triggering full `<App />` reconciliations.
  2. `LiquidGlassSurface` omitted `isLightBackdrop` from its backdrop re-composite `useEffect` dependencies.
  3. `LiquidGlassRenderer` omitted `checkFramebufferStatus`, `rgba.byteLength` guard before `texImage2D`, and `try/catch` inside `handleContextRestored`.
- **Fix:** Moved hot pointer spotlight updates to DOM CSS variable `--spot-x` + `pointerNormXRef` + coalesced `requestAnimationFrame` WebGL redraw (`onRegisterPointerRedraw`); added `isLightBackdrop` to re-composite deps; added WebGL FBO status, buffer length, and restore exception guards.
- **Verification:** `Hover Sweep (3s continuous): cpu=1.51%` (matches idle CPU), `8/8` WebGL loss/restore cycles with `activeContexts=1`.

### `BUG-704` — OBS Top-Edge Self-Capture, Cross-Monitor Fullscreen False-Hide & Top Auto-Hide / AppBar Recovery (**P1**)
- **Files:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs), [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs)
- **Root Cause:**
  1. `WDA_NONE` sampling computed `(wr.top - 16).max(0)`, self-capturing the dock itself when docked at top edge (`wr.top <= 16`) and clamping to `0` on negative-Y monitors.
  2. `is_foreground_fullscreen()` omitted `MonitorFromWindow(fg) == MonitorFromWindow(self_hwnd)`, causing fullscreen windows on secondary monitors to hide the primary dock.
  3. `is_cursor_at_bottom_edge()` ignored `dockEdge === "top"`, and `AppBar -> Floating` left the primary work area clipped if `hideNativeTaskbar` was active.
- **Fix:** Added `DOCK_EDGE_IS_TOP` atomic + `compute_non_excluded_sample_strip(wr, mon, is_top_edge)` (samples below `wr.bottom + 2` when top-docked), monitor comparison in `is_foreground_fullscreen`, top-edge hover detection, and automatic `expand_work_area_to_fullscreen()` on `AppBar -> Floating` transition.
- **Tests Added:** `non_excluded_strip_avoids_top_edge_self_capture_and_negative_y` (`cargo test`), plus live `stage7-repro-and-perf.ps1` verification (`appbarBottom=1020 -> restoredFloatingBottom=1080`, `topY=10 autoHid=True peekedOnTopEdge=True`).

### `BUG-705` — Unbounded `ICON_CACHE`, Permanent `None` Icon Caching & Unchecked `IsWindow` (**P2**)
- **File:** [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs)
- **Root Cause:** Transient icon extraction misses cached `None` permanently, closed `hwnd:*` cache entries were never evicted, window actions skipped `IsWindow()`, and `SetForegroundWindow` lacked `AttachThreadInput` fallback.
- **Fix:** Skip caching `None`, cap cache at `256` entries (`MAX_ICON_CACHE_ENTRIES`), prune stale `hwnd:*` keys on enumeration, guard `activate_or_minimize_window`/`minimize_window`/`close_window` with `IsWindow()`, and add scoped `AttachThreadInput` fallback.
- **Tests Added:** `icon_cache_skips_none_and_prunes_closed_hwnds`, `invalid_hwnd_window_actions_are_safe_noops` (`cargo test`).

### `BUG-706` — `localStorage` Schema Crash Risk, Sticky `ctxMenu` Under `WS_EX_NOACTIVATE`, Top-Edge Drawer Inversion & CSS Duplicate (**P2**)
- **Files:** [usePersistentState.ts](file:///D:/LiquidTaskbar/src/hooks/usePersistentState.ts), [themeMigration.ts](file:///D:/LiquidTaskbar/src/utils/themeMigration.ts), [DockContextMenu.tsx](file:///D:/LiquidTaskbar/src/components/DockContextMenu.tsx), [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx), [styles.css](file:///D:/LiquidTaskbar/src/styles.css), [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs), [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs)
- **Root Cause:**
  1. `usePersistentState` lacked object-vs-array validation and numeric sanitization on corrupt `localStorage`.
  2. Under `WS_EX_NOACTIVATE`, clicking outside the dock does not trigger browser `blur`; an initial 140ms `GetAsyncKeyState` poll missed sub-millisecond fast/synthetic clicks whenever foreground HWND did not change.
  3. `.dock-root` / `DockContextMenu` lacked `.edge-top` bottom-opening layout.
  4. `styles.css` lines 248–268 contained a duplicated dark-mode block overriding `.dock-utility-btn:hover`.
  5. `LiquidBackdropCanvas` polled `get_backdrop_sample` without an `inFlight` gate.
- **Fix:** Added `isPlainObject`, `sanitizeThemeConfig`, and `sanitizePinnedApps`; added a lightweight `WH_MOUSE_LL` outside-click hook (`start_outside_click_hook` / `stop_outside_click_hook` ignoring `WM_MOUSEMOVE` in 2 instructions and emitting `"dock-outside-click"`) + foreground tracking; added `.dock-root.edge-top` and `isTopEdge` menu anchoring; removed duplicate CSS rules; added `inFlight` IPC gate.
- **Tests Added:** `npm run test:migration` (8/8 malformed/migration cases), `outside_rect_hit_test_matches_window_bounds` (`cargo test`), and live UIA verification (`openedItems=2 stillOpenAfterOutsideClick=0 passed=True`).

### `PROB-707` & `IMP-708` (**P2** / **P4**)
- **`PROB-707`** ([App.tsx](file:///D:/LiquidTaskbar/src/App.tsx)): Updated `dockWidth` calculation for `use24HourClock` and `showDate` toggles and added lazy non-looping `pinnedApps` `exePath`/`iconDataUrl` backfill.
- **`IMP-708`** ([win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs)): Gated `capture_dock_backdrop_raw` under `#[cfg(debug_assertions)]`, eliminating the `--release` `dead_code` warning.

---

## 3. Complete List of Modified & Added Files

### Modified Source & Test Files
- [src-tauri/src/lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs)
- [src-tauri/src/win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs)
- [src-tauri/src/win32_system.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_system.rs)
- [src-tauri/src/win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs)
- [src/App.tsx](file:///D:/LiquidTaskbar/src/App.tsx)
- [src/styles.css](file:///D:/LiquidTaskbar/src/styles.css)
- [src/components/DockContextMenu.tsx](file:///D:/LiquidTaskbar/src/components/DockContextMenu.tsx)
- [src/components/LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx)
- [src/components/LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx)
- [src/graphics/LiquidGlassRenderer.ts](file:///D:/LiquidTaskbar/src/graphics/LiquidGlassRenderer.ts)
- [src/hooks/usePersistentState.ts](file:///D:/LiquidTaskbar/src/hooks/usePersistentState.ts)
- [src/utils/themeMigration.ts](file:///D:/LiquidTaskbar/src/utils/themeMigration.ts)
- [scripts/qa/test-theme-migration.mjs](file:///D:/LiquidTaskbar/scripts/qa/test-theme-migration.mjs)

### Added Stage 7 QA & Documentation Artifacts
- [scripts/qa/stage7-repro-and-perf.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage7-repro-and-perf.ps1)
- [docs/STAGE7_BUG_AUDIT.md](file:///D:/LiquidTaskbar/docs/STAGE7_BUG_AUDIT.md)
- [docs/STAGE7_FIX_REPORT.md](file:///D:/LiquidTaskbar/docs/STAGE7_FIX_REPORT.md)
- [docs/STAGE7_QA_RESULTS.md](file:///D:/LiquidTaskbar/docs/STAGE7_QA_RESULTS.md)
- [stage7-bottom-acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7/stage7-bottom-acrylic.png)
- [stage7-top-edge-acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7/stage7-top-edge-acrylic.png)
