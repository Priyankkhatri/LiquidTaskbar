# LiquidTaskbar Stage 6.3 Report: Crash Recovery, Readability QA & Release Readiness

## 1. Watchdog Architecture

An out-of-process Win32 recovery executable (`src-tauri/src/bin/taskbar_watchdog.rs` -> `taskbar-watchdog.exe`) runs alongside `liquid-taskbar.exe` whenever the native primary taskbar is hidden (see [WATCHDOG_ARCHITECTURE.md](WATCHDOG_ARCHITECTURE.md)):

- **Ordered startup (`src-tauri/src/win32_shell.rs`):** `set_native_taskbar_visible(false)` captures the original primary work area (`SPI_GETWORKAREA`), creates a unique manual-reset named event (`CreateEventW`), and launches `taskbar-watchdog.exe` (`CREATE_NO_WINDOW`) with `--pid`, `--work-area`, and `--stop-event` **before** calling `ShowWindow(Shell_TrayWnd, SW_HIDE)` or `SPI_SETWORKAREA`.
- **Kernel wait (`taskbar_watchdog.rs`):** Opens the parent process with `OpenProcess(PROCESS_SYNCHRONIZE, false, pid)` and the stop event with `OpenEventW(...)`, then blocks in `WaitForMultipleObjects(&[stop_event, proc_handle], false, INFINITE)`.
- **Abrupt termination recovery:** If `proc_handle` signals first (`WAIT_OBJECT_0 + 1`) — including `TerminateProcess` or Task Manager End Task — `recover_taskbar_and_workarea()` shows `Shell_TrayWnd` and any `Shell_SecondaryTrayWnd` via `ShowWindow(..., SW_SHOWNOACTIVATE)` and restores `SPI_SETWORKAREA(..., SPIF_SENDCHANGE)` without ever calling `ABM_SETSTATE`.
- **Clean exit & respawn:** Normal shutdown calls `stop_watchdog()`, restoring the taskbar in-process and signaling `stop_event` so `taskbar-watchdog.exe` exits with zero orphans. If `taskbar-watchdog.exe` is killed mid-run, `start_tray_guard()` detects it and respawns a replacement helper.
- **Hidden-WebView fullscreen wake (`src-tauri/src/lib.rs`, `src/App.tsx`):** Added an edge-triggered Win32 monitor that emits `"dock-env-refresh"` on fullscreen exit or bottom-edge cursor approach while hidden, preventing Chromium background timer throttling from stranding the dock after `SW_HIDE`.

## 2. Forced-Termination Recovery Results

### Debug Watchdog Suite (`scripts/qa/test-watchdog-recovery.ps1`)
- **Case 1 (`TerminateProcess` kill on `liquid-taskbar.exe` PID `31068` watched by `watchdogPid=6076`):** `ok=True` -> `trayVisible=True`, `workArea=0,0,1920,1080`, `abmState=1`, `orphans=0`.
- **Case 2 (Watchdog PID `37868` killed mid-run):** `start_tray_guard()` respawned `newPid=24824` within `950ms`; subsequent `TerminateProcess` on main restored `trayVisible=True`, `workArea=0,0,1920,1080`, `orphans=0`.
- **Case 3 (`WM_CLOSE` normal shutdown):** `closeSent=True`, `cleanExit=True`, `trayVisible=True`, `workArea=0,0,1920,1080`, `orphans=0`.
- **Case 4 (Dead/missing `--pid 999999` startup):** `taskbar-watchdog.exe` recovered immediately and exited with `exitCode=0`.

### Release Binary Runtime Smoke Test (`scripts/qa/smoke-release.ps1`)
- **Release Clean Shutdown (`WM_CLOSE` on PID `27012`):** `exited=True`, `exitCode=0`, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`, `orphans=0`.
- **Release `TerminateProcess` Recovery:** `terminated=True`, `recovered=True` in **`elapsedMs=175`**, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`.

*Note on OS-level cases:* Rust `catch_unwind`/panic hook restoration and `SetConsoleCtrlHandler` console/logoff/shutdown handlers are compiled and inspected (`win32_shell.rs`, `taskbar_watchdog.rs`), while interactive Windows logoff/shutdown sign-out and live `explorer.exe` termination were not executed destructively in this unattended session.

## 3. Before / After Background Readability Comparisons (`scripts/qa/analyze-stage6.3-readability.py`)

