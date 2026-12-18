# LiquidTaskbar 2.0 — TRIAD Phase 03: Right Pill Native System Status & Controls Report

**Date:** 2026-12-18  
**Scope:** Native Windows system status integration and interactive controls for the Right Pill (`Network`, `Volume`, `Battery`, `Clock & Date`, `Notifications`).  
**Preserved Unchanged:** Center Dock UI and layout, Left Pill placeholder, Liquid Drop animation (deferred to Phase 04), 1-WebView-per-monitor Triad architecture, 1 WebGL context per monitor, and 1 backdrop capture worker per monitor.

---

## 1. Native Windows APIs & Existing Integrations Reused

| Subsystem | Native APIs Used | Reused vs New | Update Mechanism |
|---|---|---|---|
| **Network / Wi-Fi** | `WlanOpenHandle`, `WlanEnumInterfaces`, `WlanQueryInterface` (`wlan_intf_opcode_current_connection`), `WlanRegisterNotification`, `NotifyIpInterfaceChange`, `GetIfTable` | **New WLAN + event callbacks**; reused `GetIfTable` Ethernet/Wi-Fi fallback, `open_quick_settings` (`Win+A`), `open_ms_settings("network-wifi")` | Event-driven via `WlanRegisterNotification` + `NotifyIpInterfaceChange` |
| **Volume & Audio** | `IMMDeviceEnumerator`, `IAudioEndpointVolume` (`GetMasterVolumeLevelScalar`, `SetMasterVolumeLevelScalar`, `GetMute`, `SetMute`), `IAudioEndpointVolumeCallback`, `IMMNotificationClient` | **New COM callbacks + direct slider setters**; reused COM endpoint enumeration pattern | Event-driven via `IAudioEndpointVolumeCallback` & `IMMNotificationClient::OnDefaultDeviceChanged` |
| **Battery & Power** | `GetSystemPowerStatus`, `WM_POWERBROADCAST` (`PBT_APMPOWERSTATUSCHANGE`, `PBT_APMRESUMEAUTOMATIC`, `PBT_APMRESUMESUSPEND`) | Reused `GetSystemPowerStatus` & `dock_lifecycle_subclass_proc`; added `classify_battery_state` & power-status wake | Event-driven via `WM_POWERBROADCAST` |
| **Clock & Date** | `Date.toLocaleTimeString(undefined, ...)`, `Date.toLocaleDateString(undefined, ...)`, `WM_TIMECHANGE` (`triad-time-change`) | Reused `useSystemClock` hook; added OS regional formatting, `fullDateText`, and `WM_TIMECHANGE` listener | 1s timer isolated in memoized `TriadClockDisplay` / `TriadClockPopoverContent` + `WM_TIMECHANGE` |
| **Notifications** | `open_notifications` (`Win+N`) | Reused existing shell shortcut; `unreadCount` reported honestly as `null` | On-demand launch |

---

## 2. New Rust Commands, Events, & TypeScript Model

- **Cargo Dependencies (`src-tauri/Cargo.toml`):** Added `windows-core = "0.58"` and `windows` features `"implement"`, `"Win32_NetworkManagement_Ndis"`, `"Win32_NetworkManagement_WiFi"`, `"Win32_UI_Shell_PropertiesSystem"`.
- **Rust Module (`src-tauri/src/win32_triad_system.rs`):**
  - Structs: `TriadNetworkStatus`, `TriadAudioStatus`, `TriadBatteryStatus`, `TriadNotificationStatus`, `TriadSystemStatus`.
  - Commands (`src-tauri/src/lib.rs`): `get_triad_system_status`, `set_triad_volume`, `set_triad_mute` (all executed via `spawn_blocking` off the UI thread).
  - Event Watcher: `start_triad_system_watcher` / `stop_triad_system_watcher` (single background MTA thread coalescing OS callbacks with `28ms` debounce and emitting `"triad-system-status"`, cleanly joined on `RunEvent::Exit` and `"main"` window close).
