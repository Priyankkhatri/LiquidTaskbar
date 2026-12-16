# LiquidTaskbar — Native Taskbar Restoration Root-Cause Report

**Project:** `D:\LiquidTaskbar`  
**OS Environment:** Windows 11 26H2 (64-bit), `DISPLAY1` (`1920x1080` primary) + `DISPLAY6` (`1440x900` secondary)  
**Stage:** Pre-fix Root-Cause Analysis

---

## 1. Live Windows Shell Reproduction State

Collected directly from the live system when neither `liquid-taskbar.exe` nor `taskbar-watchdog.exe` was running:

| Field | Primary Display (`\\.\DISPLAY1`) | Secondary Display (`\\.\DISPLAY6`) |
|---|---|---|
| Native Taskbar Class | `Shell_TrayWnd` | `Shell_SecondaryTrayWnd` |
| Taskbar HWND | `131330` (`valid=True`, `iconic=False`) | `65826` (`valid=True`, `iconic=False`) |
| Owning Explorer PID | `7548` (`StartTime: 08:58:00`) | `7548` (`StartTime: 08:58:00`) |
| Visibility (`IsWindowVisible`) | **`False`** (style `0x86000000`, missing `WS_VISIBLE`) | `True` |
| Taskbar Rect | `(0, 1032, 1920, 1080)` | `(1920, 794, 3360, 842)` |
| Monitor Bounds (`rcMonitor`) | `(0, 0, 1920, 1080)` | `(1920, -58, 3360, 842)` |
| Monitor Work Area (`rcWork` / `SPI_GETWORKAREA`) | `(0, 0, 1920, 1032)` | `(1920, -58, 3360, 794)` |
| Windows Auto-Hide (`ABM_GETSTATE`) | `0` (Disabled) | `0` (Disabled) |
| LiquidTaskbar / Watchdog Running | **No (`0` processes)** | **No (`0` processes)** |
| Recovery Test (`ShowWindow(131330, SW_SHOWNOACTIVATE)`) | Restored immediately (`vis=True`, style `0x96000000`) | Already `vis=True` |

### Why Primary Disappeared While Secondary Remained Visible
1. LiquidTaskbar intentionally hides **only** `Shell_TrayWnd` on the primary display while explicitly keeping `Shell_SecondaryTrayWnd` visible (`enum_tray_windows_cb` in `src-tauri/src/win32_shell.rs:593–598` and `start_tray_guard` at `761–766`).
2. Notably, `SPI_GETWORKAREA` **had already been restored** to `(0, 0, 1920, 1032)` and `taskbar-watchdog.exe` **had already exited**, proving that a shutdown/restore sequence ran partially or raced rather than hard-crashing without cleanup.

---

## 2. Empirical Windows 11 Auto-Hide Probe

Measured on this host before modifying code:

- With `ABM_STATE = 0`: `IsWindowVisible(Shell_TrayWnd) == True`, `rect = (0, 1032, 1920, 1080)`, `workArea = (0, 0, 1920, 1032)`.
- With `ABM_STATE = 1` (`ABS_AUTOHIDE`): `IsWindowVisible(Shell_TrayWnd) == True`, `rect = (0, 1078, 1920, 1126)` (slid offscreen cleanly), `workArea = (0, 0, 1920, 1080)`.

**Conclusion:** Windows 11 keeps `WS_VISIBLE` set even when Windows Auto-Hide is active. Clearing LiquidTaskbar's `SW_HIDE` via `ShowWindow(..., SW_SHOWNOACTIVATE)` does **not** override Windows Auto-Hide positioning or mutate `ABM_SETSTATE`.

---

## 3. Confirmed Defect Inventory

### BUG-RES-01 (Critical — Primary Root Cause): Unsynchronized `start_tray_guard` Thread Races Shutdown & Re-Hides `Shell_TrayWnd`
- **Location:** `src-tauri/src/win32_shell.rs:743–769` (`start_tray_guard`) vs `678–700` (`restore_shell_on_termination`) and `614–672` (`set_native_taskbar_visible`).
- **Mechanism:**
  1. `start_tray_guard` spawns a detached background thread (`std::thread::spawn`) that loops every `600ms`, holds **no** visibility/transition mutex, and is never canceled or joined on shutdown.
  2. Between checking `if SHUTDOWN_IN_PROGRESS.load(SeqCst)` (`line 757`) and executing `ShowWindow(primary, SW_HIDE)` (`line 763`), or while blocked in `ensure_watchdog_started()` (`watchdog_state().lock()` for up to `1800ms`), `restore_shell_on_termination()` runs:
     - Shows `Shell_TrayWnd` (`line 693`)
     - Restores `SAVED_WORK_AREA` to `(0, 0, 1920, 1032)` (`line 697`)
     - Signals the watchdog's `stop_event` (`stop_watchdog_inner(true)`, `line 699`), causing `taskbar-watchdog.exe` to exit cleanly with `"stop_event_signaled"` **without** running recovery
  3. Any in-flight `tray_guard` iteration finishing `ShowWindow(primary, SW_HIDE)` right before process exit re-hides `Shell_TrayWnd` after both restoration and watchdog termination have completed — matching the exact observed system state (`Shell_TrayWnd vis=False`, `workArea=0,0,1920,1032`, `watchdog=exited`).
  4. The same TOCTOU race also occurs in `set_native_taskbar_visible(true)` because `NATIVE_TASKBAR_HIDDEN.store(false)` runs on `line 666`, **after** `EnumWindows` / `ShowWindow(SW_SHOWNOACTIVATE)` (`lines 655–660`).

