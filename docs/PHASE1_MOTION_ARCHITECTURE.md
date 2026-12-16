# LiquidTaskbar 2.0 — Phase 1: Liquid Frost Motion Architecture

**Baseline:** Stage 7.4 real-time backdrop pipeline preserved (`DXGI Desktop Duplication` + latest-frame-wins binary IPC + `requestAnimationFrame` single-flight pump + WebGL `texSubImage2D` reuse).  
**Scope:** Shared dock motion coordination, elastic neighbor physics, cursor-driven Liquid Frost shader highlights, adaptive motion profiles, and Windows reduced-motion accessibility.

---

## 1. Architectural Goals & Invariants

1. **Zero Per-Frame React Re-renders:** Pointer motion, spring integration, icon transforms, and shader hover uniforms run outside React state (`setState` is never called during cursor sweeps).
2. **Single Shared Coordinator (`AnimationController`):** One conditional `requestAnimationFrame` loop drives all registered icons and shader hover springs, parking `rAF` (`rafId = 0`) when all springs settle so idle CPU overhead stays ~0%.
3. **Strict GPU Transform Isolation:** Icon scaling (`scale`), vertical lift (`translateY`), and elastic neighboring horizontal shift (`translateX`) are applied via `translate3d(...) scale(...)` directly on `.dock-icon-btn`, while outer `.dock-item-wrapper` geometry remains fixed (`0px` sibling layout reflow).
4. **Preserve Stage 7.4 Graphics Pipeline:** WebGL shaders, framebuffers (`FBO`), and backdrop textures are never recompiled or reallocated during pointer hover. Hover highlights update only lightweight uniforms (`u_hoverMix`, `u_hoverIntensity`, existing `u_pointerX`).

---

## 2. Motion Modules (`src/motion/`)

| File | Responsibility |
|---|---|
| `src/motion/SpringSystem.ts` | Display-refresh-independent semi-implicit Euler damped spring (`createSpring`, `stepSpring`). Clamps `dtSec` to `[0.0005, 1/30]` and automatically sub-steps (`subSteps = 2` for `dt > 1/90`) for consistent behavior across 60 Hz, 120 Hz, and 144 Hz panels. |
| `src/motion/MotionProfile.ts` | Defines `"subtle"`, `"balanced"`, and `"expressive"` profiles (`MOTION_PROFILES`) plus `resolveEffectiveMotionProfile(...)`, height-proportional scaling (`clamp(dockHeight / 60, 0.85, 1.22)`), custom magnification override clamping (`[1.0, 1.24]`), and reduced-motion override. |
| `src/motion/MotionPresets.ts` | Spring stiffness, damping, mass, and settle tolerances (`epsilon`, `vEpsilon`) per profile and for `REDUCED_PRESETS`, plus Framer Motion `indicatorTransition` and `panelPreviewTransition`. |
| `src/motion/InteractionState.ts` | Pure mathematical field functions: quartic pointer-proximity bell `w = (1 - (d / radius)^2)^2`, top/bottom dock lift direction normalization, outward elastic neighbor curve `sin(pi * u) * (1 - u)` normalized by `0.562`, and `evaluateLaunchEnvelope(...)` for bounded press-compression and launch bounce. |
| `src/motion/AnimationController.ts` | Single shared `rAF` controller tracking `.dock-icon-btn` slots (`scale`, `liftY`, `offsetX`, `launchScale`, `launchY`, bounded 1.4s `needsAttention`), caching wrapper rest centers (`refreshRestCenters()`), updating `hoverMixSpring` / `hoverNormXSpring`, and exposing DEV diagnostics (`getDiagnostics()`). |
| `src/motion/useDockMotion.ts` | React hooks (`useReducedMotion`, `useMotionProfile`, `useDockMotion`) combining browser `(prefers-reduced-motion: reduce)` with external OS/QA reduced-motion state and binding controller lifecycle, resize invalidation, and shader redraw notifications. |

---

## 3. Adaptive Profiles & Reduced-Motion Precedence

| Mode / Profile | Max Scale | Lift (`dockHeight = 60px`) | Elastic Neighbor Shift | Influence Radius | Hover Glow | Perimeter Edge Deform | Press Scale | Bounce Height |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **Subtle** | `1.08x` | `2px` | `2.5px` | `96px` | `0.28` | `0.22` | `0.94x` | `5px` |
| **Balanced** | `1.14x` | `4px` | `5.5px` | `116px` | `0.56` | `0.52` | `0.91x` | `9px` |
| **Expressive** (Default) | `1.20x` | `6px` | `8.5px` | `136px` | `0.85` | `0.85` | `0.88x` | `13px` |
| **Reduced Motion Override** | `1.04x` | `1px` | `0px` | `92px` | `0.16` | `0.00` | `0.96x` | `0px` |

### Reduced-Motion Signal Flow

1. **Native OS Signal:** `win32_windows::is_os_reduced_motion()` queries `SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, ...)` inside `get_dock_environment()` and emits `osReducedMotion` in `DockEnvironment`.
2. **WebView CSS Media Signal:** `window.matchMedia("(prefers-reduced-motion: reduce)")` in `useReducedMotion()`.
3. **DEV QA Override:** `qa-control` message `forceReducedMotion`.
4. **Effective Value:** `reduced = matchMedia || osReducedMotion || qaForceReducedMotion === true`. When active, neighbor push, edge wave deformation, and launch bounce disable cleanly, and magnification clamps to `1.04x`.

---

## 4. Liquid Frost Shader Hover Coupling

1. Pointer X (`clientX`, normalized `normX` in `[-1, 1]`) feeds `AnimationController.setPointer(...)`.
2. `hoverMixSpring` and `hoverNormXSpring` smoothly attack (`liquidHoverAttack`) and decay (`liquidHoverRelease`), invoking `pointerRedrawRef` (`LiquidGlassSurface.drawLatest()`) without capturing extra desktop frames.
3. `LiquidGlassRenderer` passes `u_hoverMix` and `u_hoverIntensity` to `FS_GLASS` alongside `u_pointerX`, driving:
   - Localized Gaussian specular sheen along the hovered horizontal band.
   - Smooth bounded perimeter meniscus response (`exp(...)` falloff + strictly increasing `smoothstep(edge0, edge1, x)` bounds verified by `test-webgl-config.mjs`).
