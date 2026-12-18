# LiquidTaskbar 2.0 — TRIAD Architecture Discovery & Technical Blueprint

**Status:** Phase 01 — Architecture Discovery Only (No application source modified)  
**Date:** 2026-12-18  
**Git Baseline:** `main` @ `00d755b9126d6b3d16bd91961736d6eefdf3193d` (with uncommitted Bug 01, Bug 01B, and Bug 02 local changes preserved)  
**Target:** Evolve LiquidTaskbar from one central dock into **LiquidTaskbar Triad** — three visually separate, coordinated Liquid Glass capsules per monitor:
1. **Left Pill — Context & Media:** Music player (SMTC), album artwork, track title/artist, prev/play-pause/next, weather, context-aware layout.
2. **Center Pill — Main Dock:** Existing app icons, running apps, pinned apps, Start/Task View, live previews, customizer.
3. **Right Pill — System & Control:** Wi-Fi/network, volume, battery, clock/date, notifications, system tray indicators & overflow.

---

## Stage 0 — Verified Existing Architecture Findings

Every item below was verified directly in the current codebase:

### 0.1 Window Creation & Multi-Monitor Ownership
- **Primary dock (`"main"`):** Configured in `tauri.conf.json` and initialized in `src-tauri/src/lib.rs`. Registered in `win32_shell.rs` via `register_dock_instance` (`DockInstanceState` map keyed by `HWND` raw pointer, storing `label`, `device_name`, `is_primary`, `monitor_rect`, `appbar_registered`, `last_layout`).
- **Secondary docks (`"dock_<monitor>"`):** Dynamically created and destroyed in `reconcile_secondary_docks` (`src-tauri/src/lib.rs`), loading `index.html?window=dock&monitor=<label>` (`IS_SECONDARY_DOCK` in `src/App.tsx`). Native `Shell_SecondaryTrayWnd` is hidden only after the replacement dock is built and registered (`set_secondary_taskbar_visible_for_monitor`).
- **Preview window (`"preview"`):** Lazily created and warm-retained (`Phase 5C/5D`) with `PreviewWindowApp.tsx` + native DWM thumbnail host (`src-tauri/src/dwm_preview.rs`).
- **Tooltip window:** Managed natively by `show_dock_tooltip` (`src-tauri/src/win32_windows.rs`).

### 0.2 Positioning, DPI, & Work-Area Registration
- `src/App.tsx` computes `dockWidth` and `windowHeight` (`theme.dockHeight`, expanding vertically when `customizerOpen` or `ctxMenu` is open) and invokes `configure_dock` -> `win32_shell::position_dock`.
- `position_dock_inner` (`src-tauri/src/win32_shell.rs`) scales logical dimensions by `get_dpi_scale(hwnd)`, queries `get_monitor_rect_for_hwnd(hwnd)`, and places the window:
  - **`floating` mode:** `clamped_w = phys_w.clamp(280, mon_w)`, centered horizontally at `mon.left + (mon_w - clamped_w) / 2`, offset vertically by `phys_margin` from `mon.top` or `mon.bottom`.
  - **`appbar` mode:** Registers `ABM_NEW` / `ABM_QUERYPOS` / `ABM_SETPOS` across full monitor width (`rw >= mon_w`).
- Every `position_dock` call updates `win32_windows::sync_outside_click_hook_bounds(hwnd)`.

### 0.3 Pointer Movement, Outside Clicks, & Lifecycle
- **Outside clicks:** `win32_windows::start_outside_click_hook` tracks clicks outside registered dock bounds (and preview bounds via `sync_preview_outside_click_bounds`) and increments `OUTSIDE_CLICK_SEQ`, polled via `get_dock_environment` (`poll_outside_interaction_seq`).
- **Power / Display / DPI:** `install_window_lifecycle_subclass` (`src-tauri/src/win32_shell.rs`) handles `WM_POWERBROADCAST`, `WM_DISPLAYCHANGE`, and `WM_DPICHANGED`, invoking `handle_power_suspend`, `handle_power_resume`, and `handle_display_or_dpi_change`.
- **Shutdown & Watchdog Recovery:** `RunEvent::Exit` and `WindowEvent::CloseRequested | Destroyed` (`src-tauri/src/lib.rs`) stop `window_intelligence`, `dwm_preview`, `outside_click_hook`, `backdrop_capture`, and call `win32_shell::restore_shell_on_termination()`. Fail-closed `taskbar-watchdog.exe` guarantees restoration on forced termination.

