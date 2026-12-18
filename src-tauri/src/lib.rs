mod backdrop_capture;
mod dwm_preview;
mod utils;
mod win32_media;
mod win32_shell;
mod win32_system;
mod win32_triad_system;
mod win32_windows;
mod window_intelligence;

use serde::Serialize;
use tauri::{Emitter, Manager, RunEvent, WebviewUrl, WebviewWindowBuilder};
use windows::core::w;
use windows::Win32::Foundation::{CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, HWND, RECT};
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::WindowsAndMessaging::{GetWindowRect, IsWindowVisible};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DockEnvironment {
    windows: Vec<win32_windows::OpenWindowInfo>,
    is_fullscreen: bool,
    cursor_at_bottom: bool,
    outside_click_seq: u64,
    native_taskbar_hidden: bool,
    os_reduced_motion: bool,
}

fn get_window_hwnd(app: &tauri::AppHandle, label: &str) -> Option<HWND> {
    let win = app.get_webview_window(label)?;
    win.hwnd().ok().map(|h| HWND(h.0))
}

fn get_main_hwnd(app: &tauri::AppHandle) -> Option<HWND> {
    get_window_hwnd(app, "main")
}

fn get_preview_hwnd(app: &tauri::AppHandle) -> Option<HWND> {
    get_window_hwnd(app, "preview")
}

#[tauri::command]
fn set_native_taskbar_hidden(hidden: bool) -> bool {
    win32_shell::set_native_taskbar_visible(!hidden);
    win32_shell::is_native_taskbar_hidden()
}

#[tauri::command]
fn get_native_taskbar_hidden() -> bool {
    win32_shell::is_native_taskbar_hidden()
}

#[tauri::command]
fn get_watchdog_status() -> win32_shell::WatchdogStatus {
    win32_shell::get_watchdog_status()
}

#[tauri::command]
fn get_shell_diagnostics() -> win32_shell::ShellDiagnostics {
    win32_shell::get_shell_diagnostics()
}

#[tauri::command]
fn configure_dock(
    window: tauri::WebviewWindow,
    mode: String,
    edge: String,
    width: i32,
    height: i32,
    dock_height: Option<i32>,
    margin_bottom: i32,
) {
    if let Ok(h) = window.hwnd() {
        let hwnd = HWND(h.0);
        win32_shell::position_dock(
            hwnd,
            &mode,
            &edge,
            width,
            height,
            dock_height.unwrap_or(height),
            margin_bottom,
        );
    }
}

#[tauri::command]
fn set_triad_hit_rects(window: tauri::WebviewWindow, rects: Vec<[i32; 4]>) {
    if let Ok(h) = window.hwnd() {
        win32_shell::set_triad_hit_rects(HWND(h.0), &rects);
    }
}

#[tauri::command]
fn get_monitor_logical_size(window: tauri::WebviewWindow) -> [i32; 2] {
    if let Ok(h) = window.hwnd() {
        win32_shell::get_monitor_logical_size(HWND(h.0))
    } else {
        [1920, 1080]
    }
}

#[tauri::command]
fn set_dock_visible(window: tauri::WebviewWindow, visible: bool) {
    if let Ok(h) = window.hwnd() {
        win32_shell::set_dock_visible(HWND(h.0), visible);
    }
}

#[tauri::command]
async fn get_dock_environment(
    window: tauri::WebviewWindow,
    include_windows: Option<bool>,
) -> DockEnvironment {
    let hwnd_raw = window.hwnd().map(|h| h.0 as isize).unwrap_or(0);
    let with_windows = include_windows.unwrap_or(true);
    tauri::async_runtime::spawn_blocking(move || {
        let self_hwnd = HWND(hwnd_raw as *mut std::ffi::c_void);
        DockEnvironment {
            windows: if with_windows {
                window_intelligence::get_cached_windows(self_hwnd)
            } else {
                Vec::new()
            },
            is_fullscreen: win32_windows::is_foreground_fullscreen(self_hwnd),
            cursor_at_bottom: win32_shell::is_cursor_at_bottom_edge(self_hwnd),
            outside_click_seq: win32_windows::poll_outside_interaction_seq(self_hwnd),
            native_taskbar_hidden: win32_shell::is_native_taskbar_hidden(),
            os_reduced_motion: win32_windows::is_os_reduced_motion(),
        }
    })
    .await
    .unwrap_or(DockEnvironment {
        windows: Vec::new(),
        is_fullscreen: false,
        cursor_at_bottom: false,
        outside_click_seq: 0,
        native_taskbar_hidden: win32_shell::is_native_taskbar_hidden(),
        os_reduced_motion: false,
    })
}

