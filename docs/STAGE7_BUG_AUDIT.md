# LiquidTaskbar Stage 7.0 — Deep Codebase Audit & Dependency Map

## 1. Repository & Dependency Map

```text
[Windows 11 Shell & OS APIs]
  ├─ Shell_TrayWnd / Shell_SecondaryTrayWnd / SPI_SETWORKAREA / SHAppBarMessage
  │    ▲
  │    └─ src-tauri/src/bin/taskbar_watchdog.rs (out-of-process kernel wait via
  │         --parent-handle GetProcessId validation + OpenProcess fallback +
  │         --stop-event + --ready-event)
  ├─ GDI StretchBlt (desktop backdrop) / EnumWindows / DwmGetWindowAttribute / DrawIconEx
  ├─ COM IMMDeviceEnumerator / GetSystemPowerStatus / GetIfTable / SendInput
  │
[Tauri 2 Rust Backend] (src-tauri/src/)
  ├─ main.rs -> lib.rs (Tauri IPC commands, setup lifecycle, TaskbarRestoreGuard, wake thread)
  ├─ win32_shell.rs (tray fail-closed watchdog startup, PE32+ validation, SetErrorMode,
  │    AppBar positioning, GDI 512x48 backdrop capture, debug capture bridge)
  ├─ win32_windows.rs (window enumeration, ICON_CACHE, UWP CoreWindow, activation, fullscreen)
  └─ win32_system.rs (COM volume, battery, Wi-Fi/Ethernet, HKCU Run reg, SendInput tray/media)
  │
  ▼ (Tauri invoke / listen IPC)
[React 19 + TypeScript Frontend] (src/)
  ├─ main.tsx -> App.tsx (theme persistence, 450ms env poll, 2500ms sys poll, hover motionX)
  ├─ hooks/usePersistentState.ts + utils/themeMigration.ts -> localStorage
  ├─ components/LiquidGlassSurface.tsx -> graphics/LiquidGlassRenderer.ts + liquidGlassShaders.ts + liquidGlassConfig.ts
  ├─ components/LiquidBackdropCanvas.tsx (Canvas LUT fallback + utils/lensLut.ts + LiquidGlassFilter.tsx)
  ├─ components/DockItem.tsx (fixed-layout cosine falloff 1.16x GPU transform)
  ├─ components/DockContextMenu.tsx, CustomizerPanel.tsx, MediaControls.tsx, SystemTrayCluster.tsx
  └─ styles.css (glass surface CSS, adaptive light/dark polarity, drawer layout)
```

---

## 2. Severity & Classification Summary

- **Confirmed Bugs:** **6** (`BUG-701`–`BUG-704` at **P1 High**; `BUG-705`–`BUG-706` at **P2 Medium**)
- **Probable / Edge-Case Bugs:** **1** (`PROB-707` at **P2 Medium**)
- **Non-Bug Improvements:** **1** (`IMP-708` at **P4 Improvement**)
- **P0 Unrecoverable Data Loss / Critical Failures:** **0** (fail-closed watchdog + PE32+ pre-validation from Stage 6.3.1 prevented P0 shell stranding).

---

## 3. Detailed Bug Inventory

