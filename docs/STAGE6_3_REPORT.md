# LiquidTaskbar Stage 6.3 Report: Crash Recovery, Readability QA & Release Readiness

## 1. Watchdog Architecture

An out-of-process Win32 recovery executable (`src-tauri/src/bin/taskbar_watchdog.rs` -> `taskbar-watchdog.exe`) runs alongside `liquid-taskbar.exe` whenever the native primary taskbar is hidden (see [WATCHDOG_ARCHITECTURE.md](WATCHDOG_ARCHITECTURE.md)):

- **Ordered startup with kernel handle (`src-tauri/src/win32_shell.rs`):** `set_native_taskbar_visible(false)` captures the original primary work area (`SPI_GETWORKAREA`), creates a unique manual-reset named event (`CreateEventW`), duplicates an inheritable kernel process handle via `DuplicateHandle(..., PROCESS_SYNCHRONIZE.0, true, ...)`, and launches `taskbar-watchdog.exe` (`CREATE_NO_WINDOW`) with `--pid`, `--parent-handle`, `--work-area`, and `--stop-event` **before** hiding `Shell_TrayWnd` or calling `SPI_SETWORKAREA`.
- **Kernel wait (`taskbar_watchdog.rs`):** Validates the inherited `--parent-handle` via `GetHandleInformation` (with `OpenProcess(PROCESS_SYNCHRONIZE, false, pid)` fallback for standalone CLI recovery) and blocks in `WaitForMultipleObjects(&[stop_event, proc_handle], false, INFINITE)`.
- **Abrupt termination recovery:** When `proc_handle` signals first (`WAIT_OBJECT_0 + 1`) — including `TerminateProcess`, `taskkill /F`, Task Manager End Task, or process crash — `recover_taskbar_and_workarea()` shows `Shell_TrayWnd` and any `Shell_SecondaryTrayWnd` (`SW_SHOWNOACTIVATE`) and restores `SPI_SETWORKAREA(..., SPIF_SENDCHANGE)` without ever calling `ABM_SETSTATE`.
- **Clean exit, helper startup failure & respawn:** `stop_watchdog()` restores in-process and signals `stop_event` so `taskbar-watchdog.exe` exits with zero orphans; if killed mid-run, `start_tray_guard()` spawns a replacement helper; if helper startup fails, in-process `RunEvent::Exit`, `TaskbarRestoreGuard`, `SetConsoleCtrlHandler`, and panic hook still recover cleanly.
- **Hidden-WebView fullscreen wake (`src-tauri/src/lib.rs`, `src/App.tsx`):** Edge-triggered Win32 monitor emits `"dock-env-refresh"` whenever fullscreen exits or cursor approaches the bottom screen edge while hidden, preventing Chromium background timer throttling after `SW_HIDE`.

## 2. Forced-Termination Recovery Results

### Debug 7-Case Watchdog Suite (`scripts/qa/test-watchdog-recovery.ps1`)
- **Case 1 (`TerminateProcess`, `liquid-taskbar.exe` PID `25396` / watchdog PID `32308`):** `hasParentHandle=True`, `ok=True` -> `trayVisible=True`, `workArea=0,0,1920,1080`, `abmState=1`, `orphans=0`.
- **Case 2 (Watchdog PID `20468` killed mid-run):** `start_tray_guard()` respawned `newPid=30044`; subsequent parent kill restored `trayVisible=True`, `workArea=0,0,1920,1080`, `orphans=0`.
- **Case 3 (`WM_CLOSE` normal shutdown):** `closeSent=True`, `cleanExit=True`, `trayVisible=True`, `workArea=0,0,1920,1080`, `orphans=0`.
- **Case 4 (Dead/missing `--pid 999999` standalone):** Recovered immediately and exited with `exitCode=0`.
- **Case 5 (Helper startup failure via `LIQUID_TASKBAR_WATCHDOG_PATH`):** `cleanExit=True`, `watchdogCount=0`, `trayVisible=True`, `workArea=0,0,1920,1080`, `abmState=1`.
- **Case 6 (Main-thread Rust `panic!` unwind via `--debug-panic`):** `hidDuringRun=True`, `exited=True`, `trayVisible=True`, `workArea=0,0,1920,1080`, `orphans=0`.
- **Case 7 (External `taskkill /F /PID`):** `trayVisible=True`, `workArea=0,0,1920,1080`, `abmState=1`, `orphans=0`.

