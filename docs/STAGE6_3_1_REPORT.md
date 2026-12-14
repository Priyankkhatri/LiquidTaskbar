# LiquidTaskbar Stage 6.3.1 Report: Watchdog Fail-Closed Hardening & Distribution Packaging

## 1. Watchdog Fail-Closed Handshake Design

`set_native_taskbar_visible(false)` (`src-tauri/src/win32_shell.rs`) and `taskbar-watchdog.exe` (`src-tauri/src/bin/taskbar_watchdog.rs`) enforce an 8-step **fail-closed** startup contract before `Shell_TrayWnd` or `SPI_SETWORKAREA` can be modified:

1. **Capture Work Area:** `get_or_capture_work_area()` calls `SPI_GETWORKAREA` before any shell change. Failure aborts immediately (`failed_to_capture_work_area`).
2. **Create Synchronization Events, Resolve & Validate Colocated PE32+ Helper:** `ensure_watchdog_started()` creates manual-reset `stop_event` (`Local\LiquidTaskbarWatchdogStop_<pid>_<seq>`) and `ready_event` (`Local\LiquidTaskbarWatchdogReady_<pid>_<seq>`). Release builds resolve **only** the colocated sibling `taskbar-watchdog.exe` in `exe.parent()`. Before calling `CreateProcess` (`Command::spawn()`), `validate_pe_executable()` checks `MZ`, bounds-checked `e_lfanew`, `PE\0\0`, `IMAGE_FILE_MACHINE_AMD64` (`0x8664`), `IMAGE_FILE_EXECUTABLE_IMAGE` (`!IMAGE_FILE_DLL`), and `PE32+` (`0x020B`) optional magic, rejecting malformed binaries cleanly without OS loader dialogs. `apply_process_error_mode_safeguard()` additionally enables `SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX` via `SetErrorMode`.
3. **Duplicate Validated Inheritable Process Handle:** Calls `DuplicateHandle(cur, cur, cur, &mut inherited_proc, PROCESS_SYNCHRONIZE.0 | PROCESS_QUERY_LIMITED_INFORMATION.0, true, ...)`.
4. **Spawn Watchdog (`CREATE_NO_WINDOW`):** Passes `--pid`, `--parent-handle`, `--stop-event`, `--ready-event`, and `--work-area`.
5. **Validate & Open Objects in `taskbar-watchdog.exe`:** Validates `--parent-handle` via `GetHandleInformation` + `GetProcessId`, opens `stop_event` (`OpenEventW`), and opens `ready_event`. If any required object fails (except standalone missing-PID recovery when `--ready-event` is absent), it aborts with a non-zero exit code without signaling readiness.
6. **Bounded Readiness Handshake (`WATCHDOG_READY_TIMEOUT_MS = 1800`):** Parent waits in `WaitForMultipleObjects(&[ready_handle, child_raw], false, 1800)`. Only `WAIT_OBJECT_0` (explicit `SetEvent(ready_h)` right before entering the wait loop) succeeds; premature child exit (`WAIT_OBJECT_0 + 1`) or `WAIT_TIMEOUT` kills/reaps the helper, cleans up handles, records `WATCHDOG_LAST_ERROR`, and returns `Err`.
7. **Conditional Hide & Work-Area Expansion:** `Shell_TrayWnd` is hidden (`SW_HIDE`) and `SPI_SETWORKAREA` expanded **only** when `ensure_watchdog_started()` returns `Ok(())`.
8. **Safe Mode Fallback & Respawn Guard:** On any failure, `Shell_TrayWnd` and `SPI_SETWORKAREA` remain untouched, `get_watchdog_status()` reports `safeMode: true` + `lastError`, and `LiquidTaskbar` continues running safely. Furthermore, if `start_tray_guard()` fails to respawn a killed watchdog while `NATIVE_TASKBAR_HIDDEN` is active, it immediately calls `set_native_taskbar_visible(true)`.

## 2. Inherited Handle Validation (`GetProcessId` + Access Rights Finding)

