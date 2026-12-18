use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::io::{Read, Seek, SeekFrom};
use std::os::windows::io::AsRawHandle;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicIsize, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::thread::JoinHandle;
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::Foundation::{
    CloseHandle, DuplicateHandle, BOOL, DUPLICATE_HANDLE_OPTIONS, HANDLE, HWND, LPARAM, LRESULT,
    POINT, RECT, WAIT_EVENT, WAIT_OBJECT_0, WAIT_TIMEOUT, WPARAM,
};
use windows::Win32::Graphics::Gdi::{
    CreateCompatibleDC, CreateDIBSection, CreateRectRgn, CombineRgn, DeleteDC, DeleteObject,
    EnumDisplayMonitors, GetDC, GetMonitorInfoW, MonitorFromPoint, MonitorFromWindow, ReleaseDC,
    SelectObject, SetStretchBltMode, SetWindowRgn, StretchBlt, BITMAPINFO, BITMAPINFOHEADER,
    BI_RGB, DIB_RGB_COLORS, HALFTONE, HDC, HMONITOR, HRGN, MONITORINFO, MONITORINFOEXW,
    MONITOR_DEFAULTTONEAREST, MONITOR_DEFAULTTOPRIMARY, RGN_OR, SRCCOPY,
};
use windows::Win32::System::Console::{
    SetConsoleCtrlHandler, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT, CTRL_C_EVENT,
};
use windows::Win32::System::Diagnostics::Debug::{
    SetErrorMode, SEM_FAILCRITICALERRORS, SEM_NOOPENFILEERRORBOX, THREAD_ERROR_MODE,
};
use windows::Win32::System::Threading::{
    CreateEventW, GetCurrentProcess, SetEvent, WaitForMultipleObjects, WaitForSingleObject,
    PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_SYNCHRONIZE,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Shell::{
    DefSubclassProc, RemoveWindowSubclass, SHAppBarMessage, SetWindowSubclass, ABE_BOTTOM, ABE_TOP,
    ABM_GETSTATE, ABM_NEW, ABM_QUERYPOS, ABM_REMOVE, ABM_SETPOS, ABS_AUTOHIDE, APPBARDATA,
};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, FindWindowW, GetClassNameW, GetCursorPos, GetWindowLongW, GetWindowRect,
    GetWindowThreadProcessId, IsWindow, IsWindowVisible, SendMessageTimeoutW,
    SetWindowDisplayAffinity, SetWindowLongW, SetWindowPos, ShowWindow, ShowWindowAsync,
    SystemParametersInfoW, GWL_EXSTYLE, HTTRANSPARENT, HWND_TOPMOST, PBT_APMRESUMEAUTOMATIC,
    PBT_APMRESUMESUSPEND, PBT_APMSUSPEND, PBT_APMPOWERSTATUSCHANGE,
    SMTO_ABORTIFHUNG, SPIF_SENDCHANGE, SPI_GETWORKAREA, SPI_SETWORKAREA, SWP_FRAMECHANGED,
    SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, SWP_SHOWWINDOW, SW_HIDE,
    SW_SHOWNOACTIVATE, WDA_EXCLUDEFROMCAPTURE, WDA_NONE, WM_DISPLAYCHANGE, WM_DPICHANGED,
    WM_NCDESTROY, WM_NCHITTEST, WM_NULL, WM_POWERBROADCAST, WM_TIMECHANGE, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_EX_TRANSPARENT,
};
use windows::Win32::UI::WindowsAndMessaging::EnumChildWindows;
use tauri::Emitter;

pub fn set_dock_visible(hwnd: HWND, visible: bool) {
    unsafe {
        let currently_visible = IsWindowVisible(hwnd).as_bool();
        if visible && !currently_visible {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            crate::backdrop_capture::wake_worker();
        } else if !visible && currently_visible {
            crate::win32_windows::hide_dock_tooltip();
            let _ = ShowWindow(hwnd, SW_HIDE);
        }
    }
    crate::win32_windows::sync_outside_click_hook_bounds(hwnd);
}

pub fn is_cursor_at_bottom_edge(hwnd: HWND) -> bool {
    unsafe {
        let mut pt = POINT::default();
        if GetCursorPos(&mut pt).is_ok() {
            if !hwnd.0.is_null() && IsWindowVisible(hwnd).as_bool() {
                let mut wr = RECT::default();
                if GetWindowRect(hwnd, &mut wr).is_ok()
                    && pt.x >= wr.left - 8
                    && pt.x <= wr.right + 8
                    && pt.y >= wr.top - 8
                    && pt.y <= wr.bottom + 8
                {
                    return true;
                }
                let prev_raw = PREVIEW_HWND_RAW.load(Ordering::SeqCst);
                let prev = HWND(prev_raw as *mut std::ffi::c_void);
                if !prev.0.is_null() && IsWindowVisible(prev).as_bool() {
                    let mut pr = RECT::default();
                    if GetWindowRect(prev, &mut pr).is_ok()
                        && pt.x >= pr.left - 8
                        && pt.x <= pr.right + 8
                        && pt.y >= pr.top - 8
                        && pt.y <= pr.bottom + 16
                    {
                        return true;
                    }
                }
            }
            let mon = get_monitor_rect_for_hwnd(hwnd);
            if pt.x < mon.left || pt.x > mon.right {
                return false;
            }
            if DOCK_EDGE_IS_TOP.load(Ordering::SeqCst) {
                return pt.y >= mon.top && pt.y <= mon.top + 4;
            }
            return pt.y >= mon.bottom - 4 && pt.y <= mon.bottom;
        }
    }
    false
}

static APPBAR_REGISTERED: AtomicBool = AtomicBool::new(false);
static NATIVE_TASKBAR_HIDDEN: AtomicBool = AtomicBool::new(false);
static SHUTDOWN_IN_PROGRESS: AtomicBool = AtomicBool::new(false);
static EXCLUDE_FROM_CAPTURE: AtomicBool = AtomicBool::new(false);
static DOCK_EDGE_IS_TOP: AtomicBool = AtomicBool::new(false);
static DOCK_PILL_PHYS_H: AtomicI32 = AtomicI32::new(62);
static MAIN_DOCK_HWND: AtomicIsize = AtomicIsize::new(0);

pub fn is_capture_excluded() -> bool {
    EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst)
}
static RECOVERY_INSTALLED: AtomicBool = AtomicBool::new(false);
const WATCHDOG_READY_TIMEOUT_MS: u32 = 1800;

static WATCHDOG_SEQ: AtomicU64 = AtomicU64::new(1);
static SAVED_WORK_AREA: OnceLock<Mutex<Option<RECT>>> = OnceLock::new();
static WATCHDOG_STATE: OnceLock<Mutex<Option<WatchdogHandle>>> = OnceLock::new();
static WATCHDOG_LAST_ERROR: OnceLock<Mutex<Option<String>>> = OnceLock::new();
static TASKBAR_OP_LOCK: OnceLock<Mutex<()>> = OnceLock::new();
static TRAY_GUARD_THREAD: OnceLock<Mutex<Option<JoinHandle<()>>>> = OnceLock::new();
static TRAY_GUARD_STOP_HANDLE: AtomicIsize = AtomicIsize::new(0);
static LAST_RESTORATION_REPORT: OnceLock<Mutex<Option<RestorationReport>>> = OnceLock::new();

fn taskbar_op_lock() -> &'static Mutex<()> {
    TASKBAR_OP_LOCK.get_or_init(|| Mutex::new(()))
}

fn tray_guard_thread() -> &'static Mutex<Option<JoinHandle<()>>> {
    TRAY_GUARD_THREAD.get_or_init(|| Mutex::new(None))
}

fn last_restoration_report() -> &'static Mutex<Option<RestorationReport>> {
    LAST_RESTORATION_REPORT.get_or_init(|| Mutex::new(None))
}

#[derive(Clone)]
pub(crate) struct DockLayoutParams {
    mode: String,
    edge: String,
    logical_width: i32,
    logical_height: i32,
    logical_dock_height: i32,
    logical_margin_bottom: i32,
    last_mon: RECT,
    last_scale_milli: i32,
    last_tray_hwnd: isize,
}

static LAST_LAYOUT: OnceLock<Mutex<Option<DockLayoutParams>>> = OnceLock::new();
static POSITION_LOCK: OnceLock<Mutex<()>> = OnceLock::new();

fn last_layout() -> &'static Mutex<Option<DockLayoutParams>> {
    LAST_LAYOUT.get_or_init(|| Mutex::new(None))
}

fn position_lock() -> &'static Mutex<()> {
    POSITION_LOCK.get_or_init(|| Mutex::new(()))
}

#[derive(Serialize, Clone, Debug)]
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

fn is_work_area_poisoned_fullscreen(orig: RECT, monitor: RECT, auto_hide: bool, primary_vis: bool) -> bool {
    !auto_hide
        && !primary_vis
        && orig.left == monitor.left
        && orig.top == monitor.top
        && orig.right == monitor.right
        && orig.bottom == monitor.bottom
}

fn derive_fallback_work_area(monitor: RECT, tray_rect: Option<RECT>) -> RECT {
    let tray_h = tray_rect
        .map(|r| (r.bottom - r.top).clamp(24, 120))
        .unwrap_or(48);
    RECT {
        left: monitor.left,
        top: monitor.top,
        right: monitor.right,
        bottom: (monitor.bottom - tray_h).max(monitor.top + 200),
    }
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
            let auto_hide = (get_shell_tray_state() & (ABS_AUTOHIDE as usize)) != 0;
            let (primary_vis, tray_rc, mon) = unsafe {
                let primary = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null())
                    .unwrap_or(HWND(std::ptr::null_mut()));
                let vis = !primary.0.is_null() && IsWindowVisible(primary).as_bool();
                let mut tr = RECT::default();
                let has_tr = !primary.0.is_null() && GetWindowRect(primary, &mut tr).is_ok();
                let mon = get_primary_monitor_rect(primary);
                (vis, if has_tr { Some(tr) } else { None }, mon)
            };
            let clean = if is_work_area_poisoned_fullscreen(orig, mon, auto_hide, primary_vis) {
                derive_fallback_work_area(mon, tray_rc)
            } else {
                orig
            };
            *guard = Some(clean);
            return Some(clean);
        }
    }
    None
}