### 0.4 Backdrop Capture & WebGL Material Pipeline
- **Capture:** `src-tauri/src/backdrop_capture.rs` runs a single dedicated DXGI Desktop Duplication worker (with bounded GDI fallback) supporting multiple registered dock `HWND` targets, binary packet delivery (`get_backdrop_binary`, 24-byte header + RGBA), `frameHash` change detection, and `POLL_INACTIVE_PARK_MS` parking.
- **WebGL Rendering:** `src/components/LiquidGlassSurface.tsx` hosts one `LiquidGlassRenderer` (`src/graphics/LiquidGlassRenderer.ts`) per dock window. Crucially, `VS_GLASS` (`src/graphics/liquidGlassShaders.ts`) renders a rounded-rect quad positioned by `uniform vec2 u_center`, `uniform vec2 u_size`, `uniform vec2 u_res`, and `uniform float u_pad`, sampling `u_bgTex` and `u_blurTex`.

### 0.5 Motion & State Persistence
- **Theme & Pinned Apps:** Persisted in `localStorage` via `usePersistentState` (`STORAGE_KEY = "liquid_taskbar_theme_v7"`, `PINNED_KEY = "liquid_taskbar_pinned_v1"`), migrated safely by `migrateStoredTheme` (`src/utils/themeMigration.ts`) and synced across monitor windows.
- **Motion:** `src/motion/MotionProfile.ts`, `MotionPresets.ts`, `SpringSystem.ts`, `AnimationController.ts` provide `subtle` / `balanced` / `expressive` profiles and `reducedMotion` handling.

---

## Stage 1 — Triad Window Architecture

### 1.1 Options Evaluated

| Criterion | Option A: 3 WebviewWindows / Monitor | **Option B (Recommended): 1 Triad WebviewWindow / Monitor** | Option C: Hybrid (Center WebView + Native/Lightweight Side Windows) |
|---|---|---|---|
| **WebView2 Processes & RAM** | +4 WebView2 windows on dual monitors (~260–380 MB extra RAM; violates Phase 5C gains) | **0 new WebView2 processes** (reuses `"main"` + `"dock_*"`) | 0–2 extra processes depending on side host |
| **Rendering & Backdrop Cost** | 3× DXGI capture targets + 3× WebGL contexts per monitor | **1× capture target + 1× WebGL context per monitor** (1 blur FBO pass + 3 `glassP` quads) | Requires separate DXGI crop/IPC for native hosts |
| **Animation Sync** | Cross-IPC jitter between 3 HWNDs | **Single `requestAnimationFrame` timeline**, sub-pixel synchronized | Cross-window sync required |
| **Input & Transparent Gaps** | Native OS hit-test per window | Requires explicit gap click-through (`WS_EX_TRANSPARENT` / hit-test region) | Native hit-test per window |
| **Multi-Monitor & Shutdown** | 3× `DockInstanceState`, 3× lifecycle tracking, 3× `reconcile` | **Existing `DockInstanceState` & `RunEvent::Exit` unchanged** | Extra window tracking in `lib.rs` |

### 1.2 Recommended Architecture: Single Triad WebviewWindow per Monitor
Each monitor keeps its **single existing dock `WebviewWindow`** (`"main"` on primary, `"dock_<label>"` on secondary), sized horizontally to the **Triad bounding envelope** (or full monitor width in `appbar` mode) while visually rendering **three disconnected Liquid Glass capsules** separated by physical transparent gaps (`12–16px`).