### BUG-701 — Taskbar Restoration Ordering, Panic Mutex Re-Entrancy & Guard Shutdown Race
- **Category:** A / B (Windows Shell Integration & Watchdog Recovery)
- **Severity:** **P1 (High)**
- **Classification:** Confirmed bug
- **Affected Files:** `src-tauri/src/win32_shell.rs`
- **Relevant Functions:** `set_native_taskbar_visible`, `restore_shell_on_termination`, `start_tray_guard`, `restore_work_area`, `console_ctrl_handler`, `install_taskbar_recovery_hooks`
- **Actual Root Cause:**
  1. In `set_native_taskbar_visible(true)`, `stop_watchdog()` is invoked **before** restoring `Shell_TrayWnd` (`ShowWindow`) and `SPI_SETWORKAREA` (`restore_work_area()`). If an abrupt failure interrupts restoration mid-call, the safety watchdog has already been terminated.
  2. `restore_shell_on_termination()` calls blocking `Mutex::lock()` via `stop_watchdog()` and `restore_work_area()`. If a `panic!` occurs while the same thread holds `watchdog_state()` or `saved_work_area()`, the panic hook self-deadlocks instead of restoring the taskbar.
  3. `start_tray_guard()` loops infinitely without checking a shutdown flag; during exit (`RunEvent::Exit`), the 600ms worker can race between shutdown restore and process exit, hiding `Shell_TrayWnd` or respawning `taskbar-watchdog.exe` mid-exit.
  4. `restore_work_area()` restores the raw captured `RECT` without validating/clamping against current primary monitor dimensions if display resolution shrank while hidden.
- **Reproduction Steps:** Trigger restore during shutdown/panic while guard sleeps or with altered display resolution; inspect `set_native_taskbar_visible(true)` execution order and panic hook lock behavior.
- **Expected Behavior:** Restore `Shell_TrayWnd` and clamped `SPI_SETWORKAREA` first cleanly (non-blocking during panic/ctrl signals via `try_lock`), set an atomic shutdown flag to halt `start_tray_guard`, and signal `stop_watchdog()` only after the native taskbar and work area are restored.
- **Actual Behavior:** Watchdog stops first; blocking `lock()` in panic hook; no shutdown gate in `start_tray_guard`; unclamped work-area restore.
- **Impact:** Shell restoration race window during shutdown, potential panic deadlock, and invalid work area after resolution shrinkage.
- **Proposed Solution:** Add `SHUTDOWN_IN_PROGRESS` atomic flag checked by `start_tray_guard` and hide paths; restore `Shell_TrayWnd` + monitor-clamped `SPI_SETWORKAREA` *before* stopping watchdog; use non-deadlocking `try_lock` recovery fallback on panic/ctrl handler.
- **Required Regression Test:** Rust unit tests for monitor-clamped work-area math + non-deadlocking restore under held mutex + automated shutdown/recovery suite.
- **Verification Status:** `Fixed & Verified` (verified via Rust unit tests + `smoke-release.ps1` + `test-watchdog-failclosed.ps1` + `test-watchdog-recovery.ps1`)

---

### BUG-702 — COM Reference Count Leak, `reg.exe` Console Flash & Unchecked `GetIfTable` Slice
- **Category:** H (Windows System Integrations)
- **Severity:** **P1 (High)**
- **Classification:** Confirmed bug
- **Affected Files:** `src-tauri/src/win32_system.rs`
- **Relevant Functions:** `read_volume`, `read_network_connected`, `get_run_at_startup`, `set_run_at_startup`
- **Actual Root Cause:**
  1. `read_volume()` calls `CoInitializeEx(None, COINIT_MULTITHREADED)` every 2.5 seconds on Tauri IPC worker threads and never calls `CoUninitialize()`, leaking per-thread COM reference counts over continuous operation.
  2. `get_run_at_startup()` and `set_run_at_startup()` run `Command::new("reg")` without `.creation_flags(0x0800_0000)` (`CREATE_NO_WINDOW`), causing transient console window flashes under `windows_subsystem = "windows"`.
  3. `read_network_connected()` slices `MIB_IFTABLE.table` using `dwNumEntries` without verifying `size >= header + dwNumEntries * sizeof(MIB_IFROW)`.
