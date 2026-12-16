use crate::win32_windows::{
    self, collect_ordered_windows, is_window_active_match, OpenWindowInfo,
};
use serde::Serialize;
use std::collections::{HashMap, VecDeque};
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU64, Ordering};
use std::sync::{Condvar, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use tauri::Emitter;
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Accessibility::{SetWinEventHook, UnhookWinEvent, HWINEVENTHOOK};
use windows::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, GetForegroundWindow, GetMessageW, GetWindowTextLengthW, GetWindowTextW,
    IsWindow, PostThreadMessageW, TranslateMessage, EVENT_OBJECT_CLOAKED, EVENT_OBJECT_CREATE,
    EVENT_OBJECT_DESTROY, EVENT_OBJECT_HIDE, EVENT_OBJECT_NAMECHANGE, EVENT_OBJECT_SHOW,
    EVENT_OBJECT_UNCLOAKED, EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MINIMIZEEND,
    EVENT_SYSTEM_MINIMIZESTART, MSG, OBJID_WINDOW, WINEVENT_OUTOFCONTEXT,
    WINEVENT_SKIPOWNPROCESS, WM_QUIT,
};

const MAX_QUEUE_LEN: usize = 256;
const COALESCE_BATCH_MS: u64 = 16;
const HEALTHY_RECONCILE_INTERVAL_MS: u64 = 5000;
const FALLBACK_RECONCILE_INTERVAL_MS: u64 = 1500;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WinEventKind {
    Foreground,
    CreateOrShow,
    DestroyOrHide,
    TitleChange,
    MinimizeState,
    FullReconcile,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct QueuedWinEvent {
    pub kind: WinEventKind,
    pub hwnd_raw: isize,
}

#[derive(Default)]
struct EventQueueState {
    items: VecDeque<QueuedWinEvent>,
    needs_full_reconcile: bool,
}

impl EventQueueState {
    fn push_coalesced(&mut self, kind: WinEventKind, hwnd_raw: isize) -> bool {
        if kind == WinEventKind::FullReconcile {
            self.needs_full_reconcile = true;
            return false;
        }
        if self.needs_full_reconcile {
            return true;
        }
        if self.items.iter().any(|e| e.kind == kind && e.hwnd_raw == hwnd_raw) {
            return true; // coalesced duplicate
        }
        if self.items.len() >= MAX_QUEUE_LEN {
            self.items.clear();
            self.needs_full_reconcile = true;
            return true;
        }
        self.items.push_back(QueuedWinEvent { kind, hwnd_raw });
        false
    }

    fn drain_batch(&mut self) -> (bool, Vec<QueuedWinEvent>) {
        let full = self.needs_full_reconcile;
        self.needs_full_reconcile = false;
        let items: Vec<QueuedWinEvent> = self.items.drain(..).collect();
        (full, items)
    }
}

#[derive(Default)]
struct WindowCacheState {
    windows: Vec<OpenWindowInfo>,
    effective_by_hwnd: HashMap<isize, isize>,
    last_signature: u64,
    initialized: bool,
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct WindowIntelDiag {
    pub hook_healthy: bool,
    pub events_received: u64,
    pub events_coalesced: u64,
    pub enum_windows_calls: u64,
    pub cached_window_count: usize,
}

static STARTED: AtomicBool = AtomicBool::new(false);
static SHUTDOWN: AtomicBool = AtomicBool::new(false);
static HOOK_HEALTHY: AtomicBool = AtomicBool::new(false);
static SELF_HWND_RAW: AtomicIsize = AtomicIsize::new(0);
static HOOK_THREAD_ID: AtomicU32 = AtomicU32::new(0);
static EVENTS_RECEIVED: AtomicU64 = AtomicU64::new(0);
static EVENTS_COALESCED: AtomicU64 = AtomicU64::new(0);
static ENUM_WINDOWS_CALLS: AtomicU64 = AtomicU64::new(0);

fn event_queue() -> &'static (Mutex<EventQueueState>, Condvar) {
    static Q: OnceLock<(Mutex<EventQueueState>, Condvar)> = OnceLock::new();
    Q.get_or_init(|| (Mutex::new(EventQueueState::default()), Condvar::new()))
}

fn window_cache() -> &'static Mutex<WindowCacheState> {
    static CACHE: OnceLock<Mutex<WindowCacheState>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(WindowCacheState::default()))
}

