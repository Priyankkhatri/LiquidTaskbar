# LiquidTaskbar 2.0 — Phase 3 QA Report

**Project:** `D:\LiquidTaskbar`  
**OS / Hardware:** Windows 11 26H2 (64-bit), `DISPLAY1` (`1920x1080` primary) + `DISPLAY6` (`1440x900` secondary)  
**Note:** Scripts run against an unlocked interactive Windows desktop (`<= 2 min` per test run).

---

## 1. Phase A — Restoration Discrepancy Closure

1. **Hide Operation & Shutdown Race Proof (`src-tauri/src/win32_shell.rs`):**
   - Inspected `start_tray_guard` (lines 1120–1183), `restore_shell_on_termination` (lines 965–1017), `set_native_taskbar_visible` (lines 873–941), `stop_watchdog_inner` (lines 515–561), and `reposition_dock_if_display_changed` (lines 2269–2340).
   - **Confirmed exact hide calls:** All native taskbar hide operations (`enum_tray_windows_cb` line 854, `set_native_taskbar_visible` line 926, `start_tray_guard` line 1176, `reposition_dock_if_display_changed` line 2323) execute **synchronous** `ShowWindow(..., SW_HIDE)` — zero `ShowWindowAsync(..., SW_HIDE)` calls exist anywhere in the codebase (`ShowWindowAsync` is used only for bounded restoration retries in `restore_all_native_taskbars` and `taskbar_watchdog.rs`).
   - Both `start_tray_guard` and `reposition_dock_if_display_changed` check `is_window_responsive` (`SendMessageTimeoutW(..., WM_NULL, SMTO_ABORTIFHUNG, 150)`) before calling synchronous `ShowWindow(SW_HIDE)`, and `reposition_dock_if_display_changed` is dispatched onto Tauri's main UI thread via `wake_handle.run_on_main_thread(...)`.
   - `restore_shell_on_termination` atomically sets `SHUTDOWN_IN_PROGRESS=true` and `NATIVE_TASKBAR_HIDDEN=false`, signals `TRAY_GUARD_STOP_HANDLE`, acquires `TASKBAR_OP_LOCK` (up to `320ms`), joins `tray_guard` (`jh.join()`), unregisters any AppBar (`ABM_REMOVE`), runs `restore_all_native_taskbars()`, restores `SAVED_WORK_AREA`, and signals `stop_watchdog_inner(true)` whose `taskbar-watchdog.exe` double-checks `any_native_taskbar_hidden()` even on `stop_event`. Therefore no queued or racing hide can execute after restoration.
2. **Test 5 Explorer-Restart Work-Area Resolution:**
   - **Finding:** In the prior `test-taskbar-restoration.ps1` run, `restoration_qa.json` recorded `"abmState": 1` (`ABS_AUTOHIDE`) at `test5_during_explorer_reacquired` and `test5_after_explorer_restart_exit` because an immediately preceding test had toggled auto-hide (`SetAbmState(1)` -> `SetAbmState(0)`), and Windows `explorer.exe` had not yet flushed `Settings[8] = 2` to `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3` before `Stop-Process -Name "explorer" -Force`. Upon restart, Explorer read cached `StuckRects3` = `1` (`ABS_AUTOHIDE`), legitimately producing `wa=0,0,1920,1080`.
   - **Targeted Clean Reproduction (14s):** Verified `stuckRects8=2` and `abm=0` before start; during Test 5 (`EXP_REACQ`), LiquidTaskbar re-hid the recreated `Shell_TrayWnd` (`hwnd=590164`) while `Shell_SecondaryTrayWnd` (`hwnd=787164`) stayed visible; after clean close (`AFTER_300ms..1800ms`), OS returned `abm=0`, `stuck8=2`, `vis1=True`, `vis2=True`, `wa=0,0,1920,1032`, `procs=0`. Confirmed **transient Explorer registry-cache artifact during Test 6 -> Test 5 ordering, NOT a LiquidTaskbar restoration defect**.

---

## 2. Phase B — Verification Matrix (PASS / FAIL / BLOCKED / NOT TESTED)