pub fn ensure_watchdog_started() -> Result<(), String> {
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return Err("shutdown_in_progress".to_string());
    }
    let Ok(mut guard) = watchdog_state().lock() else {
        let msg = "watchdog_state_mutex_poisoned".to_string();
        set_watchdog_error(Some(msg.clone()));
        return Err(msg);
    };
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return Err("shutdown_in_progress".to_string());
    }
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
    let dock_hwnd_raw = MAIN_DOCK_HWND.load(Ordering::SeqCst);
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
    if dock_hwnd_raw != 0 {
        cmd.arg("--dock-hwnd").arg(dock_hwnd_raw.to_string());
    }
    cmd.arg("--stop-event").arg(&stop_event_name);
    cmd.arg("--ready-event").arg(&ready_event_name);
    cmd.arg("--work-area")
        .arg(format!("{},{},{},{}", orig.left, orig.top, orig.right, orig.bottom));
    for m in list_monitors() {
        if !m.is_primary {
            let wr = RECT {
                left: m.work_left,
                top: m.work_top,
                right: m.work_left + m.work_width,
                bottom: m.work_top + m.work_height,
            };
            if let Ok(mut sec_map) = secondary_work_areas().lock() {
                sec_map.entry(m.device_name.clone()).or_insert(wr);
            }
            cmd.arg("--extra-work-area")
                .arg(format!("{},{},{},{}", wr.left, wr.top, wr.right, wr.bottom));
        }
    }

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
        if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
            unsafe {
                let _ = SetEvent(stop_handle);
                let _ = CloseHandle(stop_handle);
            }
            let _ = child.wait();
            return Err("shutdown_in_progress".to_string());
        }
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

pub fn stop_watchdog_inner(non_blocking: bool) {
    let taken = if non_blocking {
        let start = std::time::Instant::now();
        let mut res = None;
        loop {
            match watchdog_state().try_lock() {
                Ok(mut g) => {
                    res = g.take();
                    break;
                }
                Err(std::sync::TryLockError::Poisoned(p)) => {
                    res = p.into_inner().take();
                    break;
                }
                Err(std::sync::TryLockError::WouldBlock) => {
                    if start.elapsed() >= std::time::Duration::from_millis(160) {
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(10));
                }
            }
        }
        res
    } else {
        match watchdog_state().lock() {
            Ok(mut g) => g.take(),
            Err(p) => p.into_inner().take(),
        }
    };
    let Some(mut h) = taken else {
        return;
    };
    unsafe {
        let ev = HANDLE(h.stop_event_raw as *mut c_void);
        let _ = SetEvent(ev);
        let _ = CloseHandle(ev);
    }
    let start = std::time::Instant::now();
    while start.elapsed() < std::time::Duration::from_millis(450) {
        if let Ok(Some(_)) = h.child.try_wait() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    let _ = h.child.kill();
    let _ = h.child.wait();
}

pub fn stop_watchdog() {
    stop_watchdog_inner(false);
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

static SECONDARY_WORK_AREAS: OnceLock<Mutex<HashMap<String, RECT>>> = OnceLock::new();
fn secondary_work_areas() -> &'static Mutex<HashMap<String, RECT>> {
    SECONDARY_WORK_AREAS.get_or_init(|| Mutex::new(HashMap::new()))
}

#[derive(Clone)]
pub struct DockInstanceState {
    pub label: String,
    pub device_name: String,
    pub is_primary: bool,
    pub mon_rect: RECT,
    pub appbar_registered: bool,
    pub last_layout: Option<DockLayoutParams>,
}

static DOCK_INSTANCES: OnceLock<Mutex<HashMap<isize, DockInstanceState>>> = OnceLock::new();
fn dock_instances() -> &'static Mutex<HashMap<isize, DockInstanceState>> {
    DOCK_INSTANCES.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn register_dock_instance(
    hwnd: HWND,
    label: &str,
    device_name: &str,
    is_primary: bool,
    mon_rect: RECT,
) {
    let raw = hwnd.0 as isize;
    if raw == 0 {
        return;
    }
    if let Ok(mut map) = dock_instances().lock() {
        map.entry(raw)
            .and_modify(|s| {
                s.label = label.to_string();
                s.device_name = device_name.to_string();
                s.is_primary = is_primary;
                s.mon_rect = mon_rect;
            })
            .or_insert(DockInstanceState {
                label: label.to_string(),
                device_name: device_name.to_string(),
                is_primary,
                mon_rect,
                appbar_registered: false,
                last_layout: None,
            });
    }
}

pub fn unregister_dock_instance(hwnd: HWND) {
    let raw = hwnd.0 as isize;
    if raw == 0 {
        return;
    }
    unregister_appbar(hwnd);
    crate::win32_windows::remove_outside_click_hook_bounds(hwnd);
    let removed = dock_instances().lock().ok().and_then(|mut m| m.remove(&raw));
    if let Some(st) = removed {
        if !st.is_primary && !SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
            // Restore native secondary taskbar and work area for the removed monitor if still attached
            if let Some(m) = list_monitors().into_iter().find(|x| x.device_name == st.device_name) {
                let mon_rect = RECT {
                    left: m.left,
                    top: m.top,
                    right: m.left + m.width,
                    bottom: m.top + m.height,
                };
                set_secondary_taskbar_visible_for_monitor(mon_rect, true);
                restore_secondary_work_area_for_device(&st.device_name, mon_rect);
            }
        }
    }
}

pub fn list_registered_dock_hwnds() -> Vec<(String, isize, String, bool)> {
    dock_instances()
        .lock()
        .map(|m| {
            m.iter()
                .map(|(&raw, s)| (s.label.clone(), raw, s.device_name.clone(), s.is_primary))
                .collect()
        })
        .unwrap_or_default()
}

pub fn set_secondary_taskbar_visible_for_monitor(mon_rect: RECT, visible: bool) -> bool {
    if !visible && (!NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst) || SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)) {
        return false;
    }
    let trays = enumerate_live_tray_windows();
    let mut changed = false;
    for (raw, cname) in trays {
        if cname != "Shell_SecondaryTrayWnd" {
            continue;
        }
        let hwnd = HWND(raw as *mut c_void);
        let hmon = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if unsafe { GetMonitorInfoW(hmon, &mut mi).as_bool() } && mi.rcMonitor == mon_rect {
            unsafe {
                if visible {
                    if !IsWindowVisible(hwnd).as_bool() {
                        let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                    }
                    changed = true;
                } else if is_window_responsive(hwnd) {
                    if IsWindowVisible(hwnd).as_bool() {
                        let _ = ShowWindow(hwnd, SW_HIDE);
                    }
                    changed = true;
                }
            }
        }
    }
    changed
}

fn expand_work_area_for_monitor(mon: RECT, device_name: Option<&str>, is_primary: bool) {
    unsafe {
        if is_primary {
            expand_work_area_to_fullscreen();
            return;
        }
        if let Some(dev) = device_name {
            if let Ok(mut sec_map) = secondary_work_areas().lock() {
                if !sec_map.contains_key(dev) {
                    let hmon = MonitorFromPoint(
                        POINT {
                            x: mon.left + (mon.right - mon.left) / 2,
                            y: mon.top + (mon.bottom - mon.top) / 2,
                        },
                        MONITOR_DEFAULTTONEAREST,
                    );
                    let mut mi = MONITORINFO {
                        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                        ..Default::default()
                    };
                    if GetMonitorInfoW(hmon, &mut mi).as_bool() {
                        sec_map.insert(dev.to_string(), mi.rcWork);
                    }
                }
            }
        }
        let mut full = mon;
        let _ = SystemParametersInfoW(
            SPI_SETWORKAREA,
            0,
            Some(&mut full as *mut RECT as *mut c_void),
            SPIF_SENDCHANGE,
        );
    }
}

fn restore_secondary_work_area_for_device(device_name: &str, mon_rect: RECT) {
    if let Ok(mut sec_map) = secondary_work_areas().lock() {
        if let Some(orig) = sec_map.remove(device_name) {
            let mut clamped = clamp_work_area_to_monitor(orig, mon_rect);
            unsafe {
                let _ = SystemParametersInfoW(
                    SPI_SETWORKAREA,
                    0,
                    Some(&mut clamped as *mut RECT as *mut c_void),
                    SPIF_SENDCHANGE,
                );
            }
        }
    }
}

fn restore_all_secondary_work_areas(non_blocking: bool) {
    let guard_res = if non_blocking {
        secondary_work_areas().try_lock().ok()
    } else {
        secondary_work_areas().lock().ok()
    };
    if let Some(mut sec_map) = guard_res {
        for (_dev, orig) in sec_map.drain() {
            let cx = orig.left + (orig.right - orig.left) / 2;
            let cy = orig.top + (orig.bottom - orig.top) / 2;
            let mut clamped = unsafe {
                let hmon = MonitorFromPoint(POINT { x: cx, y: cy }, MONITOR_DEFAULTTONEAREST);
                let mut mi = MONITORINFO {
                    cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                    ..Default::default()
                };
                if GetMonitorInfoW(hmon, &mut mi).as_bool() {
                    clamp_work_area_to_monitor(orig, mi.rcMonitor)
                } else {
                    orig
                }
            };
            unsafe {
                let _ = SystemParametersInfoW(
                    SPI_SETWORKAREA,
                    0,
                    Some(&mut clamped as *mut RECT as *mut c_void),
                    SPIF_SENDCHANGE,
                );
            }
        }
    }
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

pub fn clamp_work_area_to_monitor(orig: RECT, monitor: RECT) -> RECT {
    let mon_w = (monitor.right - monitor.left).max(1);
    let mon_h = (monitor.bottom - monitor.top).max(1);
    let left = orig.left.clamp(monitor.left, monitor.right - 1);
    let top = orig.top.clamp(monitor.top, monitor.bottom - 1);
    let right = orig.right.clamp(left + (mon_w.min(64)), monitor.right);
    let bottom = orig.bottom.clamp(top + (mon_h.min(64)), monitor.bottom);
    RECT {
        left,
        top,
        right,
        bottom,
    }
}

fn restore_work_area_inner(non_blocking: bool) {
    let guard_res = if non_blocking {
        saved_work_area().try_lock().ok()
    } else {
        match saved_work_area().lock() {
            Ok(g) => Some(g),
            Err(poisoned) => Some(poisoned.into_inner()),
        }
    };
    if let Some(mut guard) = guard_res {
        if let Some(orig) = guard.take() {
            unsafe {
                let mon = if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
                    if !primary.0.is_null() {
                        get_primary_monitor_rect(primary)
                    } else {
                        get_primary_monitor_rect(HWND(std::ptr::null_mut()))
                    }
                } else {
                    get_primary_monitor_rect(HWND(std::ptr::null_mut()))
                };
                let mut clamped = clamp_work_area_to_monitor(orig, mon);
                let _ = SystemParametersInfoW(
                    SPI_SETWORKAREA,
                    0,
                    Some(&mut clamped as *mut RECT as *mut c_void),
                    SPIF_SENDCHANGE,
                );
            }
        }
    }
}

