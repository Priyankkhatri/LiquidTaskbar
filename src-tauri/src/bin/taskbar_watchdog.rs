#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, Ordering};
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::Foundation::{
    CloseHandle, GetHandleInformation, BOOL, HANDLE, HWND, LPARAM, RECT, WAIT_OBJECT_0,
};
use windows::Win32::System::Console::{
    SetConsoleCtrlHandler, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT, CTRL_C_EVENT, CTRL_LOGOFF_EVENT,
    CTRL_SHUTDOWN_EVENT,
};
use windows::Win32::System::Threading::{
    OpenEventW, OpenProcess, WaitForMultipleObjects, EVENT_MODIFY_STATE, INFINITE,
    PROCESS_SYNCHRONIZE, SYNCHRONIZATION_ACCESS_RIGHTS,
};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, FindWindowW, GetClassNameW, ShowWindow, SystemParametersInfoW, SPIF_SENDCHANGE,
    SPI_SETWORKAREA, SW_SHOWNOACTIVATE,
};

static RECOVERED: AtomicBool = AtomicBool::new(false);
static mut SAVED_WORK_AREA: Option<RECT> = None;

unsafe extern "system" fn show_trays_cb(hwnd: HWND, _lparam: LPARAM) -> BOOL {
    let mut class_buf = [0u16; 128];
    let len = GetClassNameW(hwnd, &mut class_buf);
    if len > 0 {
        let name = String::from_utf16_lossy(&class_buf[..len as usize]);
        // Only touch window visibility; never call ABM_SETSTATE (preserves user auto-hide pref).
        if name == "Shell_TrayWnd" || name == "Shell_SecondaryTrayWnd" {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
    }
    BOOL(1)
}

fn recover_taskbar_and_workarea() {
    if RECOVERED.swap(true, Ordering::SeqCst) {
        return;
    }
    unsafe {
        let _ = EnumWindows(Some(show_trays_cb), LPARAM(0));
        if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
            if !primary.0.is_null() {
                let _ = ShowWindow(primary, SW_SHOWNOACTIVATE);
            }
        }
        if let Some(mut rect) = SAVED_WORK_AREA {
            let _ = SystemParametersInfoW(
                SPI_SETWORKAREA,
                0,
                Some(&mut rect as *mut RECT as *mut c_void),
                SPIF_SENDCHANGE,
            );
        }
    }
}

unsafe extern "system" fn ctrl_handler(ctrl_type: u32) -> BOOL {
    if matches!(
        ctrl_type,
        CTRL_C_EVENT | CTRL_BREAK_EVENT | CTRL_CLOSE_EVENT | CTRL_LOGOFF_EVENT | CTRL_SHUTDOWN_EVENT
    ) {
        recover_taskbar_and_workarea();
    }
    BOOL(0)
}

fn parse_rect(s: &str) -> Option<RECT> {
    let parts: Vec<i32> = s.split(',').filter_map(|p| p.trim().parse::<i32>().ok()).collect();
    if parts.len() == 4 {
        Some(RECT {
            left: parts[0],
            top: parts[1],
            right: parts[2],
            bottom: parts[3],
        })
    } else {
        None
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut parent_pid: Option<u32> = None;
    let mut parent_handle_raw: Option<isize> = None;
    let mut stop_event_name: Option<String> = None;
    let mut work_area: Option<RECT> = None;

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--pid" if i + 1 < args.len() => {
                parent_pid = args[i + 1].parse::<u32>().ok();
                i += 2;
            }
            "--parent-handle" if i + 1 < args.len() => {
                parent_handle_raw = args[i + 1].parse::<isize>().ok();
                i += 2;
            }
            "--work-area" if i + 1 < args.len() => {
                work_area = parse_rect(&args[i + 1]);
                i += 2;
            }
            "--stop-event" if i + 1 < args.len() => {
                stop_event_name = Some(args[i + 1].clone());
                i += 2;
            }
            _ => i += 1,
        }
    }

    unsafe {
        SAVED_WORK_AREA = work_area;
        let _ = SetConsoleCtrlHandler(Some(ctrl_handler), true);
    }

    if parent_pid.is_none() && parent_handle_raw.is_none() {
        return;
    }

    unsafe {
        let mut proc_handle: Option<HANDLE> = None;
        if let Some(raw) = parent_handle_raw {
            if raw != 0 {
                let candidate = HANDLE(raw as *mut c_void);
                let mut flags = 0u32;
                if GetHandleInformation(candidate, &mut flags).is_ok() {
                    proc_handle = Some(candidate);
                }
            }
        }
        let proc_handle = match proc_handle {
            Some(h) => h,
            None => match parent_pid.and_then(|pid| OpenProcess(PROCESS_SYNCHRONIZE, false, pid).ok())
            {
                Some(h) => h,
                None => {
                    // Main process is already gone before watchdog opened its handle -> recover immediately
                    recover_taskbar_and_workarea();
                    return;
                }
            },
        };

        let stop_handle: Option<HANDLE> = stop_event_name.and_then(|name| {
            let wide = HSTRING::from(name);
            OpenEventW(
                SYNCHRONIZATION_ACCESS_RIGHTS(0x0010_0000) | EVENT_MODIFY_STATE,
                false,
                &wide,
            )
            .ok()
        });

        let wait_res = if let Some(sh) = stop_handle {
            let handles = [sh, proc_handle];
            WaitForMultipleObjects(&handles, false, INFINITE)
        } else {
            WaitForMultipleObjects(&[proc_handle], false, INFINITE)
        };

        if let Some(sh) = stop_handle {
            let _ = CloseHandle(sh);
        }
        let _ = CloseHandle(proc_handle);

        // If index 0 (stop_event) fired -> clean shutdown already handled/acknowledged by main.
        // If proc_handle fired (or no stop_event existed) -> recover immediately.
        let stop_signaled = stop_handle.is_some() && wait_res == WAIT_OBJECT_0;
        if !stop_signaled {
            recover_taskbar_and_workarea();
        }
    }
}
