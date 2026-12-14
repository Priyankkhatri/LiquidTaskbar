# LiquidTaskbar Architecture

## 1. Process & Window Model
- **Tauri v2 (`wry` + `tao`)** hosts a frameless, transparent WebView2 window (`decorations: false`, `transparent: true`, `alwaysOnTop: true`, `skipTaskbar: true`).
- `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` keeps the dock out of `Alt+Tab` and prevents clicks from stealing keyboard focus from active applications.
- `SetWindowRgn` and `SetWindowCompositionAttribute` are intentionally avoided because on Windows 11 they break `wry`'s client-area transparency and cause DWM to paint a non-client caption bar.

## 2. Win32 Shell & Multi-Monitor Safety (`src-tauri/src/win32_shell.rs`, `src-tauri/src/bin/taskbar_watchdog.rs`)
- **Primary Taskbar:** Hides `Shell_TrayWnd` (`SW_HIDE`) and expands `SPI_SETWORKAREA` to the full monitor bounds in floating mode **without** calling `ABM_SETSTATE(ABS_AUTOHIDE)`, preserving the user's Windows taskbar auto-hide setting. Clean exit recovery uses `RunEvent::Exit`, `TaskbarRestoreGuard` (`Drop`), `SetConsoleCtrlHandler`, and a chained panic hook.
- **Crash-Safe Fail-Closed Watchdog:** Before hiding `Shell_TrayWnd`, `win32_shell.rs` pre-validates the colocated `taskbar-watchdog.exe` PE32+ header (`MZ`, `PE\0\0`, `AMD64`, `0x020B`, non-DLL) without invoking `CreateProcess`, enables `SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX)` as an OS dialog safeguard, duplicates an inheritable handle (`PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION`), and runs a bounded `1800ms` `--ready-event` handshake (`WaitForMultipleObjects`, with `GetProcessId(handle) == expected_pid` validation in `taskbar_watchdog.rs`). If validation, launch, handshake, or mid-run respawn fails, `Shell_TrayWnd` and `SPI_SETWORKAREA` stay untouched (`get_watchdog_status` Safe Mode; see [WATCHDOG_ARCHITECTURE.md](WATCHDOG_ARCHITECTURE.md)).
- **Hidden-WebView Wake (`src-tauri/src/lib.rs`):** An edge-triggered Win32 monitor emits `"dock-env-refresh"` whenever fullscreen exits or the cursor reaches the bottom screen edge while `IsWindowVisible` is false, preventing Chromium background timer throttling from stranding the dock after fullscreen/auto-hide.
- **Secondary Monitor:** `Shell_SecondaryTrayWnd` is explicitly preserved (`SW_SHOWNOACTIVATE`) until a dedicated multi-monitor dock instance is implemented.
- **Backdrop Sampling:** Uses GDI `StretchBlt` (configurable, selected **`512×48`** production default with 64-bit FNV-1a `frame_hash`) on either the window rect (when `WDA_EXCLUDEFROMCAPTURE` is enabled) or the `14px` strip immediately above the dock (when OBS-visible `WDA_NONE` is active), feeding a single reusable WebGL 1 shader pipeline (`LiquidGlassRenderer`) with automatic Canvas 2D fallback (`LiquidBackdropCanvas`).

## 3. Hover Physics (`src/components/DockItem.tsx`)
- Fixed `baseSize × baseSize` layout dimensions (`flex-shrink: 0`) ensure zero sibling displacement or layout reflow.
- GPU-only `scale` (`1.16x` peak) and `y` (`-3px` peak) transforms anchored at `transformOrigin: "center bottom"`, driven by cosine distance falloff (`108px` radius) and overdamped springs (`stiffness: 420, damping: 38`).
