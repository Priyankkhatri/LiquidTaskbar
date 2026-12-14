# Independent Taskbar Recovery Watchdog Architecture

## Why an Out-of-Process Watchdog Is Required

In-process cleanup handlers in `src-tauri/src/lib.rs` and `src-tauri/src/win32_shell.rs` (`RunEvent::Exit`, `TaskbarRestoreGuard` `Drop`, `SetConsoleCtrlHandler`, and a chained panic hook) cover normal exits, `Ctrl+C`/`Ctrl+Break`, console closes, and Rust panics. However, an immediate termination such as `TerminateProcess` or clicking **End Task** in Task Manager bypasses userspace unwind and cleanup callbacks completely.

To prevent the Windows primary taskbar (`Shell_TrayWnd`) and primary work area (`SPI_SETWORKAREA`) from remaining hidden or expanded after an abrupt exit, `LiquidTaskbar` pairs with a standalone helper binary: `taskbar-watchdog.exe` (`src-tauri/src/bin/taskbar_watchdog.rs`).

## Architecture & Lifecycle

1. **Launch Before Hiding (`set_native_taskbar_visible(false)` — Fail-Closed):**
   - `get_or_capture_work_area()` queries and saves the original primary work area rectangle via `SPI_GETWORKAREA` before any modification.
   - Before calling `Command::spawn()`, `validate_pe_executable()` inspects the binary header directly (`MZ` signature, in-bounds `e_lfanew`, `PE\0\0` signature, `0x8664` AMD64 machine, `0x0002` executable non-DLL bit, `0x020B` PE32+ optional header) and rejects malformed binaries cleanly without invoking `CreateProcess` or triggering Windows' *"Unsupported 16-Bit Application"* popup. `apply_process_error_mode_safeguard()` additionally sets `SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX)` as defense-in-depth.
   - `ensure_watchdog_started()` creates manual-reset named events (`stop_event` + `ready_event` via `CreateEventW`), duplicates an inheritable kernel handle (`DuplicateHandle(..., PROCESS_SYNCHRONIZE.0 | PROCESS_QUERY_LIMITED_INFORMATION.0, true, ...)`), and spawns the colocated `taskbar-watchdog.exe` (`CREATE_NO_WINDOW`) passing `--pid`, `--parent-handle`, `--stop-event`, `--ready-event`, and `--work-area`.
   - Parent blocks in `WaitForMultipleObjects(&[ready_handle, child_raw], false, 1800)`. Only explicit readiness (`WAIT_OBJECT_0`) allows `ShowWindow(Shell_TrayWnd, SW_HIDE)` and `SPI_SETWORKAREA`; premature exit (`WAIT_OBJECT_0 + 1`) or timeout cleans up and aborts **without hiding the native taskbar** (Safe Mode).
2. **Kernel Synchronization & Handle Validation (`taskbar_watchdog.rs`):**
   - Validates the inherited `--parent-handle` using **both** `GetHandleInformation` and `GetProcessId(candidate) == expected_pid` (requires `PROCESS_QUERY_LIMITED_INFORMATION`). On mismatch or invalid handle, rejects/closes the candidate and falls back to `OpenProcess(PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, false, pid)`.
   - Calls `OpenEventW` on `--stop-event` and `--ready-event`; signals `SetEvent(ready_event)` **only** after handle validation and stop-event setup succeed, right before entering `WaitForMultipleObjects(&[stop_event, proc_handle], false, INFINITE)`.
   - Exposes `get_watchdog_status()` IPC returning `{ active, pid, lastError, safeMode, nativeTaskbarHidden }`.
3. **Recovery Paths:**
   - **Abrupt termination (`TerminateProcess`, Task Manager End Task, crash):** The kernel signals `proc_handle` (`WAIT_OBJECT_0 + 1`). `taskbar-watchdog.exe` immediately invokes `recover_taskbar_and_workarea()`:
     - Enumerates top-level windows (`EnumWindows`) and shows `Shell_TrayWnd` and any `Shell_SecondaryTrayWnd` via `ShowWindow(..., SW_SHOWNOACTIVATE)`.
     - Calls `FindWindowW("Shell_TrayWnd", ...)` + `ShowWindow(..., SW_SHOWNOACTIVATE)` as a fallback lookup.
     - Restores the passed work area rectangle with `SystemParametersInfoW(SPI_SETWORKAREA, ..., SPIF_SENDCHANGE)`.
     - Never calls `SHAppBarMessage(ABM_SETSTATE, ...)` — preserving the user's Windows auto-hide preference.
   - **Normal shutdown (`set_native_taskbar_visible(true)` / `RunEvent::Exit`):** `stop_watchdog()` restores `Shell_TrayWnd` + `SPI_SETWORKAREA` in-process first, signals `stop_event`, waits briefly, and cleans up handles so `taskbar-watchdog.exe` sees `WAIT_OBJECT_0` and exits cleanly without redundant flicker or orphaned helpers.
   - **Mid-run helper termination / respawn:** `start_tray_guard()` periodically checks watchdog health while `NATIVE_TASKBAR_HIDDEN` is true and attempts fail-closed respawn (`ensure_watchdog_started()`). If respawn fails, it immediately calls `set_native_taskbar_visible(true)` to restore the native taskbar rather than leaving `Shell_TrayWnd` hidden unguarded.
   - **Helper startup / handshake failure:** If `taskbar-watchdog.exe` is missing, corrupt, exits early, or times out (`1800ms`), `ensure_watchdog_started()` logs the failure, kills/reaps any hung helper, keeps `Shell_TrayWnd` visible and `SPI_SETWORKAREA` untouched, and lets `LiquidTaskbar` run safely (`safeMode: true`).
   - **Dead / missing PID at startup:** When `--ready-event` is passed and `OpenProcess` fails, `taskbar-watchdog.exe` aborts non-zero without signaling readiness so the parent stays in Safe Mode; in standalone CLI recovery (`--ready-event` omitted), missing/dead PIDs recover `Shell_TrayWnd` + work area immediately and exit `0`.
   - **Windows session events:** Registers `SetConsoleCtrlHandler` handling `CTRL_C_EVENT`, `CTRL_BREAK_EVENT`, `CTRL_CLOSE_EVENT`, `CTRL_LOGOFF_EVENT`, and `CTRL_SHUTDOWN_EVENT` with an idempotent `RECOVERED` atomic guard.

## Known Recovery Limitations

- **Power loss / hard BSOD / kernel panic:** No software watchdog survives instantaneous power cut; Windows Explorer rebuilds shell state cleanly on the next login.
- **Both processes terminated simultaneously:** If an elevated operator or script forcibly kills *both* `liquid-taskbar.exe` and `taskbar-watchdog.exe` back-to-back within the kernel wait window, recovery will not run until Explorer/shell restart or running `taskbar-watchdog.exe --pid <dead_pid> --work-area ...`.
- **Same-session Explorer restart:** Because Explorer's newly recreated `Shell_TrayWnd` starts visible on `TaskbarCreated`, `start_tray_guard()` keeps `Shell_SecondaryTrayWnd` visible; interactive session sign-out/shutdown and Explorer restart were not forced in automated headless runs, though `CTRL_LOGOFF_EVENT` / `CTRL_SHUTDOWN_EVENT` and missing-PID fallback paths are implemented cleanly in code.
