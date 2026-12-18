use serde::Serialize;
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Condvar, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tauri::Emitter;
use windows::Foundation::{EventRegistrationToken, TypedEventHandler};
use windows::Media::Control::{
    CurrentSessionChangedEventArgs, GlobalSystemMediaTransportControlsSession,
    GlobalSystemMediaTransportControlsSessionManager,
    GlobalSystemMediaTransportControlsSessionPlaybackStatus, MediaPropertiesChangedEventArgs,
    PlaybackInfoChangedEventArgs, SessionsChangedEventArgs, TimelinePropertiesChangedEventArgs,
};
use windows::Storage::Streams::{Buffer, DataReader, InputStreamOptions};
use windows::Win32::System::Com::{CoInitializeEx, CoUninitialize, COINIT_MULTITHREADED};

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadMediaState {
    pub has_session: bool,
    pub app_id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub playback_status: String,
    pub can_play: bool,
    pub can_pause: bool,
    pub can_previous: bool,
    pub can_next: bool,
    pub artwork_data_url: Option<String>,
    pub position_ms: u64,
    pub duration_ms: u64,
    pub has_timeline: bool,
    pub last_updated_epoch_ms: u64,
    pub session_count: usize,
}

impl Default for TriadMediaState {
    fn default() -> Self {
        Self {
            has_session: false,
            app_id: String::new(),
            title: String::new(),
            artist: String::new(),
            album: String::new(),
            playback_status: "closed".to_string(),
            can_play: false,
            can_pause: false,
            can_previous: false,
            can_next: false,
            artwork_data_url: None,
            position_ms: 0,
            duration_ms: 0,
            has_timeline: false,
            last_updated_epoch_ms: 0,
            session_count: 0,
        }
    }
}

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadMediaPlaybackPayload {
    pub has_session: bool,
    pub playback_status: String,
    pub can_play: bool,
    pub can_pause: bool,
    pub can_previous: bool,
    pub can_next: bool,
    pub session_count: usize,
}

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadMediaTimelinePayload {
    pub position_ms: u64,
    pub duration_ms: u64,
    pub has_timeline: bool,
    pub last_updated_epoch_ms: u64,
}

struct ComGuard {
    should_uninit: bool,
}

impl Drop for ComGuard {
    fn drop(&mut self) {
        if self.should_uninit {
            unsafe {
                CoUninitialize();
            }
        }
    }
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn status_to_string(s: GlobalSystemMediaTransportControlsSessionPlaybackStatus) -> &'static str {
    match s {
        GlobalSystemMediaTransportControlsSessionPlaybackStatus::Playing => "playing",
        GlobalSystemMediaTransportControlsSessionPlaybackStatus::Paused => "paused",
        GlobalSystemMediaTransportControlsSessionPlaybackStatus::Stopped => "stopped",
        GlobalSystemMediaTransportControlsSessionPlaybackStatus::Changing => "changing",
        GlobalSystemMediaTransportControlsSessionPlaybackStatus::Opened => "opened",
        _ => "closed",
    }
}

pub fn select_session_index(
    current_idx: Option<usize>,
    prev_app_id: &str,
    sessions: &[(String, &'static str)],
) -> Option<usize> {
    if sessions.is_empty() {
        return None;
    }
    if let Some(ci) = current_idx {
        if sessions.get(ci).map(|s| s.1) == Some("playing") {
            return Some(ci);
        }
    }
    if let Some(pi) = sessions.iter().position(|s| s.1 == "playing") {
        return Some(pi);
    }
    if let Some(ci) = current_idx {
        if sessions.get(ci).map(|s| s.1) != Some("closed") {
            return Some(ci);
        }
    }
    if !prev_app_id.is_empty() {
        if let Some(ri) = sessions
            .iter()
            .position(|s| s.0.eq_ignore_ascii_case(prev_app_id) && s.1 != "closed")
        {
            return Some(ri);
        }
    }
    sessions
        .iter()
        .position(|s| s.1 == "paused" || s.1 == "opened" || s.1 == "changing")
        .or(Some(0))
}

static MEDIA_STATE: OnceLock<Mutex<TriadMediaState>> = OnceLock::new();
static ARTWORK_CACHE: OnceLock<Mutex<HashMap<String, Option<String>>>> = OnceLock::new();
static WATCHER_STARTED: AtomicBool = AtomicBool::new(false);
static WATCHER_STOP: AtomicBool = AtomicBool::new(false);
static WATCHER_WAKE: OnceLock<(Mutex<u8>, Condvar)> = OnceLock::new();
static WATCHER_HANDLE: OnceLock<Mutex<Option<JoinHandle<()>>>> = OnceLock::new();
static COMMAND_IN_FLIGHT: AtomicBool = AtomicBool::new(false);

const WAKE_SESSION: u8 = 1;
const WAKE_PLAYBACK: u8 = 2;
const WAKE_TIMELINE: u8 = 4;

fn cached_state() -> &'static Mutex<TriadMediaState> {
    MEDIA_STATE.get_or_init(|| Mutex::new(TriadMediaState::default()))
}

fn artwork_cache() -> &'static Mutex<HashMap<String, Option<String>>> {
    ARTWORK_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn wake_pair() -> &'static (Mutex<u8>, Condvar) {
    WATCHER_WAKE.get_or_init(|| (Mutex::new(0), Condvar::new()))
}

