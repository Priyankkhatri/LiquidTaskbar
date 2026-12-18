# LiquidTaskbar 2.0 — TRIAD Phase 04: Right Pill Liquid Drop Animation Report

**Date:** 2026-12-18  
**Scope:** Right Pill Liquid Drop expansion & collapse state machine, spring-driven WebGL + DOM capsule synchronization, sequential control reveal, hover hysteresis, and reduced-motion support.  
**Preserved Unchanged:** Left Pill placeholder, Center Dock layout/hover/appearance, Bug 01B preview material, Bug 02 Liquid Bloom preview animations, Phase 03 native system status integration, watchdog recovery, and AppBar/work-area restoration.

---

## 1. Files Changed

- **New:** [useRightPillDrop.ts](file:///D:/LiquidTaskbar/src/components/triad/useRightPillDrop.ts) — 5-state Liquid Drop state machine (`collapsed`, `hover-intent`, `expanding`, `expanded`, `collapsing`) + `pinnedRef` reservation for Phase 07, self-parking `requestAnimationFrame` loop using `createSpring`/`stepSpring` (`SpringSystem.ts`), direct DOM `clipPath`/`scaleY` updates, and live `getDynamicRightCapsule` WebGL capsule calculation.
- **Modified:** [triadTypes.ts](file:///D:/LiquidTaskbar/src/components/triad/triadTypes.ts) — Added `RightPillDropState`.
- **Modified:** [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx) & [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx) — Added `getDynamicCapsules` callback so `drawLatest()` reads live spring capsule geometry without triggering React rerenders or FBO/texture reallocations.
- **Modified:** [TriadRightPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadRightPill.tsx) — Wired `onPointerEnter`/`onPointerLeave`, `pillElRef`, `onSyncBounds`, and sequential CSS stagger (`--stagger-idx: 0..4`).
- **Modified:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) & [styles.css](file:///D:/LiquidTaskbar/src/styles.css) — Integrated `useRightPillDrop`, `getDynamicTriadCapsules`, `Escape`/`dock-outside-click`/`blur`/`isFullscreen` collapse triggers, stagger CSS transitions, and `window.__LIQUID_TRIAD_QA__` drop-state diagnostics.

---

## 2. State Machine & Animation Design

### 2.1 Interaction States
`collapsed` → `hover-intent` (`65ms` dwell) → `expanding` → `expanded` → `collapsing` → `collapsed`
- **Interruptibility:** Re-entering during `collapsing` immediately cancels collapse and reverses smoothly from the current spring position back to `expanding`.
- **Hover Hysteresis:** `150ms` leave grace timer (`LEAVE_GRACE_MS`) prevents accidental collapse while moving across controls or capsule edges. Leaving while any popover (`volume`, `battery`, `clock`) is open keeps the pill expanded until dismissed.

### 2.2 Liquid Drop Physics & Synchronization
- **Springs (`SpringSystem.ts`):**
  - Expansion: `stiffness: 340, damping: 37, mass: 1` (critically damped, zero bounce).
  - Collapse: `stiffness: 460, damping: 43, mass: 1`.
- **Droplet Formation & Horizontal Stretch:**
  - Origin is anchored at the left/center-facing edge (`right.x`).
  - For `p < 0.28`, a subtle `3.5%` vertical droplet swell + inner-edge WebGL specular glow (`pointerX = -0.85`) forms before stretching rightward (`w(p) = 34 + (expandedW - 34) * p`).
  - DOM `.triad-right-pill` is clipped via GPU-composited `clipPath: inset(0 <clipRight>px 0 0 round <r>px)` in lockstep with `getDynamicRightCapsule`, avoiding CSS `width`/`height` layout reflows and per-frame React state updates.
- **Sequential Control Reveal:** Controls (`Network`, `Volume`, `Battery`, `Clock`, `Notifications`) reveal in sequence (`24ms` stagger per item) once `p >= 0.28`.
- **Reduced Motion:** Skips horizontal stretching and uses a `100ms` opacity fade (`is-reduced-motion`).

---

## 3. Native Hit-Testing Synchronization Strategy

- **Chosen Strategy:** `triadGeometry` allocates the expanded Right Pill hit-rect (`set_triad_hit_rects` / `SetWindowRgn`) **once** when entering `expanding` and restores the `34px` collapsed rect **once** when settling to `collapsed`.
- **Trade-Offs:** Eliminates 60–120Hz `SetWindowRgn` / Tauri IPC calls and prevents hover dead-zones during expansion, while keeping the `16px` Left↔Center and Center↔Right gaps and all collapsed states 100% click-through.

---

## 4. Visual & Functional QA (`triad_phase04_qa.ps1`)

- **Stationary Center Dock:** `collapsed=533`, `expanded=533` (`0px` horizontal drift).
- **Liquid Drop Expansion:** `state=expanded`, `p=1`, `content=True` after hovering collapsed Right Pill (`drop_0_collapsed.png` → `drop_expand_1..6.png`, sequential stagger visible in `drop_expand_3.png`).
- **Mid-Collapse Re-Entry & Rapid Sweep:** Re-entering at `midState=collapsing, midP=0.26` reversed immediately to `reenterState=expanding`; moving away settled cleanly (`finalP=0.01 -> collapsed`).
- **16px Gap Click-Through:** `WindowFromPoint` at the Center↔Right gap returned the underlying WinForms window (`wfp=13830100`, `clickHwnd=13830100`, `gapClicks=1`).
- **Reduced Motion:** `forceReducedMotion: true` settled to `state=expanded, p=1` with opacity fade only.
- **Secondary Monitor (`DISPLAY6`):** `state=expanded, p=1, rightW=266`.
- **WebGL & GPU:** `activeContexts=1`, `contextLost=false`, `lastGpuElapsedUs=66 µs`.

---

## 5. Regression Suites Run After Final Edit

- `npm run check`: **Passed** (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`).
- `cargo test --manifest-path src-tauri\Cargo.toml`: **Passed** (`54` lib tests passed, `2` hardware/interactive ignored; `1` watchdog test passed).
- `scripts/qa/phase3-preview-qa.ps1`: **Passed** (`finalReg=32`, `finalUnreg=32`, `wglCreations=2->2`).
- `scripts/qa/phase4c-multimon-qa.ps1`: **`PHASE4C_MULTIMON_QA_PASSED`** (`dockCount=2`, `orphans=0`).

---

## 6. Known Limitations
- Left Pill remains a Phase 02 placeholder (SMTC media, weather, and Left Liquid Drop belong to Phases 05–06).
- Persistent `pinned` toggle UI is reserved via `pinnedRef` in `useRightPillDrop.ts` and will be exposed in Phase 07.
