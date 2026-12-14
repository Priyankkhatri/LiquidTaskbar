use serde::Serialize;
use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::{Mutex, OnceLock};
use windows::core::PWSTR;
use windows::Win32::Foundation::{BOOL, HWND, LPARAM, MAX_PATH, WPARAM};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED};
use windows::Win32::Graphics::Gdi::{
    CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, GetMonitorInfoW,
    MonitorFromWindow, SelectObject, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS,
    MONITORINFO, MONITOR_DEFAULTTOPRIMARY,
};
use windows::Win32::System::Threading::{
    OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, VIRTUAL_KEY, VK_LWIN,
};
use windows::Win32::UI::Shell::{SHGetFileInfoW, SHFILEINFOW, SHGFI_ICON, SHGFI_LARGEICON};
use windows::Win32::UI::WindowsAndMessaging::{
    DestroyIcon, DrawIconEx, EnumChildWindows, EnumWindows, GetClassLongPtrW, GetClassNameW,
    GetForegroundWindow, GetWindow, GetWindowLongW, GetWindowRect, GetWindowTextLengthW,
    GetWindowTextW, GetWindowThreadProcessId, IsIconic, IsWindowVisible, PostMessageW,
    SendMessageTimeoutW, SetForegroundWindow, ShowWindow, DI_NORMAL, GCLP_HICON, GWL_EXSTYLE,
    GWL_STYLE, GW_OWNER, HICON, ICON_BIG, ICON_SMALL2, SMTO_ABORTIFHUNG, SW_MINIMIZE, SW_RESTORE,
    WM_CLOSE, WM_GETICON, WS_CAPTION, WS_EX_APPWINDOW, WS_EX_TOOLWINDOW,
};

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct OpenWindowInfo {
    pub id: String,
    pub hwnd: isize,
    pub title: String,
    pub process_name: String,
    pub exe_path: String,
    pub is_active: bool,
    pub icon_data_url: Option<String>,
}

static ICON_CACHE: OnceLock<Mutex<HashMap<String, Option<String>>>> = OnceLock::new();
static WINDOW_ORDER: OnceLock<Mutex<Vec<isize>>> = OnceLock::new();

fn icon_cache() -> &'static Mutex<HashMap<String, Option<String>>> {
    ICON_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn window_order() -> &'static Mutex<Vec<isize>> {
    WINDOW_ORDER.get_or_init(|| Mutex::new(Vec::new()))
}

fn adler32(data: &[u8]) -> u32 {
    let mut a: u32 = 1;
    let mut b: u32 = 0;
    for &byte in data {
        a = (a + byte as u32) % 65521;
        b = (b + a) % 65521;
    }
    (b << 16) | a
}

fn crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xEDB8_8320 & mask);
        }
    }
    !crc
}

fn png_chunk(tag: &[u8; 4], data: &[u8], out: &mut Vec<u8>) {
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(tag);
    out.extend_from_slice(data);
    let mut crc_input = Vec::with_capacity(4 + data.len());
    crc_input.extend_from_slice(tag);
    crc_input.extend_from_slice(data);
    out.extend_from_slice(&crc32(&crc_input).to_be_bytes());
}

fn encode_rgba_png_data_url(width: u32, height: u32, rgba: &[u8]) -> String {
    let mut raw = Vec::with_capacity((width as usize * 4 + 1) * height as usize);
    for y in 0..height as usize {
        raw.push(0); // filter type 0
        let row_start = y * width as usize * 4;
        raw.extend_from_slice(&rgba[row_start..row_start + width as usize * 4]);
    }

    // Uncompressed zlib stream (stored block)
    let mut zlib = Vec::with_capacity(raw.len() + 16);
    zlib.push(0x78);
    zlib.push(0x01);
    let len = raw.len() as u16;
    zlib.push(0x01); // BFINAL=1, BTYPE=00
    zlib.extend_from_slice(&len.to_le_bytes());
    zlib.extend_from_slice(&(!len).to_le_bytes());
    zlib.extend_from_slice(&raw);
    zlib.extend_from_slice(&adler32(&raw).to_be_bytes());

    let mut png = Vec::with_capacity(zlib.len() + 64);
    png.extend_from_slice(b"\x89PNG\r\n\x1a\n");

    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.push(8); // bit depth
    ihdr.push(6); // RGBA
    ihdr.push(0);
    ihdr.push(0);
    ihdr.push(0);
    png_chunk(b"IHDR", &ihdr, &mut png);
    png_chunk(b"IDAT", &zlib, &mut png);
    png_chunk(b"IEND", &[], &mut png);

    const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut b64 = String::with_capacity((png.len() + 2) / 3 * 4);
    for chunk in png.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        b64.push(B64[((n >> 18) & 63) as usize] as char);
        b64.push(B64[((n >> 12) & 63) as usize] as char);
        b64.push(if chunk.len() > 1 { B64[((n >> 6) & 63) as usize] as char } else { '=' });
        b64.push(if chunk.len() > 2 { B64[(n & 63) as usize] as char } else { '=' });
    }
    format!("data:image/png;base64,{}", b64)
}