### BUG-RES-02 (Critical): Non-Blocking `try_lock` In `stop_watchdog_inner(true)` & Silent Failure During Watchdog Respawn
- **Location:** `src-tauri/src/win32_shell.rs:288–421` & `443–454`.
- **Mechanism:**
  - `ensure_watchdog_started()` holds `watchdog_state().lock()` across process spawn and up to `1800ms` of `WaitForMultipleObjects`.
  - If `restore_shell_on_termination()` runs concurrently, `stop_watchdog_inner(true)` calls `try_lock()` and **silently returns** on contention (`Ok` not obtained), leaving a newly spawned watchdog unstopped or `tray_guard` active without checking `SHUTDOWN_IN_PROGRESS` after acquiring/initializing.

### BUG-RES-03 (High): `taskbar-watchdog.exe` Trusts `stop_event` Without Verifying Shell Visibility
- **Location:** `src-tauri/src/bin/taskbar_watchdog.rs:360–381`.
- **Mechanism:**
  - When `stop_handle` (`Local\LiquidTaskbarWatchdogStop_*`) is signaled (`WAIT_OBJECT_0`), the watchdog immediately sets `"stop_event_signaled"` and exits without verifying `IsWindowVisible(Shell_TrayWnd)` (or waiting cleanly). If any race, Explorer delay, or `ShowWindow` failure left `Shell_TrayWnd` invisible when `stop_event` fired, the watchdog exited without recovering it.

### BUG-RES-04 (High): Watchdog Does Not Remove Stale AppBar Reservation On Forced Termination
- **Location:** `src-tauri/src/bin/taskbar_watchdog.rs:41–70` & `src-tauri/src/win32_shell.rs:378–386`.
- **Mechanism:**
  - When LiquidTaskbar runs in `appbar` mode, `SHAppBarMessage(ABM_NEW / ABM_SETPOS)` registers `main_hwnd` with Explorer.
  - If `liquid-taskbar.exe` is forcibly terminated (`TerminateProcess`), `taskbar-watchdog.exe` does not receive `--dock-hwnd` and never sends `SHAppBarMessage(ABM_REMOVE)` for the dead dock HWND before calling `SPI_SETWORKAREA`.

### BUG-RES-05 (Medium): Work-Area Baseline Poisoning When Launching Over an Already-Hidden `Shell_TrayWnd`
- **Location:** `src-tauri/src/win32_shell.rs:264–285`.
- **Mechanism:**
  - If an external crash left `Shell_TrayWnd` hidden and `SPI_GETWORKAREA` equal to fullscreen `(0,0,1920,1080)` while `ABM_GETSTATE == 0`, `get_or_capture_work_area()` captures `(0,0,1920,1080)` as `SAVED_WORK_AREA`, causing later exits to "restore" fullscreen work area without a reserved taskbar band.
  - Conversely, when switching between `appbar` mode and `floating` mode or during Safe Mode startup over a stale hidden taskbar, Safe Mode left `Shell_TrayWnd` hidden instead of healing visibility.

### BUG-RES-06 (Medium): Multi-Monitor Restoration Missing Explicit Per-Display Verification / Partial-Failure Reporting
- **Location:** `src-tauri/src/win32_shell.rs:689–696` & `src-tauri/src/bin/taskbar_watchdog.rs:41–70`.
- **Mechanism:**
  - Neither main restoration nor watchdog tracks per-display restoration results (`Shell_TrayWnd`, each `Shell_SecondaryTrayWnd`, `IsWindow`, `IsWindowVisible`, monitor device name, owning Explorer PID, retry on non-visible). Partial failures are silently ignored.

### BUG-RES-07 (Low/Medium): Multi-Window Shutdown Flag Not Synchronized With `set_native_taskbar_hidden` IPC / `reposition_dock`
- **Location:** `src-tauri/src/lib.rs:40–43, 502, 535–553`.
- **Mechanism:**
  - Concurrent wake thread (`reposition_dock_if_display_changed` / `ABM_SETPOS`), React IPC (`set_native_taskbar_hidden`), and `tray_guard` have no unified `SHELL_LIFECYCLE_LOCK` preventing hide/AppBar operations after shutdown begins.
