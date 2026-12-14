# Stage 6: WebGL Liquid Glass Shader Integration Report

## 1. Reference Implementation Studied (`@ybouane/liquidglass`)
- **Repository:** https://github.com/ybouane/liquidglass (MIT License, author `@ybouane`)
- **Files Inspected:** `src/shaders.ts` (`VS_QUAD`, `FS_BLIT`, `FS_BLUR`, `VS_GLASS`, `FS_GLASS`), `src/GlassRenderer.ts`, `src/defaults.ts`, `src/LiquidGlass.ts`, `README.md`, `package.json`.
- **License & Attribution Handling:** Created [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md) reproducing the MIT License notice from `package.json` / `README.md` and preserved MIT attribution headers inside all ported modules. No DOM/html-to-image capture code was copied.

## 2. Files Added & Adapted in LiquidTaskbar
- `THIRD_PARTY_LICENSES.md` — MIT license attribution for `@ybouane/liquidglass`.
- `src/graphics/liquidGlassShaders.ts` — GLSL ES 1.00 shaders (`VS_QUAD`, `FS_BLIT`, `FS_BLUR`, `VS_GLASS`, `FS_GLASS`) adapted from `src/shaders.ts` with `u_centerPull`, `u_edgeSharpness`, `u_veilColor`, `u_veilAlpha`, and `u_pointerX`.
- `src/graphics/liquidGlassConfig.ts` — Shallow `60px` pill dock tuning (`refraction: 0.65`, `chromAberration: 0.025`, `fresnel: 0.7`, `edgeHighlight: 0.08`, `distortion: 0.005`, `zRadius = clamp(dockHeight * 0.27, 10, 20)`, `blurAmount: 0.42–0.52`).
- `src/graphics/LiquidGlassRenderer.ts` — Single reusable WebGL 1 context, direct raw RGBA `Uint8Array` upload, FBO pool (`bg`, `blurA`, `blurB`), 5-pass separable 9-tap Gaussian blur, `frameHash` upload/blur skipping, `webglcontextlost` / `webglcontextrestored` recovery, resize handling, and resource disposal.
- `src/components/LiquidGlassSurface.tsx` — React backdrop surface hosting one persistent `LiquidGlassRenderer` instance behind the dock DOM with automatic Canvas 2D fallback on WebGL failure or context loss.
- `src/types.ts`, `src/components/CustomizerPanel.tsx`, `src/App.tsx` — Added `GlassRendererMode` (`"webgl" | "canvas"`), dev-only Studio switch (`import.meta.env.DEV`), graceful Canvas fallback, and non-duplicating overlay rules when WebGL owns lighting.
- `src-tauri/src/win32_shell.rs`, `src-tauri/src/lib.rs` — Configurable backdrop capture resolution (`256×24`, `512×48`, `768×60`, selected `512×48`), 64-bit FNV-1a `frame_hash`, `set_backdrop_resolution`, optional `width`/`height` on `get_backdrop_sample`, and debug `qa-control` / `debug_write_qa_metrics`.

## 3. Resolution Selection Experiment (`256×24` vs `512×48` vs `768×60`)
### Rust Native GDI Capture (`cargo test benchmark_backdrop_resolutions`, `n=20`)
- `256×24`: `raw = 24,576 B`, `b64 = 32,768 B`, `avg = 14,128µs`, `p95 = 27,840µs`, `max = 27,840µs`
- `512×48`: `raw = 98,304 B`, `b64 = 131,072 B`, `avg = 12,400µs`, `p95 = 22,905µs`, `max = 22,905µs`
- `768×60`: `raw = 184,320 B`, `b64 = 245,760 B`, `avg = 11,713µs`, `p95 = 18,214µs`, `max = 18,214µs`

### Live WebView2 WebGL & Process Telemetry (`scripts/qa/experiment-stage6-resolutions.ps1`, animated checkerboard)
- `256×24`: `upload avg = 80.0µs`, `blur avg = 20.0µs`, `shader avg = 30.0µs`, `total avg = 150.0µs`, `cpu = 3.20%`, `ws = 585.6 MB`, `priv = 348.6 MB`
- `512×48` (**Selected**): `upload avg = 120.0µs`, `blur avg = 30.0µs`, `shader avg = 30.0µs`, `total avg = 190.0µs`, `cpu = 3.16%`, `ws = 570.9 MB`, `priv = 330.2 MB`
- `768×60`: `upload avg = 160.0µs`, `blur avg = 10.0µs`, `shader avg = 40.0µs`, `total avg = 230.0µs`, `cpu = 5.32%`, `ws = 568.6 MB`, `priv = 337.1 MB`

**Decision:** Selected **`512×48`**. It eliminates `256×24` vertical undersampling on the `60px` dock while using roughly half the IPC/GPU memory transfer (`98 KB` vs `184 KB`) and avoiding the `+2.16%` CPU penalty seen at `768×60`.

## 4. Canvas vs WebGL Telemetry & Optical Verification
### Idle Desktop Process Comparison (`512×48` WebGL w/ `frameHash` caching vs Stage 5.3 Canvas)
- **Host CPU %:** WebGL `avg = 0.34%` (p95 `0.54%`) vs Canvas `avg = 0.72%`
- **WebView2 CPU %:** WebGL `avg = 0.35%` (p95 `0.61%`) vs Canvas `avg = 3.05%`
- **Combined CPU %:** WebGL `avg = 0.69%` (p95 `1.15%`) vs Canvas `avg = 3.77%`
- **Memory:** WebGL `WorkingSet avg = 490.42 MB`, `Private avg = 254.18 MB` vs Canvas `552.90 MB` / `319.25 MB`
- **GPU Engine % (idle):** WebGL `0.00%` (`frameHash` skips upload + blur on unchanged samples) vs Canvas `4.72%`

### Edge WebGL Shader Displacement Verification (`scripts/qa/verify-stage6-shader.ps1`)
- **Vertical Bars (`900×60`, `12px` pitch):** Center `d = +1px` (`corr = 0.912`), `cOut = 133.6 / 255`.
- **Horizontal Bars (`900×60`, `6px` pitch):** Center band (`y=14..46`) `dy = 0` (`corr = 0.728`, `12.2%` contrast retention for sharp text suppression); Top meniscus (`y=0..20`) `dy = -6px` (`36.0%` retention); Bottom meniscus (`y=40..60`) `dy = +6px` (`35.7%` retention).

## 5. Known Limitations & Screenshot QA Status
- Pre-lock live DWM WebGL screenshots (`res-256x24.png`, `res-512x48.png`, `res-768x60.png` in `artifacts/hover-tests/stage6/resolutions/`) were captured and visually inspected.
- Full 10-scenario live `CopyFromScreen` re-capture (`scripts/qa/capture-stage6.ps1`) is currently **blocked by the active Windows Lock Screen (`LogonUI.exe`)**, which causes DWM screen capture to return fallback wallpaper (`(62,102,148)`) and hides the dock via `hideOnFullscreen`. Unlocking Windows and running `capture-stage6.ps1` + `analyze-stage6.py` completes the 10-scenario DWM screenshot matrix.
- This is a real-time 2D/WebGL optical glass compositor using `512×48` desktop pixels, not physical ray-traced glass.