- **TypeScript Model & Components:**
  - [triadTypes.ts](file:///D:/LiquidTaskbar/src/components/triad/triadTypes.ts): `TriadSystemStatus` and `TriadRightPopoverKind`.
  - [useTriadSystemStatus.ts](file:///D:/LiquidTaskbar/src/components/triad/useTriadSystemStatus.ts): Initial `get_triad_system_status` fetch + `"triad-system-status"` listener with shallow-diffing + `setVolume` / `setMuted`.
  - [TriadRightPill.tsx](file:///D:/LiquidTaskbar/src/components/triad/TriadRightPill.tsx): Compact 5-control Right Pill (`Network`, `Volume`, `Battery`, `TriadClockDisplay`, `Notifications`) + compact bounded popovers (`volume` slider & mute, `battery` details & settings link, `clock` full date & settings link).
  - [App.tsx](file:///D:/LiquidTaskbar/src/App.tsx) & [styles.css](file:///D:/LiquidTaskbar/src/styles.css): Added `rightPopover` height & `set_triad_hit_rects` bounding rect, `Escape` / `dock-outside-click` / `blur` / `isFullscreen` dismissal, and `getSystemStatus()` / `setRightPopover()` on `window.__LIQUID_TRIAD_QA__`.

---

## 3. Functional & Visual Verification

### Live QA (`triad_phase03_qa.ps1`)
- **Initial Live Snapshot:** `net=wifi/CodingGita G3_5g/sig=100`, `audio=56% muted=False`, `bat=True/100%/full`.
- **Bidirectional Volume & Mute:** `set_triad_volume(42)` + `set_triad_mute(true)` updated native endpoint and reported `vol=42 muted=True` via `get_triad_system_status`; original volume (`56%`) and mute (`False`) restored cleanly.
- **Volume Popover & Bounds:** Opened `volume` popover (`popH=192`) clamped inside Right Pill / monitor bounds without overlapping Center Dock.
- **WebGL & Multi-Monitor:** `activeContexts=1`, `contextLost=false`, `lastGpuElapsedUs=550 µs`; verified expanded Right Pill on both `DISPLAY1` (`1920×1080`) and `DISPLAY6` (`1440×900`).
- **Screenshots Captured (`scratch/triad_p3_qa/`):** `right_normal.png`, `right_volume_muted.png`, `right_dark.png`, `right_bright.png`, `right_secondary.png`.

### Regression Suites Run After Final Edit
- `npm run check`: **Passed** (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`).
- `cargo test --manifest-path src-tauri\Cargo.toml`: **Passed** (`54` lib tests passed including `battery_classification_handles_all_hardware_states` & `triad_system_status_snapshot_is_valid`, `2` hardware/interactive ignored; `1` watchdog test passed).
- `scripts/qa/phase3-preview-qa.ps1`: **Passed** (`finalReg=33`, `finalUnreg=33`, `wglCreations=2->2`).
- `scripts/qa/phase4c-multimon-qa.ps1`: **`PHASE4C_MULTIMON_QA_PASSED`** (`dockCount=2`, `orphans=0`).

---

## 4. Hardware & Platform Limitations
- **Notification Unread Count:** `UserNotificationListener` can be blocked by Windows privacy settings or unpackaged app identity; LiquidTaskbar reports `unreadCount: null` rather than fabricating counts or scraping Explorer UI, while `Win+N` reliably opens Windows Notification Center.
- **Hardware State Transitions:** Live machine testing verified connected Wi-Fi (`CodingGita G3_5g`, `100%`), full AC battery (`100%`), volume/mute changes, and dual-monitor dark/bright rendering. Physical Wi-Fi disconnect/Ethernet switchover and discharging/critical battery thresholds were verified via unit tests (`classify_battery_state`) and fallback logic rather than physically unplugging hardware.