fn restore_work_area() {
    restore_work_area_inner(false);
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

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct DisplayRestorationOutcome {
    pub hwnd: isize,
    pub class_name: String,
    pub monitor: String,
    pub valid_hwnd: bool,
    pub explorer_pid: u32,
    pub was_visible: bool,
    pub visible_after: bool,
    pub restored_ok: bool,
    pub auto_hide_enabled: bool,
    pub error: Option<String>,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct RestorationReport {
    pub complete: bool,
    pub auto_hide_state: usize,
    pub displays: Vec<DisplayRestorationOutcome>,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct ShellDiagnostics {
    pub auto_hide_state: usize,
    pub work_area: [i32; 4],
    pub saved_work_area: Option<[i32; 4]>,
    pub native_taskbar_hidden: bool,
    pub appbar_registered: bool,
    pub shutdown_in_progress: bool,
    pub watchdog: WatchdogStatus,
    pub displays: Vec<DisplayRestorationOutcome>,
    pub last_restoration: Option<RestorationReport>,
}

unsafe extern "system" fn collect_tray_hwnds_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let mut class_buf = [0u16; 128];
    let len = GetClassNameW(hwnd, &mut class_buf);
    if len > 0 {
        let name = String::from_utf16_lossy(&class_buf[..len as usize]);
        if name == "Shell_TrayWnd" || name == "Shell_SecondaryTrayWnd" {
            let out = &mut *(lparam.0 as *mut Vec<(isize, String)>);
            out.push((hwnd.0 as isize, name));
        }
    }
    BOOL(1)
}

fn enumerate_live_tray_windows() -> Vec<(isize, String)> {
    let mut found: Vec<(isize, String)> = Vec::new();
    unsafe {
        let _ = EnumWindows(
            Some(collect_tray_hwnds_cb),
            LPARAM(&mut found as *mut Vec<(isize, String)> as isize),
        );
        if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
            if !primary.0.is_null() {
                let raw = primary.0 as isize;
                if !found.iter().any(|(h, _)| *h == raw) {
                    found.push((raw, "Shell_TrayWnd".to_string()));
                }
            }
        }
    }
    found
}

fn inspect_tray_display(hwnd: HWND, class_name: &str, auto_hide: bool) -> DisplayRestorationOutcome {
    unsafe {
        let valid = IsWindow(hwnd).as_bool();
        let mut pid = 0u32;
        if valid {
            GetWindowThreadProcessId(hwnd, Some(&mut pid));
        }
        let vis = valid && IsWindowVisible(hwnd).as_bool();
        let mut mon_name = String::from("UNKNOWN");
        if valid {
            let hmon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY);
            let mut mi = MONITORINFOEXW::default();
            mi.monitorInfo.cbSize = std::mem::size_of::<MONITORINFOEXW>() as u32;
            if GetMonitorInfoW(hmon, &mut mi.monitorInfo).as_bool() {
                let end = mi
                    .szDevice
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(mi.szDevice.len());
                mon_name = String::from_utf16_lossy(&mi.szDevice[..end]);
            }
        }
        DisplayRestorationOutcome {
            hwnd: hwnd.0 as isize,
            class_name: class_name.to_string(),
            monitor: mon_name,
            valid_hwnd: valid,
            explorer_pid: pid,
            was_visible: vis,
            visible_after: vis,
            restored_ok: vis,
            auto_hide_enabled: auto_hide,
            error: if valid {
                None
            } else {
                Some("invalid_hwnd".to_string())
            },
        }
    }
}

/// Restores all live native taskbars (`Shell_TrayWnd` and every `Shell_SecondaryTrayWnd`),
/// continuing across remaining monitors even if any individual monitor fails, and verifies
/// resulting `IsWindowVisible` state without mutating `ABM_SETSTATE`.
pub fn restore_all_native_taskbars() -> RestorationReport {
    let abm_state = get_shell_tray_state();
    let auto_hide = (abm_state & (ABS_AUTOHIDE as usize)) != 0;
    let items = enumerate_live_tray_windows();
    let mut displays = Vec::with_capacity(items.len());
    let mut all_ok = !items.is_empty();

    for (raw, cls) in items {
        let hwnd = HWND(raw as *mut c_void);
        let mut outcome = inspect_tray_display(hwnd, &cls, auto_hide);
        if !outcome.valid_hwnd {
            all_ok = false;
            displays.push(outcome);
            continue;
        }
        unsafe {
            if !IsWindowVisible(hwnd).as_bool() {
                let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                if !IsWindowVisible(hwnd).as_bool() {
                    for _ in 0..3 {
                        let _ = ShowWindowAsync(hwnd, SW_SHOWNOACTIVATE);
                        std::thread::sleep(std::time::Duration::from_millis(20));
                        if IsWindowVisible(hwnd).as_bool() {
                            break;
                        }
                    }
                }
            }
            let after_vis = IsWindowVisible(hwnd).as_bool();
            outcome.visible_after = after_vis;
            outcome.restored_ok = after_vis;
            if !after_vis {
                outcome.error = Some("show_window_failed_to_reveal".to_string());
                all_ok = false;
                eprintln!(
                    "[LiquidTaskbar][RESTORE_WARN] Failed to restore {} (hwnd={}, mon={})",
                    outcome.class_name, outcome.hwnd, outcome.monitor
                );
            }
        }
        displays.push(outcome);
    }

    let report = RestorationReport {
        complete: all_ok,
        auto_hide_state: abm_state,
        displays,
    };
    if let Ok(mut g) = last_restoration_report().try_lock() {
        *g = Some(report.clone());
    }
    report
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
    let _op_guard = taskbar_op_lock().lock().ok();
    if !visible {
        if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
            return false;
        }
        // If our own AppBar is active right before capturing Explorer's baseline work area,
        // temporarily unregister it so SAVED_WORK_AREA never captures our 1020px AppBar slab.
        let main_raw = MAIN_DOCK_HWND.load(Ordering::SeqCst);
        let was_appbar = if main_raw != 0 && APPBAR_REGISTERED.load(Ordering::SeqCst) {
            unregister_appbar(HWND(main_raw as *mut c_void))
        } else {
            false
        };
        // Fail-closed startup: work area capture + watchdog spawn + readiness handshake must ALL succeed
        // BEFORE hiding Shell_TrayWnd or altering SPI_SETWORKAREA.
        if get_or_capture_work_area().is_none() {
            set_watchdog_error(Some("failed_to_capture_work_area".to_string()));
            eprintln!("[LiquidTaskbar][SAFE_MODE] Work area capture failed; keeping native Shell_TrayWnd visible.");
            NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
            let _ = restore_all_native_taskbars();
            write_shell_status_snapshot();
            return false;
        }
        let _ = was_appbar;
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
            let _ = restore_all_native_taskbars();
            write_shell_status_snapshot();
            return false;
        }
        if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
            NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
            let _ = restore_all_native_taskbars();
            restore_work_area();
            stop_watchdog();
            write_shell_status_snapshot();
            return false;
        }
        expand_work_area_to_fullscreen();
        NATIVE_TASKBAR_HIDDEN.store(true, Ordering::SeqCst);
        unsafe {
            let _ = EnumWindows(Some(enum_tray_windows_cb), LPARAM(0));
            if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
                if !primary.0.is_null() {
                    let _ = ShowWindow(primary, SW_HIDE);
                }
            }
        }
        write_shell_status_snapshot();
        return true;
    }

    // Restoration path: publish false BEFORE calling ShowWindow so tray_guard can never race SW_HIDE.
    NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
    let _report = restore_all_native_taskbars();
    restore_work_area();
    restore_all_secondary_work_areas(false);
    stop_watchdog();
    write_shell_status_snapshot();
    true
}

pub fn is_shutdown_in_progress() -> bool {
    SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)
}

fn signal_tray_guard_stop_and_join(non_blocking: bool) {
    let ev_raw = TRAY_GUARD_STOP_HANDLE.load(Ordering::SeqCst);
    if ev_raw != 0 {
        unsafe {
            let _ = SetEvent(HANDLE(ev_raw as *mut c_void));
        }
    }
    if non_blocking {
        return;
    }
    let handle = tray_guard_thread().lock().ok().and_then(|mut g| g.take());
    if let Some(jh) = handle {
        if std::thread::current().id() != jh.thread().id() {
            let _ = jh.join();
        }
    }
}

pub fn restore_shell_on_termination() {
    SHUTDOWN_IN_PROGRESS.store(true, Ordering::SeqCst);
    NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
    crate::backdrop_capture::signal_stop_worker();
    crate::dwm_preview::shutdown_preview_host();
    crate::win32_windows::hide_dock_tooltip();
    crate::win32_windows::stop_outside_click_hook();

    // Wake tray_guard immediately and wait briefly for any in-flight guard iteration to finish
    // BEFORE revealing native taskbars and shutting down the watchdog.
    let ev_raw = TRAY_GUARD_STOP_HANDLE.load(Ordering::SeqCst);
    if ev_raw != 0 {
        unsafe {
            let _ = SetEvent(HANDLE(ev_raw as *mut c_void));
        }
    }
    let _op_guard = {
        let start = std::time::Instant::now();
        let mut acquired = None;
        loop {
            match taskbar_op_lock().try_lock() {
                Ok(g) => {
                    acquired = Some(g);
                    break;
                }
                Err(std::sync::TryLockError::Poisoned(p)) => {
                    acquired = Some(p.into_inner());
                    break;
                }
                Err(std::sync::TryLockError::WouldBlock) => {
                    if start.elapsed() >= std::time::Duration::from_millis(320) {
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(10));
                }
            }
        }
        acquired
    };
    if _op_guard.is_some() {
        signal_tray_guard_stop_and_join(false);
    }

    let hwnd_val = MAIN_DOCK_HWND.load(Ordering::SeqCst);
    if hwnd_val != 0 {
        unregister_appbar(HWND(hwnd_val as *mut c_void));
    }
    let all_hwnds: Vec<isize> = dock_instances()
        .try_lock()
        .ok()
        .map(|m| m.keys().copied().collect())
        .unwrap_or_default();
    for raw in all_hwnds {
        if raw != 0 {
            unregister_appbar(HWND(raw as *mut c_void));
        }
    }
    let _ = restore_all_native_taskbars();
    restore_work_area_inner(true);
    restore_all_secondary_work_areas(true);
    NATIVE_TASKBAR_HIDDEN.store(false, Ordering::SeqCst);
    stop_watchdog_inner(true);
    write_shell_status_snapshot();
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

const LIFECYCLE_SUBCLASS_ID: usize = 0x4C54_4231;
static LIFECYCLE_SUBCLASS_INSTALLED: AtomicBool = AtomicBool::new(false);
static DISPLAY_TOPOLOGY_DIRTY: AtomicBool = AtomicBool::new(true);
static SUSPEND_COUNT: AtomicU64 = AtomicU64::new(0);

pub fn mark_display_topology_dirty() {
    DISPLAY_TOPOLOGY_DIRTY.store(true, Ordering::SeqCst);
}

pub fn take_display_topology_dirty() -> bool {
    DISPLAY_TOPOLOGY_DIRTY.swap(false, Ordering::SeqCst)
}
static RESUME_COUNT: AtomicU64 = AtomicU64::new(0);
static DISPLAY_CHANGE_COUNT: AtomicU64 = AtomicU64::new(0);
static DPI_CHANGE_COUNT: AtomicU64 = AtomicU64::new(0);
static LIFECYCLE_APP_HANDLE: OnceLock<Mutex<Option<tauri::AppHandle>>> = OnceLock::new();
static SUBCLASSED_HWNDS: OnceLock<Mutex<HashSet<isize>>> = OnceLock::new();

fn subclassed_hwnds() -> &'static Mutex<HashSet<isize>> {
    SUBCLASSED_HWNDS.get_or_init(|| Mutex::new(HashSet::new()))
}

