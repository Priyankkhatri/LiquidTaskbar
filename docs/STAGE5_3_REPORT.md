# Stage 5.3: Production-Path Optical Verification Report

## 1. Debug-Only Two-Phase Production Capture Bridge
To validate genuine production backdrop sampling (`WDA_EXCLUDEFROMCAPTURE`) without recursive self-capture and without substituting the OBS `14px` above-dock proxy strip:
- **Phase A (`freeze`):** While `WDA_EXCLUDEFROMCAPTURE` remains active on the dock HWND, `win32_shell::start_debug_capture_bridge` + `capture_dock_backdrop_raw` (both `#[cfg(debug_assertions)]`) capture the real `256×24` desktop pixels directly behind the dock and lock `DEBUG_FREEZE_MODE` / `DEBUG_FROZEN_SAMPLE`, saving the exact raw `256×24` PNG via `win32_windows::save_rgba_png`.
- **Phase B (`reveal`):** With `DEBUG_FREEZE_MODE` active (no re-sampling), the dock temporarily switches to `WDA_NONE` so the final screenshot captures the dock rendering its frozen underlying desktop pixels, then unconditionally restores `WDA_EXCLUDEFROMCAPTURE` (`finally` cleanup path).

## 2. Lens LUT Audit (`src/utils/lensLut.ts`)
Validated via `node scripts/qa/validate-lens-lut.mjs`:
- **LUT Build / CPU Remap (`n=500`):** `lutBuildMs = 2.719 ms`, `remapAvgUs = 31.9 µs`.
- **Center Identity Region:** `1760 / 1760` center pixels map with `dx = 0, dy = 0` (center `(128, 12)` has `dx = 0, dy = 0`).
- **Top & Bottom Meniscus Mapping:** `topCenter (128, 3)` → `dx = 0, dy = +3`; `bottomCenter (128, 20)` → `dx = 0, dy = -3`. Because normalized horizontal coordinate `nx = 0` at horizontal center, vertical displacement is active along the top/bottom meniscus while horizontal displacement (`dx`) is zero at center.
- **Left & Right Pill Caps Mapping:** `leftMid (5, 12)` → `dx = +5, dy = 0`; `rightMid (250, 12)` → `dx = -5, dy = 0`; `topLeftCorner (6, 3)` → `dx = +6, dy = +3`.
- **Symmetry, Continuity & Bounds:** `maxSymmetryErrorPx = 0`, `maxAdjacentStepDeltaX = 1`, `maxAdjacentStepDeltaY = 1`, zero out-of-bounds indices.

## 3. Production-Path Displacement & Diffusion Measurements
Measured against no-dock baseline captures using `scripts/qa/capture-stage5.3.ps1` and `scripts/qa/analyze-stage5.3.py` across 4 controlled patterns (`01-vertical-lines`, `02-horizontal-lines`, `03-checkerboard`, `04-colour-blocks` in `artifacts/hover-tests/stage5.3/`):

### Horizontal Feature Shift (`01-vertical-lines`)
- **Central Surface (`x=495..565, y=34..56`):** `dx = +10px` (`corr = 0.477`), contrast retention = `22.0%` (`56.2 / 255.0`)
- **Top Meniscus (`x=420..565, y=18..24`):** `dx = 0px` (`corr = 0.891`), contrast retention = `19.0%` (`48.5 / 255.0`)
- **Bottom Meniscus (`x=420..565, y=68..74`):** `dx = 0px` (`corr = 0.894`), contrast retention = `19.6%` (`50.0 / 255.0`)
- **Left Cap (`x=20..76, y=32..58`):** `dx = -14px` (`corr = 0.554`), contrast retention = `27.6%` (`70.4 / 255.0`)
- **Right Cap (`x=850..904, y=32..58`):** `dx = +2px` (`corr = 0.656`), contrast retention = `23.6%` (`60.3 / 255.0`)

### Vertical Meniscus Shift (`02-horizontal-lines`)
- **Top Half + Meniscus (`y=16..46`):** `dy = +4px` (`corr = 0.872`), contrast retention = `76.7%`
- **Bottom Half + Meniscus (`y=46..76`):** `dy = -2px` (`corr = 0.850`), contrast retention = `46.0%`
- **Full Center Band (`y=26..66`):** `dy = -3px` (`corr = 0.081`), contrast retention = `26.8%`

## 4. Spatially Varying Diffusion Tuning (Material Quality)
- In `src/components/LiquidBackdropCanvas.tsx`, core fill opacity remains within the `<= 0.92` cap (`0.85` light `rgba(244, 247, 251, 0.85)`, `0.90` dark `rgba(10, 13, 18, 0.90)`) paired with a `14px` (`blur(14px) saturate(148%)`) diffused interior and crisper `5.0px` (`h=10`) / `2.2px` (`h=5`) meniscus bands.
- Diff maps confirm broad colour transmission (`04-colour-blocks`) and high-frequency text/feature attenuation (`19%–27.6%` contrast retention on vertical/checkerboard lines) without cloudy bright-background blowout.

## 5. Performance Telemetry (~11Hz / 90ms Polling Preserved)
- **Native `256×24` `StretchBlt` Capture (`n=30`):** `avg = 7621µs`, `p95 = 12826µs`, `max = 13365µs`.
- **Edge Chromium Canvas 2D Benchmark (`scripts/qa/measure-canvas-draw.ps1`, `n=120`, `900×60`):**
  - LUT remap: `avg = 204.2µs`, `p95 = 500µs`, `max = 800µs`
  - Flushed Canvas draw (`putImageData` + `blur(14px)` core + 4 meniscus draws + `getImageData(0,0,1,1)` flush): `avg = 8372.5µs`, `p95 = 14500µs`, `max = 177600µs`
- **Live App + WebView2 Process Tree (`scripts/qa/measure-stage5.3-perf.ps1`, 12 samples across `liquid-taskbar.exe` + 6 `msedgewebview2.exe` processes, 12 logical CPUs):**
  - Host CPU %: `avg = 0.72%`, `p95 = 1.00%`, `max = 1.00%`
  - WebView2 CPU %: `avg = 3.05%`, `p95 = 11.17%`, `max = 11.17%`
  - Combined CPU %: `avg = 3.77%`, `p95 = 11.72%`, `max = 11.72%`
  - Combined WorkingSet: `avg = 552.90 MB`, `p95 = 583.50 MB`, `max = 583.50 MB`; PrivateMemory: `avg = 319.25 MB`
  - Process GPU Engine % (`\GPU Engine(*)\Utilization Percentage`): `avg = 4.72%`, `p95 = 20.33%`, `max = 20.33%`

## 6. Measured Real-Pixel Effects vs. Simulated Effects
- **Real Sampled Desktop Pixel Effects:** `256×24` `StretchBlt` capture directly behind the dock, `avgLuma` adaptive light/dark ink hysteresis, LUT-remapped edge UV warping (`dy = +4px / -2px` at top/bottom meniscus, `dx = -14px / +2px` at left/right caps), and Canvas `14px` core / `5px–2.2px` meniscus diffusion.
- **Simulated Visual Effects:** CSS `1px` Fresnel rim border, `.liquid-gloss-arc`, cursor-tracked `.liquid-specular-sheen`, and subtle SVG `<feDisplacementMap>` layer. This is a 2D LUT-warped backdrop compositor, not ray-traced physics.
