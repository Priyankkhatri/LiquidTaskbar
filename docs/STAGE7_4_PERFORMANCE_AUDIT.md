# LiquidTaskbar Stage 7.4 — Real-Time Backdrop Performance Audit

**Date:** `2026-12-15`
**Hardware / Session:** Windows 11 26H2 (`Build 26300.10248`), primary display `DISPLAY1` (`1920x1080`, ~144 Hz refresh), secondary `DISPLAY6` (`1440x900`).

---

## 1. End-to-End Pipeline Architecture (Before vs After)

### Baseline Pipeline (`Stage 7.3`, Unmodified)
1. **Frontend Scheduling:** [LiquidGlassSurface.tsx](file:///D:/LiquidTaskbar/src/components/LiquidGlassSurface.tsx) and [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx) invoked `get_backdrop_sample` inside fixed `setInterval(..., 90)` timers (`~11.2 Hz` max capture rate).
2. **Backend Capture & Encoding:** Synchronous Tauri command `get_backdrop_sample` called `win32_shell::capture_dock_backdrop_raw_sized`: allocated `GetDC(None)` + `CreateCompatibleDC` + `CreateDIBSection`, executed `StretchBlt(..., HALFTONE)` on the DWM screen DC (`~8.0 ms`), copied pixels, ran float Rec.709 luma + byte-by-byte FNV1a hash (`~2.0 ms`), encoded a `131,072`-byte Base64 string (`~1.9 ms`), and serialized JSON over IPC (`p50=21.8 ms`).
3. **Frontend Consumption & GPU Upload:** Decoded `atob()` + `98,304`-char loop (`p50=0.4 ms`), called `gl.texImage2D` reallocating texture storage on changed frames, executed blur FBOs + final glass pass (`0.26 ms` GPU), and called `setCaptureUs` on `App.tsx` per tick in DEV or open Studio.

### Stage 7.4 Pipeline (Fixed)
1. **Frontend Scheduling:** Vsync-aligned `requestAnimationFrame` pump with single-flight gating (`inFlight` flag, `queue depth = 0`) calling async binary `get_backdrop_binary(lastSeq)`.
2. **Backend Capture Worker ([backdrop_capture.rs](file:///D:/LiquidTaskbar/src-tauri/src/backdrop_capture.rs)):** Dedicated `backdrop-capture` thread running `IDXGIOutputDuplication::AcquireNextFrame(16)` (kernel wait on DWM frame present, matched across adapters via `CreateDXGIFactory1`), copying only the dock ROI (`compute_backdrop_capture_rect`) to a persistent `ID3D11Texture2D` staging surface, running `2x2` bilinear `BGRA->RGBA` + fixed-point Rec.709 luma + `u64` chunk hash, and publishing to a single-slot `latest_slot()` buffer (**latest-frame-wins, no queue**). Automatically falls back to cached persistent `GdiCachedCapturer` (`COLORONCOLOR StretchBlt`, reused DIB) if DXGI is temporarily lost/unavailable.
3. **Zero-Copy Binary IPC:** `async fn get_backdrop_binary` returns raw `tauri::ipc::Response` ([backdropBinary.ts](file:///D:/LiquidTaskbar/src/utils/backdropBinary.ts) 24-byte LE header + `Uint8Array` view). Returns **24 bytes** when `seq === lastSeq`, avoiding `131 KB` transfers on idle frames.
4. **Non-Blocking Async IPC:** `get_dock_environment`, `get_system_status`, `get_memory_metrics`, `get_backdrop_sample`, and `get_backdrop_binary` moved to `async fn` so Win32/COM/enumeration never block the WebView2 UI thread.
5. **In-Place GPU Texture Reuse & React Throttling:** [LiquidGlassRenderer.ts](file:///D:/LiquidTaskbar/src/graphics/LiquidGlassRenderer.ts) uses `gl.texSubImage2D` when sample dimensions match; [LiquidBackdropCanvas.tsx](file:///D:/LiquidTaskbar/src/components/LiquidBackdropCanvas.tsx) reuses a single persistent `ImageData`; [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) throttles `handleSampleTiming` to `250 ms` only while Studio is open.

---

## 2. Measured Hardware Comparison (Before vs After)

*(Source sweep: borderless `#FF00FF` vertical test bar moved cleanly across `#000000` background behind the dock via `SetWindowPos` + `timeBeginPeriod(1)`. Unoptimized DEBUG build used for live CDP telemetry; release measurements recorded separately below.)*

| Metric | Baseline (`Stage 7.3`, `task-3198`) | Stage 7.4 `60 Hz` Sweep (`task-3307`) | Stage 7.4 `120 Hz` Sweep (`task-3312`) | Improvement |
| --- | --- | --- | --- | --- |
| **Sustained Backdrop Update Rate** | `11.2 Hz` (`45 / 4.0s`) | **`60.0 Hz`** (`180 / 3.0s`) | **`113.2 Hz`** (`283 / 2.5s`) | **`5.4x – 10.1x`** |
| **Changed Frame Interval (`p50 / p95 / max`)** | `90.9 / 100.2 / 104.1 ms` | `14.3 / 22.1 / 25.6 ms` | **`7.3 / 14.5 / 24.4 ms`** | **`6.4x – 12.5x`** lower interval |
| **Rust Capture Duration (`capture_us`, Debug)** | `10,013 / 12,874 / 14,828 us` | **`1,107 / 1,770 / 2,419 us`** | — | **`~9.0x`** faster |
| **IPC Roundtrip (`p50 / p95 / max`)** | `21.8 / 26.3 / 29.6 ms` | **`3.2 / 4.4 / 6.6 ms`** | — | **`6.8x`** faster (`24B` idle / `98KB` changed) |
| **JS Decode Duration (`p50`)** | `0.4 ms` (`max 0.8 ms`) | **`0.0 ms`** (pointer view) | — | Eliminated |
| **GPU Execution (`EXT_disjoint_timer_query`)** | `N/A` (disabled pre-fix) | **`263 / 455 us`** (`0.26 ms` p50) | — | Hardware-verified GPU timer |
| **End-to-End Visual Lag (`p50 / p95 / max`)** | `23 / 34 / 443* ms` *(turnaround alias; plus up to ~115ms inter-tick freeze)* | **`15 / 18 / 21 ms`** | **`15 / 19 / 23 ms`** | Locked within ~1 frame (`<= 19 ms p95`) |

- **Fast Direction-Reversal Sweep (`650ms` triangle, `task-3307`):** `180/180` (`60.0 Hz`), `skips=2`, `chGap p50=14.4ms / p95=21.6ms / max=25.9ms`, `lagMs p50=14ms / p95=17ms / max=19ms`, `cpuPct=2.95%`.
- **DXGI `WDA_EXCLUDEFROMCAPTURE` Self-Capture Test (`task-3205` fixed re-run):** `acqAvg=488 us`, `timeoutAvg=70 us`; green `[0,255,0]` excluded window returned real desktop `[17, 17, 20]` (zero self-capture).
- **Standalone Release Binary (`dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`, `task-3316` & `RelCpu`):** `diag=[true,"ok"]`, `relBinaryBytes=98,328`, `relIpcMs=2.8 ms`, `relCapUs=2,369 us` (first frame warmup), `RELEASE_IDLE_4S` full process-tree CPU = **`2.9%`**, `mainWs=54.84 MB`.