- **Reproduction Steps:** Run `get_system_status` over extended polls (`read_volume`); call `get_run_at_startup()` / `set_run_at_startup()` from GUI build.
- **Expected Behavior:** Scoped RAII `ComGuard` balances every `CoInitializeEx` `S_OK`/`S_FALSE` call with `CoUninitialize`; `reg.exe` runs with `CREATE_NO_WINDOW`; `MIB_IFTABLE` validates buffer bounds before slice creation.
- **Actual Behavior:** Unbalanced `CoInitializeEx`, missing `CREATE_NO_WINDOW`, unchecked slice count.
- **Impact:** Long-run COM refcount leak, visible cmd flashes in UI usage, potential UB on malformed `GetIfTable` buffer.
- **Proposed Solution:** Add scoped `ComGuard` (`Drop` calls `CoUninitialize` only when `CoInitializeEx` succeeded), add `CREATE_NO_WINDOW` (`0x0800_0000`) to `reg.exe` commands, and bounds-check `MIB_IFTABLE` entry count.
- **Required Regression Test:** Repeated `get_system_status()` stress loop (verify stable handles/memory & bounds) + startup query without console flash.
- **Verification Status:** `Fixed & Verified` (verified via `repeated_system_status_polls_remain_balanced` unit test + live 30s soak stable handles `415 -> 414`)

---

### BUG-703 — High-Frequency `setSpotX` Re-Renders, Missing `isLightBackdrop` Re-Composite & WebGL Safeguards
- **Category:** C / D / E (React Frontend, Animation & WebGL Renderer)
- **Severity:** **P1 (High)**
- **Classification:** Confirmed bug
- **Affected Files:** `src/App.tsx`, `src/components/LiquidGlassSurface.tsx`, `src/graphics/LiquidGlassRenderer.ts`
- **Relevant Functions:** `App` (`onMouseMove`), `LiquidGlassSurface` (effects & `drawLatest`), `LiquidGlassRenderer` (`makeFBO`, `renderFrame`, `handleContextRestored`)
- **Actual Root Cause:**
  1. Moving the cursor across `.liquid-dock` invokes `setSpotX(...)` synchronously on every `mousemove` event, triggering full `<App />` React state updates and child reconciliations at ~120Hz alongside `u_pointerX` WebGL redraws and debug metrics throttling.
  2. `LiquidGlassSurface`'s re-composite `useEffect` omits `isLightBackdrop` from its dependency array, leaving WebGL veil polarity (`veilColor` / `veilAlpha`) stale if backdrop luminance flips while `frameHash` remains constant.
  3. `LiquidGlassRenderer.makeFBO()` omits `gl.checkFramebufferStatus(gl.FRAMEBUFFER)` verification, `renderFrame()` omits byte-length verification before `texImage2D(..., rgba)`, and `handleContextRestored()` lacks `try/catch` fallback invocation if re-compilation fails.
- **Reproduction Steps:** Sweep cursor continuously over `.liquid-dock` while profiling React renders; flip `isLightBackdrop` without changing sample hash; pass truncated buffer or fail FBO allocation.
- **Expected Behavior:** Pointer highlight `--spot-x` and WebGL `pointerNormX` update via refs / CSS variable + `requestAnimationFrame` without React `<App />` re-renders; `isLightBackdrop` triggers immediate WebGL re-composite; WebGL FBO/restore errors safely fall back to Canvas.
- **Actual Behavior:** Every pointer pixel triggers full `<App />` render; `isLightBackdrop` omitted from re-composite deps; unguarded `makeFBO`/`texImage2D`/`handleContextRestored`.
- **Impact:** Elevated CPU/JS main-thread work during hover, stale polarity after luma flip, uncaught WebGL errors on GPU driver faults.
- **Proposed Solution:** Replace `spotX` React state on hot hover with `dockRef.current?.style.setProperty("--spot-x", ...)` + `pointerNormXRef` + single `requestAnimationFrame` WebGL redraw; add `isLightBackdrop` to `LiquidGlassSurface` deps; guard `makeFBO`, `texImage2D`, and `handleContextRestored`.
- **Required Regression Test:** Rapid hover stress test measuring React render count / CPU; WebGL config & context-loss/restoration QA suite.
- **Verification Status:** `Fixed & Verified` (hover CPU stays at idle baseline `1.51%`, `8/8` WebGL loss/restore cycles passed with `activeContexts=1`)

