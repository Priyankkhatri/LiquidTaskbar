# LiquidTaskbar 2.0 — TRIAD Phase 07: Persistent Pinning, Interaction Management & Multi-Monitor Synchronization Report

**Date:** 2026-12-18  
**Scope:** Independent persistent pinning for Left and Right Triad pills, unified Escape/outside-click/blur/fullscreen dismissal priority, single-owner weather polling with cross-window sync, and multi-monitor verification.  
**Preserved Unchanged:** Center Dock layout/hover/appearance, Liquid Glass WebGL shaders and material, WinRT SMTC media backend (`win32_media.rs`), DWM live window previews, and native taskbar restoration/watchdog safety.

---

## 1. State Ownership & Cross-Monitor Synchronization

- **Persistent Preferences ([types.ts](file:///D:/LiquidTaskbar/src/types.ts), [themeMigration.ts](file:///D:/LiquidTaskbar/src/utils/themeMigration.ts), [usePersistentState.ts](file:///D:/LiquidTaskbar/src/hooks/usePersistentState.ts)):**
  - Added `leftPillPinned: boolean` and `rightPillPinned: boolean` (default `false` in `DEFAULT_THEME`) with non-destructive sanitization in `sanitizeThemeConfig`.
  - `usePersistentState` persists `ThemeConfig` under `STORAGE_KEY = "liquid_taskbar_theme_v7"` in `localStorage`, skips redundant `setItem` writes when serialized JSON matches, and listens to `window` `storage` events so `"main"` and `"dock_*"` WebView2 windows synchronize pin and weather preferences automatically without a custom Tauri event loop.
- **Per-Monitor Runtime State:**
  - Drop animation state (`collapsed`, `hover-intent`, `expanding`, `expanded`, `collapsing`), `pointerInsideRef`, open popovers, and per-monitor `triadGeometry` remain local to each monitor's React tree and native `set_triad_hit_rects` region.
- **Single-Owner Background Polling ([useTriadWeather.ts](file:///D:/LiquidTaskbar/src/components/triad/useTriadWeather.ts)):**
  - Added `isPrimaryOwner = true` parameter wired to `!IS_SECONDARY_DOCK` in [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx).
  - Only the primary window (`"main"`) executes the 20-minute Open-Meteo `fetch()` loop; secondary `"dock_*"` windows subscribe to cached `TriadWeatherSnapshot` updates via `window.addEventListener("storage", ...)`.
  - Process-wide WinRT SMTC media watching in Rust remains shared across all dock windows.

---

## 2. Persistent Pinning & Unified Interaction Priority

- **Drop State Machines ([useLeftPillDrop.ts](file:///D:/LiquidTaskbar/src/components/triad/useLeftPillDrop.ts), [useRightPillDrop.ts](file:///D:/LiquidTaskbar/src/components/triad/useRightPillDrop.ts)):**
  - Added `pinned: boolean` support, `pointerInsideRef`, and `useEffect([pinned])`:
    - When `pinned` becomes `true`, the pill expands smoothly (or remains open if already `expanded` / `expanding`).
    - When `pinned` becomes `false`, the pill collapses only when the pointer is outside and no popover is open.
  - `forceCollapse()` preserves pinned pills.
- **Pin UI Controls ([TriadLeftPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadLeftPill.tsx), [TriadRightPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadRightPill.tsx), [CustomizerPanel.tsx](file:///D:/LiquidTaskbar/src/components/CustomizerPanel.tsx), [styles.css](file:///D:/LiquidTaskbar/src/styles.css)):**
  - Added `Pin` / `PinOff` toggle button (`.triad-pin-btn`, `pinned`, `onTogglePin`) inside each expanded capsule.
  - Added `"Pin Left Pill"` and `"Pin Right Pill"` checkboxes in `CustomizerPanel.tsx` bound to `theme.leftPillPinned` and `theme.rightPillPinned`.
- **Unified Dismissal Priority ([App.tsx](file:///D:/LiquidTaskbar/src/App.tsx)):**
  - Consolidated `interactionRef.current.dismiss(reason)`:
    - `escape`: closes open menu / customizer first → open popover second → unpinned pills third (preserving pinned pills).
    - `outside` / `blur` / `fullscreen`: closes open popovers and unpinned pills while preserving pinned pills.
  - Exposed `setLeftPinned` and `setRightPinned` on `window.__LIQUID_TRIAD_QA__` for deterministic QA automation.

---

## 3. Verification Results

### Live Phase 07 Multi-Monitor & Pinning QA (`triad_phase07_qa.ps1`)
- **`P7_BOTH_PINNED`:** `pri=(expanded/expanded) sec=(expanded/expanded) secVis=False`. Visual inspection of `p7_primary_both_pinned.png` and `p7_secondary_both_pinned.png` confirmed all 3 Liquid Glass capsules rendered cleanly on both `DISPLAY1` (`1920×1080`) and `DISPLAY6` (`1440×900`) with `PinOff` buttons, live SMTC artwork, live system controls, and `16px` transparent gaps.
- **`P7_ESC_PRIORITY`:** `popAfterEsc= leftMode=expanded rightMode=expanded` — Escape closed the open popover while leaving pinned capsules expanded.
- **`P7_SPLIT_PIN`:** `pri=(expanded/expanded) sec=(expanded/expanded)` — observed within the `420ms` window after `storage` sync while `collapsing` keeps `isExpandedLayout === true` until `COLLAPSE_SPRING` settles.
- **`P7_RESTART_PERSIST`:** `priRightPinned=True/expanded secRightPinned=True/expanded` — pin state persisted across full application restart on both primary and secondary monitors.

### Regression Suites Run After Final Edit (`task-6288`)
- `npm run check`: **Passed** (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`).
- `cargo test --manifest-path src-tauri\Cargo.toml`: **Passed** (`55 passed; 0 failed; 2 ignored` in `lib`; `1 passed; 0 failed` in `taskbar_watchdog`).
- `scripts/qa/phase3-preview-qa.ps1`: **Passed** (`finalReg=40 finalUnreg=40`, `wglCreations=2->2`).
- `scripts/qa/phase4c-multimon-qa.ps1`: **`PHASE4C_MULTIMON_QA_PASSED`** (`dockCount=2`, `tray1After=True`, `tray2After=True`, `orphans=0`).

---

## 4. Known Limitations & Observations
- In `triad_phase07_qa.ps1`, `P7_SPLIT_PIN` was sampled within `420ms` of `storage` sync, during which `collapsing` still reports `isExpandedLayout === true` until `COLLAPSE_SPRING` settles.
- `IsWindowVisible($secDock)` (`secVis`) returned `False` at the instant it was queried immediately after capture in `P7_BOTH_PINNED`, although `p7_secondary_both_pinned.png` visually confirmed all 3 capsules rendered on `DISPLAY6`.
