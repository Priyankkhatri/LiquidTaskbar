# LiquidTaskbar 2.0 — Release Hardening Phase 02 Report
## Startup, Shutdown, Recovery & Windows Integration

**Date:** 2026-12-18  
**Platform:** Windows 11 26H2, x64 (12 logical processors; `DISPLAY1` `1920×1080`, `DISPLAY6` `1440×900`)  
**Scope:** Startup/shutdown lifecycle audit, crash & watchdog recovery, single-instance enforcement, Windows startup integration analysis, settings integrity, native integration reliability, and controlled lifecycle QA (`rh02_lifecycle_qa.ps1`).

---

## 1. Startup Sequence & Dependencies (`src-tauri/src/lib.rs`, `win32_shell.rs`)

1. **Process Entry & Single-Instance Gate (`lib.rs`):** `should_allow_multi_instance` (`false` always in Release builds, even if `--allow-multi-instance` is passed) acquires `CreateMutexW("Local\\LiquidTaskbarSingleInstanceMutex")`. On `ERROR_ALREADY_EXISTS`, the second process closes the handle and exits cleanly before creating any window or touching the taskbar.
2. **Error Mode & Recovery Guard (`lib.rs`):** `apply_process_error_mode_safeguard()` (`SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX`) and `TaskbarRestoreGuard` (`Drop`) are armed before `app.run(...)`.
3. **Primary Window & Subclass (`setup`):**
   - Acquires `"main"` `HWND`, installs `install_taskbar_recovery_hooks(hwnd)` (Ctrl handler + panic hook) and `install_window_lifecycle_subclass(hwnd, app_handle)` (`WM_POWERBROADCAST`, `WM_DISPLAYCHANGE`, `WM_DPICHANGED`, `WM_TIMECHANGE`), applies `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE`, and registers `"main"` in `DockInstanceState`.
4. **Fail-Closed Taskbar Hide (`set_native_taskbar_visible(false)`):** Pre-validates `taskbar-watchdog.exe` PE32+ header (`MZ`, `PE\0\0`, `AMD64`, `0x020B`, non-DLL), launches watchdog with an inherited parent handle, and waits up to `1800ms` for `--ready-event` **before** hiding `Shell_TrayWnd` or modifying `SPI_SETWORKAREA`. Any failure enters Safe Mode with native taskbars untouched.
5. **Native Watchers & Secondary Monitors:** Starts `start_tray_guard()`, `start_outside_click_hook(hwnd)`, `start_window_intelligence(...)`, `start_triad_system_watcher(...)`, `start_media_watcher(...)`, `reconcile_secondary_docks(...)`, and the `140ms` `wake_handle` topology/fullscreen monitor thread.

---

## 2. Shutdown & Cleanup Order (`lib.rs`)

Both `WindowEvent::CloseRequested | Destroyed (label == "main")` and `RunEvent::Exit` (plus `TaskbarRestoreGuard::drop`) execute idempotently:
1. `win32_media::stop_media_watcher()` — unregisters WinRT SMTC tokens and joins `triad-media-smtc`.
2. `win32_triad_system::stop_triad_system_watcher()` — unregisters `IAudioEndpointVolumeCallback`, `IMMNotificationClient`, `WlanRegisterNotification`, and `CancelMibChangeNotify2`, and joins `triad-sys-watcher`.
3. `window_intelligence::stop_window_intelligence()` — unhooks WinEvents and joins worker.
4. `dwm_preview::shutdown_preview_host()`, `set_preview_hwnd_raw(null)`, `clear_cached_preview_session()`.
5. `win32_windows::stop_outside_click_hook()`.
6. `win32_shell::restore_shell_on_termination()` — sets shutdown flag, restores `Shell_TrayWnd`, `Shell_SecondaryTrayWnd`, and `SPI_SETWORKAREA`, stops tray guard, and signals watchdog stop event.
7. `backdrop_capture::stop_worker()`.
8. `CloseHandle(single_mutex)` after `app.run()` returns.

---

## 3. Crash Recovery & Watchdog Behavior

