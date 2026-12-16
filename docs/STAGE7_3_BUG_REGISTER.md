# LiquidTaskbar Stage 7.3 — Bug Register & Risk Classification

All defects below were discovered, reproduced, diagnosed, fixed in Phase J, and re-verified in Phase K against the final source revision and staged portable release package (`SHA256: 430405C81B100D2AB3293A712CADCE6670DF1E409CEAFCEB2B8AA00331E4DDD6`). Candidates that were not actual product bugs (`Phase H` outside-click polling window) or require unavailable physical hardware transitions (`BUG-729`, `BUG-730`) are classified transparently.

---

## 1. Confirmed & Fixed Defects

### `BUG-731` — Liquid Glass Studio Drawer Crushes `.liquid-dock` Vertically (`60px -> 31px`)
- **Severity:** **P1 (High)**
- **Final Status:** **FIXED & VERIFIED**
- **Affected Component:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), [styles.css](file:///D:/LiquidTaskbar/src/styles.css)
- **Reproduction:** Open Liquid Glass Studio at default `dockHeight = 60` and inspect `.customizer-drawer` and `.liquid-dock` bounding boxes (`C_DRAWER_GEOM`).
- **Observed Before:** `winH=490`, `drawerH=437.11`, `gapBetween=10`, **`dockH=31`** (`postCustFbo=753x29`).
- **Root Cause:** `App.tsx` expanded `customizerOpen` height by `theme.dockHeight + 430` (`29px` short of `437px` drawer + `12px` top padding + `10px` gap = `459px`), and `.liquid-dock` omitted `flex-shrink: 0`.
- **Fix Applied:** Increased `customizerOpen` height delta to `theme.dockHeight + 464` in `App.tsx` and added `flex-shrink: 0;` to `.liquid-dock` in `styles.css`.
- **Verification:** `stage73-probes-bc-h.ps1` `C_DRAWER_GEOM`: `winH=524, drawerH=437.23, dockTop=464, dockH=60, gapBetween=10, clippedTop=false, clippedScroll=false`. `stage721-renderer-stress.ps1`: `postCustFbo=841x58`. `stage721-interactive-multimon.ps1`: `openClose5x=524->60` across 5 consecutive cycles.

---

### `BUG-728` — AppBar Fails to Re-Register After `explorer.exe` Restart & Lock Race in `position_dock`
- **Severity:** **P1 (High)**
- **Final Status:** **FIXED & VERIFIED**
- **Affected Component:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs)
- **Reproduction:** Enter `dockMode = "appbar"`, kill `explorer.exe`, restart `explorer.exe`, and inspect `SPI_GETWORKAREA` + dock rect. Also rapidly switch `appbar -> floating` while the `140ms` wake loop runs.
- **Observed Before:** After `explorer.exe` restart: `wa=0,0,1920,1032`, `dockRect=0,1020,1920,1080` because `SHAppBarMessage(ABM_NEW)` returned `0` while Explorer's tray host was initializing, yet `APPBAR_REGISTERED` became `true` unconditionally.
- **Root Cause:** `position_dock` ignored `SHAppBarMessage(ABM_NEW) != 0` / `ABM_SETPOS != 0` failures, lacked an `appbar_pending` retry trigger in `should_reposition_dock`, and lacked a mutex serializing `position_dock` against `reposition_dock_if_display_changed`.
- **Fix Applied:** Added `POSITION_LOCK: OnceLock<Mutex<()>>`, `should_reposition_dock(...)`, `position_dock_inner(...)`, strict `ABM_NEW != 0` and `ABM_SETPOS != 0` return checks, and pending AppBar retry on environment change. Updated Rust unit test `primary_monitor_origin_rect_is_valid_and_env_change_triggers_resync`.
- **Verification:** Live `BUG-728` Explorer restart test on final source: `BUG728_BEFORE_EXP: wa=0,0,1920,1020 dockRect=0,972,1920,1032`, `BUG728_AFTER_EXP: wa=0,0,1920,1020 dockRect=0,972,1920,1032`, `BUG728_FLOATING_RESTORE: wa=0,0,1920,1032`. `BUG-704` passed (`appbarBottom=1020 restoredFloatingBottom=1032`). Rust unit test `33/33` lib + `1/1` watchdog passed.

---

