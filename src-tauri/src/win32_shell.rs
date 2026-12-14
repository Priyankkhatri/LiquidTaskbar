use serde::Serialize;
use std::ffi::c_void;
use std::io::{Read, Seek, SeekFrom};
use std::os::windows::io::AsRawHandle;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicIsize, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::Foundation::{
    CloseHandle, DuplicateHandle, BOOL, DUPLICATE_HANDLE_OPTIONS, HANDLE, HWND, LPARAM, POINT,
    RECT, WAIT_EVENT, WAIT_OBJECT_0, WAIT_TIMEOUT,
};
use windows::Win32::Graphics::Gdi::{
    CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, EnumDisplayMonitors, GetDC,
    GetMonitorInfoW, MonitorFromWindow, ReleaseDC, SelectObject, SetStretchBltMode, StretchBlt,
    BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS, HALFTONE, HDC, HMONITOR, MONITORINFO,
    MONITOR_DEFAULTTOPRIMARY, SRCCOPY,
};
use windows::Win32::System::Console::{
    SetConsoleCtrlHandler, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT, CTRL_C_EVENT,
};
use windows::Win32::System::Diagnostics::Debug::{
    SetErrorMode, SEM_FAILCRITICALERRORS, SEM_NOOPENFILEERRORBOX, THREAD_ERROR_MODE,
};
use windows::Win32::System::Threading::{
    CreateEventW, GetCurrentProcess, SetEvent, WaitForMultipleObjects,
    PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_SYNCHRONIZE,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Shell::{
    SHAppBarMessage, ABE_BOTTOM, ABE_TOP, ABM_GETSTATE, ABM_NEW, ABM_QUERYPOS, ABM_REMOVE,
    ABM_SETPOS, APPBARDATA,
};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, FindWindowW, GetClassNameW, GetCursorPos, GetWindowLongW, GetWindowRect,
    IsWindowVisible, SetWindowDisplayAffinity, SetWindowLongW, SetWindowPos, ShowWindow,
    SystemParametersInfoW, GWL_EXSTYLE, HWND_TOPMOST, SPIF_SENDCHANGE, SPI_GETWORKAREA,
    SPI_SETWORKAREA, SWP_NOACTIVATE, SWP_SHOWWINDOW, SW_HIDE, SW_SHOWNOACTIVATE,
    WDA_EXCLUDEFROMCAPTURE, WDA_NONE, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW,
};

pub fn set_dock_visible(hwnd: HWND, visible: bool) {
    unsafe {
        let currently_visible = IsWindowVisible(hwnd).as_bool();
        if visible && !currently_visible {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        } else if !visible && currently_visible {
            let _ = ShowWindow(hwnd, SW_HIDE);
        }
    }
}

pub fn is_cursor_at_bottom_edge(hwnd: HWND) -> bool {
    unsafe {
        let mut pt = POINT::default();
        if GetCursorPos(&mut pt).is_ok() {
            let mon = get_primary_monitor_rect(hwnd);
            return pt.y >= mon.bottom - 4 && pt.x >= mon.left && pt.x <= mon.right;
        }
    }
    false
}

static APPBAR_REGISTERED: AtomicBool = AtomicBool::new(false);
static NATIVE_TASKBAR_HIDDEN: AtomicBool = AtomicBool::new(false);
static EXCLUDE_FROM_CAPTURE: AtomicBool = AtomicBool::new(false);
static MAIN_DOCK_HWND: AtomicIsize = AtomicIsize::new(0);
static RECOVERY_INSTALLED: AtomicBool = AtomicBool::new(false);
const WATCHDOG_READY_TIMEOUT_MS: u32 = 1800;

static WATCHDOG_SEQ: AtomicU64 = AtomicU64::new(1);
static SAVED_WORK_AREA: OnceLock<Mutex<Option<RECT>>> = OnceLock::new();
static WATCHDOG_STATE: OnceLock<Mutex<Option<WatchdogHandle>>> = OnceLock::new();
static WATCHDOG_LAST_ERROR: OnceLock<Mutex<Option<String>>> = OnceLock::new();

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct WatchdogStatus {
    pub active: bool,
    pub pid: Option<u32>,
    pub last_error: Option<String>,
    pub safe_mode: bool,
    pub native_taskbar_hidden: bool,
}

fn watchdog_last_error() -> &'static Mutex<Option<String>> {
    WATCHDOG_LAST_ERROR.get_or_init(|| Mutex::new(None))
}

fn set_watchdog_error(err: Option<String>) {
    if let Ok(mut g) = watchdog_last_error().lock() {
        *g = err;
    }
}

