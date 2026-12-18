use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use windows::core::w;
use windows::Win32::Foundation::{BOOL, COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows::Win32::Graphics::Dwm::{
    DwmExtendFrameIntoClientArea, DwmQueryThumbnailSourceSize, DwmRegisterThumbnail,
    DwmUnregisterThumbnail, DwmUpdateThumbnailProperties, DWM_THUMBNAIL_PROPERTIES,
    DWM_TNP_OPACITY, DWM_TNP_RECTDESTINATION, DWM_TNP_SOURCECLIENTAREAONLY, DWM_TNP_VISIBLE,
};
use windows::Win32::Graphics::Gdi::{
    CombineRgn, CreateRectRgn, CreateRoundRectRgn, DeleteObject, GetMonitorInfoW, MonitorFromPoint,
    SetWindowRgn, MONITORINFO, MONITOR_DEFAULTTONEAREST, RGN_OR,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Controls::MARGINS;
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DispatchMessageW, GetMessageW, GetWindowRect, IsWindow,
    IsWindowVisible, PostMessageW, PostQuitMessage, PostThreadMessageW, RegisterClassW,
    SetLayeredWindowAttributes, SetWindowDisplayAffinity, SetWindowPos, ShowWindow,
    TranslateMessage, CS_HREDRAW, CS_VREDRAW, HWND_TOPMOST, LWA_ALPHA, MSG, SWP_NOACTIVATE,
    SWP_SHOWWINDOW, SW_HIDE, SW_SHOWNOACTIVATE, WDA_EXCLUDEFROMCAPTURE, WDA_NONE, WM_CLOSE,
    WM_DESTROY, WM_ERASEBKGND, WM_NCHITTEST, WM_QUIT, WM_USER, WNDCLASSW, WS_EX_LAYERED,
    WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_EX_TRANSPARENT, WS_POPUP,
};

const HTTRANSPARENT_VAL: isize = -1;
const WM_APP_SYNC_PREVIEW_THUMBS: u32 = WM_USER + 61;
const WM_APP_HIDE_PREVIEW_THUMBS: u32 = WM_USER + 62;
const WM_APP_SYNC_PREVIEW_AFFINITY: u32 = WM_USER + 63;

static PREVIEW_HOST_HWND: AtomicIsize = AtomicIsize::new(0);
static PREVIEW_HOST_THREAD_ID: AtomicU32 = AtomicU32::new(0);
static PREVIEW_HOST_STARTED: AtomicBool = AtomicBool::new(false);
static PREVIEW_HOST_CREATIONS: AtomicU64 = AtomicU64::new(0);
static THUMB_REG_TOTAL: AtomicU64 = AtomicU64::new(0);
static THUMB_UNREG_TOTAL: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewLatencyDiag {
    pub completed: bool,
    pub hover_eligible_ms: Option<f64>,
    pub dwell_complete_ms: Option<f64>,
    pub create_request_ms: Option<f64>,
    pub native_build_start_ms: Option<f64>,
    pub native_build_done_ms: Option<f64>,
    pub window_shown_ms: Option<f64>,
    pub react_ready_ms: Option<f64>,
    pub session_consumed_ms: Option<f64>,
    pub dwm_registered_ms: Option<f64>,
    pub total_from_hover_ms: Option<f64>,
    pub total_from_dwell_ms: Option<f64>,
}

#[derive(Default)]
struct LatencyTraceState {
    origin: Option<std::time::Instant>,
    completed: bool,
    hover_eligible_ms: Option<f64>,
    dwell_complete_ms: Option<f64>,
    create_request_ms: Option<f64>,
    native_build_start_ms: Option<f64>,
    native_build_done_ms: Option<f64>,
    window_shown_ms: Option<f64>,
    react_ready_ms: Option<f64>,
    session_consumed_ms: Option<f64>,
    dwm_registered_ms: Option<f64>,
}

fn latency_trace() -> &'static Mutex<LatencyTraceState> {
    static TRACE: OnceLock<Mutex<LatencyTraceState>> = OnceLock::new();
    TRACE.get_or_init(|| Mutex::new(LatencyTraceState::default()))
}