**Why Option B is lowest-risk and highest-performance:**
1. `VS_GLASS` in `src/graphics/liquidGlassShaders.ts` already accepts `(u_center, u_size)` inside a full-viewport `<canvas>` (`u_res`). Drawing Left, Center, and Right pills requires **zero new WebGL contexts, zero extra FBO blur passes, and zero extra DXGI capture workers**.
2. `reconcile_secondary_docks`, `RunEvent::Exit`, `taskbar-watchdog`, `AppBar` registration, and `install_window_lifecycle_subclass` remain single-HWND-per-monitor.
3. **Click-through in transparent gaps:** Because a transparent WebView2 HWND intercepts clicks on transparent pixels by default, the Triad window uses **pill-rect hit-testing**:
   - Frontend reports the 3 active pill rects (`leftRect`, `centerRect`, `rightRect` in logical px) whenever a side pill state changes (`collapsed`/`expanded`) or dock layout changes.
   - Native subclass (`win32_shell.rs`) / lightweight cursor check toggles `WS_EX_TRANSPARENT` (or `set_ignore_cursor_events`) **only when the cursor is inside the dock HWND bounding box but outside all 3 pill rects** (plus a small hover-approach margin around collapsed pills so hover-intent still wakes them).
   - `sync_outside_click_hook_bounds` checks clicks against the union of the 3 pill rects so clicking in a transparent gap between pills registers as an outside click and passes through to the desktop/app underneath.

### 1.3 Window Ownership & Lifecycle
- **Owner:** `lib.rs` owns the per-monitor dock `WebviewWindow`s (`"main"`, `"dock_*"`) and the shared `"preview"` window.
- **Triad UI Ownership:** Mounted inside `App.tsx` via a lightweight `TriadShell` container holding `<LeftTriadPill />`, `<CenterDock />` (existing dock items/controls), and `<RightTriadPill />`.
- **Shutdown:** Identical to current `RunEvent::Exit` and `taskbar-watchdog` flow — zero new HWNDs to leak or orphan.

---

## Stage 2 — Layout Geometry

All three capsules share a common horizontal baseline (`top` / `bottom` aligned with `theme.dockHeight`, `theme.marginBottom`, and `theme.dockEdge`) and never overlap.

### 2.1 Coordinate & Sizing Model (Logical px, Monitor-Relative)
Let:
- `M_w`, `M_h`: monitor work/screen dimensions in logical px (`phys / dpiScale`), derived dynamically from `get_monitor_rect_for_hwnd(hwnd)` (supports negative virtual-screen origins such as `-1920` or `1920`).
- `G`: inter-pill gap = `14px` (configurable `12–16px`, scaled by DPI on native side).
- `C_w`: Center Dock width (`dockWidth` computed from app icons + Start/Task View; stationary when side pills expand).
- `L_collapsed` = `46px` (compact music/weather orb/capsule), `L_expanded_pref` = `260px` (album art + track + controls + weather).
- `R_collapsed` = `46px` (compact status/clock indicator) or `132px` (compact clock + status icons), `R_expanded_pref` = `300px` (network, volume, battery, clock/date, notifications, tray overflow).
  - *Note:* During migration, system tray & clock migrate from Center Pill to Right Pill so Center Pill stays focused on apps/Start/Task View.

### 2.2 Center-Anchored Asymmetric Expansion
- **Center Pill** remains anchored at horizontal monitor center:
  `centerLeft = (M_w - C_w) / 2`, `centerRight = centerLeft + C_w`.
- **Left Pill** right edge is pinned at `centerLeft - G`; it expands **leftward**:
  `leftRight = centerLeft - G`, `leftLeft = leftRight - L_current`.
- **Right Pill** left edge is pinned at `centerRight + G`; it expands **rightward**:
  `rightLeft = centerRight + G`, `rightRight = rightLeft + R_current`.