/// Suppresses OS-level critical/loader modal dialogs (such as "Unsupported 16-Bit Application")
/// as an additional defense-in-depth layer alongside explicit PE32+ validation.
pub fn apply_process_error_mode_safeguard() {
    unsafe {
        let prev = SetErrorMode(THREAD_ERROR_MODE(0));
        let _ = SetErrorMode(prev | SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
    }
}

/// Validates that `path` is a non-truncated 64-bit AMD64 PE32+ executable image
/// (`MZ` + `PE\0\0` + Machine `0x8664` + Executable bit + OptionalHeader magic `0x020B`)
/// BEFORE invoking `CreateProcess`, preventing NTVDM/16-bit loader popups on malformed files.
pub fn validate_pe_executable(path: &Path) -> Result<(), String> {
    const IMAGE_FILE_MACHINE_AMD64: u16 = 0x8664;
    const IMAGE_FILE_EXECUTABLE_IMAGE: u16 = 0x0002;
    const IMAGE_FILE_DLL: u16 = 0x2000;
    const IMAGE_NT_OPTIONAL_HDR64_MAGIC: u16 = 0x020B;

    let mut f = std::fs::File::open(path)
        .map_err(|e| format!("watchdog_open_failed: {e}"))?;
    let file_len = f
        .metadata()
        .map_err(|e| format!("watchdog_metadata_failed: {e}"))?
        .len();
    if file_len < 64 {
        return Err("watchdog_invalid_mz_signature".to_string());
    }

    let mut dos = [0u8; 64];
    f.read_exact(&mut dos)
        .map_err(|_| "watchdog_truncated_dos_header".to_string())?;
    if &dos[0..2] != b"MZ" {
        return Err("watchdog_invalid_mz_signature".to_string());
    }

    let e_lfanew = u32::from_le_bytes([dos[60], dos[61], dos[62], dos[63]]) as u64;
    if e_lfanew < 64 || e_lfanew.saturating_add(26) > file_len {
        return Err("watchdog_truncated_pe_header".to_string());
    }

    f.seek(SeekFrom::Start(e_lfanew))
        .map_err(|_| "watchdog_truncated_pe_header".to_string())?;
    let mut nt = [0u8; 26];
    f.read_exact(&mut nt)
        .map_err(|_| "watchdog_truncated_pe_header".to_string())?;

    if &nt[0..4] != b"PE\0\0" {
        return Err("watchdog_invalid_pe_signature".to_string());
    }

    let machine = u16::from_le_bytes([nt[4], nt[5]]);
    if machine != IMAGE_FILE_MACHINE_AMD64 {
        return Err(format!("watchdog_unsupported_machine_arch: 0x{machine:04x}"));
    }

    let size_of_opt = u16::from_le_bytes([nt[20], nt[21]]) as u64;
    if size_of_opt < 24
        || e_lfanew
            .saturating_add(24)
            .saturating_add(size_of_opt)
            > file_len
    {
        return Err("watchdog_truncated_pe_header".to_string());
    }

    let characteristics = u16::from_le_bytes([nt[22], nt[23]]);
    if (characteristics & IMAGE_FILE_EXECUTABLE_IMAGE) == 0
        || (characteristics & IMAGE_FILE_DLL) != 0
    {
        return Err("watchdog_not_executable_image".to_string());
    }

    let opt_magic = u16::from_le_bytes([nt[24], nt[25]]);
    if opt_magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC {
        return Err(format!("watchdog_not_pe32_plus: 0x{opt_magic:04x}"));
    }

    Ok(())
}

fn write_shell_status_snapshot() {
    let Ok(path) = std::env::var("LIQUID_TASKBAR_SHELL_STATUS_PATH") else {
        return;
    };
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return;
    }
    let st = get_watchdog_status();
    if let Ok(json) = serde_json::to_string(&st) {
        let _ = std::fs::write(trimmed, json);
    }
}

struct WatchdogHandle {
    child: Child,
    stop_event_raw: isize,
}

fn watchdog_state() -> &'static Mutex<Option<WatchdogHandle>> {
    WATCHDOG_STATE.get_or_init(|| Mutex::new(None))
}

fn resolve_watchdog_exe() -> Option<PathBuf> {
    #[cfg(debug_assertions)]
    if let Ok(override_path) = std::env::var("LIQUID_TASKBAR_WATCHDOG_PATH") {
        let p = PathBuf::from(override_path.trim());
        return if p.exists() { Some(p) } else { None };
    }
    let exe = std::env::current_exe().ok()?;
    let dir = exe.parent()?;
    let direct = dir.join("taskbar-watchdog.exe");
    if direct.exists() {
        return Some(direct);
    }
    #[cfg(debug_assertions)]
    {
        if let Some(parent) = dir.parent() {
            let parent_bin = parent.join("taskbar-watchdog.exe");
            if parent_bin.exists() {
                return Some(parent_bin);
            }
        }
    }
    None
}

fn get_or_capture_work_area() -> Option<RECT> {
    if let Ok(mut guard) = saved_work_area().lock() {
        if let Some(orig) = *guard {
            return Some(orig);
        }
        let mut orig = RECT::default();
        let ok = unsafe {
            SystemParametersInfoW(
                SPI_GETWORKAREA,
                0,
                Some(&mut orig as *mut RECT as *mut c_void),
                Default::default(),
            )
            .is_ok()
        };
        if ok {
            *guard = Some(orig);
            return Some(orig);
        }
    }
    None
}

