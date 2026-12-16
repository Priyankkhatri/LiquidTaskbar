# LiquidTaskbar Stage 7.1 — Optical Compositor & Tooltip Audit Report

## 1. Confirmed Visual & Tooltip Defects + Root Causes

### `BUG-711` — Corrupt Multi-Block Stored DEFLATE PNG Encoder (`512×48` Raw Capture Failure)
- **Affected File:** [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs) (`encode_rgba_png_bytes`)
- **Root Cause:** Casting `raw.len() as u16` truncated stored DEFLATE block sizes above `65,535` bytes. A `512×48` raw capture (`98,352` scanline bytes) wrote block length `32,816` while appending all `98,352` bytes in one `BFINAL=1` chunk, causing PNG decoders to reject the image (`zlib: invalid checksum`).
- **Fix:** Chunked stored DEFLATE emission into `<= 65,535`-byte blocks with proper `BFINAL` bits on the final chunk.
- **Verification:** Rust test `encodes_multi_block_512x48_png_without_truncating_zlib_block_len` + valid decoded capture [after_bottom_webgl_acrylic_raw_512x48.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_webgl_acrylic_raw_512x48.png).

### `BUG-712` — Backdrop Vertical Streaking & Open-Drawer Capture Squash
- **Affected Files:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs), [liquidGlassConfig.ts](file:///D:/LiquidTaskbar/src/graphics/liquidGlassConfig.ts), [liquidGlassShaders.ts](file:///D:/LiquidTaskbar/src/graphics/liquidGlassShaders.ts)
- **Root Causes (3 distinct mechanisms observed in BEFORE captures):**
  1. **`WDA_NONE` (`excludeFromCapture: false`) 14px Strip Stretch:** `compute_non_excluded_sample_strip()` captured only `strip_h = 14px` and `StretchBlt` stretched `14px -> 48px` (`3.43×` vertically), smearing thin text edges into prominent vertical streaks ([diag_top_wda_none_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_top_wda_none_acrylic.png), [diag_bottom_wda_none_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_bottom_wda_none_acrylic.png)).
  2. **Open Drawer / Menu `GetWindowRect` Squash:** In `WDA_EXCLUDEFROMCAPTURE`, `capture_dock_backdrop_raw_sized` used the full HWND `wr` height (`490px` when Studio is open, [diag_bottom_customizer_open.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_bottom_customizer_open.png)), squashing 490px vertically into `48px` for a 60px pill.
  3. **Steep Bevel Vertical Folding (`FS_GLASS`):** `zRadius = dockHeight * 0.27` (`16.2px` on `60px`) with unbounded `refrPx.y` (`~±38px`) folded and stretched text rows across upper/lower bevel rims.
- **Fixes:** Added `DOCK_PILL_PHYS_H` + `compute_backdrop_capture_rect()` isolating only the `pill_h` sub-rect (and sampling a `1:1` adjacent `pill_h` band in `WDA_NONE`); tightened `zRadius` to `dockHeight * 0.19` (`11.4px`) and bounded `refrPx.y` (`<= min(u_size.y * 0.20, 11.0)`).
- **Before / After Evidence:**
  - OBS Top Edge: [diag_top_wda_none_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_top_wda_none_acrylic.png) → [after_top_wda_none_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_top_wda_none_acrylic.png)
  - Open Customizer Alignment: [diag_bottom_customizer_open.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_bottom_customizer_open.png) → [after_bottom_customizer_open.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_customizer_open.png)

### `BUG-713` — Background Text Bleed-Through in WebGL Acrylic
- **Affected Files:** [LiquidGlassRenderer.ts](file:///D:/LiquidTaskbar/src/graphics/LiquidGlassRenderer.ts), [liquidGlassConfig.ts](file:///D:/LiquidTaskbar/src/graphics/liquidGlassConfig.ts), [liquidGlassShaders.ts](file:///D:/LiquidTaskbar/src/graphics/liquidGlassShaders.ts)
- **Root Cause:** `spread = config.blurAmount * 2.5` (`0.75px` for `acrylic` at `0.30`) across full-DPR FBOs produced only `~2.2px` blur radius, leaving 13pt desktop text sharply readable through the pill ([diag_bottom_webgl_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_bottom_webgl_acrylic.png)), compounded by `edgeSharpness = 0.45` across `maxD * 0.42`.
- **Fix:** Scaled Gaussian `spread = config.blurAmount * 4.8 * fboDprScale`, calibrated `acrylic` to `{ blurAmount: 0.42, blurIterations: 4 }` and `blur` to `{ blurAmount: 0.72, blurIterations: 6 }` while keeping `none` at `0` passes; tuned `edgeSharpness = 0.22` and rim width `maxD * 0.28`.
- **Before / After Evidence:** [diag_bottom_webgl_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/diag_bottom_webgl_acrylic.png) → [after_bottom_webgl_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_webgl_acrylic.png).

### `BUG-714` — Native HTML `title=` Tooltip Overlap & Single-System Unification
- **Affected Files:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [DockItem.tsx](file:///D:/LiquidTaskbar/src/components/DockItem.tsx), [MediaControls.tsx](file:///D:/LiquidTaskbar/src/components/MediaControls.tsx), [SystemTrayCluster.tsx](file:///D:/LiquidTaskbar/src/components/SystemTrayCluster.tsx), [CustomizerPanel.tsx](file:///D:/LiquidTaskbar/src/components/CustomizerPanel.tsx), [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs), [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs)
- **Root Cause:** Browser `title=` tooltips in a tight `62px` bottom dock HWND spawned via Chromium Aura `~20px` below the cursor / clamped to `1080px`, overlapping the clock/date and tray controls ([stage7-bottom-acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7/stage7-bottom-acrylic.png)).
- **Fix:** Removed HTML `title=` popups across all components (preserving `aria-label` for UIA/screen readers) and added one delegated `[data-tooltip]` controller driving a click-through native `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TRANSPARENT` tooltip HWND (`LiquidTaskbarTooltipClass`) positioned `8px` above bottom docks / `8px` below top docks via `compute_tooltip_rect()`.
- **Verified Bounds:**
  - Bottom dock (`dockTop=1010`): `rect=960,973,1241,1002` ([after_tooltip_bottom_battery.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_tooltip_bottom_battery.png))
  - Top dock (`dockBottom=70`): `rect=1221,78,1382,107` ([after_tooltip_top_customize.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_tooltip_top_customize.png))
  - Pointer exit dismissal: `0` residual visible tooltip windows.

---

## 2. Five-Path Optical Comparison & Material Matrix (`AFTER` Captures)

- **Raw Native Capture (`512×48`):** [after_bottom_webgl_acrylic_raw_512x48.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_webgl_acrylic_raw_512x48.png) — sharp, undistorted desktop pixels, zero vertical smearing.
- **Canvas Fallback:** [after_bottom_canvas_lut.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_canvas_lut.png) — soft diffused gradient with LUT cap distortion.
- **WebGL `None` (`0` blur passes):** [after_bottom_webgl_none.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_webgl_none.png) — unblurred background transmission with bounded perimeter refraction (zero top/bottom rim folding).
- **WebGL `Acrylic` (Default):** [after_bottom_webgl_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_webgl_acrylic.png) — sharp background text suppressed into smooth environmental color bands while preserving curved rim refraction and specular sheen.
- **WebGL `Blur`:** [after_bottom_webgl_blur.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_bottom_webgl_blur.png) — deeper frost diffusion cleanly distinct from `Acrylic` and `None`.
- **Top Edge Production Acrylic:** [after_top_prod_acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_top_prod_acrylic.png)
- **Uniform & High-Contrast Backgrounds:**
  - Pure Black: [after_mat_black.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_mat_black.png)
  - Pure White (adaptive dark ink): [after_mat_white.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_mat_white.png)
  - Red/Cyan Gradient: [after_mat_gradient.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_mat_gradient.png)
  - Checkerboard: [after_mat_checker.png](file:///D:/LiquidTaskbar/artifacts/stage7.1/after/after_mat_checker.png)
