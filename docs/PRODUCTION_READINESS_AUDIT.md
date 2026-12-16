# LiquidTaskbar 2.0 — Production Readiness Audit

**Project:** `D:\LiquidTaskbar`  
**Audit Date:** 2026-12-16  
**Baseline:** Branch `main`, `HEAD` `197cc86793670aacb77ccfec11f703c36c257717` (`origin/main` synchronized, clean working tree)  
**Scope:** Audit-only assessment across reliability, performance, and UX readiness prior to Phase 4. No application code, behavior, or Git history was modified.

---

## 1. Architecture & Runtime Subsystem Baseline

LiquidTaskbar 2.0 consists of six cooperating runtime subsystems:

1. **Tauri v2 Host & Lifecycle (`src-tauri/src/lib.rs`):** Single-instance mutex (`Local\LiquidTaskbarSingleInstanceMutex`), IPC command router, `140ms` background wake/environment monitor (`wake_handle`), and `RunEvent::WindowEvent` / `RunEvent::Exit` cleanup.
2. **Win32 Shell & Crash-Recovery Watchdog (`src-tauri/src/win32_shell.rs`, `src-tauri/src/bin/taskbar_watchdog.rs`):** Fail-closed PE32+ watchdog startup, `1800ms` readiness handshake, `Shell_TrayWnd` hiding (`SW_HIDE`) with `Shell_SecondaryTrayWnd` preservation, `SPI_SETWORKAREA` management, `TASKBAR_OP_LOCK` serialization, and `tray_guard` Explorer-restart protection.
3. **DXGI Backdrop Capture Worker (`src-tauri/src/backdrop_capture.rs`):** Dedicated thread running `IDXGIOutputDuplication::AcquireNextFrame(16)` with GDI `StretchBlt` fallback, `512×48` bilinear downsample, FNV-1a frame hashing, and 24-byte binary IPC (`get_backdrop_binary`).
4. **WebGL Liquid Frost Renderer & Canvas Fallback (`src/graphics/LiquidGlassRenderer.ts`, `src/components/LiquidGlassSurface.tsx`, `src/components/LiquidBackdropCanvas.tsx`):** `requestAnimationFrame`-paced binary backdrop pump, `texSubImage2D` texture reuse, multi-pass frosted/refraction shaders, and automatic WebGL context-loss fallback.
5. **Liquid Frost Motion & Dock UI (`src/App.tsx`, `src/motion/AnimationController.ts`, `src/components/DockItem.tsx`, `src/components/CustomizerPanel.tsx`):** Shared `rAF` spring physics, `usePersistentState` + `themeMigration.ts`, native tooltip HWND, and `450ms` / `2500ms` polling loops.
6. **Window Intelligence & Live DWM Previews (`src-tauri/src/dwm_preview.rs`, `src/motion/usePreviewStateMachine.ts`, `src/components/preview/`):** Secondary non-activating transparent `WebViewWindow`, dedicated `LiquidTaskbarDwmPreviewHostClass` HWND thread, RAII `OwnedThumbnail` (`DwmRegisterThumbnail` / `DwmUnregisterThumbnail`), and `SetWindowRgn` viewport clipping.

---

## 2. Live Runtime & Resource Baseline (Bounded Audit Measurement)

Measured on the packaged release build (`dist-package\LiquidTaskbar-win64\liquid-taskbar.exe`) over a 6-second idle window on `DISPLAY1` (`1920×1080`) + `DISPLAY6` (`1440×900`):

- **Idle CPU (normalized to 1 logical core):** `liquid-taskbar.exe` **`20.83%`** + `msedgewebview2.exe` (7 child processes) **`25.00%`** (`~45.8%` of one logical core continuously at idle).
- **Idle Memory (Working Set):** `liquid-taskbar.exe` **`55.5 MB`** + `msedgewebview2.exe` **`453.3 MB`** + `taskbar-watchdog.exe` **`6.6 MB`** (`~515.4 MB` total).
- **Process Footprint:** `1,011` handles, `46` threads in `liquid-taskbar.exe`.
- **Shell Restoration After Bounded Exit:** `Shell_TrayWnd` (`vis=True`), `Shell_SecondaryTrayWnd` (`vis=True`), `SPI_GETWORKAREA=0,0,1920,1032`, `orphans=0`.

---

## 3. Confirmed Defects (Prioritized)