fn hook_thread_join() -> &'static Mutex<Option<JoinHandle<()>>> {
    static J: OnceLock<Mutex<Option<JoinHandle<()>>>> = OnceLock::new();
    J.get_or_init(|| Mutex::new(None))
}

fn worker_thread_join() -> &'static Mutex<Option<JoinHandle<()>>> {
    static J: OnceLock<Mutex<Option<JoinHandle<()>>>> = OnceLock::new();
    J.get_or_init(|| Mutex::new(None))
}

pub fn get_window_intel_diag() -> WindowIntelDiag {
    let cached_window_count = window_cache().lock().map(|c| c.windows.len()).unwrap_or(0);
    WindowIntelDiag {
        hook_healthy: HOOK_HEALTHY.load(Ordering::SeqCst),
        events_received: EVENTS_RECEIVED.load(Ordering::SeqCst),
        events_coalesced: EVENTS_COALESCED.load(Ordering::SeqCst),
        enum_windows_calls: ENUM_WINDOWS_CALLS.load(Ordering::SeqCst),
        cached_window_count,
    }
}

pub fn classify_win_event(
    event: u32,
    hwnd_raw: isize,
    id_object: i32,
    id_child: i32,
) -> Option<WinEventKind> {
    if hwnd_raw == 0 || id_object != OBJID_WINDOW.0 || id_child != 0 {
        return None;
    }
    match event {
        x if x == EVENT_SYSTEM_FOREGROUND => Some(WinEventKind::Foreground),
        x if x == EVENT_OBJECT_CREATE || x == EVENT_OBJECT_SHOW || x == EVENT_OBJECT_UNCLOAKED => {
            Some(WinEventKind::CreateOrShow)
        }
        x if x == EVENT_OBJECT_DESTROY || x == EVENT_OBJECT_HIDE || x == EVENT_OBJECT_CLOAKED => {
            Some(WinEventKind::DestroyOrHide)
        }
        x if x == EVENT_OBJECT_NAMECHANGE => Some(WinEventKind::TitleChange),
        x if x == EVENT_SYSTEM_MINIMIZESTART || x == EVENT_SYSTEM_MINIMIZEEND => {
            Some(WinEventKind::MinimizeState)
        }
        _ => None,
    }
}

pub fn compute_windows_signature(windows: &[OpenWindowInfo]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325 ^ (windows.len() as u64);
    for w in windows {
        h = (h ^ (w.hwnd as u64)).wrapping_mul(0x100000001b3);
        h = (h ^ (w.is_active as u64)).wrapping_mul(0x100000001b3);
        for b in w.title.as_bytes() {
            h = (h ^ (*b as u64)).wrapping_mul(0x100000001b3);
        }
        h = (h ^ 0xFF).wrapping_mul(0x100000001b3);
        for b in w.process_name.as_bytes() {
            h = (h ^ (*b as u64)).wrapping_mul(0x100000001b3);
        }
    }
    h
}

fn enqueue_event(kind: WinEventKind, hwnd_raw: isize) {
    EVENTS_RECEIVED.fetch_add(1, Ordering::Relaxed);
    let (lock, cvar) = event_queue();
    if let Ok(mut q) = lock.lock() {
        let coalesced = q.push_coalesced(kind, hwnd_raw);
        if coalesced {
            EVENTS_COALESCED.fetch_add(1, Ordering::Relaxed);
        }
        cvar.notify_one();
    }
}

unsafe extern "system" fn win_event_proc(
    _hook: HWINEVENTHOOK,
    event: u32,
    hwnd: HWND,
    id_object: i32,
    id_child: i32,
    _id_event_thread: u32,
    _dwms_event_time: u32,
) {
    if SHUTDOWN.load(Ordering::Relaxed) {
        return;
    }
    let raw = hwnd.0 as isize;
    if let Some(kind) = classify_win_event(event, raw, id_object, id_child) {
        enqueue_event(kind, raw);
    }
}

fn read_window_title(hwnd: HWND) -> Option<String> {
    unsafe {
        if !IsWindow(hwnd).as_bool() {
            return None;
        }
        let len = GetWindowTextLengthW(hwnd);
        if len <= 0 {
            return None;
        }
        let mut buf = vec![0u16; (len + 1) as usize];
        let copied = GetWindowTextW(hwnd, &mut buf);
        if copied <= 0 {
            return None;
        }
        Some(String::from_utf16_lossy(&buf[..copied as usize]))
    }
}

