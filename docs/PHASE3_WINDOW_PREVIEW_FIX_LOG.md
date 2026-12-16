# LiquidTaskbar 2.0 — Phase 3 Fix Log

Root-cause defects discovered and fixed during Phase 3 implementation and live Windows 11 verification:

---

## FIX-P3-01: First-Hover Preview Window Invisibility (`prevVis=False`, `reg=0`)

- **Symptom:** On the very first dock icon hover after launch, `main` state transitioned to `"open"` and `"preview"` rendered 5 slots, yet `[IsWindowVisible(preview_hwnd)]` remained `false` and `DwmRegisterThumbnail` registration stayed `0`.
- **Root Cause:** `WindowPreviewPanel.tsx` subscribed a `window.addEventListener("resize", () => syncNativeSlots(1))` handler unconditionally, and `syncNativeSlots` called `invoke("hide_window_previews")` whenever `!session.open`. Because `"preview"` initializes at `360x220` (`tauri.conf.json`), `position_and_show_preview_window`'s `SetWindowPos` resize fired `resize` *before* `"preview-render"` (`open: true`) arrived, hiding the preview window mid-open.
- **Fix:** Guarded `onResize` in `src/components/preview/WindowPreviewPanel.tsx` to run only when `session.open && session.windows.length > 0`, and removed `hide_window_previews` from `syncNativeSlots` (leaving window hiding strictly under `usePreviewStateMachine.ts` dismissal/activation paths).
- **Verification:** Confirmed `prevVis=True`, `activeThumbs=2`, `hostCreations=1`, `reg=2`, `unreg=0` on first hover in `scripts/qa/phase3-preview-qa.ps1`.

---

## FIX-P3-02: Dock-to-Preview Pointer Bridge Gap Drop (`insideStayedOpen=False`)

- **Symptom:** Moving the cursor across the outer margin between the dock pill and `"preview"` occasionally missed `WindowPreviewPanel`'s inner `onMouseEnter`, allowing the `185ms` `scheduleDismiss` timer to close the panel.
- **Root Cause:** Mouse enter/leave listeners were bound to `.window-preview-panel` inside `WindowPreviewPanel.tsx` instead of the full `.window-preview-shell` window container in `PreviewWindowApp.tsx`, and fast cursor transitions over the `focusable: false` window edge could skip initial `mouseenter` delivery.
- **Fix:** Moved pointer tracking to `.window-preview-shell` in `src/components/preview/PreviewWindowApp.tsx` with deduplicated `insideRef` emission triggered by both `onMouseEnter` and `onMouseMove`, resetting cleanly on `onMouseLeave` and `preview-render` close payloads.
- **Verification:** Confirmed `P3_BRIDGE_SWEEP: insideStayedOpen=True regAfterSweep=2` in `scripts/qa/phase3-preview-qa.ps1`.

---

## FIX-P3-03: Hidden `"preview"` Window Left Process Alive After `"main"` Closed

- **Symptom:** Sending `WM_CLOSE` to the `"main"` dock HWND (`PostMessage($dockHwnd, 0x0010, ...)`) closed `"main"` cleanly, but `liquid-taskbar.exe` did not exit and held `single_mutex`, blocking clean restart (`stage721-interactive-multimon.ps1` `D5`).
- **Root Cause:** In Tauri v2 with two configured windows (`"main"` + `"preview"` created with `"visible": false`), `RunEvent::Exit` does not fire until all WebviewWindows are destroyed; closing `"main"` left hidden `"preview"` alive.
- **Fix:** Added a `RunEvent::WindowEvent` match arm in `src-tauri/src/lib.rs` for `WindowEvent::CloseRequested { .. } | WindowEvent::Destroyed` when `label == "main"`, executing deterministic `dwm_preview::shutdown_preview_host()`, hook/worker/shell restoration, and `app_handle.exit(0)`.
- **Verification:** Confirmed clean shutdown (`D_PERSIST_RESTART: persistedCornerRadius=19`, `STAGE721_INTERACTIVE_MULTIMON_PASS`, and `Packaged Clean Shutdown: exited=True exitCode=0 orphans=0` in `smoke-release.ps1`).

