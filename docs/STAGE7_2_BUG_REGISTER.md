# LiquidTaskbar Stage 7.2 — Master Bug Register (`BUG-720`–`BUG-727`)

Summary of findings, fixes, and final verification status across subsystems **B1–B10**:
- **Fixed & Runtime-Verified (`task-2581` / `task-2685`):** `BUG-721` (reproduced `postReturnSameButtonTips=0` -> fixed `postReturnSameButtonTips=1` pre-`BUG-727` edit), `BUG-722` (Safe Mode non-overlap live verified: `dockRect=(602,956,1317,1016)` vs `trayRect=(0,1032,1920,1080)`, `clearancePx=16` post-final edit), `BUG-723` (`ctxMenu` headroom `+172px`), `BUG-724` (Single-Instance mutex verified pre-`BUG-727` edit: `secondExited=True exitCode=0 liveMainCount=1`), `BUG-727` (`custom-protocol` release asset embedding + startup `get_watchdog_status` double-spawn fix, verified post-final edit via CDP `http://tauri.localhost/`, `smoke-release.ps1` `dockRect=715x60`, and `test-watchdog-failclosed.ps1` 10/10 cases).
- **Fixed & Unit-Test / Code-Verified (Live Trigger Untested):** `BUG-720` (primary monitor hot-swap / `taskbar_watchdog` shrunk-area clamping / `explorer.exe` crash-restart resync verified via `cargo test`), `BUG-721` HiDPI `-14 * scale` tooltip font metric & `WM_DESTROY` cleanup, `BUG-723` UWP `CoreWindow` active highlight (`cargo test`), `BUG-725` (`forceInitFailure` dep array), `BUG-726` (`appbar` Studio `width: "100%"`).
- **Audited — Not a Bug (`Clean`):** WebGL 20-cycle context switching (`creations=42, disposals=41, active=1, losses=0` in `PROBE_723`), `ICON_CACHE` 256-cap & `None` skip, `localStorage` sanitization (`8/8`), PE32+ validation (`modals=0`), lock-free `WH_MOUSE_LL` callback (`0` syscalls).

---

### `BUG-720` — Primary Monitor Detection (`0,0`), Watchdog Work-Area Clamping, Live Display/DPI Resync & AppBar `SAVED_WORK_AREA` Poisoning
- **Severity:** **High (P1)**
- **Classification:** **HIGH CONFIDENCE**
- **Affected Subsystem:** B1 (Windows Shell), B2 (Multi-Monitor & DPI), B8 (Watchdog)
- **Affected Files:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs), [taskbar_watchdog.rs](file:///D:/LiquidTaskbar/src-tauri/src/bin/taskbar_watchdog.rs), [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs)
- **Reproduction Steps:**
  1. Switch OS primary monitor while `LiquidTaskbar` is running, or change display resolution/DPI scaling (`1920×1080 -> 1280×720`) cleanly, or force-kill main process after display shrink.
  2. Switch to `dockMode: "appbar"` before enabling `hideNativeTaskbar: true`, or kill/restart `explorer.exe` while `dockMode === "appbar"`.
- **Expected Behavior:** Always anchor to the OS primary monitor (`MonitorFromPoint(0,0)`), clamp recovered work area inside `taskbar_watchdog.rs`, auto-reposition on resolution/DPI/primary monitor changes, detect `explorer.exe` restarts (`Shell_TrayWnd` HWND change), and never capture an AppBar-clipped rect (`1020px`) as the original work area.
- **Actual Behavior:** `get_primary_monitor_rect(hwnd)` uses `MonitorFromWindow(hwnd)`, `taskbar_watchdog.rs` does not clamp `SAVED_WORK_AREA`, `position_dock` never re-runs on external display/DPI changes, and `APPBAR_REGISTERED` goes stale across Explorer restarts.
- **Proposed Fix:** Use `MonitorFromPoint(POINT(0,0), MONITOR_DEFAULTTOPRIMARY)` for primary display resolution; clamp `SAVED_WORK_AREA` in `taskbar_watchdog.rs`; cache last `DockLayoutParams` in `win32_shell.rs` and auto-reapply on monitor/DPI or Explorer HWND change; exclude own AppBar rect (`unregister_appbar` before capturing `orig` if needed).
- **Regression Risks:** Low — preserves `abm` preference and all single/dual-monitor paths.
- **Required Verification:** Unit tests (`clamp_work_area_to_monitor` in watchdog + capture when AppBar active) + watchdog recovery suite + live runtime check.

---

### `BUG-721` — Tooltip Ghost Lock After Auto-Hide/Fullscreen + Fixed-96 DPI Font Metrics + `WM_DESTROY` Cleanup
- **Severity:** **High (P1)**
- **Classification:** **CONFIRMED** (reproduced live via `stage72-repro-probes.ps1`: `preTips=1 duringHideTips=0 postReturnSameButtonTips=0`)
- **Affected Subsystem:** B7 (Native Tooltip), B6 (Input & Interaction), B2 (DPI)
- **Affected Files:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs)
- **Reproduction Steps:** Hover Battery icon (`preTips=1`), trigger auto-hide/fullscreen hide while cursor remains over button (`duringHideTips=0`), un-hide dock and hover the same Battery button again.
- **Expected Behavior:** Tooltip dismisses on hide, resets target tracking ref, re-appears on subsequent hover (`postReturnSameButtonTips=1`), scales font/padding for monitor DPI, and cleans `TOOLTIP_HWND` in `WM_DESTROY`.
- **Actual Behavior:** `tooltipTargetRef.current` remains stuck pointing to the hovered element; `onMouseOver` returns early (`if (el === tooltipTargetRef.current) return;`), permanently suppressing tooltips for that button (`postReturnSameButtonTips=0`). Font height `-14` is unscaled for HiDPI.
- **Proposed Fix:** Call `dismissTooltip()` inside `App.tsx` whenever `!shouldShowDock || isFullscreen` (and on `blur`); scale tooltip font/padding by `GetDpiForWindow(hwnd) / 96.0`; clear `TOOLTIP_HWND` and `PostQuitMessage(0)` in `WM_DESTROY`.
- **Required Verification:** Re-run `stage72-repro-probes.ps1` asserting `postReturnSameButtonTips=1` + `cargo test` for DPI tooltip geometry.

