# LiquidTaskbar — Native Taskbar Restoration QA Report

**Project:** `D:\LiquidTaskbar`  
**OS / Hardware:** Windows 11 26H2 (64-bit), `DISPLAY1` (`1920x1080` primary) + `DISPLAY6` (`1440x900` secondary)  
**Test Binary:** Packaged release [liquid-taskbar.exe](file:///D:/LiquidTaskbar/dist-package/LiquidTaskbar-win64/liquid-taskbar.exe) + [taskbar-watchdog.exe](file:///D:/LiquidTaskbar/dist-package/LiquidTaskbar-win64/taskbar-watchdog.exe)

---

## 1. Pre-Fix Failure State vs Post-Fix Baseline

| State | Primary (`\\.\DISPLAY1` `Shell_TrayWnd`) | Secondary (`\\.\DISPLAY6` `Shell_SecondaryTrayWnd`) | `SPI_GETWORKAREA` | `ABM_STATE` | Processes |
|---|---|---|---|---|---|
| **Pre-fix reproduced failure** | `hwnd=131330`, `vis=False`, `valid=True`, `pid=7548` | `hwnd=65826`, `vis=True`, `valid=True`, `pid=7548` | `0,0,1920,1032` | `0` | `0` |
| **Post-fix Test 1 active** | `hwnd=1640886`, `vis=False`, `pid=7568` (LiquidTaskbar dock visible) | `hwnd=1575614`, `vis=True`, `pid=7568` | `0,0,1920,1080` (expanded for floating dock) | `0` | `liquid-taskbar` `2964`, `watchdog` `4112` |
| **Post-fix Test 1 after exit** | `hwnd=1640886`, `vis=True`, `valid=True` | `hwnd=1575614`, `vis=True`, `valid=True` | `0,0,1920,1032` | `0` | `0` (`orphans=0`) |

*(Note: Explorer PID / HWNDs changed during Test 5 when Explorer was intentionally restarted: `656490 -> 459824` on `DISPLAY1`, `854012 -> 918564` on `DISPLAY6`, Explorer PID `17832`.)*

---

## 2. Mandatory 7-Test Regression Results (`scripts/qa/test-taskbar-restoration.ps1`)

All 7 tests ran sequentially against the final packaged release build in `60s` total (all within the `<= 2 min` budget):

| Test | Scenario | Result | Observed Win32 Diagnostics |
|---|---|---|---|
| **Test 1** | Normal Exit (`WM_CLOSE`) | **PASS** | `exited=True exitCode=0 priVis=True secVis=True wa=0,0,1920,1032 abm=0 orphans=0` |
| **Test 2** | Forced Termination (`TerminateProcess`) | **PASS** | `killed=True recovered=True elapsedMs=105 priVis=True secVis=True wa=0,0,1920,1032 abm=0 orphans=0` |
| **Test 3** | Primary / Secondary Consistency | **PASS** | `DISPLAY1` (`Shell_TrayWnd`, `hwnd=656490`, `vis=False` while dock active), `DISPLAY6` (`Shell_SecondaryTrayWnd`, `hwnd=854012`, `vis=True`, `monWork=1920,-58,3360,794`) |
| **Test 4** | Watchdog Kill Respawn & Missing-Watchdog Safe Mode | **PASS** | `oldWd=15220 respawnedWd=2248`; missing watchdog safe mode: `safeModePriVis=True safeModeWa=0,0,1920,1032 safeModeWdCount=0` |
| **Test 5** | Explorer Restart (`Stop-Process explorer` + reacquisition + normal exit) | **PASS** | `oldHwnd=656490 newHwnd=459824 reHidden=True afterPriVis=True afterSecVis=True orphans=0` (`wa=0,0,1920,1080` reflected Explorer loading previously unflushed auto-hide state across force-kill; visibility restored cleanly) |
| **Test 6** | Windows Auto-Hide Preservation (`ABM_GETSTATE=0` & `=1`) | **PASS** | Disabled: `offDuring=0 offAfter=0 offPriVis=True offWa=0,0,1920,1032`; Enabled: `onDuring=1 onAfter=1 onPriVis=True onWa=0,0,1920,1080`, `restoredAbm=0` |
| **Test 7** | 5× Repeated Start / Exit Cycles | **PASS** | `passed=5/5 orphans=0 wa=0,0,1920,1032 abm=0` (`trayRect=0,1032,1920,1080`) |

---

## 3. Additional Verification Gates (Post-Final Edit)

| Gate | Result | Summary |
|---|---|---|
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `42 passed, 0 failed, 2 ignored` (incl. `poisoned_fullscreen_work_area_detection_preserves_autohide` & `restore_all_native_taskbars_reports_displays_and_is_idempotent`); Watchdog: `1 passed` |
| `.\build-release.ps1` + `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`dockRect=1175x60`, clean shutdown `exitCode=0 orphans=0`, `TerminateProcess` recovery `135ms`, `workArea=0,0,1920,1032`) |
| `scripts/qa/test-watchdog-failclosed.ps1` | **PASS** | `ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED` (`10/10` cases, `0` modal dialogs, `0` orphans) |
| `npm run check` (`tsc`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **PASS** | All checks exited `0` |

---

## 4. Visual Evidence (`D:\LiquidTaskbar\artifacts\restoration\`)

- `test1_active_both_displays.png` — Virtual desktop showing LiquidTaskbar active on `DISPLAY1` and native secondary taskbar intact on `DISPLAY6`.
- `test1_after_normal_exit_both_displays.png` — Both `DISPLAY1` and `DISPLAY6` native taskbars visible after normal exit.
- `test2_after_forced_term_both_displays.png` — Both `DISPLAY1` and `DISPLAY6` native taskbars restored after `TerminateProcess` watchdog recovery.
- `restoration_qa.json` — Per-step structured native Win32 diagnostic snapshots.

---

## 5. Remaining Documented Limitations

- If **both** `liquid-taskbar.exe` and `taskbar-watchdog.exe` are simultaneously externally killed via `TerminateProcess` before `taskbar-watchdog` can execute `recover_taskbar_and_workarea()`, Windows itself provides no third-party kernel cleanup callback; launching `liquid-taskbar.exe` again detects any previously hidden `Shell_TrayWnd` on safe-mode/normal recovery and derives fallback work area safely (`BUG-RES-05`).
- `taskbar_watchdog.exe` has no window (`windows_subsystem = "windows"`), so during abrupt OS logoff/shutdown where `WM_QUERYENDSESSION`/`WM_ENDSESSION` is only delivered to windowed processes, Windows Explorer tears down and starts fresh on the next logon session.