fn refresh_cache_via_enum(self_hwnd: HWND) -> Option<Vec<OpenWindowInfo>> {
    ENUM_WINDOWS_CALLS.fetch_add(1, Ordering::Relaxed);
    let collected = collect_ordered_windows(self_hwnd);
    let mut windows = Vec::with_capacity(collected.len());
    let mut eff_map = HashMap::with_capacity(collected.len());
    for item in collected {
        eff_map.insert(item.info.hwnd, item.effective_hwnd);
        windows.push(item.info);
    }
    let sig = compute_windows_signature(&windows);
    if let Ok(mut cache) = window_cache().lock() {
        let changed = !cache.initialized || cache.last_signature != sig;
        cache.windows = windows.clone();
        cache.effective_by_hwnd = eff_map;
        cache.last_signature = sig;
        cache.initialized = true;
        if changed {
            return Some(windows);
        }
    }
    None
}

fn apply_targeted_updates(self_hwnd: HWND, full: bool, events: &[QueuedWinEvent]) -> Option<Vec<OpenWindowInfo>> {
    if full
        || events
            .iter()
            .any(|e| matches!(e.kind, WinEventKind::CreateOrShow | WinEventKind::MinimizeState | WinEventKind::FullReconcile))
    {
        return refresh_cache_via_enum(self_hwnd);
    }

    let mut need_enum = false;
    let fg_raw = unsafe { GetForegroundWindow().0 as isize };

    if let Ok(mut cache) = window_cache().lock() {
        if !cache.initialized {
            drop(cache);
            return refresh_cache_via_enum(self_hwnd);
        }
        for ev in events {
            match ev.kind {
                WinEventKind::DestroyOrHide => {
                    cache.windows.retain(|w| w.hwnd != ev.hwnd_raw);
                    cache.effective_by_hwnd.remove(&ev.hwnd_raw);
                }
                WinEventKind::TitleChange => {
                    if let Some(win) = cache.windows.iter_mut().find(|w| w.hwnd == ev.hwnd_raw) {
                        if let Some(t) = read_window_title(HWND(ev.hwnd_raw as *mut c_void)) {
                            win.title = t;
                        }
                    }
                }
                WinEventKind::Foreground => {
                    // Check if fg_raw belongs to any known tracked window; if not, reconcile once
                    let known = fg_raw == 0
                        || fg_raw == self_hwnd.0 as isize
                        || cache
                            .windows
                            .iter()
                            .any(|w| {
                                let eff = *cache.effective_by_hwnd.get(&w.hwnd).unwrap_or(&w.hwnd);
                                is_window_active_match(w.hwnd, eff, fg_raw)
                            });
                    if !known {
                        need_enum = true;
                        break;
                    }
                }
                _ => {}
            }
        }
        if !need_enum {
            // Prune any stale HWNDs that disappeared without a DESTROY hook
            let before_len = cache.windows.len();
            cache
                .windows
                .retain(|w| unsafe { IsWindow(HWND(w.hwnd as *mut c_void)).as_bool() });
            if cache.windows.len() != before_len {
                let alive: Vec<isize> = cache.windows.iter().map(|w| w.hwnd).collect();
                win32_windows::prune_closed_hwnd_icons(&alive);
            }
            let cache_ref = &mut *cache;
            for w in &mut cache_ref.windows {
                let eff = *cache_ref.effective_by_hwnd.get(&w.hwnd).unwrap_or(&w.hwnd);
                w.is_active = is_window_active_match(w.hwnd, eff, fg_raw);
            }
            let sig = compute_windows_signature(&cache.windows);
            if sig != cache.last_signature {
                cache.last_signature = sig;
                return Some(cache.windows.clone());
            }
            return None;
        }
    }

    refresh_cache_via_enum(self_hwnd)
}

pub fn get_cached_windows(self_hwnd: HWND) -> Vec<OpenWindowInfo> {
    if let Ok(cache) = window_cache().lock() {
        if cache.initialized {
            return cache.windows.clone();
        }
    }
    let _ = refresh_cache_via_enum(self_hwnd);
    window_cache()
        .lock()
        .map(|c| c.windows.clone())
        .unwrap_or_default()
}

pub fn request_reconcile() {
    enqueue_event(WinEventKind::FullReconcile, 0);
}