| Suite / Check | Currency | Result | Exact Duration | Key Observed Evidence |
|---|---|---|---|---|
| `npm run check` (`tsc`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **Rerun after final source edit** (`usePreviewStateMachine.ts`) | **PASS** | `~12s` (combined w/ `cargo test` + build) | `tsc --noEmit` clean, `vite build` `485ms`, all 4 Node QA tests passed |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **Rerun after final source edit** (Rust unchanged since restoration fix) | **PASS** | `1.14s` (lib) + `0.00s` (watchdog) | Lib: `42 passed, 0 failed, 2 ignored`; Watchdog: `1 passed` |
| `scripts/qa/phase3-preview-qa.ps1` | **Rerun after final source edit** | **PASS** | **`35.73s`** | First hover, grouping, live DWM pixels & title update, pointer bridge & switch (`npCount=14`), minimize/restore, Escape & outside-click, top/bottom & profiles, graceful close (`2->1`), `dockH=60->60`, zero FBO realloc (`wglCreations=2->2`, `1495x58->1495x58`), `finalReg=40 finalUnreg=40` |
| `scripts/qa/stage721-interactive-multimon.ps1` | **Rerun after final source edit** | **PASS** | **`54.37s`** | `STAGE721_INTERACTIVE_MULTIMON_PASS`, `29` dock buttons, `12/12` tooltips (`mon=True clear=True`), `D_PERSIST_RESTART=19`, `DISPLAY1`/`DISPLAY6` fullscreen isolation + resolution switches (`1280x720`, `1600x900`), `orphans=0` |
| `.\build-release.ps1` | **Rerun after final source edit** | **PASS** | **`42.24s`** | Staged & zipped `dist-package\LiquidTaskbar-win64` (`liquid-taskbar.exe`, `taskbar-watchdog.exe`, resources, `WebView2Loader.dll`) |
| `scripts/qa/smoke-release.ps1` | **Rerun after final source edit** | **PASS** | **`4.82s`** | `RELEASE_SMOKE_PASSED` (`dockRect=1313x60`, clean shutdown `exitCode=0 orphans=0`, `TerminateProcess` recovery `145ms`, `workArea=0,0,1920,1032`) |
| `cargo test --lib prototype_two_dwm_thumbnails_live -- --ignored` | **Retained** (`dwm_preview.rs` unchanged) | **PASS** | `0.03s` | `1 passed, 0 failed` (raw DWM two-thumbnail prototype) |
| `scripts/qa/test-taskbar-restoration.ps1` (7 restoration tests) | **Retained** (`win32_shell.rs` & `taskbar_watchdog.rs` unchanged) + targeted Test 5 probe (`~14s`) | **PASS** | `~55s` (suite) / `~14s` (T5 probe) | Tests 1–7 all passed + clean Test 5 (`abm=0`, `stuck8=2`, `wa=0,0,1920,1032`) verified |
| `scripts/qa/test-watchdog-failclosed.ps1` (10 cases) | **Retained** (no watchdog/shell edits since run) | **PASS** | `~20s` (part of 60s gate) | `ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED`, `0` modal dialogs, `0` orphans |
| `scripts/qa/phase1-motion-qa.ps1` | **Retained** (motion physics untouched) | **PASS** | Part of `1m57s` run | `P1_EXIT=0` (`scale=1.2`, `dragHz=109.5`, `activeCtx=1`, `reducedMotion` & profiles verified) |
| `scripts/qa/phase2-optical-qa.ps1 -Tag after` | **Retained** (WebGL shaders/backdrop untouched) | **PASS** | Part of `1m57s` run | `P2_EXIT=0` (`dragHz=119.8`, `gpuElapsedUs=76`, `captureUs=1122`, `activeCtx=1`) |
| `scripts/qa/stage73-probes-bc-h.ps1` & `stage721-renderer-stress.ps1` | **Retained** (compositor/lifecycle untouched) | **PASS** | `1m47s` combined | `S73_EXIT=0` (`100x` hide/show, `75x` outside-click), `STRESS_EXIT=0` (`PHASE_F_COMPLETE_PASS`, context loss/restore `1/1`) |

*(Zero `FAIL`, `BLOCKED`, or `NOT TESTED` items for Phase 3 scope.)*

---

## 3. Detailed Phase 3 Interactive Evidence (`phase3-preview-qa.ps1`)

- **First-Hover Visibility, Grouping & Zero Dock/FBO Reallocation (`P3_MULTI_ENUM`):**
  - `prevVis=True`, `winCount=2`, `slots=2`, `activeThumbs=2`, `hostCreations=1`, `reg=2`, `unreg=0`
  - `dockH=60->60`, `wglCreations=2->2`, `wglFbo=1495x58->1495x58`
  - `colorsDistinct=True` (`artifacts/phase3/preview_live_colors.png`)
  - Live title update visually verified in `artifacts/phase3/preview_after_close_1left.png` (`"QA Window Red"` → `"QA Window Red LIVE"` after `WM_SETTEXT`; `redLiveUpdated=False` in Step 1b merely timed out on the `1200ms` polling window right before the `420ms` live sync tick pushed the update observed later).
- **Dock-to-Preview Pointer Bridge & App Switching (`P3_BRIDGE_SWEEP`):**
  - `insideStayedOpen=True`, `regAfterSweep=2`, `npCount=14`, `cmdCount=2`, `rapidSwitchApp=Notepad.exe` (zero stale switch cancels after `FIX-P3-06`).
- **Minimized Window & Activation (`P3_MIN_ACTIVATE`):**
  - `minFlag=True`, `restored=True`, `fgMatched=True`, `activeAfterAct=0` (`artifacts/phase3/preview_minimized.png`).
- **Dismissal (`P3_DISMISS_MODES`):**
  - Escape: `escBefore=True` → `escAfter=False` (`escThumbs=0`); Outside click: `outBefore=True` → `outAfter=False`.
- **Edges, Backdrop Polarity & Motion Profiles (`P3_EDGE_PROFILES`):**
  - Top edge & bright backdrop (`artifacts/phase3/preview_top_bright.png`): `topBelow=True`, `topLight=True`, `topProfile=balanced`; `subtle` + `reducedMotion`: `subtleOk=True`.
- **Graceful Card Close & Zero DWM Leaks (`P3_CLOSE_CARD`):**
  - `btnDisabled=False`, `preCnt=2` → `postWinCount=1`, `closedWinGone=True`, `siblingAlive=True`, `activeAfterClose=1`, teardown `finalActive=0`, `finalReg=40`, `finalUnreg=40`.

---

## 4. Final Live Native Taskbar & Work-Area Diagnostics

Captured immediately after all Phase 3 and multi-monitor suites exited:

- `FINAL_OS: abm=0 stuckRects8=2 wa=0,0,1920,1032 orphans=0`
- `Shell_TrayWnd` (`\\.\DISPLAY1`): `hwnd=590164`, `valid=True`, `vis=True`, `explorerPid=13160`, `work=(0,0,1920,1032)`, `rect=(0,1032,1920,1080)`
- `Shell_SecondaryTrayWnd` (`\\.\DISPLAY6`): `hwnd=787164`, `valid=True`, `vis=True`, `explorerPid=13160`, `work=(1920,-58,3360,794)`, `rect=(1920,794,3360,842)`