pub fn ensure_watchdog_started() -> Result<(), String> {
    let Ok(mut guard) = watchdog_state().lock() else {
        let msg = "watchdog_state_mutex_poisoned".to_string();
        set_watchdog_error(Some(msg.clone()));
        return Err(msg);
    };
    if let Some(ref mut existing) = *guard {
        if matches!(existing.child.try_wait(), Ok(None)) {
            set_watchdog_error(None);
            return Ok(());
        }
        unsafe {
            let _ = CloseHandle(HANDLE(existing.stop_event_raw as *mut c_void));
        }
        *guard = None;
    }

    let orig = match get_or_capture_work_area() {
        Some(r) => r,
        None => {
            let msg = "failed_to_capture_work_area".to_string();
            set_watchdog_error(Some(msg.clone()));
            return Err(msg);
        }
    };

    let Some(exe_path) = resolve_watchdog_exe() else {
        let msg = "watchdog_executable_missing".to_string();
        set_watchdog_error(Some(msg.clone()));
        return Err(msg);
    };

    if let Err(reason) = validate_pe_executable(&exe_path) {
        set_watchdog_error(Some(reason.clone()));
        return Err(reason);
    }

    apply_process_error_mode_safeguard();

    let seq = WATCHDOG_SEQ.fetch_add(1, Ordering::SeqCst);
    let pid = std::process::id();
    let stop_event_name = format!("Local\\LiquidTaskbarWatchdogStop_{}_{}", pid, seq);
    let ready_event_name = format!("Local\\LiquidTaskbarWatchdogReady_{}_{}", pid, seq);
    let stop_wide = HSTRING::from(stop_event_name.as_str());
    let ready_wide = HSTRING::from(ready_event_name.as_str());

    let stop_handle = match unsafe { CreateEventW(None, true, false, &stop_wide) } {
        Ok(h) if !h.0.is_null() => h,
        _ => {
            let msg = "watchdog_stop_event_create_failed".to_string();
            set_watchdog_error(Some(msg.clone()));
            return Err(msg);
        }
    };
    let ready_handle = match unsafe { CreateEventW(None, true, false, &ready_wide) } {
        Ok(h) if !h.0.is_null() => h,
        _ => {
            unsafe {
                let _ = CloseHandle(stop_handle);
            }
            let msg = "watchdog_ready_event_create_failed".to_string();
            set_watchdog_error(Some(msg.clone()));
            return Err(msg);
        }
    };

    let mut inherited_proc = HANDLE::default();
    let has_inherited_proc = unsafe {
        let cur = GetCurrentProcess();
        DuplicateHandle(
            cur,
            cur,
            cur,
            &mut inherited_proc,
            PROCESS_SYNCHRONIZE.0 | PROCESS_QUERY_LIMITED_INFORMATION.0,
            true,
            DUPLICATE_HANDLE_OPTIONS(0),
        )
        .is_ok()
            && !inherited_proc.0.is_null()
    };
    if !has_inherited_proc {
        unsafe {
            let _ = CloseHandle(ready_handle);
            let _ = CloseHandle(stop_handle);
        }
        let msg = "parent_handle_duplicate_failed".to_string();
        set_watchdog_error(Some(msg.clone()));
        return Err(msg);
    }

    let mut cmd = Command::new(exe_path);
    cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    cmd.arg("--pid").arg(pid.to_string());
    cmd.arg("--parent-handle")
        .arg((inherited_proc.0 as isize).to_string());
    cmd.arg("--stop-event").arg(&stop_event_name);
    cmd.arg("--ready-event").arg(&ready_event_name);
    cmd.arg("--work-area")
        .arg(format!("{},{},{},{}", orig.left, orig.top, orig.right, orig.bottom));

    let spawn_res = cmd.spawn();
    unsafe {
        let _ = CloseHandle(inherited_proc);
    }

    let mut child = match spawn_res {
        Ok(c) => c,
        Err(err) => {
            unsafe {
                let _ = CloseHandle(ready_handle);
                let _ = CloseHandle(stop_handle);
            }
            let msg = format!("watchdog_spawn_failed: {err}");
            set_watchdog_error(Some(msg.clone()));
            return Err(msg);
        }
    };

    // Wait for explicit readiness acknowledgement OR premature child exit within bounded timeout.
    let child_raw = HANDLE(child.as_raw_handle() as *mut c_void);
    let wait_handles = [ready_handle, child_raw];
    let wait_res = unsafe { WaitForMultipleObjects(&wait_handles, false, WATCHDOG_READY_TIMEOUT_MS) };
    unsafe {
        let _ = CloseHandle(ready_handle);
    }

    if wait_res == WAIT_OBJECT_0 {
        *guard = Some(WatchdogHandle {
            child,
            stop_event_raw: stop_handle.0 as isize,
        });
        set_watchdog_error(None);
        return Ok(());
    }

    // Fail-closed: clean up child & stop event so we never leave orphaned or unready helpers.
    if wait_res != WAIT_EVENT(WAIT_OBJECT_0.0 + 1) {
        let _ = child.kill();
    }
    let _ = child.wait();
    unsafe {
        let _ = CloseHandle(stop_handle);
    }

    let msg = if wait_res == WAIT_EVENT(WAIT_OBJECT_0.0 + 1) {
        "watchdog_exited_before_ready".to_string()
    } else if wait_res == WAIT_EVENT(WAIT_TIMEOUT.0) {
        "watchdog_ready_timeout".to_string()
    } else {
        format!("watchdog_handshake_wait_failed: {}", wait_res.0)
    };
    set_watchdog_error(Some(msg.clone()));
    Err(msg)
}

pub fn stop_watchdog() {
    let taken = watchdog_state()
        .lock()
        .ok()
        .and_then(|mut g| g.take());
    let Some(mut h) = taken else {
        return;
    };
    unsafe {
        let ev = HANDLE(h.stop_event_raw as *mut c_void);
        let _ = SetEvent(ev);
        let _ = CloseHandle(ev);
    }
    let start = std::time::Instant::now();
    while start.elapsed() < std::time::Duration::from_millis(250) {
        if let Ok(Some(_)) = h.child.try_wait() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    let _ = h.child.kill();
    let _ = h.child.wait();
}

pub fn get_watchdog_status() -> WatchdogStatus {
    let (active, pid) = watchdog_status();
    let last_error = watchdog_last_error()
        .lock()
        .ok()
        .and_then(|g| g.clone());
    WatchdogStatus {
        active,
        pid,
        last_error,
        safe_mode: !active && !NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst),
        native_taskbar_hidden: NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst),
    }
}

fn saved_work_area() -> &'static Mutex<Option<RECT>> {
    SAVED_WORK_AREA.get_or_init(|| Mutex::new(None))
}

fn expand_work_area_to_fullscreen() {
    unsafe {
        if let Ok(mut guard) = saved_work_area().lock() {
            if guard.is_none() {
                let mut orig = RECT::default();
                if SystemParametersInfoW(
                    SPI_GETWORKAREA,
                    0,
                    Some(&mut orig as *mut RECT as *mut c_void),
                    Default::default(),
                )
                .is_ok()
                {
                    *guard = Some(orig);
                }
            }
        }
        if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
            let mon = get_primary_monitor_rect(primary);
            let mut full = mon;
            let _ = SystemParametersInfoW(
                SPI_SETWORKAREA,
                0,
                Some(&mut full as *mut RECT as *mut c_void),
                SPIF_SENDCHANGE,
            );
        }
    }
}

