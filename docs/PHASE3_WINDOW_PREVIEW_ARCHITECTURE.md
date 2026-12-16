# LiquidTaskbar 2.0 — Phase 3: Window Intelligence & Live Preview Architecture

**Platform:** Windows 11 26H2 (64-bit)  
**Baseline:** Stage 7.4 DXGI Backdrop + Phase 1 Motion Foundation + Phase 2 Liquid Frost Material

---

## 1. Existing Architecture Findings

1. **Dock Item Identity (`src-tauri/src/win32_windows.rs`, `src/App.tsx`):**
   - `OpenWindowInfo` already extracts `hwnd`, `title`, `processName`, `exePath`, `isActive`, and cached `iconDataUrl`.
   - `enum_windows_cb` filters invisible windows, `WS_EX_TOOLWINDOW` (unless `WS_EX_APPWINDOW`), owned popups, cloaked UWP/virtual-desktop windows (`DWMWA_CLOAKED`), untitled windows, and system shell classes (`Progman`, `WorkerW`, `Shell_TrayWnd`, `Shell_SecondaryTrayWnd`, bare `Windows.UI.Core.CoreWindow`), and resolves suspended vs active UWP `ApplicationFrameWindow` child `CoreWindow` processes cleanly.
   - `main` (`LiquidTaskbar`) is excluded via `hwnd == ctx.self_hwnd`. Extending this exclusion to also exclude the secondary `preview` WebviewWindow HWND, native `TOOLTIP_HWND`, `DwmThumbnailHost` HWND, and `taskbar-watchdog.exe` (`exe_path` / PID guard) prevents any preview recursion or self-listing.
2. **Foreground Activation & Closing (`win32_windows.rs`):**
   - `activate_or_minimize_window` already restores iconic (`IsIconic`) windows via `SW_RESTORE` and handles foreground restrictions cleanly, though `dock_activate_preview_window(hwnd)` should always activate/bring-to-front rather than toggle-minimize when picking a specific preview card.
   - `close_window` sends non-blocking `PostMessageW(hwnd, WM_CLOSE, ...)` without killing the process.
3. **Why Main Dock Window Must Not Resize For Previews:**
   - Resizing the main dock window from `60px` height to `~260px` on hover triggers `ResizeObserver` in `LiquidGlassSurface.tsx` and forces `LiquidGlassRenderer.resize()` to reallocate 3 WebGL FBOs per hover, conflicting with Phase 1/2 guarantees.

---

## 2. Native DWM Thumbnail Hosting Strategy

### Why WebView2 Direct Hosting Fails
`DwmRegisterThumbnail(hwndDest, hwndSrc)` draws the live DWM texture into `hwndDest`'s legacy compositor layer, beneath Chromium WebView2's `Chrome_WidgetWin` DirectComposition child visual. Frosted glass CSS layers occlude it, while transparent holes reveal the desktop instead of the Liquid Frost backdrop behind cards.

### Chosen Strategy: Dual-Layer Coordinated Native + WebView Preview Host

1. **Layer A — Reusable Secondary Tauri `WebviewWindow` (`label: "preview"`, hidden at startup):**
   - Frameless, transparent, `alwaysOnTop: true`, `skipTaskbar: true`, `focusable: false` (styled with `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` on setup so hovering/clicking never steals focus or triggers dock outside-click dismissal awkwardly).
   - Renders the Liquid Frost rounded glass panel, header/title labels, active/minimized indicators, hover borders, close `×` buttons, keyboard Escape listener, and responsive layout (`single-large`, horizontal row, or bounded wrap/scroll grid).
   - Leaves an exact measured card thumbnail slot (`data-thumb-slot`) per window card and reports slot rectangles via IPC (`update_preview_layout`).

