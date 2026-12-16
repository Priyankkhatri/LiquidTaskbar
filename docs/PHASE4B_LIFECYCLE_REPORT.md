# LiquidTaskbar 2.0 — Phase 4B Lifecycle & Reliability Report

**Project:** `D:\LiquidTaskbar`  
**Date:** 2026-12-16  
**Baseline:** Branch `main`, `HEAD` `197cc86793670aacb77ccfec11f703c36c257717` + local Phase 4A (`docs/PHASE4A_PERFORMANCE_REPORT.md`) + local Phase 4B  
**Scope:** `AUD-02` (Power/Display/DPI lifecycle), `AUD-05` (React ErrorBoundary), `AUD-07` (Single-instance release hardening), `AUD-08` (Native Windows Registry API). No Phase 4C changes, no Git history rewrites, no push.

---

## 1. Architecture Decisions

1. **`AUD-02` (`SetWindowSubclass` on Main Dock HWND):** Installed `dock_lifecycle_subclass_proc` (`LIFECYCLE_SUBCLASS_ID = 0x4C54_4231`) via `SetWindowSubclass` + `DefSubclassProc` (with `WM_NCDESTROY` cleanup) on the main top-level dock HWND rather than a `HWND_MESSAGE` window, because `WM_POWERBROADCAST` and `WM_DISPLAYCHANGE` are delivered to top-level windows and `WM_DPICHANGED` is sent to the target window. `DefSubclassProc` preserves all `tao`/`wry` message handling.
2. **`AUD-05` (React `ErrorBoundary` + Native Recovery Gate):** `ErrorBoundary` never touches Win32 taskbar state from unsafe frontend context on transient errors. First-time/recoverable crashes (`retryCount < 2`) offer **Retry UI** without exiting; only repeated crashes (`retryCount >= 2`) or explicit user action ("Restore Windows Taskbar") invoke `report_frontend_error(..., unrecoverable: true)` so native Rust safely calls `win32_shell::set_native_taskbar_visible(true)`.
3. **`AUD-07` (Release Single-Instance Hardening):** `should_allow_multi_instance(args, cfg!(debug_assertions))` unconditionally returns `false` in release builds, preserving `Local\LiquidTaskbarSingleInstanceMutex`.
4. **`AUD-08` (Native Registry API):** Replaced `reg.exe` subprocesses with `windows::Win32::System::Registry` (`RegOpenKeyExW`, `RegCreateKeyExW`, `RegQueryValueExW`, `RegSetValueExW`, `RegDeleteValueW`, `RegCloseKey` via RAII `RegKeyGuard`) using `std::env::current_exe()` only (no hardcoded `D:\LiquidTaskbar` fallback).

---

## 2. Files Changed (Phase 4B)

