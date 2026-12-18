# LiquidTaskbar 2.0 — TRIAD Phase 02: Three-Surface Layout Foundation Report

**Date:** 2026-12-18  
**Scope:** Foundational three-surface Triad layout (`Left Pill`, `Center Pill`, `Right Pill`), multi-capsule WebGL/Canvas rendering, monitor-relative geometry with collision clamping, and native click-through hit-testing.  
**Preserved Unchanged:** Center Dock visual appearance, app icon layout, hover physics, Bug 01B preview material, Bug 02 Liquid Bloom preview animations, watchdog recovery, and AppBar/work-area restoration.

---

## 1. Files Changed

### Frontend
- **New:** [triadTypes.ts](file:///D:/LiquidTaskbar/src/components/triad/triadTypes.ts) — Triad pill state and capsule geometry types.
- **New:** [triadGeometry.ts](file:///D:/LiquidTaskbar/src/components/triad/triadGeometry.ts) — Configurable layout tokens (`TRIAD_LAYOUT_TOKENS`), `computeTriadGeometry`, and `buildTriadWebglCapsules`.
- **New:** [useTriadState.ts](file:///D:/LiquidTaskbar/src/components/triad/useTriadState.ts) — Independent `leftMode` and `rightMode` state management.
- **New:** [TriadLeftPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadLeftPill.tsx) & [TriadRightPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadRightPill.tsx) — Minimal collapsed/expanded placeholder capsules (`React.memo` isolated from Center Dock).
- **Modified:** [LiquidGlassRenderer.ts](file:///D:/LiquidTaskbar/src/graphics/LiquidGlassRenderer.ts) — Added `TriadCapsuleDraw` and multi-capsule loop in `renderFrame` (single backdrop upload + single FBO blur pass shared across all 3 capsules).
- **Modified:** [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx) & [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx) — Passed `capsules` prop for WebGL multi-capsule drawing and Canvas fallback rounded-rect clipping.
- **Modified:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) & [styles.css](file:///D:/LiquidTaskbar/src/styles.css) — Mounted `.triad-stage`, `.triad-glass-backdrop`, `TriadLeftPill`, stationary `.liquid-dock`, and `TriadRightPill`, synced `get_monitor_logical_size` + `set_triad_hit_rects`, and exposed `window.__LIQUID_TRIAD_QA__` in dev mode.

### Native Rust / Win32
- **Modified:** [win32_windows.rs](file:///D:/LiquidTaskbar/src/win32_windows.rs) — Extended `DockHookSlot` with lock-free relative hit-rects (`hit_rects`, `hit_rect_count`, `hit_transparent`), `sync_triad_hit_rects`, `is_screen_point_in_dock_hit_rects`, gap click-through detection in `outside_mouse_ll_proc`, and `triad_rel_hit_rects_pass_through_gaps_and_hit_capsules` unit test.
- **Modified:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs) — Per-HWND subclass tracking (`SUBCLASSED_HWNDS`), `WM_NCHITTEST` (`HTTRANSPARENT` outside active rects), `WM_APP_TRIAD_HITTEST` (`WS_EX_TRANSPARENT` + `SWP_FRAMECHANGED`), `SetWindowRgn` union region across active capsule rects (propagating click-through across WebView2's cross-process `Chrome_RenderWidgetHostHWND`), and `get_monitor_logical_size`.
- **Modified:** [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs) — Registered `set_triad_hit_rects` and `get_monitor_logical_size` Tauri commands and installed `install_window_lifecycle_subclass` on secondary dock instances in `reconcile_secondary_docks`.

---

## 2. Architecture & Geometry Model

- **Single `WebviewWindow` per Monitor:** Reuses `"main"` (`DISPLAY1`) and `"dock_*"` (`DISPLAY6`) with **0** new WebView2 processes and **0** new DXGI capture workers.
- **Layout Tokens (`TRIAD_LAYOUT_TOKENS`):**
  - Inter-pill gap: `16px`
  - Screen edge margin: `12px`
  - Left pill: `34px` collapsed / `296px` expanded target
  - Right pill: `34px` collapsed / `280px` expanded target
- **Stationary Center Dock:** `computeTriadGeometry` centers the Triad window symmetrically (`windowWidth = centerWidth + max(leftReach, rightReach) * 2`, clamped to `monitorLogicalWidth`) so `position_dock_inner` keeps Center Dock at the exact same horizontal monitor coordinate in all states.
- **Collision Clamping:** Left and Right expand outward into `leftAvailableWidth` / `rightAvailableWidth` and clamp cleanly without ever overlapping Center Dock or exceeding monitor bounds.

---

## 3. Native Hit-Testing & Click-Through Verification

Because WebView2 hosts input inside a cross-process `Chrome_RenderWidgetHostHWND` child window, setting `WS_EX_TRANSPARENT` on the parent `HWND` alone still left `WindowFromPoint` returning `Chrome_RenderWidgetHostHWND`. Combining lock-free `DockHookSlot` bounds with `SetWindowRgn` (`CreateRectRgn` + `CombineRgn(RGN_OR)`) in `set_triad_hit_rects` enforced kernel-level click-through across the `16px` inter-pill gaps without clipping rounded corners or glass edges.

**Live Pointer & Geometry QA (`triad_phase02_qa.ps1`):**
- **Stationary Center Dock (`DISPLAY1`):** `collapsed=487`, `leftExp=487`, `rightExp=487`, `bothExp=487` (`0px` shift).
- **Gap Click-Through (`gapX=479, gapY=1040`):** `WindowFromPoint` returned the underlying WinForms test window (`wfp=656240`, `clickFormHwnd=656240`), `gapClicks=1`, and clicking Left Pill collapsed it (`leftAfterRealClick=collapsed`).
- **Multi-Monitor (`DISPLAY6`, `1440×900`):** `monW=1440`, `leftW=219`, `centerW=945`, `rightW=220`, `clampedL=True`, `clampedR=True` (no overlap).
- **WebGL Contexts:** `activeContexts=1`, `lastGpuElapsedUs=92–114 µs`, `fboW=1569`, `fboH=60`.

---

## 4. Visual Verification (Captured Screenshots)

Verified in scratch captures under `C:\Users\priya\.gemini\antigravity\brain\2baf2590-9153-4d79-a333-82fa98522a89\scratch\triad_qa\`:
- `triad_collapsed.png` — Subtle `34px` side capsules on either side of the unchanged Center Dock.
- `triad_left_expanded.png`, `triad_right_expanded.png`, `triad_both_expanded.png` — Three independent Liquid Glass capsules with clean `16px` transparent gaps.
- `triad_dark.png`, `triad_bright.png`, `triad_colorful.png` — Adaptive light/dark veil and real desktop color transmission across all three capsules.
- `triad_secondary.png` — Independent clamped Triad layout on `DISPLAY6` (`1440×900`).

---

## 5. Regression Suites Run After Final Edit

| Check / Suite | Result | Notes |
|---|---|---|
| `npm run check` (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **Passed** | Clean TypeScript & production bundle |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **Passed** | `52` lib tests passed (`2` hardware/interactive ignored), `1` watchdog test passed |
| `scripts/qa/phase3-preview-qa.ps1` | **Passed** | Multi-window enumeration, pointer bridge, activation, Escape/outside-click, close card, `finalReg=35 finalUnreg=35` |
| `scripts/qa/phase4c-multimon-qa.ps1` | **Passed** | `PHASE4C_MULTIMON_QA_PASSED` (`dockCount=2`, resolution changes, forced-term recovery, `orphans=0`) |

---

## 6. Known Limitations (Deferred to Phases 03–08)
- Left and Right pills currently contain minimal placeholder triggers only (SMTC media, weather, and system status migration belong to Phases 03–06).
- Liquid Drop horizontal expansion animation is deferred to Phase 04 (`SetWindowRgn` updates on mode/geometry transitions without per-frame allocations).
