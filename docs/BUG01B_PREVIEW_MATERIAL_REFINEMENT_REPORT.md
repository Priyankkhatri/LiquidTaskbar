# LiquidTaskbar 2.0 — Bug 01B: Liquid Glass Material Calibration & Premium Preview Refinement Report

**Date:** 2026-12-16  
**Baseline:** `main` @ `00d755b9126d6b3d16bd91961736d6eefdf3193d` (`303` commits) + Bug 01 local working tree  
**Environment:** Windows 11 64-bit, `12` logical processors, Dual monitors: `DISPLAY1` (`1920x1080`) + `DISPLAY6` (`1440x900`)  
**Git Status:** Local uncommitted changes only (no push, no history rewrites).

---

## 1. Visual Diagnosis From Bug 01 Screenshots

Comparing the original preview (`artifacts/bug01/before_*.png`) with Bug 01 (`artifacts/bug01/after_colorful.png`):
- **Why Bug 01 looked like a purple/pink translucent plastic panel:**
  1. `DOCK_GLASS_DEFAULTS` applied `saturation: +0.30` (boosting background chroma by up to `+30%`) to the taller preview surface.
  2. `veilAlpha` was only `0.24` on dark/colorful wallpapers while `edgeSharpness` and `coreMask` attenuated the veil over the outer rim, allowing neon magenta/purple wallpapers to flood the frame.
  3. `.preview-card` used `rgba(255, 255, 255, 0.045)` (translucent white), brightening vivid backgrounds pink/lavender rather than grounding the cards in deeper smoked graphite.
  4. Nested 1px borders across Layer A -> Layer C -> Layer D created double wireframe lines around thumbnails.

---

## 2. Smoked Liquid Glass Material Calibration & Four-Layer Hierarchy

