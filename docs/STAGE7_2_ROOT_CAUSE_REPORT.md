# LiquidTaskbar Stage 7.2 — Root-Cause Technical Report

## 1. Confirmed & High-Confidence Technical Analyses

### `BUG-721`: Tooltip Ref Ghost Lock After Window Hide (`App.tsx` + `win32_windows.rs`)
- **Observed Evidence:** Live probe (`stage72-repro-probes.ps1`) measured `preTips=1 -> duringHideTips=0 -> postReturnSameButtonTips=0`.
- **Mechanism:** `App.tsx` tracks the hovered `[data-tooltip]` DOM node in `tooltipTargetRef.current` to debounce `380ms` vs `40ms` transitions. When `shouldShowDock` flips `false` (`isFullscreen = true` or `autoHide`), Rust hides the HWND via `set_dock_visible(false)` -> `hide_dock_tooltip()`. Because the pointer never fires React's `onMouseLeave`, `tooltipTargetRef.current` stays non-null. On un-hide, `onMouseOver` compares `if (el === tooltipTargetRef.current) return;`, silently discarding re-entry on that button.
- **Native DPI & Teardown Gap:** `tooltip_wnd_proc` creates `-14`px Segoe UI regardless of `GetDpiForWindow(hwnd)`, and `WM_CLOSE` relies on thread `WM_QUIT` rather than resetting `TOOLTIP_HWND` and posting quit inside `WM_DESTROY`.

### `BUG-720`: Primary Monitor Anchor, Unclamped Watchdog Work Area, Display Resync & Explorer Restart
- **Mechanism:**
  1. On Windows, `(0, 0)` in virtual screen coordinates is always the top-left of the primary display. Using `MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY)` queries the monitor overlapping the dock's *previous* rect — if the primary monitor changes, `hwnd` computes its center using secondary monitor metrics.
  2. `win32_shell.rs` clamps `SAVED_WORK_AREA` against the target monitor (`clamp_work_area_to_monitor`), whereas `taskbar_watchdog.rs` calls `SPI_SETWORKAREA` directly with the `--work-area` snapshot captured at startup.
  3. Switching `dockMode: "appbar"` before calling `set_native_taskbar_visible(false)` lets `get_or_capture_work_area()` snapshot `liquid-taskbar`'s own `1020px` AppBar work area.
  4. When `explorer.exe` restarts, Windows clears registered AppBars and assigns a new `Shell_TrayWnd` HWND, leaving `APPBAR_REGISTERED` stale (`true`). Caching last layout parameters (`DockLayoutParams`) allows both resolution/DPI shifts and Explorer restarts to re-sync deterministically.

### `BUG-722`: Fail-Closed Safe Mode Visual Overlap
- **Mechanism:** When `ensure_watchdog_started()` fails (missing or corrupt `taskbar-watchdog.exe`), `set_native_taskbar_visible(false)` safely refuses to hide `Shell_TrayWnd`, keeping `nativeTaskbarHidden = false`. `App.tsx` previously read only user setting `theme.hideNativeTaskbar` when choosing `marginBottom`, docking right over Windows' visible native taskbar instead of elevating by `+54px`.

### `BUG-723`, `BUG-724`, `BUG-725`, `BUG-726`, `BUG-727`
- **`BUG-723`:** Tight `+130px` context menu window height (`dockHeight + 10` offset leaves `~11px` margin before clipping) + missing `effective_hwnd == ctx.fg_hwnd` UWP active check.
- **`BUG-724`:** Absence of `Local\\LiquidTaskbarSingleInstanceMutex` permits duplicate shells and watchdog races on accidental double launch.
- **`BUG-725`:** Missing `forceInitFailure` dependency in `LiquidGlassSurface.tsx` capture interval effect.
- **`BUG-726`:** Narrowing `.liquid-dock` CSS width when opening Studio inside `appbar` mode.
- **`BUG-727` (P0 Discovered During Live Safe-Mode QA):** `src-tauri/Cargo.toml` lacked `custom-protocol = ["tauri/custom-protocol"]` and `build-release.ps1` invoked `cargo build --release --bins` without `--features custom-protocol`, leaving `cfg(dev)` enabled in `tauri-build 2.8.1`. Portable `liquid-taskbar.exe` therefore loaded `http://localhost:1420/` instead of embedded `../dist`. Once `custom-protocol` was enabled so React mounted in release builds, `App.tsx`'s initial `[theme.hideNativeTaskbar]` effect also redundantly re-called `set_native_taskbar_hidden(true)` against `setup()`, racing `test-watchdog-failclosed.ps1` Case 4 (`wd=1`); resolved by polling `get_watchdog_status` on mount when `theme.hideNativeTaskbar` is `true`.

---

## 2. Areas Audited With Zero Defects Found
- **WebGL Context Switch Recycling (`PROBE_723`):** 20 consecutive `canvas <-> webgl` unmount/remount toggles (`42` creations, `41` disposals, `active=1`, `0` lost contexts) without triggering fallback or leaking contexts (`task-2581`).
- **Icon Cache (`win32_windows.rs`):** Transient `None` misses are not cached, dead `hwnd:*` keys prune per poll, map bounded at `256`.
- **`localStorage` Persistence (`usePersistentState.ts`, `themeMigration.ts`):** `8/8` schema/malformed checks preserve sibling user preferences (`npm run check`).
- **`WH_MOUSE_LL` Callback (`win32_windows.rs`):** `0` syscalls inside hook proc, `2` integer checks on mouse move, lock-free atomics synced externally.
- **Stage 7.1 Optical Calibration (`task-2581`):** `STAGE71_AFTER_COMPLETE` and zero-streak/readability invariants remained intact.

---

## 3. Recommended Stage 7.3 Priorities
1. Implement true multi-monitor secondary dock instance for `DISPLAY6` (`1440×900`) while keeping `Shell_SecondaryTrayWnd` independent until ready.
2. Perform controlled live verification of `explorer.exe` process kill/restart, physical display resolution change, physical sleep/resume, and physical mixed-DPI (`!= 96 DPI`) transitions on unlocked hardware.
3. Re-run `stage72-repro-probes.ps1`, `stage7-repro-and-perf.ps1`, `test-stage6.3-regression.ps1`, and `stage71-extended-soak.ps1` once the Windows desktop session is unlocked so interactive desktop checks also sit strictly after `BUG-727`.