unsafe fn hicon_to_data_url(hicon: HICON) -> Option<String> {
    if hicon.0.is_null() {
        return None;
    }

    let size: i32 = 32;
    let hdc = CreateCompatibleDC(None);
    if hdc.0.is_null() {
        return None;
    }

    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: size,
            biHeight: -size, // top-down
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };

    let mut bits_ptr: *mut c_void = std::ptr::null_mut();
    let hbm = match CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &mut bits_ptr, None, 0) {
        Ok(b) if !b.0.is_null() && !bits_ptr.is_null() => b,
        _ => {
            let _ = DeleteDC(hdc);
            return None;
        }
    };

    let old_bm = SelectObject(hdc, hbm);
    let byte_len = (size * size * 4) as usize;
    std::ptr::write_bytes(bits_ptr as *mut u8, 0, byte_len);

    let drawn = DrawIconEx(hdc, 0, 0, hicon, size, size, 0, None, DI_NORMAL).is_ok();
    let mut rgba = vec![0u8; byte_len];
    if drawn {
        std::ptr::copy_nonoverlapping(bits_ptr as *const u8, rgba.as_mut_ptr(), byte_len);
    }

    SelectObject(hdc, old_bm);
    let _ = DeleteObject(hbm);
    let _ = DeleteDC(hdc);

    if !drawn {
        return None;
    }

    // Convert BGRA -> RGBA and ensure alpha is present for legacy icons without alpha channel
    let has_alpha = rgba.chunks_exact(4).any(|px| px[3] != 0);
    for px in rgba.chunks_exact_mut(4) {
        px.swap(0, 2);
        if !has_alpha && (px[0] != 0 || px[1] != 0 || px[2] != 0) {
            px[3] = 255;
        }
    }
    Some(encode_rgba_png_data_url(size as u32, size as u32, &rgba))
}

unsafe fn get_process_path_and_name(hwnd: HWND) -> (String, String) {
    let mut pid: u32 = 0;
    GetWindowThreadProcessId(hwnd, Some(&mut pid));
    if pid == 0 {
        return (String::new(), "app.exe".to_string());
    }
    if let Ok(proc_handle) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) {
        let mut buf = [0u16; MAX_PATH as usize];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(
            proc_handle,
            PROCESS_NAME_WIN32,
            PWSTR(buf.as_mut_ptr()),
            &mut len,
        )
        .is_ok();
        let _ = windows::Win32::Foundation::CloseHandle(proc_handle);
        if ok && len > 0 {
            let full = String::from_utf16_lossy(&buf[..len as usize]);
            let name = full
                .rsplit('\\')
                .next()
                .unwrap_or("app.exe")
                .to_string();
            return (full, name);
        }
    }
    (String::new(), "app.exe".to_string())
}

unsafe fn extract_icon_for_window(hwnd: HWND, exe_path: &str, cache_key: &str) -> Option<String> {
    if let Ok(guard) = icon_cache().lock() {
        if let Some(cached) = guard.get(cache_key) {
            return cached.clone();
        }
    }

    let mut result_url: Option<String> = None;

    for icon_type in [ICON_BIG as usize, ICON_SMALL2 as usize] {
        let mut res: usize = 0;
        let sent = SendMessageTimeoutW(
            hwnd,
            WM_GETICON,
            WPARAM(icon_type),
            LPARAM(0),
            SMTO_ABORTIFHUNG,
            60,
            Some(&mut res),
        );
        if sent.0 != 0 && res != 0 {
            result_url = hicon_to_data_url(HICON(res as *mut c_void));
            if result_url.is_some() {
                break;
            }
        }
    }

    if result_url.is_none() {
        let class_icon = GetClassLongPtrW(hwnd, GCLP_HICON);
        if class_icon != 0 {
            result_url = hicon_to_data_url(HICON(class_icon as *mut c_void));
        }
    }

    if result_url.is_none() && !exe_path.is_empty() {
        let mut wide: Vec<u16> = exe_path.encode_utf16().chain(std::iter::once(0)).collect();
        let mut shfi = SHFILEINFOW::default();
        let ok = SHGetFileInfoW(
            windows::core::PCWSTR(wide.as_mut_ptr()),
            windows::Win32::Storage::FileSystem::FILE_ATTRIBUTE_NORMAL,
            Some(&mut shfi),
            std::mem::size_of::<SHFILEINFOW>() as u32,
            SHGFI_ICON | SHGFI_LARGEICON,
        );
        if ok != 0 && !shfi.hIcon.0.is_null() {
            result_url = hicon_to_data_url(shfi.hIcon);
            let _ = DestroyIcon(shfi.hIcon);
        }
    }

    if let Ok(mut guard) = icon_cache().lock() {
        guard.insert(cache_key.to_string(), result_url.clone());
    }
    result_url
}