### 2.3 Collision Handling & Small-Display Clamping
Let safe screen-edge margin `E = 12px`:
- Available left space: `availLeft = max(0, centerLeft - G - E)`.
  `L_expanded = min(L_expanded_pref, availLeft)`.
- Available right space: `availRight = max(0, M_w - E - (centerRight + G))`.
  `R_expanded = min(R_expanded_pref, availRight)`.
- If `availLeft < 140px` (e.g., many open apps on `1440×900` secondary monitor): Left Pill enters **compact expanded mode** (hides secondary weather row or truncates track title cleanly) and never crosses `centerLeft - G`.
- If `availLeft < 52px` or `availRight < 52px`: the constrained side pill hides gracefully rather than overlapping Center Pill or clipping off-screen.
- **Triad HWND Width:** In `floating` mode, `triadWindowWidth = L_max_active + G + C_w + G + R_max_active` (centered symmetrically around Center Pill, or bounded by `M_w`), using `transform` inside the transparent container so Center Pill never shifts when Left/Right expand!

---

## Stage 3 — State & Interaction Model

### 3.1 Independent Side-Pill State Machines
`LeftPill` and `RightPill` each run an independent `useTriadPillMachine(side)` hook with states:
`collapsed` → `hovering` (intent dwell ~`140–180ms`) → `expanding` → `expanded` → `collapsing` → `collapsed`, plus `pinned` (persistent until unpinned).

- **Center Dock Isolation:** `CenterDock` subscribes to **neither** side pill's animation progress nor hover state. Side-pill state changes only update that side pill's subtree and the WebGL uniform array (`leftRect`, `rightRect`) via refs.
- **Hover Intent & Rapid Sweep:** Leaving within the `140–180ms` `hovering` dwell cancels expansion immediately with zero flicker.
- **Pointer Bridge & Return to Dock:** Moving from the collapsed trigger into the expanding pill cancels any close timer (`DISMISS_GRACE_DELAY_MS ~ 180ms`). Moving onto Center Pill starts the collapse timer on the side pill without blocking Center Dock hover magnification or live previews.
- **Pin / Unpin:** Clicking the pill's pin affordance (or primary collapsed pill click) toggles `pinned`. Pinned state can persist per-side in `localStorage`.
- **Dismissal:**
  - `Escape`: Collapses unpinned expanded side pills (if a preview or context menu is open, preview/menu dismisses first).
  - Outside click (`OUTSIDE_CLICK_SEQ` from `win32_windows.rs`): Collapses unpinned expanded side pills.
- **Simultaneous Left + Right:** Both pills can be `expanded` or `pinned` simultaneously because their state machines, timers, and layout slots are independent.

---

## Stage 4 — Native Windows Integration Audit