2. **Layer B — Reusable Native Win32 `DwmThumbnailHost` Popup Window (`WS_POPUP | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT`):**
   - Created once lazily on a dedicated Win32 message-pump thread (matching `TOOLTIP_HWND`), destroyed cleanly on `RunEvent::Exit` / `restore_shell_on_termination`.
   - Positioned in **physical desktop pixels** over the exact bounding area of active thumbnail slots, above `"preview"` in Z-order.
   - **Transparency & Click-Through:** Combines per-slot rounded `HRGN` (`CreateRoundRectRgn`) via `SetWindowRgn` so `DwmThumbnailHost` covers **only** the live thumbnail pixels (zero interference over glass padding, card titles, headers, or close buttons), and handles `WM_NCHITTEST -> HTTRANSPARENT` + `WS_EX_TRANSPARENT` so **all** mouse hover/click/wheel events pass directly through the live thumbnail pixels to the React `PreviewCard` underneath.
   - **DWM Resource Ownership (RAII):** `OwnedThumbnail` wraps `HTHUMBNAIL` (`Drop` calls `DwmUnregisterThumbnail`). A single session updates existing thumbnail bounds via `DwmUpdateThumbnailProperties` when hovering cards or when source window aspect ratios change (`DwmQueryThumbnailSourceSize`), and unregisters all handles immediately on dismiss or invalid `IsWindow(src)` detection.

---

## 3. Application Window Identity & Grouping

For a hovered dock item (`exePath`, `processName`, optional `hwnd`):
1. Reuses `EnumWindows` with full visibility, cloaked, owner, toolwindow, and UWP `ApplicationFrameWindow` checks, plus exclusion of own dock/preview/tooltip/host HWNDs and `taskbar-watchdog.exe`.
2. Groups eligible windows belonging to the application by:
   - **Primary key:** Canonical lowercase `exe_path` when available (handles multi-process Chromium/Edge/VS Code apps accurately when all processes share the binary).
   - **Secondary key (when `exe_path` is restricted/empty):** Lowercase `process_name` (`app.exe` fallback excluded unless exact `hwnd` matches).
   - **Metadata returned (`PreviewWindowInfo`):** `hwnd`, `title`, `processName`, `exePath`, `isActive`, `isMinimized`, `monitorLeft`, `monitorTop`, `monitorRight`, `monitorBottom`, `sourceWidth`, `sourceHeight`.
3. Queries are on-demand when a preview session opens and at a low ~400ms interval **only while the preview panel is open** to reflect closed/renamed/minimized source windows without continuous 60/144Hz polling.

---

## 4. Coordinate Mapping & Multi-Monitor / DPI Behavior

- React dock reports originating icon bounds (`relLeft`, `relRight`, `relTop`, `relBottom`) normalized to the main dock window.
- Rust converts dock icon anchor to **physical pixels** using `GetWindowRect(main_hwnd)`, determines the monitor (`MonitorFromPoint(..., MONITOR_DEFAULTTONEAREST)` -> `rcWork` & `rcMonitor`), and scales preview panel logical dimensions by **that monitor's DPI** (`GetDpiForWindow(preview_hwnd) / 96.0`), supporting negative virtual coordinates on `DISPLAY6` (`1440x900`) and primary `DISPLAY1` (`1920x1080`).
- Clamps horizontally and vertically within monitor `rcWork` (falling back cleanly to placing `10px` below a top dock vs `10px` above a bottom dock) so the panel never clips off-screen or spawns on the wrong monitor.
- Thumbnail slot CSS rects `(x, y, width, height)` reported from the `"preview"` DOM are mapped strictly through `GetDpiForWindow(preview_hwnd)` into client physical pixels of `DwmThumbnailHost`, then letterboxed/aspect-fit inside the card slot via `DwmQueryThumbnailSourceSize`.

---

## 5. Interaction State Machine (`src/components/preview/` / `src/App.tsx`)

States: `idle` → `hover_pending` (300ms delay) → `open` ↔ `switching` (immediate refresh when hovering a sibling dock icon while already open) → `closing_pending` (180ms grace timer allowing pointer travel from dock icon → gap → preview panel) → `idle`.
- Stale IPC responses are discarded via monotonic `requestSeqRef`.
- Outside click (`dock-outside-click` hook + preview blur/backdrop), `Escape` key, fullscreen hide, or clicking a preview window triggers immediate dismissal and clean native thumbnail unregistration.