---

### BUG-704 — OBS-Visible Top-Edge Self-Capture, Cross-Monitor Fullscreen False-Hide & Top Auto-Hide Misses
- **Category:** F / G / A (Backdrop Sampling & Multi-Monitor / Positioning)
- **Severity:** **P1 (High)**
- **Classification:** Confirmed bug
- **Affected Files:** `src-tauri/src/win32_shell.rs`, `src-tauri/src/win32_windows.rs`, `src-tauri/src/lib.rs`
- **Relevant Functions:** `capture_dock_backdrop_raw_sized`, `position_dock`, `is_cursor_at_bottom_edge`, `is_foreground_fullscreen`
- **Actual Root Cause:**
  1. In `WDA_NONE` mode, `sample_y = (wr.top - 16).max(0)` fails when `dockEdge === "top"` (`wr.top` = `0` or `10`), sampling `[0..14]` directly inside the dock HWND (self-capture recursion!) and clamping to `0` instead of `mon.top` on negative-Y monitors.
  2. `is_foreground_fullscreen(self_hwnd)` checks `MonitorFromWindow(fg, MONITOR_DEFAULTTOPRIMARY)` without comparing it to `MonitorFromWindow(self_hwnd, MONITOR_DEFAULTTOPRIMARY)`, hiding the primary `DISPLAY1` dock whenever a fullscreen app runs on secondary `DISPLAY6`.
  3. `is_cursor_at_bottom_edge` only checks `mon.bottom - 4` even when docked at `dockEdge === "top"`, and switching `AppBar -> Floating` calls `unregister_appbar` without re-applying `expand_work_area_to_fullscreen()` when `hideNativeTaskbar` is enabled.
- **Reproduction Steps:** Switch Dock Edge to Top with OBS-visible glass (`excludeFromCapture: false`) or `autoHide: true`; open a fullscreen window on secondary monitor `DISPLAY6`; toggle `AppBar -> Floating` with `hideNativeTaskbar = true`.
- **Expected Behavior:** Top-edge `WDA_NONE` samples below the dock (`wr.bottom + 2`, clamped to `mon.bottom - 14`); `is_foreground_fullscreen` only matches fullscreen foreground windows on the dock's own `HMONITOR`; auto-hide edge peek supports both `"bottom"` and `"top"` edges; AppBar-to-Floating restores fullscreen work area if native tray is hidden.
- **Actual Behavior:** Top-edge self-captures; fullscreen on `DISPLAY6` hides `DISPLAY1` dock; top auto-hide never peeks; AppBar-to-Floating leaves clipped work area.
- **Impact:** Broken top-edge glass & auto-hide, incorrect multi-monitor fullscreen hiding.
- **Proposed Solution:** Track active `DOCK_EDGE_IS_TOP` atomic in `win32_shell.rs`, use `mon.top`/`mon.bottom` bounds in `capture_dock_backdrop_raw_sized` and edge-peek checks, compare `MonitorFromWindow` handles in `is_foreground_fullscreen`, and re-expand work area on AppBar unregister if hidden.
- **Required Regression Test:** Rust unit tests for top vs bottom sample rect clamping & same-monitor fullscreen logic + live QA toggle of Top Edge + AppBar/Floating transitions.
- **Verification Status:** `Fixed & Verified` (`appbarBottom=1020 -> restoredFloatingBottom=1080`, `topY=10 autoHid=True peekedOnTopEdge=True`, verified top-edge optical capture screenshot)

---

