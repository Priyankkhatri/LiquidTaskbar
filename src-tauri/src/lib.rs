mod utils;
mod win32_shell;
mod win32_system;
mod win32_windows;

use serde::Serialize;
use tauri::{Emitter, Manager, RunEvent};
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::WindowsAndMessaging::IsWindowVisible;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DockEnvironment {
    windows: Vec<win32_windows::OpenWindowInfo>,
    is_fullscreen: bool,
    cursor_at_bottom: bool,
}

fn get_main_hwnd(app: &tauri::AppHandle) -> Option<HWND> {
    let win = app.get_webview_window("main")?;
    win.hwnd().ok().map(|h| HWND(h.0))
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
fn configure_dock(
    app: tauri::AppHandle,
    mode: String,
    edge: String,
    width: i32,
    height: i32,
    dock_height: Option<i32>,
    margin_bottom: i32,
) {
    if let Some(hwnd) = get_main_hwnd(&app) {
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
fn set_dock_visible(app: tauri::AppHandle, visible: bool) {
    if let Some(hwnd) = get_main_hwnd(&app) {
        win32_shell::set_dock_visible(hwnd, visible);
    }
}

#[tauri::command]
fn get_dock_environment(app: tauri::AppHandle) -> DockEnvironment {
    let self_hwnd = get_main_hwnd(&app).unwrap_or(HWND(std::ptr::null_mut()));
    DockEnvironment {
        windows: win32_windows::list_open_windows(self_hwnd),
        is_fullscreen: win32_windows::is_foreground_fullscreen(self_hwnd),
        cursor_at_bottom: win32_shell::is_cursor_at_bottom_edge(self_hwnd),
    }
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
fn get_system_status() -> win32_system::SystemStatus {
    win32_system::get_system_status()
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
fn get_backdrop_sample(
    app: tauri::AppHandle,
    width: Option<u32>,
    height: Option<u32>,
) -> Option<win32_shell::BackdropSample> {
    let hwnd = get_main_hwnd(&app)?;
    match (width, height) {
        (Some(w), Some(h)) => win32_shell::capture_dock_backdrop_sized(hwnd, w as i32, h as i32),
        _ => win32_shell::capture_dock_backdrop(hwnd),
    }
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
fn get_memory_metrics() -> win32_system::MemoryMetrics {
    win32_system::get_memory_metrics()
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

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    win32_shell::apply_process_error_mode_safeguard();
    let app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            set_native_taskbar_hidden,
            get_native_taskbar_hidden,
            get_watchdog_status,
            configure_dock,
            set_dock_visible,
            get_dock_environment,
            activate_window,
            close_window,
            minimize_window,
            open_ms_settings,
            launch_app,
            open_start_menu,
            get_system_status,
            toggle_mute,
            open_quick_settings,
            open_notifications,
            open_search,
            open_task_view,
            show_desktop,
            media_control,
            get_backdrop_sample,
            set_backdrop_resolution,
            set_exclude_from_capture,
            adjust_volume,
            get_run_at_startup,
            set_run_at_startup,
            get_monitors_info,
            get_memory_metrics,
            debug_write_qa_metrics
        ])
        .setup(|app| {
            if let Some(hwnd) = get_main_hwnd(app.handle()) {
                win32_shell::install_taskbar_recovery_hooks(hwnd);
                win32_shell::apply_toolwindow_style(hwnd);
                if !win32_shell::set_native_taskbar_visible(false) {
                    let st = win32_shell::get_watchdog_status();
                    eprintln!(
                        "[LiquidTaskbar] Running in safe mode (native taskbar kept visible): {:?}",
                        st.last_error
                    );
                }
                win32_shell::start_tray_guard();
                // Edge-triggered wake for hidden WebView2: Chromium throttles JS setInterval
                // after ShowWindow(SW_HIDE) during fullscreen or auto-hide, so push an explicit
                // refresh event whenever fullscreen exits or the cursor reaches the bottom edge.
                let wake_handle = app.handle().clone();
                let wake_hwnd_raw = hwnd.0 as isize;
                std::thread::spawn(move || {
                    let mut was_fs = false;
                    let mut was_bottom = false;
                    loop {
                        std::thread::sleep(std::time::Duration::from_millis(280));
                        let wake_hwnd = HWND(wake_hwnd_raw as *mut _);
                        let is_vis = unsafe { IsWindowVisible(wake_hwnd).as_bool() };
                        let now_fs = win32_windows::is_foreground_fullscreen(wake_hwnd);
                        let now_bottom = win32_shell::is_cursor_at_bottom_edge(wake_hwnd);
                        if !is_vis && ((was_fs && !now_fs) || (!was_bottom && now_bottom)) {
                            let _ = wake_handle.emit("dock-env-refresh", ());
                        }
                        was_fs = now_fs;
                        was_bottom = now_bottom;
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
    app.run(|_app_handle, event| {
        if let RunEvent::Exit = event {
            win32_shell::restore_shell_on_termination();
        }
    });
}