---

### `BUG-722` — Safe-Mode Dock Overlaps Visible Native Taskbar (`marginBottom` Desync)
- **Severity:** **High (P1)**
- **Classification:** **HIGH CONFIDENCE**
- **Affected Subsystem:** B1 (Windows Shell), B5 (React/Rust Sync), B8 (Watchdog Safe Mode)
- **Affected Files:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs)
- **Reproduction Steps:** Start `LiquidTaskbar` with `hideNativeTaskbar: true` while `taskbar-watchdog.exe` is missing or invalid PE (Safe Mode active -> `Shell_TrayWnd` stays visible).
- **Expected Behavior:** Dock sees `nativeTaskbarHidden === false` from OS/backend and offsets above the visible native taskbar (`marginBottom + 54`).
- **Actual Behavior:** `App.tsx` trusts `theme.hideNativeTaskbar` blindly (`marginBottom = 10px`), rendering `LiquidTaskbar` directly over Windows' Start button & tray.
- **Proposed Fix:** Expose `native_taskbar_hidden` inside `DockEnvironment` + consume boolean return from `set_native_taskbar_hidden`, computing effective margin from `nativeTaskbarHidden`.
- **Required Verification:** Fail-closed Case 1/Case 2 Safe-Mode rect verification confirming `dockRect.Bottom <= trayRect.Top`.

---

### `BUG-723` — Context Menu Headroom Tightness at HiDPI (`+130px`) & UWP `ApplicationFrameWindow` Active Detection
- **Severity:** **Medium (P2)**
- **Classification:** **HIGH CONFIDENCE**
- **Affected Subsystem:** B2 (DPI), B6 (Interaction), I (Window Enumeration)
- **Affected Files:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs)
- **Root Causes:** `windowHeight` uses `dockHeight + 130` for open context menus while `.dock-context-menu` (`118–136px` + `10px` offset) reaches `146px` height at scaled DPI; UWP `ApplicationFrameWindow` active check ignores child `CoreWindow` HWND match (`effective_hwnd == ctx.fg_hwnd`).
- **Proposed Fix:** Raise context-menu window height allowance to `theme.dockHeight + 172` and update `is_active: hwnd == ctx.fg_hwnd || effective_hwnd == ctx.fg_hwnd`.

---

