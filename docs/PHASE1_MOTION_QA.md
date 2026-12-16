# LiquidTaskbar 2.0 — Phase 1: QA & Verification Report

**Test Environment:** Windows 11 Pro 64-bit (`DISPLAY1` 1920x1080 primary, `DISPLAY6` 1440x900 secondary), unlocked interactive session, all suites run **after the final source edit** (`<= 54s` per suite).

---

## 1. Automated Gate Matrix

| Check / Suite | Command | Result | Key Observed Evidence |
|---|---|---|---|
| **TypeScript, Vite, LUT, WebGL, Migration & Motion Unit Gate** | `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`370ms`), `test:lut`, `test:webgl` (6 valid `smoothstep` bounds), `test:migration` (8/8 cases), `test:motion` (60/120/144 Hz `dt` invariance & symmetry) all exited `0`. |
| **Rust Lib + Watchdog Unit Tests & Debug Build** | `cargo test` & `cargo build --bins` | **PASS** | `37 passed, 0 failed, 1 #[ignore]` (hardware DXGI/popup probe) + `1 passed` (`taskbar_watchdog` unit test); `dev` binaries built cleanly. |
| **Phase 1 Live Motion, Migration & Graphics QA** | `powershell -File .\scripts\qa\phase1-motion-qa.ps1` | **PASS** | Legacy upgrade, Expressive/Balanced/Subtle profiles, launch compression & bounce, restart persistence, OS/QA reduced motion, dark/bright/colorful polarity, 60 Hz drag backdrop responsiveness, and Canvas fallback verified. |
| **Stage 7.3 Drawer Geometry, 100x Stress & Outside-Click** | `powershell -File .\scripts\qa\stage73-probes-bc-h.ps1` | **PASS** | `dockH=60`, `drawerH=443.21px`, `clippedTop=false`, `clippedScroll=false`, `hideShow100Vis=True`, `activeContexts=1`, `orphans=0`. |
| **Stage 7.2.1 WebGL Context Loss & Renderer Stress** | `powershell -File .\scripts\qa\stage721-renderer-stress.ps1` | **PASS** | `cycles30Ms=27501`, `maxCtx=1`, `badFrames=0`, `lostLosses=1`, `restRestores=1`, `restActive=1`, `consoleErrors=[]`. |
| **Stage 7.2.1 Multi-Monitor, Tooltip & Resolution Switch** | `powershell -File .\scripts\qa\stage721-interactive-multimon.ps1` | **PASS** | `STAGE721_INTERACTIVE_MULTIMON_PASS`, `DISPLAY1` + `DISPLAY6` fullscreen isolation, `1600x900` switch & restore, `orphans=0`. |
| **Portable Release Packaging & Crash-Recovery Smoke** | `.\build-release.ps1` + `.\scripts\qa\smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED`: clean shutdown restored taskbar (`abm=0`, `workArea=0,0,1920,1032`, `orphans=0`); `TerminateProcess` recovered in `169ms`. |

*Note on non-rerun Stage suites in this final Phase 1 pass:* `scripts/qa/test-watchdog-failclosed.ps1`, `scripts/qa/test-watchdog-recovery.ps1`, `scripts/qa/stage73-graphics-motion.ps1` (11 optical patterns), and `scripts/qa/stage71-after-verify.ps1` were **NOT TESTED** independently in this Phase 1 pass (`taskbar_watchdog.rs` and `win32_shell.rs` had no code changes; fail-closed/recovery paths remain covered for packaged shutdown & `TerminateProcess` by `smoke-release.ps1`).

---

## 2. Measured Live Phase 1 Results (`phase1-motion-qa.ps1`)

- **Legacy Theme Migration (`P1_LEGACY_MIGRATION`):** Pre-Phase-1 stored theme (`magnification: 1.16`, missing `motionProfile`) upgraded once cleanly to `profile=expressive mag=1.2 blur=acrylic`.
- **Expressive Profile (`P1_EXPRESSIVE`):**
  - Peak scale: `1.20x`, vertical lift: `-6.0px`, max elastic neighbor shift: `8.5px`.
  - Hover shader mix: `1.0`, intensity: `0.85`.
  - Median `rAF` frame step (`p50Dt`): `7ms` (144 Hz monitor cadence).
  - Sibling wrapper horizontal reflow (`maxWrapDx`): `0px` (zero layout shift).
  - Abrupt cursor reversal midpoint: smooth continuity (`revMidMaxScale=1.1422`, no restart/pop).
- **Balanced Profile (`P1_BALANCED`):** `scale=1.1392 minTy=-3.98 maxTx=5.46`.
- **Subtle Profile & Restart Persistence (`P1_SUBTLE`):** `scale=1.08 minTy=-2.01 maxTx=2.41 persisted=subtle` (one-time migration did not clobber explicit choice across restart).
- **Launch Compression + Bounce (`P1_LAUNCH_BOUNCE`):**
  - Compression (~38ms): `compScale=0.9357 compTy=+0.89px`.
  - Upward bounce apex (~123ms): `bounceScale=0.9893 bounceTy=-7.52px`.
  - Final settle (~623ms): `endScale=1 endTy=0 endRunning=False` (`rAF` stopped cleanly).
- **Exit Settling (`P1_EXIT_SETTLED`):** At `420ms` after pointer exit: `maxScale=1 minTy=-0.01 maxTx=0 hoverMix=0.001 running=True` (sub-pixel 0.01px / 0.001 mix tail completing settle on next ticks).
- **Reduced Motion Accessibility (`P1_REDUCED_MOTION`):** `reduced=True scale=1.038 minTy=-0.95 maxTx=0 intensity=0.16` (neighbor push & bounce eliminated, magnification bounded under `1.04x`).
- **Backdrop Polarity, 60 Hz Drag & Canvas Fallback (`P1_BACKDROP_DRAG`, `P1_CANVAS_FALLBACK`):**
  - Polarity class `.liquid-dock.is-light-backdrop`: `darkLight=False`, `brightLight=True`.
  - Continuous drag test: `ticks=1459`, `changed=343` frames captured/uploaded, `dragHz=139.8 Hz` presentation loop, `activeCtx=1`, `fbo=759x58`, `gpuUs=244`, `pendingQ=3`.
  - Canvas fallback hover: `scale=1.1996 minTy=-5.99 maxTx=8.5` (identical Spring/Motion physics when WebGL falls back to Canvas).

---

## 3. Visual Artifacts Verified (`D:\LiquidTaskbar\artifacts\phase1\`)

- `after_expressive_idle.png`, `after_expressive_hover.png`, `after_balanced_hover.png`, `after_subtle_hover.png` (visually inspected via `read_file`: clean progressive elevation and elastic neighbor displacement with crisp specular rim highlight).
- `after_dark_bg.png`, `after_bright_bg.png`, `after_colorful_bg.png` (visually inspected via `read_file`: adaptive light/dark foreground polarity, smooth diffused environmental color transmission, readable tray/media icons).

---

## 4. Portable Release Package (`D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\`)

- Built via `build-release.ps1` and verified via `smoke-release.ps1`:
  - `liquid-taskbar.exe` (`22,173,867` bytes)
  - `taskbar-watchdog.exe` (`1,283,202` bytes)
  - `WebView2Loader.dll` (`160,880` bytes)
  - `README.md`, `THIRD_PARTY_LICENSES.md`, `WATCHDOG_ARCHITECTURE.md`, `resources/`
