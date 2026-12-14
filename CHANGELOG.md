# Changelog

## v0.1.0
- Initial Tauri v2 + React 19 + Framer Motion Windows 11 taskbar replacement.
- Real desktop backdrop sampling (`StretchBlt`) with adaptive dark/light ink.
- GPU-accelerated cosine hover magnification (`1.16x`, `-3px` lift, overdamped springs).
- Win32 `Shell_TrayWnd` management, `WorkingArea` expansion, AppBar mode, and `Shell_SecondaryTrayWnd` preservation.
- Live Liquid Glass Studio, pinned apps, context menu, media controls, volume wheel, RAM pill, and startup toggle.
- Stage 5 / 5.1 optical refinement: `256×24` desktop sampling, `18px` background text suppression, 3-band curved meniscus lensing, and Fresnel rim tuning.
- Stage 5.2 verification: Z-order verified (`dockAboveBg = True`), precomputed `256×24` pill-lens UV LUT (`lensLut.ts`), and quantitative displacement/contrast QA harness.
- Stage 5.3 production-path verification: debug-only Phase A (`freeze` under `WDA_EXCLUDEFROMCAPTURE`) / Phase B (`reveal`) capture bridge, LUT identity/symmetry audit (`validate-lens-lut.mjs`), `14px` spatially varying diffusion (`0.85` light / `0.90` dark), vertical (`+4px`/`-2px`) & cap (`-14px`/`+2px`) meniscus displacement measurements, and Edge Canvas / CPU / GPU telemetry.
- Stage 6 WebGL Liquid Glass shader integration: selectively adapted `@ybouane/liquidglass` GLSL shaders (`FS_GLASS`, `FS_BLUR`) and FBO pipeline (`LiquidGlassRenderer`, `LiquidGlassSurface`) with MIT attribution (`THIRD_PARTY_LICENSES.md`), `512×48` backdrop sampling + FNV-1a `frame_hash` upload skipping, shallow-pill bezel tuning, dev `webgl | canvas` toggle, and automatic Canvas fallback.
- Stage 6.1 calibration & unlocked runtime QA: promoted `0.14` dark / `0.16` light calibrated veil from `0.10–0.28` test matrix, fixed ascending `smoothstep` bounds + boundary continuity tests, implemented distinct `none` (`0` pass) / `acrylic` / `blur` profiles + Studio selector, added `EXT_disjoint_timer_query` GPU timing vs driver submission split, verified `WEBGL_lose_context` recovery without context leaks, and completed all 10 unlocked Canvas vs WebGL scenarios.
- Stage 6.2 Acrylic default & Windows shell safety: promoted `blurMode: "acrylic"` default with safe one-time migration (`themeMigration.ts`), fixed `isLightBackdrop` mount polarity sync and dark-background monochrome glyph contrast, removed global `ABM_SETSTATE` taskbar preference corruption with `SetConsoleCtrlHandler` + panic/Drop restoration hooks, and verified 3-way 10-scenario QA (`Canvas` / `WebGL Acrylic` / `WebGL None`).