#[tauri::command]
fn activate_window(hwnd: isize) {
    win32_windows::activate_or_minimize_window(hwnd);
}

#[tauri::command]
fn close_window(hwnd: isize) {
    win32_windows::close_window(hwnd);
}

#[tauri::command]
fn minimize_window(hwnd: isize) {
    win32_windows::minimize_window(hwnd);
}

#[tauri::command]
async fn enumerate_app_windows(
    app: tauri::AppHandle,
    exe_path: String,
    process_name: String,
    hwnd: Option<isize>,
) -> Vec<win32_windows::PreviewWindowInfo> {
    let self_raw = get_main_hwnd(&app).map(|h| h.0 as isize).unwrap_or(0);
    let target_hwnd = hwnd.unwrap_or(0);
    tauri::async_runtime::spawn_blocking(move || {
        win32_windows::list_app_windows(
            HWND(self_raw as *mut std::ffi::c_void),
            &exe_path,
            &process_name,
            target_hwnd,
        )
    })
    .await
    .unwrap_or_default()
}

static PREVIEW_CREATE_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
static LATEST_PREVIEW_SESSION: std::sync::OnceLock<std::sync::Mutex<Option<serde_json::Value>>> =
    std::sync::OnceLock::new();

fn latest_preview_session() -> &'static std::sync::Mutex<Option<serde_json::Value>> {
    LATEST_PREVIEW_SESSION.get_or_init(|| std::sync::Mutex::new(None))
}

#[tauri::command]
fn cache_preview_session(payload: serde_json::Value) {
    if let Ok(mut g) = latest_preview_session().lock() {
        *g = Some(payload);
    }
}

#[tauri::command]
fn get_latest_preview_session() -> Option<serde_json::Value> {
    dwm_preview::mark_preview_stage("react_ready");
    latest_preview_session().lock().ok().and_then(|g| g.clone())
}

#[tauri::command]
fn mark_preview_stage(stage: String) {
    dwm_preview::mark_preview_stage(&stage);
}

#[tauri::command]
fn get_preview_latency_diag() -> dwm_preview::PreviewLatencyDiag {
    dwm_preview::get_preview_latency_diag()
}

fn clear_cached_preview_session() {
    if let Ok(mut g) = latest_preview_session().lock() {
        *g = None;
    }
}

fn ensure_preview_window(app: &tauri::AppHandle) -> Option<tauri::WebviewWindow> {
    if win32_shell::is_shutdown_in_progress() {
        return None;
    }
    if let Some(existing) = app.get_webview_window("preview") {
        return Some(existing);
    }

    let _guard = PREVIEW_CREATE_LOCK.lock().ok()?;
    if win32_shell::is_shutdown_in_progress() {
        return None;
    }
    if let Some(existing) = app.get_webview_window("preview") {
        return Some(existing);
    }

    dwm_preview::mark_preview_stage("native_build_start");
    let pw = WebviewWindowBuilder::new(
        app,
        "preview",
        WebviewUrl::App("index.html?window=preview".into()),
    )
    .title("LiquidTaskbarPreview")
    .inner_size(360.0, 200.0)
    .resizable(false)
    .decorations(false)
    .transparent(true)
    .always_on_top(true)
    .skip_taskbar(true)
    .shadow(false)
    .focusable(false)
    .focused(false)
    .visible(false)
    .build()
    .ok()?;
    dwm_preview::mark_preview_stage("native_build_done");

    if let Ok(h) = pw.hwnd() {
        let phwnd = HWND(h.0);
        win32_shell::set_preview_hwnd_raw(phwnd);
        win32_shell::apply_toolwindow_style(phwnd);
        let exclude_cap = win32_shell::get_backdrop_config().4;
        win32_shell::sync_hwnd_capture_affinity(phwnd, exclude_cap);
    }
    Some(pw)
}

