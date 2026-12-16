# LiquidTaskbar 2.0 — Phase 2: Liquid Frost Material Architecture

**Baseline:** Stage 7.4 real-time capture (`DXGI Desktop Duplication` + latest-frame-wins single-slot storage + binary `get_backdrop_binary` IPC + `requestAnimationFrame` single-flight pump + `texSubImage2D` reuse) + Phase 1 `AnimationController` hover uniform integration (`u_hoverMix`, `u_hoverIntensity`, `u_pointerX`).

---

## 1. WebGL Render Pass Architecture (`LiquidGlassRenderer.ts` + `liquidGlassShaders.ts`)

1. **Texture Upload & Screen FBO Blit (`VS_QUAD` / `FS_BLIT`):**
   - Only runs when `sampleChanged` (`frameHash`, dimension change, or resize). Uploads `512x48` native RGBA bytes via `gl.texSubImage2D` (reallocating `bgTex` only on first init or resolution change) and blits once to `fboSet.bg`.
2. **Separable Gaussian Blur Passes (`FS_BLUR`, 9-tap separable kernel):**
   - Only runs when `blurChanged` (`sampleChanged` or `blurAmount`/`blurIterations` change). Hover pointer movement skips both upload and blur passes completely, running only the final composite pass (`drawLatest()`).
   - **Blur Profiles (`BLUR_PROFILES` in `liquidGlassConfig.ts`):**
     - `none`: `blurAmount = 0.0`, `blurIterations = 0` (0 blur passes).
     - `acrylic`: `blurAmount = 0.48`, `blurIterations = 4` (8 separable 1D passes ping-ponging `blurA <-> blurB`).
     - `blur`: `blurAmount = 0.78`, `blurIterations = 6` (12 separable 1D passes).
3. **Final Liquid Frost Composite Pass (`VS_GLASS` / `FS_GLASS`):**
   - **Rounded-Rect SDF & Bevel Height Field:** Computes `rrSDF(v_localPx, half_, r)`, smooth anti-aliased `mask`, `edge = 1.0 - smoothstep(0.0, max(maxD * 0.28, 0.001), inside)`, `coreMask = smoothstep(0.0, max(maxD * 0.42, 0.001), inside)`, and finite-difference surface normals `N` from `bevelHeight(d, zR)`.
   - **Biconvex Refraction & Curvature-Weighted Chromatic Dispersion:** Combines entry/exit/through refraction (`u_refract`, `u_centerPull`, bounded `hoverBell` meniscus wave `refrPx.y` clamped to `<= min(u_size.y * 0.20, 11.0)` px) with perimeter chromatic dispersion (`caS = u_chroma * 22.0 * pow(clamp(1.0 - abs(N.z), 0.0, 1.0), 1.4)`).
   - **Spatially Varying Frosted Core vs. Refractive Meniscus (`edgeMix`):** `rimClarity = pow(edge, 1.35) * u_edgeSharpness + hoverBell * 0.14` (`DOCK_GLASS_DEFAULTS.edgeSharpness = 0.68`) reveals crisp refracted desktop structure around the curved perimeter while preserving diffused blur (`blur`) in the icon interior.
   - **Color Transmission, Spatially Varying Veil & TIR Depth Ring:** Uses luminance-preserving vibrance (`u_sat = 0.30`), restrained neutral tint (`u_tint = 0.05`), center-concentrated veil (`veilWeight = u_veilAlpha * (0.28 + 0.72 * coreMask)`), and a Total-Internal-Reflection thickness groove (`tirGroove = exp(-((inside - 3.2) / 2.2)^2) * edge`) so even pure white backgrounds render an unmistakable 3D glass bevel.
   - **Dynamic Multi-Light Blinn-Phong Specular & Hover Sheen:** `L1` tracks `u_pointerX` smoothly while `hoverBell` modulates specular gain, localized top-meniscus sheen, and anisotropic top/corner bevel highlights (`capArc`), attenuated appropriately on light backdrops (`lightBg`) to avoid flat milky borders.

---

## 2. CSS / DOM Layer Integration (`App.tsx`, `styles.css`, `LiquidBackdropCanvas.tsx`)

- When `effectiveRenderer === "webgl"`, `.liquid-dock` receives class `is-webgl-surface` and `borderColor: "transparent"` so CSS `border` and `box-shadow: inset ...` no longer double-stroke over the WebGL curved meniscus bevel. Bright-backdrop silhouette definition is handled natively by `FS_GLASS`'s subtle outer hairline transition (`outerEdgeHair`).
- When fallback `effectiveRenderer === "canvas"` activates, `.liquid-dock` retains CSS border/shadow styling and `LiquidBackdropCanvas.tsx` + `.liquid-refract-layer` / `.liquid-gloss-arc` / `.liquid-specular-sheen` remain intact.
