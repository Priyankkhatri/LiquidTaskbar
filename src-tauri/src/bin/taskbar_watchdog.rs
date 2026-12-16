#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::Foundation::{
    CloseHandle, GetHandleInformation, BOOL, HANDLE, HWND, LPARAM, POINT, RECT, WAIT_OBJECT_0,
};
use windows::Win32::Graphics::Gdi::{
    GetMonitorInfoW, MonitorFromPoint, MONITORINFO, MONITOR_DEFAULTTONEAREST, MONITOR_DEFAULTTOPRIMARY,
};
use windows::Win32::System::Console::{
    SetConsoleCtrlHandler, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT, CTRL_C_EVENT, CTRL_LOGOFF_EVENT,
    CTRL_SHUTDOWN_EVENT,
};
use windows::Win32::System::Threading::{
    GetProcessId, OpenEventW, OpenProcess, SetEvent, WaitForMultipleObjects, EVENT_MODIFY_STATE,
    INFINITE, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_SYNCHRONIZE, SYNCHRONIZATION_ACCESS_RIGHTS,
};
use windows::Win32::UI::Shell::{SHAppBarMessage, ABM_REMOVE, APPBARDATA};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, FindWindowW, GetClassNameW, IsWindow, IsWindowVisible, ShowWindow,
    ShowWindowAsync, SystemParametersInfoW, SPIF_SENDCHANGE, SPI_SETWORKAREA, SW_SHOWNOACTIVATE,
};

static RECOVERED: AtomicBool = AtomicBool::new(false);
static mut SAVED_WORK_AREA: Option<RECT> = None;
static mut DOCK_HWND_RAW: isize = 0;
static EXTRA_WORK_AREAS: OnceLock<Mutex<Vec<RECT>>> = OnceLock::new();

fn extra_work_areas() -> &'static Mutex<Vec<RECT>> {
    EXTRA_WORK_AREAS.get_or_init(|| Mutex::new(Vec::new()))
}

unsafe extern "system" fn collect_trays_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let mut class_buf = [0u16; 128];
    let len = GetClassNameW(hwnd, &mut class_buf);
    if len > 0 {
        let name = String::from_utf16_lossy(&class_buf[..len as usize]);
        if name == "Shell_TrayWnd" || name == "Shell_SecondaryTrayWnd" {
            let list = &mut *(lparam.0 as *mut Vec<isize>);
            list.push(hwnd.0 as isize);
        }
    }
    BOOL(1)
}

unsafe fn enumerate_trays() -> Vec<HWND> {
    let mut raws: Vec<isize> = Vec::new();
    let _ = EnumWindows(
        Some(collect_trays_cb),
        LPARAM(&mut raws as *mut Vec<isize> as isize),
    );
    if let Ok(primary) = FindWindowW(w!("Shell_TrayWnd"), PCWSTR::null()) {
        if !primary.0.is_null() {
            let raw = primary.0 as isize;
            if !raws.contains(&raw) {
                raws.push(raw);
            }
        }
    }
    raws.into_iter().map(|r| HWND(r as *mut c_void)).collect()
}

fn any_native_taskbar_hidden() -> bool {
    unsafe {
        for hwnd in enumerate_trays() {
            if IsWindow(hwnd).as_bool() && !IsWindowVisible(hwnd).as_bool() {
                return true;
            }
        }
    }
    false
}

fn recover_taskbar_and_workarea() {
    if RECOVERED.swap(true, Ordering::SeqCst) {
        return;
    }
    unsafe {
        if DOCK_HWND_RAW != 0 {
            let mut abd = APPBARDATA {
                cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                hWnd: HWND(DOCK_HWND_RAW as *mut c_void),
                ..Default::default()
            };
            SHAppBarMessage(ABM_REMOVE, &mut abd);
        }
        // Only touch window visibility; never call ABM_SETSTATE (preserves user auto-hide pref).
        for hwnd in enumerate_trays() {
            if !IsWindow(hwnd).as_bool() {
                continue;
            }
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
        }
        if let Some(saved) = SAVED_WORK_AREA {
            let mon = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
            let mut mi = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            let mut rect = if GetMonitorInfoW(mon, &mut mi).as_bool() {
                clamp_work_area_to_monitor(saved, mi.rcMonitor)
            } else {
                saved
            };
            let _ = SystemParametersInfoW(
                SPI_SETWORKAREA,
                0,
                Some(&mut rect as *mut RECT as *mut c_void),
                SPIF_SENDCHANGE,
            );
        }
        if let Ok(extras) = extra_work_areas().lock() {
            for &saved in extras.iter() {
                let cx = saved.left + (saved.right - saved.left) / 2;
                let cy = saved.top + (saved.bottom - saved.top) / 2;
                let mon = MonitorFromPoint(POINT { x: cx, y: cy }, MONITOR_DEFAULTTONEAREST);
                let mut mi = MONITORINFO {
                    cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                    ..Default::default()
                };
                let mut rect = if GetMonitorInfoW(mon, &mut mi).as_bool() {
                    clamp_work_area_to_monitor(saved, mi.rcMonitor)
                } else {
                    saved
                };
                let _ = SystemParametersInfoW(
                    SPI_SETWORKAREA,
                    0,
                    Some(&mut rect as *mut RECT as *mut c_void),
                    SPIF_SENDCHANGE,
                );
            }
        }
    }
}