pub fn mark_preview_stage(stage: &str) {
    if let Ok(mut st) = latency_trace().lock() {
        if st.completed {
            return;
        }
        let now = std::time::Instant::now();
        let origin = *st.origin.get_or_insert(now);
        let ms = (now - origin).as_secs_f64() * 1000.0;
        let ms = (ms * 100.0).round() / 100.0;
        match stage {
            "hover_eligible" => {
                if st.hover_eligible_ms.is_none() {
                    st.hover_eligible_ms = Some(ms);
                }
            }
            "dwell_complete" => {
                if st.dwell_complete_ms.is_none() {
                    st.dwell_complete_ms = Some(ms);
                }
            }
            "create_request" => {
                if st.create_request_ms.is_none() {
                    st.create_request_ms = Some(ms);
                }
            }
            "native_build_start" => {
                if st.native_build_start_ms.is_none() {
                    st.native_build_start_ms = Some(ms);
                }
            }
            "native_build_done" => {
                if st.native_build_done_ms.is_none() {
                    st.native_build_done_ms = Some(ms);
                }
            }
            "window_shown" => {
                if st.window_shown_ms.is_none() {
                    st.window_shown_ms = Some(ms);
                }
            }
            "react_ready" => {
                if st.react_ready_ms.is_none() {
                    st.react_ready_ms = Some(ms);
                }
            }
            "session_consumed" => {
                if st.session_consumed_ms.is_none() {
                    st.session_consumed_ms = Some(ms);
                }
            }
            "dwm_registered" => {
                if st.dwm_registered_ms.is_none() {
                    st.dwm_registered_ms = Some(ms);
                    st.completed = true;
                }
            }
            _ => {}
        }
    }
}