- **Key Finding During Verification:** A handle duplicated with only `PROCESS_SYNCHRONIZE` (`0x0010_0000`) returns `GetProcessId(candidate) == 0` (`ERROR_ACCESS_DENIED`), causing `taskbar-watchdog.exe` to reject the inherited handle (`"inherited_handle_not_process"`) and silently fall back to `OpenProcess`. Adding **`PROCESS_QUERY_LIMITED_INFORMATION`** (`0x0010_1000`) to `DuplicateHandle` fixed `GetProcessId` validation.
- **Validation Behavior (`taskbar_watchdog.rs`):**
  1. Checks `GetHandleInformation(candidate, &mut flags)` and `GetProcessId(candidate)`.
  2. Compares `handle_pid == expected_pid`.
  3. On mismatch or invalid handle, rejects and closes the wrong handle (`inherited_handle_pid_mismatch` / `inherited_handle_invalid` / `inherited_handle_not_process`) and falls back cleanly to `OpenProcess(PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, false, pid)`.
  4. Runtime telemetry (`--telemetry-file` / `LIQUID_TASKBAR_WATCHDOG_TELEMETRY`) records exact validation mechanism (`inherited_handle_validated`, `open_process_fallback`, or `open_process_failed`).

## 3. Fail-Closed & Failure-Injection Tests (`scripts/qa/test-watchdog-failclosed.ps1`, `scripts/qa/test-watchdog-recovery.ps1`)

All **10/10** Stage 6.3.1 staged Release failure-injection tests (`ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED`, with zero OS `#32770` / 16-bit loader modal dialogs detected), **20/20** Cargo tests (including 7 `pe_validator_*` unit tests), and **7/7** debug recovery tests (`ALL_WATCHDOG_RECOVERY_TESTS_PASSED`) passed:

| Case | Scenario Tested (Real Binary) | Observed Output | Native Tray / Work Area |
| --- | --- | --- | --- |
| 1 | Watchdog binary deleted from staged Release dir | `safeMode=True`, `lastError=watchdog_executable_missing`, `modals=0` | **Kept visible**, `0,0,1920,1080` untouched |
| 2a–2d | Malformed PE binaries (`CORRUPT_NON_PE_BINARY`, bad `PE\0\0`, PE32 `0x010B`, x86 `0x014C`) rejected before `CreateProcess` | `watchdog_invalid_mz_signature`, `watchdog_invalid_pe_signature`, `watchdog_not_pe32_plus: 0x010b`, `watchdog_unsupported_machine_arch: 0x014c`, **`modals=0`** | **Kept visible**, `0,0,1920,1080` untouched |
| 3 | Immediate-exit `/platform:x64` stub (no `--ready-event`) | `lastError=watchdog_exited_before_ready`, `watchdogs=0` | **Kept visible**, `0,0,1920,1080` untouched |
| 4 | Hung `/platform:x64` stub (`30s` sleep) hitting `1800ms` timeout | `lastError=watchdog_ready_timeout`, `watchdogs=0` (stub killed) | **Kept visible**, `0,0,1920,1080` untouched |
| 5 | Valid inherited handle to **decoy** PID vs `--pid 35236` | `rejected=inherited_handle_pid_mismatch`, `mechanism=open_process_fallback`, `validatedPid=35236`, `survivedDecoyKill=True`, `exitedOnRealKill=True` | Proves watchdog waits on true parent kernel object |
| 6 | Failed `OpenProcess` fallback (`--pid 999999` + `--ready-event`) | `exitCode=2`, `readySignaled=False`, `mechanism=open_process_failed` | Fail-closed; readiness never signaled |
| 7/10 | Staged Release `TerminateProcess` + handle validation | `mechanism=inherited_handle_validated`, `validatedPid=27376`, `mainPid=27376`, `recovered=True` (`elapsedMs=113`) | Restored cleanly (`abm=1`, `0,0,1920,1080`) |
| 8 | Staged Release watchdog killed mid-run & respawned | `oldPid=11708 -> newPid=34892`, parent killed -> recovered | Restored cleanly (`orphans=0`) |
| 9 | Staged Release normal `WM_CLOSE` exit | `cleanExit=True`, `exitCode=0`, `orphans=0` | Restored cleanly (`0,0,1920,1080`) |
| Debug 6–7 | Main-thread `panic!` unwind (`--debug-panic`) & `taskkill /F` | `hidDuringRun=True`, `exited=True`, `orphans=0` | Restored cleanly (`abmState=1`) |

