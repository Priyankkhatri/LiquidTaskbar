# LiquidTaskbar 2.0 — Phase 5C: WebView2 Lifecycle, Memory & Resource Optimization Report

**Date:** 2026-12-16  
**Initial Git Baseline:** Branch `main`, `HEAD` `f50118b1910ff039d6a18a4ca6d5caa250170859` (`293` commits, `16` ahead / `0` behind `origin/main`, clean working tree)  
**Environment:** Windows 11 64-bit, `12` logical processors, Dual monitors: `DISPLAY1` (`1920x1080`) + `DISPLAY6` (`1440x900`)  
**Push Policy:** Local working tree only — not pushed, no history rewrites.

---

## 1. Existing Lifecycle Architecture (Before Phase 5C)

- `src-tauri/tauri.conf.json` statically declared two startup windows under `app.windows`:
  1. `"main"` (`LiquidTaskbar`)
  2. `"preview"` (`LiquidTaskbarPreview`, `url: "index.html?window=preview"`, `360x200`, `visible: false`, `transparent: true`, `decorations: false`, `alwaysOnTop: true`, `skipTaskbar: true`, `focusable: false`)
- Consequently, Tauri initialized a third `msedgewebview2.exe` renderer process for `"preview"` during application startup, even before the user ever hovered a dock icon.
- Native DWM thumbnails are hosted separately on demand in `src-tauri/src/dwm_preview.rs` via `ensure_preview_host_thread()`.

---

## 2. WebView2 Process Ownership Analysis (Baseline)

Walking the owned process tree (`ParentProcessId`) of the packaged release build (`liquid-taskbar.exe`) at startup/idle revealed **8** `msedgewebview2.exe` child processes:

| Process Type | Baseline Startup WS | Baseline Private WS | Baseline Private Bytes | Ownership / Role |
|---|---:|---:|---:|---|
| `browser` | `120.7 MB` | `29.5 MB` | `37.7 MB` | Shared WebView2 browser process |
| `gpu-process` | `138.9 MB` | `79.1 MB` | `128.0 MB` | Shared Chromium GPU compositor |
| `crashpad-handler` | `9.7 MB` | `1.6 MB` | `2.6 MB` | Shared crash reporter |
| `utility:NetworkService` | `41.1 MB` | `7.8 MB` | `12.3 MB` | Shared network service |
| `utility:StorageService` | `20.0 MB` | `2.8 MB` | `7.3 MB` | Shared storage service |
| `renderer` #1 | `96.3 MB` | `65.9 MB` | `54.1 MB` | Primary dock (`main`) |
| `renderer` #2 | `108.2 MB` | `68.5 MB` | `66.9 MB` | Secondary dock (`dock-DISPLAY6`) |
| `renderer` #3 | `53.2 MB` | `12.0 MB` | `22.2 MB` | **Hidden `"preview"` WebViewWindow** |

**Key finding:** The hidden `"preview"` window spawns a dedicated third `msedgewebview2.exe --type=renderer` process at startup (`53.2 MB` Working Set, `12.0 MB` Private Working Set, `22.2 MB` Private Bytes), plus shared browser/GPU overhead during startup.

---

## 3. Baseline Measurements (Release Build)

Measured via `phase5c_baseline_profile.ps1` on `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`:
- **Startup (`dualDocksMs`):** `1325 ms`, `8` WebView2 processes, `mainWs=80.8 MB`, `wvWs=588.1 MB`, `wvPws=267.2 MB`, `wvPriv=331.1 MB`, `totalWs=675.5 MB`, `gpuDed=22.6 MB`.
- **Dual-Monitor Idle (`20s`):** `mainCpu=27.56%` (`2.30%` sys), `wvCpu=111.26%` (`9.27%` sys), `mainWs=81.1 MB`, `wvWs=655.5 MB`, `wvPws=291.9 MB`, `totalWs=743.1 MB`, `gpuDed=22.6 MB`.
- **First Preview:** `visibleMs=454 ms` (includes `90ms` hover dwell), `wvProcs=8`, `wvWs=791.6 MB`, `wvPws=408.6 MB`, `totalWs=885.8 MB`, `gpuDed=43.2 MB`.
- **Preview Hidden (`15s`):** `wvCpu=131.53%` (`10.96%` sys), `wvWs=741.9 MB`, `wvPws=351.0 MB`, `totalWs=836.2 MB`.
- **Clean Shutdown:** `exited=True`, `orphans=0`.

