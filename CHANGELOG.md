# Changelog

## v0.1.0
- Initial Tauri v2 + React 19 + Framer Motion Windows 11 taskbar replacement.
- Real desktop backdrop sampling (`StretchBlt`) with adaptive dark/light ink.
- GPU-accelerated cosine hover magnification (`1.16x`, `-3px` lift, overdamped springs).
- Win32 `Shell_TrayWnd` management, `WorkingArea` expansion, AppBar mode, and `Shell_SecondaryTrayWnd` preservation.
- Live Liquid Glass Studio, pinned apps, context menu, media controls, volume wheel, RAM pill, and startup toggle.
- Stage 5 / 5.1 optical refinement: `256×24` desktop sampling, `18px` background text suppression, 3-band curved meniscus lensing, and Fresnel rim tuning.
- Stage 5.2 verification: Z-order verified (`dockAboveBg = True`), precomputed `256×24` pill-lens UV LUT (`lensLut.ts`), and quantitative displacement/contrast QA harness.