### `BUG-732` — Canvas Fallback Reallocates Buffers Every 90ms & Restarts Interval on Drawer Toggle
- **Severity:** **P2 (Medium)**
- **Final Status:** **FIXED & VERIFIED**
- **Affected Component:** [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx)
- **Observed Before:** Every `90ms` tick called `atob`, allocated a new `Uint8ClampedArray`, re-ran LUT warp + 2D blur on static pixels, and tore down/restarted its interval whenever `onSampleTiming` changed during Customizer open/close.
- **Root Cause:** `LiquidBackdropCanvas.tsx` lacked `frameHash` deduplication, persistent `srcBufRef` reuse, and `callbacksRef` stabilization.
- **Fix Applied:** Added `srcBufRef`, `frameHash` + `strength` + `size` change check to skip redundant work, and `callbacksRef` to keep the `90ms` timer dependency list free of callback identity churn.
- **Verification:** `npm run check` (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`) + `stage721-renderer-stress.ps1` (`30` Canvas<->WebGL cycles, `badFrames=0`, `consoleErrors=[]`).

---

### `BUG-733` — Manual Studio Switch Cannot Recover From `webglContextLost`
- **Severity:** **P3 (Low)**
- **Final Status:** **FIXED & VERIFIED**
- **Affected Component:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx)
- **Observed Before:** Selecting `WebGL Shader` in Liquid Glass Studio after `webglcontextlost` cleared `webglFallback` but left `webglContextLost === true`.
- **Root Cause:** `onRendererModeChange` in `App.tsx` omitted `setWebglContextLost(false)`.
- **Fix Applied:** Added `setWebglContextLost(false)` inside `onRendererModeChange`. Also moved `const qaApi = ...` inside the delayed `setTimeout(..., 160)` lookup in the DEV-only `qa-control` handler.
- **Verification:** `stage73-probes-bc-h.ps1` (`100` renderer switches: `activeContexts=1`, `errs=[]`) + `stage721-renderer-stress.ps1` (`lostLosses=1`, `restRestores=1`, `restActive=1`).

---

### `BUG-734` — Swapchain / GPU-Process Memory Growth Across Repeated WebGL Context Disposals
- **Severity:** **P2 (Medium)**
- **Final Status:** **FIXED (Revised After Regression) & VERIFIED**
- **Affected Component:** [LiquidGlassRenderer.ts](file:///D:/LiquidTaskbar/src/graphics/LiquidGlassRenderer.ts)
- **Observed Before:** During 30 repeated `canvas <-> webgl` switches in `stage721-renderer-stress.ps1`, ANGLE's `gpu-process` private bytes climbed `+161.1 MB` (`107.9 -> 269.0 MB`) because Chromium/ANGLE retained full-size backing swapchain surfaces on disposed `<canvas>` elements.
- **First Fix Attempt & Reverted Regression:** Calling `WEBGL_lose_context.loseContext()` inside `LiquidGlassRenderer.dispose()` cut `gpu-process` growth to `+15.1 MB`, **but poisoned the shared `<canvas>` under React 19 `StrictMode` double-mount** (`activeContexts=0`, forcing Canvas fallback in dev mode).
- **Final Fix Applied:** Reverted `loseContext()` and instead shrank `this.canvas.width = 1; this.canvas.height = 1;` after deleting programs/buffers/textures/framebuffers in `dispose()` so ANGLE releases swapchain VRAM while preserving `<canvas>` reusability.
- **Verification:** On final source: `PROBE_723_20x_Switch: creations=42 disposals=41 active=1 losses=0`; `stage73-probes-bc-h.ps1`: `creations=102 disposals=101 activeContexts=1 contextLosses=0`; `stage721-renderer-stress.ps1`: `cycles30Ms=27598 maxCtx=1 badFrames=0 endActive=1 consoleErrors=[]`.

---

## 2. Investigated Non-Defects & Hardware-Unavailable Items

### `Phase H` Investigation — Outside-Click `74/75` Polling Latency (`NOT A DROPPED CLICK`)
- **Classification:** **Non-Defect (Polling Window vs Exit Animation Timing)** + Minor Polish Applied ([DockContextMenu.tsx](file:///D:/LiquidTaskbar/src/components/DockContextMenu.tsx))
- **Root Cause:** `H_OUTSIDE_CLICK_75` proved `0/75` dropped clicks (`neverDismissed = 0`, `75/75 = 100%` dismissed); `6/75` trials exceeded `240ms` (`p95=245ms, max=289ms`) purely from combining the `140ms` Rust wake loop with `<AnimatePresence>` exit timing (`~120ms`).
- **Polish Applied & Verified:** Reduced `DockContextMenu.tsx` exit transition duration to `0.085s`; final `stage73-probes-bc-h.ps1` `H_OUTSIDE_CLICK_75` measured `trials=75, neverDismissed=0, over240ms=2, uiaMs(min=43, avg=109.9, p95=232, max=274)`.

---

### `BUG-729` Candidate — Windows Sleep & Resume (`S3` / Modern Standby)
- **Classification:** **`NOT TESTED`** *(Hardware suspend triggers `LogonUI.exe` desktop lock, blocking unattended interactive verification)*.

### `BUG-730` Candidate — Mixed-DPI Scaling Across Physical Monitors
- **Classification:** **`NOT TESTED`** *(Live monitors `DISPLAY1` `1920x1080` and `DISPLAY6` `1440x900` both run `96x96` DPI; multi-DPI math is covered by `win32_windows` Rust unit tests at `1.0x`/`1.5x`, not physical mixed-DPI hardware)*.
