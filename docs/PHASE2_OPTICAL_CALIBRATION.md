# LiquidTaskbar 2.0 — Phase 2: Optical Calibration Matrix & Measurements

All screenshots were captured through the production-path frozen `WDA_EXCLUDEFROMCAPTURE` sampler (`phase2-optical-qa.ps1`) with identical background patterns, dock geometry (`dockHeight = 60`, `cornerRadius = 30`, `blurMode = "acrylic"`, `refractionStrength = 6`, `glassOpacity = 0.02`), and hardware desktop session (`DISPLAY1` 1920x1080).

---

## 1. Key Parameter Calibrations

| Parameter | Phase 1 Baseline | Phase 2 Calibrated | Purpose |
|---|---:|---:|---|
| `BLUR_PROFILES.acrylic.blurAmount` | `0.42` | `0.48` | Smoother fine-text diffusion in center core without adding passes (`blurIterations` stays `4`). |
| `DOCK_GLASS_DEFAULTS.edgeSharpness` | `0.22` | `0.68` | Separates crystal-clear refracted outer meniscus from diffused frosted interior. |
| `DOCK_GLASS_DEFAULTS.tintStrength` | `0.12` | `0.05` | Eliminates cool bluish cast over warm dark wallpapers and neutral blacks. |
| `DOCK_GLASS_DEFAULTS.saturation` | `0.24` | `0.30` | Preserves environmental vibrance through frosted scattering without oversaturation. |
| `baseVeil` (Light / Dark) | `0.16 / 0.14` | `0.13 / 0.14` | Prevents light washout on bright/white scenes while `coreMask` concentrates veil toward interior. |
| `DOCK_GLASS_DEFAULTS.specular` | `0.14` | `0.16` | Sharper cursor-responsive silk highlight across Expressive / Balanced / Subtle profiles. |

---

## 2. Quantitative Before / After Comparison (`D:\LiquidTaskbar\artifacts\phase2\`)

Measured via Python/NumPy luminance & gradient analysis across identical ROI strips (`topRim`, `core`, `botRim`):

| Scenario File | Metric | Phase 1 Baseline | Phase 2 Refined | Observed Physical Change |
|---|---|---:|---:|---|
| `02_pure_white.png` | `topRimMin` / `topRimStd` | `255.0` / `0.00` | `243.1` / `4.43` | Eliminated flat `#FFFFFF` rim washout; visible crystal TIR bevel depth (`botRimStd` `0.09 -> 4.80`). |
| `05_checkerboard.png` | `rimGradX` / `topRimStd` | `2.58` / `20.21` | `5.08` / `38.87` | **+96.9% sharper refractive perimeter** around curved edges & end caps. |
| `05_checkerboard.png` | `coreGrad` / `coreStd` | `11.83` / `23.29` | `10.67` / `21.79` | Simultaneously softer, cleaner interior frosted diffusion. |
| `06_fine_text.png` | `coreGrad` / `botRimStd` | `12.94` / `10.58` | `11.40` / `17.11` | **-11.9% sharp text bleed** in frosted core while bottom meniscus transmits light crisply. |
| `03_dark_colorful.png` | Mean chroma `sat` | `44.29` | `46.75` | Richer dark crimson/navy color transmission without neutral grey haze. |
| `04_bright_colorful.png` | Mean chroma `sat` | `56.64` | `59.93` | Coral and cyan hues pass cleanly around curved glass boundary. |

### Profile-Differentiated Optical Hover Response (`dark_color` lower meniscus ROI `y = -14..-6`)

- `08_hover_expressive.png`: `+8.77` luma delta (idle baseline diff) vs `+1.08` far right unhovered edge.
- `09_hover_balanced.png`: `+6.17` luma delta.
- `10_hover_subtle.png`: `+3.63` luma delta.

---

## 3. Visual Artifacts Captured (`before/` and `after/`)

- `01_pure_black.png`, `02_pure_white.png`, `03_dark_colorful.png`, `04_bright_colorful.png`
- `05_checkerboard.png`, `06_fine_text.png`, `07_desktop_idle.png` (plus `_raw.png` native captures)
- `08_hover_expressive.png`, `09_hover_balanced.png`, `10_hover_subtle.png`, `12_pointer_sweep_right.png`
- `mode_none.png`, `mode_blur.png`