fn signal_wake(flags: u8) {
    let (lock, cvar) = wake_pair();
    if let Ok(mut g) = lock.lock() {
        *g |= flags;
        cvar.notify_all();
    }
}

fn detect_image_mime(bytes: &[u8]) -> &'static str {
    if bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
        "image/png"
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        "image/jpeg"
    } else if bytes.starts_with(b"RIFF") && bytes.len() >= 12 && &bytes[8..12] == b"WEBP" {
        "image/webp"
    } else {
        "image/png"
    }
}

fn read_artwork_data_url(
    session: &GlobalSystemMediaTransportControlsSession,
    cache_key: &str,
) -> Option<String> {
    if let Ok(cache) = artwork_cache().lock() {
        if let Some(hit) = cache.get(cache_key) {
            return hit.clone();
        }
    }

    let props = session.TryGetMediaPropertiesAsync().ok()?.get().ok()?;
    let thumb_ref = props.Thumbnail().ok()?;
    let stream = thumb_ref.OpenReadAsync().ok()?.get().ok()?;
    let size = stream.Size().ok()?.min(1_048_576) as u32; // cap at 1 MB
    if size == 0 {
        return None;
    }
    let buf = Buffer::Create(size).ok()?;
    let read_op = stream
        .ReadAsync(&buf, size, InputStreamOptions::ReadAhead)
        .ok()?;
    let filled = read_op.get().ok()?;
    let len = filled.Length().ok()? as usize;
    if len == 0 {
        return None;
    }
    let reader = DataReader::FromBuffer(&filled).ok()?;
    let mut bytes = vec![0u8; len];
    reader.ReadBytes(&mut bytes).ok()?;
    let mime = detect_image_mime(&bytes);
    let data_url = format!("data:{};base64,{}", mime, crate::utils::encode_base64(&bytes));

    if let Ok(mut cache) = artwork_cache().lock() {
        if cache.len() >= 24 {
            cache.clear();
        }
        cache.insert(cache_key.to_string(), Some(data_url.clone()));
    }
    Some(data_url)
}

fn choose_active_session(
    manager: &GlobalSystemMediaTransportControlsSessionManager,
    prev_app_id: &str,
) -> Option<(GlobalSystemMediaTransportControlsSession, usize)> {
    let list = manager.GetSessions().ok()?;
    let count = list.Size().ok()? as usize;
    if count == 0 {
        return None;
    }
    let cur_app = manager
        .GetCurrentSession()
        .ok()
        .and_then(|s| s.SourceAppUserModelId().ok().map(|h| h.to_string()));

    let mut sessions = Vec::with_capacity(count);
    let mut summaries = Vec::with_capacity(count);
    let mut current_idx = None;
    for i in 0..count {
        if let Ok(s) = list.GetAt(i as u32) {
            let app_id = s
                .SourceAppUserModelId()
                .map(|h| h.to_string())
                .unwrap_or_default();
            let pb = s
                .GetPlaybackInfo()
                .ok()
                .and_then(|p| p.PlaybackStatus().ok())
                .map(status_to_string)
                .unwrap_or("closed");
            if current_idx.is_none() && cur_app.as_deref() == Some(app_id.as_str()) {
                current_idx = Some(sessions.len());
            }
            summaries.push((app_id, pb));
            sessions.push(s);
        }
    }
    let chosen = select_session_index(current_idx, prev_app_id, &summaries)?;
    sessions.into_iter().nth(chosen).map(|s| (s, count))
}