### Shader Calibration ([`src/graphics/liquidGlassShaders.ts`](file:///D:/LiquidTaskbar/src/graphics/liquidGlassShaders.ts), [`src/graphics/liquidGlassConfig.ts`](file:///D:/LiquidTaskbar/src/graphics/liquidGlassConfig.ts))
- **`FS_GLASS` vibrance clamp:** Clamped `vibScale = clamp(1.0 + u_sat * (1.0 - smoothstep(0.15, 0.65, chroma) * 0.45), 0.25, 1.45)` so negative `u_sat` safely attenuates extreme wallpaper saturation without changing dock behavior (`u_sat = +0.30`).
- **Preview optical calibration (`surfaceKind === "preview"`):**
  - `saturation`: **`-0.44`** (retains subtle environmental color influence while eliminating neon pink/purple cast).
  - `zRadius`: `DOCK_GLASS_DEFAULTS.zRadius` (`11.4`, matching the dock's meniscus curvature) with `refraction * 0.65`, `chromAberration * 0.45`, and `edgeSharpness: 0.18`.
  - **Adaptive smoked/crystal veil:**
    - Dark / colorful (`!isLightBackdrop`): `veilColor = [0.026, 0.033, 0.048]`, `baseVeil = 0.50` (`min 0.70`), `brightness = -0.04` -> neutral obsidian-graphite smoked glass.
    - Bright (`isLightBackdrop`): `veilColor = [0.955, 0.968, 0.985]`, `baseVeil = 0.44` (`min 0.70`) -> crisp frosted architectural crystal.
  - Restrained optical rim/highlights: `edgeHighlight: 0.072 / 0.092`, `fresnel: 0.46 / 0.68`, `specular: 0.095 / 0.125`.

### Material Layering ([`src/styles.css`](file:///D:/LiquidTaskbar/src/styles.css))
- **Layer A — Outer Glass Shell (`.preview-glass-frame` + `LiquidGlassSurface`):** Smoked-obsidian / frosted-crystal WebGL glass with `border-radius: 20px`, understated hairline inner rim (`rgba(255, 255, 255, 0.085)`), and soft top-edge specular gradient (`rgba(255, 255, 255, 0.055)` -> transparent).
- **Layer B — Header Surface (`.preview-panel-header`):** Calmer header strip with hairline bottom separator (`rgba(255, 255, 255, 0.06)`) and smoked pill window-count badge (`rgba(10, 14, 22, 0.34)` dark / `rgba(255, 255, 255, 0.56)` light).
- **Layer C — Preview Cards (`.preview-card`):** Deeper, higher-stability smoked graphite cards (`rgba(11, 15, 23, 0.54)` idle, `rgba(15, 20, 31, 0.66)` hover, `rgba(14, 19, 30, 0.64)` active on dark; `rgba(255, 255, 255, 0.56..0.76)` on bright), `border-radius: 13px`, single `1px` hairline border and soft top sheen.
- **Layer D — Native DWM Thumbnail Well (`.preview-card-thumb`):** Removed the redundant inner border (`border: none`, `border-radius: 9px`, neutral substrate `rgba(6, 9, 15, 0.30)` dark / `rgba(15, 23, 42, 0.035)` light) so live DWM pixels stay unblurred and integrated.

---

## 3. Multi-Background Visual QA Results (`artifacts/bug01/bug01b_*.png`)

Captured at matching `955x328` framing across six backgrounds with real desktop dock + 3-window preview (`Alpha` Red, `Beta` Blue, `Gamma` Minimized Teal):

| Scenario | Artifact | Visual Verification |
|---|---|---|
| **Colorful Gradient** | [`bug01b_colorful.png`](file:///D:/LiquidTaskbar/artifacts/bug01/bug01b_colorful.png) | Neon blue/gold/magenta wallpaper is tamed into smoked obsidian-slate glass with subtle warm environmental influence, deep graphite cards, and cohesive optical perimeter matching the floating dock. |
| **Pure Black** | [`bug01b_black.png`](file:///D:/LiquidTaskbar/artifacts/bug01/bug01b_black.png) | Clean smoked obsidian silhouette with restrained top specular crown and subtle inner rim; crisp card separation without harsh white outlines. |
| **Pure White** | [`bug01b_white.png`](file:///D:/LiquidTaskbar/artifacts/bug01/bug01b_white.png) | Frosted neutral crystal panel (`is-light-backdrop`), legible dark ink (`#0F172A`), subtle outer rim, zero grey muddiness, zero stacked thumbnail borders. |
| **Dark Graphite** | [`bug01b_dark.png`](file:///D:/LiquidTaskbar/artifacts/bug01/bug01b_dark.png) | Layered charcoal depth across shell -> header -> cards -> crisp Red/Blue/Teal live thumbnails. |
| **Bright Blue** | [`bug01b_blue.png`](file:///D:/LiquidTaskbar/artifacts/bug01/bug01b_blue.png) | Cool smoked slate-navy glass; deep cards anchor thumbnails cleanly without turning neon blue. |
| **Vivid Amber/Orange** | [`bug01b_amber.png`](file:///D:/LiquidTaskbar/artifacts/bug01/bug01b_amber.png) | Automatically adapts to frosted warm ivory crystal with dark slate typography, keeping header and titles legible over bright gold/orange luminance. |

---

## 4. Verification & Regression Results (Post-Final Edit)

| Check / Suite | Result | Observed Evidence |
|---|---|---|
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`351ms`), `test:lut`, `test:webgl`, `test:migration` (`8/8`), `test:motion` |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `51 passed, 0 failed, 2 ignored`; Watchdog: `1 passed` |
| `.\build-release.ps1` | **PASS** | `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` (`LiquidTaskbar-win64.zip`, `6583187` bytes) |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`exitCode=0`, `TerminateProcess` `142ms`, `orphans=0`) |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS** | `prevVis=True`, `insideStayedOpen=True`, `escBefore=True escAfter=False`, `outBefore=True outAfter=False`, `closedWinGone=True siblingAlive=True`, `finalActive=0 finalReg=36 finalUnreg=36` |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS** | `PHASE4C_MULTIMON_QA_PASSED` (`dockCount=2`, `tray1Vis=False`, `tray2Vis=False`, `TerminateProcess` `551ms`, `orphans=0`) |
| `scripts/qa/test-taskbar-restoration.ps1` | **PASS** | `7/7` scenarios (`TEST1..TEST7`, `TEST2` `57ms`, `TEST5` `reHidden=True`, `TEST7` `5/5`, `orphans=0`) |
