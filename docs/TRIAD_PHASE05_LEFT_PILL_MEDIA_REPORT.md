# LiquidTaskbar 2.0 — TRIAD Phase 05: Left Pill Native Windows Media Integration (WinRT SMTC) Report

**Date:** 2026-12-18  
**Scope:** Real Windows System Media Transport Controls (SMTC) integration for the Left Pill (`TriadLeftPill.tsx`, `useTriadMedia.ts`, `win32_media.rs`).  
**Preserved Unchanged:** Right Pill system controls & Liquid Drop animation, Center Dock layout/hover/appearance, glass material, Bug 02 preview animations, and taskbar restoration/watchdog safety. Weather integration and Left Pill Liquid Drop animation remain deferred to Phase 06.

---

## 1. Native API & Dependency Choices

- **Crate Reuse (`src-tauri/Cargo.toml`):** Reused the existing `windows = "0.58"` crate by enabling `"Foundation"`, `"Foundation_Collections"`, `"Media_Control"`, and `"Storage_Streams"` (no external media or HTTP dependencies added).
- **WinRT APIs (`src-tauri/src/win32_media.rs`):**
  - `GlobalSystemMediaTransportControlsSessionManager` (`RequestAsync`, `GetSessions`, `GetCurrentSession`, `CurrentSessionChanged`, `SessionsChanged`).
  - `GlobalSystemMediaTransportControlsSession` (`TryGetMediaPropertiesAsync`, `GetPlaybackInfo`, `GetTimelineProperties`, `TryTogglePlayPauseAsync`, `TrySkipPreviousAsync`, `TrySkipNextAsync`, plus `MediaPropertiesChanged`, `PlaybackInfoChanged`, `TimelinePropertiesChanged` event handlers).
  - `IRandomAccessStreamReference` + `DataReader` for thumbnail artwork decoding.

---

## 2. Session Discovery & Deterministic Selection Policy

Implemented in `select_session_index` / `choose_active_session`:
1. If Windows' `GetCurrentSession()` is actively `Playing`, select it.
2. Otherwise select the first `Playing` session in `GetSessions()`.
3. If no session is playing, prefer `GetCurrentSession()` if non-`Closed`, else retain the previously selected `app_id` if still present and non-`Closed`, else the first `Paused`/`Opened`/`Changing` session.
4. If no session exists, emit empty state (`hasSession: false`).

---

## 3. Event Watcher, Commands, Artwork & Timeline

- **Watcher Lifecycle (`start_media_watcher` / `stop_media_watcher`):** Runs a single shared MTA worker thread (`triad-media-smtc`) that subscribes to manager and active-session WinRT events, coalesces bursts (`30ms`), unregisters old session `EventRegistrationToken`s on session switches, and joins cleanly on `RunEvent::Exit` and `"main"` window close.
- **Tauri Commands (`src-tauri/src/lib.rs`):** `get_media_session`, `media_play_pause`, `media_next`, `media_previous` (executed off the UI thread via `spawn_blocking`, with `COMMAND_IN_FLIGHT` preventing overlapping clicks).
- **Events:**
  - `media-session-updated`: full `TriadMediaState` on session/metadata/artwork changes.
  - `media-playback-updated`: lightweight playback & transport capability payload (no artwork).
  - `media-timeline-updated`: lightweight position/duration payload (no artwork).
- **Artwork Caching:** Thumbnails (capped at `1 MB`, PNG/JPEG/WebP MIME detected) are base64-encoded via `utils::encode_base64` and cached in `ARTWORK_CACHE` keyed by `(appId, title, artist, album)` so playback/timeline events never re-decode artwork. `TriadLeftPill.tsx` resets `artFailed` on track/session changes and falls back cleanly to a `Music2` icon.
- **Timeline:** Reads `Position`, `StartTime`, and `EndTime` from `GetTimelineProperties()`. Frontend (`useTriadMedia.ts`) interpolates `displayPosMs` at `1000ms` **only** when expanded, playing, and `durationMs > 0` (0 CPU when collapsed or paused). Seeking is omitted where unreliable.

---

## 4. UI Implementation (`TriadLeftPill.tsx`, `styles.css`)

- **Collapsed (`34px`):** Subtle indicator dot (`.triad-collapsed-dot.is-playing` accent when actively playing) with track/artist tooltip.
- **Expanded (`296px` target, clamped on narrow monitors):**
  - **Empty state:** Restrained `Music2` fallback icon + `"No media playing"`.
  - **Active session:** `34×34` rounded artwork, truncated `title` + `artist`/`album`, `Previous` / `Play`/`Pause` / `Next` buttons (disabled when unsupported or `commandPending`), and a `2px` bottom progress bar when `hasTimeline`.

---

## 5. Verification Results

### Live SMTC QA (`triad_phase05_qa.ps1`)
- **Real Media Session Discovered:** `has=True`, `count=2` simultaneous sessions, selected `Spotify.exe` (`title="PLAYING WITH FIRE"`, `artist="BLACKPINK"`, `status="paused"`, `artLen=24246`, `durMs=191289`, `canPlay=True`, `canPrev=True`, `canNext=True`).
- **Real Transport Control:** `media_play_pause` returned `invoked=True` and transitioned Spotify from `paused` → `playing` (`changed=True`), then restored back to `paused`.
- **Layout, Click-Through & Multi-Monitor:** Center Dock remained stationary (`centerX=533`), `16px` Left↔Center gap remained click-through (`gapClicks=1`), secondary monitor (`DISPLAY6`) clamped cleanly (`secLeftW=265`, truncated `"PLAYING WITH ..."`), and `activeContexts=1`, `contextLost=false`.
- **Screenshots Captured (`scratch/triad_p5_qa/`):** `left_media_dark.png`, `left_media_bright.png`, `left_media_secondary.png`.

### Regression Suites Run After Final Edit
- `npm run check`: **Passed** (`tsc --noEmit`, `vite build`, `test:lut`, `test:webgl`, `test:migration`, `test:motion`).
- `cargo test --manifest-path src-tauri\Cargo.toml`: **Passed** (`55` lib tests passed including `session_selection_prefers_playing_then_current_then_retained_paused`, `2` hardware/interactive ignored; `1` watchdog test passed).
- `scripts/qa/phase3-preview-qa.ps1`: **Passed** (`finalReg=34`, `finalUnreg=34`, `wglCreations=2->2`).
- `scripts/qa/phase4c-multimon-qa.ps1`: **`PHASE4C_MULTIMON_QA_PASSED`** (`dockCount=2`, `orphans=0`).

---

## 6. Known Limitations
- `Next` / `Previous` buttons and missing-artwork / empty-session transitions are implemented and verified in code/unit tests; live QA exercised `media_play_pause` against Spotify (`count=2` active SMTC sessions) without skipping the user's queued track.
- Left Pill Liquid Drop animation and weather integration are deferred to Phase 06.