#[tauri::command]
async fn prewarm_preview_window(app: tauri::AppHandle) {
    let _ = tauri::async_runtime::spawn_blocking(move || {
        let _ = ensure_preview_window(&app);
    })
    .await;
}

#[tauri::command]
async fn position_and_show_preview_window(
    window: tauri::WebviewWindow,
    app: tauri::AppHandle,
    rel_icon_center_x: f64,
    rel_dock_top: f64,
    rel_dock_bottom: f64,
    width: i32,
    height: i32,
    is_top_edge: bool,
) -> Option<[i32; 5]> {
    let dock_hwnd_raw = window
        .hwnd()
        .ok()
        .map(|h| h.0 as isize)
        .or_else(|| get_main_hwnd(&app).map(|h| h.0 as isize))
        .unwrap_or(0);
    tauri::async_runtime::spawn_blocking(move || {
        dwm_preview::mark_preview_stage("create_request");
        let dock_hwnd = HWND(dock_hwnd_raw as *mut std::ffi::c_void);
        let preview_win = ensure_preview_window(&app)?;
        let preview_hwnd = preview_win.hwnd().ok().map(|h| HWND(h.0))?;
        let rect = dwm_preview::position_preview_window_with_origin(
            dock_hwnd,
            preview_hwnd,
            rel_icon_center_x,
            rel_dock_top,
            rel_dock_bottom,
            width,
            height,
            is_top_edge,
        )
        .map(|(r, origin_pct)| [r.left, r.top, r.right, r.bottom, origin_pct]);
        let _ = preview_win.show();
        dwm_preview::mark_preview_stage("window_shown");
        rect
    })
    .await
    .ok()
    .flatten()
}

#[tauri::command]
fn sync_dwm_preview_slots(
    app: tauri::AppHandle,
    slots: Vec<dwm_preview::PreviewSlotSpec>,
    opacity_scale: Option<f64>,
) {
    let Some(preview_hwnd) = get_preview_hwnd(&app) else {
        return;
    };
    if !slots.is_empty() {
        dwm_preview::mark_preview_stage("session_consumed");
    }
    dwm_preview::sync_preview_thumbnails(preview_hwnd, slots, opacity_scale.unwrap_or(1.0));
}

#[tauri::command]
fn hide_window_previews(app: tauri::AppHandle) {
    clear_cached_preview_session();
    let preview_hwnd = get_preview_hwnd(&app).unwrap_or(HWND(std::ptr::null_mut()));
    backdrop_capture::deactivate_target_hwnd(preview_hwnd);
    dwm_preview::hide_preview_host(preview_hwnd);
    if let Some(pw) = app.get_webview_window("preview") {
        let _ = pw.hide();
    }
}

#[tauri::command]
fn activate_preview_window(app: tauri::AppHandle, hwnd: isize) -> bool {
    let ok = win32_windows::activate_preview_window(hwnd);
    if ok {
        clear_cached_preview_session();
        let preview_hwnd = get_preview_hwnd(&app).unwrap_or(HWND(std::ptr::null_mut()));
        backdrop_capture::deactivate_target_hwnd(preview_hwnd);
        dwm_preview::hide_preview_host(preview_hwnd);
        if let Some(pw) = app.get_webview_window("preview") {
            let _ = pw.hide();
        }
    }
    ok
}

#[tauri::command]
fn close_preview_window(hwnd: isize) -> bool {
    win32_windows::close_window_checked(hwnd)
}

#[tauri::command]
fn get_preview_diagnostics() -> dwm_preview::PreviewDiagnostics {
    dwm_preview::get_preview_diagnostics()
}

#[tauri::command]
fn open_ms_settings(page: String) {
    win32_system::open_ms_settings(&page);
}

#[tauri::command]
fn launch_app(exe_path: String) {
    win32_windows::launch_executable(&exe_path);
}

#[tauri::command]
fn open_start_menu() {
    win32_windows::toggle_start_menu();
}

#[tauri::command]
async fn get_system_status() -> win32_system::SystemStatus {
    tauri::async_runtime::spawn_blocking(win32_system::get_system_status)
        .await
        .unwrap_or_else(|_| win32_system::get_system_status())
}

