# LiquidTaskbar Stage 7.3 — Architecture & Resource Lifecycle Audit

**Audit Date:** `2026-12-15`
**Scope:** Full read-only inspection of `src/`, `src-tauri/src/`, `scripts/qa/`, `build-release.ps1`, `Cargo.toml`, and `docs/`.

---

## 1. End-to-End Dependency & Runtime Map

```text
+-----------------------------------------------------------------------------+
| React 19 Frontend (src/)                                                    |
|  - App.tsx: persistent theme/pins, 450ms env poll, 2500ms sys/mem poll,     |
|    blur/Escape handlers, [data-tooltip] delegation, shouldShowDock gate,    |
|    240ms hide timer -> set_dock_visible, QA event bridge (DEV only)         |
|  - LiquidGlassSurface.tsx -> LiquidGlassRenderer.ts (WebGL1, 3 FBOs, 90ms)  |
|  - LiquidBackdropCanvas.tsx -> lensLut.ts + LiquidGlassFilter.tsx (90ms)    |
|  - DockItem.tsx (useMotionValue/useSpring hover 1.16x/-3px), DockContextMenu |
|  - CustomizerPanel.tsx, MediaControls.tsx, SystemTrayCluster.tsx            |
+-----------------------------------------------------------------------------+
            | Tauri 2 IPC (31 commands) & Events (dock-env-refresh,
            | dock-outside-click, qa-control)
            v
+-----------------------------------------------------------------------------+
| Tauri 2 Core + Win32 Backend (src-tauri/src/)                               |
|  - lib.rs: Local\LiquidTaskbarSingleInstanceMutex, setup(),                 |
|    TaskbarRestoreGuard, 140ms wake/display/outside-click thread, RunEvent::Exit |
|  - win32_shell.rs: PE32+ validation, SetErrorMode, CreateEventW/CreateProcessW |
|    fail-closed watchdog orchestration, Shell_TrayWnd hide/show,             |
|    SPI_GETWORKAREA/SPI_SETWORKAREA, SHAppBarMessage, 600ms start_tray_guard, |
|    512x48 GDI StretchBlt capture, debug freeze/capture bridge               |
|  - win32_windows.rs: EnumWindows + ApplicationFrameWindow/CoreWindow match,  |
|    ICON_CACHE (256), fullscreen detection, WH_MOUSE_LL thread,              |
|    LiquidTaskbarTooltipClass thread (DPI-scaled GDI), activation/min/close  |
|  - win32_system.rs: Power/COM audio/IPHelper polls, SendInput media/hotkeys,|
|    HKCU Run registry read/write                                             |
+-----------------------------------------------------------------------------+
            | Inherited Process Handle + Named Ready/Stop Events + Args
            v
+-----------------------------------------------------------------------------+
| Independent Recovery Binary (src-tauri/src/bin/taskbar_watchdog.rs)         |
|  - GetProcessId inherited handle check + OpenProcess fallback               |
|  - WaitForMultipleObjects(stop_event, parent_proc) + console ctrl handler   |
|  - Restores Shell_TrayWnd/Shell_SecondaryTrayWnd + clamped SPI_SETWORKAREA  |
+-----------------------------------------------------------------------------+
```

---

## 2. Ownership & Source-of-Truth Matrix (10 Critical Subsystems)