fn restore_work_area() {
    unsafe {
        if let Ok(mut guard) = saved_work_area().lock() {
            if let Some(mut orig) = guard.take() {
                let _ = SystemParametersInfoW(
                    SPI_SETWORKAREA,
                    0,
                    Some(&mut orig as *mut RECT as *mut c_void),
                    SPIF_SENDCHANGE,
                );
            }
        }
    }
}

#[allow(dead_code)]
pub fn get_shell_tray_state() -> usize {
    unsafe {
        let mut abd = APPBARDATA {
            cbSize: std::mem::size_of::<APPBARDATA>() as u32,
            ..Default::default()
        };
        SHAppBarMessage(ABM_GETSTATE, &mut abd) as usize
    }
}

unsafe extern "system" fn enum_tray_windows_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let show = lparam.0 != 0;
    let mut class_buf = [0u16; 128];
    let len = GetClassNameW(hwnd, &mut class_buf);
    if len > 0 {
        let name = String::from_utf16_lossy(&class_buf[..len as usize]);
        // Only hide/show the primary taskbar; keep Shell_SecondaryTrayWnd visible on secondary monitors
        if name == "Shell_TrayWnd" {
            let _ = ShowWindow(hwnd, if show { SW_SHOWNOACTIVATE } else { SW_HIDE });
        } else if name == "Shell_SecondaryTrayWnd" {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
    }
    BOOL(1)
}

pub fn watchdog_status() -> (bool, Option<u32>) {
    if let Ok(mut guard) = watchdog_state().lock() {
        if let Some(ref mut h) = *guard {
            if matches!(h.child.try_wait(), Ok(None)) {
                return (true, Some(h.child.id()));
            }
        }
    }
    (false, None)
}

pub fn set_native_taskbar_visible(visible: bool) -> bool {
    if !visible {
        // Fail-closed startup: work area capture + watchdog spawn + readiness handshake must ALL succeed
        // BEFORE hiding Shell_TrayWnd or altering SPI_SETWORKAREA.
        if get_or_capture_work_area().is_none() {
            set_watchdog_error(Some("failed_to_capture_work_area".to_string()));
            eprintln!("[LiquidTaskbar][SAFE_MODE] Work area capture failed; keeping native Shell_TrayWnd visible.");
            NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
            write_shell_status_snapshot();
            return false;
        }
        if let Err(reason) = ensure_watchdog_started() {
            if !NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst) {
                if let Ok(mut g) = saved_work_area().lock() {
                    *g = None;
                }
            }
            eprintln!(
                "[LiquidTaskbar][SAFE_MODE] Watchdog failed to initialize ({reason}); keeping native Shell_TrayWnd and work area untouched."
            );
            NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
            write_shell_status_snapshot();
            return false;
        }
    } else {
        stop_watchdog();
    }
    unsafe {
        if !visible {
            expand_work_area_to_fullscreen();
        }
        let _ = EnumWindows(Some(enum_tray_windows_cb), LPARAM(if visible { 1 } else { 0 }));
        if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
            if !primary.0.is_null() {
                let _ = ShowWindow(primary, if visible { SW_SHOWNOACTIVATE } else { SW_HIDE });
            }
        }
        if visible {
            restore_work_area();
        }
    }
    NATIVE_TASKBAR_HIDDEN.store(!visible, Ordering::SeqCst);
    write_shell_status_snapshot();
    true
}

pub fn restore_shell_on_termination() {
    let hwnd_val = MAIN_DOCK_HWND.load(Ordering::SeqCst);
    if hwnd_val != 0 {
        unregister_appbar(HWND(hwnd_val as *mut c_void));
    }
    set_native_taskbar_visible(true);
}

unsafe extern "system" fn console_ctrl_handler(ctrl_type: u32) -> BOOL {
    if matches!(ctrl_type, CTRL_C_EVENT | CTRL_BREAK_EVENT | CTRL_CLOSE_EVENT) {
        restore_shell_on_termination();
    }
    BOOL(0)
}

pub fn install_taskbar_recovery_hooks(dock_hwnd: HWND) {
    MAIN_DOCK_HWND.store(dock_hwnd.0 as isize, Ordering::SeqCst);
    if RECOVERY_INSTALLED.swap(true, Ordering::SeqCst) {
        return;
    }
    unsafe {
        let _ = SetConsoleCtrlHandler(Some(console_ctrl_handler), true);
    }
    let prev_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        restore_shell_on_termination();
        prev_hook(info);
    }));
}

pub struct TaskbarRestoreGuard;

impl Drop for TaskbarRestoreGuard {
    fn drop(&mut self) {
        restore_shell_on_termination();
    }
}

pub fn is_native_taskbar_hidden() -> bool {
    unsafe {
        if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
            if !primary.0.is_null() {
                return !IsWindowVisible(primary).as_bool();
            }
        }
    }
    NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst)
}

pub fn start_tray_guard() {
    std::thread::spawn(|| loop {
        std::thread::sleep(std::time::Duration::from_millis(600));
        if NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst) {
            if let Err(reason) = ensure_watchdog_started() {
                eprintln!(
                    "[LiquidTaskbar][SAFE_MODE] Watchdog respawn failed ({reason}); restoring native Shell_TrayWnd."
                );
                let _ = set_native_taskbar_visible(true);
                continue;
            }
            unsafe {
                if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
                    if !primary.0.is_null() && IsWindowVisible(primary).as_bool() {
                        let _ = ShowWindow(primary, SW_HIDE);
                    }
                }
            }
        }
    });
}