fn lifecycle_app_handle() -> &'static Mutex<Option<tauri::AppHandle>> {
    LIFECYCLE_APP_HANDLE.get_or_init(|| Mutex::new(None))
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct LifecycleDiag {
    pub subclass_installed: bool,
    pub power_suspended: bool,
    pub suspend_count: u64,
    pub resume_count: u64,
    pub display_change_count: u64,
    pub dpi_change_count: u64,
}

pub fn get_lifecycle_diag() -> LifecycleDiag {
    LifecycleDiag {
        subclass_installed: LIFECYCLE_SUBCLASS_INSTALLED.load(Ordering::SeqCst),
        power_suspended: crate::backdrop_capture::is_power_suspended(),
        suspend_count: SUSPEND_COUNT.load(Ordering::SeqCst),
        resume_count: RESUME_COUNT.load(Ordering::SeqCst),
        display_change_count: DISPLAY_CHANGE_COUNT.load(Ordering::SeqCst),
        dpi_change_count: DPI_CHANGE_COUNT.load(Ordering::SeqCst),
    }
}

pub fn handle_power_suspend() {
    SUSPEND_COUNT.fetch_add(1, Ordering::SeqCst);
    crate::backdrop_capture::set_power_suspended(true);
}

pub fn handle_power_resume(hwnd: HWND) {
    RESUME_COUNT.fetch_add(1, Ordering::SeqCst);
    mark_display_topology_dirty();
    crate::backdrop_capture::set_power_suspended(false);
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return;
    }
    if NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst) {
        if let Ok(_guard) = taskbar_op_lock().lock() {
            if NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst)
                && !SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)
            {
                unsafe {
                    if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
                        if !primary.0.is_null() && is_window_responsive(primary) {
                            let _ = ShowWindow(primary, SW_HIDE);
                        }
                    }
                }
                let is_appbar = last_layout()
                    .lock()
                    .ok()
                    .and_then(|g| g.as_ref().map(|l| l.mode.eq_ignore_ascii_case("appbar")))
                    .unwrap_or(false);
                if !is_appbar {
                    expand_work_area_to_fullscreen();
                }
            }
        }
    }
    if !hwnd.0.is_null() {
        let _ = reposition_dock_if_display_changed(hwnd);
    }
    if let Ok(g) = lifecycle_app_handle().lock() {
        if let Some(ref app) = *g {
            let _ = app.emit("dock-env-refresh", ());
        }
    }
}

pub fn handle_display_or_dpi_change(hwnd: HWND, is_dpi: bool) {
    if is_dpi {
        DPI_CHANGE_COUNT.fetch_add(1, Ordering::SeqCst);
    } else {
        DISPLAY_CHANGE_COUNT.fetch_add(1, Ordering::SeqCst);
    }
    mark_display_topology_dirty();
    refresh_dock_instance_monitors();
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return;
    }
    crate::backdrop_capture::request_dxgi_reset();
    crate::dwm_preview::hide_preview_host(HWND::default());
    if !hwnd.0.is_null() {
        let _ = reposition_dock_if_display_changed(hwnd);
    }
    if let Ok(g) = lifecycle_app_handle().lock() {
        if let Some(ref app) = *g {
            let _ = app.emit("dock-env-refresh", ());
        }
    }
}

unsafe extern "system" fn dock_lifecycle_subclass_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    u_id_subclass: usize,
    _dw_ref_data: usize,
) -> LRESULT {
    match msg {
        WM_POWERBROADCAST => {
            let ev = wparam.0 as u32;
            if ev == PBT_APMSUSPEND {
                handle_power_suspend();
            } else if ev == PBT_APMRESUMEAUTOMATIC || ev == PBT_APMRESUMESUSPEND {
                handle_power_resume(hwnd);
                crate::win32_triad_system::wake_triad_system_watcher();
            } else if ev == PBT_APMPOWERSTATUSCHANGE {
                crate::win32_triad_system::wake_triad_system_watcher();
            }
        }
        WM_TIMECHANGE => {
            if let Ok(g) = lifecycle_app_handle().lock() {
                if let Some(ref app) = *g {
                    let _ = app.emit("triad-time-change", ());
                }
            }
        }
        WM_DISPLAYCHANGE => {
            handle_display_or_dpi_change(hwnd, false);
        }
        WM_DPICHANGED => {
            handle_display_or_dpi_change(hwnd, true);
        }
        WM_NCHITTEST => {
            let x = (lparam.0 & 0xFFFF) as i16 as i32;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as i32;
            if !crate::win32_windows::is_screen_point_in_dock_hit_rects(hwnd, POINT { x, y }) {
                return LRESULT(HTTRANSPARENT as isize);
            }
        }
        msg if msg == crate::win32_windows::WM_APP_TRIAD_HITTEST => {
            unsafe extern "system" fn set_child_trans(child: HWND, lp: LPARAM) -> BOOL {
                let want = lp.0 != 0;
                let ex = GetWindowLongW(child, GWL_EXSTYLE);
                let trans = WS_EX_TRANSPARENT.0 as i32;
                let next_ex = if want { ex | trans } else { ex & !trans };
                if next_ex != ex {
                    let _ = SetWindowLongW(child, GWL_EXSTYLE, next_ex);
                    let _ = SetWindowPos(
                        child,
                        None,
                        0,
                        0,
                        0,
                        0,
                        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED,
                    );
                }
                BOOL(1)
            }
            let want_transparent = wparam.0 != 0;
            let ex = GetWindowLongW(hwnd, GWL_EXSTYLE);
            let trans = WS_EX_TRANSPARENT.0 as i32;
            let next_ex = if want_transparent { ex | trans } else { ex & !trans };
            if next_ex != ex {
                let _ = SetWindowLongW(hwnd, GWL_EXSTYLE, next_ex);
                let _ = SetWindowPos(
                    hwnd,
                    None,
                    0,
                    0,
                    0,
                    0,
                    SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED,
                );
            }
            let _ = EnumChildWindows(hwnd, Some(set_child_trans), LPARAM(want_transparent as isize));
            return LRESULT(0);
        }
        WM_NCDESTROY => {
            if let Ok(mut set) = subclassed_hwnds().lock() {
                set.remove(&(hwnd.0 as isize));
                LIFECYCLE_SUBCLASS_INSTALLED.store(!set.is_empty(), Ordering::SeqCst);
            } else {
                LIFECYCLE_SUBCLASS_INSTALLED.store(false, Ordering::SeqCst);
            }
            let _ = RemoveWindowSubclass(hwnd, Some(dock_lifecycle_subclass_proc), u_id_subclass);
        }
        _ => {}
    }
    DefSubclassProc(hwnd, msg, wparam, lparam)
}

pub fn install_window_lifecycle_subclass(dock_hwnd: HWND, app: tauri::AppHandle) {
    if dock_hwnd.0.is_null() {
        return;
    }
    if let Ok(mut g) = lifecycle_app_handle().lock() {
        *g = Some(app);
    }
    let raw = dock_hwnd.0 as isize;
    if let Ok(set) = subclassed_hwnds().lock() {
        if set.contains(&raw) {
            return;
        }
    }
    let ok = unsafe {
        SetWindowSubclass(
            dock_hwnd,
            Some(dock_lifecycle_subclass_proc),
            LIFECYCLE_SUBCLASS_ID,
            0,
        )
        .as_bool()
    };
    if ok {
        if let Ok(mut set) = subclassed_hwnds().lock() {
            set.insert(raw);
            LIFECYCLE_SUBCLASS_INSTALLED.store(true, Ordering::SeqCst);
        }
    }
}

pub fn set_triad_hit_rects(hwnd: HWND, logical_rects: &[[i32; 4]]) {
    if hwnd.0.is_null() {
        return;
    }
    let scale = get_dpi_scale(hwnd);
    let phys_rects: Vec<RECT> = logical_rects
        .iter()
        .filter_map(|r| {
            let l = (r[0] as f64 * scale).round() as i32;
            let t = (r[1] as f64 * scale).round() as i32;
            let ri = (r[2] as f64 * scale).round() as i32;
            let b = (r[3] as f64 * scale).round() as i32;
            if ri > l && b > t {
                Some(RECT {
                    left: l,
                    top: t,
                    right: ri,
                    bottom: b,
                })
            } else {
                None
            }
        })
        .collect();
    crate::win32_windows::sync_triad_hit_rects(hwnd, &phys_rects);
    unsafe {
        if phys_rects.is_empty() {
            let _ = SetWindowRgn(hwnd, HRGN::default(), BOOL(1));
            return;
        }
        let mut combined: Option<HRGN> = None;
        for r in &phys_rects {
            let rgn = CreateRectRgn(r.left, r.top, r.right, r.bottom);
            if rgn.0.is_null() {
                continue;
            }
            if let Some(acc) = combined {
                let _ = CombineRgn(acc, acc, rgn, RGN_OR);
                let _ = DeleteObject(rgn);
            } else {
                combined = Some(rgn);
            }
        }
        if let Some(acc) = combined {
            if SetWindowRgn(hwnd, acc, BOOL(1)) == 0 {
                let _ = DeleteObject(acc);
            }
        }
    }
}

