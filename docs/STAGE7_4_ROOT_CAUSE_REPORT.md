# LiquidTaskbar Stage 7.4 — Root-Cause Analysis Report

All performance defects below were isolated via live pipeline instrumentation and micro-benchmarking prior to optimization.

---

## 1. Confirmed Defects

### `BUG-735` — Fixed `90 ms` Polling Interval Throttled Glass Updates to `11.2 Hz`
- **Root Cause:** Both [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx) and [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx) scheduled capture via `setInterval(tick, 90)`. During continuous window movement (`~650 px/s`), the underlying window moved `~58–68 px` (`5–9` display frames) between every glass update, causing visible stair-stepping and trailing lag regardless of WebGL render speed (`0.26 ms`).

### `BUG-736` — Per-Frame GDI `GetDC`/`CreateDIBSection`/`HALFTONE StretchBlt` (~`10.0 ms` CPU+DWM Stall)
- **Root Cause:** `capture_dock_backdrop_raw_sized` in [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs) allocated and destroyed `GetDC(None)`, `CreateCompatibleDC`, `CreateDIBSection`, and a `98 KB` buffer on every tick, while `StretchBlt(..., HALFTONE)` forced synchronous DWM surface readback (`p50=10,013 us`, `p95=12,874 us`, `BitBlt` breakdown `7,080 us`, `HALFTONE` `7,970 us`).
- **Resolution & Hardware Verification:** Replaced hot-path GDI capture with DXGI Desktop Duplication (`IDXGIOutputDuplication`) enumerated across all DXGI adapters via `CreateDXGIFactory1` inside [backdrop_capture.rs](file:///D:/LiquidTaskbar/src-tauri/src/backdrop_capture.rs) (hardware-verified to honor `WDA_EXCLUDEFROMCAPTURE` cleanly with zero self-capture). Added cached `GdiCachedCapturer` (`COLORONCOLOR`) as an automatic fallback when DXGI access is lost/unavailable.

### `BUG-737` — `11.8 ms/Frame` Base64 + JSON IPC Overhead & Per-Frame `texImage2D` Reallocation
- **Root Cause:** `get_backdrop_sample` Base64-encoded `98 KB` RGBA into `131 KB` ASCII (`1,879 us` Rust CPU) and shipped JSON over IPC on every tick (`p50 IPC = 21.8 ms`, meaning `~11.8 ms` pure IPC/serialization above capture), followed by JS `atob()` + `98,304`-char decoding (`0.4 ms`), `texImage2D` GPU storage redefinition (`LiquidGlassRenderer.ts`), and `Uint8ClampedArray` wrapping in Canvas 2D fallback.
- **Resolution:** Added binary `tauri::ipc::Response` command `get_backdrop_binary` + shared parser [backdropBinary.ts](file:///D:/LiquidTaskbar/src/utils/backdropBinary.ts) (`24-byte` packet when `seq === lastSeq`, raw `Uint8Array` view when changed) and `gl.texSubImage2D` in-place texture updates. IPC roundtrip dropped `21.8 ms -> 3.2 ms` (`p50`), decode dropped to `0.0 ms`.

### `BUG-738` — Synchronous Tauri IPC Commands Blocked the WebView2 UI Dispatch Thread
- **Root Cause:** `task-3293` caught `ipcMs max=1,323.2 ms`, `skips=200`, and `changedGapMs max=77.9 ms` even after enabling DXGI+binary IPC because `get_dock_environment` (`EnumWindows` + `SendMessageTimeout`), `get_system_status`, `get_memory_metrics` (`CreateToolhelp32Snapshot`), and `get_backdrop_binary` were synchronous `#[tauri::command] fn` handlers running on Tauri's main message thread.
- **Resolution:** Converted all five IPC commands in [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs) to `async fn` using `tauri::async_runtime::spawn_blocking` for Win32 work and lock-fast cache lookups for `get_backdrop_binary`. Immediately eliminated `1.3s` tail spikes (`ipc max 1323ms -> 6.6ms`, `rAF skips 200 -> 2`, `60 Hz` capture completion `55/180 -> 180/180`).

### `BUG-739` — Per-Frame `onSampleTiming` State Updates Triggered Full `App` Re-Renders
- **Root Cause:** [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) passed unthrottled `setCaptureUs` via `onSampleTiming` in `DEV` mode and whenever Studio was open, forcing React reconciliation on every backdrop sample.
- **Resolution:** Throttled `handleSampleTiming` to `250 ms` and passed it only when `customizerOpen === true`.