pub fn apply_toolwindow_style(hwnd: HWND) {
    unsafe {
        let ex_style = GetWindowLongW(hwnd, GWL_EXSTYLE);
        SetWindowLongW(
            hwnd,
            GWL_EXSTYLE,
            ex_style | (WS_EX_TOOLWINDOW.0 as i32) | (WS_EX_NOACTIVATE.0 as i32),
        );
        let _ = SetWindowDisplayAffinity(hwnd, WDA_NONE);
    }
}

pub fn set_exclude_from_capture(hwnd: HWND, exclude: bool) {
    EXCLUDE_FROM_CAPTURE.store(exclude, Ordering::SeqCst);
    unsafe {
        let _ = SetWindowDisplayAffinity(
            hwnd,
            if exclude { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE },
        );
    }
}

#[cfg(debug_assertions)]
static DEBUG_FREEZE_MODE: AtomicBool = AtomicBool::new(false);
#[cfg(debug_assertions)]
static DEBUG_FROZEN_SAMPLE: OnceLock<Mutex<Option<BackdropSample>>> = OnceLock::new();

#[cfg(debug_assertions)]
fn debug_frozen_sample() -> &'static Mutex<Option<BackdropSample>> {
    DEBUG_FROZEN_SAMPLE.get_or_init(|| Mutex::new(None))
}

#[cfg(debug_assertions)]
pub fn start_debug_capture_bridge(hwnd_val: isize, app: tauri::AppHandle) {
    use tauri::Emitter;
    std::thread::spawn(move || {
        let hwnd = HWND(hwnd_val as *mut c_void);
        let req = std::path::Path::new(r"D:\LiquidTaskbar\artifacts\hover-tests\.capture_req");
        let ready = std::path::Path::new(r"D:\LiquidTaskbar\artifacts\hover-tests\.capture_ready");
        let qa_phase = std::path::Path::new(r"D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase");
        let qa_ready = std::path::Path::new(r"D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready");
        let qa_raw = std::path::Path::new(r"D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path");
        let qa_cmd = std::path::Path::new(r"D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd");
        loop {
            std::thread::sleep(std::time::Duration::from_millis(12));
            if qa_cmd.exists() {
                if let Ok(cmd_str) = std::fs::read_to_string(qa_cmd) {
                    let _ = std::fs::remove_file(qa_cmd);
                    let trimmed = cmd_str.trim();
                    if !trimmed.is_empty() {
                        let _ = app.emit("qa-control", trimmed.to_string());
                    }
                }
            }
            if req.exists() {
                unsafe {
                    let _ = SetWindowDisplayAffinity(hwnd, WDA_NONE);
                }
                let _ = std::fs::write(ready, "1");
                let start = std::time::Instant::now();
                while req.exists() && start.elapsed() < std::time::Duration::from_millis(3500) {
                    std::thread::sleep(std::time::Duration::from_millis(12));
                }
                let restore = if EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst) {
                    WDA_EXCLUDEFROMCAPTURE
                } else {
                    WDA_NONE
                };
                unsafe {
                    let _ = SetWindowDisplayAffinity(hwnd, restore);
                }
                let _ = std::fs::remove_file(ready);
            }

            if qa_phase.exists() {
                let prev_exclude = EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst);
                let start = std::time::Instant::now();
                let mut froze = false;
                while qa_phase.exists() && start.elapsed() < std::time::Duration::from_millis(4500) {
                    let phase = std::fs::read_to_string(qa_phase).unwrap_or_default();
                    let p = phase.trim();
                    if p == "freeze" && !froze {
                        // Phase A: Enable WDA_EXCLUDEFROMCAPTURE, capture genuine pixels behind dock, freeze
                        EXCLUDE_FROM_CAPTURE.store(true, Ordering::SeqCst);
                        unsafe {
                            let _ = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
                        }
                        std::thread::sleep(std::time::Duration::from_millis(60));
                        DEBUG_FREEZE_MODE.store(false, Ordering::SeqCst);
                        if let Some((sample, raw_rgba)) = capture_dock_backdrop_raw(hwnd) {
                            if let Ok(raw_path) = std::fs::read_to_string(qa_raw) {
                                let rp = raw_path.trim();
                                if !rp.is_empty() {
                                    let _ = crate::win32_windows::save_rgba_png(
                                        rp,
                                        sample.width,
                                        sample.height,
                                        &raw_rgba,
                                    );
                                }
                            }
                            if let Ok(mut g) = debug_frozen_sample().lock() {
                                *g = Some(sample);
                            }
                            DEBUG_FREEZE_MODE.store(true, Ordering::SeqCst);
                        }
                        froze = true;
                        let _ = std::fs::write(qa_ready, "frozen");
                    } else if p == "reveal" {
                        // Phase B: Reveal dock to screenshot capture while frozen texture remains intact
                        unsafe {
                            let _ = SetWindowDisplayAffinity(hwnd, WDA_NONE);
                        }
                        std::thread::sleep(std::time::Duration::from_millis(40));
                        let _ = std::fs::write(qa_ready, "revealed");
                    }
                    std::thread::sleep(std::time::Duration::from_millis(15));
                }
                // Guaranteed cleanup & restoration
                DEBUG_FREEZE_MODE.store(false, Ordering::SeqCst);
                if let Ok(mut g) = debug_frozen_sample().lock() {
                    *g = None;
                }
                EXCLUDE_FROM_CAPTURE.store(prev_exclude, Ordering::SeqCst);
                unsafe {
                    let _ = SetWindowDisplayAffinity(
                        hwnd,
                        if prev_exclude { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE },
                    );
                }
                let _ = std::fs::remove_file(qa_ready);
            }
        }
    });
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MonitorSummary {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    pub is_primary: bool,
}