#[tauri::command]
async fn get_triad_system_status() -> win32_triad_system::TriadSystemStatus {
    tauri::async_runtime::spawn_blocking(win32_triad_system::get_triad_system_status)
        .await
        .unwrap_or_else(|_| win32_triad_system::get_triad_system_status())
}

#[tauri::command]
async fn set_triad_volume(percent: u8) -> bool {
    tauri::async_runtime::spawn_blocking(move || win32_triad_system::set_triad_volume(percent))
        .await
        .unwrap_or(false)
}

#[tauri::command]
async fn set_triad_mute(muted: bool) -> bool {
    tauri::async_runtime::spawn_blocking(move || win32_triad_system::set_triad_mute(muted))
        .await
        .unwrap_or(false)
}

#[tauri::command]
fn toggle_mute() {
    win32_system::toggle_mute();
}

#[tauri::command]
fn open_quick_settings() {
    win32_system::open_quick_settings();
}

#[tauri::command]
fn open_notifications() {
    win32_system::open_notifications();
}

#[tauri::command]
fn open_search() {
    win32_system::open_search();
}

#[tauri::command]
fn open_task_view() {
    win32_system::open_task_view();
}

#[tauri::command]
fn show_desktop() {
    win32_system::show_desktop();
}

#[tauri::command]
fn media_control(action: String) {
    win32_system::media_action(&action);
}

#[tauri::command]
async fn get_media_session() -> win32_media::TriadMediaState {
    tauri::async_runtime::spawn_blocking(win32_media::get_media_session)
        .await
        .unwrap_or_default()
}

#[tauri::command]
async fn media_play_pause() -> bool {
    tauri::async_runtime::spawn_blocking(|| win32_media::invoke_media_command("play_pause"))
        .await
        .unwrap_or(false)
}

#[tauri::command]
async fn media_next() -> bool {
    tauri::async_runtime::spawn_blocking(|| win32_media::invoke_media_command("next"))
        .await
        .unwrap_or(false)
}

#[tauri::command]
async fn media_previous() -> bool {
    tauri::async_runtime::spawn_blocking(|| win32_media::invoke_media_command("prev"))
        .await
        .unwrap_or(false)
}

#[tauri::command]
async fn get_backdrop_sample(
    window: tauri::WebviewWindow,
    width: Option<u32>,
    height: Option<u32>,
) -> Option<win32_shell::BackdropSample> {
    let hwnd_raw = window.hwnd().ok()?.0 as isize;
    tauri::async_runtime::spawn_blocking(move || {
        let hwnd = HWND(hwnd_raw as *mut std::ffi::c_void);
        match (width, height) {
            (Some(w), Some(h)) => win32_shell::capture_dock_backdrop_sized(hwnd, w as i32, h as i32),
            _ => win32_shell::capture_dock_backdrop(hwnd),
        }
    })
    .await
    .ok()
    .flatten()
}

#[tauri::command]
async fn get_backdrop_binary(
    window: tauri::WebviewWindow,
    last_seq: Option<u64>,
) -> tauri::ipc::Response {
    let Ok(h) = window.hwnd() else {
        return tauri::ipc::Response::new(Vec::<u8>::new());
    };
    let hwnd = HWND(h.0);
    let hwnd_raw = h.0 as isize;
    let seq_in = last_seq.unwrap_or(0);
    if let Some(pkt) = backdrop_capture::try_get_cached_binary_packet(hwnd, seq_in) {
        return tauri::ipc::Response::new(pkt);
    }
    let pkt = tauri::async_runtime::spawn_blocking(move || {
        backdrop_capture::get_backdrop_binary_packet(HWND(hwnd_raw as *mut std::ffi::c_void), seq_in)
    })
    .await
    .unwrap_or_default();
    tauri::ipc::Response::new(pkt)
}

#[tauri::command]
fn get_backdrop_diag() -> (bool, String) {
    backdrop_capture::get_capture_backend_diag()
}

#[tauri::command]
fn set_backdrop_resolution(width: u32, height: u32) {
    win32_shell::set_backdrop_resolution(width, height);
}