### [AUD-01] Continuous 60–120Hz `requestAnimationFrame` IPC & Backdrop Polling at Idle
- **Severity:** **High**
- **Affected Subsystem:** Backdrop Capture & WebGL Frontend (`src/components/LiquidGlassSurface.tsx`, `src/App.tsx`, `src-tauri/src/backdrop_capture.rs`, `src-tauri/src/lib.rs`)
- **Evidence:** Live 6-second idle measurement recorded `20.83%` (main) + `25.00%` (WebView2) single-core CPU usage and `~515.4 MB` Working Set while the desktop was completely static.
- **Root Cause:** `LiquidGlassSurface.tsx` (`pump`, lines 312–412) schedules `requestAnimationFrame` on every vsync while `active` is true and invokes `get_backdrop_binary` over Tauri IPC every frame even when `changed === false`. Simultaneously, `App.tsx` polls `get_dock_environment` every `450ms` (line 322) and `get_system_status` + `get_memory_metrics` every `2500ms` (line 323), while `lib.rs` `wake_handle` polls every `140ms` (line 502).
- **Recommended Fix:** Add adaptive idle backoff to the `rAF` backdrop pump (e.g., drop to `15–20Hz` after N consecutive unchanged frames, snapping back to vsync on pointer hover or changed frame) and gate `App.tsx` `setState` calls behind equality checks.
- **Verification Method:** Re-run the 6-second idle CPU/memory probe and verify combined single-core idle CPU drops below `10%` while active window-drag latency stays `<= 16ms`.

### [AUD-02] Missing `WM_POWERBROADCAST` (Sleep/Resume) and `WM_DISPLAYCHANGE` / `WM_DPICHANGED` Handlers
- **Severity:** **High**
- **Affected Subsystem:** Win32 Shell, Window Positioning & DXGI Capture (`src-tauri/src/lib.rs`, `src-tauri/src/win32_shell.rs`, `src-tauri/src/backdrop_capture.rs`)
- **Evidence:** Codebase search across `src-tauri/src/*.rs` for `WM_POWERBROADCAST`, `WM_DISPLAYCHANGE`, `WM_DPICHANGED`, `PBT_APM`, and `SetWindowSubclass` returned **0 matches**.
- **Root Cause:** Display/DPI/Explorer changes rely on `140ms` polling (`needs_reposition_for_env_change` in `lib.rs:508`), and OS sleep/resume (`PBT_APMSUSPEND` / `PBT_APMRESUMEAUTOMATIC`) is not handled. On resume from sleep, DXGI `IDXGIOutputDuplication` invalidates (`DXGI_ERROR_ACCESS_LOST`) and triggers CPU GDI fallback during re-acquisition without explicit shell/work-area re-verification.
- **Recommended Fix:** Subclass the main dock HWND (or a lightweight message window) to handle `WM_POWERBROADCAST`, `WM_DISPLAYCHANGE`, and `WM_DPICHANGED`, pausing capture during suspend and immediately re-validating `Shell_TrayWnd`, `SPI_SETWORKAREA`, and DXGI duplication on resume.
- **Verification Method:** Trigger simulated/real display-mode switch and sleep/resume cycle; confirm zero stuck work area, zero hidden native taskbar errors, and automatic DXGI re-attachment.

### [AUD-03] Unthrottled ~83Hz CPU GDI Fallback & 80ms Idle Wake in Capture Worker
- **Severity:** **Medium**
- **Affected Subsystem:** Backdrop Capture Worker (`src-tauri/src/backdrop_capture.rs`)
- **Evidence:** Direct inspection of `backdrop_capture.rs` lines 407–411, 748–757, and 826–838.
- **Root Cause:** When `dxgi.acquire_and_read` returns `Unavailable` (e.g., hybrid-GPU iGPU/dGPU mismatch, UAC prompt, RDP, or lock screen), `ensure_duplication` throttles DXGI retries to `500ms`, while `worker_loop` falls back to GDI `StretchBlt` with only a `12ms` floor (`~83Hz` CPU capture). Additionally, when `!ACTIVE_REQUESTED` or `!is_visible`, `cvar.wait_timeout_while(..., 80ms)` (line 752) wakes `12.5` times per second indefinitely.
- **Recommended Fix:** Throttle permanent/sustained GDI fallback to `33–50ms` (`20–30Hz`) and use `cvar.wait_while` without an `80ms` timeout when the dock is hidden or inactive.
- **Verification Method:** Force DXGI unavailability in a unit/QA harness and measure worker CPU % and wakeups/sec when hidden vs GDI fallback.

