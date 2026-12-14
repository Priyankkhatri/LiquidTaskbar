# LiquidTaskbar Architecture

## 1. Process & Window Model
- **Tauri v2 (`wry` + `tao`)** hosts a frameless, transparent WebView2 window (`decorations: false`, `transparent: true`, `alwaysOnTop: true`, `skipTaskbar: true`).
- `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` keeps the dock out of `Alt+Tab` and prevents clicks from stealing keyboard focus from active applications.
- `SetWindowRgn` and `SetWindowCompositionAttribute` are intentionally avoided because on Windows 11 they break `wry`'s client-area transparency and cause DWM to paint a non-client caption bar.

## 2. Win32 Shell & Multi-Monitor Safety (`src-tauri/src/win32_shell.rs`)
- **Primary Taskbar:** Hides `Shell_TrayWnd` (`SW_HIDE`) and expands `SPI_SETWORKAREA` to the full monitor bounds in floating mode **without** calling `ABM_SETSTATE(ABS_AUTOHIDE)`, preserving the user's Windows taskbar auto-hide setting. Everything is restored via `RunEvent::Exit`, `TaskbarRestoreGuard` (`Drop`), `SetConsoleCtrlHandler`, and chained panic hook.
- **Secondary Monitor:** `Shell_SecondaryTrayWnd` is explicitly preserved (`SW_SHOWNOACTIVATE`) until a dedicated multi-monitor dock instance is implemented.
- **Backdrop Sampling:** Uses GDI `StretchBlt` (configurable, selected **`512×48`** production default with 64-bit FNV-1a `frame_hash`) on either the window rect (when `WDA_EXCLUDEFROMCAPTURE` is enabled) or the `14px` strip immediately above the dock (when OBS-visible `WDA_NONE` is active), feeding a single reusable WebGL 1 shader pipeline (`LiquidGlassRenderer`) with automatic Canvas 2D fallback (`LiquidBackdropCanvas`).

## 3. Hover Physics (`src/components/DockItem.tsx`)
- Fixed `baseSize × baseSize` layout dimensions (`flex-shrink: 0`) ensure zero sibling displacement or layout reflow.
- GPU-only `scale` (`1.16x` peak) and `y` (`-3px` peak) transforms anchored at `transformOrigin: "center bottom"`, driven by cosine distance falloff (`108px` radius) and overdamped springs (`stiffness: 420, damping: 38`).