Measured local text-edge gradient (`grad`) on the un-occluded clear glass region (`x=0.45..0.51`) vs raw text above the dock (`y=2..13`) and the top meniscus (`y=17..25`) over `06-dark-text-app` and `07-bright-text-app`:

| Scenario | Mode | Before-Dock Text Grad | Center Glass Grad | Edge Suppression | Top Meniscus Grad |
| --- | --- | --- | --- | --- | --- |
| `06-dark-text-app` | `webgl-none` | `35.21` | `14.77` (`spread=188.6`) | `58.1%` | `18.34` (`spread=196.6`) |
| `06-dark-text-app` | **`webgl-acrylic` (Default)** | `35.21` | **`5.05`** (`spread=102.0`) | **`85.7%`** | `12.21` (`spread=148.2`) |
| `06-dark-text-app` | `canvas` (Fallback) | `35.21` | `1.44` (`spread=59.1`) | `95.9%` | `2.16` (`spread=39.8`) |
| `07-bright-text-app` | `webgl-none` | `48.26` | `18.13` (`spread=202.8`) | `62.4%` | `12.04` (`spread=151.8`) |
| `07-bright-text-app` | **`webgl-acrylic` (Default)** | `48.26` | **`6.42`** (`spread=111.4`) | **`86.7%`** | `10.31` (`spread=115.5`) |
| `07-bright-text-app` | `canvas` (Fallback) | `48.26` | `1.07` (`spread=38.2`) | `97.8%` | `2.46` (`spread=38.7`) |

**Result:** `webgl-acrylic` suppresses sharp background text-edge contrast by **85.7%–86.7%** across the dock interior while preserving vibrant color transmission and keeping the top curved meniscus ~**1.6x–2.4x** sharper than the diffused interior. `512×48` acrylic needed no further shader or opacity tuning.

## 4. Final Material Parameters (`src/graphics/liquidGlassConfig.ts`, `src/types.ts`)

- **Default Renderer:** WebGL 1 (`512×48` native desktop sample via GDI `StretchBlt`, FNV-1a `frameHash` upload deduplication) with automatic Canvas 2D fallback.
- **Default Blur Profile (`DEFAULT_THEME.blurMode = "acrylic"`):** `blurAmount: 0.3`, `blurIterations: 3` (`none`: `0.0 / 0`, `blur`: `0.62 / 6`).
- **Optical Uniforms (`DOCK_GLASS_DEFAULTS` & `buildDockShaderConfig`):**
  - `refraction: 0.65` (scaled by `refractionStrength / 9.2`, default `6`)
  - `chromAberration: 0.025`, `cornerRadius: 30` (`0` in AppBar mode), `zRadius: 16.2` (`dockHeight * 0.27`), `centerPull: 0.4`, `edgeSharpness: 0.45`, `distortion: 0.005`
  - **Polarity calibration:** Dark (`veilColor: [0.02, 0.03, 0.05]`, `baseVeil: 0.14`, `fresnel: 0.78`, `specular: 0.15`, `edgeHighlight: 0.11`, `brightness: -0.01`); Light (`veilColor: [0.95, 0.97, 0.99]`, `baseVeil: 0.16`, `fresnel: 0.55`, `specular: 0.11`, `edgeHighlight: 0.09`, `brightness: 0.02`); `veilAlpha = min(0.55, baseVeil + glassOpacity * 0.45)`.

## 5. Migration Compatibility Results (`src/utils/themeMigration.ts`, `scripts/qa/test-theme-migration.mjs`)

All **6/6** assertions passed:
1. Fresh installation receives `DEFAULT_THEME.blurMode = "acrylic"` (`Clear Glass` preset also uses `"acrylic"`).
2. Legacy `Clear Glass` configuration upgrades once to `"acrylic"` while preserving custom user settings (`dockHeight`, `autoHide`, `glassOpacity`, etc.).
3. Migration sets `THEME_MIGRATION_VERSION = 1` once; subsequent saves choosing explicit `"none"` stay `"none"`.
4. Pre-migration configs on another preset (`Pure Minimal` / customized theme) preserve their explicit `"none"` preference.
5. Reset to Defaults uses `DEFAULT_THEME.blurMode = "acrylic"`.
6. Pinned apps key (`liquid_taskbar_pinned_v1`) remains untouched.