fn read_session_snapshot(
    session: &GlobalSystemMediaTransportControlsSession,
    session_count: usize,
    include_artwork: bool,
) -> TriadMediaState {
    let app_id = session
        .SourceAppUserModelId()
        .map(|h| h.to_string())
        .unwrap_or_default();

    let (title, artist, album) = session
        .TryGetMediaPropertiesAsync()
        .ok()
        .and_then(|op| op.get().ok())
        .map(|p| {
            (
                p.Title().map(|s| s.to_string()).unwrap_or_default(),
                p.Artist().map(|s| s.to_string()).unwrap_or_default(),
                p.AlbumTitle().map(|s| s.to_string()).unwrap_or_default(),
            )
        })
        .unwrap_or_default();

    let (playback_status, can_play, can_pause, can_previous, can_next) = session
        .GetPlaybackInfo()
        .ok()
        .map(|pb| {
            let st = pb
                .PlaybackStatus()
                .map(status_to_string)
                .unwrap_or("closed")
                .to_string();
            let (cp, cpa, cpr, cn) = pb
                .Controls()
                .ok()
                .map(|c| {
                    (
                        c.IsPlayEnabled().unwrap_or(false),
                        c.IsPauseEnabled().unwrap_or(false),
                        c.IsPreviousEnabled().unwrap_or(false),
                        c.IsNextEnabled().unwrap_or(false),
                    )
                })
                .unwrap_or((false, false, false, false));
            (st, cp, cpa, cpr, cn)
        })
        .unwrap_or_else(|| ("closed".to_string(), false, false, false, false));

    let (position_ms, duration_ms, has_timeline) = session
        .GetTimelineProperties()
        .ok()
        .map(|tl| {
            // WinRT TimeSpan.Duration is in 100-nanosecond units
            let pos = tl.Position().map(|t| (t.Duration.max(0) / 10_000) as u64).unwrap_or(0);
            let start = tl.StartTime().map(|t| (t.Duration.max(0) / 10_000) as u64).unwrap_or(0);
            let end = tl.EndTime().map(|t| (t.Duration.max(0) / 10_000) as u64).unwrap_or(0);
            let dur = end.saturating_sub(start);
            let rel_pos = pos.saturating_sub(start).min(dur);
            (rel_pos, dur, dur > 0)
        })
        .unwrap_or((0, 0, false));

    let artwork_data_url = if include_artwork {
        let key = format!("{}|{}|{}|{}", app_id, title, artist, album);
        read_artwork_data_url(session, &key)
    } else {
        None
    };

    TriadMediaState {
        has_session: true,
        app_id,
        title,
        artist,
        album,
        playback_status,
        can_play,
        can_pause,
        can_previous,
        can_next,
        artwork_data_url,
        position_ms,
        duration_ms,
        has_timeline,
        last_updated_epoch_ms: now_epoch_ms(),
        session_count,
    }
}

pub fn get_media_session() -> TriadMediaState {
    if let Ok(g) = cached_state().lock() {
        if g.has_session || WATCHER_STARTED.load(Ordering::Acquire) {
            return g.clone();
        }
    }
    unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        let _com = ComGuard {
            should_uninit: hr.is_ok(),
        };
        if let Ok(op) = GlobalSystemMediaTransportControlsSessionManager::RequestAsync() {
            if let Ok(mgr) = op.get() {
                if let Some((sess, cnt)) = choose_active_session(&mgr, "") {
                    let st = read_session_snapshot(&sess, cnt, true);
                    if let Ok(mut g) = cached_state().lock() {
                        *g = st.clone();
                    }
                    return st;
                }
            }
        }
    }
    TriadMediaState::default()
}

pub fn invoke_media_command(action: &str) -> bool {
    if COMMAND_IN_FLIGHT.swap(true, Ordering::AcqRel) {
        return false;
    }
    let result = unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        let _com = ComGuard {
            should_uninit: hr.is_ok(),
        };
        let prev_app = cached_state()
            .lock()
            .map(|g| g.app_id.clone())
            .unwrap_or_default();
        let ok = GlobalSystemMediaTransportControlsSessionManager::RequestAsync()
            .ok()
            .and_then(|op| op.get().ok())
            .and_then(|mgr| choose_active_session(&mgr, &prev_app))
            .and_then(|(sess, _)| {
                let res = match action {
                    "prev" => sess.TrySkipPreviousAsync().ok()?.get().ok(),
                    "next" => sess.TrySkipNextAsync().ok()?.get().ok(),
                    _ => sess.TryTogglePlayPauseAsync().ok()?.get().ok(),
                };
                res
            })
            .unwrap_or(false);
        ok
    };
    COMMAND_IN_FLIGHT.store(false, Ordering::Release);
    if result {
        signal_wake(WAKE_PLAYBACK | WAKE_TIMELINE);
    }
    result
}

