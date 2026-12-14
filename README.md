# LiquidTaskbar

A custom Windows 11 **Liquid Glass** taskbar replacement built with **Tauri v2**, **Rust (Win32 APIs)**, **React 19**, **TypeScript**, and **Framer Motion**.

## Features

- **Real Desktop Backdrop Sampling:** Samples the desktop pixels directly behind/above the dock via GDI `StretchBlt` and renders a blurred, edge-refracted optical glass layer with adaptive light/dark ink (`avgLuma` hysteresis).
- **GPU Hover Physics:** Fixed-dimension `DockItem` containers with cosine distance falloff, `1.16x` scale, `-3px` lift, and overdamped springs (`stiffness: 420, damping: 38`) for zero sibling reflow or overshoot.
- **Win32 Shell Integration:**
  - Hides `Shell_TrayWnd` and releases `WorkingArea` (`ABM_SETSTATE` + `SPI_SETWORKAREA`), restoring everything cleanly on exit.
  - Preserves `Shell_SecondaryTrayWnd` on secondary monitors.
  - Supports both **Floating Pill** and **Docked AppBar** (`SHAppBarMessage`) modes.
  - **Fullscreen Auto-Hide** (`is_foreground_fullscreen`) and **Auto-Hide Dock** with 4px bottom-edge peek.
- **Window Management & Tray:**
  - Stable window ordering (`WINDOW_ORDER`), `DrawIconEx` icon extraction, UWP `ApplicationFrameWindow` filtering.
  - Right-click context menu to **Pin/Unpin** or **Close Window**.
  - Compact media controls (`Prev / Play-Pause / Next`), Wi-Fi, Volume/Mute, Battery %, stacked Time/Date, Notifications (`Win+N`), Quick Settings (`Win+A`), and Show Desktop (`Win+D`).
- **OBS / Screen Recording Friendly:** Visible to OBS Studio and screen capture by default (`WDA_NONE`), with an optional **Hide from Capture** (`WDA_EXCLUDEFROMCAPTURE`) toggle in **Liquid Glass Studio**.

## Development

```powershell
# Launch dev mode (uses D:\DevTools Rust GNU + MinGW toolchain)
.\start-dev.ps1
```

Or manually:
```powershell
npm install
npm run build
npx tauri dev
```
