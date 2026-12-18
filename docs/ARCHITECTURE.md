# LiquidTaskbar Architecture

## 1. Process & Window Model (LiquidTaskbar 2.0 Triad)
- **Tauri v2 (`wry` + `tao`)** hosts one frameless, transparent WebView2 dock window per eligible monitor (`"main"` on primary, `"dock_<label>"` on secondary, `decorations: false`, `transparent: true`, `alwaysOnTop: true`, `skipTaskbar: true`), plus a lazily created, warm-retained `"preview"` window for DWM live window thumbnails.
- Each monitor's dock window renders **three independent Liquid Glass capsules** (**Left Pill**: WinRT SMTC media + opt-in weather; **Center Pill**: main application dock; **Right Pill**: native Windows network, volume, battery, clock, notifications) separated by `16px` transparent gaps (`triadGeometry.ts`).
- `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` keeps docks out of `Alt+Tab` and prevents clicks from stealing keyboard focus. Native `SetWindowRgn` union hit-rects (`set_triad_hit_rects` in `win32_shell.rs`) and `DockHookSlot` bounds (`win32_windows.rs`) make the `16px` inter-capsule gaps click-through across WebView2's cross-process `Chrome_RenderWidgetHostHWND`.

## 2. Win32 Shell, Watchdog & Native Watchers
- **Taskbar Visibility & Restoration (`src-tauri/src/win32_shell.rs`, `src-tauri/src/bin/taskbar_watchdog.rs`):** Hides `Shell_TrayWnd` and `Shell_SecondaryTrayWnd` only after fail-closed `taskbar-watchdog.exe` PE32+ validation and `--ready-event` handshake succeed, preserving the user's Windows taskbar auto-hide state (`ABM_GETSTATE`). Restores all native taskbars and `SPI_SETWORKAREA` on normal exit (`RunEvent::Exit`, `TaskbarRestoreGuard`, `SetConsoleCtrlHandler`, panic hook) or forced termination (watchdog).
- **Power / Display / DPI Lifecycle:** `install_window_lifecycle_subclass` handles `WM_POWERBROADCAST`, `WM_DISPLAYCHANGE`, `WM_DPICHANGED`, and `WM_TIMECHANGE`.
- **Event-Driven Native Watchers:**
  - `window_intelligence.rs`: WinEvent-driven window tracking with bounded queue coalescing.
  - `win32_media.rs`: Single process-wide WinRT SMTC MTA watcher (`triad-media-smtc`) with artwork caching.
  - `win32_triad_system.rs`: Single process-wide MTA watcher (`triad-sys-watcher`) for `IAudioEndpointVolume` / `IMMNotificationClient`, `WlanRegisterNotification`, `NotifyIpInterfaceChange`, and `GetSystemPowerStatus`.

## 3. Backdrop Capture, WebGL Rendering & Motion
- **Backdrop Capture (`src-tauri/src/backdrop_capture.rs`):** Dedicated DXGI Desktop Duplication worker (with bounded GDI fallback) per monitor, latest-frame-wins single-slot storage, 24-byte binary IPC (`get_backdrop_binary`), and adaptive idle cadence (`computeBackdropPollIntervalMs`).
- **WebGL Material (`src/graphics/LiquidGlassRenderer.ts`, `src/components/LiquidGlassSurface.tsx`):** One reusable WebGL 1 context per monitor renders a single shared FBO blur pass and draws all three Triad capsules (`TriadCapsuleDraw[]`) in one frame, with automatic Canvas 2D fallback (`LiquidBackdropCanvas.tsx`).
- **Motion (`src/motion/`, `src/components/triad/`):** Center dock icons use GPU-only `scale` (`1.16x` peak) and `y` (`-3px` peak) transforms with fixed layout dimensions. Left and Right Triad pills use independent critically damped spring state machines (`useLeftPillDrop`, `useRightPillDrop`) driving GPU `clipPath` + `scaleY` and live WebGL capsule bounds with zero per-frame React state updates.