| Feature | Existing Implementation | Source File | Required Native Windows API / Interface | Dependencies / Permissions | Update Mechanism | Cost & Reliability Notes |
|---|---|---|---|---|---|---|
| **Network / Wi-Fi** | **Verified:** `read_network_connected()` (`GetIfTable` for `IF_TYPE_IEEE80211` / `6`) | `src-tauri/src/win32_system.rs` | Existing `GetIfTable` + optional `WlanOpenHandle`/`WlanQueryInterface` (`wlanapi`) for SSID/signal bars | Already in `Cargo.toml` (`Win32_NetworkManagement_IpHelper`); `Win32_NetworkManagement_WiFi` if SSID needed | `NotifyIpInterfaceChange` / `WlanRegisterNotification` or 2–3s low-freq check | Very low cost; `GetIfTable` already fast |
| **Volume & Audio** | **Verified:** `read_volume()`, `toggle_mute()`, `adjust_volume()` (`IAudioEndpointVolume` + `SendInput`) | `src-tauri/src/win32_system.rs` | Existing `IMMDeviceEnumerator` + `IAudioEndpointVolume::SetMasterVolumeLevelScalar` for direct slider + `IAudioEndpointVolumeCallback` | Already in `Cargo.toml` (`Win32_Media_Audio_Endpoints`) | Event-driven via `IAudioEndpointVolumeCallback` (push event to Tauri) | Negligible CPU; avoids polling |
| **Battery & Power** | **Verified:** `read_battery()` (`GetSystemPowerStatus`) | `src-tauri/src/win32_system.rs` | Existing `GetSystemPowerStatus` + `WM_POWERBROADCAST` (`PBT_APMPOWERSTATUSCHANGE`) | Already in `Cargo.toml` (`Win32_System_Power`) | Event-driven via `WM_POWERBROADCAST` in `install_window_lifecycle_subclass` | Zero polling needed |
| **Clock & Date** | **Verified:** `useSystemClock` + `DockClock.tsx` | `src/hooks/useSystemClock.ts`, `src/components/DockClock.tsx` | JS `Date` aligned to minute/second boundary + `WM_TIMECHANGE` resync | None | Minute-aligned timer | Negligible |
| **Notifications** | **Verified (Action only):** `open_notifications()` (`Win+N`) | `src-tauri/src/win32_system.rs` | `UserNotificationListener` (`Windows.UI.Notifications.Management`) for badge count/list, keeping `Win+N` fallback | WinRT `UI_Notifications_Management` + Windows Notification access permission (user can deny!) | `NotificationChanged` event when permitted; graceful fallback to `Win+N` button when denied | **Limitation:** Unpackaged Win32 apps may require package identity or user privacy toggle; keep `Win+N` fallback |
| **System Tray Icons & Overflow** | **Not present** (only `open_quick_settings` / `open_ms_settings`) | — | **No clean documented public Win32 API** to enumerate/host third-party `Shell_NotifyIcon` icons after hiding `Shell_TrayWnd` | Reading Explorer's `ToolbarWindow32` / `NotifyIconOverflowWindow` breaks across Windows 11 24H2/26H2 XAML tray | N/A | **Critical Risk:** Windows 11 26H2 uses XAML Islands (`TopLevelWindowForXamlIsland`) for tray overflow. Do **not** scrape Explorer UI. Scope Right Pill to **native OS controls** (Wi-Fi, Volume, Battery, Clock, Quick Settings, Notifications, RAM) + optional curated app indicators. |
| **SMTC Media Session** | **Verified (Keys only):** `media_action()` sends `VK_MEDIA_*` via `SendInput` | `src-tauri/src/win32_system.rs` | **WinRT SMTC:** `GlobalSystemMediaTransportControlsSessionManager` (`RequestAsync`, `GetCurrentSession`, `GetSessions`, `MediaPropertiesChanged`, `PlaybackInfoChanged`, `TryPlayAsync`/`TryPauseAsync`/`TryNextAsync`/`TryPreviousAsync`, `Thumbnail` `IRandomAccessStreamReference`) | Add `Media_Control`, `Storage_Streams`, `Foundation` features to `windows = "0.58"` in `Cargo.toml` (MTA COM thread) | **100% Event-driven** (`CurrentSessionChanged`, `MediaPropertiesChanged`, `PlaybackInfoChanged`) -> emit `"triad-media-update"` to frontend | Low CPU; artwork encoded once per track change as base64/data URL or temp blob |
| **Weather** | **Not present** | — | HTTPS weather fetch (e.g., Open-Meteo or configured provider) in Rust `spawn_blocking` / background task, or cached city/coords | Network access (optional opt-in setting, cached 15–30 min) | 15–30 min refresh + manual refresh | Must never block UI thread; graceful offline/disabled state |

---

## Stage 5 — Shared Material & Animation Architecture