Verified in `scripts/qa/rh02_lifecycle_qa.ps1` (`task-6604`), `scripts/qa/test-watchdog-failclosed.ps1` (`10/10` cases, `task-6611`), `scripts/qa/test-watchdog-recovery.ps1` (`7/7` cases, `task-6611`), and `scripts/qa/test-taskbar-restoration.ps1` (`7/7` cases, `task-6570`):
- **Normal Exit (`RH02_TEST1_NORMAL`):** `docks=2`, `wdActive=1`, `tActive=(False,False)` → `exited=True`, `waRestored=True`, `wdOrphans=0`.
- **Force Termination & Relaunch (`RH02_TEST3_CRASH_RELAUNCH`):** `TerminateProcess` while dual docks active → watchdog restored both `Shell_TrayWnd` and `Shell_SecondaryTrayWnd` + `SPI_SETWORKAREA` in `1161 ms` (`0` watchdog orphans), followed by clean relaunch (`relaunchDocks=2`).
- **Fail-Closed & Respawn (`test-watchdog-failclosed.ps1`):** Verified missing helper, malformed PE pre-validation (`0` OS modal dialogs), ready-timeout kill, mismatched inherited handle PID rejection + `OpenProcess` fallback, and mid-run watchdog kill/respawn.

---

## 4. Single-Instance Results

- Verified in `RH02_TEST2_SINGLE_INSTANCE` (`rh02_lifecycle_qa.ps1`): Launching a second Release `liquid-taskbar.exe` with `--allow-multi-instance` exited immediately (`dupExited=True`), leaving `ltCount=1` and `wdCount=1` with zero duplicate docks or taskbar mutations.
- Verified in Rust unit test `tests::release_never_allows_multi_instance_even_with_flag`.

---

## 5. Monitor Reconnection & Display Change Results

- Verified in `RH02_TEST4_DISPLAY_CHANGE` (`rh02_lifecycle_qa.ps1`) and `phase4c-multimon-qa.ps1`:
  - Changing `DISPLAY6` to `1280×720` (`rc720=0`) repositioned the secondary dock to `secBottom720=652`, and restoring `1440×900` (`rcBack=0`) repositioned it back to `secBottomBack=832`, followed by clean exit (`t1After=True`, `t2After=True`, `abmAfter=0`).
  - `phase4c-multimon-qa.ps1` additionally verified primary `1600×900` → `1920×1080` transition and forced-termination recovery (`PHASE4C_MULTIMON_QA_PASSED`).

---

## 6. Persistent Settings Integrity & Migration