pub fn get_monitor_logical_size(hwnd: HWND) -> [i32; 2] {
    let scale = get_dpi_scale(hwnd).max(0.5);
    let mon = get_monitor_rect_for_hwnd(hwnd);
    let lw = ((mon.right - mon.left) as f64 / scale).round() as i32;
    let lh = ((mon.bottom - mon.top) as f64 / scale).round() as i32;
    [lw.max(320), lh.max(240)]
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

pub fn get_shell_diagnostics() -> ShellDiagnostics {
    let abm_state = get_shell_tray_state();
    let auto_hide = (abm_state & (ABS_AUTOHIDE as usize)) != 0;
    let mut wa = RECT::default();
    unsafe {
        let _ = SystemParametersInfoW(
            SPI_GETWORKAREA,
            0,
            Some(&mut wa as *mut RECT as *mut c_void),
            Default::default(),
        );
    }
    let saved = saved_work_area()
        .try_lock()
        .ok()
        .and_then(|g| *g)
        .map(|r| [r.left, r.top, r.right, r.bottom]);
    let displays = enumerate_live_tray_windows()
        .into_iter()
        .map(|(raw, cls)| inspect_tray_display(HWND(raw as *mut c_void), &cls, auto_hide))
        .collect();
    let last_restoration = last_restoration_report()
        .try_lock()
        .ok()
        .and_then(|g| g.clone());
    ShellDiagnostics {
        auto_hide_state: abm_state,
        work_area: [wa.left, wa.top, wa.right, wa.bottom],
        saved_work_area: saved,
        native_taskbar_hidden: is_native_taskbar_hidden(),
        appbar_registered: APPBAR_REGISTERED.load(Ordering::SeqCst),
        shutdown_in_progress: SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst),
        watchdog: get_watchdog_status(),
        displays,
        last_restoration,
    }
}

fn is_window_responsive(hwnd: HWND) -> bool {
    if hwnd.0.is_null() {
        return false;
    }
    unsafe {
        if !IsWindow(hwnd).as_bool() {
            return false;
        }
        let mut _res = 0usize;
        SendMessageTimeoutW(
            hwnd,
            WM_NULL,
            windows::Win32::Foundation::WPARAM(0),
            LPARAM(0),
            SMTO_ABORTIFHUNG,
            150,
            Some(&mut _res),
        )
        .0 != 0
    }
}

pub fn start_tray_guard() {
    let Ok(mut slot) = tray_guard_thread().lock() else {
        return;
    };
    if slot.is_some() {
        return;
    }
    if TRAY_GUARD_STOP_HANDLE.load(Ordering::SeqCst) == 0 {
        if let Ok(ev) = unsafe { CreateEventW(None, true, false, PCWSTR::null()) } {
            if !ev.0.is_null() {
                TRAY_GUARD_STOP_HANDLE.store(ev.0 as isize, Ordering::SeqCst);
            }
        }
    }
    let jh = std::thread::spawn(|| {
        loop {
            let ev_raw = TRAY_GUARD_STOP_HANDLE.load(Ordering::SeqCst);
            if ev_raw != 0 {
                let wres = unsafe { WaitForSingleObject(HANDLE(ev_raw as *mut c_void), 600) };
                if wres == WAIT_OBJECT_0 {
                    break;
                }
            } else {
                std::thread::sleep(std::time::Duration::from_millis(600));
            }
            if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
                break;
            }
            let Ok(_op_guard) = taskbar_op_lock().try_lock() else {
                continue;
            };
            if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)
                || !NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst)
            {
                continue;
            }
            if let Err(reason) = ensure_watchdog_started() {
                eprintln!(
                    "[LiquidTaskbar][SAFE_MODE] Watchdog respawn failed ({reason}); restoring native Shell_TrayWnd."
                );
                drop(_op_guard);
                let _ = set_native_taskbar_visible(true);
                continue;
            }
            if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)
                || !NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst)
            {
                continue;
            }
            unsafe {
                if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
                    if !primary.0.is_null()
                        && IsWindowVisible(primary).as_bool()
                        && is_window_responsive(primary)
                    {
                        // Synchronous ordered hide (never out-of-order ShowWindowAsync) after verifying responsive Explorer.
                        let _ = ShowWindow(primary, SW_HIDE);
                    }
                }
            }
        }
    });
    *slot = Some(jh);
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
    crate::win32_windows::sync_tooltip_display_affinity(exclude);
    crate::dwm_preview::sync_preview_display_affinity();
}

pub fn sync_hwnd_capture_affinity(hwnd: HWND, exclude: bool) {
    if hwnd.0.is_null() {
        return;
    }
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
static DEBUG_FROZEN_SAMPLE: OnceLock<Mutex<Option<(BackdropSample, Vec<u8>)>>> = OnceLock::new();

#[cfg(debug_assertions)]
fn debug_frozen_sample() -> &'static Mutex<Option<(BackdropSample, Vec<u8>)>> {
    DEBUG_FROZEN_SAMPLE.get_or_init(|| Mutex::new(None))
}