### 5.1 Multi-Capsule WebGL Rendering
- **Current:** `LiquidGlassRenderer.renderFrame` draws blur passes (`FS_BLUR`) into `fboSet.blurB`, then runs `glassP` (`FS_GLASS`) once for the dock quad.
- **Triad Extension:** Extend `LiquidGlassRenderer` with `renderTriadFrame(capsules: CapsuleQuad[])` (1 to 3 capsules):
  1. Upload `u_bgTex` once (only when `frameHash` changes) and run `FS_BLUR` once into `fboSet.blurB`.
  2. Bind `glassP` and loop over `[leftCapsule, centerCapsule, rightCapsule]`, updating only `u_center`, `u_size`, `u_radius`, and optional per-capsule `u_hoverMix` / `u_pointerX`.
  3. **Result:** All three capsules share the exact same adaptive luminance (`isLightBackdrop`), Fresnel/specular/refraction calibration, and `blurMode` (`none` / `acrylic` / `blur`) with **one WebGL context and one backdrop capture per monitor**.

### 5.2 Liquid Drop Interaction Choreography
1. **Collapsed Indicator:** Small `46px` (or compact pill) capsule sharing the same vertical height (`theme.dockHeight`) and corner radius, resting `14px` outside Center Pill.
2. **Droplet Formation:** On hover intent, an inner-edge radial highlight / subtle scale pulse (`1.0` -> `1.03`) activates along the edge facing Center Pill.
3. **Horizontal Expansion (Outward):** Left Pill expands leftward (`transformOrigin: "100% 50%"`); Right Pill expands rightward (`transformOrigin: "0% 50%"`). **Center Pill remains 100% stationary.**
4. **Surface Settle:** Driven by `AnimationController` / spring profile (`subtle` / `balanced` / `expressive`) using GPU `transform: scaleX(...)` or clipped WebGL capsule `u_size` updated in the single RAF tick (no CSS `width` layout reflow on sibling elements).
5. **Content Stagger:** Inner media/status controls fade/slide in (`opacity` + `translateX`, `18–30ms` stagger); `reducedMotion` uses a `100ms` opacity cross-fade.
6. **Reverse Contraction:** On collapse, content fades out first (`~70ms`), then capsule contracts back toward the inner edge.

---

## Stage 6 — Performance & Reliability Constraints

- **Zero extra WebView2 processes:** Reuse existing `"main"` and `"dock_*"` windows.
- **Zero redundant capture workers:** Reuse existing `backdrop_capture.rs` multi-target DXGI loop.
- **Zero per-frame React state updates:** Capsule geometry/hover uniforms animate inside `AnimationController` / `LiquidGlassSurface` refs.
- **Collapsed idle overhead:** When Left & Right are collapsed, SMTC artwork decode and expanded-only listeners stay idle; `get_system_status` moves from `450ms` polling toward event-driven notifications (`WM_POWERBROADCAST`, `IAudioEndpointVolumeCallback`).
- **Taskbar & Watchdog Safety:** `set_native_taskbar_visible`, `taskbar-watchdog`, `ABM_NEW`/`ABM_SETPOS`, and `restore_shell_on_termination` remain untouched.

---

## Stage 7 — Phased Implementation Plan

### Dependency Graph
`Phase 02 (Triad Layout + Multi-Capsule WebGL + Hit-Test)`
  ├──> `Phase 03 (Right Pill: Event-Driven System Status & Controls)` ──> `Phase 04 (Right Pill: Liquid Drop Animation)`
  └──> `Phase 05 (Left Pill: SMTC Media Integration)` ──> `Phase 06 (Left Pill: Weather Integration)`
         └──> `Phase 07 (Pinning, Keyboard/Outside-Click & Multi-Monitor Sync)` ──> `Phase 08 (Final Performance & Visual Refinement)`

### Phase Breakdown

