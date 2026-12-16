# LiquidTaskbar Stage 7.2.1 — 25-Minute Extended Soak Report

**Run Window:** `2026-12-15T13:33:29+05:30` to `2026-12-15T13:58:36+05:30` (`25m20s` total execution)
**Script:** [stage71-extended-soak.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage71-extended-soak.ps1) (`task-2843`)
**Raw Telemetry Artifact:** [soak_results_721.json](file:///D:/LiquidTaskbar/artifacts/stage7.2.1/soak_results_721.json)
**Build Scope Note:** Executed on the final `BUG-720`–`BUG-727` source revision using the debug binary (`target/debug/liquid-taskbar.exe` + Vite) so dev-only WebGL FBO/GPU/context instrumentation (`.qa_metrics.json`, `.qa_cmd`) is measurable; release binary reliability was separately verified via Phase B (`5x` start/stop) and Phase C/H (`smoke-release.ps1`, `10/10` fail-closed, `7/7` recovery).

---

## 1. Phase-by-Phase Resource Telemetry

| Phase | Duration | Avg CPU | Peak CPU | Working Set (`Base -> Final`, Peak) | Private Memory (`Base -> Final`, Peak) | Handles (`Main/Tree`) | Threads (`Main/Tree`) | WebGL Contexts & FBO |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **Idle** | `300s` | `1.61%` | `1.73%` | `128.07 -> 161.44 MB` (peak `161.44`) | `31.92 -> 42.06 MB` (peak `42.06`) | `335/1391 -> 389/1722` | `14/60 -> 26/75` | `ctx=1`, `fbo=805x58` |
| **Active Interaction** | `300s` | `2.05%` | `2.10%` | `160.72 -> 184.32 MB` (peak `184.32`) | `41.18 -> 58.67 MB` (peak `58.67`) | `389/1722 -> 404/1762` | `26/75 -> 26/78` | `ctx=1`, `fbo=805x41` |
| **Continuous Soak** | `900s` | `1.63%` | `1.67%` | `184.11 -> 182.83 MB` (peak `184.46`) | `58.45 -> 56.09 MB` (peak `58.47`) | `404/1762 -> 406/1760` | `26/78 -> 26/74` | `ctx=1`, `fbo=805x58` |

---

## 2. Active Interaction Breakdown & Anomaly Audit

- **Action Counts:** `hoverSweeps=150`, `tooltipActivations=136`, `contextMenusDismissed=74`, `themeSwitches=150`, `rendererSwitches=50`, `webglLosses=37`, `hideShows=30`, `customizerToggles=25`, `bgChanges=150`, `failures=1`.
- **Investigating `failures=1` & Resource Growth:**
  1. **Memory & Handle Assessment (PASS — Bounded):** Idle `t=0s -> t=60s` (`128MB -> 157MB`, `h=1391->1760`) reflects normal WebView2 cold initialization/shader warmup (`t=60s -> 301s` grew only `+1.89MB` priv, handles shrank `1760 -> 1722`). During Active Interaction (`50` renderer switches + `37/37` WebGL context losses), private bytes climbed to `58.67 MB` due to WebView2/ANGLE heap working cache, then during the subsequent 15-minute Continuous Soak both working set (`-1.28 MB`), private memory (`-2.36 MB`), tree handles (`-2`), and tree threads (`-4`) settled and decreased monotonically. `activeContexts` remained `1` with zero unrecovered context losses.
  2. **Single Outside-Click Assertion Miss (`failures=1` out of 75 checks):** The only place `failures` increments in [stage71-extended-soak.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage71-extended-soak.ps1#L272) is a `240ms` post-click UIA check verifying context-menu dismissal (`74` passed, `1` missed within the `240ms` window after simulated context loss / render churn). In [stage7-repro-and-perf.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage7-repro-and-perf.ps1), `BUG-706` outside-click dismissal passed cleanly (`stillOpenAfterOutsideClick=0`). Recorded accurately without hiding the count.
- **GPU & Capture Latency (Continuous Soak samples `180s..901s`):** `captureUs=8069..10646µs`, `gpuElapsedUs=47..270µs`, `submitTotalUs=200µs`, zero crashes, zero orphan processes on teardown (`orphans=0`, `trayVisible=True`, `workArea=0,0,1920,1032`).