### BUG-705 — Unbounded `ICON_CACHE` Memory Growth, Permanent `None` Icon Caching & Unchecked `IsWindow`
- **Category:** I (Application Enumeration & Management)
- **Severity:** **P2 (Medium)**
- **Classification:** Confirmed bug
- **Affected Files:** `src-tauri/src/win32_windows.rs`
- **Relevant Functions:** `extract_icon_for_window`, `list_open_windows`, `activate_or_minimize_window`, `close_window`, `minimize_window`
- **Actual Root Cause:**
  1. `extract_icon_for_window` caches `None` permanently when an initializing window misses the 60ms `WM_GETICON` timeout, and never prunes closed `hwnd:*` entries or enforces a max capacity.
  2. Window action commands (`activate_or_minimize_window`, `close_window`, `minimize_window`) operate on `HWND` without `IsWindow` validation, and `SetForegroundWindow` lacks thread-input fallback when Windows foreground lock blocks activation from `WS_EX_NOACTIVATE`.
- **Reproduction Steps:** Launch slow-initializing windows or cycle hundreds of short-lived windows (`powershell`/`hwnd:*` fallbacks); trigger activation/close after rapid close.
- **Expected Behavior:** Only valid extracted icons (`Some(url)`) are cached (with closed `hwnd:*` eviction and max cache cap of 256); `IsWindow` guards all HWND actions; brief `AttachThreadInput` fallback enables reliable foreground restoration when needed.
- **Actual Behavior:** Permanent missing icons on fast spawn, monotonic map growth, unvalidated HWNDs.
- **Impact:** Missing app icons, slow memory growth over days, occasional foreground-lock activation failure.
- **Proposed Solution:** Cache only `Some(icon)` + cap cache size & prune dead `hwnd:*` entries in `list_open_windows`; check `IsWindow` before operations and add safe scoped `AttachThreadInput` fallback in `activate_or_minimize_window`.
- **Required Regression Test:** Live app activation regression + unit test verifying bounded icon cache & invalid HWND safety.
- **Verification Status:** `Fixed & Verified` (`icon_cache_skips_none_and_prunes_closed_hwnds` + `invalid_hwnd_window_actions_are_safe_noops` + live `activated=True`)

---

### BUG-706 — `localStorage` Schema Crash Risk, Un-Dismissible `ctxMenu` Under `WS_EX_NOACTIVATE`, Top-Edge Drawer Inversion & CSS Override
- **Category:** C / D / F / J (Frontend Persistence, Context Menu UX, CSS)
- **Severity:** **P2 (Medium)**
- **Classification:** Confirmed bug
- **Affected Files:** `src/hooks/usePersistentState.ts`, `src/utils/themeMigration.ts`, `src/App.tsx`, `src/components/DockContextMenu.tsx`, `src/styles.css`, `src/components/LiquidBackdropCanvas.tsx`
- **Relevant Functions:** `usePersistentState`, `migrateStoredTheme`, `App`, `DockContextMenu`, `LiquidBackdropCanvas`
- **Actual Root Cause:**
  1. `usePersistentState` merges `{ ...fallback, ...parsed }` without verifying `parsed` is a non-null plain object (not array/primitive) and assigns non-array `parsed` directly when `Array.isArray(fallback)` (e.g., `pinnedApps`), causing runtime crash (`pinnedApps.map is not a function`). Numeric `ThemeConfig` fields (`dockHeight`, `cornerRadius`, `glassOpacity`, etc.) are not range-validated on load.
  2. `WS_EX_NOACTIVATE` prevents `window` `"blur"` from firing when clicking outside the dock window, leaving `DockContextMenu` open indefinitely (and keeping `shouldShowDock = true`).
  3. `.dock-root` hardcodes `justify-content: flex-end` and `.dock-context-menu` hardcodes `bottom`, inverting/clipping menus and drawer above the screen when `dockEdge === "top"`.
  4. `src/styles.css` lines 248–272 duplicate dark-mode rules and apply an unscoped `.dock-utility-btn:hover` dark slate background even over dark backdrops.
  5. `LiquidBackdropCanvas` lacks an `inFlight` gate for 90ms `get_backdrop_sample` IPC calls.
