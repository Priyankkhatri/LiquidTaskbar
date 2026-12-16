# LiquidTaskbar Stage 7.2.1 — Multi-Monitor & Display Recovery Report

**Test Script:** [stage721-interactive-multimon.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage721-interactive-multimon.ps1) (`task-2784`) & [test-stage6.3-regression.ps1](file:///D:/LiquidTaskbar/scripts/qa/test-stage6.3-regression.ps1) (`task-2750`)

---

## 1. Connected Hardware Topology (Phase A Baseline)

- **Primary Display (`\\.\DISPLAY1`):** `rect=(0,0,1920,1080)`, `size=1920x1080`, `workArea=0,0,1920x1032`, `dpi=96x96`.
- **Secondary Display (`\\.\DISPLAY6`):** `rect=(1920,-58,3360,842)`, `size=1440x900` (negative virtual Y coordinate `-58`), `workArea=1920,-58,1440x852`, `dpi=96x96`.

---

## 2. Multi-Monitor Test Matrix

| Scenario | Status | Measured Evidence |
| --- | --- | --- |
| Primary & secondary taskbars independence | **PASS** | `Shell_TrayWnd` hidden cleanly during primary dock run & restored on exit; `Shell_SecondaryTrayWnd` on `DISPLAY6` remained `VISIBLE=True` throughout (`secTrayBefore=True`, `secTrayAfter=True`) |
| Negative-coordinate & primary dock bounds | **PASS** | Primary dock anchored inside `(0,0,1920,1080)` without drifting onto negative-Y `DISPLAY6` (`1920,-58`) |
| Tooltip monitor confinement | **PASS** | All `12/12` `top`/`bottom` tooltips constrained cleanly to `DISPLAY1` bounds (`mon=True`, `clear=True`, zero drift to negative-Y `DISPLAY6`) |
| Independent fullscreen isolation (`DISPLAY6` vs `DISPLAY1`) | **PASS** | Foreground borderless fullscreen `Form` at `(1920,-58,1440x900)` kept primary dock visible (`dockVisOnDISPLAY6Fullscreen=True`); moving fullscreen foreground `Form` to `(0,0,1920,1080)` auto-hid primary dock (`dockVisOnDISPLAY1Fullscreen=False`) and restored after exit (`dockRestoredAfterExit=True`) |
| Live resolution change & restoration (`DISPLAY6`) | **PASS** | `DISPLAY6` `1440x900@60 -> 1280x720@60 -> 1440x900@60` (`chg6=0`, `chg6Back=0`, primary dock remained alive) |
| Live resolution change & restoration (`DISPLAY1`) | **PASS** | `DISPLAY1` `1920x1080@144 -> 1600x900@144 -> 1920x1080@144` (`chg1=0`, `chg1Back=0`): `preBottom=1070 -> during1600x900Bottom=890 -> restored1080Bottom=1070`, `appAlive=True` (verifies `BUG-720` `reposition_dock_if_display_changed` live) |
| Mixed-DPI scaling (`!= 96 DPI` across monitors) | **NOT TESTED** | Both connected physical monitors report `96x96` DPI in Phase A; mixed-DPI runtime hardware mismatch not present on test machine (tooltip DPI metric scaling remains covered by Rust unit test `uwp_active_matches_frame_or_core_child_and_tooltip_scales_dpi`) |
| Live `explorer.exe` crash/restart & OS sleep/resume | **NOT TESTED** | Controlled `Shell_TrayWnd` HWND resync & watchdog clamp covered in `cargo test` (`primary_monitor_origin_rect_is_valid_and_env_change_triggers_resync`, `watchdog_clamps_shrunk_work_area`); destructive live Explorer process kill and OS sleep/resume transitions not executed |
