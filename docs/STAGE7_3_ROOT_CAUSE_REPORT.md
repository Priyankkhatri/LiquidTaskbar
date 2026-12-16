# LiquidTaskbar Stage 7.3 — Root-Cause Analysis Report

**Project:** `D:\LiquidTaskbar`
**Verification Target:** Stage 7.3 final source revision + staged portable package (`dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`)

---

## 1. Confirmed Software Root Causes

### 1.1 `BUG-731` — Studio Drawer Crushing `.liquid-dock` (`60px -> 31px`)
- **Mechanism:** `App.tsx` calculates the Tauri window height dynamically when `customizerOpen === true` as `theme.dockHeight + 430` (`490px` at default `dockHeight = 60`). Meanwhile `.dock-root.with-drawer` reserves `12px` top padding, `max-height: min(440px, calc(100vh - 86px))` (which evaluates to `437px` content height for `.customizer-drawer`), and a `10px` flex column gap above `.liquid-dock`.
- **Failure:** `12 + 437.11 + 10 = 459.11px`, leaving only `490 - 459 = 31px` for `.liquid-dock`. Because `.liquid-dock` lacked `flex-shrink: 0`, flexbox shrank the dock from `60px` to `31px`, compressing icons, tray typography, and resizing the WebGL FBO to `753x29`.

### 1.2 `BUG-728` — AppBar Loss Across `explorer.exe` Restart & Positioning Lock Race
- **Mechanism:** When `explorer.exe` terminates and restarts, `Shell_TrayWnd` becomes a valid HWND slightly before Explorer's internal AppBar server finishes booting. During that window, `SHAppBarMessage(ABM_NEW, &mut abd)` returns `0` (failure) and `SPI_SETWORKAREA` remains unreserved (`0,0,1920,1032`).
- **Failure:** `win32_shell.rs` ignored the `ABM_NEW` return value, set `APPBAR_REGISTERED = true` anyway, updated `last_tray_hwnd`, and stopped retrying—leaving the dock overlapping the bottom task area (`0,1020,1920,1080`) with `wa=0,0,1920,1032`. Separately, `reposition_dock_if_display_changed` (`140ms` wake loop) and IPC `position_dock` could interleave without a lock during `appbar -> floating` restoration.

### 1.3 `BUG-732` — Canvas Fallback Allocation Churn & Timer Churn
- **Mechanism:** Unlike `LiquidGlassSurface.tsx`, `LiquidBackdropCanvas.tsx` decoded the `512x48` base64 RGBA payload with `atob`, allocated a new `98,304`-byte `Uint8ClampedArray`, rebuilt/copied into `ImageData`, and blurred/composited every `90ms` even when `frameHash` had not changed. Furthermore, putting unstable callback props (`onLumaFlip`, `onSampleTiming`) into the `90ms` `useEffect` dependency array caused `setInterval` teardown/restart whenever `customizerOpen` toggled.

### 1.4 `BUG-733` — Stuck `webglContextLost` Flag on Manual Studio Renderer Switch
- **Mechanism:** After an unhandled `webglcontextlost`, `webglContextLost` stayed `true` so `effectiveRenderer` remained `"canvas"`. Unlike the `qa-control` debug handler, Studio's `onRendererModeChange` cleared only `webglFallback` (`setWebglFallback(false)`) and never cleared `webglContextLost`, preventing manual re-entry into WebGL.

### 1.5 `BUG-734` — Swapchain Memory Retention Across Renderer Toggles & StrictMode Double-Mount Hazard
- **Mechanism:** Across 30 rapid `canvas <-> webgl` unmount/remount cycles, ANGLE's `gpu-process` retained `+161.1 MB` of private memory because full-viewport backing swapchains (`~851x58`) were not shrunk before `<canvas>` detachment. Calling `WEBGL_lose_context.loseContext()` in `dispose()` reclaimed swapchain VRAM (`+15.1 MB` delta), **but under React 19 `StrictMode`**, `loseContext()` during the mount->unmount->remount probe permanently invalidated the reused `<canvas>` element (`activeContexts=0`, forcing fallback to Canvas). Shrinking `canvas.width = 1; canvas.height = 1;` after GL resource deletion reclaims swapchain buffers without poisoning the canvas element.

---

## 2. Investigated Memory, Concurrency & Latency Findings (Non-Bugs)

1. **Phase H Outside-Click `74/75` Finding:** Across `75` controlled trials (`H_OUTSIDE_CLICK_75`), **`0/75` clicks were dropped** (`neverDismissed = 0`). The `WH_MOUSE_LL` hook in `win32_windows.rs` sets `OUTSIDE_CLICK_PENDING` deterministically on `WM_LBUTTONDOWN` outside dock bounds. The `140ms` `lib.rs` wake loop plus Framer Motion `<AnimatePresence>` unmount latency caused `6/75` UIA checks to exceed `240ms` (reduced to `2/75`, `avg=109.9ms`, `p95=232ms` after optimizing `DockContextMenu` exit to `0.085s`).
2. **Phase F Memory Telemetry Isolation:**
   - **Cold Startup (`0 -> 60s`):** WebView2/ANGLE working-set/private increase in the first minute is cold renderer/GPU process initialization; in extended idle (`t=780s..1803s`, pre-final edit observational run `task-2973`), WebView2 renderer private bytes stayed flat (`44.96 MB -> 43.75 MB`, handles `1730 -> 1717`).
   - **UIA `FindAll` Overhead During Automated Testing:** High-frequency stress without UIA `FindAll` (`180` ops in `task-2986`) held renderer private memory flat (`43.19 -> 45.70 MB`), whereas `100x` external UIA `FindAll(Descendants)` calls (`task-2991`) caused `+57 KB/call` growth in Chromium's UIA accessibility bridge (`browser` process `35.9 -> 41.6 MB`), while `50x` dock `hide/show` alone held `42.45 -> 42.60 MB`.
   - **90-Second Final-Source Burst (`task-3037`):** Across `Idle (30s) -> Interact (30s) -> Soak (30s)` on the final code, total private memory settled cleanly (`42.59 MB -> 44.12 MB`), handles stayed flat (`1798 -> 1779` total / `410 -> 406` main), and threads decreased (`82 -> 76`).