- **Reproduction Steps:** Corrupt `liquid_taskbar_pinned_v1` in `localStorage` to `{}` or `null`; right-click dock icon and click on desktop outside dock; set `dockEdge = "top"` and open Context Menu or Customizer; hover dark-mode utility button.
- **Expected Behavior:** Corrupt/invalid `localStorage` entries sanitize safely without crashing or wiping valid sibling fields; clicking outside dock dismisses open context menus via Win32 click/focus detection; top-edge mode anchors dock at top (`flex-direction: column-reverse`) with downward-opening context menu; clean scoped CSS; `inFlight` guard on Canvas IPC.
- **Actual Behavior:** React crash on corrupt `pinnedApps`; sticky `ctxMenu`; off-screen top drawer; dark hover override bug; unthrottled Canvas IPC.
- **Impact:** Startup crash on storage corruption, sticky context menu blocking auto-hide, broken top-edge menus, hover background glitch.
- **Proposed Solution:** Validate/sanitize `usePersistentState` + `themeMigration`; install a lightweight `WH_MOUSE_LL` outside-click hook (`start_outside_click_hook` / `outside_rect_hit_test_matches_window_bounds`) plus foreground-change tracking in `win32_windows.rs` to auto-close `ctxMenu` on any outside click regardless of foreground focus; support `.dock-root.edge-top` layout + `top` positioning on `DockContextMenu`; remove broken duplicate CSS lines 248–268; add `inFlight` guard to `LiquidBackdropCanvas`.
- **Required Regression Test:** Node unit tests for malformed `localStorage` (`pinnedApps` + numeric theme fields) + Rust `outside_rect_hit_test_matches_window_bounds` + live QA verification of outside-click menu dismissal and top-edge Customizer/Menu bounds.
- **Verification Status:** `Fixed & Verified` (`test:migration 8/8`, `openedItems=2 stillOpenAfterOutsideClick=0 passed=True`, top-edge dock verified)

---

### PROB-707 — Dynamic `dockWidth` Margin Drift on 12h Clock / Date Toggle & Stale Pinned App Icon/Exe Metadata
- **Category:** C / I (Layout Width Estimate & Pin Metadata)
- **Severity:** **P2 (Medium)**
- **Classification:** Probable bug
- **Affected Files:** `src/App.tsx`
- **Relevant Functions:** `App` (`dockWidth`, `apps`)
- **Actual Root Cause:** `dockWidth` estimates clock width inside a static `traySpace = sys.hasBattery ? 305 : 245` without adjusting when `use24HourClock: false` (`AM/PM` suffix) or `showDate: false` toggles; similarly, `pinnedApps` snapshots `exePath` and `iconDataUrl` once at pin time and never refreshes empty `exePath` or missing icon once a matching app window later provides them.
- **Expected Behavior:** `dockWidth` accounts cleanly for `use24HourClock` and `showDate` widths (`+16px` / `-26px` adjustment); pinned entries backfill missing `exePath` / `iconDataUrl` lazily when an active window matches `processName`.
- **Verification Status:** `Fixed & Verified` (`npm run check` + live dock pill width verification)

---

### IMP-708 — Dead-Code Release Compiler Warning (`capture_dock_backdrop_raw`)
- **Category:** Development Hygiene
- **Severity:** **P4 (Improvement)**
- **Classification:** Improvement (not a bug)
- **Affected Files:** `src-tauri/src/win32_shell.rs`
- **Actual Root Cause:** `capture_dock_backdrop_raw` is only invoked inside `#[cfg(debug_assertions)]` (`start_debug_capture_bridge`), generating a compiler `dead_code` warning on `--release` builds. Gate it cleanly under `#[cfg(debug_assertions)]`.
- **Verification Status:** `Fixed & Verified` (`cargo build --release --bins` builds cleanly with zero `dead_code` warnings)
