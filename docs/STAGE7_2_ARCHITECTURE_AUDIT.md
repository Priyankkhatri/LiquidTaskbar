# LiquidTaskbar Stage 7.2 — Architecture & Resource Lifecycle Inventory

## 1. Subsystem Dependency Topology

```text
+-------------------------------------------------------------------------+
| React 19 + TypeScript Frontend (src/)                                   |
|  - App.tsx: ThemeConfig/PinnedApps state, timers (450ms env, 2.5s sys), |
|    QA control listener, delegated [data-tooltip], DockItem hover motion |
|  - LiquidGlassSurface.tsx -> LiquidGlassRenderer.ts (WebGL1 3x FBOs)    |
|  - LiquidBackdropCanvas.tsx -> lensLut.ts + LiquidGlassFilter.tsx       |
|  - CustomizerPanel.tsx, DockContextMenu.tsx, MediaControls.tsx,         |
|    SystemTrayCluster.tsx, usePersistentState.ts, themeMigration.ts      |
+-------------------------------------------------------------------------+
          | Tauri 2 IPC (invoke / emit) & WebView2 HWND
          v
+-------------------------------------------------------------------------+
| Tauri 2 Rust Core (src-tauri/src/)                                      |
|  - lib.rs: setup lifecycle, single-instance guard, TaskbarRestoreGuard, |
|    140ms wake/display/outside-click emitter thread                      |
|  - win32_shell.rs: PE32+ validation, fail-closed watchdog orchestration,|
|    Shell_TrayWnd / SPI_SETWORKAREA / SHAppBarMessage, 512x48 GDI        |
|    StretchBlt capture, debug capture bridge                             |
|  - win32_windows.rs: EnumWindows, DWMWA_CLOAKED, ICON_CACHE (256 cap),  |
|    WH_MOUSE_LL outside-click thread, LiquidTaskbarTooltipClass thread   |
|  - win32_system.rs: RAII COM volume, battery, GetIfTable, SendInput     |
+-------------------------------------------------------------------------+
          | CreateProcessW + Inherited HANDLE + Named Events
          v
+-------------------------------------------------------------------------+
| Out-of-Process Recovery Helper (src-tauri/src/bin/taskbar_watchdog.rs) |
|  - GetProcessId handle check + OpenProcess fallback                     |
|  - --ready-event / --stop-event synchronization                         |
|  - WaitForMultipleObjects -> Shell_TrayWnd ShowWindow + SPI_SETWORKAREA |
+-------------------------------------------------------------------------+
```

---

## 2. Resource Ownership & Invalidation Matrix

| Resource | Creator | Owner | Destroyer / Cleanup | Invalidation Triggers | Failure / Fallback Behavior |
| --- | --- | --- | --- | --- | --- |
| Primary Tray Visibility (`Shell_TrayWnd`) | Windows Explorer | `win32_shell.rs` + `taskbar_watchdog.rs` | `set_native_taskbar_visible(true)`, `restore_shell_on_termination()`, `recover_taskbar_and_workarea()` | Explorer crash/restart, display reset, Safe Mode trigger | Fail-closed Safe Mode keeps `Shell_TrayWnd` visible; `start_tray_guard` restores if watchdog dies |
| Saved OS Work Area (`SAVED_WORK_AREA`) | `get_or_capture_work_area()` | `win32_shell.rs` Mutex + Watchdog `--work-area` arg | `restore_work_area_inner()` (`SPI_SETWORKAREA`) | Resolution shrink, primary display switch, AppBar active during capture | Clamped via `clamp_work_area_to_monitor()` in both `win32_shell.rs` and `taskbar_watchdog.rs` (Stage 7.2) |
| Dock AppBar Registration | `position_dock()` (`ABM_NEW`/`ABM_SETPOS`) | `APPBAR_REGISTERED` (`win32_shell.rs`) | `unregister_appbar()` (`ABM_REMOVE`) + `restore_shell_on_termination()` | Explorer restart clears OS AppBar table while `APPBAR_REGISTERED` stayed `true` | `reposition_dock_if_display_changed()` detects `Shell_TrayWnd` HWND change, resets flag, and resyncs; expands work area on AppBar removal |
| Watchdog Process + Named Events | `ensure_watchdog_started()` | `WATCHDOG_STATE` Mutex | `stop_watchdog_inner()` (`SetEvent` + `CloseHandle` + `wait`) | Watchdog killed, missing/corrupt PE, `1800ms` handshake timeout | Respawn once in `start_tray_guard`; on failure, immediately restore `Shell_TrayWnd` (Safe Mode); initial mount uses `get_watchdog_status` to avoid duplicate spawn |
| Single-Instance Mutex & Protocol Bundle | `lib.rs` (`CreateMutexW`) / `Cargo.toml` (`custom-protocol`) | OS kernel handle in `lib.rs` | `CloseHandle` on clean shutdown | Duplicate app launch / unbundled `--release` build | Second launch exits cleanly (`0`); `custom-protocol` embeds `dist/` in portable release (`http://tauri.localhost/`) |
| WebGL 1 Context, Shaders & 3 FBOs | `LiquidGlassRenderer` ctor / `resize()` | `LiquidGlassSurface` `rendererRef` | `LiquidGlassRenderer.dispose()` | GPU reset (`webglcontextlost`), DPR/canvas resize, unmount | Switches to `LiquidBackdropCanvas` (`webglFallback` / `webglContextLost`); restores on `webglcontextrestored` |
| Desktop Backdrop RGBA Buffer (`512×48`) | `capture_dock_backdrop_raw_sized()` (GDI DIB + `StretchBlt`) | `DeleteDC` / `DeleteObject` / `ReleaseDC` per call; JS `rgbaBufRef` reused | Scoped GDI cleanup each capture | `WDA_NONE` vs `WDA_EXCLUDEFROMCAPTURE`, open Customizer drawer (`DOCK_PILL_PHYS_H`) | Skips texture upload when FNV-1a `frameHash` matches |
| `WH_MOUSE_LL` Hook Thread | `start_outside_click_hook()` | `win32_windows.rs` (`HOOK_STARTED`, lock-free bounds atomics) | `stop_outside_click_hook()` via `restore_shell_on_termination()` & `RunEvent::Exit` | App exit, panic, Ctrl+C | Short-circuits if `is_shutdown_in_progress()`; foreground-change polling acts as backup |
| Native Tooltip Window (`LiquidTaskbarTooltipClass`) | `ensure_tooltip_thread()` | `win32_windows.rs` thread + `TOOLTIP_DATA` Mutex | `WM_CLOSE` / `DestroyWindow` / `WM_QUIT` on shutdown | Dock hide, fullscreen, button unhover, mousedown | Cleans up on dock hide and exit |
| `ICON_CACHE` (`<= 256` entries) | `extract_icon_for_window()` | `win32_windows.rs` Mutex (`HashMap`) | Closed `hwnd:*` pruning in `list_open_windows` + 256 cap | Process exit / window close | Never caches `None`; re-extracts on next poll |
| Persisted Theme & Pinned Apps | `usePersistentState.ts` + `themeMigration.ts` | Browser `localStorage` | User Reset / migration | Corrupt JSON, array/object mismatch, legacy v7 schema | Field-level sanitization preserves valid keys cleanly |
