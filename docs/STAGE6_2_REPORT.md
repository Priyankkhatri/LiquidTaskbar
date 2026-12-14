# Stage 6.2: Acrylic Default Calibration & Windows Shell Safety Report

## 1. Acrylic Default & Safe One-Time Migration (Task 1)
- Updated `THEME_PRESETS["Clear Glass"].blurMode` and `DEFAULT_THEME.blurMode` in `src/types.ts` to `"acrylic"` so fresh installs and **Reset to Defaults** use the Acrylic glass profile (`blurAmount = 0.30, blurIterations = 3`) instead of `"none"` (`0` blur passes).
- Added `src/utils/themeMigration.ts` (`resolveMigratedTheme`, `migrateStoredTheme`, `markUserBlurChoice`) wired into `src/hooks/usePersistentState.ts`, `src/App.tsx`, and `src/components/CustomizerPanel.tsx`:
  - Preserves all saved user preferences without wiping `localStorage`.
  - Upgrades legacy `Clear Glass` (`blurMode: "none"`) once on first run (`liquid_taskbar_migrated_acrylic_v1`) while leaving every deliberately chosen `"none"` (`liquid_taskbar_blur_user_set_v1` or post-migration state) untouched.
  - Verified all 4 migration cases via `scripts/qa/test-theme-migration.mjs` (`npm run test:migration`).

## 2. Acrylic & Dark-Background Calibration (Tasks 2 & 3)
- Fixed a polarity desynchronization bug in `src/components/LiquidGlassSurface.tsx` and `src/components/LiquidBackdropCanvas.tsx` where `isLightRef` initialized to `false` on renderer mount/switch, leaving dark backdrops stuck in light ink when transitioning from bright scenes. Passing `isLightBackdrop` directly keeps polarity synchronized across renderer toggles and fallbacks.
- Improved dark-backdrop monochrome foreground contrast (`src/styles.css`, `src/graphics/liquidGlassConfig.ts`) without altering application `<img>` colors or adding a permanent grey veil:
  - `.liquid-dock:not(.is-light-backdrop)` uses `rgba(255, 255, 255, 0.97)` ink with subtle `drop-shadow(0 1px 2px rgba(0, 0, 0, 0.55))` on monochrome utility, media, tray, and clock glyphs, plus refined divider/sliver opacity (`0.22` / `0.36`).
  - Refined Acrylic dark config (`veilColor: [0.02, 0.03, 0.05]`, `fresnel: 0.78`, `edgeHighlight: 0.11`, `specular: 0.15`) so pure-black glass retains clear obsidian edge definition while bright backgrounds keep crisp dark ink.

## 3. Native Windows Taskbar Auto-Hide Preservation (Task 4)
- Removed `set_shell_tray_autohide` (`SHAppBarMessage(ABM_SETSTATE, ABS_AUTOHIDE)` / `ABM_SETSTATE(0)`) completely from `src-tauri/src/win32_shell.rs` so hiding `Shell_TrayWnd` never mutates the user's global Windows taskbar preference or secondary displays.
- Preserved `Shell_SecondaryTrayWnd` visibility (`SW_SHOWNOACTIVATE`) and existing `SPI_GETWORKAREA` / `SPI_SETWORKAREA` expansion/restoration.
- Added `install_taskbar_recovery_hooks`, `restore_shell_on_termination`, `SetConsoleCtrlHandler` (`CTRL_C_EVENT`, `CTRL_BREAK_EVENT`, `CTRL_CLOSE_EVENT`), panic hook chaining, and `TaskbarRestoreGuard` (`Drop`) in `src-tauri/src/lib.rs` and `src-tauri/Cargo.toml` (`Win32_System_Console`).
- Verified `ABM_GETSTATE` invariance in both Rust (`cargo test native_taskbar_visibility_preserves_windows_autohide_state`: `state_before == state_while_hidden == state_after`) and live Windows capture (`ABM_GETSTATE before = 1`, `after = 1`, `preserved = True`).

## 4. Ten-Scenario 3-Way Runtime QA (`Canvas` | `WebGL Acrylic` | `WebGL None`, Task 5)
Captured across all 10 scenarios in both idle and hover states (`scripts/qa/capture-stage6.2-matrix.ps1` + `scripts/qa/analyze-stage6.2.py`, `artifacts/hover-tests/stage6.2/`):
- **01-pure-black:** `trayMeanLuma = 25.4`, `peakLuma = 252.0` (`canvas` / `webgl-acrylic` / `webgl-none`) — crisp white utility/media/tray/clock glyphs over neutral deep glass.
- **02-pure-white:** `trayMeanLuma = 241.6`, `peakLuma = 255.0` — clean crystal silhouette with crisp dark adaptive ink.
- **06-dark-text-app & 07-bright-text-app:** `webgl-acrylic` (`blurAmount = 0.30, 3 passes`) softens text clutter (`centerSpread` reduced `239.3 → 227.5` dark, `221.8 → 216.1` bright) while preserving colour transmission (`03`, `05`, `08`, `09`) and curved perimeter lensing.
- **10-normal-desktop:** Confirmed `1.16x` hover scaling, clean monochrome readability, and genuine window compositing over live desktop apps.

## 5. Build, Reliability & Regression Results (Task 6)
- `scripts/qa/test-stage6.1-reliability.ps1`: Passed (`WEBGL_lose_context` recovery on same context, `simulateInitFail` Canvas fallback `activeContexts = 0`, clean recovery `activeContexts = 1`, hide/show zero extra contexts, `759×41 -> 784×66` FBO resize).
- `npm run check` (`tsc --noEmit && vite build && npm run test:lut && npm run test:webgl && npm run test:migration`): Passed (Vite `606ms`, all 3 JS/WebGL/Migration test suites passed).
- `cargo test` (`src-tauri`): `13 passed, 0 failed` (`0.86s`).
- `cargo build` (`src-tauri` dev binary): Succeeded (`0.53s`).