pub fn start_window_intelligence(self_hwnd: HWND, app: tauri::AppHandle) {
    SELF_HWND_RAW.store(self_hwnd.0 as isize, Ordering::SeqCst);
    if STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    SHUTDOWN.store(false, Ordering::SeqCst);
    let _ = refresh_cache_via_enum(self_hwnd);

    // 1. Dedicated WinEvent message-loop thread (required for WINEVENT_OUTOFCONTEXT)
    let hook_jh = std::thread::Builder::new()
        .name("window-intel-hook".to_string())
        .spawn(|| unsafe {
            HOOK_THREAD_ID.store(GetCurrentThreadId(), Ordering::SeqCst);
            let flags = WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS;
            let h1 = SetWinEventHook(
                EVENT_SYSTEM_FOREGROUND,
                EVENT_SYSTEM_MINIMIZEEND,
                None,
                Some(win_event_proc),
                0,
                0,
                flags,
            );
            let h2 = SetWinEventHook(
                EVENT_OBJECT_CREATE,
                EVENT_OBJECT_NAMECHANGE,
                None,
                Some(win_event_proc),
                0,
                0,
                flags,
            );
            let h3 = SetWinEventHook(
                EVENT_OBJECT_CLOAKED,
                EVENT_OBJECT_UNCLOAKED,
                None,
                Some(win_event_proc),
                0,
                0,
                flags,
            );
            HOOK_HEALTHY.store(!h1.is_invalid() && !h2.is_invalid() && !h3.is_invalid(), Ordering::SeqCst);

            let mut msg = MSG::default();
            while !SHUTDOWN.load(Ordering::Relaxed) && GetMessageW(&mut msg, HWND::default(), 0, 0).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }

            if !h1.is_invalid() {
                let _ = UnhookWinEvent(h1);
            }
            if !h2.is_invalid() {
                let _ = UnhookWinEvent(h2);
            }
            if !h3.is_invalid() {
                let _ = UnhookWinEvent(h3);
            }
            HOOK_HEALTHY.store(false, Ordering::SeqCst);
            HOOK_THREAD_ID.store(0, Ordering::SeqCst);
        })
        .ok();
    if let Ok(mut g) = hook_thread_join().lock() {
        *g = hook_jh;
    }

    // 2. Dedicated coalescing worker thread
    let worker_jh = std::thread::Builder::new()
        .name("window-intel-worker".to_string())
        .spawn(move || {
            let mut last_reconcile = Instant::now();
            loop {
                if SHUTDOWN.load(Ordering::SeqCst) {
                    break;
                }
                let reconcile_ms = if HOOK_HEALTHY.load(Ordering::Relaxed) {
                    HEALTHY_RECONCILE_INTERVAL_MS
                } else {
                    FALLBACK_RECONCILE_INTERVAL_MS
                };
                let (full, events) = {
                    let (lock, cvar) = event_queue();
                    let Ok(mut q) = lock.lock() else {
                        break;
                    };
                    if q.items.is_empty() && !q.needs_full_reconcile {
                        let wait_dur = Duration::from_millis(reconcile_ms)
                            .saturating_sub(last_reconcile.elapsed());
                        let (guard, _) = cvar
                            .wait_timeout_while(q, wait_dur.max(Duration::from_millis(20)), |s| {
                                s.items.is_empty()
                                    && !s.needs_full_reconcile
                                    && !SHUTDOWN.load(Ordering::Relaxed)
                            })
                            .unwrap_or_else(|e| e.into_inner());
                        q = guard;
                    }
                    if SHUTDOWN.load(Ordering::SeqCst) {
                        break;
                    }
                    if !q.items.is_empty() || q.needs_full_reconcile {
                        // Brief 16ms coalescing window for bursty CREATE+SHOW+NAMECHANGE
                        drop(q);
                        std::thread::sleep(Duration::from_millis(COALESCE_BATCH_MS));
                        if let Ok(mut q2) = lock.lock() {
                            q2.drain_batch()
                        } else {
                            (false, Vec::new())
                        }
                    } else {
                        (false, Vec::new())
                    }
                };

                if SHUTDOWN.load(Ordering::SeqCst) {
                    break;
                }

                let shwnd = HWND(SELF_HWND_RAW.load(Ordering::SeqCst) as *mut c_void);
                let updated = if !events.is_empty() || full {
                    if full {
                        last_reconcile = Instant::now();
                    }
                    apply_targeted_updates(shwnd, full, &events)
                } else if last_reconcile.elapsed() >= Duration::from_millis(reconcile_ms) {
                    last_reconcile = Instant::now();
                    // Bounded safety-net check: only emit if something actually drifted
                    refresh_cache_via_enum(shwnd)
                } else {
                    None
                };

                if let Some(windows) = updated {
                    let _ = app.emit("dock-windows-updated", windows);
                }
            }
        })
        .ok();
    if let Ok(mut g) = worker_thread_join().lock() {
        *g = worker_jh;
    }
}