### Modified
- [Cargo.toml](file:///D:/LiquidTaskbar/src-tauri/Cargo.toml) — Added `Win32_System_Registry` feature.
- [backdrop_capture.rs](file:///D:/LiquidTaskbar/src-tauri/src/backdrop_capture.rs) — Added `set_power_suspended(bool)`, `is_power_suspended()`, `request_dxgi_reset()`, worker parking on suspend, and DXGI reset on resume.
- [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs) — Added `install_window_lifecycle_subclass`, `handle_power_suspend`, `handle_power_resume`, `handle_display_or_dpi_change`, `get_lifecycle_diag`, and idempotency unit test.
- [win32_system.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_system.rs) — Native Registry startup API (`get_run_at_startup`, `set_run_at_startup`), RAII `RegKeyGuard`, and `native_registry_startup_round_trip` test.
- [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs) — Installed lifecycle subclass, added `get_lifecycle_diag` & `report_frontend_error` commands, gated `--allow-multi-instance` behind `cfg!(debug_assertions)`, and added unit test.
- [main.tsx](file:///D:/LiquidTaskbar/src/main.tsx) — Wrapped both `<App />` (`kind="dock"`) and `<PreviewWindowApp />` (`kind="preview"`) in `<ErrorBoundary>`.

### Added
- [ErrorBoundary.tsx](file:///D:/LiquidTaskbar/src/components/ErrorBoundary.tsx) — Reusable React error boundary with structured diagnostics and safe fallback UI.
- [errorBoundaryState.ts](file:///D:/LiquidTaskbar/src/utils/errorBoundaryState.ts) — Pure diagnostic builder & retry threshold helper (`MAX_RECOVERABLE_RETRIES = 2`).
- [test-phase4b-error-boundary.mjs](file:///D:/LiquidTaskbar/scripts/qa/test-phase4b-error-boundary.mjs) — Fault-injection test for `dock` and `preview` boundaries.

---

## 3. Final Verification Matrix

| Check / Scenario | Classification | Observed Evidence & Measurements |
|---|---|---|
| `scripts/qa/test-taskbar-restoration.ps1` (7 scenarios) | **PASS: actual live verification** | `34s` total. `TEST1_NORMAL_EXIT` (`exitCode=0 priVis=True secVis=True wa=0,0,1920,1032 abm=0 orphans=0`), `TEST2_FORCED_TERM` (`recovered=True elapsedMs=73`), `TEST3_CONSISTENCY` (`DISPLAY1` hidden, `DISPLAY6` visible), `TEST4_WATCHDOG` (`oldWd=25128 respawnedWd=21532`, safe mode `safeModePriVis=True`), `TEST5_EXPLORER_RESTART` (`oldHwnd=590164 newHwnd=524816 reHidden=True afterPriVis=True afterSecVis=True wa=0,0,1920,1032 orphans=0`), `TEST6_AUTOHIDE` (`offDuring=0 offAfter=0 \| onDuring=1 onAfter=1 restoredAbm=0`), `TEST7_5X_CYCLES` (`5/5 orphans=0`). |
| `scripts/qa/stage721-interactive-multimon.ps1` | **PASS: actual live verification** | `56s` total. `STAGE721_INTERACTIVE_MULTIMON_PASS`: `E_RES_SWITCH` (`preBottom=1070 during1600x900Bottom=890 restored1080Bottom=1070 appAlive=True`), `E_MULTIMON_FS` (`secTrayBefore=True secTrayAfter=True dockVisOnDISPLAY6Fullscreen=True dockVisOnDISPLAY1Fullscreen=False dockRestoredAfterExit=True`), `D_PERSIST_RESTART` (`persistedCornerRadius=19`), `E_TEARDOWN` (`orphans=0 trayVisible=True workArea=0,0,1920,1032`). |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS: actual live verification** | `37s` total. Multi-window grouping, pointer bridge (`npCount=15`), minimize/restore, Escape & outside-click dismissal, top/bottom edges, graceful close (`2->1`), `dockH=60->60`, zero FBO realloc (`wglFbo=1541x58->1541x58`), `finalActive=0 finalReg=40 finalUnreg=40`. |
| `scripts/qa/smoke-release.ps1` | **PASS: actual live verification** | `RELEASE_SMOKE_PASSED`: `dockRect=1359x60`, clean shutdown `exitCode=0`, `TerminateProcess` recovery `138ms`, `workArea=0,0,1920,1032`, `orphans=0`. |
| Release duplicate-launch (`liquid-taskbar.exe --allow-multi-instance`) | **PASS: actual live verification** | `p1Pid=13524`, `p2Exited=True`, `p2ExitCode=0`, `activeCount=1`, `DUP_CLEANUP_ORPHANS=0`. |
| `npm run check` (`tsc`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **PASS: automated test** | `vite build` `421ms`, all 4 Node QA tests exited `0`. |
| `node scripts/qa/test-phase4a-efficiency.mjs` | **PASS: automated test** | `6s staticPolls=57/360 vs activePolls=360/360`, `stateDiff` verified. |
| `node scripts/qa/test-phase4b-error-boundary.mjs` | **PASS: automated test** | `dock` & `preview` recoverable (`retryCount=0..1`) -> unrecoverable (`retryCount=2`) transitions verified. |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS: automated test** | Lib: `46 passed, 0 failed, 2 ignored`; Watchdog: `1 passed` (incl. real HKCU `native_registry_startup_round_trip` & `release_never_allows_multi_instance_even_with_flag`). |
| `.\build-release.ps1` | **PASS: automated test** | Packaged `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` (`liquid-taskbar.exe`, `taskbar-watchdog.exe`, `WebView2Loader.dll`). |
| `lifecycle_power_display_and_dpi_handlers_are_idempotent` | **SIMULATED** | Verified repeated `handle_power_suspend()`, `handle_power_resume()`, and `handle_display_or_dpi_change()` transitions in Rust unit test. |
| Real OS S0 Modern Standby Sleep/Resume (`WM_POWERBROADCAST`) | **BLOCKED** | `powercfg /a` confirms only `Standby (S0 Low Power Idle) Network Connected` is enabled (`S1/S2/S3` unavailable). Triggering real OS sleep locks the interactive session (`LogonUI.exe`) and requires physical user wake/unlock. |
| OS Hibernation | **BLOCKED** | `powercfg /a` reports `"Hibernation has not been enabled"` on this system. |
| Mixed Fractional DPI Multi-Monitor Hardware Transition | **BLOCKED** | Current hardware (`DISPLAY1` `1920×1080`, `DISPLAY6` `1440×900`) runs at uniform 100% scaling (`mixed fractional DPI` hardware setup not present). |

---

## 4. Phase 4B Closure Recommendation

- **Status:** **Phase 4B Closed & Approved for Phase 4C**, with the explicit caveat that real physical S0 sleep/resume (`WM_POWERBROADCAST`) should be spot-checked manually by the user on the physical laptop (hibernation and mixed-fractional-DPI hardware are unavailable on this test machine).
- **Zero regressions** were found across native taskbar restoration (`7/7`), multi-monitor resolution/fullscreen isolation, DWM live previews (`40/40` balanced register/unregister), release smoke (`138ms` crash recovery), or Phase 4A adaptive cadence.