### [AUD-04] Secondary Monitor (`DISPLAY6`) Lacks a LiquidTaskbar Dock Instance
- **Severity:** **Medium**
- **Affected Subsystem:** Multi-Monitor Dock Architecture (`src-tauri/src/win32_shell.rs`, `docs/ARCHITECTURE.md`)
- **Evidence:** `docs/ARCHITECTURE.md` line 12 and `win32_shell.rs` confirm `Shell_SecondaryTrayWnd` is intentionally preserved (`SW_SHOWNOACTIVATE`) and only a single primary dock window is created/positioned.
- **Root Cause:** Multi-monitor dock instances are not yet implemented.
- **Recommended Fix:** Implement per-monitor dock `WebViewWindow` instances in Phase 4 with independent DPI scaling, AppBar/work-area management, and fullscreen detection.
- **Verification Method:** Run multi-monitor QA on `DISPLAY1` + `DISPLAY6` with independent dock positioning and exit restoration.

### [AUD-05] Missing React `ErrorBoundary` and Silent `.catch(() => {})` IPC Error Swallowing
- **Severity:** **Medium**
- **Affected Subsystem:** Frontend Resilience (`src/main.tsx`, `src/App.tsx`, `src/components/LiquidGlassSurface.tsx`)
- **Evidence:** `src/main.tsx` mounts `<App />` without an `ErrorBoundary`; `src/App.tsx` (lines 111, 305, 313, 318, 346–347, 380) and `src/components/LiquidGlassSurface.tsx` (line 407) silently discard rejected `invoke()` promises.
- **Root Cause:** No top-level error boundary or IPC failure telemetry/recovery exists in the React tree. An uncaught render error leaves a transparent/blank dock while `Shell_TrayWnd` remains hidden.
- **Recommended Fix:** Add a React `ErrorBoundary` around `<App />` and `<PreviewWindowApp />` that logs diagnostics and safely restores `Shell_TrayWnd` if the UI fails unrecoverably.
- **Verification Method:** Inject a simulated render exception in dev/QA and verify fallback recovery and native taskbar restoration.

### [AUD-06] Unconditional React `setState` on `450ms` and `2500ms` Polling Intervals
- **Severity:** **Medium**
- **Affected Subsystem:** Frontend State & Render Performance (`src/App.tsx`)
- **Evidence:** `src/App.tsx` lines 283–285 (`setOpenWindows(env.windows)` every `450ms`) and lines 311, 316 (`setSys(s)`, `setMem(m)` every `2500ms`).
- **Root Cause:** Freshly deserialized arrays/objects from Tauri IPC are passed directly to `setState` without equality checks, causing periodic React re-renders even when windows and system metrics are unchanged.
- **Recommended Fix:** Compare window signatures (`hwnd`, `title`, `isActive`, `needsAttention`) and system status fields before calling `setState`.
- **Verification Method:** Profile React commit frequency during 10 seconds of idle desktop time and confirm zero redundant commits.

### [AUD-07] `--allow-multi-instance` Ungated in Release Builds & Silent Duplicate Launch
- **Severity:** **Low**
- **Affected Subsystem:** Process Lifecycle (`src-tauri/src/lib.rs`)
- **Evidence:** `src-tauri/src/lib.rs` lines 412–429 accept `--allow-multi-instance` in all builds (not gated by `#[cfg(debug_assertions)]`), and normal duplicate launches exit via `eprintln!` + `return` with no UI feedback.
- **Recommended Fix:** Gate `--allow-multi-instance` behind `#[cfg(debug_assertions)]` and optionally signal the running instance on duplicate launch.
- **Verification Method:** Verify release binary rejects `--allow-multi-instance` and enforces single-instance mutex cleanly.

### [AUD-08] Hardcoded Developer Fallback Path & `reg.exe` Subprocess in `set_run_at_startup`
- **Severity:** **Low**
- **Affected Subsystem:** System Integration (`src-tauri/src/win32_system.rs`)
- **Evidence:** `src-tauri/src/win32_system.rs` lines 243–291 spawn `reg.exe` and use `r"D:\LiquidTaskbar\src-tauri\target\release\liquid-taskbar.exe"` as fallback if `current_exe()` fails.
- **Recommended Fix:** Replace `reg.exe` subprocesses with `windows::Win32::System::Registry` calls and fail closed if `current_exe()` cannot be resolved.
- **Verification Method:** Unit test `get_run_at_startup` / `set_run_at_startup` round-trip in `win32_system::tests`.