struct EnumCtx {
    fg_hwnd: HWND,
    self_hwnd: HWND,
    items: Vec<OpenWindowInfo>,
}

unsafe extern "system" fn enum_windows_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let ctx = &mut *(lparam.0 as *mut EnumCtx);
    if hwnd == ctx.self_hwnd || !IsWindowVisible(hwnd).as_bool() {
        return BOOL(1);
    }

    let ex_style = GetWindowLongW(hwnd, GWL_EXSTYLE) as u32;
    if (ex_style & WS_EX_TOOLWINDOW.0) != 0 && (ex_style & WS_EX_APPWINDOW.0) == 0 {
        return BOOL(1);
    }

    if (ex_style & WS_EX_APPWINDOW.0) == 0 {
        if let Ok(owner) = GetWindow(hwnd, GW_OWNER) {
            if !owner.0.is_null() {
                return BOOL(1);
            }
        }
    }

    let mut cloaked: u32 = 0;
    if DwmGetWindowAttribute(
        hwnd,
        DWMWA_CLOAKED,
        &mut cloaked as *mut u32 as *mut c_void,
        std::mem::size_of::<u32>() as u32,
    )
    .is_ok()
        && cloaked != 0
    {
        return BOOL(1);
    }

    let title_len = GetWindowTextLengthW(hwnd);
    if title_len <= 0 {
        return BOOL(1);
    }
    let mut title_buf = vec![0u16; (title_len + 1) as usize];
    let copied = GetWindowTextW(hwnd, &mut title_buf);
    if copied <= 0 {
        return BOOL(1);
    }
    let title = String::from_utf16_lossy(&title_buf[..copied as usize]);

    let mut class_buf = [0u16; 128];
    let class_len = GetClassNameW(hwnd, &mut class_buf);
    let class_name = String::from_utf16_lossy(&class_buf[..class_len.max(0) as usize]);
    if matches!(
        class_name.as_str(),
        "Progman"
            | "WorkerW"
            | "Shell_TrayWnd"
            | "Shell_SecondaryTrayWnd"
            | "Windows.UI.Core.CoreWindow"
    ) {
        return BOOL(1);
    }

    // Skip suspended UWP ApplicationFrameWindow shells that have no visible CoreWindow child
    let mut effective_hwnd = hwnd;
    if class_name == "ApplicationFrameWindow" {
        unsafe extern "system" fn find_core_win(child: HWND, lp: LPARAM) -> BOOL {
            let out = &mut *(lp.0 as *mut HWND);
            let mut cbuf = [0u16; 64];
            let clen = GetClassNameW(child, &mut cbuf);
            if clen > 0 {
                let cname = String::from_utf16_lossy(&cbuf[..clen as usize]);
                if cname == "Windows.UI.Core.CoreWindow" && IsWindowVisible(child).as_bool() {
                    *out = child;
                    return BOOL(0);
                }
            }
            BOOL(1)
        }
        let mut core_hwnd = HWND(std::ptr::null_mut());
        let _ = EnumChildWindows(hwnd, Some(find_core_win), LPARAM(&mut core_hwnd as *mut HWND as isize));
        if core_hwnd.0.is_null() {
            return BOOL(1);
        }
        effective_hwnd = core_hwnd;
    }

    let (exe_path, process_name) = get_process_path_and_name(effective_hwnd);
    let cache_key = if !exe_path.is_empty() {
        exe_path.clone()
    } else {
        format!("hwnd:{}", hwnd.0 as isize)
    };
    let icon_data_url = extract_icon_for_window(hwnd, &exe_path, &cache_key);

    ctx.items.push(OpenWindowInfo {
        id: format!("{}", hwnd.0 as isize),
        hwnd: hwnd.0 as isize,
        title,
        process_name,
        exe_path,
        is_active: hwnd == ctx.fg_hwnd,
        icon_data_url,
    });

    BOOL(1)
}

