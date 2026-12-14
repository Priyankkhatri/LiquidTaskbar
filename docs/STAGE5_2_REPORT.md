# Stage 5.2 Verification Report

## 1. Verified Window Z-Order
- Dock HWND: `0x180B5A` (`WS_EX_TOPMOST = True`, `510,1010 899×60`).
- All 4 background test windows (`TopMost = False`) verified strictly behind the dock (`dockZ = 14..18`, `bgZ = 44..46`, `dockAboveBg = True`).

## 2. Background Text Suppression & Optical Refraction Measurements
- Dark & bright text windows directly behind the dock show complete text suppression inside the pill via the `18px` blurred opaque core.
- Vertical-line & checkerboard difference analysis (`scripts/qa/analyze-stage5.2.py`):
  - **Top Meniscus (`y=18..24`):** `corr=0.925`, `contrast_ref=212.5` → `contrast_dock=49.8` (**76.6% contrast suppression**)
  - **Bottom Meniscus (`y=68..74`):** `corr=0.923`, `contrast_ref=212.5` → `contrast_dock=52.6` (**75.2% contrast suppression**)
  - **Left Cap (`x=22..72`):** `dx=-14px` (`corr=0.865`, **61.0% suppression**)
  - **Right Area (`x=510..560`):** `dx=+10px` (`corr=0.616`, **69.5% suppression**)

## 3. Process & Capture Telemetry
- `256×24` `StretchBlt` capture (`n=30`): `avg=7621µs`, `p95=12826µs`, `max=13365µs`.
- Process (`liquid-taskbar.exe`): `WorkingSet = 36.43 MB`, `Private = 6.01 MB`, `Threads = 10`.