pub fn get_preview_latency_diag() -> PreviewLatencyDiag {
    let Ok(st) = latency_trace().lock() else {
        return PreviewLatencyDiag::default();
    };
    let total_from_hover_ms = match (st.dwm_registered_ms, st.hover_eligible_ms) {
        (Some(d), Some(h)) => Some(((d - h) * 100.0).round() / 100.0),
        _ => st.dwm_registered_ms,
    };
    let total_from_dwell_ms = match (st.dwm_registered_ms, st.dwell_complete_ms) {
        (Some(d), Some(dw)) => Some(((d - dw) * 100.0).round() / 100.0),
        _ => None,
    };
    PreviewLatencyDiag {
        completed: st.completed,
        hover_eligible_ms: st.hover_eligible_ms,
        dwell_complete_ms: st.dwell_complete_ms,
        create_request_ms: st.create_request_ms,
        native_build_start_ms: st.native_build_start_ms,
        native_build_done_ms: st.native_build_done_ms,
        window_shown_ms: st.window_shown_ms,
        react_ready_ms: st.react_ready_ms,
        session_consumed_ms: st.session_consumed_ms,
        dwm_registered_ms: st.dwm_registered_ms,
        total_from_hover_ms,
        total_from_dwell_ms,
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewSlotSpec {
    pub hwnd: isize,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub radius: f64,
    pub opacity: Option<u8>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewDiagnostics {
    pub host_hwnd: isize,
    pub host_creations: u64,
    pub active_thumbnails: usize,
    pub registrations_total: u64,
    pub unregistrations_total: u64,
    pub active_sources: Vec<isize>,
}

#[derive(Clone, Default)]
struct PendingThumbSync {
    preview_hwnd_raw: isize,
    slots: Vec<PreviewSlotSpec>,
    opacity_scale: f64,
}

static PENDING_SYNC: OnceLock<Mutex<PendingThumbSync>> = OnceLock::new();
fn pending_sync() -> &'static Mutex<PendingThumbSync> {
    PENDING_SYNC.get_or_init(|| Mutex::new(PendingThumbSync::default()))
}

struct OwnedThumbnail {
    handle: isize,
    src_hwnd: isize,
}

impl Drop for OwnedThumbnail {
    fn drop(&mut self) {
        if self.handle != 0 {
            unsafe {
                let _ = DwmUnregisterThumbnail(self.handle);
            }
            THUMB_UNREG_TOTAL.fetch_add(1, Ordering::SeqCst);
            self.handle = 0;
        }
    }
}

static ACTIVE_THUMBS: OnceLock<Mutex<HashMap<isize, OwnedThumbnail>>> = OnceLock::new();
fn active_thumbs() -> &'static Mutex<HashMap<isize, OwnedThumbnail>> {
    ACTIVE_THUMBS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn get_preview_diagnostics() -> PreviewDiagnostics {
    let (count, sources) = active_thumbs()
        .lock()
        .map(|m| (m.len(), m.keys().copied().collect()))
        .unwrap_or((0, Vec::new()));
    PreviewDiagnostics {
        host_hwnd: PREVIEW_HOST_HWND.load(Ordering::SeqCst),
        host_creations: PREVIEW_HOST_CREATIONS.load(Ordering::SeqCst),
        active_thumbnails: count,
        registrations_total: THUMB_REG_TOTAL.load(Ordering::SeqCst),
        unregistrations_total: THUMB_UNREG_TOTAL.load(Ordering::SeqCst),
        active_sources: sources,
    }
}

/// Pure testable helper: maps the hovered dock icon center X to a clamped `[12, 88]`
/// horizontal percentage inside `preview_rc` so Liquid Bloom expands from the icon's true origin.
pub fn compute_bloom_origin_pct(anchor_center_x: i32, preview_rc: RECT) -> i32 {
    let w = (preview_rc.right - preview_rc.left).max(1) as f64;
    let pct = ((anchor_center_x - preview_rc.left) as f64 / w) * 100.0;
    pct.round().clamp(12.0, 88.0) as i32
}

/// Pure testable geometry: centers the preview window on the dock icon while clamping
/// cleanly inside the target monitor's work area (respecting negative virtual coordinates).
pub fn compute_preview_window_rect(
    anchor_center_x: i32,
    dock_top: i32,
    dock_bottom: i32,
    logical_w: i32,
    logical_h: i32,
    scale: f64,
    mon_work: RECT,
    is_top_edge: bool,
) -> RECT {
    let s = scale.clamp(1.0, 3.0);
    let max_w = (mon_work.right - mon_work.left - 16).max(160);
    let max_h = (mon_work.bottom - mon_work.top - 16).max(120);
    let w = ((logical_w as f64 * s).round() as i32).clamp(160, max_w);
    let h = ((logical_h as f64 * s).round() as i32).clamp(110, max_h);
    let gap = (10.0 * s).round() as i32;
    let margin = (8.0 * s).round() as i32;

    let min_x = mon_work.left + margin;
    let max_x = (mon_work.right - w - margin).max(min_x);
    let x = (anchor_center_x - w / 2).clamp(min_x, max_x);

    let space_above = dock_top - mon_work.top;
    let space_below = mon_work.bottom - dock_bottom;
    let place_below = is_top_edge || (space_above < h + gap + margin && space_below >= space_above);

    let y = if place_below {
        (dock_bottom + gap)
            .min(mon_work.bottom - h - margin)
            .max(mon_work.top + margin)
    } else {
        (dock_top - h - gap).max(mon_work.top + margin)
    };

    RECT {
        left: x,
        top: y,
        right: x + w,
        bottom: y + h,
    }
}

/// Pure testable aspect-ratio fit inside a destination slot rectangle.
pub fn compute_aspect_fit_rect(slot: RECT, src_w: i32, src_h: i32) -> RECT {
    let dst_w = (slot.right - slot.left).max(1);
    let dst_h = (slot.bottom - slot.top).max(1);
    if src_w <= 0 || src_h <= 0 {
        return slot;
    }
    let scale_x = dst_w as f64 / src_w as f64;
    let scale_y = dst_h as f64 / src_h as f64;
    let fit = scale_x.min(scale_y);
    let fit_w = ((src_w as f64 * fit).round() as i32).clamp(1, dst_w);
    let fit_h = ((src_h as f64 * fit).round() as i32).clamp(1, dst_h);
    let dx = slot.left + (dst_w - fit_w) / 2;
    let dy = slot.top + (dst_h - fit_h) / 2;
    RECT {
        left: dx,
        top: dy,
        right: dx + fit_w,
        bottom: dy + fit_h,
    }
}

#[allow(dead_code)]
pub fn position_preview_window(
    dock_hwnd: HWND,
    preview_hwnd: HWND,
    rel_icon_center_x: f64,
    rel_dock_top: f64,
    rel_dock_bottom: f64,
    logical_w: i32,
    logical_h: i32,
    is_top_edge: bool,
) -> Option<RECT> {
    position_preview_window_with_origin(
        dock_hwnd,
        preview_hwnd,
        rel_icon_center_x,
        rel_dock_top,
        rel_dock_bottom,
        logical_w,
        logical_h,
        is_top_edge,
    )
    .map(|(rc, _)| rc)
}

pub fn position_preview_window_with_origin(
    dock_hwnd: HWND,
    preview_hwnd: HWND,
    rel_icon_center_x: f64,
    rel_dock_top: f64,
    rel_dock_bottom: f64,
    logical_w: i32,
    logical_h: i32,
    is_top_edge: bool,
) -> Option<(RECT, i32)> {
    if preview_hwnd.0.is_null() {
        return None;
    }
    unsafe {
        let mut dock_rc = RECT::default();
        if !dock_hwnd.0.is_null() && GetWindowRect(dock_hwnd, &mut dock_rc).is_err() {
            dock_rc = RECT {
                left: 580,
                top: 1008,
                right: 1340,
                bottom: 1070,
            };
        }
        let dock_w = (dock_rc.right - dock_rc.left).max(1) as f64;
        let dock_h = (dock_rc.bottom - dock_rc.top).max(1) as f64;
        let anchor_x = dock_rc.left + (rel_icon_center_x.clamp(0.0, 1.0) * dock_w).round() as i32;
        let d_top = dock_rc.top + (rel_dock_top.clamp(0.0, 1.0) * dock_h).round() as i32;
        let d_bot = dock_rc.top + (rel_dock_bottom.clamp(0.0, 1.0) * dock_h).round() as i32;

        let pt = POINT {
            x: anchor_x,
            y: (d_top + d_bot) / 2,
        };
        let hmon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        let mon_work = if GetMonitorInfoW(hmon, &mut mi).as_bool() {
            mi.rcWork
        } else {
            RECT {
                left: 0,
                top: 0,
                right: 1920,
                bottom: 1040,
            }
        };

        let dpi = GetDpiForWindow(if !dock_hwnd.0.is_null() {
            dock_hwnd
        } else {
            preview_hwnd
        });
        let scale = if dpi > 0 { dpi as f64 / 96.0 } else { 1.0 };

        let rc = compute_preview_window_rect(
            anchor_x,
            d_top,
            d_bot,
            logical_w,
            logical_h,
            scale,
            mon_work,
            is_top_edge,
        );

        let _ = ShowWindow(preview_hwnd, SW_SHOWNOACTIVATE);
        let _ = SetWindowPos(
            preview_hwnd,
            HWND_TOPMOST,
            rc.left,
            rc.top,
            rc.right - rc.left,
            rc.bottom - rc.top,
            SWP_NOACTIVATE | SWP_SHOWWINDOW,
        );
        crate::win32_windows::sync_preview_outside_click_bounds(preview_hwnd);
        let origin_pct = compute_bloom_origin_pct(anchor_x, rc);
        Some((rc, origin_pct))
    }
}

unsafe fn unregister_all_thumbs() {
    if let Ok(mut map) = active_thumbs().lock() {
        map.clear(); // Drop runs DwmUnregisterThumbnail for every registered handle
    }
}

unsafe fn apply_thumbnail_sync_on_host(host_hwnd: HWND) {
    let payload = pending_sync()
        .lock()
        .ok()
        .map(|g| g.clone())
        .unwrap_or_default();

    if payload.preview_hwnd_raw == 0 || payload.slots.is_empty() || crate::win32_shell::is_shutdown_in_progress() {
        unregister_all_thumbs();
        let _ = ShowWindow(host_hwnd, SW_HIDE);
        return;
    }

    let preview_hwnd = HWND(payload.preview_hwnd_raw as *mut c_void);
    if !IsWindow(preview_hwnd).as_bool() || !IsWindowVisible(preview_hwnd).as_bool() {
        unregister_all_thumbs();
        let _ = ShowWindow(host_hwnd, SW_HIDE);
        return;
    }

    let mut preview_rc = RECT::default();
    if GetWindowRect(preview_hwnd, &mut preview_rc).is_err() {
        unregister_all_thumbs();
        let _ = ShowWindow(host_hwnd, SW_HIDE);
        return;
    }

    let dpi = GetDpiForWindow(preview_hwnd);
    let scale = if dpi > 0 { dpi as f64 / 96.0 } else { 1.0 };

    // Position the DWM host identically to the preview WebView window; SetWindowRgn restricts
    // visible host pixels strictly to the rounded thumbnail viewports so cards/titles/buttons remain crystal clear.
    let host_w = (preview_rc.right - preview_rc.left).max(1);
    let host_h = (preview_rc.bottom - preview_rc.top).max(1);
    let _ = SetWindowPos(
        host_hwnd,
        HWND_TOPMOST,
        preview_rc.left,
        preview_rc.top,
        host_w,
        host_h,
        SWP_NOACTIVATE | SWP_SHOWWINDOW,
    );

    let desired_sources: Vec<isize> = payload.slots.iter().map(|s| s.hwnd).collect();
    let combined_rgn = CreateRectRgn(0, 0, 0, 0);
    let mut reg_failures: Vec<isize> = Vec::new();

    if let Ok(mut thumbs) = active_thumbs().lock() {
        thumbs.retain(|src_h, _| {
            desired_sources.contains(src_h)
                && IsWindow(HWND(*src_h as *mut c_void)).as_bool()
        });

        for slot in &payload.slots {
            let src_hwnd = HWND(slot.hwnd as *mut c_void);
            if src_hwnd.0.is_null() || !IsWindow(src_hwnd).as_bool() {
                continue;
            }
            if !thumbs.contains_key(&slot.hwnd) {
                match DwmRegisterThumbnail(host_hwnd, src_hwnd) {
                    Ok(th) if th != 0 => {
                        THUMB_REG_TOTAL.fetch_add(1, Ordering::SeqCst);
                        thumbs.insert(
                            slot.hwnd,
                            OwnedThumbnail {
                                handle: th,
                                src_hwnd: slot.hwnd,
                            },
                        );
                    }
                    _ => {
                        reg_failures.push(slot.hwnd);
                        continue;
                    }
                }
            }

            if let Some(owned) = thumbs.get(&slot.hwnd) {
                let left = (slot.x * scale).round() as i32;
                let top = (slot.y * scale).round() as i32;
                let right = ((slot.x + slot.width) * scale).round() as i32;
                let bottom = ((slot.y + slot.height) * scale).round() as i32;
                let raw_rc = RECT {
                    left: left.max(0),
                    top: top.max(0),
                    right: right.min(host_w),
                    bottom: bottom.min(host_h),
                };
                if raw_rc.right <= raw_rc.left || raw_rc.bottom <= raw_rc.top {
                    continue;
                }

                let src_sz = DwmQueryThumbnailSourceSize(owned.handle).unwrap_or(SIZE {
                    cx: raw_rc.right - raw_rc.left,
                    cy: raw_rc.bottom - raw_rc.top,
                });
                let fit_rc = compute_aspect_fit_rect(raw_rc, src_sz.cx, src_sz.cy);

                let rad = ((slot.radius * scale).round() as i32 * 2).max(2);
                let slot_rgn = CreateRoundRectRgn(
                    fit_rc.left,
                    fit_rc.top,
                    fit_rc.right + 1,
                    fit_rc.bottom + 1,
                    rad,
                    rad,
                );
                if !slot_rgn.0.is_null() && !combined_rgn.0.is_null() {
                    let _ = CombineRgn(combined_rgn, combined_rgn, slot_rgn, RGN_OR);
                    let _ = DeleteObject(slot_rgn);
                }

                let eff_op = (slot.opacity.unwrap_or(255) as f64 * payload.opacity_scale.clamp(0.0, 1.0))
                    .round()
                    .clamp(0.0, 255.0) as u8;
                let props = DWM_THUMBNAIL_PROPERTIES {
                    dwFlags: DWM_TNP_RECTDESTINATION
                        | DWM_TNP_VISIBLE
                        | DWM_TNP_OPACITY
                        | DWM_TNP_SOURCECLIENTAREAONLY,
                    rcDestination: fit_rc,
                    opacity: eff_op,
                    fVisible: BOOL(1),
                    fSourceClientAreaOnly: BOOL(1),
                    ..Default::default()
                };
                if DwmUpdateThumbnailProperties(owned.handle, &props).is_err() {
                    reg_failures.push(owned.src_hwnd);
                }
            }
        }
        for dead in reg_failures {
            thumbs.remove(&dead);
        }
    }

    if !combined_rgn.0.is_null() {
        // OS owns combined_rgn after SetWindowRgn succeeds; if it fails, delete it to prevent GDI leak.
        if SetWindowRgn(host_hwnd, combined_rgn, true) == 0 {
            let _ = DeleteObject(combined_rgn);
        }
    }
    if !payload.slots.is_empty()
        && active_thumbs()
            .lock()
            .map(|t| !t.is_empty())
            .unwrap_or(false)
    {
        mark_preview_stage("dwm_registered");
    }
}

unsafe extern "system" fn dwm_host_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match msg {
        WM_NCHITTEST => LRESULT(HTTRANSPARENT_VAL),
        WM_ERASEBKGND => LRESULT(1),
        WM_APP_SYNC_PREVIEW_THUMBS => {
            apply_thumbnail_sync_on_host(hwnd);
            LRESULT(0)
        }
        WM_APP_HIDE_PREVIEW_THUMBS => {
            unregister_all_thumbs();
            let _ = ShowWindow(hwnd, SW_HIDE);
            LRESULT(0)
        }
        WM_APP_SYNC_PREVIEW_AFFINITY => {
            let excl = crate::win32_shell::is_capture_excluded();
            let _ = SetWindowDisplayAffinity(
                hwnd,
                if excl { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE },
            );
            LRESULT(0)
        }
        WM_CLOSE => {
            unregister_all_thumbs();
            let _ = ShowWindow(hwnd, SW_HIDE);
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
        WM_DESTROY => {
            unregister_all_thumbs();
            PREVIEW_HOST_HWND.store(0, Ordering::SeqCst);
            PostQuitMessage(0);
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn ensure_preview_host_thread() {
    if PREVIEW_HOST_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(move || unsafe {
        PREVIEW_HOST_THREAD_ID.store(GetCurrentThreadId(), Ordering::SeqCst);
        let hinst = GetModuleHandleW(None).unwrap_or_default();
        let cls_name = w!("LiquidTaskbarDwmPreviewHostClass");
        let wc = WNDCLASSW {
            style: CS_HREDRAW | CS_VREDRAW,
            lpfnWndProc: Some(dwm_host_wnd_proc),
            hInstance: hinst.into(),
            lpszClassName: cls_name,
            ..Default::default()
        };
        let _ = RegisterClassW(&wc);

        let Ok(hwnd) = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT | WS_EX_LAYERED,
            cls_name,
            w!(""),
            WS_POPUP,
            0,
            0,
            10,
            10,
            None,
            None,
            hinst,
            None,
        ) else {
            PREVIEW_HOST_THREAD_ID.store(0, Ordering::SeqCst);
            PREVIEW_HOST_STARTED.store(false, Ordering::SeqCst);
            return;
        };
        let _ = SetLayeredWindowAttributes(hwnd, COLORREF(0), 255, LWA_ALPHA);

        let glass_margins = MARGINS {
            cxLeftWidth: -1,
            cxRightWidth: -1,
            cyTopHeight: -1,
            cyBottomHeight: -1,
        };
        let _ = DwmExtendFrameIntoClientArea(hwnd, &glass_margins);

        let excl = crate::win32_shell::is_capture_excluded();
        let _ = SetWindowDisplayAffinity(
            hwnd,
            if excl { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE },
        );

        PREVIEW_HOST_HWND.store(hwnd.0 as isize, Ordering::SeqCst);
        PREVIEW_HOST_CREATIONS.fetch_add(1, Ordering::SeqCst);
        let _ = PostMessageW(hwnd, WM_APP_SYNC_PREVIEW_THUMBS, WPARAM(0), LPARAM(0));

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, HWND::default(), 0, 0).into() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        unregister_all_thumbs();
        PREVIEW_HOST_HWND.store(0, Ordering::SeqCst);
        PREVIEW_HOST_THREAD_ID.store(0, Ordering::SeqCst);
        PREVIEW_HOST_STARTED.store(false, Ordering::SeqCst);
    });
}

pub fn sync_preview_thumbnails(preview_hwnd: HWND, slots: Vec<PreviewSlotSpec>, opacity_scale: f64) {
    if crate::win32_shell::is_shutdown_in_progress() {
        hide_preview_host(preview_hwnd);
        return;
    }
    if let Ok(mut g) = pending_sync().lock() {
        *g = PendingThumbSync {
            preview_hwnd_raw: preview_hwnd.0 as isize,
            slots,
            opacity_scale,
        };
    }
    ensure_preview_host_thread();
    let h = PREVIEW_HOST_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(
                HWND(h as *mut c_void),
                WM_APP_SYNC_PREVIEW_THUMBS,
                WPARAM(0),
                LPARAM(0),
            );
        }
    }
}

pub fn hide_preview_host(preview_hwnd: HWND) {
    if let Ok(mut g) = pending_sync().lock() {
        g.slots.clear();
        g.preview_hwnd_raw = 0;
    }
    if !preview_hwnd.0.is_null() {
        unsafe {
            let _ = ShowWindow(preview_hwnd, SW_HIDE);
        }
        crate::win32_windows::sync_preview_outside_click_bounds(preview_hwnd);
    }
    let h = PREVIEW_HOST_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(
                HWND(h as *mut c_void),
                WM_APP_HIDE_PREVIEW_THUMBS,
                WPARAM(0),
                LPARAM(0),
            );
        }
    }
}