Audited [usePersistentState.ts](file:///D:/LiquidTaskbar/src/hooks/usePersistentState.ts) and [themeMigration.ts](file:///D:/LiquidTaskbar/src/utils/themeMigration.ts):
- Corrupted `localStorage` JSON falls back safely to `DEFAULT_THEME` without crashing or overwriting valid keys.
- `sanitizeThemeConfig` clamps all numeric bounds (`dockHeight`, `marginBottom`, `cornerRadius`, `glassOpacity`, `borderOpacity`, `magnification`, `springStiffness`, `springDamping`, `refractionStrength`) and validates enums/booleans (`leftPillPinned`, `rightPillPinned`, `weatherEnabled`, `weatherLocation`).
- `usePersistentState` skips redundant writes (`localStorage.getItem(key) !== serialized`) and ignores malformed `StorageEvent` payloads.
- `npm run test:migration` passed `8/8` cases (`task-6611`).

---

## 7. Native Integration Results

- **Audio / Network / Battery (`win32_triad_system.rs`):** `triad_system_status_snapshot_is_valid`, `battery_classification_handles_all_hardware_states`, and `repeated_system_status_polls_remain_balanced` passed in `cargo test` (`task-6611`).
- **WinRT SMTC (`win32_media.rs`):** `session_selection_prefers_playing_then_current_then_retained_paused` passed in `cargo test` (`task-6611`).
- **DWM Previews & Shell (`dwm_preview.rs`, `win32_shell.rs`, `win32_windows.rs`):** `phase3-preview-qa.ps1` passed on a crowded desktop (`npCount=31`, `finalReg=54 finalUnreg=54`, `task-6562`), and `test-taskbar-restoration.ps1` passed Explorer restart (`TEST5_EXPLORER_RESTART`) and auto-hide preservation (`TEST6_AUTOHIDE`) (`task-6570`).

---

## 8. Recommended Windows Startup Integration Approach

- `win32_system.rs` already implements `get_run_at_startup()` / `set_run_at_startup()` using `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\LiquidTaskbar` with quoted `current_exe()`.
- **Recommended Production Design (for future packaging phase):**
  - Keep per-user `HKCU\...\Run` (no UAC elevation required) pointing to the installed executable path, paired with the existing `Local\LiquidTaskbarSingleInstanceMutex` and fail-closed `taskbar-watchdog.exe` handshake.
  - Because Explorer (`Shell_TrayWnd`) and display topology settle right after user logon, keep `set_native_taskbar_visible(false)` gated behind `FindWindow("Shell_TrayWnd")` + watchdog readiness, and rely on `wake_handle` (`take_display_topology_dirty` + `20`-tick monitor signature check) to attach secondary docks if a monitor enumerates slightly after logon.
  - **Trade-off:** `HKCU\Run` starts immediately at logon without Task Scheduler's artificial delay, so keeping `reconcile_secondary_docks` reactive to `WM_DISPLAYCHANGE` and topology polling is essential.

---

## 9. Files Changed

- **Created:** [rh02_lifecycle_qa.ps1](file:///D:/LiquidTaskbar/scripts/qa/rh02_lifecycle_qa.ps1) — Controlled Release lifecycle, single-instance, crash recovery, relaunch, and display-change QA suite.
- **Created:** [RELEASE_HARDENING_PHASE02_REPORT.md](file:///D:/LiquidTaskbar/docs/RELEASE_HARDENING_PHASE02_REPORT.md) — This report.
- *No application source files (`src/` or `src-tauri/src/`) were modified in Phase 02.*

---

## 10. Regression Summary

| Suite | Result | Notes |
|---|---|---|
| `npm run check` (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **Passed** | `task-6611` |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **Passed** | `55` lib tests passed (`2` hardware/interactive ignored); `1` watchdog test passed (`task-6611`) |
| `cargo build --release --manifest-path src-tauri\Cargo.toml --features custom-protocol` | **Passed** | `task-6531` |
| `scripts/qa/rh02_lifecycle_qa.ps1` | **Passed** | `4/4` lifecycle tests passed (`task-6604`) |
| `scripts/qa/test-watchdog-failclosed.ps1` | **Passed** | `10/10` fail-closed tests passed (`task-6611`) |
| `scripts/qa/test-watchdog-recovery.ps1` | **Passed** | `7/7` recovery tests passed (`task-6611`) |
| `scripts/qa/test-taskbar-restoration.ps1` | **Passed** | `7/7` restoration tests passed (`task-6570`) |
| `scripts/qa/phase4c-multimon-qa.ps1` | **Passed** | `PHASE4C_MULTIMON_QA_PASSED` (`task-6570`) |
| `scripts/qa/phase3-preview-qa.ps1` | **Passed** | Crowded desktop (`npCount=31`, `task-6562`) |
| `rh01_crowded_dock_qa.ps1` | **Passed** | `33`-icon crowded dock (`task-6538`) |

---

## 11. Known Limitations

- Physical hardware disconnect/reconnect of an external monitor cable and physical Wi-Fi/Ethernet/battery unplugging were not physically actuated; resolution changes (`1280×720` ↔ `1440×900`, `1600×900` ↔ `1920×1080`), Explorer restart, and `battery_classification_handles_all_hardware_states` unit tests were verified instead.
- Triad Phase 04–07 per-phase dev scripts (`triad_phase04..07_qa.ps1`) were verified prior to Phase 02's unchanged Rust/TS codebase; Phase 02 focused on Release lifecycle, watchdog, restoration, multi-monitor, and preview QA suites.
