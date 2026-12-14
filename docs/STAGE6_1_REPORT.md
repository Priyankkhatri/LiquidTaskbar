# Stage 6.1: WebGL Material Calibration & Unlocked Production QA Report

## 1. Veil Calibration Experiment (Task 1)
Inspected `src/graphics/liquidGlassConfig.ts`, where the Stage 6 formula (`baseVeil = isLightBackdrop ? 0.34 : 0.28`) produced `~35%` light and `~29%` dark veil on `Clear Glass`.
- **Tested Veil Levels:** `0.10`, `0.16`, `0.22`, `0.28` across `pure-black`, `pure-white`, `dark-text`, `bright-text`, and `colourful-wallpaper` (`artifacts/hover-tests/stage6.1/veil/*-veil-stack.png`, verified `dockZ < bgZ`, `dockAboveBg = True`).
- **Visual Findings:**
  - `0.10`: maximum colour vibrancy, slightly subtle separation over noisy backgrounds.
  - `0.16`: crisp optical transparency and vibrant colour transmission with clean icon legibility and zero milky blowout.
  - `0.22` / `0.28`: progressively muted/greyer transmission over high-saturation wallpaper transitions.
- **Promoted Formula (`src/graphics/liquidGlassConfig.ts`):** `baseVeil = isLightBackdrop ? 0.16 : 0.14`, `Math.min(0.55, baseVeil + theme.glassOpacity * 0.45)` (~`0.169` light / `~0.149` dark on `Clear Glass`).

## 2. GLSL Shader Mathematics Fixes (Task 2)
Inspected all `smoothstep(edge0, edge1, x)` calls in `src/graphics/liquidGlassShaders.ts` and replaced both reversed-edge calls (`edge0 > edge1`) with valid ascending bounds:
- `edge = smoothstep(maxD * 0.42, 0.0, inside)` → `edge = 1.0 - smoothstep(0.0, max(maxD * 0.42, 0.001), inside)`
- `innerGlow = smoothstep(5.0, 0.0, -sdf) * u_edgeHL * 0.14` → `innerGlow = (1.0 - smoothstep(0.0, 5.0, inside)) * u_edgeHL * 0.14`
- Expanded `scripts/qa/test-webgl-config.mjs` to validate all 6 `smoothstep` calls (`edge0 < edge1`) and assert `C0` monotonic edge/bevel continuity across `inside in [0, 30]`.

## 3. Blur Mode Semantics Verification (Task 3)
Fixed `blurMode === "none"` in `src/graphics/liquidGlassConfig.ts` (previously hardcoded `0.42`), implementing three distinct profiles (`BLUR_PROFILES`):
- **`none`:** `blurAmount = 0.0`, `blurIterations = 0` (zero blur passes; sharp optical bending along bevel).
- **`acrylic`:** `blurAmount = 0.30`, `blurIterations = 3` (restrained soft diffusion).
- **`blur`:** `blurAmount = 0.62`, `blurIterations = 6` (stronger frosted background suppression).
Captured comparison stacks in `artifacts/hover-tests/stage6.1/blur/*-blur-stack.png` across `dark-text`, `bright-text`, and `wallpaper`.

## 4. Unlocked Live Tauri Runtime Matrix (Task 4)
Executed in an unlocked desktop session (`LogonUI` absent) via `scripts/qa/capture-stage6.1-matrix.ps1` + `scripts/qa/analyze-stage6.1.py` with explicit Win32 Z-order logging (`dockZ = 16..19 < bgZ = 44`, `dockAboveBg = True`, `dockTopMost = True`):
- Captured **10 scenarios** (`01-pure-black`, `02-pure-white`, `03-red-cyan-gradient`, `04-checkerboard`, `05-colour-blocks`, `06-dark-text-app`, `07-bright-text-app`, `08-colourful-wallpaper`, `09-video-media-bg`, `10-normal-desktop`) for **Canvas** and **WebGL** in **idle** and **hover** states (`artifacts/hover-tests/stage6.1/matrix/`).
- **Center RGB / Luma Transmission (`analyze-stage6.1.py`):**
  - `01-pure-black`: Canvas `(0.5, 0.7, 1.2) luma=0.7` | WebGL `(5.4, 6.5, 7.7) luma=6.3`
  - `02-pure-white`: Canvas `(249.7, 249.9, 250.3) luma=249.9` | WebGL `(250.0, 250.2, 250.6) luma=250.2`
  - `05-colour-blocks`: Canvas `(5.6, 200.4, 155.6) luma=155.7` | WebGL `(27.0, 171.7, 141.4) luma=138.7`
  - `08-colourful-wallpaper`: Canvas `(247.1, 85.3, 167.1) luma=125.6` | WebGL `(195.8, 79.8, 140.8) luma=108.8`
  - `10-normal-desktop`: Canvas `(28.6, 28.8, 28.9) luma=28.8` | WebGL `(32.8, 33.0, 34.0) luma=33.0`

## 5. Command-Submission vs. Hardware GPU Timer Measurements (Task 5)
Updated `src/graphics/LiquidGlassRenderer.ts` to separate synchronous JS/WebGL driver command submission (`submitUploadUs`, `submitBlurUs`, `submitShaderUs`, `submitTotalUs`) from non-blocking `EXT_disjoint_timer_query` hardware GPU execution (`gpuElapsedUs`, zero `gl.finish()` / `gl.readPixels()` sync calls).
Measured on live WebView2 (`512×48` animated backdrop, `scripts/qa/measure-stage6.1-gpu.ps1`, `gpuTimerSupported = True`):
- **`none` (`n=9`):** `nativeCapture = 9,465.9µs`, `submitUpload = 133.3µs`, `submitBlur = 11.1µs`, `submitShader = 55.6µs`, `submitTotal = 233.3µs` | **`gpuElapsed avg = 76.4µs` (`p95 = 93.0µs`)**
- **`acrylic` (`n=9`):** `nativeCapture = 9,550.9µs`, `submitUpload = 100.0µs`, `submitBlur = 11.1µs`, `submitShader = 55.6µs`, `submitTotal = 200.0µs` | **`gpuElapsed avg = 229.7µs` (`p95 = 239.0µs`)**
- **`blur` (`n=10`):** `nativeCapture = 11,236.8µs`, `submitUpload = 20.0µs`, `submitBlur = 30.0µs`, `submitShader = 50.0µs`, `submitTotal = 130.0µs` | **`gpuElapsed avg = 359.8µs` (`p95 = 377.0µs`)**

## 6. Reliability & Resource Lifecycle Audit (Task 6)
Verified via `scripts/qa/test-stage6.1-reliability.ps1` on live `liquid-taskbar.exe`:
- **Context Loss & Restoration (`WEBGL_lose_context`):** Loss triggers immediate Canvas fallback (`contextLost = True`) while keeping `<LiquidGlassSurface>` mounted; restoration resumes WebGL on the exact same context (`creations` unchanged, `restorations = 2`).
- **Init Failure & Recovery:** Simulated init fail disposes cleanly (`activeContexts = 0`, `creations == disposals`) and switches to `mode = "canvas"`; clearing recovers cleanly (`activeContexts = 1`).
- **Hide / Show & Resize / Theme Switch:** Zero extra WebGL context creations across dock hide/show (`vis = False -> True`) and height/FBO resize (`759×58 -> 784×66`, `pendingQueries <= 1`).
