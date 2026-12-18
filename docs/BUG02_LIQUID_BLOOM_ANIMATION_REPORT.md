# LiquidTaskbar 2.0 — Bug 02: Liquid Bloom Preview Animation Report

**Date:** 2026-12-18  
**Scope:** Preview entrance, exit, cross-app switch, dock-origin anchoring, and DWM thumbnail synchronization (`Liquid Bloom`).  
**Constraint Compliance:** Preview glass material, WebGL shader (`liquidGlassShaders.ts`, `liquidGlassConfig.ts`), card styling, `300ms` hover activation dwell (`HOVER_ACTIVATION_DELAY_MS`), Phase 5D prewarming, and main dock hover physics were preserved unchanged.

---

## 1. Root-Cause Findings (Stage 0)

Audit of the previous preview animation pipeline identified four gaps:
1. **Unanchored entrance:** `WindowPreviewPanel.tsx` used a centered `scale: 0.968` + `y: ±7px` spring without anchoring `transformOrigin` to the hovered dock icon.
2. **Abrupt exit:** `dismissNow()` hid the preview WebViewWindow (`SW_HIDE`) immediately, giving zero visual contraction or fade on pointer leave.
3. **No directional cross-app switch transition:** Switching between adjacent dock icons replaced cards in place without directional cues or keeping the glass shell stable.
4. **Early DWM thumbnail snap:** `syncNativeSlots(1)` rendered native DWM thumbnails at full opacity immediately before the glass shell expanded.

---

## 2. Liquid Bloom Architecture

### 2.1 Dock-Icon Origin Anchoring
- **`src-tauri/src/dwm_preview.rs`:** Added `compute_bloom_origin_pct(anchor_center_x, preview_rc) -> i32` (clamped `[12, 88]`) and `position_preview_window_with_origin(...) -> Option<(RECT, i32)>`.
- **`src-tauri/src/lib.rs`:** Updated `position_and_show_preview_window` to return `[left, top, right, bottom, origin_pct]`.
- **`src/components/DockItem.tsx`, `src/App.tsx`, `src/styles.css`:** Added `isPreviewOrigin` (`originItemId` from `usePreviewStateMachine`) applying `.dock-icon-btn.is-preview-origin::after` radial highlight on the active dock icon without triggering layout reflow.

### 2.2 Profile-Tuned Bloom & Reduced Motion (`src/motion/MotionPresets.ts`)
Added `PreviewBloomSpec` and `resolvePreviewBloomSpec(profileName, reducedMotion)`:

| Profile | Initial Scale | Initial Y | Exit Scale | Exit Y | Exit Duration | Card Stagger | DWM Fade Delay | Spring / Tween |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `subtle` | `0.94` | `8px` | `0.955` | `6px` | `130ms` | `18ms` | `65ms` | Spring `460 / 38 / 0.72` |
| `balanced` | `0.90` | `11px` | `0.935` | `8px` | `150ms` | `26ms` | `75ms` | Spring `420 / 32 / 0.72` |
| `expressive` | `0.86` | `14px` | `0.915` | `10px` | `170ms` | `32ms` | `85ms` | Spring `390 / 28 / 0.72` |
| `reducedMotion` | `1.00` | `0px` | `1.00` | `0px` | `90ms` | `0ms` | `0ms` | Tween `0.11s` |

### 2.3 State Machine & Dual-Path Dismissal (`src/motion/usePreviewStateMachine.ts`)
- **`dismissAnimated()`:** Used on natural pointer-leave grace dismissal (`DISMISS_GRACE_DELAY_MS`). Emits `exiting: true` for `bloom.exitMs` (`90–170ms`) before calling `dismissNow()`. Cancelled cleanly if the pointer re-enters the same dock icon or preview window.
- **`dismissNow()`:** Preserved for immediate dismissal on `Escape`, outside-click, window activation, or `blocked` state transitions.
- **Cross-app switching:** Tracks `prevAnchorXRef` / `prevAppKeyRef` to compute `switchDirection` (`-1 | 0 | 1`) and `appSwitchKey`, consumed by `<AnimatePresence mode="popLayout" initial={false}>` in `WindowPreviewPanel.tsx` and `PreviewCard.tsx`.

### 2.4 DWM Thumbnail Opacity Synchronization (`src/components/preview/WindowPreviewPanel.tsx`)
- On bloom entrance (non-reduced motion), `syncNativeSlots(0.72)` runs after `bloom.dwmDelayMs`, then `syncNativeSlots(1)` after settle (`bloom.dwmDelayMs + 145ms`) and `onAnimationComplete`.
- On `session.exiting`, `syncNativeSlots(0.28)` dims the native DWM thumbnails in lockstep with the glass panel contraction/fade.
- Zero per-frame `SetWindowPos` calls and zero per-frame React state updates are used.

---

## 3. Verification Results

All checks below were run against the final edited code:

| Check / Suite | Result | Notes |
|---|---|---|
| `npm run check` (`tsc`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **Passed** | Zero TypeScript/build errors |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **Passed** | 51 lib tests passed (2 hardware/interactive ignored), 1 watchdog test passed |
| `.\build-release.ps1` | **Passed** | Portable package staged at `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` |
| `scripts/qa/smoke-release.ps1` | **Passed** | `RELEASE_SMOKE_PASSED` (clean shutdown + `TerminateProcess` recovery in `139ms`) |
| `scripts/qa/phase3-preview-qa.ps1` | **Passed** | Multi-window enumeration, pointer bridge, activation, Escape/outside-click dismiss, close card, `finalReg=50 finalUnreg=50` |
| `scripts/qa/phase4c-multimon-qa.ps1` | **Passed** | `PHASE4C_MULTIMON_QA_PASSED` (dual-monitor `dockCount=2`, resolution switches, forced termination recovery) |
| `scripts/qa/test-taskbar-restoration.ps1` | **Passed** | All 7 restoration tests passed, `orphans=0` |
| `bug02_motion_capture.ps1` (frame capture + CDP + `get_preview_diagnostics`) | **Passed** | Verified entrance (`originBtnCount=1`), cross-app switch (`6` -> `2` cards), graceful exit (`prevVisAfterExit=False`, `originAfterExit=0`), reduced-motion, and balanced DWM lifecycle (`registrationsTotal=11`, `unregistrationsTotal=11`, `activeThumbnails=0`) |
