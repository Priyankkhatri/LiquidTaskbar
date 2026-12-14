# Optical Material Pipeline

## Real Desktop Pixel Transmission
- `win32_shell::capture_dock_backdrop` samples a `256×24` downsampled strip via GDI `StretchBlt` (`HALFTONE`).
- Baseline `benchmark_backdrop_capture_latency` (`n=30`, full desktop source): `avg=7621µs`, `p95=12826µs`, `max=13365µs`.
- When `WDA_EXCLUDEFROMCAPTURE` is active, it samples directly behind `GetWindowRect(hwnd)`.
- When OBS-visible (`WDA_NONE`) is active, it samples the `14px` strip immediately above the dock (`wr.top - 16`) to avoid recursive self-capture.
- `LiquidBackdropCanvas` renders an opaque `18px`-blurred core (`rgba(10,13,18,0.92)` / `rgba(244,247,251,0.92)`) to suppress sharp background text, plus 3 concentric curved meniscus bands (`10px`, `6px`, `3px`) and `28px` end-cap lensing.

## Adaptive Ink & Simulated Lighting
- `avgLuma` hysteresis (`> 0.62` light, `< 0.52` dark) flips text and system icons between white and dark slate ink.
- CSS `1px` Fresnel rim, `.liquid-gloss-arc`, `.liquid-specular-sheen`, and SVG `<feDisplacementMap>` provide simulated edge lighting (not ray-traced refraction).