| # | Subsystem | Authoritative Owner | Secondary / Mirror Consumers | Lifecycle & Cleanup | Duplicated / Conflicting Truths Found |
| --- | --- | --- | --- | --- | --- |
| 1 | **Native Taskbar Visibility** | `win32_shell.rs` (`NATIVE_TASKBAR_HIDDEN` + `ShowWindow(Shell_TrayWnd)`) & `taskbar_watchdog.rs` | `App.tsx` (`nativeTaskbarHidden` state + `theme.hideNativeTaskbar`) | Hidden only after fail-closed watchdog ready; restored on `WM_CLOSE`, `Drop`, panic, `SetConsoleCtrlHandler`, watchdog recovery | Resolved in Phase J: `start_tray_guard()` (`600ms`) hides restarted `Shell_TrayWnd` and triggers work-area/AppBar re-sync safely |
| 2 | **Dock Positioning** | `win32_shell.rs` (`POSITION_LOCK`, `position_dock`, `LAST_LAYOUT`) + `lib.rs` `140ms` `reposition_dock_if_display_changed` | `App.tsx` (`configure_dock` effect computing `dockWidth`, `windowHeight`, `marginBottom`) | Serialized by `POSITION_LOCK` across IPC and the `140ms` monitor/Explorer guard; synced on theme and environment changes | Resolved in Phase J: `POSITION_LOCK` eliminates `140ms` wake races against IPC AppBar->Floating transitions |
| 3 | **Work Area Modifications** | `win32_shell.rs` (`SAVED_WORK_AREA`, `SPI_SETWORKAREA`, `SHAppBarMessage`) + `taskbar_watchdog.rs` | None (`App.tsx` only selects `"floating"` vs `"appbar"`) | Captured once before hiding tray / removing AppBar; restored with `clamp_work_area_to_monitor()` | Resolved in Phase J: `ABM_NEW != 0` and `ABM_SETPOS != 0` return-value checks ensure AppBar retries after Explorer restarts |
| 4 | **Watchdog Lifecycle** | `win32_shell.rs` (`WATCHDOG_STATE`, `WATCHDOG_LAST_ERROR`) | `App.tsx` (`get_watchdog_status` on mount) | Fail-closed PE32+ check -> `CreateProcessW` -> `1800ms` Ready handshake -> `stop_watchdog_inner()` | Stage 7.2 `didMountTaskbarSyncRef` removed mount double-spawn race cleanly |
| 5 | **Monitor Detection** | `win32_shell.rs` (`MonitorFromPoint(0,0)`), `win32_windows.rs` (`MonitorFromWindow`/`MonitorFromPoint`) | `App.tsx` (none; delegates to Rust) | Queried dynamically on position/fullscreen/tooltip events | Single primary monitor assumption by design (secondary dock deferred) |
| 6 | **Window Creation** | Tauri (`tauri.conf.json` `main` window) + `win32_windows.rs` (`LiquidTaskbarTooltipClass` popup HWND) | `App.tsx` (`set_dock_visible` show/hide after 240ms) | Main HWND destroyed by Tauri; tooltip HWND closed via `stop_outside_click_hook()` + `WM_DESTROY` | Clean (`WM_DESTROY` clears `TOOLTIP_HWND` and exits message loop) |
| 7 | **Tooltip Lifecycle** | `App.tsx` (`tooltipTargetRef`, `tooltipVisibleRef`, `tooltipTimerRef`) + `win32_windows.rs` | Child buttons via `[data-tooltip]` delegation | `dismissTooltip()` on mouseLeave, mouseDown, `!shouldShowDock \|\| isFullscreen`, `ctxMenu`, `blur` | First-ever call when `TOOLTIP_HWND == 0` relies on thread initial `WM_APP_SHOW_TOOLTIP`; empty text clears payload cleanly |
| 8 | **Backdrop Sampling** | `win32_shell.rs` (`capture_dock_backdrop_raw_sized` 512x48 GDI `StretchBlt`) | `LiquidGlassSurface.tsx` (`90ms`), `LiquidBackdropCanvas.tsx` (`90ms`) | Ephemeral GDI DC/DIB per call; both WebGL and Canvas reuse typed buffers and deduplicate by `frameHash` | Resolved in Phase J (`BUG-732`): `LiquidBackdropCanvas` now uses `srcBufRef`, `frameHash` + size/strength dedup, and `callbacksRef` |
| 9 | **WebGL Context Lifecycle** | `LiquidGlassSurface.tsx` (`rendererRef`, `MODULE_LIFECYCLE`) + `LiquidGlassRenderer.ts` | `App.tsx` (`rendererMode`, `webglFallback`, `webglContextLost`) | Single WebGL1 context + 3 FBOs (`bg`, `blurA`, `blurB`) destroyed cleanly in `dispose()` with `canvas` shrunk to `1x1` (without `loseContext()` under StrictMode) | Resolved in Phase J (`BUG-733` & `BUG-734`): `onRendererModeChange` resets `webglContextLost`, and `dispose()` releases swapchain memory safely |
| 10 | **Theme & Settings Persistence** | `usePersistentState.ts` + `themeMigration.ts` (`localStorage`) | `CustomizerPanel.tsx`, `App.tsx` | Synchronous lazy read + field clamping (`sanitizeThemeConfig`) + migration flags | Note: `theme.tintColor` / `accentColor` affect Canvas fallback CSS tint but are ignored by `buildDockShaderConfig` (by design in neutral Stage 5/6 glass); `Clear Glass` `glassOpacity=0.02` is below slider `min=0.05` |

---

## 3. Initial Audit Candidate Areas Requiring Live Investigation (Phases B–H)

1. **`BUG-728` Candidate (Shell / Explorer Restart):** When `explorer.exe` restarts in `floating` mode with `hideNativeTaskbar = true`, `Shell_TrayWnd` resets `SPI_SETWORKAREA` to `0,0,1920,1032`, and `start_tray_guard()` hides `Shell_TrayWnd` **without** re-expanding `SPI_SETWORKAREA` (`expand_work_area_to_fullscreen()`). Also verify AppBar recovery across Explorer restart.
2. **`BUG-729` Candidate (Windows Sleep / Resume):** Verify timer/polling/WebGL context/display/tray behavior across power-state transitions (`WM_POWERBROADCAST` or hardware availability check).
3. **`BUG-730` Candidate (Mixed-DPI Display Scaling):** Hardware currently runs both `DISPLAY1` and `DISPLAY6` at `96 DPI` — inspect coordinate/DPR/font math (`viewport`, `clamp`, tooltip `scale`) cleanly and test if non-96 DPI scaling can be safely exercised or mark `NOT TESTED` honestly.
4. **Phase H Investigation (`74/75` Outside-Click Dismissal):** Instrument the exact `WM_LBUTTONDOWN` -> `lib.rs` `140ms` wake loop -> `dock-outside-click` -> `DockContextMenu` `<AnimatePresence>` unmount latency vs the `240ms` poll in `stage71-extended-soak.ps1` to establish root cause quantitatively.
5. **Phase C/D/E/F Investigation:** Stress-test `100x` hide/show, `100x` themes, `100x` renderer switches, `50x` Customizer toggles (`customizer-drawer` clipping audit!), `50x` dock edge/mode changes, all 11 visual backdrop patterns, and extended idle/interaction resource telemetry (including clarifying initial WebView2 `128 -> 161 MB` warmup vs steady-state behavior).