---

## FIX-P3-04: Background Text Bleed-Through Behind Preview Header

- **Symptom:** Over dense light/dark text in underlying windows, `.window-preview-panel` (`0.78 / 0.82` opacity) allowed crisp background text to reduce header title contrast.
- **Fix:** Calibrated dark frosted panel gradient alpha to `0.89 / 0.93` and light backdrop panel gradient alpha to `0.91 / 0.94` in `src/styles.css` while preserving distinct frosted translucency and light-backdrop contrast.

---

## FIX-P3-05: Multi-WebView CDP Tab Selection & `D5` WebView2 Restart Isolation in QA Harness

- **Symptom:** Existing CDP QA scripts selected the first `type == "page"` target from `/json`, intermittently attaching to `?window=preview` instead of `"main"` after Phase 3 introduced the `"preview"` WebViewWindow.
- **Fix:** Updated CDP page selection filters in `scripts/qa/{phase1-motion-qa,phase2-optical-qa,stage73-probes-bc-h,stage721-renderer-stress,stage721-interactive-multimon,stage73-graphics-motion}.ps1` to exclude `*window=preview*`, and updated `stage721-interactive-multimon.ps1` `D5` to drain `com.liquidtaskbar.app` WebView2 child processes cleanly across app restart (`9234` → `9236`).

---

## FIX-P3-06: Async `preview-pointer { inside: false }` Canceling Dock Icon Switch

- **Symptom:** After moving the cursor inside `"preview"` (`pointerInsidePreviewRef = true`) and then moving directly to a different dock icon (Notepad), `phase3-preview-qa.ps1` occasionally reported `npCount=0` (`preview` closed instead of switching).
- **Root Cause:** On the new dock icon's `onHoverAppIcon`, `"main"` cleared `pointerInsidePreviewRef` and scheduled `openTimerRef` (`45ms` switch debounce), while `"preview"`'s asynchronous `emitTo("main", "preview-pointer", { inside: false })` arrived a few milliseconds later when `statusRef` was still `"open"`, triggering `scheduleDismiss()` which cleared `openTimerRef` and dismissed the session.
- **Fix:** Added `pointerInDockIconRef` tracking in `src/motion/usePreviewStateMachine.ts` (`onHoverAppIcon` sets `true`, `onLeaveAppIcon` sets `false`). The `preview-pointer` `inside: false` listener now triggers `scheduleDismiss()` only when `!pointerInDockIconRef.current && openTimerRef.current === null`.
- **Verification:** Re-ran `scripts/qa/phase3-preview-qa.ps1`; switching directly from `qa_dummy_app.exe` preview panel to Notepad succeeded cleanly (`P3_BRIDGE_SWEEP: insideStayedOpen=True regAfterSweep=2 npCount=14 cmdCount=2`).

---

## Native Taskbar Restoration Fixes Verified Prior to Resumption

For native shell restoration defects (`BUG-RES-01` through `BUG-RES-08` in `win32_shell.rs`, `taskbar_watchdog.rs`, and `lib.rs` — including serialized `TASKBAR_OP_LOCK`, joinable event-driven `tray_guard`, `is_window_responsive` + ordered synchronous `ShowWindow(..., SW_HIDE)`, main-thread `reposition_dock_if_display_changed`, `--dock-hwnd` `ABM_REMOVE`, and poisoned fullscreen work-area fallback), see [TASKBAR_RESTORATION_ROOT_CAUSE.md](file:///D:/LiquidTaskbar/docs/TASKBAR_RESTORATION_ROOT_CAUSE.md) and [TASKBAR_RESTORATION_FIX.md](file:///D:/LiquidTaskbar/docs/TASKBAR_RESTORATION_FIX.md).
