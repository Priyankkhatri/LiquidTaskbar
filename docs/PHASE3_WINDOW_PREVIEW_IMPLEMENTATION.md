# LiquidTaskbar 2.0 — Phase 3: Window Intelligence & Live Previews Implementation

**Platform:** Windows 11 26H2 (64-bit)  
**Baseline:** Stage 7.4 DXGI Backdrop + Phase 1 Motion Foundation + Phase 2 Liquid Frost Material  
**Status:** Complete & Packaged

---

## 1. Dual-Layer Coordinated Host

To render genuine live Windows Desktop Window Manager (`DWM`) thumbnails alongside Liquid Frost glass chrome without resizing the main `60px` dock WebView (or triggering FBO reallocations):

1. **Secondary Tauri WebviewWindow (`"preview"`):**
   - Configured in `src-tauri/tauri.conf.json` (`visible: false`, `transparent: true`, `focusable: false`, `skipTaskbar: true`, `alwaysOnTop: true`, `url: "index.html?window=preview"`).
   - Capabilities granted cleanly to `["main", "preview"]` in `src-tauri/capabilities/default.json`.
   - Styled with `apply_toolwindow_style` (`WS_EX_TOOLWINDOW`) and synchronized with `sync_preview_display_affinity()` (`WDA_EXCLUDEFROMCAPTURE` / `WDA_NONE`) via `src-tauri/src/win32_shell.rs`.
2. **Native Win32 `DwmThumbnailHost` (`src-tauri/src/dwm_preview.rs`):**
   - Lazily spawned on a dedicated Win32 message-pump thread (`ensure_preview_host_thread`), destroyed deterministically on `RunEvent::Exit`, `main` close, and `restore_shell_on_termination()`.
   - Layered pass-through top-most tool window (`WS_POPUP | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT | WS_EX_LAYERED`, `SetLayeredWindowAttributes(..., 255, LWA_ALPHA)`, `DwmExtendFrameIntoClientArea(-1)`).
   - Applies a union `SetWindowRgn` (`CreateRoundRectRgn`) matching only the active preview card thumbnail slots (`data-thumb-slot`) in physical desktop pixels (`GetDpiForWindow` scaled), keeping card titles, headers, margins, and close `×` buttons unobstructed and allowing all hover/click events to reach `"preview"` seamlessly.
   - Manages thumbnail lifetimes via RAII `OwnedThumbnail` (`Drop` calls `DwmUnregisterThumbnail`), queries `DwmQueryThumbnailSourceSize` for aspect-fit letterboxing (`compute_aspect_fit_rect`), and exposes counters via `get_preview_diagnostics`.

---

## 2. Application Window Enumeration, Actions & Safety (`src-tauri/src/win32_windows.rs`, `src-tauri/src/lib.rs`)

- **Enumeration (`list_app_windows` / `enumerate_app_windows`):**
  - Groups open windows by canonical lowercase `exe_path` first (`window_belongs_to_app`), falling back to `process_name` / exact `hwnd`.
  - Excludes LiquidTaskbar's own PID/HWNDs (`main`, `preview`, tooltip, thumbnail host), `taskbar-watchdog.exe`, `WS_EX_TOOLWINDOW`, invisible/cloaked/untitled/shell windows, and deduplicates via `HashSet<isize>`.
- **Actions:**
  - `position_and_show_preview_window`: Computes monitor-clamped (`MonitorFromPoint` / `rcWork`) and DPI-scaled (`GetDpiForWindow`) bounds for bottom and top dock edges (`compute_preview_window_rect`), shows non-activating (`SW_SHOWNOACTIVATE`), and updates `sync_preview_outside_click_bounds` so clicks inside `"preview"` never trigger false outside-click dismissal on `"main"`.
  - `activate_preview_window`: Restores iconic windows (`SW_RESTORE`), brings the target HWND cleanly to foreground, and dismisses the preview host.
  - `close_preview_window`: Sends graceful `WM_CLOSE` via `close_window_checked`; `"main"` polls briefly (`90ms` + up to 10× `110ms` retries) and removes/refreshes the card only after the HWND actually closes.
- **Process Lifecycle Fix (`src-tauri/src/lib.rs`):**
  - Handles `RunEvent::WindowEvent` `CloseRequested | Destroyed` on `"main"` to shut down `dwm_preview`, stop hooks/workers, restore `Shell_TrayWnd`, and invoke `app_handle.exit(0)` so hidden `"preview"` windows never keep a zombie process alive after `"main"` closes.

---

## 3. Frontend Interaction State Machine & Liquid Frost UI

- **`src/motion/usePreviewStateMachine.ts`:**
  - Manages `idle`, `pending_open` (`300ms` delay), `open`, and `pending_close` (`185ms` grace timer for moving cursor between dock icon and preview panel), `45ms` app-switch debounce, monotonic `requestSeqRef` stale-IPC cancellation, `~420ms` open-only live state sync, and immediate dismissal on Escape / outside-click / fullscreen / customizer / context menu.
- **`src/components/preview/PreviewWindowApp.tsx`, `WindowPreviewPanel.tsx`, `PreviewCard.tsx`, `src/styles.css`:**
  - Single-large (`1 window`), horizontal row (`2–4 windows`), and bounded wrap/scroll grid (`>4 windows`) layouts.
  - Liquid Frost translucent glass surface with `is-light-backdrop` adaptive polarity, minimized badge (`Minimize2`) + dimmed opacity (`236`), click-protection guard (`interactiveReady`), keyboard `Enter`/`Space`/`Escape` handling, and motion profile scaling (`subtle` / `balanced` / `expressive` / `reducedMotion`).
  - Pointer bridge (`preview-pointer` event) attached to `.window-preview-shell` (`onMouseEnter` + `onMouseMove` deduplicated via `insideRef` + `onMouseLeave`).

---

## 4. Modified & Created Files

- **Rust:** `src-tauri/Cargo.toml`, `src-tauri/src/dwm_preview.rs`, `src-tauri/src/win32_windows.rs`, `src-tauri/src/win32_shell.rs`, `src-tauri/src/lib.rs`, `src-tauri/tauri.conf.json`, `src-tauri/capabilities/default.json`
- **Frontend:** `src/types.ts`, `src/main.tsx`, `src/App.tsx`, `src/components/DockItem.tsx`, `src/styles.css`, `src/motion/usePreviewStateMachine.ts`, `src/components/preview/PreviewCard.tsx`, `src/components/preview/WindowPreviewPanel.tsx`, `src/components/preview/PreviewWindowApp.tsx`
- **QA & Docs:** `scripts/qa/phase3-preview-qa.ps1`, CDP tab filter updates in `scripts/qa/{phase1-motion-qa,phase2-optical-qa,stage73-probes-bc-h,stage721-renderer-stress,stage721-interactive-multimon,stage73-graphics-motion}.ps1`, `docs/PHASE3_WINDOW_PREVIEW_{ARCHITECTURE,IMPLEMENTATION,QA,FIX_LOG}.md`
