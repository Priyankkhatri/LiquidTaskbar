# LiquidTaskbar 2.0 — Bug 01: Premium Liquid Glass Preview Redesign Report

**Date:** 2026-12-16  
**Baseline:** `main` @ `00d755b9126d6b3d16bd91961736d6eefdf3193d` (`303` commits)  
**Environment:** Windows 11 64-bit, `12` logical processors, Dual monitors: `DISPLAY1` (`1920x1080`) + `DISPLAY6` (`1440x900`)  
**Git Status:** Local uncommitted changes only (no push, no history rewrites).

---

## 1. Root Cause of the Visual Mismatch

Before Bug 01, the preview popup looked visually disconnected from the main LiquidTaskbar dock for two reasons:
1. **No Real Desktop Pixel Sampling or WebGL Optical Shader:** The main dock renders real DXGI Desktop Duplication pixels through the `FS_GLASS` WebGL shader (`LiquidGlassSurface` / `LiquidGlassRenderer`). In contrast, `.window-preview-panel` rendered only a static `89–94%` opaque CSS gradient (`rgba(20, 25, 36, 0.89)` on dark backdrops, `rgba(248, 250, 253, 0.91)` on light backdrops) with a CSS radial specular oval. In a transparent Win32/WebView2 popup HWND, CSS `backdrop-filter` alone does not refract or blur underlying desktop wallpapers/windows.
2. **Container & Edge Sharpness Differences:** Heavy nested borders and static `"Live preview"` fallback text inside thumbnail slots competed with live DWM thumbnails. Furthermore, when first testing WebGL on the taller (`222–420px`) preview surface, `FS_GLASS`'s dock `edgeSharpness` (`0.68`) left a ~31px outer band unblurred, exposing underlying window text behind the header; calibrating `edgeSharpness` to `0.26` and increasing core diffusion for `surfaceKind: "preview"` resolved this cleanly.

---

## 2. Files Changed

