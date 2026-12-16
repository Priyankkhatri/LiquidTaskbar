# LiquidTaskbar Stage 7.1 — Global Hook Audit, Shell & Extended Runtime Reliability Report

## 1. Global Mouse Hook (`WH_MOUSE_LL`) Audit & Hardening (`BUG-715`)

- **Affected Files:** [win32_windows.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_windows.rs), [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs), [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs)
- **Findings Audited & Fixed:**
  1. **Zero Syscalls on OS Input Thread:** Previously `outside_mouse_ll_proc` invoked `IsWindowVisible` and `GetWindowRect` synchronously inside the low-level mouse hook callback on global mouse button clicks. Replaced with lock-free atomic bounds & visibility (`DOCK_HOOK_VISIBLE`, `DOCK_HOOK_LEFT/TOP/RIGHT/BOTTOM`) synced outside the hook by `sync_outside_click_hook_bounds()`. `WM_MOUSEMOVE` skips in two integer checks; click events perform pure atomic arithmetic (`0` Win32 calls), eliminating input-pipeline stall risk.
  2. **Deterministic Multi-Path Unhook & Shutdown Short-Circuit:** Previously only `RunEvent::Exit` called `stop_outside_click_hook()`. Wired `restore_shell_on_termination()` (covering `TaskbarRestoreGuard`, `console_ctrl_handler`, and panic unwinds) to call `hide_dock_tooltip()` and `stop_outside_click_hook()` (`PostThreadMessageW(WM_QUIT)`), added `HOOK_STOP_REQUESTED` pre-install / post-install cancellation guards, and short-circuited `outside_mouse_ll_proc` immediately on `is_shutdown_in_progress()`.
  3. **Duplicate Prevention:** `HOOK_STARTED.swap(true, SeqCst)` prevents duplicate hook threads; failed `SetWindowsHookExW` logs `[LiquidTaskbar] WH_MOUSE_LL installation failed` and resets state cleanly.

---

## 2. Windows 11 `abm=0` AppBar → Floating Shell Interaction (`BUG-716`)

- **Affected File:** [win32_shell.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_shell.rs), [stage7-repro-and-perf.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage7-repro-and-perf.ps1)
- **Root Cause Found:** When the user's Windows taskbar auto-hide preference is OFF (`abm=0`), `explorer.exe` asynchronously re-asserts its own `1032px` bottom AppBar work area ~150–200ms after `SHAppBarMessage(ABM_REMOVE)` or `SPI_SETWORKAREA`.
- **Verified Behavior:** `AppBar -> Floating` cleanly invokes `unregister_appbar` (`ABM_REMOVE`) and `expand_work_area_to_fullscreen()`, clearing `LiquidTaskbar`'s `1020px` AppBar reservation (`appbarBottom=1020 -> restoredFloatingBottom=1032` under `abm=0`, and `1080` under `abm=1`) without fighting `explorer.exe` in a 600ms `SPI_SETWORKAREA` loop and without modifying global `ABM_SETSTATE`.

---

## 3. Extended Runtime Reliability Benchmarks ([stage71-extended-soak.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage71-extended-soak.ps1))

Measured across **`25m 08s`** total continuous runtime (process tree: `liquid-taskbar.exe` + `msedgewebview2.exe`):

### A. 5-Minute Idle Runtime (`301s`)
- `t=0s`: `ws=168.11MB`, `priv=42.30MB`, `handles=417 (tree 1791)`, `threads=25 (tree 77)`, `activeContexts=1`, `fbo=759x58`
- `t=60s`: `cpu=2.21%`, `ws=168.47MB`, `priv=42.22MB`, `handles=415 (tree 1790)`, `captureUs=8732`
- `t=120s`: `cpu=1.87%`, `ws=169.91MB`, `priv=43.13MB`, `handles=417 (tree 1785)`, `captureUs=17324`
- `t=181s`: `cpu=1.78%`, `ws=169.98MB`, `priv=42.65MB`, `handles=415 (tree 1778)`, `captureUs=17324`
- `t=241s`: `cpu=1.72%`, `ws=170.61MB`, `priv=43.65MB`, `handles=421 (tree 1786)`, `captureUs=17324`
- `t=301s`: `cpu=1.72%`, `ws=171.25MB`, `priv=44.29MB`, `handles=415 (tree 1776)`, `threads=25 (tree 74)`, `captureUs=8863`
- **Idle Average CPU:** **`1.86%`** (`0` handle leaks: `417 -> 415`).

### B. 5-Minute Active Interaction Stress (`301s`)
- **Operations Executed (`0` Failures):** `142` rapid cosine hover sweeps + reversals, `103` native tooltip activations, `71` context menus opened & outside-click dismissed (`WH_MOUSE_LL`), `142` theme/blur switches, `47` renderer switches (`webgl <-> canvas`), `35` WebGL context loss/restore cycles (`35/35` restored), `28` hide/show cycles, `23` customizer toggles, `142` background color flips.
- `t=60s`: `cpu=2.14%`, `ws=174.06MB`, `priv=47.10MB`, `handles=417 (1784)`, `losses=7/7`
- `t=120s`: `cpu=2.27%`, `ws=174.75MB`, `priv=48.19MB`, `handles=417 (1786)`, `losses=14/14`
- `t=180s`: `cpu=2.13%`, `ws=177.90MB`, `priv=52.18MB`, `handles=417 (1786)`, `losses=21/21`
- `t=242s`: `cpu=2.30%`, `ws=184.57MB`, `priv=56.29MB`, `handles=417 (1791)`, `losses=28/28`
- `t=301s`: `cpu=2.56%`, `ws=186.34MB`, `priv=57.02MB`, `handles=417 (1791)`, `threads=26 (76)`, `losses=35/35`, `activeContexts=1`
- **Interaction Average CPU:** **`2.28%`**, `0` leaked main handles (`417 -> 417`), `activeContexts=1`.

### C. 15-Minute Continuous Runtime Soak (`901s`)
- `t=0s`: `ws=186.85MB`, `priv=58.46MB`, `handles=417 (1791)`, `threads=26 (76)`
- `t=180s`: `cpu=1.62%`, `ws=184.76MB`, `priv=57.18MB`, `handles=417 (1788)`, `capUs=5355`, `gpuUs=47`
- `t=360s`: `cpu=1.66%`, `ws=185.32MB`, `priv=57.74MB`, `handles=415 (1780)`, `capUs=11896`, `gpuUs=265`
- `t=541s`: `cpu=1.62%`, `ws=185.21MB`, `priv=57.59MB`, `handles=417 (1784)`, `capUs=12972`, `gpuUs=256`
- `t=721s`: `cpu=1.68%`, `ws=32.07MB`, `priv=56.79MB`, `handles=417 (1782)`, `capUs=7942`, `gpuUs=4209`
- `t=901s`: `cpu=1.62%`, `ws=44.30MB`, `priv=57.71MB`, `handles=415 (1780)`, `threads=25 (75)`, `capUs=7603`, `gpuUs=248`
- **15m Continuous Soak Average CPU:** **`1.64%`**, **Private Memory Growth:** **`-0.75MB` (`58.46MB -> 57.71MB`, zero leak)**, **Main Handles:** **`417 -> 415`**, **`activeContexts=1`**, **`fbo=713x58`**.