- **Documented Limitation:** Because legacy pre-migration themes had no flag distinguishing untouched `Clear Glass` defaults from a user who kept preset `"Clear Glass"` while manually leaving `blurMode: "none"`, `migrateStoredTheme` upgrades `{ presetName: "Clear Glass", blurMode: "none" }` once and stamps `_migrationVersion: 1` so any subsequent `"none"` toggle is permanently respected.

## 6. Dual-Monitor & Interactive Regression Results (`scripts/qa/test-stage6.3-regression.ps1`)

- **`DISPLAY1` (`\\.\DISPLAY1`, Primary `1920×1080`):**
  - Watchdog alive (`taskbar-watchdog.exe` running alongside `liquid-taskbar.exe`, `WS=6.36MB`).
  - WebGL loss/restore & Canvas fallback: `contextLost: true -> false`, `creations` stable (`18 -> 18`), `canvas` toggle verified.
  - Dock hide/show & theme switch (`Smoked Glass` / `Clear Glass`): `visHidden=False`, `visShown=True`.
  - Capture exclusion affinity: `excluded=17` (`WDA_EXCLUDEFROMCAPTURE=0x11`) / `none=0` (`WDA_NONE`).
  - Fullscreen auto-hide & exit wake: `hiddenDuringFullscreen=True`, `restoredAfterExit=True` in **`248ms`**.
  - Hover physics (`1.16x`): dock rect stable (`807x60 -> 807x60`), zero layout reflow.
  - Controls & interaction: 37 UIA nodes (`Start Menu`, `Windows Search`, `Task View`, `Previous Track`, `Play / Pause`, `Next Track`, `Quick Settings`, `Wi-Fi Settings`, `Volume`, `Customize Liquid Glass`), right-click context menu (`Pin to Dock, Minimize Window, Close Window`, `nodeDelta=5`), and minimized app activation (`probeDockButton=True, activated=True`).
- **`DISPLAY6` (`1440×900` Secondary Monitor):** Not connected during this test session (`Monitor Active: \\.\DISPLAY1 1920×1080`, `Secondary Monitor Count=0`, `Shell_SecondaryTrayWnd=not_present_single_monitor`). `enum_tray_windows_cb` in both `win32_shell.rs` and `taskbar_watchdog.rs` explicitly keeps `Shell_SecondaryTrayWnd` visible via `SW_SHOWNOACTIVATE`, but physical `1440×900` multi-monitor live execution requires re-attaching `DISPLAY6`.

## 7. Build & Check Results (After Final Source Edit)

- `npm run check`: **Passed** (`tsc --noEmit`, `vite build` `431.42 kB` JS / `7.55 kB` CSS in `407ms`, `test:lut`, `test:webgl`, `test:migration` `6/6`).
- `cargo test`: **Passed** (`13 passed; 0 failed` in `0.80s`, including `native_taskbar_visibility_preserves_windows_autohide_state` and backdrop benchmarks).
- `cargo build --bin taskbar-watchdog --bin liquid-taskbar`: **Passed** (`2.39s`).
- `cargo build --release --bin taskbar-watchdog --bin liquid-taskbar`: **Passed** (`1m 57s`; `liquid-taskbar.exe = 21,468,109 bytes`, `taskbar-watchdog.exe = 1,269,725 bytes`).
- `scripts/qa/smoke-release.ps1`: **Passed** (`RELEASE_SMOKE_PASSED`).

## 8. Remaining Limitations

1. **Physical `DISPLAY6 (1440×900)` Hardware Absence:** Secondary monitor live behavior could not be executed in this single-monitor session (`AllScreens.Count == 1`).
2. **Simultaneous Process Kill / Explorer Restart / Interactive Sign-Out:** Killing both `liquid-taskbar.exe` and `taskbar-watchdog.exe` at once leaves recovery until Explorer restarts; interactive Windows logoff/shutdown and `explorer.exe` crash-restart were not forced in automated runs.
3. **OBS-Visible (`WDA_NONE`) Strip Approximation:** When OBS capture visibility (`excludeFromCapture: false`) is active, backdrop pixels come from a `14px` strip immediately above the dock (`wr.top - 16`) rather than occluded pixels directly underneath the glass.
4. **Legacy `Clear Glass + none` Migration Heuristic:** Users who intentionally kept `"Clear Glass"` with `"none"` prior to Stage 6.2 are migrated once to `"acrylic"` and can re-select `"none"` persistently once `_migrationVersion: 1` is written.