#[tauri::command]
fn set_exclude_from_capture(app: tauri::AppHandle, exclude: bool) {
    if let Some(hwnd) = get_main_hwnd(&app) {
        win32_shell::set_exclude_from_capture(hwnd, exclude);
    }
    for (_label, raw, _dev, is_primary) in win32_shell::list_registered_dock_hwnds() {
        if !is_primary && raw != 0 {
            win32_shell::sync_hwnd_capture_affinity(HWND(raw as *mut std::ffi::c_void), exclude);
        }
    }
    if let Some(phwnd) = get_preview_hwnd(&app) {
        win32_shell::sync_hwnd_capture_affinity(phwnd, exclude);
    }
}

#[tauri::command]
fn adjust_volume(delta: i32) {
    win32_system::adjust_volume(delta);
}

#[tauri::command]
fn get_run_at_startup() -> bool {
    win32_system::get_run_at_startup()
}

#[tauri::command]
fn set_run_at_startup(enable: bool) -> bool {
    win32_system::set_run_at_startup(enable)
}

#[tauri::command]
fn get_monitors_info() -> Vec<win32_shell::MonitorSummary> {
    win32_shell::list_monitors()
}

#[tauri::command]
async fn get_memory_metrics() -> win32_system::MemoryMetrics {
    tauri::async_runtime::spawn_blocking(win32_system::get_memory_metrics)
        .await
        .unwrap_or_else(|_| win32_system::get_memory_metrics())
}

#[tauri::command]
fn show_dock_tooltip(
    window: tauri::WebviewWindow,
    text: String,
    rel_x: f64,
    rel_top: f64,
    rel_bottom: f64,
    is_light: bool,
) {
    let mut sx = 960;
    let mut dt = 1008;
    let mut db = 1070;
    if let Ok(h) = window.hwnd() {
        let hwnd = HWND(h.0);
        unsafe {
            let mut wr = RECT::default();
            if GetWindowRect(hwnd, &mut wr).is_ok() {
                let win_w = (wr.right - wr.left).max(1) as f64;
                let win_h = (wr.bottom - wr.top).max(1) as f64;
                sx = wr.left + (rel_x.clamp(0.0, 1.0) * win_w).round() as i32;
                dt = wr.top + (rel_top.clamp(0.0, 1.0) * win_h).round() as i32;
                db = wr.top + (rel_bottom.clamp(0.0, 1.0) * win_h).round() as i32;
            }
        }
    }
    win32_windows::show_dock_tooltip(&text, sx, dt, db, is_light);
}

#[tauri::command]
fn hide_dock_tooltip() {
    win32_windows::hide_dock_tooltip();
}

#[tauri::command]
fn debug_write_qa_metrics(json: String) {
    #[cfg(debug_assertions)]
    {
        let _ = std::fs::write(
            r"D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json",
            json,
        );
    }
    #[cfg(not(debug_assertions))]
    let _ = json;
}

#[tauri::command]
fn get_lifecycle_diag() -> win32_shell::LifecycleDiag {
    win32_shell::get_lifecycle_diag()
}

#[tauri::command]
fn get_window_intel_diag() -> window_intelligence::WindowIntelDiag {
    window_intelligence::get_window_intel_diag()
}

#[tauri::command]
fn report_frontend_error(
    kind: String,
    message: String,
    stack: String,
    component_stack: String,
    retry_count: u32,
    unrecoverable: bool,
) -> bool {
    eprintln!(
        "[LiquidTaskbar][FrontendError] kind={} retryCount={} unrecoverable={} message={}",
        kind, retry_count, unrecoverable, message
    );
    if !stack.is_empty() {
        eprintln!("[LiquidTaskbar][FrontendError] stack={}", stack);
    }
    if !component_stack.is_empty() {
        eprintln!("[LiquidTaskbar][FrontendError] componentStack={}", component_stack);
    }
    if unrecoverable && kind == "dock" {
        win32_shell::set_native_taskbar_visible(true);
        return true;
    }
    false
}

