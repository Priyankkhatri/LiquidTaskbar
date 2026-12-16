# LiquidTaskbar 2.0 — Phase 2: Material Fix Log

1. **Duplicate CSS Inset Border/Outline on WebGL Dock (`App.tsx`, `styles.css`):**
   - *Symptom:* CSS `border: 1px solid` and `box-shadow: inset 0 1px 0` on `.liquid-dock` painted a uniform metallic-looking stroke directly atop the WebGL rounded bevel.
   - *Fix:* Added `.liquid-dock.is-webgl-surface` (when `effectiveRenderer === "webgl"`) clearing CSS border color and inset box-shadows so `FS_GLASS` owns the curved meniscus edge cleanly, while keeping full CSS chrome for Canvas fallback.
2. **Flat Frosted Perimeter Due to Low `edgeSharpness` (`liquidGlassConfig.ts`, `liquidGlassShaders.ts`):**
   - *Symptom:* `edgeSharpness: 0.22` blended 78% blurry texture even at `inside = 0px`, masking biconvex refraction on checkerboards and colorful gradients.
   - *Fix:* Tuned `edgeSharpness` to `0.68` with `pow(edge, 1.35)` crystal meniscus focus + localized `hoverBell * 0.14` clarity lift.
3. **Bright-Background Rim Washout (`liquidGlassShaders.ts`, `liquidGlassConfig.ts`):**
   - *Symptom:* Pure white backdrops caused additive white `rim` + `innerGlow` + `fresnel` + `veilAlpha` to flatten the perimeter (`topRimMin = 255.0`, `std = 0.0`).
   - *Fix:* Added spatially varying `coreMask` veil weighting (`0.28 + 0.72 * coreMask`), luminance-adaptive `lightBg` specular/Fresnel attenuation, optical TIR thickness groove (`tirGroove`), and hairline `outerEdgeHair` outer silhouette definition.
4. **Fine-Text Banding & Warm-Color Cooling (`liquidGlassConfig.ts`, `liquidGlassShaders.ts`):**
   - *Symptom:* Horizontal text lines left mild stripe artifacts across center blur while cool `tintStrength = 0.12` slightly muted warm tones.
   - *Fix:* Increased `BLUR_PROFILES.acrylic.blurAmount` from `0.42` -> `0.48` (still 4 separable passes), reduced `tintStrength` `0.12 -> 0.05`, and added luminance-preserving vibrance scaling (`saturation: 0.30`).
5. **QA Script Cold-Start & Empty-App Resilience (`scripts/qa/phase2-optical-qa.ps1`):**
   - *Fix:* Pre-warmed `http://localhost:1420/src/main.tsx` before launching debug WebView2, spawned two lightweight taskbar windows (`notepad.exe`, `cmd.exe`) during scripted hover checks so `.dock-icon-btn` elements are always present cleanly, and switched CDP readiness check to verify `.liquid-dock`, active WebGL FBO, and icon buttons explicitly.
6. **Shader Unit Check Coverage (`scripts/qa/test-webgl-config.mjs`):**
   - *Fix:* Added assertions for `u_hoverMix`, `u_hoverIntensity`, `coreMask`, and `tirGroove`, and updated static `smoothstep` bound evaluation for `borderWidth = 1.25` (`12` smoothstep calls checked).