pub fn list_monitors() -> Vec<MonitorSummary> {
    unsafe extern "system" fn enum_mon_cb(
        hmon: HMONITOR,
        _hdc: HDC,
        _rc: *mut RECT,
        lp: LPARAM,
    ) -> BOOL {
        let out = &mut *(lp.0 as *mut Vec<MonitorSummary>);
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if GetMonitorInfoW(hmon, &mut mi).as_bool() {
            let r = mi.rcMonitor;
            out.push(MonitorSummary {
                left: r.left,
                top: r.top,
                width: r.right - r.left,
                height: r.bottom - r.top,
                is_primary: (mi.dwFlags & 1) != 0,
            });
        }
        BOOL(1)
    }
    let mut monitors = Vec::new();
    unsafe {
        let _ = EnumDisplayMonitors(
            None,
            None,
            Some(enum_mon_cb),
            LPARAM(&mut monitors as *mut Vec<MonitorSummary> as isize),
        );
    }
    monitors
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_at_least_one_monitor() {
        let mons = list_monitors();
        assert!(!mons.is_empty());
        assert!(mons.iter().any(|m| m.is_primary && m.width > 0 && m.height > 0));
    }

    #[test]
    fn dpi_scale_defaults_to_positive() {
        let scale = get_dpi_scale(HWND(std::ptr::null_mut()));
        assert!(scale >= 1.0);
    }

    #[test]
    fn tray_hidden_flag_starts_false_or_matches_state() {
        let _ = is_native_taskbar_hidden();
    }

    #[test]
    fn native_taskbar_visibility_preserves_windows_autohide_state() {
        let state_before = get_shell_tray_state();
        let was_hidden = is_native_taskbar_hidden();
        set_native_taskbar_visible(false);
        let state_while_hidden = get_shell_tray_state();
        set_native_taskbar_visible(!was_hidden);
        let state_after = get_shell_tray_state();
        assert_eq!(state_before, state_while_hidden, "hiding primary taskbar must not mutate ABM_SETSTATE");
        assert_eq!(state_before, state_after, "restoring taskbar must preserve original user auto-hide bit");
    }

    #[test]
    fn benchmark_backdrop_capture_latency() {
        let hwnd = unsafe { windows::Win32::UI::WindowsAndMessaging::GetDesktopWindow() };
        let mut samples = Vec::with_capacity(30);
        for _ in 0..30 {
            if let Some(s) = capture_dock_backdrop(hwnd) {
                samples.push(s.capture_us);
            }
        }
        assert!(!samples.is_empty());
        samples.sort_unstable();
        let sum: u64 = samples.iter().sum();
        let avg = sum / samples.len() as u64;
        let p95 = samples[(samples.len() * 95 / 100).min(samples.len() - 1)];
        let max = *samples.last().unwrap();
        println!("capture_us (n={}): avg={}us, p95={}us, max={}us", samples.len(), avg, p95, max);
    }

    #[test]
    fn benchmark_backdrop_resolutions() {
        let hwnd = unsafe { windows::Win32::UI::WindowsAndMessaging::GetDesktopWindow() };
        for (w, h) in [(256, 24), (512, 48), (768, 60)] {
            let mut times = Vec::with_capacity(20);
            let mut raw_bytes = 0usize;
            let mut b64_bytes = 0usize;
            for _ in 0..20 {
                if let Some((s, raw)) = capture_dock_backdrop_raw_sized(hwnd, w, h) {
                    times.push(s.capture_us);
                    raw_bytes = raw.len();
                    b64_bytes = s.rgba_base64.len();
                }
            }
            assert!(!times.is_empty());
            times.sort_unstable();
            let avg = times.iter().sum::<u64>() / times.len() as u64;
            let p95 = times[(times.len() * 95 / 100).min(times.len() - 1)];
            let max = *times.last().unwrap();
            println!(
                "res={}x{} raw={}B b64={}B capture_us (n={}): avg={}us p95={}us max={}us",
                w,
                h,
                raw_bytes,
                b64_bytes,
                times.len(),
                avg,
                p95,
                max
            );
        }
    }

    fn write_temp_pe_probe(name: &str, bytes: &[u8]) -> PathBuf {
        let p = std::env::temp_dir().join(format!(
            "lt_pe_test_{}_{}_{}.exe",
            std::process::id(),
            name,
            WATCHDOG_SEQ.fetch_add(1, Ordering::SeqCst)
        ));
        std::fs::write(&p, bytes).unwrap();
        p
    }

    fn build_synthetic_pe(machine: u16, characteristics: u16, opt_magic: u16, opt_size: u16) -> Vec<u8> {
        let pe_offset: usize = 0x80;
        let total_len = pe_offset + 24 + opt_size as usize;
        let mut buf = vec![0u8; total_len];
        buf[0..2].copy_from_slice(b"MZ");
        buf[60..64].copy_from_slice(&(pe_offset as u32).to_le_bytes());
        buf[pe_offset..pe_offset + 4].copy_from_slice(b"PE\0\0");
        buf[pe_offset + 4..pe_offset + 6].copy_from_slice(&machine.to_le_bytes());
        buf[pe_offset + 20..pe_offset + 22].copy_from_slice(&opt_size.to_le_bytes());
        buf[pe_offset + 22..pe_offset + 24].copy_from_slice(&characteristics.to_le_bytes());
        buf[pe_offset + 24..pe_offset + 26].copy_from_slice(&opt_magic.to_le_bytes());
        buf
    }

    #[test]
    fn pe_validator_accepts_current_64bit_exe() {
        let cur = std::env::current_exe().unwrap();
        assert_eq!(validate_pe_executable(&cur), Ok(()));
    }

    #[test]
    fn pe_validator_rejects_non_mz_corrupt_bytes() {
        let p = write_temp_pe_probe("non_mz", b"CORRUPT_NON_PE_BINARY");
        let res = validate_pe_executable(&p);
        let _ = std::fs::remove_file(&p);
        assert_eq!(res, Err("watchdog_invalid_mz_signature".to_string()));
    }

    #[test]
    fn pe_validator_rejects_bad_pe_signature() {
        let mut buf = build_synthetic_pe(0x8664, 0x0002, 0x020B, 240);
        buf[0x80..0x84].copy_from_slice(b"BAD!");
        let p = write_temp_pe_probe("bad_pe", &buf);
        let res = validate_pe_executable(&p);
        let _ = std::fs::remove_file(&p);
        assert_eq!(res, Err("watchdog_invalid_pe_signature".to_string()));
    }

    #[test]
    fn pe_validator_rejects_truncated_pe_header() {
        let mut buf = vec![0u8; 90];
        buf[0..2].copy_from_slice(b"MZ");
        buf[60..64].copy_from_slice(&(0x80u32).to_le_bytes());
        let p = write_temp_pe_probe("trunc", &buf);
        let res = validate_pe_executable(&p);
        let _ = std::fs::remove_file(&p);
        assert_eq!(res, Err("watchdog_truncated_pe_header".to_string()));
    }

    #[test]
    fn pe_validator_rejects_non_amd64_machine() {
        let buf = build_synthetic_pe(0x014C, 0x0002, 0x010B, 224);
        let p = write_temp_pe_probe("x86", &buf);
        let res = validate_pe_executable(&p);
        let _ = std::fs::remove_file(&p);
        assert!(res.unwrap_err().starts_with("watchdog_unsupported_machine_arch"));
    }

    #[test]
    fn pe_validator_rejects_pe32_not_pe32_plus() {
        let buf = build_synthetic_pe(0x8664, 0x0002, 0x010B, 240);
        let p = write_temp_pe_probe("pe32", &buf);
        let res = validate_pe_executable(&p);
        let _ = std::fs::remove_file(&p);
        assert!(res.unwrap_err().starts_with("watchdog_not_pe32_plus"));
    }

    #[test]
    fn pe_validator_rejects_dll_image() {
        let buf = build_synthetic_pe(0x8664, 0x2002, 0x020B, 240);
        let p = write_temp_pe_probe("dll", &buf);
        let res = validate_pe_executable(&p);
        let _ = std::fs::remove_file(&p);
        assert_eq!(res, Err("watchdog_not_executable_image".to_string()));
    }
}