---

## 4. Potential Risks & Untested Assumptions

These items are **not confirmed broken**, but lack live verification in the current baseline and must be treated as unverified risks until tested:

1. **OS Sleep / Modern Standby / Hibernate (`PBT_APMSUSPEND` / `PBT_APMRESUMEAUTOMATIC`):** Behavior of DXGI capture, WebView2 GPU process, and `Shell_TrayWnd` state across real OS suspend/resume has not been tested live.
2. **Hybrid GPU (Optimus / iGPU + dGPU) & HDR 10-bit Displays:** `backdrop_capture.rs` assumes `DXGI_FORMAT_B8G8R8A8_UNORM` and adapter-matched `DuplicateOutput`; behavior on dual-GPU laptops or HDR-enabled desktops is untested.
3. **Mixed Fractional DPI Multi-Monitor (e.g., 150% Primary + 100% Secondary):** `DISPLAY1` (`1920×1080`) + `DISPLAY6` (`1440×900`) were verified at uniform scaling; live DWM preview card coordinate alignment across mixed fractional DPI scales is untested.
4. **Abrupt OS Shutdown / Logoff:** `taskbar_watchdog.exe` is windowless (`windows_subsystem = "windows"`), so `WM_ENDSESSION` is not delivered to it; Explorer re-initialization across reboot is relied upon.
5. **Multi-Hour Soak Under Heavy App Churn:** Bounded `<= 2 min` QA suites and a 25-minute Stage 7.1 soak passed, but multi-hour (2+ hr) WebView2/DXGI/DWM memory stability has not been verified.

---

## 5. UX Reliability Summary

- **Verified Working (per Phase 3 & Stage 7.2.1 QA):** Fixed-layout `1.16x` cosine hover physics, non-activating `WS_EX_NOACTIVATE` dock clicks, DWM live window previews (hover bridge, multi-window grouping, minimize/restore, graceful close, Escape & outside-click dismissal), unified native tooltips, `usePersistentState` + `themeMigration.ts` sanitization, and `reducedMotion` fallback.
- **UX Gaps Remaining:** Lack of secondary-monitor dock (`AUD-04`), no visible error/safe-mode banner or React `ErrorBoundary` (`AUD-05`), and silent exit when a user launches a second instance (`AUD-07`).

---

## 6. Final Production-Readiness Recommendation

- **Overall Assessment:** **Near-Production Ready for Primary-Monitor Enthusiast/Beta Use — Not Yet Ready for Broad Public v2.0 Release** until the two High-severity items (`AUD-01` idle CPU/IPC overhead and `AUD-02` sleep/resume + display-change subclassing) are resolved and verified.
- **Must-Fix Before Release (Critical / High):**
  1. `AUD-01` — Adaptive idle throttling for the `rAF` backdrop pump and `App.tsx` state diffing.
  2. `AUD-02` — `WM_POWERBROADCAST`, `WM_DISPLAYCHANGE`, and `WM_DPICHANGED` handling + live sleep/resume verification.
- **High-Priority Reliability Improvements:**
  3. `AUD-03` — GDI fallback throttling (`20–30Hz`) & true idle `Condvar` parking.
  4. `AUD-05` — React `ErrorBoundary` with fail-safe taskbar restoration.
- **Performance Optimization Opportunities:**
  5. `AUD-06` — Diff `get_dock_environment` / `get_system_status` before React `setState`.
  6. Profile WebView2 `453 MB` working set (7 child processes, preview WebView lazy creation vs pre-warmed).
- **UX Improvements:**
  7. `AUD-04` — Dual-monitor dock instance support.
  8. `AUD-07` & `AUD-08` — Release-gate `--allow-multi-instance` and native Registry startup API.
- **Recommended Phase 4 Implementation Order:**
  1. **Phase 4A (Efficiency & Power):** `AUD-01` + `AUD-03` + `AUD-06` (slash idle CPU/battery draw).
  2. **Phase 4B (OS Lifecycle Hardening):** `AUD-02` + `AUD-05` + `AUD-07` + `AUD-08` (sleep/resume, error boundary, single-instance hardening).
  3. **Phase 4C (Multi-Monitor Feature):** `AUD-04` (independent secondary-display dock instances + mixed-DPI QA).