fn reconcile_secondary_docks(app: &tauri::AppHandle) {
    if win32_shell::is_shutdown_in_progress() {
        return;
    }
    let monitors = win32_shell::list_monitors();
    let active_sec_labels: Vec<String> = monitors
        .iter()
        .filter(|m| !m.is_primary)
        .map(|m| m.dock_label.clone())
        .collect();

    // Clean up any secondary dock whose monitor was disconnected
    for (label, raw, _dev, is_primary) in win32_shell::list_registered_dock_hwnds() {
        if !is_primary && !active_sec_labels.contains(&label) {
            let hwnd = HWND(raw as *mut std::ffi::c_void);
            backdrop_capture::unregister_target(hwnd);
            win32_shell::unregister_dock_instance(hwnd);
            if let Some(w) = app.get_webview_window(&label) {
                let _ = w.close();
            }
        }
    }

    // Create & initialize dock windows for newly connected secondary monitors
    let exclude_cap = win32_shell::is_capture_excluded();
    let native_hidden = win32_shell::is_native_taskbar_hidden();
    for m in monitors {
        if m.is_primary {
            continue;
        }
        if app.get_webview_window(&m.dock_label).is_none() {
            let url = format!("index.html?window=dock&monitor={}", m.dock_label);
            let builder = WebviewWindowBuilder::new(app, &m.dock_label, WebviewUrl::App(url.into()))
                .title("LiquidTaskbarSecondary")
                .inner_size(900.0, 76.0)
                .resizable(false)
                .decorations(false)
                .transparent(true)
                .always_on_top(true)
                .skip_taskbar(true)
                .shadow(false)
                .visible(false);
            if let Ok(win) = builder.build() {
                if let Ok(h) = win.hwnd() {
                    let shwnd = HWND(h.0);
                    win32_shell::apply_toolwindow_style(shwnd);
                    win32_shell::sync_hwnd_capture_affinity(shwnd, exclude_cap);
                    let mon_rect = RECT {
                        left: m.left,
                        top: m.top,
                        right: m.left + m.width,
                        bottom: m.top + m.height,
                    };
                    win32_shell::register_dock_instance(shwnd, &m.dock_label, &m.device_name, false, mon_rect);
                    win32_shell::install_window_lifecycle_subclass(shwnd, app.clone());
                    win32_shell::position_dock(shwnd, "floating", "bottom", 760, 62, 62, 10);
                    // Only hide secondary native taskbar AFTER replacement dock is built & registered,
                    // and only when watchdog-protected native hiding is active.
                    if native_hidden {
                        win32_shell::set_secondary_taskbar_visible_for_monitor(mon_rect, false);
                    }
                }
            }
        }
    }
}

