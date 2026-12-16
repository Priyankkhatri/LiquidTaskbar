# LiquidTaskbar Stage 7.2.1 — Release & Safe-Mode Verification Report

**Timestamp (Phase A Baseline):** `2026-12-15T13:16:53+05:30`
**Timestamp (Phase H Final Gate):** `2026-12-15T14:00:42+05:30`
**Git HEAD:** `1edc36a3e8f2d609d2e5ab9ed9bc331d7e219870` (with Stage 7.2/7.2.1 uncommitted fixes verified in working tree; zero pushes)
**Portable Package Path:** [dist-package/LiquidTaskbar-win64](file:///D:/LiquidTaskbar/dist-package/LiquidTaskbar-win64)

---

## 1. Phase A — Environment & Source Integrity

| Check | Status | Evidence |
| --- | --- | --- |
| Windows desktop unlocked | **PASS** | `LOGON_UI_COUNT=0` (`LogonUI.exe` absent) |
| Clean initial process state | **PASS** | `EXISTING_APP_PROCS=0` (`liquid-taskbar`, `taskbar-watchdog`) |
| Native taskbars baseline | **PASS** | `Shell_TrayWnd` (`HWND=65846`, `VISIBLE=True`), `Shell_SecondaryTrayWnd` (`HWND=65870`, `VISIBLE=True`) |
| `SPI_GETWORKAREA` & `ABM_GETSTATE` | **PASS** | `0,0,1920,1032`, `ABM_GETSTATE=0` |
| Connected displays & DPI | **PASS** | `DISPLAY1`: `1920x1080` at `(0,0)`, `dpi=96x96`; `DISPLAY6`: `1440x900` at `(1920,-58)`, `dpi=96x96` |
| `custom-protocol` configured | **PASS** | [Cargo.toml](file:///D:/LiquidTaskbar/src-tauri/Cargo.toml) (`custom-protocol = ["tauri/custom-protocol"]`), [build-release.ps1](file:///D:/LiquidTaskbar/build-release.ps1) (`--features custom-protocol`) |
| Staged binary freshness | **PASS** | Phase A `SHA256=51BEDA677F9057E05029BC82928C77380F81B82C96F4CE3C89E07C63A690EB59`, `PKG_MATCHES_TARGET=True`, `NEWER_SRC_THAN_PKG=0` |

---

## 2. Phase B — Standalone `BUG-727` Release Verification (No Vite Dev Server)

- **Vite isolation check:** `VITE_LOCALHOST_1420_LISTENING=False` (**PASS**).
- **CDP Embedded Protocol & DOM (`Cycle 1`):**
  - `cdpUrl`: `http://tauri.localhost/`, `cdpTitle`: `LiquidTaskbar` (**PASS**)
  - `dom`: `{"url":"http://tauri.localhost/","title":"LiquidTaskbar","btns":16,"canvas":true}` (**PASS** — no blank window, no localhost dependency, embedded Vite assets active).
- **5x Sequential Startup / Shutdown Cycles (`dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`):**

| Cycle | Rect | Tray Hidden | Watchdog | Clean Exit | Tray Restored | Work Area | Orphans | Watchdog JSON Status | Status |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `715x60` | `True` | `1` | `True (0)` | `True` | `0,0,1920,1032` | `0` | `active=true, safeMode=false, nativeTaskbarHidden=true` | **PASS** |
| 2 | `715x60` | `True` | `1` | `True (0)` | `True` | `0,0,1920,1032` | `0` | `active=true, safeMode=false, nativeTaskbarHidden=true` | **PASS** |
| 3 | `715x60` | `True` | `1` | `True (0)` | `True` | `0,0,1920,1032` | `0` | `active=true, safeMode=false, nativeTaskbarHidden=true` | **PASS** |
| 4 | `715x60` | `True` | `1` | `True (0)` | `True` | `0,0,1920,1032` | `0` | `active=true, safeMode=false, nativeTaskbarHidden=true` | **PASS** |
| 5 | `715x60` | `True` | `1` | `True (0)` | `True` | `0,0,1920,1032` | `0` | `active=true, safeMode=false, nativeTaskbarHidden=true` | **PASS** |

- **Single-Instance Guard (`BUG-724` on Release Cycle 5):** Second launch exited cleanly (`dupExited=True`, `dupExitCode=0`, `liveMain=1`, `liveWatchdog=1`) -> **PASS**.

---

## 3. Phase C & Phase H — Safe Mode, Watchdog & Release Builds

Re-executed both in Phase C (`task-2744`) and cleanly at the Phase H Final Regression Gate (`task-2849`):

| Suite | Result | Key Metrics |
| --- | --- | --- |
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`437.03 kB` in `871ms`), `test:lut`, `test:webgl`, `test:migration` (`8/8`) |
| `cargo test` | **PASS** | `33 passed; 0 failed` (`lib.rs`) + `1 passed; 0 failed` (`taskbar_watchdog.rs`) = `34/34` |
| `cargo build --bins` & `.\build-release.ps1` | **PASS** | `liquid-taskbar.exe` (`21,830,714` B), `taskbar-watchdog.exe` (`1,283,208` B), `LiquidTaskbar-win64.zip` (`6,344,448` B) |
| [test-watchdog-failclosed.ps1](file:///D:/LiquidTaskbar/scripts/qa/test-watchdog-failclosed.ps1) | **PASS** (`ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED`) | Cases 1–10 all passed with `modals=0`; Case 4 timeout `watchdogs=0`; Case 7/10 inherited-handle `TerminateProcess` `126ms`; Case 8 respawn; Case 9 `WM_CLOSE` `orphans=0` |
| [test-watchdog-recovery.ps1](file:///D:/LiquidTaskbar/scripts/qa/test-watchdog-recovery.ps1) | **PASS** (`ALL_WATCHDOG_RECOVERY_TESTS_PASSED`) | Cases 1–7 passed (`TerminateProcess`, watchdog kill+respawn, normal exit, missing-PID safe exit, helper startup failure Safe Mode, panic unwind, `taskkill /F`; `orphans=0`, `abmState=0`) |
| [smoke-release.ps1](file:///D:/LiquidTaskbar/scripts/qa/smoke-release.ps1) | **PASS** (`RELEASE_SMOKE_PASSED`) | Clean `WM_CLOSE` `orphans=0`, `TerminateProcess` recovery `163ms`, `workArea=0,0,1920,1032`, `abm=0` |
| `BUG-722` Safe-Mode Geometry (`case1-missing`) | **PASS** | `dockRect=(602,956,1317,1016)` vs `trayRect=(0,1032,1920,1080)`, `trayVis=True`, `noOverlap=True`, `clearancePx=16`, `watchdogs=0` |
