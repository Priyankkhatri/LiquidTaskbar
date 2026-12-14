# Optical Material Pipeline

## Real Desktop Pixel Transmission
- `win32_shell::capture_dock_backdrop` samples a `256×24` downsampled strip via GDI `StretchBlt` (`HALFTONE`).
- When `WDA_EXCLUDEFROMCAPTURE` is active, it samples directly behind `GetWindowRect(hwnd)`.
- When OBS-visible (`WDA_NONE`) is active, it samples the `14px` strip immediately above the dock (`wr.top - 16`) to avoid recursive self-capture.
- `LiquidBackdropCanvas` renders the `256×24` texture at `globalAlpha: 0.86` with `blur(11px) saturate(145%)`, plus `7px` top/bottom meniscus edge bands (`1.10x` horizontal magnification, `blur(3.5px) brightness(1.08)`).

## Adaptive Ink & Simulated Lighting
- `avgLuma` hysteresis (`> 0.62` light, `< 0.52` dark) flips text and system icons between white and dark slate ink.
- CSS `1px` Fresnel rim, `.liquid-gloss-arc`, `.liquid-specular-sheen`, and SVG `<feDisplacementMap>` provide simulated edge lighting.