### `BUG-724` — Missing Single-Instance Guard Enables Duplicate Docks & Watchdog Contention
- **Severity:** **Medium (P2)**
- **Classification:** **HIGH CONFIDENCE**
- **Affected Subsystem:** B8 (Process Lifecycle)
- **Affected Files:** [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs), [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs)
- **Root Cause:** No OS named mutex guards `liquid-taskbar.exe` startup; accidental second launch spawns competing `Shell_TrayWnd` watchers, hooks, and docks.
- **Proposed Fix:** Acquire `Local\\LiquidTaskbarSingleInstanceMutex` before Tauri setup (`ERROR_ALREADY_EXISTS` exits cleanly with log). Verify all single/sequential watchdog QA suites continue passing (`0` parallel main conflicts).

---

### `BUG-725` — `LiquidGlassSurface` Omits `forceInitFailure` in Backdrop Polling `useEffect`
- **Severity:** **Medium (P2)**
- **Classification:** **HIGH CONFIDENCE**
- **Affected Subsystem:** B3 (WebGL Lifecycle)
- **Affected Files:** [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx)
- **Root Cause:** Line 321 `useEffect(..., [active])` skips restarting the 90ms polling loop when `forceInitFailure` flips `true -> false`.
- **Proposed Fix:** Include `forceInitFailure` in dependency array (`[active, forceInitFailure]`).

---

### `BUG-726` — `AppBar` + `customizerOpen` Width Shrinks Dock Pill Away From Full Monitor Bar
- **Severity:** **Low (P3)**
- **Classification:** **HIGH CONFIDENCE**
- **Affected Subsystem:** B5 (UI Layout / CSS)
- **Affected Files:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx)
- **Root Cause:** `width: customizerOpen ? undefined : "100%"` narrows the bar from `1920px` full width in `appbar` mode when Studio is open.
- **Proposed Fix:** Preserve `width: "100%"` whenever `theme.dockMode === "appbar" || !customizerOpen`.
- **Status:** **FIXED & CODE-VERIFIED** (`src/App.tsx` updated; `npm run check` passing post-final edit).

---

### `BUG-727` — Release Build Omitted `custom-protocol` Feature & Startup Double-Spawned Watchdog Race
- **Severity:** **Critical (P0 Release Blocker)**
- **Classification:** **CONFIRMED LIVE** (discovered during post-fix Safe Mode verification of `BUG-722`)
- **Affected Subsystem:** B8 (Packaging & Startup Synchronization)
- **Affected Files:** [Cargo.toml](file:///D:/LiquidTaskbar/src-tauri/Cargo.toml), [build-release.ps1](file:///D:/LiquidTaskbar/build-release.ps1), [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx)
- **Reproduction Steps:**
  1. Build portable release via `.\build-release.ps1` without Vite dev server running.
  2. Launch `dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`; inspect WebView2 URL and `winRect`.
  3. Enable `custom-protocol` so React mounts, then run `test-watchdog-failclosed.ps1` Case 4 (`watchdog_ready_timeout`).
- **Expected Behavior:** Packaged release loads embedded `../dist` (`http://tauri.localhost/`), mounts React cleanly, computes dynamic `dockRect` (including `+54px` Safe-Mode shift), and does not double-spawn `taskbar_stub_sleep.exe` after `setup()` enters Safe Mode.
- **Actual Behavior:** Without `custom-protocol`, Tauri v2 kept `cfg(dev)` active in `--release`, opening `http://localhost:1420/` (blank window at placeholder `760x62`). Once `custom-protocol` was enabled, React's mount `useEffect` immediately re-invoked `set_native_taskbar_hidden(true)`, racing `case4-timeout` (`wd=1`).
- **Fix Applied:** Added `custom-protocol = ["tauri/custom-protocol"]` in [Cargo.toml](file:///D:/LiquidTaskbar/src-tauri/Cargo.toml), updated [build-release.ps1](file:///D:/LiquidTaskbar/build-release.ps1) to pass `--features custom-protocol`, and updated [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) initial mount sync to query `get_watchdog_status` when `theme.hideNativeTaskbar` is `true` instead of re-spawning the helper.
- **Status:** **FIXED & RUNTIME-VERIFIED POST-EDIT** (CDP URL `http://tauri.localhost/`, `smoke-release.ps1` `dockRect=715x60`, `test-watchdog-failclosed.ps1` `10/10` including Case 4 `watchdogs=0`, `test-watchdog-recovery.ps1` `7/7`, and `BUG-722` `clearancePx=16`).