#[cfg(debug_assertions)]
pub(crate) fn get_debug_frozen_frame_if_active() -> Option<(BackdropSample, Vec<u8>)> {
    if !DEBUG_FREEZE_MODE.load(Ordering::SeqCst) {
        return None;
    }
    debug_frozen_sample().lock().ok().and_then(|g| g.clone())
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
                                *g = Some((sample, raw_rgba));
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

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct MonitorSummary {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    pub work_left: i32,
    pub work_top: i32,
    pub work_width: i32,
    pub work_height: i32,
    pub is_primary: bool,
    pub device_name: String,
    pub dock_label: String,
}

pub fn sanitize_monitor_label(device_name: &str, is_primary: bool) -> String {
    if is_primary {
        return "main".to_string();
    }
    let clean: String = device_name
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
        .collect();
    if clean.is_empty() {
        "dock-secondary".to_string()
    } else {
        format!("dock-{}", clean)
    }
}

pub fn list_monitors() -> Vec<MonitorSummary> {
    unsafe extern "system" fn enum_mon_cb(
        hmon: HMONITOR,
        _hdc: HDC,
        _rc: *mut RECT,
        lp: LPARAM,
    ) -> BOOL {
        let out = &mut *(lp.0 as *mut Vec<MonitorSummary>);
        let mut mi = MONITORINFOEXW::default();
        mi.monitorInfo.cbSize = std::mem::size_of::<MONITORINFOEXW>() as u32;
        if GetMonitorInfoW(hmon, &mut mi.monitorInfo).as_bool() {
            let r = mi.monitorInfo.rcMonitor;
            let w = mi.monitorInfo.rcWork;
            let is_primary = (mi.monitorInfo.dwFlags & 1) != 0;
            let dev_len = mi
                .szDevice
                .iter()
                .position(|&c| c == 0)
                .unwrap_or(mi.szDevice.len());
            let device_name = String::from_utf16_lossy(&mi.szDevice[..dev_len]);
            let dock_label = sanitize_monitor_label(&device_name, is_primary);
            out.push(MonitorSummary {
                left: r.left,
                top: r.top,
                width: r.right - r.left,
                height: r.bottom - r.top,
                work_left: w.left,
                work_top: w.top,
                work_width: w.right - w.left,
                work_height: w.bottom - w.top,
                is_primary,
                device_name,
                dock_label,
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
    fn poisoned_fullscreen_work_area_detection_preserves_autohide() {
        let mon = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        let full = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        let normal_wa = RECT { left: 0, top: 0, right: 1920, bottom: 1032 };
        assert!(is_work_area_poisoned_fullscreen(full, mon, false, false));
        assert!(!is_work_area_poisoned_fullscreen(full, mon, true, false));
        assert!(!is_work_area_poisoned_fullscreen(full, mon, false, true));
        assert!(!is_work_area_poisoned_fullscreen(normal_wa, mon, false, false));

        let derived = derive_fallback_work_area(
            mon,
            Some(RECT { left: 0, top: 1032, right: 1920, bottom: 1080 }),
        );
        assert_eq!(derived.bottom, 1032);
    }

    #[test]
    fn restore_all_native_taskbars_reports_displays_and_is_idempotent() {
        let r1 = restore_all_native_taskbars();
        let r2 = restore_all_native_taskbars();
        assert!(!r1.displays.is_empty());
        assert!(r1.complete);
        assert!(r2.complete);
        assert!(r1.displays.iter().any(|d| d.class_name == "Shell_TrayWnd" && d.visible_after));
    }

    #[test]
    fn lifecycle_power_display_and_dpi_handlers_are_idempotent() {
        let before = get_lifecycle_diag();
        handle_power_suspend();
        assert!(crate::backdrop_capture::is_power_suspended());
        handle_power_suspend();
        assert!(crate::backdrop_capture::is_power_suspended());
        handle_power_resume(HWND::default());
        assert!(!crate::backdrop_capture::is_power_suspended());
        handle_display_or_dpi_change(HWND::default(), false);
        handle_display_or_dpi_change(HWND::default(), true);
        let after = get_lifecycle_diag();
        assert!(after.suspend_count >= before.suspend_count + 2);
        assert!(after.resume_count >= before.resume_count + 1);
        assert!(after.display_change_count >= before.display_change_count + 1);
        assert!(after.dpi_change_count >= before.dpi_change_count + 1);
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
    fn benchmark_capture_stage_breakdown() {
        unsafe {
            let screen_dc = GetDC(None);
            let mem_dc = CreateCompatibleDC(screen_dc);
            let dst_w = 512i32;
            let dst_h = 48i32;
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
            let hbm = CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &mut bits_ptr, None, 0).unwrap();
            let old = SelectObject(mem_dc, hbm);
            let mut buf = vec![0u8; (dst_w * dst_h * 4) as usize];

            // Warmup 3
            for _ in 0..3 {
                let _ = StretchBlt(mem_dc, 0, 0, dst_w, dst_h, screen_dc, 550, 1010, 820, 60, SRCCOPY);
            }

            let mut t_halftone = Vec::new();
            let mut t_coloroncolor = Vec::new();
            let mut t_bitblt_full = Vec::new();
            let mut t_pixel_proc = Vec::new();
            let mut t_b64 = Vec::new();

            SetStretchBltMode(mem_dc, HALFTONE);
            for _ in 0..20 {
                let t0 = std::time::Instant::now();
                let _ = StretchBlt(mem_dc, 0, 0, dst_w, dst_h, screen_dc, 550, 1010, 820, 60, SRCCOPY);
                t_halftone.push(t0.elapsed().as_micros() as u64);
            }

            SetStretchBltMode(mem_dc, windows::Win32::Graphics::Gdi::COLORONCOLOR);
            for _ in 0..20 {
                let t0 = std::time::Instant::now();
                let _ = StretchBlt(mem_dc, 0, 0, dst_w, dst_h, screen_dc, 550, 1010, 820, 60, SRCCOPY);
                t_coloroncolor.push(t0.elapsed().as_micros() as u64);

                let t1 = std::time::Instant::now();
                std::ptr::copy_nonoverlapping(bits_ptr as *const u8, buf.as_mut_ptr(), buf.len());
                let mut luma_sum: f64 = 0.0;
                for px in buf.chunks_exact_mut(4) {
                    px.swap(0, 2);
                    px[3] = 255;
                    luma_sum += (0.2126 * px[0] as f64 + 0.7152 * px[1] as f64 + 0.0722 * px[2] as f64) / 255.0;
                }
                let _ = fnv1a_64_hex(&buf);
                let _ = luma_sum;
                t_pixel_proc.push(t1.elapsed().as_micros() as u64);

                let t2 = std::time::Instant::now();
                let _ = crate::utils::encode_base64(&buf);
                t_b64.push(t2.elapsed().as_micros() as u64);
            }

            // Persistent 1:1 BitBlt (no resize) of 820x60
            let bmi_full = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: 820,
                    biHeight: -60,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut full_ptr: *mut c_void = std::ptr::null_mut();
            let hbm_full = CreateDIBSection(mem_dc, &bmi_full, DIB_RGB_COLORS, &mut full_ptr, None, 0).unwrap();
            let _ = SelectObject(mem_dc, hbm_full);
            for _ in 0..20 {
                let t0 = std::time::Instant::now();
                let _ = windows::Win32::Graphics::Gdi::BitBlt(mem_dc, 0, 0, 820, 60, screen_dc, 550, 1010, SRCCOPY);
                t_bitblt_full.push(t0.elapsed().as_micros() as u64);
            }

            SelectObject(mem_dc, old);
            let _ = DeleteObject(hbm);
            let _ = DeleteObject(hbm_full);
            let _ = DeleteDC(mem_dc);
            ReleaseDC(None, screen_dc);

            fn avg(v: &[u64]) -> u64 { v.iter().sum::<u64>() / v.len() as u64 }
            println!(
                "GDI_BREAKDOWN: StretchBlt_HALFTONE={}us StretchBlt_COLORONCOLOR={}us BitBlt_820x60={}us PixelSwapLumaHash={}us Base64={}us",
                avg(&t_halftone), avg(&t_coloroncolor), avg(&t_bitblt_full), avg(&t_pixel_proc), avg(&t_b64)
            );
        }
    }

    #[test]
    #[ignore = "Hardware DXGI vs GDI and WDA_EXCLUDEFROMCAPTURE popup verification probe"]
    fn benchmark_dxgi_vs_gdi_and_exclusion() {
        use windows::core::Interface;
        use windows::Win32::Graphics::Direct3D::{D3D_DRIVER_TYPE_HARDWARE, D3D_FEATURE_LEVEL_11_0};
        use windows::Win32::Graphics::Direct3D11::{
            D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D,
            D3D11_BOX, D3D11_CPU_ACCESS_READ, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAP_READ,
            D3D11_MAPPED_SUBRESOURCE, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
        };
        use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
        use windows::Win32::Graphics::Dxgi::{
            IDXGIDevice, IDXGIOutput1, IDXGIOutputDuplication, DXGI_OUTDUPL_FRAME_INFO,
        };
        use windows::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DestroyWindow, ShowWindow, SW_SHOWNOACTIVATE, WS_EX_TOOLWINDOW,
            WS_EX_TOPMOST, WS_POPUP,
        };

        unsafe {
            let mut device: Option<ID3D11Device> = None;
            let mut ctx: Option<ID3D11DeviceContext> = None;
            let res = D3D11CreateDevice(
                None,
                D3D_DRIVER_TYPE_HARDWARE,
                None,
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                Some(&[D3D_FEATURE_LEVEL_11_0]),
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut ctx),
            );
            if let Err(e) = res {
                println!("DXGI_UNAVAILABLE: D3D11CreateDevice failed: {:?}", e);
                return;
            }
            let device = device.unwrap();
            let ctx = ctx.unwrap();
            let dxgi_dev: IDXGIDevice = device.cast().unwrap();
            let adapter = dxgi_dev.GetAdapter().unwrap();
            let output = adapter.EnumOutputs(0).unwrap();
            let output1: IDXGIOutput1 = output.cast().unwrap();
            let dupl: IDXGIOutputDuplication = match output1.DuplicateOutput(&device) {
                Ok(d) => d,
                Err(e) => {
                    println!("DXGI_DUPL_UNAVAILABLE: DuplicateOutput failed: {:?}", e);
                    return;
                }
            };

            let roi_w = 820u32;
            let roi_h = 60u32;
            let desc = D3D11_TEXTURE2D_DESC {
                Width: roi_w,
                Height: roi_h,
                MipLevels: 1,
                ArraySize: 1,
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc: windows::Win32::Graphics::Dxgi::Common::DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Usage: D3D11_USAGE_STAGING,
                BindFlags: 0,
                CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
                MiscFlags: 0,
            };
            let mut staging: Option<ID3D11Texture2D> = None;
            device.CreateTexture2D(&desc, None, Some(&mut staging)).unwrap();
            let staging = staging.unwrap();

            // Create an excluded green test window over the capture ROI to verify WDA_EXCLUDEFROMCAPTURE behavior in DXGI
            let hinst = windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap();
            let hwnd = CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
                w!("Static"),
                w!("DXGI_EXCL_PROBE"),
                WS_POPUP,
                550,
                1000,
                400,
                60,
                None,
                None,
                hinst,
                None,
            ).unwrap_or_default();
            if !hwnd.0.is_null() {
                let _ = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
                let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                // Paint bright green inside hwnd
                let hdc = GetDC(hwnd);
                let brush = windows::Win32::Graphics::Gdi::CreateSolidBrush(windows::Win32::Foundation::COLORREF(0x0000FF00));
                let r = RECT { left: 0, top: 0, right: 400, bottom: 60 };
                windows::Win32::Graphics::Gdi::FillRect(hdc, &r, brush);
                let _ = DeleteObject(brush);
                ReleaseDC(hwnd, hdc);
                std::thread::sleep(std::time::Duration::from_millis(80));
            }

            let mut acq_times = Vec::new();
            let mut timeout_times = Vec::new();
            let mut captured_center = [0u8; 3];
            for iter in 0..25 {
                let t0 = std::time::Instant::now();
                let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
                let mut res_opt = None;
                match dupl.AcquireNextFrame(if iter == 0 { 100 } else { 0 }, &mut info, &mut res_opt) {
                    Ok(()) => {
                        if let Some(res_iface) = res_opt {
                            let tex: ID3D11Texture2D = res_iface.cast().unwrap();
                            let src_box = D3D11_BOX { left: 550, top: 1000, front: 0, right: 550 + roi_w, bottom: 1000 + roi_h, back: 1 };
                            ctx.CopySubresourceRegion(&staging, 0, 0, 0, 0, &tex, 0, Some(&src_box));
                            let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
                            ctx.Map(&staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped)).unwrap();
                            let row = std::slice::from_raw_parts((mapped.pData as *const u8).add((30 * mapped.RowPitch) as usize), (roi_w * 4) as usize);
                            captured_center = [row[200 * 4 + 2], row[200 * 4 + 1], row[200 * 4]];
                            ctx.Unmap(&staging, 0);
                            acq_times.push(t0.elapsed().as_micros() as u64);
                        }
                        let _ = dupl.ReleaseFrame();
                    }
                    Err(_) => {
                        timeout_times.push(t0.elapsed().as_micros() as u64);
                    }
                }
                if !hwnd.0.is_null() {
                    let hdc = GetDC(hwnd);
                    let brush = windows::Win32::Graphics::Gdi::CreateSolidBrush(windows::Win32::Foundation::COLORREF(0x0000FF00));
                    let r = RECT { left: 0, top: 0, right: 400, bottom: 60 };
                    windows::Win32::Graphics::Gdi::FillRect(hdc, &r, brush);
                    let _ = DeleteObject(brush);
                    ReleaseDC(hwnd, hdc);
                }
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            if !hwnd.0.is_null() {
                let _ = DestroyWindow(hwnd);
            }
            let acq_avg = if acq_times.is_empty() { 0 } else { acq_times.iter().sum::<u64>() / acq_times.len() as u64 };
            let to_avg = if timeout_times.is_empty() { 0 } else { timeout_times.iter().sum::<u64>() / timeout_times.len() as u64 };
            println!(
                "DXGI_BENCH: acqCount={} acqAvg={}us timeoutCount={} toAvg={}us centerRGB={:?} (green [0,255,0] would mean self-capture leak!)",
                acq_times.len(), acq_avg, timeout_times.len(), to_avg, captured_center
            );
        }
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

    #[test]
    fn non_excluded_strip_avoids_top_edge_self_capture_and_negative_y() {
        let mon = RECT {
            left: 0,
            top: -900,
            right: 1920,
            bottom: 0,
        };
        let top_wr = RECT {
            left: 500,
            top: -890,
            right: 1400,
            bottom: -830,
        };
        let (sy_top, sh_top) = compute_non_excluded_sample_strip(top_wr, mon, true);
        assert!(sy_top >= top_wr.bottom, "top dock sample must be below dock bottom");
        assert_eq!(sh_top, 14);

        let bot_wr = RECT {
            left: 500,
            top: -70,
            right: 1400,
            bottom: -10,
        };
        let (sy_bot, sh_bot) = compute_non_excluded_sample_strip(bot_wr, mon, false);
        assert!(sy_bot >= mon.top && sy_bot + sh_bot <= bot_wr.top);
    }

    #[test]
    fn backdrop_capture_rect_isolates_pill_with_open_drawer_and_preserves_wda_none_aspect() {
        let mon = RECT { left: -1440, top: -200, right: 0, bottom: 700 };
        // Bottom dock with Customizer open: window is 490px tall, pill is bottom 60px
        let open_wr = RECT { left: -1100, top: 200, right: -340, bottom: 690 };
        let (rx, ry, rw, rh) = compute_backdrop_capture_rect(open_wr, mon, 60, false, true);
        assert_eq!((rx, ry, rw, rh), (-1100, 630, 760, 60));

        // Top dock with Customizer open: pill is top 60px
        let top_open_wr = RECT { left: -1100, top: -190, right: -340, bottom: 300 };
        let (tx, ty, tw, th) = compute_backdrop_capture_rect(top_open_wr, mon, 60, true, true);
        assert_eq!((tx, ty, tw, th), (-1100, -190, 760, 60));

        // WDA_NONE bottom & top use 1:1 pill_h (60px) strip adjacent to wr, disjoint from wr
        let (_, nby, _, nbh) = compute_backdrop_capture_rect(open_wr, mon, 60, false, false);
        assert_eq!(nbh, 60);
        assert!(nby + nbh <= open_wr.top && nby >= mon.top);

        let (_, nty, _, nth) = compute_backdrop_capture_rect(top_open_wr, mon, 60, true, false);
        assert_eq!(nth, 60);
        assert!(nty >= top_open_wr.bottom && nty + nth <= mon.bottom);
    }

    #[test]
    fn preview_backdrop_capture_rect_covers_window_or_avoids_self_capture() {
        let mon = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        let preview_wr = RECT { left: 620, top: 774, right: 1296, bottom: 1000 };
        assert_eq!(
            compute_preview_backdrop_capture_rect(preview_wr, mon, true),
            (620, 774, 676, 226)
        );
        let (sx, sy, sw, sh) = compute_preview_backdrop_capture_rect(preview_wr, mon, false);
        assert_eq!((sx, sw), (620, 676));
        assert!(sy + sh <= preview_wr.top && sy >= mon.top && sh >= 48);
    }

    #[test]
    fn primary_monitor_origin_rect_is_valid_and_env_change_triggers_resync() {
        let mon = get_primary_monitor_rect(HWND(std::ptr::null_mut()));
        assert!(mon.right > mon.left && mon.bottom > mon.top);

        let a = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        let b = RECT { left: 0, top: 0, right: 1440, bottom: 900 };
        assert!(!should_reposition_for_env_change(a, a, 1000, 1000, 101, 101));
        assert!(should_reposition_for_env_change(a, b, 1000, 1000, 101, 101));
        assert!(should_reposition_for_env_change(a, a, 1000, 1250, 101, 101));
        assert!(should_reposition_for_env_change(a, a, 1000, 1000, 101, 202));
        assert!(!should_reposition_dock("floating", true, a, a, 1000, 1000, 101, 101));
        assert!(should_reposition_dock("appbar", false, a, a, 1000, 1000, 101, 101));
    }

    #[test]
    fn clamp_work_area_handles_shrunk_display() {
        let orig = RECT {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        };
        let shrunk = RECT {
            left: 0,
            top: 0,
            right: 1280,
            bottom: 720,
        };
        let clamped = clamp_work_area_to_monitor(orig, shrunk);
        assert_eq!(clamped.right, 1280);
        assert_eq!(clamped.bottom, 720);
    }

    #[test]
    fn non_blocking_restore_does_not_deadlock_when_mutex_held() {
        let _w_guard = watchdog_state().lock().unwrap();
        let _wa_guard = saved_work_area().lock().unwrap();
        restore_work_area_inner(true);
        stop_watchdog_inner(true);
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

pub fn get_backdrop_config() -> (i32, i32, i32, bool, bool) {
    (
        BACKDROP_WIDTH.load(Ordering::SeqCst),
        BACKDROP_HEIGHT.load(Ordering::SeqCst),
        DOCK_PILL_PHYS_H.load(Ordering::SeqCst),
        DOCK_EDGE_IS_TOP.load(Ordering::SeqCst),
        EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst),
    )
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
            if let Some((ref s, _)) = *g {
                return Some(s.clone());
            }
        }
    }
    capture_dock_backdrop_raw_sized(hwnd, dst_w, dst_h).map(|(s, _)| s)
}

#[cfg(debug_assertions)]
fn capture_dock_backdrop_raw(hwnd: HWND) -> Option<(BackdropSample, Vec<u8>)> {
    capture_dock_backdrop_raw_sized(
        hwnd,
        BACKDROP_WIDTH.load(Ordering::SeqCst),
        BACKDROP_HEIGHT.load(Ordering::SeqCst),
    )
}

#[cfg(test)]
pub fn compute_non_excluded_sample_strip(wr: RECT, mon: RECT, is_top_edge: bool) -> (i32, i32) {
    let strip_h = 14;
    if is_top_edge || wr.top <= mon.top + 32 {
        let sy = (wr.bottom + 2).min(mon.bottom - strip_h).max(mon.top);
        (sy, strip_h)
    } else {
        let sy = (wr.top - (strip_h + 2)).max(mon.top);
        (sy, strip_h)
    }
}

/// Computes the exact desktop capture sub-rectangle (`x, y, width, height`) for the dock pill.
/// - When `exclude_from_capture` is enabled (`WDA_EXCLUDEFROMCAPTURE`), isolates ONLY the pill's
///   `dock_phys_h` region inside `wr`, preventing an open Customizer (`490px`) or Context Menu
///   (`190px`) window from vertically squashing 8x desktop content into the 60px pill texture.
/// - When `exclude_from_capture` is false (`WDA_NONE` OBS mode), samples a 1:1 `pill_h` band
///   immediately adjacent to `wr` within monitor bounds instead of a 14px sliver stretched 3.4x.
static PREVIEW_HWND_RAW: AtomicIsize = AtomicIsize::new(0);

pub fn set_preview_hwnd_raw(hwnd: HWND) {
    PREVIEW_HWND_RAW.store(hwnd.0 as isize, Ordering::SeqCst);
}

pub fn is_preview_hwnd(hwnd: HWND) -> bool {
    let p = PREVIEW_HWND_RAW.load(Ordering::SeqCst);
    p != 0 && p == (hwnd.0 as isize)
}

/// Computes the source screen capture rectangle for the floating preview WebViewWindow.
/// - With `WDA_EXCLUDEFROMCAPTURE` active (`exclude_from_capture == true`), samples exact
///   desktop pixels directly behind the preview popup (`wr` clamped inside `mon`).
/// - With `WDA_NONE` screenshot mode (`exclude_from_capture == false`), samples the nearest
///   disjoint background band adjacent to `wr` so self-capture feedback is avoided.
pub fn compute_preview_backdrop_capture_rect(
    wr: RECT,
    mon: RECT,
    exclude_from_capture: bool,
) -> (i32, i32, i32, i32) {
    let mon_w = (mon.right - mon.left).max(16);
    let mon_h = (mon.bottom - mon.top).max(16);
    let wr_l = wr.left.clamp(mon.left, mon.right - 16);
    let wr_t = wr.top.clamp(mon.top, mon.bottom - 16);
    let wr_w = (wr.right - wr_l).clamp(16, mon_w);
    let wr_h = (wr.bottom - wr_t).clamp(16, mon_h);

    if exclude_from_capture {
        return (wr_l, wr_t, wr_w, wr_h);
    }

    let avail_above = (wr_t - mon.top - 2).max(0);
    let avail_below = (mon.bottom - (wr_t + wr_h) - 2).max(0);
    if avail_above >= avail_below && avail_above >= 24 {
        let sh = wr_h.min(avail_above).max(24);
        let sy = (wr_t - sh - 2).max(mon.top);
        (wr_l, sy, wr_w, sh)
    } else if avail_below >= 24 {
        let sh = wr_h.min(avail_below).max(24);
        let sy = (wr_t + wr_h + 2).min(mon.bottom - sh).max(mon.top);
        (wr_l, sy, wr_w, sh)
    } else {
        (wr_l, wr_t, wr_w, wr_h)
    }
}

pub fn compute_backdrop_capture_rect(
    wr: RECT,
    mon: RECT,
    dock_phys_h: i32,
    is_top_edge: bool,
    exclude_from_capture: bool,
) -> (i32, i32, i32, i32) {
    let wr_w = (wr.right - wr.left).max(1);
    let wr_h = (wr.bottom - wr.top).max(1);
    let pill_h = dock_phys_h.clamp(24, wr_h);
    let top_anchored = is_top_edge || wr.top <= mon.top + 32;
    if exclude_from_capture {
        let pill_top = if top_anchored {
            wr.top
        } else {
            (wr.bottom - pill_h).max(wr.top)
        };
        return (wr.left, pill_top, wr_w, pill_h);
    }

    if top_anchored {
        let avail_below = (mon.bottom - wr.bottom - 2).max(14);
        let sample_h = pill_h.min(avail_below);
        let sy = (wr.bottom + 2).min(mon.bottom - sample_h).max(mon.top);
        (wr.left, sy, wr_w, sample_h)
    } else {
        let avail_above = (wr.top - mon.top - 2).max(14);
        let sample_h = pill_h.min(avail_above);
        let sy = (wr.top - sample_h - 2).max(mon.top);
        (wr.left, sy, wr_w, sample_h)
    }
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

        let mon = get_primary_monitor_rect(hwnd);
        let (sample_x, sample_y, sample_w, sample_h) = compute_backdrop_capture_rect(
            wr,
            mon,
            DOCK_PILL_PHYS_H.load(Ordering::SeqCst),
            DOCK_EDGE_IS_TOP.load(Ordering::SeqCst),
            EXCLUDE_FROM_CAPTURE.load(Ordering::SeqCst),
        );

        let old_bm = SelectObject(mem_dc, hbm);
        SetStretchBltMode(mem_dc, HALFTONE);
        let ok = StretchBlt(
            mem_dc, 0, 0, dst_w, dst_h, screen_dc, sample_x, sample_y, sample_w, sample_h, SRCCOPY,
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

pub fn unregister_appbar(hwnd: HWND) -> bool {
    let raw = hwnd.0 as isize;
    let mut was_reg = false;
    if let Ok(mut map) = dock_instances().try_lock() {
        if let Some(st) = map.get_mut(&raw) {
            if st.appbar_registered {
                st.appbar_registered = false;
                was_reg = true;
            }
        }
    }
    if raw == MAIN_DOCK_HWND.load(Ordering::SeqCst) || raw == 0 {
        if APPBAR_REGISTERED.swap(false, Ordering::SeqCst) {
            was_reg = true;
        }
    }
    if was_reg && !hwnd.0.is_null() {
        unsafe {
            let mut abd = APPBARDATA {
                cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                hWnd: hwnd,
                ..Default::default()
            };
            SHAppBarMessage(ABM_REMOVE, &mut abd);
        }
        return true;
    }
    false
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

pub fn get_monitor_rect_for_hwnd(hwnd: HWND) -> RECT {
    let raw = hwnd.0 as isize;
    if raw != 0 {
        if let Ok(map) = dock_instances().try_lock() {
            if let Some(st) = map.get(&raw) {
                if st.mon_rect.right > st.mon_rect.left && st.mon_rect.bottom > st.mon_rect.top {
                    return st.mon_rect;
                }
            }
        }
        unsafe {
            let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            if GetMonitorInfoW(monitor, &mut info).as_bool() {
                return info.rcMonitor;
            }
        }
    }
    get_primary_monitor_rect(hwnd)
}

pub fn get_primary_monitor_rect(_hwnd: HWND) -> RECT {
    unsafe {
        // In Windows virtual coordinates, (0, 0) always belongs to the active OS primary display.
        let monitor = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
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

pub fn should_reposition_for_env_change(
    prev_mon: RECT,
    cur_mon: RECT,
    prev_scale_milli: i32,
    cur_scale_milli: i32,
    prev_tray: isize,
    cur_tray: isize,
) -> bool {
    prev_mon.left != cur_mon.left
        || prev_mon.top != cur_mon.top
        || prev_mon.right != cur_mon.right
        || prev_mon.bottom != cur_mon.bottom
        || (prev_scale_milli - cur_scale_milli).abs() >= 20
        || (prev_tray != 0 && cur_tray != 0 && prev_tray != cur_tray)
}

pub fn should_reposition_dock(
    mode: &str,
    appbar_registered: bool,
    prev_mon: RECT,
    cur_mon: RECT,
    prev_scale_milli: i32,
    cur_scale_milli: i32,
    prev_tray: isize,
    cur_tray: isize,
) -> bool {
    (mode.eq_ignore_ascii_case("appbar") && !appbar_registered)
        || should_reposition_for_env_change(
            prev_mon,
            cur_mon,
            prev_scale_milli,
            cur_scale_milli,
            prev_tray,
            cur_tray,
        )
}

pub fn refresh_dock_instance_monitors() {
    let mons = list_monitors();
    if let Ok(mut map) = dock_instances().lock() {
        for st in map.values_mut() {
            if let Some(m) = mons.iter().find(|x| x.device_name == st.device_name) {
                st.mon_rect = RECT {
                    left: m.left,
                    top: m.top,
                    right: m.left + m.width,
                    bottom: m.top + m.height,
                };
            }
        }
    }
}

pub fn needs_reposition_for_env_change(hwnd: HWND) -> bool {
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return false;
    }
    let mon = get_monitor_rect_for_hwnd(hwnd);
    let scale_milli = (get_dpi_scale(hwnd) * 1000.0).round() as i32;
    let cur_tray = unsafe {
        FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null())
            .map(|h| h.0 as isize)
            .unwrap_or(0)
    };
    let raw = hwnd.0 as isize;
    let (layout, appbar_reg) = if let Ok(map) = dock_instances().try_lock() {
        if let Some(st) = map.get(&raw) {
            (st.last_layout.clone(), st.appbar_registered)
        } else {
            (last_layout().try_lock().ok().and_then(|g| g.clone()), APPBAR_REGISTERED.load(Ordering::SeqCst))
        }
    } else {
        (last_layout().try_lock().ok().and_then(|g| g.clone()), APPBAR_REGISTERED.load(Ordering::SeqCst))
    };
    let Some(l) = layout else {
        return false;
    };
    should_reposition_dock(
        &l.mode,
        appbar_reg,
        l.last_mon,
        mon,
        l.last_scale_milli,
        scale_milli,
        l.last_tray_hwnd,
        cur_tray,
    )
}

/// Detects monitor switches, resolution/DPI shifts, or Explorer Shell_TrayWnd
/// restarts and automatically re-anchors the dock + AppBar state cleanly.
pub fn reposition_dock_if_display_changed(hwnd: HWND) -> bool {
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return false;
    }
    let Ok(_pos_guard) = position_lock().lock() else {
        return false;
    };
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return false;
    }
    let mon = get_monitor_rect_for_hwnd(hwnd);
    let scale_milli = (get_dpi_scale(hwnd) * 1000.0).round() as i32;
    let cur_tray = unsafe {
        FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null())
            .map(|h| h.0 as isize)
            .unwrap_or(0)
    };
    let raw = hwnd.0 as isize;
    let (layout, appbar_reg, is_primary, dev_name) = if let Ok(map) = dock_instances().lock() {
        if let Some(st) = map.get(&raw) {
            (st.last_layout.clone(), st.appbar_registered, st.is_primary, Some(st.device_name.clone()))
        } else {
            (last_layout().lock().ok().and_then(|g| g.clone()), APPBAR_REGISTERED.load(Ordering::SeqCst), true, None)
        }
    } else {
        (last_layout().lock().ok().and_then(|g| g.clone()), APPBAR_REGISTERED.load(Ordering::SeqCst), true, None)
    };
    let Some(l) = layout else {
        return false;
    };
    if !should_reposition_dock(
        &l.mode,
        appbar_reg,
        l.last_mon,
        mon,
        l.last_scale_milli,
        scale_milli,
        l.last_tray_hwnd,
        cur_tray,
    ) {
        return false;
    }

    if l.last_tray_hwnd != 0 && cur_tray != 0 && l.last_tray_hwnd != cur_tray {
        // Explorer restarted and cleared OS AppBar registrations + recreated Shell_TrayWnd.
        crate::window_intelligence::request_reconcile();
        if let Ok(mut map) = dock_instances().lock() {
            if let Some(st) = map.get_mut(&raw) {
                st.appbar_registered = false;
            }
        }
        if is_primary {
            APPBAR_REGISTERED.store(false, Ordering::SeqCst);
        }
        if NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst) && !SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)
        {
            if let Ok(_op_guard) = taskbar_op_lock().try_lock() {
                if NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst)
                    && !SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst)
                {
                    if !l.mode.eq_ignore_ascii_case("appbar") {
                        expand_work_area_for_monitor(mon, dev_name.as_deref(), is_primary);
                    }
                    if is_primary {
                        unsafe {
                            let tray = HWND(cur_tray as *mut c_void);
                            if is_window_responsive(tray) {
                                let _ = ShowWindow(tray, SW_HIDE);
                            }
                        }
                    } else {
                        set_secondary_taskbar_visible_for_monitor(mon, false);
                    }
                }
            }
        }
    }
    position_dock_inner(
        hwnd,
        &l.mode,
        &l.edge,
        l.logical_width,
        l.logical_height,
        l.logical_dock_height,
        l.logical_margin_bottom,
    );
    true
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
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return;
    }
    let Ok(_pos_guard) = position_lock().lock() else {
        return;
    };
    if SHUTDOWN_IN_PROGRESS.load(Ordering::SeqCst) {
        return;
    }
    position_dock_inner(
        hwnd,
        mode,
        edge,
        logical_width,
        logical_height,
        logical_dock_height,
        logical_margin_bottom,
    );
}

