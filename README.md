# LiquidTaskbar

A custom Windows 11 **Liquid Glass** taskbar replacement built with **Tauri v2**, **Rust (Win32 APIs)**, **React 19**, **TypeScript**, and **Framer Motion**.

## Features

- **Real Desktop Backdrop Sampling & WebGL Liquid Glass:** Samples a `512×48` desktop strip via GDI `StretchBlt` and renders an WebGL 1 biconvex refraction/bevel shader (selectively adapted from `@ybouane/liquidglass` under MIT; see [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)) with default calibrated **`acrylic`** diffusion, optional `none` / `blur` modes, automatic Canvas 2D fallback (`LiquidBackdropCanvas`), and adaptive light/dark ink (`avgLuma` hysteresis).
- **GPU Hover Physics:** Fixed-dimension `DockItem` containers with cosine distance falloff, `1.16x` scale, `-3px` lift, and overdamped springs (`stiffness: 420, damping: 38`) for zero sibling reflow or overshoot.
- **Win32 Shell Integration & Crash Recovery:**
  - Hides `Shell_TrayWnd` (`SW_HIDE`) and expands `WorkingArea` (`SPI_SETWORKAREA`) **without** calling `ABM_SETSTATE` (preserves user auto-hide preference).
  - Out-of-process `taskbar-watchdog.exe` (`src-tauri/src/bin/taskbar_watchdog.rs`) pre-validates PE32+ headers (`MZ`/`PE\0\0`/AMD64/`0x020B`) + `SetErrorMode(SEM_FAILCRITICALERRORS)` before spawn, receives an inherited `PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION` handle (`--parent-handle`, verified via `GetProcessId`), confirms `--ready-event` within `1800ms`, and restores `Shell_TrayWnd` + `SPI_SETWORKAREA` even on `TerminateProcess`, `taskkill /F`, Task Manager End Task, or panic unwind (see [docs/WATCHDOG_ARCHITECTURE.md](docs/WATCHDOG_ARCHITECTURE.md)). If validation/handshake fails, `LiquidTaskbar` stays in Safe Mode without hiding the native taskbar.
  - Preserves `Shell_SecondaryTrayWnd` on secondary monitors.
  - Supports both **Floating Pill** and **Docked AppBar** (`SHAppBarMessage`) modes on **Bottom** or **Top** edge.
  - **Fullscreen Auto-Hide** (`is_foreground_fullscreen`) and **Auto-Hide Dock** with 4px bottom-edge peek and Rust edge-triggered wake (`dock-env-refresh`).
- **Window Management & Tray:**
  - Start Menu (`Win`), Windows Search (`Win+S`), and **Task View** (`Win+Tab`).
  - Stable window ordering (`WINDOW_ORDER`), `DrawIconEx` icon extraction, UWP `ApplicationFrameWindow` filtering.
  - Right-click context menu to **Pin/Unpin** or **Close Window** (middle-click also triggers quick action).
  - Compact media controls (`Prev / Play-Pause / Next`), Wi-Fi, Volume (click to mute, **scroll wheel to adjust**), Battery %, stacked Time/Date, Notifications (`Win+N`), Quick Settings (`Win+A`), and Show Desktop (`Win+D`).
  - **Start with Windows** registry toggle (`HKCU\...\Run`) and **Reset Defaults** in Liquid Glass Studio.
- **OBS / Screen Recording Friendly:** Visible to OBS Studio and screen capture by default (`WDA_NONE`), with an optional **Hide from Capture** (`WDA_EXCLUDEFROMCAPTURE`) toggle in **Liquid Glass Studio**.

## Requirements

- **OS:** Windows 11 (uses Win32 `Shell_TrayWnd`, `SPI_SETWORKAREA`, `SHAppBarMessage`, GDI `StretchBlt`, and `SetWindowDisplayAffinity`).
- **Runtime:** Microsoft Edge WebView2 Runtime (built into Windows 11) with WebGL 1 hardware acceleration (automatic Canvas 2D fallback if WebGL is unavailable or lost).
- **Build Toolchain (from source):** Node.js 18+ / npm, Rust toolchain (`D:\DevTools\rustup` / `x86_64-pc-windows-gnu`), and MinGW-w64 (`D:\DevTools\mingw64\bin`) or MSVC C++ Build Tools.

## Development & Release Build

```powershell
# Launch dev mode (uses D:\DevTools Rust GNU + MinGW toolchain)
.\start-dev.ps1

# Build standalone release executables & portable package (dist-package\LiquidTaskbar-win64 + .zip)
.\build-release.ps1

# Stage portable package only (after cargo build --release --bins)
.\scripts\package-portable.ps1

# Verify packaged portable distribution smoke + fail-closed recovery
powershell -ExecutionPolicy Bypass -File .\scripts\qa\smoke-release.ps1

# Run full automated frontend + shader + migration checks
npm run check
```

Or manually:
```powershell
npm install
npm run build
npx tauri dev
```

## License & Attribution

See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for full MIT attribution of shader modules adapted from `@ybouane/liquidglass`.