struct SessionSub {
    session: GlobalSystemMediaTransportControlsSession,
    app_id: String,
    tok_media: Option<EventRegistrationToken>,
    tok_pb: Option<EventRegistrationToken>,
    tok_tl: Option<EventRegistrationToken>,
}

impl SessionSub {
    fn unregister(self) {
        if let Some(t) = self.tok_media {
            let _ = self.session.RemoveMediaPropertiesChanged(t);
        }
        if let Some(t) = self.tok_pb {
            let _ = self.session.RemovePlaybackInfoChanged(t);
        }
        if let Some(t) = self.tok_tl {
            let _ = self.session.RemoveTimelinePropertiesChanged(t);
        }
    }
}

fn subscribe_session(session: GlobalSystemMediaTransportControlsSession, app_id: String) -> SessionSub {
    let tok_media = session
        .MediaPropertiesChanged(&TypedEventHandler::<
            GlobalSystemMediaTransportControlsSession,
            MediaPropertiesChangedEventArgs,
        >::new(|_, _| {
            signal_wake(WAKE_SESSION);
            Ok(())
        }))
        .ok();
    let tok_pb = session
        .PlaybackInfoChanged(&TypedEventHandler::<
            GlobalSystemMediaTransportControlsSession,
            PlaybackInfoChangedEventArgs,
        >::new(|_, _| {
            signal_wake(WAKE_PLAYBACK);
            Ok(())
        }))
        .ok();
    let tok_tl = session
        .TimelinePropertiesChanged(&TypedEventHandler::<
            GlobalSystemMediaTransportControlsSession,
            TimelinePropertiesChangedEventArgs,
        >::new(|_, _| {
            signal_wake(WAKE_TIMELINE);
            Ok(())
        }))
        .ok();
    SessionSub {
        session,
        app_id,
        tok_media,
        tok_pb,
        tok_tl,
    }
}