---

## 4. Lifecycle Strategy Comparison

| Strategy | Startup / Idle Memory | First-Preview Latency | Subsequent Latency | Lifecycle & DWM Risk | Verdict |
|---|---|---|---|---|---|
| **1. Current (Eager Startup)** | 8 procs (`588.1 MB` WV2 WS) | Fast (`~454 ms`) | Fast | Low | Wastes 1 renderer when unused |
| **2. Pure Lazy + Destroy on Hide** | 7 procs when closed | Slower (cold WebView2 + React) | **Slow every hover** | High (DWM host & WebView2 teardown churn) | Rejected |
| **3. Lazy Creation + Warm Retention** | **7 procs** until first hover (`-75.6 MB` WS) | One-time lazy init (`~1.3 s` incl. 90ms dwell) | **Fast (`344 ms` incl. dwell)** | **Low** (single owner, warm DWM host) | **Selected** |
| **4. Controlled Idle Teardown** | 7 procs after timeout | Slow after timeout | Fast while warm | Medium (teardown/re-hover boundary races) | Not justified |

---

## 5. Selected Design & Implementation Details (Strategy 3)

1. **`src-tauri/tauri.conf.json`:** Removed the static `"preview"` entry from `app.windows` so only `"main"` is created at startup.
2. **`src-tauri/src/lib.rs`:**
   - Added `PREVIEW_CREATE_LOCK` (`Mutex<()>`) and `ensure_preview_window(&app)` to lazily build `"preview"` once on first hover with identical window attributes (`360x200`, `transparent`, `decorations(false)`, `always_on_top`, `skip_taskbar`, `focusable(false)`, `visible(false)`), `apply_toolwindow_style`, and `sync_hwnd_capture_affinity`.
   - Made `position_and_show_preview_window` `async` (`spawn_blocking`) so lazy WebView2 creation never blocks the UI thread.
   - Added `LATEST_PREVIEW_SESSION` (`cache_preview_session` / `get_latest_preview_session`, cleared on `hide_window_previews`, `activate_preview_window`, and `RunEvent::Exit`) instead of a blocking `Condvar` wait (measured `153 ms` for `position_and_show_preview_window` in debug CDP vs `1649 ms` with a `1500ms` wait).
3. **`src/motion/usePreviewStateMachine.ts` & `src/components/preview/PreviewWindowApp.tsx`:**
   - `executeOpenOrRefresh` caches the session payload via `cache_preview_session` in parallel with `emitTo("preview", "preview-render", payload)`.
   - `PreviewWindowApp` pulls `get_latest_preview_session()` on mount so the very first lazy-created hover renders reliably with zero dropped events.
4. **`scripts/qa/phase3-preview-qa.ps1`:** Updated startup check to not require `"preview"` before first hover, and resolved `$prevHwnd` dynamically on first hover.

---

## 6. Before / After Performance Comparison (Release Build)

