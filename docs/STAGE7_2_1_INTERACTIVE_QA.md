# LiquidTaskbar Stage 7.2.1 — Interactive UI & Renderer QA Report

Executed on the unlocked Windows desktop (`LOGON_UI_COUNT=0`) against the final `BUG-720`–`BUG-727` source revision.

---

## 1. Core Regression & Probe Scripts (Phase D)

| Script | Status | Measured Results |
| --- | --- | --- |
| [stage72-repro-probes.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage72-repro-probes.ps1) (`task-2750`) | **PASS** | `PROBE_723_20x_Switch`: `mode=webgl webglFallback=False creations=2 disposals=1 active=1 losses=0`; `PROBE_721_Tooltip_After_Hide`: `preTips=0 duringHideTips=0 postReturnSameButtonTips=1` |
| [stage7-repro-and-perf.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage7-repro-and-perf.ps1) (`task-2750`) | **PASS** | `STAGE7_AUDIT_COMPLETE`: `Idle=1.24%`, `HoverSweep=1.97%`, `BUG-706 outsideClick passed=True`, `BUG-704 appbarBottom=1020 -> restoredFloatingBottom=1032`, `12x` HideShow / `12x` Theme / `8x` WebGLLoss (`activeContexts=1`, `losses=8`, `restores=8`), `30s` `cpu=1.52% WebGL=(submit=100us gpu=48us capture=9560us)` |
| [test-stage6.3-regression.ps1](file:///D:/LiquidTaskbar/scripts/qa/test-stage6.3-regression.ps1) (`task-2750`) | **PASS** | `STAGE63_REGRESSION_PASSED`: `DISPLAY1` + `DISPLAY6` active (`Shell_SecondaryTrayWnd=True`), `Watchdog Alive`, `excluded=17 none=0`, fullscreen restored in `125ms`, hover rect `761x60 -> 761x60`, `35` UIA nodes, context menu `nodeDelta=5`, `activated=True`, `mediaClicked=True volToggledAndRestored=True` |
| [stage71-after-verify.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage71-after-verify.ps1) (`task-2766`) | **PASS** | Fixed transient null-trim race on `.qa_ready` read in QA script lines 164/171; completed `STAGE71_AFTER_COMPLETE`, `Tooltip after exit count=0` |

---

## 2. Extended Interactive Behavior Verification ([stage721-interactive-multimon.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage721-interactive-multimon.ps1), `task-2784`)

| Area | Status | Observed Evidence |
| --- | --- | --- |
| Full icon hover sweep, reversal, cursor exit & 5x rapid hide/show | **PASS** | `hoveredBtns=17`, `rectBefore=807x60 -> rectAfter=807x60`, `rapid5xRestored=True` |
| Customizer open/close (5x), presets, blur modes, edge & mode switching | **PASS** | `openClose5x=490->60 (x5)`, `topAppbarRect=0,0,1920x68`; `bottom` floating height-48 probe immediately after `appbar->floating` saw transient AppBar broadcast lag before `650ms` settled, then `bottom` floating settled cleanly prior to bottom tooltip checks |
| Tooltips (`bottom` edge, `top` edge, tray, apps, Customizer open) | **PASS** | **12/12** (`Start Menu`, `Volume:`, `Battery:`, `Notifications`, `Customize Liquid Glass`, `Play / Pause` on both `bottom` and `top`: `cnt=1`, `mon=True`, `clear=True`) + `custOpenBatteryTips=1` |
| Media & Tray interactions | **PASS** | `Previous Track`, `Play / Pause`, `Next Track` (`invoked=3/3`); `test-stage6.3-regression` confirmed `volToggledAndRestored=True` and context menu items (`Pin to Dock, Minimize Window, Close Window`) |
| Settings persistence across restart (`localStorage`) | **PASS** | Wrote `cornerRadius=19`, cleanly exited & restarted dock; verified persisted `cornerRadius=19` on restart, then restored `30` |

---

## 3. Phase F — 30-Cycle Renderer Stress & Visual Captures ([stage721-renderer-stress.ps1](file:///D:/LiquidTaskbar/scripts/qa/stage721-renderer-stress.ps1), `task-2835`)

- **Cycle Sequence:** 30 cycles of `Canvas -> WebGL Acrylic -> WebGL None -> WebGL Blur -> Canvas` (`cycles30Ms=27821`).
- **Telemetry:** `maxCtx=1`, `badFrames=0`, `fboRange=805..805`, `endActive=1`, `creations=64`, `disposals=63`, `consoleErrors=[]` -> **PASS**.
- **Recovery & Active Mutation Matrix:**
  - WebGL context loss/restore: `lostLosses=1`, `restRestores=1`, `restActive=1` -> **PASS**.
  - Customizer open + height resize (`68 -> 52 -> 60`) + theme switching + renderer switching: `postCustActive=1`, `postCustFbo=753x29` -> **PASS**.
- **6-Background Production Visual Captures (`24` PNGs + `512x48` raw strips in [artifacts/stage7.2.1/phase-f](file:///D:/LiquidTaskbar/artifacts/stage7.2.1/phase-f)):**
  - Inspected `black_webgl.png`, `white_webgl.png`, `gradient_webgl.png`, `darktext_webgl.png`, `brighttext_webgl.png`, `checker_webgl.png`, `checker_canvas.png`.
  - Observed crisp adaptive dark/light ink, zero vertical streaking, curved edge/meniscus refraction, and diffused central text suppression across all 6 backgrounds -> **PASS**.