fn clamp_work_area_to_monitor(orig: RECT, monitor: RECT) -> RECT {
    let left = orig.left.clamp(monitor.left, monitor.right);
    let top = orig.top.clamp(monitor.top, monitor.bottom);
    let right = orig.right.clamp(left + 320, monitor.right).min(monitor.right);
    let bottom = orig.bottom.clamp(top + 200, monitor.bottom).min(monitor.bottom);
    RECT {
        left,
        top,
        right: right.max(left + 1),
        bottom: bottom.max(top + 1),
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

fn write_telemetry(
    path: Option<&str>,
    mechanism: &str,
    rejected_reason: Option<&str>,
    expected_pid: Option<u32>,
    inherited_raw: Option<isize>,
    validated_pid: Option<u32>,
    stop_opened: bool,
    ready_signaled: bool,
    wait_result: &str,
) {
    let Some(p) = path else {
        return;
    };
    let rej_json = match rejected_reason {
        Some(r) => format!("\"{}\"", r),
        None => "null".to_string(),
    };
    let exp_json = expected_pid.map_or_else(|| "null".to_string(), |v| v.to_string());
    let inh_json = inherited_raw.map_or_else(|| "null".to_string(), |v| v.to_string());
    let val_json = validated_pid.map_or_else(|| "null".to_string(), |v| v.to_string());
    let payload = format!(
        "{{\"mechanism\":\"{}\",\"rejectedReason\":{},\"expectedPid\":{},\"inheritedHandleRaw\":{},\"validatedHandlePid\":{},\"stopEventOpened\":{},\"readyEventSignaled\":{},\"waitResult\":\"{}\"}}",
        mechanism, rej_json, exp_json, inh_json, val_json, stop_opened, ready_signaled, wait_result
    );
    let _ = std::fs::write(p, payload);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut parent_pid: Option<u32> = None;
    let mut parent_handle_raw: Option<isize> = None;
    let mut dock_hwnd_raw: isize = 0;
    let mut stop_event_name: Option<String> = None;
    let mut ready_event_name: Option<String> = None;
    let mut work_area: Option<RECT> = None;
    let mut telemetry_file: Option<String> = std::env::var("LIQUID_TASKBAR_WATCHDOG_TELEMETRY")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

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
            "--dock-hwnd" if i + 1 < args.len() => {
                dock_hwnd_raw = args[i + 1].parse::<isize>().unwrap_or(0);
                i += 2;
            }
            "--work-area" if i + 1 < args.len() => {
                work_area = parse_rect(&args[i + 1]);
                i += 2;
            }
            "--extra-work-area" if i + 1 < args.len() => {
                if let Some(r) = parse_rect(&args[i + 1]) {
                    if let Ok(mut extras) = extra_work_areas().lock() {
                        extras.push(r);
                    }
                }
                i += 2;
            }
            "--stop-event" if i + 1 < args.len() => {
                stop_event_name = Some(args[i + 1].clone());
                i += 2;
            }
            "--ready-event" if i + 1 < args.len() => {
                ready_event_name = Some(args[i + 1].clone());
                i += 2;
            }
            "--telemetry-file" if i + 1 < args.len() => {
                telemetry_file = Some(args[i + 1].clone());
                i += 2;
            }
            _ => i += 1,
        }
    }

    unsafe {
        SAVED_WORK_AREA = work_area;
        DOCK_HWND_RAW = dock_hwnd_raw;
        let _ = SetConsoleCtrlHandler(Some(ctrl_handler), true);
    }

    if parent_pid.is_none() && parent_handle_raw.is_none() {
        std::process::exit(1);
    }

    let tel_path = telemetry_file.as_deref();

    unsafe {
        let mut proc_handle: Option<HANDLE> = None;
        let mut mechanism = "uninitialized";
        let mut rejected_reason: Option<&str> = None;
        let mut validated_pid: Option<u32> = None;

        if let Some(raw) = parent_handle_raw {
            if raw != 0 {
                let candidate = HANDLE(raw as *mut c_void);
                let mut flags = 0u32;
                if GetHandleInformation(candidate, &mut flags).is_ok() {
                    let handle_pid = GetProcessId(candidate);
                    match parent_pid {
                        Some(expected) if handle_pid != 0 && handle_pid == expected => {
                            proc_handle = Some(candidate);
                            mechanism = "inherited_handle_validated";
                            validated_pid = Some(handle_pid);
                        }
                        Some(_) => {
                            rejected_reason = Some(if handle_pid == 0 {
                                "inherited_handle_not_process"
                            } else {
                                "inherited_handle_pid_mismatch"
                            });
                            let _ = CloseHandle(candidate);
                        }
                        None if handle_pid != 0 => {
                            proc_handle = Some(candidate);
                            mechanism = "inherited_handle_validated";
                            validated_pid = Some(handle_pid);
                        }
                        None => {
                            rejected_reason = Some("inherited_handle_not_process");
                            let _ = CloseHandle(candidate);
                        }
                    }
                } else {
                    rejected_reason = Some("inherited_handle_invalid");
                }
            } else {
                rejected_reason = Some("inherited_handle_null");
            }
        }

        let proc_handle = match proc_handle {
            Some(h) => h,
            None => match parent_pid.and_then(|pid| {
                OpenProcess(
                    PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION,
                    false,
                    pid,
                )
                .ok()
            }) {
                Some(h) => {
                    mechanism = "open_process_fallback";
                    let opened_pid = GetProcessId(h);
                    validated_pid = if opened_pid != 0 {
                        Some(opened_pid)
                    } else {
                        parent_pid
                    };
                    h
                }
                None => {
                    write_telemetry(
                        tel_path,
                        "open_process_failed",
                        rejected_reason,
                        parent_pid,
                        parent_handle_raw,
                        None,
                        false,
                        false,
                        "parent_missing_or_inaccessible",
                    );
                    if ready_event_name.is_none() {
                        // Standalone dead-PID recovery invocation
                        recover_taskbar_and_workarea();
                        return;
                    }
                    // Fail-closed: exit without signaling ready event so parent does not hide taskbar
                    std::process::exit(2);
                }
            },
        };

        let stop_handle: Option<HANDLE> = if let Some(ref name) = stop_event_name {
            let wide = HSTRING::from(name.as_str());
            match OpenEventW(
                SYNCHRONIZATION_ACCESS_RIGHTS(0x0010_0000) | EVENT_MODIFY_STATE,
                false,
                &wide,
            ) {
                Ok(h) => Some(h),
                Err(_) => {
                    let _ = CloseHandle(proc_handle);
                    write_telemetry(
                        tel_path,
                        mechanism,
                        rejected_reason,
                        parent_pid,
                        parent_handle_raw,
                        validated_pid,
                        false,
                        false,
                        "stop_event_open_failed",
                    );
                    std::process::exit(3);
                }
            }
        } else {
            None
        };

        let ready_signaled = if let Some(ref rname) = ready_event_name {
            let rwide = HSTRING::from(rname.as_str());
            match OpenEventW(EVENT_MODIFY_STATE, false, &rwide) {
                Ok(rh) => {
                    write_telemetry(
                        tel_path,
                        mechanism,
                        rejected_reason,
                        parent_pid,
                        parent_handle_raw,
                        validated_pid,
                        stop_handle.is_some(),
                        true,
                        "entering_wait",
                    );
                    let _ = SetEvent(rh);
                    let _ = CloseHandle(rh);
                    true
                }
                Err(_) => {
                    if let Some(sh) = stop_handle {
                        let _ = CloseHandle(sh);
                    }
                    let _ = CloseHandle(proc_handle);
                    write_telemetry(
                        tel_path,
                        mechanism,
                        rejected_reason,
                        parent_pid,
                        parent_handle_raw,
                        validated_pid,
                        stop_handle.is_some(),
                        false,
                        "ready_event_open_failed",
                    );
                    std::process::exit(4);
                }
            }
        } else {
            write_telemetry(
                tel_path,
                mechanism,
                rejected_reason,
                parent_pid,
                parent_handle_raw,
                validated_pid,
                stop_handle.is_some(),
                false,
                "entering_wait",
            );
            false
        };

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

        // If index 0 (stop_event) fired -> clean shutdown acknowledged by main, BUT verify no
        // native taskbar was left hidden due to a race or Explorer delay; recover if still hidden.
        // If proc_handle fired (or no stop_event existed) -> recover immediately.
        let stop_signaled = stop_handle.is_some() && wait_res == WAIT_OBJECT_0;
        let final_status = if stop_signaled {
            if any_native_taskbar_hidden() {
                recover_taskbar_and_workarea();
                "stop_event_signaled_recovered_hidden"
            } else {
                "stop_event_signaled"
            }
        } else {
            recover_taskbar_and_workarea();
            "parent_terminated_recovered"
        };
        write_telemetry(
            tel_path,
            mechanism,
            rejected_reason,
            parent_pid,
            parent_handle_raw,
            validated_pid,
            stop_handle.is_some(),
            ready_signaled,
            final_status,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn watchdog_clamps_shrunk_work_area() {
        let saved = RECT { left: 0, top: 0, right: 1920, bottom: 1040 };
        let shrunk = RECT { left: 0, top: 0, right: 1280, bottom: 720 };
        let clamped = clamp_work_area_to_monitor(saved, shrunk);
        assert_eq!(clamped.right, 1280);
        assert_eq!(clamped.bottom, 720);
    }
}