pub fn should_allow_multi_instance(args: &[String], is_debug: bool) -> bool {
    is_debug && args.iter().any(|a| a == "--allow-multi-instance")
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let cli_args: Vec<String> = std::env::args().collect();
    let allow_multi = should_allow_multi_instance(&cli_args, cfg!(debug_assertions));
    let single_mutex = if !allow_multi {
        unsafe {
            let h = CreateMutexW(None, false, w!("Local\\LiquidTaskbarSingleInstanceMutex"));
            if let Ok(handle) = h {
                if GetLastError() == ERROR_ALREADY_EXISTS {
                    let _ = CloseHandle(handle);
                    eprintln!("[LiquidTaskbar] Another instance is already running; exiting cleanly.");
                    return;
                }
                Some(handle)
            } else {
                None
            }
        }
    } else {
        None
    };

    win32_shell::apply_process_error_mode_safeguard();
    let app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            set_native_taskbar_hidden,
            get_native_taskbar_hidden,
            get_watchdog_status,
            get_shell_diagnostics,
            get_lifecycle_diag,
            get_window_intel_diag,
            report_frontend_error,
            configure_dock,
            set_triad_hit_rects,
            get_monitor_logical_size,
            set_dock_visible,
            get_dock_environment,
            activate_window,
            close_window,
            minimize_window,
            enumerate_app_windows,
            cache_preview_session,
            get_latest_preview_session,
            mark_preview_stage,
            get_preview_latency_diag,
            prewarm_preview_window,
            position_and_show_preview_window,
            sync_dwm_preview_slots,
            hide_window_previews,
            activate_preview_window,
            close_preview_window,
            get_preview_diagnostics,
            open_ms_settings,
            launch_app,
            open_start_menu,
            get_system_status,
            get_triad_system_status,
            set_triad_volume,
            set_triad_mute,
            toggle_mute,
            open_quick_settings,
            open_notifications,
            open_search,
            open_task_view,
            show_desktop,
            media_control,
            get_media_session,
            media_play_pause,
            media_next,
            media_previous,
            get_backdrop_sample,
            get_backdrop_binary,
            get_backdrop_diag,
            set_backdrop_resolution,
            set_exclude_from_capture,
            adjust_volume,
            get_run_at_startup,
            set_run_at_startup,
            get_monitors_info,
            get_memory_metrics,
            show_dock_tooltip,
            hide_dock_tooltip,
            debug_write_qa_metrics
        ])
        .setup(|app| {
            if let Some(hwnd) = get_main_hwnd(app.handle()) {
                win32_shell::install_taskbar_recovery_hooks(hwnd);
                win32_shell::install_window_lifecycle_subclass(hwnd, app.handle().clone());
                win32_shell::apply_toolwindow_style(hwnd);
                if let Some(pri) = win32_shell::list_monitors().into_iter().find(|m| m.is_primary) {
                    let pri_rect = RECT {
                        left: pri.left,
                        top: pri.top,
                        right: pri.left + pri.width,
                        bottom: pri.top + pri.height,
                    };
                    win32_shell::register_dock_instance(hwnd, "main", &pri.device_name, true, pri_rect);
                } else {
                    win32_shell::register_dock_instance(
                        hwnd,
                        "main",
                        r"\\.\DISPLAY1",
                        true,
                        RECT {
                            left: 0,
                            top: 0,
                            right: 1920,
                            bottom: 1080,
                        },
                    );
                }
                if !win32_shell::set_native_taskbar_visible(false) {
                    let st = win32_shell::get_watchdog_status();
                    eprintln!(
                        "[LiquidTaskbar] Running in safe mode (native taskbar kept visible): {:?}",
                        st.last_error
                    );
                }
                win32_shell::start_tray_guard();
                win32_windows::start_outside_click_hook(hwnd);
                window_intelligence::start_window_intelligence(hwnd, app.handle().clone());
                win32_triad_system::start_triad_system_watcher(app.handle().clone());
                win32_media::start_media_watcher(app.handle().clone());
                win32_system::sync_run_at_startup_path_if_enabled();
                reconcile_secondary_docks(app.handle());
                // Edge-triggered wake for hidden WebView2: Chromium throttles JS setInterval
                // after ShowWindow(SW_HIDE) during fullscreen or auto-hide, so push an explicit
                // refresh event whenever fullscreen exits or the cursor reaches the bottom edge.
                let wake_handle = app.handle().clone();
                let wake_hwnd_raw = hwnd.0 as isize;
                std::thread::spawn(move || {
                    use std::collections::HashMap;
                    let mut fs_by_hwnd: HashMap<isize, bool> = HashMap::new();
                    let mut bottom_by_hwnd: HashMap<isize, bool> = HashMap::new();
                    let mut last_seq = win32_windows::poll_outside_interaction_seq(HWND(wake_hwnd_raw as *mut _));
                    let mut last_mon_sig: Vec<(String, i32, i32, i32, i32, bool)> = Vec::new();
                    let mut mon_poll_tick: u32 = 0;
                    loop {
                        std::thread::sleep(std::time::Duration::from_millis(140));
                        if win32_shell::is_shutdown_in_progress() {
                            break;
                        }
                        mon_poll_tick = mon_poll_tick.wrapping_add(1);
                        if win32_shell::take_display_topology_dirty() || (mon_poll_tick % 20 == 0) {
                            win32_shell::refresh_dock_instance_monitors();
                            let cur_mon_sig: Vec<(String, i32, i32, i32, i32, bool)> = win32_shell::list_monitors()
                                .into_iter()
                                .map(|m| (m.device_name, m.left, m.top, m.width, m.height, m.is_primary))
                                .collect();
                            if cur_mon_sig != last_mon_sig {
                                last_mon_sig = cur_mon_sig;
                                let h_rec = wake_handle.clone();
                                let _ = wake_handle.run_on_main_thread(move || {
                                    if !win32_shell::is_shutdown_in_progress() {
                                        reconcile_secondary_docks(&h_rec);
                                        let _ = h_rec.emit("dock-env-refresh", ());
                                    }
                                });
                            }
                        }

                        let docks = win32_shell::list_registered_dock_hwnds();
                        for (_label, raw, _dev, _is_pri) in docks {
                            if raw == 0 {
                                continue;
                            }
                            let dh = HWND(raw as *mut _);
                            let is_vis = unsafe { IsWindowVisible(dh).as_bool() };
                            if win32_shell::needs_reposition_for_env_change(dh) {
                                let h_dispatch = wake_handle.clone();
                                let _ = wake_handle.run_on_main_thread(move || {
                                    if !win32_shell::is_shutdown_in_progress()
                                        && win32_shell::reposition_dock_if_display_changed(HWND(raw as *mut _))
                                    {
                                        let _ = h_dispatch.emit("dock-env-refresh", ());
                                    }
                                });
                            }
                            let now_fs = win32_windows::is_foreground_fullscreen(dh);
                            let now_bottom = win32_shell::is_cursor_at_bottom_edge(dh);
                            let was_fs = fs_by_hwnd.insert(raw, now_fs).unwrap_or(false);
                            let was_bottom = bottom_by_hwnd.insert(raw, now_bottom).unwrap_or(false);
                            if !is_vis && ((was_fs && !now_fs) || (!was_bottom && now_bottom)) {
                                let _ = wake_handle.emit("dock-env-refresh", ());
                            }
                        }

                        let wake_hwnd = HWND(wake_hwnd_raw as *mut _);
                        let any_vis = unsafe { IsWindowVisible(wake_hwnd).as_bool() };
                        let cur_seq = win32_windows::poll_outside_interaction_seq(wake_hwnd);
                        if any_vis && cur_seq != last_seq {
                            last_seq = cur_seq;
                            let _ = wake_handle.emit("dock-outside-click", cur_seq);
                        }
                    }
                });
                #[cfg(debug_assertions)]
                win32_shell::start_debug_capture_bridge(hwnd.0 as isize, app.handle().clone());
                win32_shell::position_dock(hwnd, "floating", "bottom", 760, 62, 62, 10);
                #[cfg(debug_assertions)]
                if std::env::args().any(|a| a == "--debug-panic") {
                    std::thread::sleep(std::time::Duration::from_millis(250));
                    panic!("QA intentional main-thread panic unwind test");
                }
            }
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building tauri application");

    let _restore_guard = win32_shell::TaskbarRestoreGuard;
    app.run(|app_handle, event| match event {
        tauri::RunEvent::WindowEvent {
            label,
            event:
                tauri::WindowEvent::CloseRequested { .. } | tauri::WindowEvent::Destroyed,
            ..
        } if label == "main" => {
            win32_media::stop_media_watcher();
            win32_triad_system::stop_triad_system_watcher();
            window_intelligence::stop_window_intelligence();
            dwm_preview::shutdown_preview_host();
            win32_shell::set_preview_hwnd_raw(HWND(std::ptr::null_mut()));
            clear_cached_preview_session();
            win32_windows::stop_outside_click_hook();
            win32_shell::restore_shell_on_termination();
            backdrop_capture::stop_worker();
            app_handle.exit(0);
        }
        RunEvent::Exit => {
            win32_media::stop_media_watcher();
            win32_triad_system::stop_triad_system_watcher();
            window_intelligence::stop_window_intelligence();
            dwm_preview::shutdown_preview_host();
            win32_shell::set_preview_hwnd_raw(HWND(std::ptr::null_mut()));
            clear_cached_preview_session();
            win32_windows::stop_outside_click_hook();
            win32_shell::restore_shell_on_termination();
            backdrop_capture::stop_worker();
        }
        _ => {}
    });
    if let Some(m) = single_mutex {
        unsafe {
            let _ = CloseHandle(m);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn release_never_allows_multi_instance_even_with_flag() {
        let args = vec![
            "liquid-taskbar.exe".to_string(),
            "--allow-multi-instance".to_string(),
        ];
        assert!(!should_allow_multi_instance(&args, false));
        assert!(should_allow_multi_instance(&args, true));
        assert!(!should_allow_multi_instance(&["liquid-taskbar.exe".to_string()], true));
    }
}