pub fn sync_preview_display_affinity() {
    let h = PREVIEW_HOST_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(
                HWND(h as *mut c_void),
                WM_APP_SYNC_PREVIEW_AFFINITY,
                WPARAM(0),
                LPARAM(0),
            );
        }
    }
}

pub fn shutdown_preview_host() {
    if let Ok(mut g) = pending_sync().lock() {
        g.slots.clear();
        g.preview_hwnd_raw = 0;
    }
    unsafe {
        unregister_all_thumbs();
    }
    let h = PREVIEW_HOST_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(HWND(h as *mut c_void), WM_CLOSE, WPARAM(0), LPARAM(0));
        }
    }
    let tid = PREVIEW_HOST_THREAD_ID.load(Ordering::SeqCst);
    if tid != 0 {
        unsafe {
            let _ = PostThreadMessageW(tid, WM_QUIT, WPARAM(0), LPARAM(0));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_rect_positions_above_bottom_below_top_and_clamps_negative_monitor() {
        let primary = RECT {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        };
        let bot = compute_preview_window_rect(960, 968, 1028, 360, 180, 1.0, primary, false);
        assert_eq!(bot.bottom, 958);
        assert_eq!(bot.top, 778);
        assert_eq!(bot.left, 780);
        assert_eq!(bot.right, 1140);

        let top = compute_preview_window_rect(960, 10, 70, 360, 180, 1.0, primary, true);
        assert_eq!(top.top, 80);
        assert_eq!(top.bottom, 260);

        // Secondary monitor with negative coordinates & high DPI (1.5x), clamped to right edge
        let sec = RECT {
            left: -1440,
            top: -180,
            right: 0,
            bottom: 720,
        };
        let sec_edge = compute_preview_window_rect(-30, 650, 710, 360, 180, 1.5, sec, false);
        assert_eq!(sec_edge.right, -12);
        assert!(sec_edge.left >= sec.left + 12);
        assert!(sec_edge.top >= sec.top + 12);
        assert_eq!(sec_edge.bottom, 635);
    }

    #[test]
    fn aspect_fit_preserves_landscape_and_portrait_ratios() {
        let slot = RECT {
            left: 10,
            top: 20,
            right: 210,
            bottom: 140,
        }; // 200x120
        let wide = compute_aspect_fit_rect(slot, 1920, 1080); // 16:9 -> 200x112 centered Y
        assert_eq!(wide.right - wide.left, 200);
        assert_eq!(wide.bottom - wide.top, 113);
        assert!(wide.top > slot.top && wide.bottom < slot.bottom);

        let tall = compute_aspect_fit_rect(slot, 600, 1200); // 1:2 -> 60x120 centered X
        assert_eq!(tall.bottom - tall.top, 120);
        assert_eq!(tall.right - tall.left, 60);
        assert!(tall.left > slot.left && tall.right < slot.right);
    }

    #[test]
    #[ignore = "Hardware DWM two-window live thumbnail prototype test; run interactively"]
    fn prototype_two_dwm_thumbnails_live() {
        use windows::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DestroyWindow, WS_CAPTION, WS_OVERLAPPEDWINDOW, WS_VISIBLE,
        };

        ensure_preview_host_thread();
        for _ in 0..30 {
            if PREVIEW_HOST_HWND.load(Ordering::SeqCst) != 0 {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(25));
        }
        let host = HWND(PREVIEW_HOST_HWND.load(Ordering::SeqCst) as *mut c_void);
        assert!(!host.0.is_null(), "DwmThumbnailHost must initialize");

        // Create two visible prototype host windows or find two live desktop windows
        let wins = crate::win32_windows::list_open_windows(host);
        if wins.len() >= 2 {
            let s1 = HWND(wins[0].hwnd as *mut c_void);
            let s2 = HWND(wins[1].hwnd as *mut c_void);
            unsafe {
                let th1 = DwmRegisterThumbnail(host, s1).expect("DwmRegisterThumbnail 1 failed");
                let th2 = DwmRegisterThumbnail(host, s2).expect("DwmRegisterThumbnail 2 failed");
                let sz1 = DwmQueryThumbnailSourceSize(th1).expect("SourceSize 1 failed");
                let sz2 = DwmQueryThumbnailSourceSize(th2).expect("SourceSize 2 failed");
                assert!(sz1.cx > 0 && sz1.cy > 0);
                assert!(sz2.cx > 0 && sz2.cy > 0);
                let p1 = DWM_THUMBNAIL_PROPERTIES {
                    dwFlags: DWM_TNP_RECTDESTINATION | DWM_TNP_VISIBLE | DWM_TNP_OPACITY,
                    rcDestination: RECT {
                        left: 10,
                        top: 10,
                        right: 210,
                        bottom: 130,
                    },
                    opacity: 255,
                    fVisible: BOOL(1),
                    ..Default::default()
                };
                let p2 = DWM_THUMBNAIL_PROPERTIES {
                    dwFlags: DWM_TNP_RECTDESTINATION | DWM_TNP_VISIBLE | DWM_TNP_OPACITY,
                    rcDestination: RECT {
                        left: 220,
                        top: 10,
                        right: 420,
                        bottom: 130,
                    },
                    opacity: 255,
                    fVisible: BOOL(1),
                    ..Default::default()
                };
                DwmUpdateThumbnailProperties(th1, &p1).expect("Update 1 failed");
                DwmUpdateThumbnailProperties(th2, &p2).expect("Update 2 failed");
                DwmUnregisterThumbnail(th1).expect("Unregister 1 failed");
                DwmUnregisterThumbnail(th2).expect("Unregister 2 failed");
            }
        } else {
            // Fallback local visible test windows if none open in session
            unsafe {
                let hinst = GetModuleHandleW(None).unwrap_or_default();
                let w1 = CreateWindowExW(
                    Default::default(),
                    w!("STATIC"),
                    w!("ProtoWin1"),
                    WS_OVERLAPPEDWINDOW | WS_VISIBLE | WS_CAPTION,
                    100,
                    100,
                    320,
                    220,
                    None,
                    None,
                    hinst,
                    None,
                )
                .expect("w1 create failed");
                let w2 = CreateWindowExW(
                    Default::default(),
                    w!("STATIC"),
                    w!("ProtoWin2"),
                    WS_OVERLAPPEDWINDOW | WS_VISIBLE | WS_CAPTION,
                    460,
                    100,
                    320,
                    220,
                    None,
                    None,
                    hinst,
                    None,
                )
                .expect("w2 create failed");
                let th1 = DwmRegisterThumbnail(host, w1).expect("DwmRegisterThumbnail 1 failed");
                let th2 = DwmRegisterThumbnail(host, w2).expect("DwmRegisterThumbnail 2 failed");
                let sz1 = DwmQueryThumbnailSourceSize(th1).expect("SourceSize 1 failed");
                let sz2 = DwmQueryThumbnailSourceSize(th2).expect("SourceSize 2 failed");
                assert!(sz1.cx > 0 && sz1.cy > 0);
                assert!(sz2.cx > 0 && sz2.cy > 0);
                DwmUnregisterThumbnail(th1).expect("Unregister 1 failed");
                DwmUnregisterThumbnail(th2).expect("Unregister 2 failed");
                let _ = DestroyWindow(w1);
                let _ = DestroyWindow(w2);
            }
        }
        shutdown_preview_host();
        let d = get_preview_diagnostics();
        assert_eq!(d.active_thumbnails, 0);
    }
}