### Release Binary Runtime Smoke Test (`scripts/qa/smoke-release.ps1`)
- **Release Clean Shutdown (`WM_CLOSE` on PID `29772`, `dockRect=760x62`):** `exited=True`, `exitCode=0`, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`, `orphans=0`.
- **Release `TerminateProcess` Recovery:** `terminated=True`, `recovered=True` in **`elapsedMs=177`**, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`.

*Note on OS-level cases:* `SetConsoleCtrlHandler` handles `CTRL_LOGOFF_EVENT` / `CTRL_SHUTDOWN_EVENT` and missing-PID fallback paths are verified, while interactive Windows session sign-out/shutdown and forced `explorer.exe` crash-restart were not destructively executed in this unattended session.

## 3. Controlled & App Background Readability Comparisons (`scripts/qa/capture-stage6.3-readability.ps1`, `scripts/qa/analyze-stage6.3-readability.py`)

Measured local text-edge gradient (`grad`) separately from chromatic color transmission (`chromaRetained` vs bare ground-truth capture with dock hidden) across unobstructed center glass, top/bottom meniscus, and left/right rounded caps:

| Scenario | Mode | Bare Behind | Before Dock | Center Glass | Suppression | Top / Bot Meniscus | L / R Cap | Chroma Retained |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `teal-text` (`#0e6e7d` + text) | **`webgl-acrylic`** | `25.14` | `23.80` | **`4.82`** | **`80.8%`** | `25.23` / `2.47` | `3.86` / `3.82` | **`107.6%`** |
| `teal-text` | `canvas` | `25.14` | `23.80` | `1.12` | `95.5%` | `15.32` / `1.07` | `0.64` / `0.53` | `157.3%` |
| `coral-text` (`#b83a5e` + text) | `webgl-none` | `25.30` | `23.94` | `19.02` | `24.8%` | `35.10` / `2.58` | `18.88` / `14.70` | `99.1%` |
| `coral-text` | **`webgl-acrylic`** | `25.30` | `23.94` | **`4.99`** | **`80.3%`** | `25.89` / `2.47` | `3.93` / `3.94` | **`100.9%`** |
| `coral-text` | `canvas` | `25.30` | `23.94` | `1.15` | `95.5%` | `15.59` / `1.02` | `0.64` / `0.55` | `151.8%` |
| `teal-solid` (`#0e6e7d`, no text) | **`webgl-acrylic`** | `0.00` | `0.00` | **`0.89`** | `n/a` | `3.48` / `2.12` | `0.19` / `0.08` | **`103.5%`** |

### App-Text Scenarios (`stage6.2` un-occluded clear glass)
- `06-dark-text-app`: `beforeDock=35.21` -> `webgl-none`: `14.77` (`58.1%`) -> **`webgl-acrylic`**: **`5.05`** (**`85.7%`** suppression, `topMeniscus=12.21`) -> `canvas`: `1.44` (`95.9%`).
- `07-bright-text-app`: `beforeDock=48.26` -> `webgl-none`: `18.13` (`62.4%`) -> **`webgl-acrylic`**: **`6.42`** (**`86.7%`** suppression, `topMeniscus=10.31`) -> `canvas`: `1.07` (`97.8%`).

**Result:** `webgl-acrylic` suppresses sharp behind-dock text edges by **80.3%–86.7%** across both synthetic uniform backgrounds and real desktop windows while maintaining **100.9%–107.6%** color chroma fidelity (`teal-solid` interior baseline `grad=0.89`), confirming final calibration needs no extra blur or opacity.

## 4. Final Material Parameters (`src/graphics/liquidGlassConfig.ts`, `src/types.ts`)

- **Default Renderer:** WebGL 1 (`512×48` native desktop sample via GDI `StretchBlt`, FNV-1a `frameHash` upload deduplication) with automatic Canvas 2D fallback.
- **Default Blur Profile (`DEFAULT_THEME.blurMode = "acrylic"`):** `blurAmount: 0.3`, `blurIterations: 3` (`none`: `0.0 / 0`, `blur`: `0.62 / 6`).
- **Optical Uniforms (`DOCK_GLASS_DEFAULTS` & `buildDockShaderConfig`):**
  - `refraction: 0.65` (scaled by `refractionStrength / 9.2`, default `6`)
  - `chromAberration: 0.025`, `cornerRadius: 30` (`0` in AppBar mode), `zRadius: 16.2` (`dockHeight * 0.27`), `centerPull: 0.4`, `edgeSharpness: 0.45`, `distortion: 0.005`
  - **Polarity calibration:** Dark (`veilColor: [0.02, 0.03, 0.05]`, `baseVeil: 0.14`, `fresnel: 0.78`, `specular: 0.15`, `edgeHighlight: 0.11`, `brightness: -0.01`); Light (`veilColor: [0.95, 0.97, 0.99]`, `baseVeil: 0.16`, `fresnel: 0.55`, `specular: 0.11`, `edgeHighlight: 0.09`, `brightness: 0.02`); `veilAlpha = min(0.55, baseVeil + glassOpacity * 0.45)`.

