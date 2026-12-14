# Optical Material Pipeline

## Real Desktop Pixel Transmission
- `win32_shell::capture_dock_backdrop` samples a `256×24` downsampled strip via GDI `StretchBlt` (`HALFTONE`).
- Baseline `benchmark_backdrop_capture_latency` (`n=30`, full desktop source): `avg=7621µs`, `p95=12826µs`, `max=13365µs`.
- When `WDA_EXCLUDEFROMCAPTURE` is active, it samples directly behind `GetWindowRect(hwnd)`.
- When OBS-visible (`WDA_NONE`) is active, it samples the `14px` strip immediately above the dock (`wr.top - 16`) to avoid recursive self-capture.
- `LiquidBackdropCanvas` renders a `14px`-blurred diffused core (`rgba(244,247,251,0.85)` light / `rgba(10,13,18,0.90)` dark, keeping opacity `<= 0.92`) to suppress sharp background text without bright-background cloudiness, remaps the `256×24` sample through a precomputed pill-lens UV LUT (`src/utils/lensLut.ts`, identity at center, inward edge shift at meniscus/caps), and composites `10px` (`blur(5px)`) and `5px` (`blur(2.2px)`) meniscus bands.
- Stage 5.2 empirical verification (`scripts/qa/analyze-stage5.2.py`): `75.2%–76.6%` contrast suppression at meniscus, `-14px` / `+10px` inward horizontal displacement at left/right caps, `WorkingSet = 36.43 MB`, `Private = 6.01 MB`.
- **WebGL Liquid Glass Pipeline (Stage 6, Default):** [LiquidGlassSurface.tsx](../src/components/LiquidGlassSurface.tsx) hosts a single reusable WebGL 1 context ([LiquidGlassRenderer.ts](../src/graphics/LiquidGlassRenderer.ts)) running adapted MIT shaders from `@ybouane/liquidglass` ([liquidGlassShaders.ts](../src/graphics/liquidGlassShaders.ts)): FBO upload of `512×48` native RGBA pixels (`98 KB`, `frameHash`-deduplicated), 5-pass separable 9-tap Gaussian blur (`blurAmount = 0.42–0.52`), rounded-rect SDF + `16.2px` bevel height field (`u_centerPull = 0.4`), biconvex entry/exit refraction (`0.65`), chromatic aberration (`0.025`), Fresnel (`0.7`), Blinn-Phong specular (`u_pointerX`), and adaptive dark/light veil. Automatic fallback switches cleanly to `LiquidBackdropCanvas` if WebGL init fails or context is lost.
- Stage 6 telemetry (`512×48`): idle combined CPU `avg = 0.69%` (WebView2 `0.35%`, GPU `0.00%` when desktop is unchanged), animated upload `avg = 120µs`, blur `avg = 30µs`, shader `avg = 30µs`, total `avg = 190µs`.
- Stage 5.3 production-path two-phase verification (`scripts/qa/capture-stage5.3.ps1` + `scripts/qa/analyze-stage5.3.py` + `scripts/qa/validate-lens-lut.mjs`): `1760/1760` center LUT identity, `maxSymmetryErrorPx = 0`, measured meniscus vertical shift `dy = +4px` (top) / `-2px` (bottom), left/right cap shift `dx = -14px` / `+2px`, and `19%–27.6%` vertical/checkerboard feature contrast retention.
- Stage 5.3 performance (`scripts/qa/measure-canvas-draw.ps1` + `scripts/qa/measure-stage5.3-perf.ps1`): LUT remap `avg=204.2µs`, flushed Edge Canvas draw `avg=8372.5µs`, combined `liquid-taskbar` + WebView2 CPU `avg=3.77%`, pid-matched GPU engine `avg=4.72%`.

## Adaptive Ink & Simulated Lighting
- `avgLuma` hysteresis (`> 0.62` light, `< 0.52` dark) flips text and system icons between white and dark slate ink.
- CSS `1px` Fresnel rim, `.liquid-gloss-arc`, `.liquid-specular-sheen`, and SVG `<feDisplacementMap>` provide simulated edge lighting (not ray-traced refraction).