### Backend (Rust / Win32)
- [`src-tauri/src/win32_shell.rs`](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs): Added `set_preview_hwnd_raw`, `is_preview_hwnd`, and unit-tested `compute_preview_backdrop_capture_rect(wr, mon, exclude_from_capture)` (captures `wr` directly behind `"preview"` when `WDA_EXCLUDEFROMCAPTURE` is enabled, or a clean disjoint adjacent strip in `WDA_NONE` screenshot mode).
- [`src-tauri/src/backdrop_capture.rs`](file:///D:/LiquidTaskbar/src-tauri/src/backdrop_capture.rs): Added preview-aware `256x128` capture routing in `worker_loop` and `get_backdrop_binary_packet`, plus `deactivate_target_hwnd` so capture parks immediately when previews dismiss.
- [`src-tauri/src/lib.rs`](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs): Registered preview HWND via `set_preview_hwnd_raw`, cleared it on exit, and called `deactivate_target_hwnd` in `hide_window_previews` and `activate_preview_window`.

### Shared Types, Shader Config & Preview UI (TypeScript / React / CSS)
- [`src/types.ts`](file:///D:/LiquidTaskbar/src/types.ts): Added `PreviewThemeConfig` and optional `theme` field on `PreviewSessionPayload`.
- [`src/graphics/liquidGlassConfig.ts`](file:///D:/LiquidTaskbar/src/graphics/liquidGlassConfig.ts): Added `surfaceKind?: "dock" | "preview"` to `DockShaderBuildOptions` (`"dock"` unchanged; `"preview"` configures `cornerRadius: 20`, `zRadius: 12.2`, `edgeSharpness: 0.26`, enhanced interior acrylic blur, and adaptive low veil `0.24–0.28` + `glassOpacity`).
- [`src/components/LiquidGlassSurface.tsx`](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx): Passed `surfaceKind` into `buildDockShaderConfig`.
- [`src/App.tsx`](file:///D:/LiquidTaskbar/src/App.tsx) & [`src/motion/usePreviewStateMachine.ts`](file:///D:/LiquidTaskbar/src/motion/usePreviewStateMachine.ts): Synced user `theme` optical properties (`refractionStrength`, `glassOpacity`, `cornerRadius`, `dockMode`, `blurMode`) to the preview window.
- [`src/components/preview/PreviewWindowApp.tsx`](file:///D:/LiquidTaskbar/src/components/preview/PreviewWindowApp.tsx): Hosted a single persistent, reusable `<LiquidGlassSurface active={isVisible} surfaceKind="preview" ... />` (active `0%` CPU when hidden; pointer-reactive specular + local `onLumaFlip` adaptation while open; seamless `.is-css-fallback` if WebGL is unavailable).
- [`src/components/preview/WindowPreviewPanel.tsx`](file:///D:/LiquidTaskbar/src/components/preview/WindowPreviewPanel.tsx): Refined spring entrance (`scale: 0.968 -> 1, y: ±7 -> 0`, `stiffness: 460, damping: 34`), transparent WebGL-backed container, tightened `1px` thumbnail viewport inset, and `cardIndex` stagger.
- [`src/components/preview/PreviewCard.tsx`](file:///D:/LiquidTaskbar/src/components/preview/PreviewCard.tsx): Added subtle `18ms` capped card stagger and removed `"Live preview"` / `"Minimized"` ghost watermark text inside thumbnail wells (retaining the header `<Minimize2 />` badge).
- [`src/styles.css`](file:///D:/LiquidTaskbar/src/styles.css): Redesigned `.preview-glass-frame`, `.preview-glass-surface-layer`, `.window-preview-panel` (`.has-webgl-glass` / `.is-css-fallback`), count pill badge, hairline `.preview-card` surfaces, circular `.preview-close-btn`, and clean adaptive dark/light contrast rules.

---

## 3. Before / After Visual QA Observations

Screenshots captured on live Windows 11 desktop (`WDA_NONE` capture mode, `1920x1080`, Red/Blue/Minimized-Teal multi-window test app + floating Acrylic dock side by side):

- **Before (`artifacts/bug01/before_dark.png`, `before_bright.png`, `before_colorful.png`):**
  - Preview rendered as a flat `89–93%` opaque dark grey-blue box completely disconnected from the translucent main dock below it, showing flat box borders and `"Minimized preview"` text behind the teal slot.
- **After (`artifacts/bug01/after_dark.png`, `after_bright.png`, `after_colorful.png`):**
  - **Colorful (`after_colorful.png`):** The blue-gold-magenta backdrop smoothly transmits and refracts through both the main dock pill and the preview panel above it using the identical Liquid Glass meniscus, Fresnel rim, and curved top crown highlights.
  - **Bright (`after_bright.png`):** Crisp adaptive dark ink (`#0F172A`), soft luminous white meniscus rim (`is-light-backdrop`), clean frosted interior without grey muddiness, and readable red/blue/teal thumbnails.
  - **Dark (`after_dark.png`):** Deep translucent obsidian glass with clean perimeter depth groove, readable long titles with ellipsis, crisp `3 windows` pill badge, circular close buttons, and zero underlying text bleed.

*(Architecture note: Native DWM thumbnails are rendered on the separate native child host HWND `TOP` of the WebView2 canvas (`dwm_preview.rs`), so thumbnails remain pixel-accurate live window captures without being warped by the WebGL shader.)*

---

## 4. Regression & Verification Results

| Check / Suite | Result | Observed Evidence |
|---|---|---|
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`643ms`), `test:lut`, `test:webgl`, `test:migration` (`8/8`), `test:motion` |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `51 passed, 0 failed, 2 ignored` (incl. `preview_backdrop_capture_rect_covers_window_or_avoids_self_capture`); Watchdog: `1 passed` |
| `.\build-release.ps1` | **PASS** | `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` (`LiquidTaskbar-win64.zip`, `6583152` bytes) |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`exitCode=0`, `TerminateProcess` `134ms`, `orphans=0`) |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS** | `prevVis=True`, `insideStayedOpen=True`, `escBefore=True escAfter=False`, `outBefore=True outAfter=False`, `closedWinGone=True siblingAlive=True`, `finalActive=0 finalReg=36 finalUnreg=36` |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS** | `PHASE4C_MULTIMON_QA_PASSED` (`dockCount=2`, `tray1Vis=False`, `tray2Vis=False`, `TerminateProcess` `371ms`, `orphans=0`) |
| `scripts/qa/test-taskbar-restoration.ps1` | **PASS** | `7/7` scenarios (`TEST1..TEST7`, `TEST2` `77ms`, `TEST5` `reHidden=True`, `TEST7` `5/5`, `orphans=0`) |

---

## 5. Remaining Limitations

1. **DWM Thumbnail Compositing Separation:** Live window thumbnails are composed natively by DWM over the rounded slot regions rather than sampled into WebGL, ensuring zero thumbnail blur or latency while matching the container glass around them.
2. **Active Preview Backdrop Allocation:** When visible (`session.open === true`), the preview surface samples a `256x128` backdrop packet (`~128 KB`), which is immediately parked via `deactivate_target_hwnd` on dismissal so hidden preview CPU/capture overhead stays zero.