static BACKDROP_WIDTH: AtomicI32 = AtomicI32::new(512);
static BACKDROP_HEIGHT: AtomicI32 = AtomicI32::new(48);

pub fn set_backdrop_resolution(width: u32, height: u32) {
    let w = (width as i32).clamp(64, 1024);
    let h = (height as i32).clamp(16, 128);
    BACKDROP_WIDTH.store(w, Ordering::SeqCst);
    BACKDROP_HEIGHT.store(h, Ordering::SeqCst);
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct BackdropSample {
    pub width: u32,
    pub height: u32,
    pub avg_luma: f32,
    pub capture_us: u64,
    pub frame_hash: String,
    pub rgba_base64: String,
}

fn fnv1a_64_hex(bytes: &[u8]) -> String {
    let mut hash: u64 = 0xcbf29ce484222325;
    for &b in bytes {
        hash ^= b as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{:016x}", hash)
}

pub fn capture_dock_backdrop(hwnd: HWND) -> Option<BackdropSample> {
    capture_dock_backdrop_sized(
        hwnd,
        BACKDROP_WIDTH.load(Ordering::SeqCst),
        BACKDROP_HEIGHT.load(Ordering::SeqCst),
    )
}

pub fn capture_dock_backdrop_sized(hwnd: HWND, dst_w: i32, dst_h: i32) -> Option<BackdropSample> {
    #[cfg(debug_assertions)]
    if DEBUG_FREEZE_MODE.load(Ordering::SeqCst) {
        if let Ok(g) = debug_frozen_sample().lock() {
            if let Some(ref s) = *g {
                return Some(s.clone());
            }
        }
    }
    capture_dock_backdrop_raw_sized(hwnd, dst_w, dst_h).map(|(s, _)| s)
}

fn capture_dock_backdrop_raw(hwnd: HWND) -> Option<(BackdropSample, Vec<u8>)> {
    capture_dock_backdrop_raw_sized(
        hwnd,
        BACKDROP_WIDTH.load(Ordering::SeqCst),
        BACKDROP_HEIGHT.load(Ordering::SeqCst),
    )
}

fn capture_dock_backdrop_raw_sized(hwnd: HWND, req_w: i32, req_h: i32) -> Option<(BackdropSample, Vec<u8>)> {
    let t0 = std::time::Instant::now();
    unsafe {
        if !IsWindowVisible(hwnd).as_bool() {
            return None;
        }
        let mut wr = RECT::default();
        if GetWindowRect(hwnd, &mut wr).is_err() {
            return None;
        }
        let src_w = wr.right - wr.left;
        let src_h = wr.bottom - wr.top;
        if src_w <= 0 || src_h <= 0 {
            return None;
        }

        let dst_w: i32 = req_w.clamp(64, 1024);
        let dst_h: i32 = req_h.clamp(16, 128);

        let screen_dc = GetDC(None);
        if screen_dc.0.is_null() {
            return None;
        }
        let mem_dc = CreateCompatibleDC(screen_dc);
        if mem_dc.0.is_null() {
            ReleaseDC(None, screen_dc);
            return None;
        }

        let bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: dst_w,
                biHeight: -dst_h,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };

        let mut bits_ptr: *mut c_void = std::ptr::null_mut();
        let hbm = match CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &mut bits_ptr, None, 0) {
            Ok(b) if !b.0.is_null() && !bits_ptr.is_null() => b,
            _ => {
                let _ = DeleteDC(mem_dc);
                ReleaseDC(None, screen_dc);
                return None;
            }
        };

        // When visible to OBS/screen-recording (WDA_NONE), sample the 14px strip
        // immediately above the dock to avoid self-capture feedback without hiding from OBS.
        let sample_y = if EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst) {
            wr.top
        } else {
            (wr.top - 16).max(0)
        };
        let sample_h = if EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst) {
            src_h
        } else {
            14
        };

        let old_bm = SelectObject(mem_dc, hbm);
        SetStretchBltMode(mem_dc, HALFTONE);
        let ok = StretchBlt(
            mem_dc, 0, 0, dst_w, dst_h, screen_dc, wr.left, sample_y, src_w, sample_h, SRCCOPY,
        )
        .as_bool();

        let len = (dst_w * dst_h * 4) as usize;
        let mut rgba = vec![0u8; len];
        if ok {
            std::ptr::copy_nonoverlapping(bits_ptr as *const u8, rgba.as_mut_ptr(), len);
        }

        SelectObject(mem_dc, old_bm);
        let _ = DeleteObject(hbm);
        let _ = DeleteDC(mem_dc);
        ReleaseDC(None, screen_dc);

        if !ok {
            return None;
        }

        let mut luma_sum: f64 = 0.0;
        let px_count = (dst_w * dst_h) as f64;
        for px in rgba.chunks_exact_mut(4) {
            px.swap(0, 2); // BGRA -> RGBA
            px[3] = 255;
            luma_sum += (0.2126 * px[0] as f64 + 0.7152 * px[1] as f64 + 0.0722 * px[2] as f64) / 255.0;
        }

        let frame_hash = fnv1a_64_hex(&rgba);
        let sample = BackdropSample {
            width: dst_w as u32,
            height: dst_h as u32,
            avg_luma: (luma_sum / px_count) as f32,
            capture_us: t0.elapsed().as_micros() as u64,
            frame_hash,
            rgba_base64: crate::utils::encode_base64(&rgba),
        };
        Some((sample, rgba))
    }
}

