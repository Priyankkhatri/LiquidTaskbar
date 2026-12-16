# LiquidTaskbar Stage 7.0 — Verification, Build & Performance Results

All automated checks below were executed cleanly **after** the final source code edit on `DISPLAY1` (`1920×1080`, Windows 11).

---

## 1. Frontend & Node Unit Checks (`npm run check`)

- `tsc --noEmit`: **PASS** (0 errors)
- `vite build`: **PASS** (`dist/index.html 0.39 kB`, `dist/assets/index-CIE7KKGa.css 7.41 kB`, `dist/assets/index-BwsJG6Yg.js 434.53 kB` in `612ms` / `326ms`)
- `npm run test:lut`: **PASS** (`lensLut unit test passed (256x24, center identity, edge inward shift verified)`)
- `npm run test:webgl`: **PASS** (`WebGL shader & dock config unit test passed (6 smoothstep bounds valid, edge/bevel continuity verified)`)
- `npm run test:migration`: **PASS** (`Theme defaults, Acrylic migration & schema sanitization test passed (8/8 cases verified)`)

---

## 2. Rust Unit Tests & Builds

- `cargo test`: **28 passed; 0 failed; 0 ignored** (finished in `0.81s` test execution / `6.62s` build)
- `cargo build --bins`: **PASS** (finished in `3.07s`)
- `.\build-release.ps1` (`cargo build --release --bins` + `scripts/package-portable.ps1`): **PASS** (finished in `32.80s`; zero Rust `dead_code` warnings)
  - Staged directory: `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64`
  - Archive: `D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64.zip` (`6,194,325` bytes)
  - Included files: `liquid-taskbar.exe` (`21,589,033` bytes), `taskbar-watchdog.exe` (`1,282,188` bytes), `WebView2Loader.dll` (`160,880` bytes), `resources/` (`icon.ico`, `icon.png`, `tauri.conf.json`), `README.md`, `THIRD_PARTY_LICENSES.md`, `WATCHDOG_ARCHITECTURE.md`

---

## 3. Live Stage 7 Runtime QA & Stress / Soak Benchmarks (`stage7-repro-and-perf.ps1`)

- **Idle (3s):** `cpu=2.48%`, `ws=158.11MB`, `priv=41.82MB`, `threads=27`, `handles=396`, `wvProcs=1`
- **Continuous Hover Sweep (3s):** `cpu=1.51%`, `mainWs=37.32MB`, `threads=27` (vs pre-fix baseline idle `1.41%` / hover `1.77%`)
- **`BUG-706` Outside-Click Context Menu Dismissal:** `openedItems=2`, `stillOpenAfterOutsideClick=0`, `passed=True`
- **`BUG-704` AppBar → Floating Work-Area Restoration:** `appbarBottom=1020 -> restoredFloatingBottom=1080` (`expected=1080`)
- **`BUG-704` Top-Edge Positioning & Auto-Hide:** `topY=10`, `autoHid=True`, `peekedOnTopEdge=True`
- **Stress Matrix (`12×` Hide/Show, `12×` Theme Switch, `8×` WebGL Context Loss/Restore):**
  - `activeContexts=1`, `losses=8`, `restores=8`, `ws=163.4MB`, `priv=42.63MB`, `threads=29`, `handles=415`
- **30-Second Continuous Runtime Soak:**
  - `t=0s`: `ws=163.62MB`, `priv=42.97MB`, `handles=415`
  - `t=15s`: `ws=163.89MB`, `priv=42.75MB`, `handles=415`
  - `t=30s`: `ws=164.27MB`, `priv=41.89MB`, `handles=414`, `threads=26`, `cpu=1.49%`
  - WebGL timing sample: `submit=0us`, `gpu=52us`, `capture=7440us`
  - Result: **`STAGE7_AUDIT_COMPLETE`** (zero private memory growth, zero handle leaks)

---

## 4. Interactive Functional Regression Matrix (`test-stage6.3-regression.ps1`)

- Active display: `\\.\DISPLAY1` (`1920×1080`), single-monitor session (`Secondary Monitor Count=0`)
- Watchdog alive: `True` (`PID=28428`, `WS=6.41MB`)
- WebGL loss/restore & Canvas fallback: `baseCreations=2`, `lossLost=True`, `restLost=False`, `restCreations=2`, `canvasMode=canvas`
- Hide/Show + Theme switch: `visHidden=False`, `visShown=True`
- Capture exclusion affinity: `excluded=17` (`0x11`), `none=0`
- Fullscreen auto-hide & exit restore: `fgMatch=True`, `bounds=1920x1080`, `hiddenDuringFullscreen=True`, `restoredAfterExit=True` (`112ms`)
- Hover sweep dock geometry stability: `before=715x60`, `after=715x60`
- UIA controls & actions: `33` nodes, Context Menu (`Pin to Dock, Minimize Window, Close Window`, `nodeDelta=5`), App Activation (`activated=True`), Media & Volume interactive clicks (`mediaClicked=True`, `volToggledAndRestored=True`)
- Result: **`STAGE63_REGRESSION_PASSED`**

---

## 5. Portable Release & Watchdog Failure-Injection Verification

1. **`.\scripts\qa\smoke-release.ps1`:** **`RELEASE_SMOKE_PASSED`**
   - Staged clean shutdown: `exitCode=0`, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`, `orphans=0`
   - Staged `TerminateProcess` recovery: `recovered=True`, `elapsedMs=143`, `trayRestored=True`, `workArea=0,0,1920,1080`, `abm=1`
2. **`.\scripts\qa\test-watchdog-failclosed.ps1`:** **`ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED`**
   - All 10 cases passed (`modals=0`), including missing executable, PE32+ signature/machine rejection, immediate exit before ready, readiness handshake timeout, mismatched inherited handle PID fallback to `OpenProcess`, `OpenProcess` failure, staged `TerminateProcess` recovery (`elapsedMs=120`), watchdog kill/respawn, and `WM_CLOSE` (`orphans=0`).
3. **`.\scripts\qa\test-watchdog-recovery.ps1`:** **`ALL_WATCHDOG_RECOVERY_TESTS_PASSED`**
   - All 7 recovery cases passed (`TerminateProcess`, watchdog respawn, normal exit, missing-PID safe exit, helper startup safe-mode, panic/unwind, `taskkill /F`) with `trayVisible=True`, `workArea=0,0,1920,1080`, `abmState=1`, and `orphans=0`.

---

## 6. Runtime Screenshots

- Bottom-edge WebGL Acrylic dock: [stage7-bottom-acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7/stage7-bottom-acrylic.png)
- Top-edge WebGL Acrylic dock (`BUG-704` non-self-capturing strip verified): [stage7-top-edge-acrylic.png](file:///D:/LiquidTaskbar/artifacts/stage7/stage7-top-edge-acrylic.png)

---

## 7. Hardware & Test-Scope Limitations

- **Secondary Monitor (`DISPLAY6`, `1440×900`):** Physically disconnected during this test session (`Secondary Monitor Count=0`); secondary-monitor runtime behavior could not be executed live (cross-monitor fullscreen comparison and negative-coordinate sample-rect clamping were verified via Rust unit tests).
- **Long-Duration Soak & OS Power/Shell Events:** Automated continuous soak ran for **30 seconds** after stress cycles (`priv` stayed flat/decreased `42.97MB -> 41.89MB`, handles `415 -> 414`); 5-minute / 15-minute unattended soaks, OS sleep/resume, logoff/shutdown, and live Explorer restarts were not executed during this Stage 7 run.
- **GitHub Push:** Intentionally skipped (`Rule 15`: local changes preserved without pushing).