pub fn start_media_watcher(app: tauri::AppHandle) {
    if WATCHER_STARTED.swap(true, Ordering::AcqRel) {
        return;
    }
    WATCHER_STOP.store(false, Ordering::Release);
    let handle = std::thread::Builder::new()
        .name("triad-media-smtc".into())
        .spawn(move || unsafe {
            let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
            let _com = ComGuard {
                should_uninit: hr.is_ok(),
            };

            let Ok(mgr_op) = GlobalSystemMediaTransportControlsSessionManager::RequestAsync() else {
                WATCHER_STARTED.store(false, Ordering::Release);
                return;
            };
            let Ok(manager) = mgr_op.get() else {
                WATCHER_STARTED.store(false, Ordering::Release);
                return;
            };

            let tok_cur = manager
                .CurrentSessionChanged(&TypedEventHandler::<
                    GlobalSystemMediaTransportControlsSessionManager,
                    CurrentSessionChangedEventArgs,
                >::new(|_, _| {
                    signal_wake(WAKE_SESSION);
                    Ok(())
                }))
                .ok();
            let tok_sess = manager
                .SessionsChanged(&TypedEventHandler::<
                    GlobalSystemMediaTransportControlsSessionManager,
                    SessionsChangedEventArgs,
                >::new(|_, _| {
                    signal_wake(WAKE_SESSION);
                    Ok(())
                }))
                .ok();

            let mut sub: Option<SessionSub> = None;
            let mut last_state = TriadMediaState::default();

            let mut sync_once = |flags: u8| {
                let prev_app = last_state.app_id.clone();
                if let Some((sess, count)) = choose_active_session(&manager, &prev_app) {
                    let app_id = sess
                        .SourceAppUserModelId()
                        .map(|h| h.to_string())
                        .unwrap_or_default();
                    let session_switched = sub.as_ref().map(|s| s.app_id != app_id).unwrap_or(true);
                    if session_switched {
                        if let Some(old) = sub.take() {
                            old.unregister();
                        }
                        sub = Some(subscribe_session(sess.clone(), app_id));
                    }

                    let need_session = session_switched || (flags & WAKE_SESSION) != 0 || !last_state.has_session;
                    let next = read_session_snapshot(&sess, count, true);
                    let meta_changed = session_switched
                        || next.title != last_state.title
                        || next.artist != last_state.artist
                        || next.album != last_state.album
                        || next.artwork_data_url != last_state.artwork_data_url
                        || !last_state.has_session;
                    let pb_changed = next.playback_status != last_state.playback_status
                        || next.can_play != last_state.can_play
                        || next.can_pause != last_state.can_pause
                        || next.can_previous != last_state.can_previous
                        || next.can_next != last_state.can_next
                        || next.session_count != last_state.session_count;
                    let tl_changed = next.position_ms != last_state.position_ms
                        || next.duration_ms != last_state.duration_ms
                        || next.has_timeline != last_state.has_timeline;

                    if let Ok(mut g) = cached_state().lock() {
                        *g = next.clone();
                    }
                    if need_session || meta_changed {
                        let _ = app.emit("media-session-updated", &next);
                    } else if pb_changed {
                        let _ = app.emit(
                            "media-playback-updated",
                            &TriadMediaPlaybackPayload {
                                has_session: next.has_session,
                                playback_status: next.playback_status.clone(),
                                can_play: next.can_play,
                                can_pause: next.can_pause,
                                can_previous: next.can_previous,
                                can_next: next.can_next,
                                session_count: next.session_count,
                            },
                        );
                    }
                    if tl_changed && !(need_session || meta_changed) {
                        let _ = app.emit(
                            "media-timeline-updated",
                            &TriadMediaTimelinePayload {
                                position_ms: next.position_ms,
                                duration_ms: next.duration_ms,
                                has_timeline: next.has_timeline,
                                last_updated_epoch_ms: next.last_updated_epoch_ms,
                            },
                        );
                    }
                    last_state = next;
                } else if last_state.has_session {
                    if let Some(old) = sub.take() {
                        old.unregister();
                    }
                    last_state = TriadMediaState::default();
                    if let Ok(mut g) = cached_state().lock() {
                        *g = last_state.clone();
                    }
                    let _ = app.emit("media-session-updated", &last_state);
                }
            };

            sync_once(WAKE_SESSION);
            let (lock, cvar) = wake_pair();
            while !WATCHER_STOP.load(Ordering::Acquire) {
                let mut flags = 0u8;
                if let Ok(mut g) = lock.lock() {
                    if *g == 0 && !WATCHER_STOP.load(Ordering::Acquire) {
                        let (ng, _) = cvar.wait_timeout(g, Duration::from_secs(30)).unwrap();
                        g = ng;
                    }
                    flags = *g;
                    *g = 0;
                }
                if WATCHER_STOP.load(Ordering::Acquire) {
                    break;
                }
                if flags != 0 {
                    std::thread::sleep(Duration::from_millis(30));
                    if let Ok(mut g) = lock.lock() {
                        flags |= *g;
                        *g = 0;
                    }
                    if WATCHER_STOP.load(Ordering::Acquire) {
                        break;
                    }
                    sync_once(flags);
                }
            }

            if let Some(old) = sub.take() {
                old.unregister();
            }
            if let Some(t) = tok_cur {
                let _ = manager.RemoveCurrentSessionChanged(t);
            }
            if let Some(t) = tok_sess {
                let _ = manager.RemoveSessionsChanged(t);
            }
        });

    if let Ok(h) = handle {
        if let Ok(mut g) = WATCHER_HANDLE.get_or_init(|| Mutex::new(None)).lock() {
            *g = Some(h);
        }
    } else {
        WATCHER_STARTED.store(false, Ordering::Release);
    }
}

pub fn stop_media_watcher() {
    WATCHER_STOP.store(true, Ordering::Release);
    signal_wake(WAKE_SESSION);
    if let Ok(mut g) = WATCHER_HANDLE.get_or_init(|| Mutex::new(None)).lock() {
        if let Some(h) = g.take() {
            let _ = h.join();
        }
    }
    WATCHER_STARTED.store(false, Ordering::Release);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_selection_prefers_playing_then_current_then_retained_paused() {
        let s = vec![
            ("Edge.exe".to_string(), "paused"),
            ("Spotify.exe".to_string(), "playing"),
        ];
        assert_eq!(select_session_index(Some(0), "Edge.exe", &s), Some(1));

        let all_paused = vec![
            ("Edge.exe".to_string(), "paused"),
            ("Spotify.exe".to_string(), "paused"),
        ];
        assert_eq!(select_session_index(Some(1), "Edge.exe", &all_paused), Some(1));
        assert_eq!(select_session_index(None, "Spotify.exe", &all_paused), Some(1));
        assert_eq!(select_session_index(None, "", &[]), None);
    }
}
