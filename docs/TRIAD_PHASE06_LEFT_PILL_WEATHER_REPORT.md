# LiquidTaskbar 2.0 — TRIAD Phase 06: Left Pill Liquid Drop & Opt-in Weather Report

**Date:** 2026-12-18  
**Scope:** Independent Left Pill Liquid Drop animation (`useLeftPillDrop.ts`) and opt-in Open-Meteo weather integration (`useTriadWeather.ts`, `TriadLeftPill.tsx`, `CustomizerPanel.tsx`).  
**Preserved Unchanged:** Right Pill system controls & Liquid Drop animation, Center Dock layout/hover/appearance, glass material, WinRT SMTC media backend (`win32_media.rs`), Bug 02 preview animations, and taskbar restoration/watchdog safety.

---

## 1. Left Pill Liquid Drop Architecture & Differences from Right Pill

- **State Machine ([useLeftPillDrop.ts](file:///D:/LiquidTaskbar/src/components/triad/useLeftPillDrop.ts)):** Independent 5-state machine (`collapsed` → `hover-intent` `65ms` → `expanding` → `expanded` → `collapsing` → `collapsed`) with `150ms` leave grace (`LEAVE_GRACE_MS`), `pinnedRef` reservation for Phase 07, and `reducedMotion` `100ms` opacity fade.
- **Mirrored Direction vs Right Pill:**
  - Right Pill anchors at `bounds.x` (left/inner edge) and stretches rightward (`clipPath: inset(0 <clipRight>px 0 0)`, `pointerX = -0.85`).
  - Left Pill anchors at `bounds.x + expandedW` (right/inner edge facing Center Dock) and stretches **leftward** (`clipPath: inset(0 0 0 <clipLeft>px)`, `centerX = base.x + expandedW - w * 0.5`, `pointerX = +0.85`).
- **Native Hit-Testing:** `triadGeometry` allocates `leftMode = leftDrop.isExpandedLayout ? "expanded" : "collapsed"` (`296px` without weather, `340px` when weather is enabled) once per transition (`set_triad_hit_rects` / `SetWindowRgn`), with zero per-frame Tauri IPC and zero per-frame React state updates.

---

## 2. Opt-In Weather Integration

- **Provider Choice (Open-Meteo):** Selected `geocoding-api.open-meteo.com` + `api.open-meteo.com` because it requires **zero embedded API keys or secrets**, supports HTTPS CORS natively in WebView2, and provides `temperature_2m`, `apparent_temperature`, `relative_humidity_2m`, `wind_speed_10m`, `weather_code`, and `is_day`.
- **Location Consent & Privacy ([types.ts](file:///D:/LiquidTaskbar/src/types.ts), [themeMigration.ts](file:///D:/LiquidTaskbar/src/utils/themeMigration.ts), [CustomizerPanel.tsx](file:///D:/LiquidTaskbar/src/components/CustomizerPanel.tsx)):**
  - `weatherEnabled` defaults to `false` and `weatherLocation` defaults to `""`. Zero network requests run on startup or when disabled.
  - Users opt in via **Liquid Glass Studio → Triad Weather (Opt-In)** and enter a city manually (`Apply` + `Refresh`/`Retry` + last-updated status). No silent IP or device geolocation is performed.
- **Refresh, Caching & Failure Handling ([useTriadWeather.ts](file:///D:/LiquidTaskbar/src/components/triad/useTriadWeather.ts)):**
  - Fetches immediately on opt-in or city change, then refreshes every `20 minutes` (`8000ms` `AbortController` timeout).
  - Caches last successful `TriadWeatherSnapshot` in `localStorage` (`liquid_taskbar_weather_cache_v1`). On network/API failure, retains cached data marked `isStale: true` and surfaces the error message.
- **UI ([TriadLeftPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadLeftPill.tsx), [styles.css](file:///D:/LiquidTaskbar/src/styles.css)):**
  - When disabled: Left Pill renders only the SMTC media player with zero empty weather space.
  - When enabled: Adds a compact weather chip (`WeatherConditionIcon` + `tempC°`) alongside media (or alongside `"No media playing"` when idle) and a bounded `216px` Weather Details Popover (`resolvedName`, condition, `Feels like`, `Humidity`, `Wind`, `Updated HH:MM` / `Offline / Cached`, `Refresh`).

---

## 3. Verification Results

### Live Phase 06 QA (`triad_phase06_qa.ps1`)
- **Stationary Center Dock:** `collapsed=326`, `expanded=326` (`0px` shift).
- **Left Pill Liquid Drop:** `state=expanding`, `p=1.00`, `content=True`; mid-collapse re-entry reversed cleanly (`midCol=collapsing/0.04` → `reenter=expanding`).
- **16px Left↔Center Gap Click-Through:** `WindowFromPoint` hit the underlying WinForms window (`wfp=265238`, `clickHwnd=265238`, `gapClicks=1`).
- **Weather Opt-In & Live Open-Meteo Fetch:**
  - Default disabled verified (`enabled=False`, `snap=False`).
  - Opt-in `"Mumbai"` live fetch succeeded: `loc=Mumbai, IN`, `temp=31C`, `feels=32C`, `hum=37%`, `wind=9kmh`, `stale=False`, `popH=192`.
  - Invalid location `"ZzzInvalidCity99999"` handled gracefully: `err=Location "ZzzInvalidCity99999" not found`.
- **WebGL & Secondary Monitor:** `activeContexts=1`, `contextLost=false`, `lastGpuElapsedUs=100 µs`; secondary monitor `DISPLAY6` kept `leftW=34` (`state=collapsed`) cleanly without overlapping Center Dock.

### Regression Suites Run After Final Edit
- `npm run check`: **Passed** (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`).
- `cargo test --manifest-path src-tauri\Cargo.toml`: **Passed** (`55` lib tests passed, `2` hardware/interactive ignored; `1` watchdog test passed).
- `scripts/qa/phase3-preview-qa.ps1`: **Passed** (`finalReg=37`, `finalUnreg=37`, `wglCreations=2->2`).
- `scripts/qa/phase4c-multimon-qa.ps1`: **`PHASE4C_MULTIMON_QA_PASSED`** (`dockCount=2`, `orphans=0`).

---

## 4. Known Limitations
- In `triad_phase06_qa.ps1`, the `DISPLAY6` CDP target remained in `collapsed` state (`leftW=34`) during the automated secondary query, and `left_weather_chip.png` / `left_weather_popover.png` captured after `clickForm.Close()` did not show the primary dock layer in `CopyFromScreen` even though `getWindowRect` confirmed `popH=192` and live state confirmed `Mumbai, IN 31°C`.
- Persistent pinning UI and cross-monitor state synchronization belong to Phase 07.
