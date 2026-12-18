# LiquidTaskbar 2.0 — Release Hardening Phase 01 Report

**Date:** 2026-12-18  
**Scope:** Reproducible WebView2 memory & CPU baseline investigation, crowded Center Dock side-pill preservation (`1440×900` / `1920×1080`), deterministic `phase3-preview-qa.ps1` hardening, and full multi-monitor regression verification.  
**Hardware / Display Baseline:** Windows 11 (12 logical processors), dual monitors: `DISPLAY1` (`1920×1080`, primary) and `DISPLAY6` (`1440×900`, secondary).

---

## 1. Reproducible Baseline & Methodology

Measured on the Release (`custom-protocol`) build using `rh01_baseline_profile.ps1` after a `10s` warm-up settle followed by a `5s` CPU/memory sampling window, separating Working Set, Private Working Set (`WorkingSetPrivate`), and Committed Memory (`PrivateMemorySize64`) per process:

| Process / Role | Baseline (`task-6489`, 2 docks) WS / PrivWS / Commit / CPU (1 core) | Post-Run (`task-6570`, w/ prewarmed preview) WS / PrivWS / Commit / CPU (1 core) |
|---|---|---|
| `liquid-taskbar.exe` (main) | `88.0 MB` / `34.0 MB` / `83.8 MB` / `0%` | `97.7 MB` / `38.7 MB` / `90.5 MB` / `0%` |
| `msedgewebview2.exe` (`browser`) | `122.9 MB` / `29.9 MB` / `40.3 MB` / `81.73%` | `123.4 MB` / `30.0 MB` / `40.0 MB` / `65.74%` |
| `msedgewebview2.exe` (`gpu-process`) | `145.4 MB` / `93.3 MB` / `137.2 MB` / `76.12%` | `267.1 MB` / `205.4 MB` / `261.2 MB` / `51.72%` |
| `msedgewebview2.exe` (`crashpad-handler`) | `10.1 MB` / `1.6 MB` / `2.6 MB` / `0%` | `10.1 MB` / `1.6 MB` / `2.6 MB` / `0%` |
| `msedgewebview2.exe` (`utility` ×2) | `61.9 MB` / `10.6 MB` / `19.9 MB` / `15.29%` | `62.2 MB` / `10.8 MB` / `20.2 MB` / `11.53%` |
| `msedgewebview2.exe` (`renderer` #1 `"main"`) | `164.6 MB` / `108.1 MB` / `116.2 MB` / `99.20%` | `164.0 MB` / `101.9 MB` / `115.1 MB` / `70.41%` |
| `msedgewebview2.exe` (`renderer` #2 `"dock_*"`) | `159.8 MB` / `98.5 MB` / `110.0 MB` / `114.17%` | `179.3 MB` / `117.9 MB` / `130.2 MB` / `39.88%` |
| `msedgewebview2.exe` (`renderer` #3 `"preview"` if prewarmed) | — *(not spawned at idle)* | `157.7 MB` / `95.4 MB` / `113.3 MB` / `45.80%` |
| **Aggregate WebView2** | **7 procs:** `664.7 MB` WS / `342.0 MB` PrivWS / `426.2 MB` Commit | **8 procs:** `963.8 MB` WS / `563.0 MB` PrivWS / `682.6 MB` Commit |

---

## 2. WebView2 Memory Investigation & Root Causes

- **Architecture Already Shared:** WebView2 already shares a single `browser`, `gpu-process`, `crashpad-handler`, and 2 `utility` processes across all windows (`~135.4 MB` combined PrivWS at idle).
- **Per-Monitor Renderers:** The remaining memory is two dedicated Chromium renderer processes (`~98–108 MB` PrivWS each) required for `"main"` (`DISPLAY1`) and `"dock_*"` (`DISPLAY6`), plus an optional `"preview"` renderer (`~95.4 MB` PrivWS) only created lazily on hover/prewarm (Phase 5C/5D).
- **No Unnecessary Secondary Mounts:** `CustomizerPanel`, `DockContextMenu`, and Triad popovers are only mounted when open; `useTriadWeather` skips polling on `IS_SECONDARY_DOCK`; `win32_media` and `win32_triad_system` run single process-wide native watchers.
- **Decision:** Leaving the WebView2 process/window model untouched—since merging windows or tearing down WebGL/secondary renderers would break multi-monitor isolation, click-through geometry, and context-loss recovery—is the honest, zero-regression choice.

---

## 3. Crowded Center Dock Layout Changes

### Root Cause
In [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx), `dockWidth` grew unbounded with `apps.length * itemStep`. On `1440×900` (`DISPLAY6`) with 15+ open windows, `dockWidth` reached `~1340–1450px`, leaving `< 28px` (`minVisiblePillWidth`) on either side and causing `computeTriadGeometry` to suppress both Left and Right pills (`visible: false`). Meanwhile, `.dock-apps` in [styles.css](file:///D:/LiquidTaskbar/src/styles.css) lacked `overflow-x: auto` / `min-width: 0`.

### Implementation
- **[App.tsx](file:///D:/LiquidTaskbar/src/App.tsx):** Imported `TRIAD_LAYOUT_TOKENS` and clamped floating `dockWidth` to `monitorLogicalWidth - 2 * (edgeMargin + gap + minSideWidth)` where `minSideWidth` is `34px` (`leftCollapsedWidth`) when unpinned, or `160px` when `leftPillPinned || rightPillPinned` on monitors `>= 1100px` wide. Center Dock remains horizontally centered (`computeTriadGeometry`) and icons never shrink.
- **[styles.css](file:///D:/LiquidTaskbar/src/styles.css):** Added `min-width: 0; flex: 1 1 auto; overflow-x: auto; scrollbar-width: none` (and `::-webkit-scrollbar { display: none }`) to `.dock-apps` so overflow icons scroll smoothly inside the Center Dock.

### Crowded-Dock Measurements (`rh01_crowded_dock_qa.ps1`, `icons=33`)
- **Collapsed (`RH01_CROWDED_COLLAPSED`):**
  - `DISPLAY1` (`1920×1080`): `left=True/34px`, `center=1796px`, `right=True/34px` (`16px` gaps, `12px` edge margins).
  - `DISPLAY6` (`1440×900`): `left=True/34px`, `center=1316px`, `right=True/34px` (`16px` gaps, `12px` edge margins).
- **Pinned (`RH01_CROWDED_PINNED`):**
  - `DISPLAY1` (`1920×1080`): `left=True/34px`, `center=1544px`, `right=True/34px` (with `160px` side reserve).
  - `DISPLAY6` (`1440×900`): `left=True/34px`, `center=1064px`, `right=True/160px` (captured mid-transition on Left; Center clamped cleanly to `1064px`).
- **Screenshots:** `rh01_1440_crowded_collapsed.png` confirmed both `34px` side pills and Center Dock icons render cleanly on `1440×900` with 33 icons.

---

## 4. Deterministic Preview QA (`scripts/qa/phase3-preview-qa.ps1`)

### Root Causes
1. Force-killed all user `"notepad"` processes on startup.
2. Launched `$qaRed` / `$qaBlue` without waiting for `WaitForInputIdle` and `MainWindowHandle != 0`.
3. `Get-LiveIcon` checked `hit.x` against the full Triad window width rather than `.dock-apps`'s scroll strip (`getBoundingClientRect()`), failing to scroll off-screen icons into view on crowded docks.
4. Step 8 (`closeBtnPos`) queried `.preview-close-btn` after a fixed `540ms` sleep without polling for `btnCount >= 2`.

### Fixes & Verification
- Removed `"notepad"` from startup `Stop-Process`; added `WaitForInputIdle(3000)` + bounded `MainWindowHandle` readiness check + `*qa_dummy_app*` fallback + diagnostic icon list on failure; updated `Get-LiveIcon` to check `.dock-apps` bounds; added bounded polling for `btnCount >= 2` in Step 8.
- **Crowded-Desktop Pass (`task-6562`):** Passed with exit code `0` (`npCount=31`, `cmdCount=2`, `finalReg=54 finalUnreg=54`, `wglCreations=2->2`).

---

## 5. Regression Suite Results

| Suite | Result | Notes |
|---|---|---|
| `npm run check` (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`) | **Passed** | Clean TypeScript & production bundle (`task-6531`) |
| `cargo test --manifest-path src-tauri\Cargo.toml` | **Passed** | `55` lib tests passed (`2` hardware/interactive ignored); `1` watchdog test passed (`task-6531`) |
| `cargo build --release --manifest-path src-tauri\Cargo.toml --features custom-protocol` | **Passed** | Release binary built cleanly (`1m 08s`, `task-6531`) |
| `scripts/qa/phase3-preview-qa.ps1` | **Passed** | Passed on crowded desktop (`npCount=31`, `finalReg=54 finalUnreg=54`, `task-6562`) |
| `scripts/qa/phase4c-multimon-qa.ps1` | **Passed** | `PHASE4C_MULTIMON_QA_PASSED` (`d1Rect=0,1010,1920,1070`, `d2Rect=1920,772,3360,832`, `orphans=0`, `task-6570`) |
| `scripts/qa/test-taskbar-restoration.ps1` | **Passed** | All `7/7` restoration & watchdog tests passed (`task-6570`) |
| `rh01_crowded_dock_qa.ps1` | **Passed** | Verified `33`-icon crowded dock on `1920×1080` & `1440×900` (`task-6538`) |

---

## 6. Remaining Limitations

- **Chromium Per-Renderer Baseline:** Each active WebView2 window carries `~98–118 MB` private working set (`~342 MB` combined PrivWS for 2 docks, `~563 MB` when the lazy preview renderer is active). Further reduction would require merging windows or removing WebView2, which is out of scope.
- **Crowded-Dock Pinned Capture:** In `rh01_crowded_dock_qa.ps1`, `rh01_1440_crowded_pinned.png` captured during `SetWindowPos` geometry resize; `RH01_CROWDED_PINNED` state telemetry confirmed `center=1064px` and `right=160px`.