| Phase | Scope | Files Expected to Change | Dependencies | Key Risks | Acceptance Criteria | Explicitly Unchanged |
|---|---|---|---|---|---|---|
| **02: Triad Layout Foundation** | Single-HWND Triad envelope, `WS_EX_TRANSPARENT` gap hit-testing, multi-capsule `LiquidGlassRenderer`, collision clamping | `LiquidGlassRenderer.ts`, `LiquidGlassSurface.tsx`, `App.tsx`, `win32_shell.rs`, `win32_windows.rs`, `styles.css` | Phase 01 Blueprint | Gap click-through vs hover wake-up race | 3 visually separated capsules; clicks pass through gaps; Center Pill stationary | Dock hover physics, live previews, watchdog |
| **03: Right Pill System Status** | Migrate Wi-Fi/Volume/Battery/Clock/Notifications/RAM to Right Pill; add direct volume slider + event-driven power/audio updates | `RightTriadPill.tsx`, `win32_system.rs`, `lib.rs`, `App.tsx` | Phase 02 | `IAudioEndpointVolumeCallback` COM lifetime | Right Pill displays live status; Center Pill cleaner; zero 450ms audio/battery polling regression | Native taskbar hiding, `Shell_TrayWnd` |
| **04: Right Pill Liquid Drop** | `useTriadPillMachine`, Right Pill collapsed/hover/expand/collapse choreography, `MotionProfile` + `reducedMotion` | `useTriadPillMachine.ts`, `MotionPresets.ts`, `RightTriadPill.tsx`, `styles.css` | Phase 02, 03 | WebGL capsule/DOM clipping sync during spring | Smooth outward-right Liquid Drop; Center Pill stationary; `reducedMotion` fade | Center Dock animations, Bug 02 previews |
| **05: Left Pill SMTC Media** | WinRT `GlobalSystemMediaTransportControlsSessionManager` event listener, track/artist/artwork/playback controls, multi-session selector | `Cargo.toml`, `win32_media.rs` (new), `lib.rs`, `LeftTriadPill.tsx` | Phase 02 | WinRT MTA COM apartment + album art memory | Live track/art/play-pause updates via events on Spotify/Edge/VLC | `backdrop_capture.rs`, Right Pill |
| **06: Left Pill Weather** | Opt-in background weather fetch + cache, compact/expanded weather widget in Left Pill | `win32_system.rs` or `weather.rs`, `LeftTriadPill.tsx`, `types.ts` | Phase 05 | Offline/network timeout handling | Non-blocking weather display with 15–30 min cache & graceful offline fallback | Center Dock, SMTC event loop |
| **07: Pinning & Multi-Monitor** | Persistent `pinned` states, cross-window sync (`storage` / Tauri events), `DISPLAY1` + `DISPLAY6` resolution/DPI clamping, `Escape`/outside-click | `useTriadPillMachine.ts`, `App.tsx`, `win32_shell.rs`, `lib.rs` | Phases 04, 05, 06 | Secondary monitor narrow-width (`1440px`) clamping | Independent pin/expand on `DISPLAY1` & `DISPLAY6`; zero overlap; clean `Escape`/outside-click | Watchdog fail-closed, AppBar restoration |
| **08: Performance & Polish** | Idle CPU/RAM benchmark (target <= Phase 5D baseline), frame capture QA, shader edge polish, final docs | QA scripts + `docs/` | Phase 07 | Extra quad cost on integrated GPU | Collapsed idle CPU <= baseline; 60fps expansion; all regression suites pass | Feature scope |

---

## Risks & Unresolved Technical Questions
1. **Third-Party System Tray Icons on Windows 11 26H2:** Windows 11 hosts tray overflow inside Explorer's XAML Islands (`NotifyIconOverflowWindow`), with no public Win32 API for third-party replacement taskbars to embed external `Shell_NotifyIcon` entries cleanly. **Recommendation:** Do not scrape Explorer UI; keep Right Pill focused on native OS status/controls (Wi-Fi, Volume, Battery, Clock, Notifications, Quick Settings, RAM).
2. **Notification Content Permission:** `UserNotificationListener` requires app identity/user privacy approval on Windows 11; keep `Win+N` (`open_notifications`) as the guaranteed baseline action if listener access is denied.
3. **WebView2 Gap Click-Through Latency:** Toggling `WS_EX_TRANSPARENT` when cursor moves between gap and collapsed pill must be verified in Phase 02 to ensure zero missed hover triggers at high cursor speeds.
