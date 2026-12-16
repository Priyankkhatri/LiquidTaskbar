# LiquidTaskbar — Native Taskbar Restoration Ownership & Fix Summary

**Project:** `D:\LiquidTaskbar`  
**Fixed Defects:** `BUG-RES-01` through `BUG-RES-07` (plus `BUG-RES-08` Explorer-restart UI deadlock & out-of-order async hide discovered during Test 5 QA)

---

## 1. Unified Restoration Ownership Model

1. **Single Serialized Transition Lock (`TASKBAR_OP_LOCK`, `src-tauri/src/win32_shell.rs`):**
   - `set_native_taskbar_visible`, `start_tray_guard`, and `restore_shell_on_termination` serialize taskbar visibility transitions under `TASKBAR_OP_LOCK`.
   - `NATIVE_TASKBAR_HIDDEN.store(false)` is published **before** calling `restore_all_native_taskbars()`, preventing `tray_guard` from racing `SW_HIDE` mid-restore.
   - `start_tray_guard` waits on `TRAY_GUARD_STOP_HANDLE` (`WaitForSingleObject(..., 600)`) instead of uninterruptible sleep, checks `SHUTDOWN_IN_PROGRESS` and `NATIVE_TASKBAR_HIDDEN` under `TASKBAR_OP_LOCK`, and verifies Explorer responsiveness (`is_window_responsive` via `SendMessageTimeoutW(..., WM_NULL, SMTO_ABORTIFHUNG, 150)`) before calling ordered synchronous `ShowWindow(primary, SW_HIDE)`.
   - `restore_shell_on_termination` signals `TRAY_GUARD_STOP_HANDLE`, waits boundedly for `TASKBAR_OP_LOCK` (`<= 320ms` spin `try_lock` so panic/shutdown never self-deadlocks), joins `tray_guard` cleanly (`signal_tray_guard_stop_and_join(false)`), unregisters AppBar (`unregister_appbar`), runs `restore_all_native_taskbars()`, restores `SAVED_WORK_AREA`, and only then stops the watchdog.

2. **Watchdog Crash Recovery & Clean-Shutdown Safety Verification (`src-tauri/src/bin/taskbar_watchdog.rs`):**
   - Receives `--dock-hwnd <raw>` from `ensure_watchdog_started()` (`win32_shell.rs`) and calls `SHAppBarMessage(ABM_REMOVE)` on parent death so `appbar` mode never leaves stale Explorer reservations after `TerminateProcess`.
   - Re-enumerates **live** native taskbars (`Shell_TrayWnd` + every `Shell_SecondaryTrayWnd`) at recovery time via `EnumWindows` + `FindWindowW` (never caches stale HWNDs across Explorer restarts), retrying bounded `ShowWindowAsync(hwnd, SW_SHOWNOACTIVATE)` up to 3× if `!IsWindowVisible` after `ShowWindow`.
   - Never mutates `ABM_SETSTATE`.
   - **Stop-event safety net:** When `stop_event` signals clean shutdown (`WAIT_OBJECT_0`), checks `any_native_taskbar_hidden()`; if any taskbar remains invisible, runs `recover_taskbar_and_workarea()` (`"stop_event_signaled_recovered_hidden"`) before exiting.

3. **Explorer-Restart Deadlock & Out-of-Order Hide Elimination (`src-tauri/src/lib.rs`, `win32_shell.rs`):**
   - Background `wake_thread` checks lock-free `needs_reposition_for_env_change(wake_hwnd)` and dispatches `reposition_dock_if_display_changed` onto Tauri's main UI thread via `wake_handle.run_on_main_thread(...)`, eliminating the cross-thread `POSITION_LOCK` / `SPI_SETWORKAREA(SPIF_SENDCHANGE)` / `SetWindowPos` AB-BA deadlock when Explorer restarts.
   - Replaced `ShowWindowAsync(..., SW_HIDE)` with `is_window_responsive` + synchronous `ShowWindow(..., SW_HIDE)` so queued async hides in Explorer's message pump cannot execute after shutdown restoration.
   - Added `SHUTDOWN_IN_PROGRESS` early guards in `reposition_dock_if_display_changed` and `position_dock`.

4. **Baseline Work-Area Poison Protection & Per-Display Reporting (`win32_shell.rs`, `lib.rs`):**
   - `is_work_area_poisoned_fullscreen` / `derive_fallback_work_area` prevent poisoning `SAVED_WORK_AREA` with `(0,0,1920,1080)` when launching over a previously hidden taskbar with `ABM_GETSTATE == 0`, while preserving `(0,0,1920,1080)` faithfully when Windows Auto-Hide (`ABS_AUTOHIDE`) is enabled.
   - Added `restore_all_native_taskbars() -> RestorationReport` and Tauri command `get_shell_diagnostics() -> ShellDiagnostics` reporting per-display HWND, monitor device name, owning Explorer PID, `valid_hwnd`, `was_visible`, `visible_after`, `restored_ok`, `auto_hide_enabled`, and `error` (continuing across remaining monitors on partial failure).

---

## 2. Modified & Created Files

- **Modified Rust Source:**
  - `src-tauri/src/win32_shell.rs`
  - `src-tauri/src/bin/taskbar_watchdog.rs`
  - `src-tauri/src/lib.rs`
- **Created QA & Docs:**
  - `scripts/qa/test-taskbar-restoration.ps1`
  - `docs/TASKBAR_RESTORATION_ROOT_CAUSE.md`
  - `docs/TASKBAR_RESTORATION_FIX.md`
  - `docs/TASKBAR_RESTORATION_QA.md`