pub fn list_open_windows(self_hwnd: HWND) -> Vec<OpenWindowInfo> {
    unsafe {
        let mut ctx = EnumCtx {
            fg_hwnd: GetForegroundWindow(),
            self_hwnd,
            items: Vec::new(),
        };
        let _ = EnumWindows(Some(enum_windows_cb), LPARAM(&mut ctx as *mut EnumCtx as isize));

        // Maintain stable taskbar order (prevent Z-order jumping when switching windows)
        if let Ok(mut order) = window_order().lock() {
            let current_hwnds: Vec<isize> = ctx.items.iter().map(|i| i.hwnd).collect();
            order.retain(|h| current_hwnds.contains(h));
            for &h in &current_hwnds {
                if !order.contains(&h) {
                    order.push(h);
                }
            }
            ctx.items.sort_by_key(|item| {
                order
                    .iter()
                    .position(|&h| h == item.hwnd)
                    .unwrap_or(usize::MAX)
            });
        }
        ctx.items
    }
}

pub fn activate_or_minimize_window(hwnd_val: isize) {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if hwnd.0.is_null() {
            return;
        }
        let fg = GetForegroundWindow();
        if fg == hwnd && !IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_MINIMIZE);
        } else {
            if IsIconic(hwnd).as_bool() {
                let _ = ShowWindow(hwnd, SW_RESTORE);
            }
            let _ = SetForegroundWindow(hwnd);
        }
    }
}

pub fn toggle_start_menu() {
    unsafe {
        let inputs = [
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: VIRTUAL_KEY(VK_LWIN.0),
                        ..Default::default()
                    },
                },
            },
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: VIRTUAL_KEY(VK_LWIN.0),
                        dwFlags: KEYEVENTF_KEYUP,
                        ..Default::default()
                    },
                },
            },
        ];
        SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
    }
}

pub fn close_window(hwnd_val: isize) {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if !hwnd.0.is_null() {
            let _ = PostMessageW(hwnd, WM_CLOSE, WPARAM(0), LPARAM(0));
        }
    }
}

pub fn minimize_window(hwnd_val: isize) {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if !hwnd.0.is_null() {
            let _ = ShowWindow(hwnd, SW_MINIMIZE);
        }
    }
}

pub fn is_foreground_fullscreen(self_hwnd: HWND) -> bool {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == self_hwnd || !IsWindowVisible(fg).as_bool() {
            return false;
        }
        let mut class_buf = [0u16; 128];
        let clen = GetClassNameW(fg, &mut class_buf);
        let cname = String::from_utf16_lossy(&class_buf[..clen.max(0) as usize]);
        if matches!(
            cname.as_str(),
            "Progman" | "WorkerW" | "Shell_TrayWnd" | "Shell_SecondaryTrayWnd"
        ) {
            return false;
        }

        let style = GetWindowLongW(fg, GWL_STYLE) as u32;
        if (style & WS_CAPTION.0) != 0 {
            return false;
        }

        let mut wr = windows::Win32::Foundation::RECT::default();
        if GetWindowRect(fg, &mut wr).is_err() {
            return false;
        }
        let mon = MonitorFromWindow(fg, MONITOR_DEFAULTTOPRIMARY);
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if !GetMonitorInfoW(mon, &mut mi).as_bool() {
            return false;
        }
        let m = mi.rcMonitor;
        wr.left <= m.left && wr.top <= m.top && wr.right >= m.right && wr.bottom >= m.bottom
    }
}

pub fn launch_executable(exe_path: &str) {
    if exe_path.is_empty() {
        return;
    }
    let _ = std::process::Command::new(exe_path).spawn();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adler32_matches_known_vector() {
        assert_eq!(adler32(b"Wikipedia"), 0x11E6_0398);
    }

    #[test]
    fn crc32_matches_known_vector() {
        assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
    }

    #[test]
    fn encodes_valid_png_data_url() {
        let rgba = [255u8, 0, 128, 255, 0, 255, 64, 255, 10, 20, 30, 255, 40, 50, 60, 255];
        let url = encode_rgba_png_data_url(2, 2, &rgba);
        assert!(url.starts_with("data:image/png;base64,iVBORw0KGgo"));
    }

    #[test]
    fn launch_empty_path_is_noop() {
        launch_executable("");
    }
}