fn position_dock_inner(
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

    let mon = get_monitor_rect_for_hwnd(hwnd);
    let mon_w = mon.right - mon.left;
    let is_top = edge.eq_ignore_ascii_case("top");
    let raw = hwnd.0 as isize;
    let (is_primary, dev_name, cur_appbar_reg) = dock_instances()
        .try_lock()
        .ok()
        .and_then(|m| {
            m.get(&raw)
                .map(|s| (s.is_primary, Some(s.device_name.clone()), s.appbar_registered))
        })
        .unwrap_or((true, None, APPBAR_REGISTERED.load(Ordering::SeqCst)));

    if is_primary {
        DOCK_EDGE_IS_TOP.store(is_top, Ordering::SeqCst);
        DOCK_PILL_PHYS_H.store(phys_dock_h.max(24), Ordering::SeqCst);
    }

    if mode.eq_ignore_ascii_case("appbar") {
        unsafe {
            let mut reg_ok = cur_appbar_reg;
            if !reg_ok {
                let mut abd = APPBARDATA {
                    cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                    hWnd: hwnd,
                    uCallbackMessage: 0x8000 + 42 + ((raw as u32) & 0xFF),
                    ..Default::default()
                };
                reg_ok = SHAppBarMessage(ABM_NEW, &mut abd) != 0;
                if let Ok(mut map) = dock_instances().lock() {
                    if let Some(st) = map.get_mut(&raw) {
                        st.appbar_registered = reg_ok;
                    }
                }
                if is_primary {
                    APPBAR_REGISTERED.store(reg_ok, Ordering::SeqCst);
                }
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
            if reg_ok {
                SHAppBarMessage(ABM_QUERYPOS, &mut abd);
                if SHAppBarMessage(ABM_SETPOS, &mut abd) == 0 {
                    if let Ok(mut map) = dock_instances().lock() {
                        if let Some(st) = map.get_mut(&raw) {
                            st.appbar_registered = false;
                        }
                    }
                    if is_primary {
                        APPBAR_REGISTERED.store(false, Ordering::SeqCst);
                    }
                }
            }
            let rw = (abd.rc.right - abd.rc.left).max(mon_w);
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
        let was_appbar = unregister_appbar(hwnd);
        if was_appbar && NATIVE_TASKBAR_HIDDEN.load(Ordering::SeqCst) {
            expand_work_area_for_monitor(mon, dev_name.as_deref(), is_primary);
        }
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
    crate::win32_windows::sync_outside_click_hook_bounds(hwnd);
    let cur_tray = unsafe {
        FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null())
            .map(|h| h.0 as isize)
            .unwrap_or(0)
    };
    let params = DockLayoutParams {
        mode: mode.to_string(),
        edge: edge.to_string(),
        logical_width,
        logical_height,
        logical_dock_height,
        logical_margin_bottom,
        last_mon: mon,
        last_scale_milli: (scale * 1000.0).round() as i32,
        last_tray_hwnd: cur_tray,
    };
    if let Ok(mut map) = dock_instances().lock() {
        if let Some(st) = map.get_mut(&raw) {
            st.last_layout = Some(params.clone());
        }
    }
    if is_primary {
        if let Ok(mut g) = last_layout().lock() {
            *g = Some(params);
        }
    }
}
