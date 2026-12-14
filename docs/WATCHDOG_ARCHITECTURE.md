# Independent Taskbar Recovery Watchdog Architecture

## Why an Out-of-Process Watchdog Is Required

In-process cleanup handlers in `src-tauri/src/lib.rs` and `src-tauri/src/win32_shell.rs` (`RunEvent::Exit`, `TaskbarRestoreGuard` `Drop`, `SetConsoleCtrlHandler`, and a chained panic hook) cover normal exits, `Ctrl+C`/`Ctrl+Break`, console closes, and Rust panics. However, an immediate termination such as `TerminateProcess` or clicking **End Task** in Task Manager bypasses userspace unwind and cleanup callbacks completely.

To prevent the Windows primary taskbar (`Shell_TrayWnd`) and primary work area (`SPI_SETWORKAREA`) from remaining hidden or expanded after an abrupt exit, `LiquidTaskbar` pairs with a standalone helper binary: `taskbar-watchdog.exe` (`src-tauri/src/bin/taskbar_watchdog.rs`).

## Architecture & Lifecycle

1. **Launch Before Hiding (`set_native_taskbar_visible(false)`):**
   - `get_or_capture_work_area()` queries and saves the original primary work area rectangle via `SPI_GETWORKAREA` before any modification.
   - `ensure_watchdog_started()` creates a unique manual-reset named synchronization event (`CreateEventW`), duplicates an inheritable kernel handle to the main process (`DuplicateHandle(..., PROCESS_SYNCHRONIZE.0, true, ...)`), and spawns `taskbar-watchdog.exe` (`CREATE_NO_WINDOW`) passing `--pid <main_pid>`, `--parent-handle <handle_raw>`, `--work-area <left>,<top>,<right>,<bottom>`, and `--stop-event <event_name>` **before** `ShowWindow(Shell_TrayWnd, SW_HIDE)` or `SPI_SETWORKAREA` runs.
2. **Kernel Synchronization (`taskbar_watchdog.rs`):**
   - Validates the inherited `--parent-handle` with `GetHandleInformation` and uses it directly in `WaitForMultipleObjects(&[stop_event, proc_handle], false, INFINITE)`, falling back to `OpenProcess(PROCESS_SYNCHRONIZE, false, pid)` when invoked standalone with `--pid`.
   - Calls `OpenEventW` on the stop event (`SYNCHRONIZATION_ACCESS_RIGHTS(0x0010_0000) | EVENT_MODIFY_STATE`).
3. **Recovery Paths:**
   - **Abrupt termination (`TerminateProcess`, Task Manager End Task, crash):** The kernel signals `proc_handle` (`WAIT_OBJECT_0 + 1`). `taskbar-watchdog.exe` immediately invokes `recover_taskbar_and_workarea()`:
     - Enumerates top-level windows (`EnumWindows`) and shows `Shell_TrayWnd` and any `Shell_SecondaryTrayWnd` via `ShowWindow(..., SW_SHOWNOACTIVATE)`.
     - Calls `FindWindowW("Shell_TrayWnd", ...)` + `ShowWindow(..., SW_SHOWNOACTIVATE)` as a fallback lookup.
     - Restores the passed work area rectangle with `SystemParametersInfoW(SPI_SETWORKAREA, ..., SPIF_SENDCHANGE)`.
     - Never calls `SHAppBarMessage(ABM_SETSTATE, ...)` — preserving the user's Windows auto-hide preference.
   - **Normal shutdown (`set_native_taskbar_visible(true)` / `RunEvent::Exit`):** `stop_watchdog()` restores `Shell_TrayWnd` + `SPI_SETWORKAREA` in-process first, signals `stop_event`, waits briefly, and cleans up handles so `taskbar-watchdog.exe` sees `WAIT_OBJECT_0` and exits cleanly without redundant flicker or orphaned helpers.
   - **Mid-run helper termination / respawn:** `start_tray_guard()` periodically checks `watchdog_status()` while `NATIVE_TASKBAR_HIDDEN` is true and respawns `taskbar-watchdog.exe` if an external actor terminates the helper.
   - **Helper startup failure:** Under debug test override (`LIQUID_TASKBAR_WATCHDOG_PATH`) or if `taskbar-watchdog.exe` cannot be located/spawned, `ensure_watchdog_started()` logs and returns `false` without crashing; in-process `RunEvent::Exit`, `TaskbarRestoreGuard`, `SetConsoleCtrlHandler`, and panic hook remain active and restore `Shell_TrayWnd` + `SPI_SETWORKAREA` cleanly.
   - **Dead / missing PID at startup:** If `OpenProcess(PROCESS_SYNCHRONIZE, ...)` fails because the parent died before the watchdog opened its handle (and no valid inherited `--parent-handle` exists), `taskbar-watchdog.exe` recovers immediately and exits cleanly (`exitCode = 0`).
   - **Windows session events:** Registers `SetConsoleCtrlHandler` handling `CTRL_C_EVENT`, `CTRL_BREAK_EVENT`, `CTRL_CLOSE_EVENT`, `CTRL_LOGOFF_EVENT`, and `CTRL_SHUTDOWN_EVENT` with an idempotent `RECOVERED` atomic guard.

## Known Recovery Limitations

- **Power loss / hard BSOD / kernel panic:** No software watchdog survives instantaneous power cut; Windows Explorer rebuilds shell state cleanly on the next login.
- **Both processes terminated simultaneously:** If an elevated operator or script forcibly kills *both* `liquid-taskbar.exe` and `taskbar-watchdog.exe` back-to-back within the kernel wait window, recovery will not run until Explorer/shell restart or running `taskbar-watchdog.exe --pid <dead_pid> --work-area ...`.
- **Same-session Explorer restart:** Because Explorer's newly recreated `Shell_TrayWnd` starts visible on `TaskbarCreated`, `start_tray_guard()` keeps `Shell_SecondaryTrayWnd` visible; interactive session sign-out/shutdown and Explorer restart were not forced in automated headless runs, though `CTRL_LOGOFF_EVENT` / `CTRL_SHUTDOWN_EVENT` and missing-PID fallback paths are implemented cleanly in code.