## 4. Missing-Helper Recovery Behavior

- If `taskbar-watchdog.exe` is missing, corrupt, exits immediately, or hangs past `1800ms`, `set_native_taskbar_visible(false)` **never hides `Shell_TrayWnd` and never modifies `SPI_SETWORKAREA`**.
- `LiquidTaskbar` continues operating in Safe Mode (`get_watchdog_status()` reports `safeMode: true`, `lastError: Some(...)`).
- Packaging (`scripts/package-portable.ps1`) and smoke verification (`scripts/qa/smoke-release.ps1`) both explicitly **abort and fail** if `taskbar-watchdog.exe` is missing from build/package directories.

## 5. Portable Package Contents (`scripts/package-portable.ps1`)

Staged in `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\` and archived to `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64.zip` (**`6,171,057 bytes`**):

- `liquid-taskbar.exe` — `21,572,882 bytes` (`sha256: 6812ad56a6a7...`)
- `taskbar-watchdog.exe` — `1,282,194 bytes` (`sha256: 2f19ba894ce7...`)
- `WebView2Loader.dll` — `160,880 bytes` (`sha256: 86545b66cdb0...`)
- `resources/icon.ico` (`125 bytes`), `resources/icon.png` (`103 bytes`), `resources/tauri.conf.json` (`754 bytes`)
- `README.md` (`3,777 bytes`), `THIRD_PARTY_LICENSES.md` (`1,642 bytes`), `WATCHDOG_ARCHITECTURE.md` (`5,065 bytes`), and generated `manifest.json` (SHA-256 checksums + byte sizes).

## 6. Staged Release Smoke Test (`scripts/qa/smoke-release.ps1`)

Executed directly from `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\`:
- **Portable package (`6,190,694 bytes` zip):** `liquid-taskbar.exe` (`21,684,057 bytes`), `taskbar-watchdog.exe` (`1,282,188 bytes`), `WebView2Loader.dll` (`160,880 bytes`), `resources/*`, docs, and `manifest.json`.
- **Startup & Helper Path:** `pid=37288`, `dockRect=760x62`, `watchdogPath=D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\taskbar-watchdog.exe`, `trayHidden=True`, `abm=1`.
- **`TerminateProcess` Recovery:** `terminated=True`, `recovered=True` in **`elapsedMs=156`**, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`.

## 7. Build & Verification Results

- `npm run check`: **Passed** (`tsc --noEmit`, `vite build` `431.42 kB` JS / `7.55 kB` CSS in `397ms`, `test:lut`, `test:webgl`, `test:migration` `6/6`).
- `cargo test`: **Passed** (`20 passed; 0 failed` in `0.78s`, including 7 PE32+ validator unit tests).
- `cargo build --bins`: **Passed** (`2.46s`).
- `cargo build --release --bins` + `package-portable.ps1` (`.\build-release.ps1`): **Passed** (`41.97s` Release compile + portable directory & `.zip` staged).
- `scripts/qa/smoke-release.ps1`: **Passed** (`RELEASE_SMOKE_PASSED`).
- `scripts/qa/test-watchdog-failclosed.ps1`: **Passed** (`ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED`, `modals=0`).
- `scripts/qa/test-watchdog-recovery.ps1`: **Passed** (`ALL_WATCHDOG_RECOVERY_TESTS_PASSED`).

## 8. Remaining Limitations

1. **Physical `DISPLAY6 (1440×900)` Hardware Absence:** Secondary monitor dock live execution remains pending `DISPLAY6` attachment (`Shell_SecondaryTrayWnd` preservation remains intact).
2. **Simultaneous Process Kill / Interactive OS Sign-Out:** Forcibly killing both `liquid-taskbar.exe` and `taskbar-watchdog.exe` at once defers restoration until Explorer restarts; interactive Windows shutdown/logoff and live `explorer.exe` termination were not run destructively in this unattended session.
3. **Portable Package Signing / Installer:** The portable zip distributes unsigned binaries (`bundle.active: false` in `tauri.conf.json`); MSI/NSIS code-signing would be added at future release distribution.