| Metric | Before (Eager `"preview"`) | After (Lazy + Warm Retention) | Delta |
|---|---:|---:|---:|
| **Startup time (`dualDocksMs`)** | `1325 ms` | `1180 ms` | **-145 ms (-10.9%)** |
| **Main process startup / idle memory** | `80.8 MB` / `81.1 MB` | `79.7 MB` / `80.2 MB` | `-1.1 MB` / `-0.9 MB` |
| **WebView2 startup working set** | `588.1 MB` | `512.5 MB` | **-75.6 MB (-12.9%)** |
| **WebView2 startup private working set** | `267.2 MB` | `210.8 MB` | **-56.4 MB (-21.1%)** |
| **WebView2 idle working set (pre-hover)** | `655.5 MB` | `609.4 MB` | **-46.1 MB (-7.0%)** |
| **WebView2 idle private WS (pre-hover)** | `291.9 MB` | `295.7 MB` | `+3.8 MB` |
| **Total application startup memory** | `675.5 MB` | `598.8 MB` | **-76.7 MB (-11.4%)** |
| **Total application idle memory** | `743.1 MB` | `696.2 MB` | **-46.9 MB (-6.3%)** |
| **WebView2 process count (startup / idle)** | `8` | **`7`** (`8` after 1st hover) | **-1 renderer** |
| **Idle CPU (Main / WV2, 1-core)** | `27.56%` / `111.26%` | `15.52%` / `123.85%` | Main `-43.7%`, WV2 `+11.3%` |
| **First-preview latency** | `454 ms` | `1315 ms` | `+861 ms` (one-time cold WebView2 init) |
| **Subsequent-preview latency** | *timed out in baseline* | `344 ms` | Warm retention fast path |
| **Hidden-preview CPU (1-core / sys)** | `131.53%` (`10.96%` sys) | `111.87%` (`9.32%` sys) | **-14.9%** |
| **GPU dedicated memory (startup / idle)** | `22.6 MB` / `22.6 MB` | `31.4 MB` / `30.9 MB` | `+8.8 MB` / `+8.3 MB` |
| **DWM registrations / unregistrations (`phase3-preview-qa`)** | `40 / 40` (`finalActive=0`) | **`40 / 40`** (`finalActive=0`) | Zero leaked thumbnails |

---

## 7. Regression Verification Results

| Check / Suite | Result | Observed Evidence |
|---|---|---|
| `npm run check` | **PASS** | `tsc --noEmit`, `vite build` (`779ms`), `test:lut`, `test:webgl`, `test:migration` (`8/8`), `test:motion` |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **PASS** | Lib: `50 passed, 0 failed, 2 ignored`; Watchdog: `1 passed` |
| `.\build-release.ps1` | **PASS** | `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64` (`LiquidTaskbar-win64.zip`, `6557106` bytes) |
| `scripts/qa/phase3-preview-qa.ps1` | **PASS** | `P3_MULTI_ENUM` (`prevVis=True activeThumbs=2 colorsDistinct=True`), `P3_BRIDGE_SWEEP` (`insideStayedOpen=True`), `P3_MIN_ACTIVATE` (`restored=True fgMatched=True`), `P3_DISMISS_MODES`, `P3_EDGE_PROFILES`, `P3_CLOSE_CARD` (`finalReg=40 finalUnreg=40`) |
| `scripts/qa/smoke-release.ps1` | **PASS** | `RELEASE_SMOKE_PASSED` (`exitCode=0`, `TerminateProcess` `134ms`, `orphans=0`) |
| `scripts/qa/phase4c-multimon-qa.ps1` | **PASS** | `PHASE4C_MULTIMON_QA_PASSED` (`dockCount=2`, `tray1Vis=False`, `tray2Vis=False`, `TerminateProcess` `715ms`, `orphans=0`) |
| `scripts/qa/test-taskbar-restoration.ps1` | **PASS** | `7/7` scenarios (`TEST1..TEST7`, `TEST2` `57ms`, `TEST5` `reHidden=True`, `TEST7` `5/5`, `orphans=0`) |

---

## 8. Known Limitations & Final Readiness Assessment

1. **One-time First-Hover Latency:** Lazy WebView2 creation adds a one-time `~861 ms` (`454 ms -> 1315 ms` total UIA-measured hover-to-visible) on the very first preview after startup; all subsequent previews use warm retention (`344 ms`).
2. **Post-First-Use Retention:** Once created, the `"preview"` renderer remains alive in a hidden state (`~728 MB` total WV2 WS vs `~609 MB` pre-hover) so subsequent hovers stay fast and DWM thumbnail hosting remains churn-free.
3. **Readiness:** Phase 5C is complete, verified across all builds and QA suites, and ready for review/checkpointing. All Phase 5C changes remain local and uncommitted in `D:\LiquidTaskbar`.
