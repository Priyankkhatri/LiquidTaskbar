# Visual & Hover Physics QA Guide

## Hover Physics Targets
- **Layout:** Fixed `baseSize × baseSize` (`flex-shrink: 0`) on `.dock-item-wrapper` and `.dock-icon-btn` — zero sibling displacement.
- **Scale & Lift:** `1.16x` peak scale, `-3px` vertical lift (`transformOrigin: "center bottom"`), cosine falloff over `108px`.
- **Spring:** Overdamped (`mass: 0.45, stiffness: 420, damping: 38`) — zero overshoot.

## Checklist
1. Idle state, first/middle/last icon hover, between-icon hover.
2. Rapid sweep & abrupt direction reversal.
3. Leaving dock mid-animation.
4. Dark vs. bright desktop backgrounds (adaptive `avgLuma` ink).
5. Fullscreen auto-hide (`F11`) and `Shell_SecondaryTrayWnd` preservation on `DISPLAY6`.
6. Stage 5.1 material matrix (`scripts/qa/capture-stage5.1.ps1`): pure black, pure white, red/cyan gradient, high-contrast colour blocks, dark app with text, bright app with text.
7. Stage 5.2 Z-order & displacement verification (`scripts/qa/capture-stage5.2.ps1` + `scripts/qa/analyze-stage5.2.py`): confirm `dockAboveBg = True` (`TopMost = False` test window) and measure meniscus contrast suppression + edge displacement.
8. Stage 5.3 production-path optical QA (`scripts/qa/validate-lens-lut.mjs`, `scripts/qa/capture-stage5.3.ps1`, `scripts/qa/analyze-stage5.3.py`, `scripts/qa/measure-stage5.3-perf.ps1`, `scripts/qa/measure-canvas-draw.ps1`): validate LUT bounds/symmetry, freeze genuine `256×24` production pixels under `WDA_EXCLUDEFROMCAPTURE` before debug reveal (`WDA_NONE`), measure 5-zone horizontal/vertical displacement, and log CPU/GPU/Canvas draw latency.
9. Stage 6 WebGL shader QA (`scripts/qa/test-webgl-config.mjs`, `scripts/qa/experiment-stage6-resolutions.ps1`, `scripts/qa/verify-stage6-shader.ps1`, `scripts/qa/capture-stage6.ps1`, `scripts/qa/analyze-stage6.py`): benchmark `256×24` / `512×48` / `768×60`, validate GLSL shader optical displacement, and run 10-scenario side-by-side Canvas vs WebGL comparisons (requires active unlocked desktop session).
10. Stage 6.1 calibration & unlocked runtime QA (`scripts/qa/test-stage6.1-veil-blur.ps1`, `scripts/qa/test-stage6.1-reliability.ps1`, `scripts/qa/capture-stage6.1-matrix.ps1`, `scripts/qa/analyze-stage6.1.py`, `scripts/qa/measure-stage6.1-gpu.ps1`): compare veil levels (`0.10–0.28`), verify distinct `none`/`acrylic`/`blur` diffusion, verify `EXT_disjoint_timer_query` GPU time vs driver submit time, audit `WEBGL_lose_context` recovery & hide/show/resize invariance, and run the full unlocked 10-scenario matrix.
11. Stage 6.2 final calibration & shell safety (`scripts/qa/test-theme-migration.mjs`, `scripts/qa/capture-stage6.2-matrix.ps1`, `scripts/qa/analyze-stage6.2.py`, `cargo test native_taskbar_visibility_preserves_windows_autohide_state`): verify 4/4 safe Acrylic migration paths, verify `Shell_TrayWnd` `ABM_GETSTATE` is unchanged, check pure-black monochrome foreground legibility, and compare `Canvas` vs `WebGL Acrylic` vs `WebGL None` across 10 scenarios.
12. Stage 6.3 crash recovery, text-edge suppression & release readiness (`scripts/qa/test-watchdog-recovery.ps1`, `scripts/qa/capture-stage6.3-readability.ps1`, `scripts/qa/analyze-stage6.3-readability.py`, `scripts/qa/test-theme-migration.mjs`, `scripts/qa/test-stage6.3-regression.ps1`, `scripts/qa/smoke-release.ps1`): verify out-of-process `taskbar-watchdog.exe` recovery across all 7 cases (`TerminateProcess`, mid-run watchdog respawn, `WM_CLOSE`, dead-PID, helper startup failure, main-thread `panic!` unwind, and `taskkill /F`); quantify controlled uniform-color (`teal-text`/`coral-text`/`teal-solid`) and app-text local gradient suppression (`80.3%–86.7%`) separately from chroma retention (`100.9%–107.6%`); verify 6/6 theme migration invariants; run live `DISPLAY1` regression (`123ms` fullscreen wake, context menu, activation, media/volume toggle); and smoke-test `--release` binaries.