pub fn stop_window_intelligence() {
    SHUTDOWN.store(true, Ordering::SeqCst);
    let tid = HOOK_THREAD_ID.load(Ordering::SeqCst);
    if tid != 0 {
        unsafe {
            let _ = PostThreadMessageW(tid, WM_QUIT, WPARAM(0), LPARAM(0));
        }
    }
    let (_, cvar) = event_queue();
    cvar.notify_all();
    if let Ok(mut g) = hook_thread_join().lock() {
        if let Some(jh) = g.take() {
            let _ = jh.join();
        }
    }
    if let Ok(mut g) = worker_thread_join().lock() {
        if let Some(jh) = g.take() {
            let _ = jh.join();
        }
    }
    STARTED.store(false, Ordering::SeqCst);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn win_event_filter_rejects_non_window_objects_and_null_hwnd() {
        assert_eq!(classify_win_event(EVENT_OBJECT_CREATE, 0, OBJID_WINDOW.0, 0), None);
        assert_eq!(classify_win_event(EVENT_OBJECT_CREATE, 1234, -4, 0), None);
        assert_eq!(classify_win_event(EVENT_OBJECT_CREATE, 1234, OBJID_WINDOW.0, 1), None);
        assert_eq!(
            classify_win_event(EVENT_SYSTEM_FOREGROUND, 1234, OBJID_WINDOW.0, 0),
            Some(WinEventKind::Foreground)
        );
        assert_eq!(
            classify_win_event(EVENT_OBJECT_NAMECHANGE, 1234, OBJID_WINDOW.0, 0),
            Some(WinEventKind::TitleChange)
        );
        assert_eq!(
            classify_win_event(EVENT_OBJECT_DESTROY, 1234, OBJID_WINDOW.0, 0),
            Some(WinEventKind::DestroyOrHide)
        );
    }

    #[test]
    fn bounded_queue_coalesces_duplicates_and_collapses_overflow_to_reconcile() {
        let mut q = EventQueueState::default();
        assert!(!q.push_coalesced(WinEventKind::TitleChange, 100));
        assert!(q.push_coalesced(WinEventKind::TitleChange, 100));
        assert_eq!(q.items.len(), 1);

        for i in 0..(MAX_QUEUE_LEN as isize + 5) {
            q.push_coalesced(WinEventKind::CreateOrShow, 1000 + i);
        }
        assert!(q.needs_full_reconcile);
        let (full, items) = q.drain_batch();
        assert!(full);
        assert!(items.is_empty());
    }

    #[test]
    fn snapshot_signature_detects_title_active_and_order_changes() {
        let base = vec![OpenWindowInfo {
            id: "10".into(),
            hwnd: 10,
            title: "Editor".into(),
            process_name: "code.exe".into(),
            exe_path: "C:\\code.exe".into(),
            is_active: true,
            icon_data_url: None,
        }];
        let mut title_changed = base.clone();
        title_changed[0].title = "Editor *".into();
        let mut active_changed = base.clone();
        active_changed[0].is_active = false;
        assert_ne!(compute_windows_signature(&base), compute_windows_signature(&title_changed));
        assert_ne!(compute_windows_signature(&base), compute_windows_signature(&active_changed));
    }

    #[test]
    fn targeted_destroy_removes_stale_hwnd_without_enum() {
        let before_enum = ENUM_WINDOWS_CALLS.load(Ordering::Relaxed);
        {
            let mut cache = window_cache().lock().unwrap();
            cache.initialized = true;
            cache.windows = vec![OpenWindowInfo {
                id: "999991".into(),
                hwnd: 999991,
                title: "Stale".into(),
                process_name: "stale.exe".into(),
                exe_path: "".into(),
                is_active: false,
                icon_data_url: None,
            }];
            cache.last_signature = compute_windows_signature(&cache.windows);
        }
        let updated = apply_targeted_updates(
            HWND::default(),
            false,
            &[QueuedWinEvent {
                kind: WinEventKind::DestroyOrHide,
                hwnd_raw: 999991,
            }],
        );
        assert!(updated.is_some());
        assert!(updated.unwrap().is_empty());
        assert_eq!(ENUM_WINDOWS_CALLS.load(Ordering::Relaxed), before_enum);
    }
}
