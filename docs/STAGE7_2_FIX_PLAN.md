# LiquidTaskbar Stage 7.2 — Prioritized Fix Plan & Risk Assessment

## Priority Order

| Order | Bug ID | Severity | Change Summary | Files Touched | Status / Verification |
| --- | --- | --- | --- | --- | --- |
| 1 | `BUG-720` | P1 High | Primary anchor `MonitorFromPoint(0,0)`, display/DPI + Explorer restart resync, AppBar guard before `orig` capture, watchdog `clamp_work_area` | `win32_shell.rs`, `taskbar_watchdog.rs`, `lib.rs` | Fixed; unit-tested (`cargo test`: `34/34`); live Explorer crash/sleep/mixed-DPI untested |
| 2 | `BUG-721` | P1 High | Reset tooltip state on `!shouldShowDock \|\| isFullscreen` & `blur`; DPI-scale tooltip font/padding; `WM_DESTROY` cleanup | `App.tsx`, `win32_windows.rs` | Fixed; `postReturnSameButtonTips=1` verified live pre-`BUG-727` (`task-2581`); HiDPI unit-tested |
| 3 | `BUG-722` | P1 High | Sync live `nativeTaskbarHidden` in `DockEnvironment` & `get_watchdog_status`/`set_native_taskbar_hidden`; elevate Safe Mode margin `+54px` | `App.tsx`, `lib.rs` | Fixed & verified live post-final edit (`dockRect=(602,956,1317,1016)`, `clearancePx=16`) |
| 4 | `BUG-723` | P2 Medium | Raise `ctxMenu` headroom `+172px`; UWP `effective_hwnd == ctx.fg_hwnd` active check | `App.tsx`, `win32_windows.rs` | Fixed; unit-tested (`uwp_active_matches_frame_or_core_child_and_tooltip_scales_dpi`) |
| 5 | `BUG-724` | P2 Medium | Acquire `Local\\LiquidTaskbarSingleInstanceMutex` before Tauri setup (`ERROR_ALREADY_EXISTS` clean exit) | `lib.rs` | Fixed & verified live pre-`BUG-727` (`secondExited=True exitCode=0 liveMainCount=1`) |
| 6 | `BUG-725` | P2 Medium | Add `forceInitFailure` to `LiquidGlassSurface.tsx` sampling effect deps | `LiquidGlassSurface.tsx` | Fixed & code-verified (`npm run check`) |
| 7 | `BUG-726` | P3 Low | Keep `width: "100%"` in `appbar` mode even with Studio open | `App.tsx` | Fixed & code-verified (`npm run check`) |
| 8 | `BUG-727` | P0 Critical | Enable `custom-protocol` in `Cargo.toml` + `build-release.ps1`; sync initial hide state via `get_watchdog_status` on mount | `Cargo.toml`, `build-release.ps1`, `App.tsx` | Fixed & verified live post-final edit (`http://tauri.localhost/`, `smoke-release`, `10/10` fail-closed, `7/7` recovery) |

## Guardrails
- No changes to Stage 7.1 calibrated optical Acrylic uniforms (`blurAmount`, `zRadius`, `veilAlpha`) or `1.16x` hover spring physics.
- Preserve user's `ABM_SETSTATE` and `localStorage` preferences.
- All fixes must pass `npm run check`, `cargo test`, `--release` packaging, watchdog failure-injection, dual-monitor regression, and a fresh post-edit **25-minute extended soak** (`5m` idle + `5m` interaction + `15m` soak).