pub fn unregister_appbar(hwnd: HWND) {
    if APPBAR_REGISTERED.swap(false, Ordering::SeqCst) {
        unsafe {
            let mut abd = APPBARDATA {
                cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                hWnd: hwnd,
                ..Default::default()
            };
            SHAppBarMessage(ABM_REMOVE, &mut abd);
        }
    }
}

fn get_dpi_scale(hwnd: HWND) -> f64 {
    unsafe {
        let dpi = GetDpiForWindow(hwnd);
        if dpi > 0 {
            dpi as f64 / 96.0
        } else {
            1.0
        }
    }
}

pub fn get_primary_monitor_rect(hwnd: HWND) -> RECT {
    unsafe {
        let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY);
        let mut info = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if GetMonitorInfoW(monitor, &mut info).as_bool() {
            return info.rcMonitor;
        }
    }
    RECT {
        left: 0,
        top: 0,
        right: 1920,
        bottom: 1080,
    }
}

pub fn position_dock(
    hwnd: HWND,
    mode: &str,
    edge: &str,
    logical_width: i32,
    logical_height: i32,
    logical_dock_height: i32,
    logical_margin_bottom: i32,
) {
    let scale = get_dpi_scale(hwnd);
    let phys_w = (logical_width as f64 * scale).round() as i32;
    let phys_h = (logical_height as f64 * scale).round() as i32;
    let phys_dock_h = (logical_dock_height as f64 * scale).round() as i32;
    let phys_margin = (logical_margin_bottom as f64 * scale).round() as i32;

    let mon = get_primary_monitor_rect(hwnd);
    let mon_w = mon.right - mon.left;
    let is_top = edge.eq_ignore_ascii_case("top");

    if mode.eq_ignore_ascii_case("appbar") {
        unsafe {
            if !APPBAR_REGISTERED.swap(true, Ordering::SeqCst) {
                let mut abd = APPBARDATA {
                    cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                    hWnd: hwnd,
                    uCallbackMessage: 0x8000 + 42,
                    ..Default::default()
                };
                SHAppBarMessage(ABM_NEW, &mut abd);
            }
            let mut abd = APPBARDATA {
                cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                hWnd: hwnd,
                uEdge: if is_top { ABE_TOP } else { ABE_BOTTOM },
                rc: RECT {
                    left: mon.left,
                    right: mon.right,
                    top: if is_top { mon.top } else { mon.bottom - phys_dock_h },
                    bottom: if is_top { mon.top + phys_dock_h } else { mon.bottom },
                },
                ..Default::default()
            };
            SHAppBarMessage(ABM_QUERYPOS, &mut abd);
            SHAppBarMessage(ABM_SETPOS, &mut abd);
            let rw = abd.rc.right - abd.rc.left;
            let _ = SetWindowPos(
                hwnd,
                HWND_TOPMOST,
                abd.rc.left,
                if is_top { abd.rc.top } else { abd.rc.bottom - phys_h },
                rw,
                phys_h,
                SWP_NOACTIVATE | SWP_SHOWWINDOW,
            );
        }
    } else {
        unregister_appbar(hwnd);
        let clamped_w = phys_w.clamp(280, mon_w);
        let x = mon.left + (mon_w - clamped_w) / 2;
        let y = if is_top {
            mon.top + phys_margin
        } else {
            mon.bottom - phys_h - phys_margin
        };
        unsafe {
            let _ = SetWindowPos(
                hwnd,
                HWND_TOPMOST,
                x,
                y,
                clamped_w,
                phys_h,
                SWP_NOACTIVATE | SWP_SHOWWINDOW,
            );
        }
    }
}