## 5. Migration Compatibility Results (`src/utils/themeMigration.ts`, `scripts/qa/test-theme-migration.mjs`)

All **6/6** assertions passed:
1. Fresh install uses `DEFAULT_THEME.blurMode = "acrylic"`.
2. Legacy `{ presetName: "Clear Glass", blurMode: "none" }` upgrades once to `"acrylic"` preserving unrelated preferences (`dockHeight`, `autoHide`, `glassOpacity`, etc.).
3. Migration stamps `THEME_MIGRATION_VERSION = 1` once; subsequent explicit `"none"` choices remain `"none"`.
4. Pre-migration non-default presets (`Pure Minimal` / customized configs) preserve `"none"`.
5. Reset to Defaults uses `DEFAULT_THEME.blurMode = "acrylic"`.
6. Pinned apps key (`liquid_taskbar_pinned_v1`) remains untouched.

- **Documented Limitation:** Unversioned legacy configs cannot distinguish untouched `Clear Glass` defaults from an intentional `Clear Glass + blurMode: "none"` selection; migration upgrades it once and permanently respects subsequent `"none"` changes.

## 6. Dual-Monitor & Interactive Regression Results (`scripts/qa/test-stage6.3-regression.ps1`)

- **`\\.\DISPLAY1` (`1920×1080` Primary):** Passed `STAGE63_REGRESSION_PASSED` — watchdog alive (`PID=6620`, `WS=6.43MB`), WebGL loss/restore & Canvas fallback (`creations: 8 -> 8`), hide/show & theme switch, `WDA_EXCLUDEFROMCAPTURE` toggle (`excluded=17` / `none=0`), fullscreen auto-hide & restore (`123ms`), `1.16x` hover rect stability (`807x60 -> 807x60`), 35 UIA controls, context menu (`Pin to Dock`, `Minimize Window`, `Close Window`, `nodeDelta=7`), minimized app activation (`probeDockButton=True`, `activated=True`), and interactive Media + Volume clicks (`mediaClicked=True`, `volToggledAndRestored=True`).
- **`DISPLAY6` (`1440×900` Secondary):** Physically disconnected in this hardware session (`Monitor Active: \\.\DISPLAY1 1920×1080`, `Secondary Monitor Count=0`, `Shell_SecondaryTrayWnd=not_present_single_monitor`). Secondary native taskbar preservation is implemented (`SW_SHOWNOACTIVATE` in `win32_shell.rs` and `taskbar_watchdog.rs`), while live `1440×900` testing remains pending hardware reconnection.

## 7. Build & Verification Results

- `npm run check`: **Passed** (`tsc --noEmit`, `vite build` `431.42 kB` JS / `7.55 kB` CSS in `393ms`, `test:lut`, `test:webgl`, `test:migration` `6/6`).
- `cargo test`: **Passed** (`13 passed; 0 failed` in `0.83s`).
- `cargo build --bin taskbar-watchdog --bin liquid-taskbar`: **Passed** (`0.46s`).
- `cargo build --release --bins`: **Passed** (`24.35s`; `liquid-taskbar.exe = 21,439,827 bytes`, `taskbar-watchdog.exe = 1,270,851 bytes`).
- `scripts/qa/smoke-release.ps1`: **Passed** (`RELEASE_SMOKE_PASSED`).

## 8. Remaining Limitations

1. **Physical `DISPLAY6 (1440×900)` Hardware Absence:** Secondary monitor live execution could not be performed with `AllScreens.Count == 1`.
2. **Interactive Logoff/Shutdown & Explorer Crash:** `CTRL_LOGOFF_EVENT` / `CTRL_SHUTDOWN_EVENT` and missing-PID startup recovery are implemented and tested statically/standalone, whereas destructive interactive sign-out and live `explorer.exe` termination were not run automatically.
3. **Simultaneous Process Kill:** Killing both `liquid-taskbar.exe` and `taskbar-watchdog.exe` at once defers recovery until Explorer restarts or `taskbar-watchdog.exe` runs manually.
4. **OBS-Visible (`WDA_NONE`) Strip Sampling:** Samples the `14px` strip immediately above the dock rather than occluded pixels directly underneath.
