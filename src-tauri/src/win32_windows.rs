use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicIsize, AtomicU32, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use windows::core::{w, PWSTR};
use windows::Win32::Foundation::{BOOL, COLORREF, HWND, LPARAM, LRESULT, MAX_PATH, POINT, RECT, WPARAM};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DwmSetWindowAttribute, DWMWA_CLOAKED};
use windows::Win32::Graphics::Gdi::{
    BeginPaint, CreateCompatibleDC, CreateDIBSection, CreateFontW, CreatePen, CreateSolidBrush,
    DeleteDC, DeleteObject, DrawTextW, EndPaint, FillRect, GetDC, GetMonitorInfoW,
    InvalidateRect, MonitorFromPoint, MonitorFromWindow, ReleaseDC, RoundRect, SelectObject,
    SetBkMode, SetTextColor, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS, DT_CALCRECT,
    DT_CENTER, DT_SINGLELINE, DT_VCENTER, MONITORINFO, MONITOR_DEFAULTTONEAREST,
    MONITOR_DEFAULTTOPRIMARY, PAINTSTRUCT, PS_SOLID, TRANSPARENT,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::{
    AttachThreadInput, GetCurrentProcessId, GetCurrentThreadId, OpenProcess,
    QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, VIRTUAL_KEY, VK_LWIN,
};
use windows::Win32::UI::Shell::{SHGetFileInfoW, SHFILEINFOW, SHGFI_ICON, SHGFI_LARGEICON};
use windows::Win32::UI::WindowsAndMessaging::{
    CallNextHookEx, CreateWindowExW, DefWindowProcW, DestroyIcon, DispatchMessageW, DrawIconEx,
    EnumChildWindows, EnumWindows, GetClassLongPtrW, GetClassNameW, GetForegroundWindow,
    GetMessageW, GetWindow, GetWindowLongW, GetWindowRect, GetWindowTextLengthW, GetWindowTextW,
    GetWindowThreadProcessId, IsIconic, IsWindow, IsWindowVisible, PostMessageW,
    PostThreadMessageW, PostQuitMessage, RegisterClassW, SendMessageTimeoutW, SetForegroundWindow,
    SetWindowDisplayAffinity, SetWindowPos, SetWindowsHookExW, ShowWindow, SystemParametersInfoW,
    TranslateMessage, UnhookWindowsHookEx, CS_HREDRAW, CS_VREDRAW, DI_NORMAL, GCLP_HICON,
    GWL_EXSTYLE, GWL_STYLE, GW_OWNER, HICON, HWND_TOPMOST, ICON_BIG, ICON_SMALL2, MSG,
    MSLLHOOKSTRUCT, SMTO_ABORTIFHUNG, SPI_GETCLIENTAREAANIMATION, SWP_NOACTIVATE, SWP_SHOWWINDOW,
    SW_HIDE, SW_MINIMIZE, SW_RESTORE, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS, WDA_EXCLUDEFROMCAPTURE,
    WDA_NONE, WH_MOUSE_LL, WM_APP, WM_CLOSE, WM_DESTROY, WM_GETICON, WM_LBUTTONDOWN, WM_MBUTTONDOWN,
    WM_MOUSEMOVE, WM_PAINT, WM_QUIT, WM_RBUTTONDOWN, WM_USER, WNDCLASSW, WS_CAPTION,
    WS_EX_APPWINDOW, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_EX_TRANSPARENT,
    WS_POPUP,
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

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PreviewWindowInfo {
    pub id: String,
    pub hwnd: isize,
    pub effective_hwnd: isize,
    pub title: String,
    pub process_name: String,
    pub exe_path: String,
    pub is_active: bool,
    pub is_minimized: bool,
    pub monitor_left: i32,
    pub monitor_top: i32,
    pub monitor_right: i32,
    pub monitor_bottom: i32,
    pub source_width: i32,
    pub source_height: i32,
    pub icon_data_url: Option<String>,
}

const MAX_ICON_CACHE_ENTRIES: usize = 256;

static ICON_CACHE: OnceLock<Mutex<HashMap<String, String>>> = OnceLock::new();
static WINDOW_ORDER: OnceLock<Mutex<Vec<isize>>> = OnceLock::new();
static OUTSIDE_CLICK_SEQ: AtomicU64 = AtomicU64::new(0);
static PREV_FG_HWND: AtomicIsize = AtomicIsize::new(0);
static DOCK_HWND_FOR_HOOK: AtomicIsize = AtomicIsize::new(0);
static HOOK_THREAD_ID: AtomicU32 = AtomicU32::new(0);
static HOOK_STARTED: AtomicBool = AtomicBool::new(false);
static HOOK_STOP_REQUESTED: AtomicBool = AtomicBool::new(false);
pub const WM_APP_TRIAD_HITTEST: u32 = WM_APP + 77;
const MAX_TRIAD_HIT_RECTS: usize = 4;

struct AtomicRelRect {
    left: AtomicI32,
    top: AtomicI32,
    right: AtomicI32,
    bottom: AtomicI32,
}

impl AtomicRelRect {
    const fn new() -> Self {
        Self {
            left: AtomicI32::new(0),
            top: AtomicI32::new(0),
            right: AtomicI32::new(0),
            bottom: AtomicI32::new(0),
        }
    }
}

struct DockHookSlot {
    hwnd: AtomicIsize,
    visible: AtomicBool,
    left: AtomicI32,
    top: AtomicI32,
    right: AtomicI32,
    bottom: AtomicI32,
    hit_rect_count: AtomicU32,
    hit_rects: [AtomicRelRect; MAX_TRIAD_HIT_RECTS],
    hit_transparent: AtomicBool,
}

impl DockHookSlot {
    const fn new() -> Self {
        Self {
            hwnd: AtomicIsize::new(0),
            visible: AtomicBool::new(false),
            left: AtomicI32::new(0),
            top: AtomicI32::new(0),
            right: AtomicI32::new(0),
            bottom: AtomicI32::new(0),
            hit_rect_count: AtomicU32::new(0),
            hit_rects: [
                AtomicRelRect::new(),
                AtomicRelRect::new(),
                AtomicRelRect::new(),
                AtomicRelRect::new(),
            ],
            hit_transparent: AtomicBool::new(false),
        }
    }
}

const MAX_DOCK_HOOK_SLOTS: usize = 4;
static DOCK_HOOK_SLOTS: [DockHookSlot; MAX_DOCK_HOOK_SLOTS] = [
    DockHookSlot::new(),
    DockHookSlot::new(),
    DockHookSlot::new(),
    DockHookSlot::new(),
];
static DOCK_HOOK_VISIBLE: AtomicBool = AtomicBool::new(false);
static DOCK_HOOK_LEFT: AtomicI32 = AtomicI32::new(0);
static DOCK_HOOK_TOP: AtomicI32 = AtomicI32::new(0);
static DOCK_HOOK_RIGHT: AtomicI32 = AtomicI32::new(0);
static DOCK_HOOK_BOTTOM: AtomicI32 = AtomicI32::new(0);
static PREVIEW_HWND_FOR_HOOK: AtomicIsize = AtomicIsize::new(0);
static PREVIEW_HOOK_VISIBLE: AtomicBool = AtomicBool::new(false);
static PREVIEW_HOOK_LEFT: AtomicI32 = AtomicI32::new(0);
static PREVIEW_HOOK_TOP: AtomicI32 = AtomicI32::new(0);
static PREVIEW_HOOK_RIGHT: AtomicI32 = AtomicI32::new(0);
static PREVIEW_HOOK_BOTTOM: AtomicI32 = AtomicI32::new(0);

#[derive(Clone, Default)]
struct TooltipPayload {
    text: String,
    anchor_x: i32,
    dock_top: i32,
    dock_bottom: i32,
    is_light: bool,
}

static TOOLTIP_HWND: AtomicIsize = AtomicIsize::new(0);
static TOOLTIP_STARTED: AtomicBool = AtomicBool::new(false);
static TOOLTIP_THREAD_ID: AtomicU32 = AtomicU32::new(0);
static TOOLTIP_DATA: OnceLock<Mutex<TooltipPayload>> = OnceLock::new();

const WM_APP_SHOW_TOOLTIP: u32 = WM_USER + 41;
const WM_APP_HIDE_TOOLTIP: u32 = WM_USER + 42;
const WM_APP_SYNC_TOOLTIP_AFFINITY: u32 = WM_USER + 43;

fn tooltip_data() -> &'static Mutex<TooltipPayload> {
    TOOLTIP_DATA.get_or_init(|| Mutex::new(TooltipPayload::default()))
}

fn icon_cache() -> &'static Mutex<HashMap<String, String>> {
    ICON_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn cache_icon_url(cache_key: &str, url: Option<&str>) {
    let Some(val) = url else {
        // Never cache transient None failures; next poll retries cleanly.
        return;
    };
    if let Ok(mut guard) = icon_cache().lock() {
        if guard.len() >= MAX_ICON_CACHE_ENTRIES && !guard.contains_key(cache_key) {
            if let Some(old_key) = guard.keys().next().cloned() {
                guard.remove(&old_key);
            }
        }
        guard.insert(cache_key.to_string(), val.to_string());
    }
}

pub(crate) fn prune_closed_hwnd_icons(active_hwnds: &[isize]) {
    if let Ok(mut guard) = icon_cache().lock() {
        guard.retain(|k, _| {
            if let Some(raw) = k.strip_prefix("hwnd:") {
                if let Ok(h) = raw.parse::<isize>() {
                    return active_hwnds.contains(&h);
                }
            }
            true
        });
    }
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

fn encode_rgba_png_bytes(width: u32, height: u32, rgba: &[u8]) -> Vec<u8> {
    let mut raw = Vec::with_capacity((width as usize * 4 + 1) * height as usize);
    for y in 0..height as usize {
        raw.push(0); // filter type 0
        let row_start = y * width as usize * 4;
        raw.extend_from_slice(&rgba[row_start..row_start + width as usize * 4]);
    }

    let mut zlib = Vec::with_capacity(raw.len() + 32);
    zlib.push(0x78);
    zlib.push(0x01);
    if raw.is_empty() {
        zlib.push(0x01);
        zlib.extend_from_slice(&0u16.to_le_bytes());
        zlib.extend_from_slice(&(!0u16).to_le_bytes());
    } else {
        let chunks: Vec<&[u8]> = raw.chunks(65535).collect();
        for (idx, chunk) in chunks.iter().enumerate() {
            let is_final = idx + 1 == chunks.len();
            let clen = chunk.len() as u16;
            zlib.push(if is_final { 0x01 } else { 0x00 });
            zlib.extend_from_slice(&clen.to_le_bytes());
            zlib.extend_from_slice(&(!clen).to_le_bytes());
            zlib.extend_from_slice(chunk);
        }
    }
    zlib.extend_from_slice(&adler32(&raw).to_be_bytes());

    let mut png = Vec::with_capacity(zlib.len() + 64);
    png.extend_from_slice(b"\x89PNG\r\n\x1a\n");

    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.push(8);
    ihdr.push(6);
    ihdr.push(0);
    ihdr.push(0);
    ihdr.push(0);
    png_chunk(b"IHDR", &ihdr, &mut png);
    png_chunk(b"IDAT", &zlib, &mut png);
    png_chunk(b"IEND", &[], &mut png);
    png
}

fn encode_rgba_png_data_url(width: u32, height: u32, rgba: &[u8]) -> String {
    let png = encode_rgba_png_bytes(width, height, rgba);
    format!("data:image/png;base64,{}", crate::utils::encode_base64(&png))
}

#[cfg(debug_assertions)]
pub fn save_rgba_png(path: &str, width: u32, height: u32, rgba: &[u8]) -> std::io::Result<()> {
    let png = encode_rgba_png_bytes(width, height, rgba);
    std::fs::write(path, png)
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
            return Some(cached.clone());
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

    cache_icon_url(cache_key, result_url.as_deref());
    result_url
}

pub(crate) struct CollectedWindow {
    pub(crate) info: OpenWindowInfo,
    pub(crate) effective_hwnd: isize,
    pub(crate) is_minimized: bool,
    pub(crate) monitor_rect: RECT,
    pub(crate) source_width: i32,
    pub(crate) source_height: i32,
}

struct EnumCtx {
    fg_hwnd: HWND,
    self_hwnd: HWND,
    self_pid: u32,
    seen: HashSet<isize>,
    items: Vec<CollectedWindow>,
}

pub fn window_belongs_to_app(
    item_exe: &str,
    item_proc: &str,
    item_hwnd: isize,
    win_exe: &str,
    win_proc: &str,
    win_hwnd: isize,
) -> bool {
    if item_hwnd != 0 && item_hwnd == win_hwnd {
        return true;
    }
    let ie = item_exe.trim();
    let we = win_exe.trim();
    if !ie.is_empty() && !we.is_empty() {
        return ie.eq_ignore_ascii_case(we);
    }
    let ip = item_proc.trim();
    let wp = win_proc.trim();
    if !ip.is_empty() && !wp.is_empty() && !ip.eq_ignore_ascii_case("app.exe") && !wp.eq_ignore_ascii_case("app.exe") {
        return ip.eq_ignore_ascii_case(wp);
    }
    false
}

pub fn is_excluded_executable_or_pid(win_pid: u32, self_pid: u32, proc_name: &str) -> bool {
    if self_pid != 0 && win_pid == self_pid {
        return true;
    }
    proc_name.eq_ignore_ascii_case("taskbar-watchdog.exe")
        || proc_name.eq_ignore_ascii_case("liquid-taskbar.exe")
}

unsafe extern "system" fn enum_windows_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let ctx = &mut *(lparam.0 as *mut EnumCtx);
    let hwnd_raw = hwnd.0 as isize;
    if hwnd == ctx.self_hwnd || ctx.seen.contains(&hwnd_raw) || !IsWindowVisible(hwnd).as_bool() {
        return BOOL(1);
    }
    let mut win_pid: u32 = 0;
    GetWindowThreadProcessId(hwnd, Some(&mut win_pid));
    if ctx.self_pid != 0 && win_pid == ctx.self_pid {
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
    if is_excluded_executable_or_pid(win_pid, ctx.self_pid, &process_name) {
        return BOOL(1);
    }
    ctx.seen.insert(hwnd_raw);

    let cache_key = if !exe_path.is_empty() {
        exe_path.clone()
    } else {
        format!("hwnd:{}", hwnd_raw)
    };
    let icon_data_url = extract_icon_for_window(hwnd, &exe_path, &cache_key);
    let is_minimized = IsIconic(hwnd).as_bool();

    let mut wr = RECT::default();
    let _ = GetWindowRect(hwnd, &mut wr);
    let hmon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    let mut mi = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    let mon_rc = if GetMonitorInfoW(hmon, &mut mi).as_bool() {
        mi.rcMonitor
    } else {
        RECT { left: 0, top: 0, right: 1920, bottom: 1080 }
    };

    ctx.items.push(CollectedWindow {
        info: OpenWindowInfo {
            id: format!("{}", hwnd_raw),
            hwnd: hwnd_raw,
            title,
            process_name,
            exe_path,
            is_active: is_window_active_match(hwnd_raw, effective_hwnd.0 as isize, ctx.fg_hwnd.0 as isize),
            icon_data_url,
        },
        effective_hwnd: effective_hwnd.0 as isize,
        is_minimized,
        monitor_rect: mon_rc,
        source_width: (wr.right - wr.left).max(1),
        source_height: (wr.bottom - wr.top).max(1),
    });

    BOOL(1)
}

pub fn is_window_active_match(frame_hwnd: isize, effective_hwnd: isize, fg_hwnd: isize) -> bool {
    fg_hwnd != 0 && (frame_hwnd == fg_hwnd || effective_hwnd == fg_hwnd)
}

pub(crate) fn collect_ordered_windows(self_hwnd: HWND) -> Vec<CollectedWindow> {
    unsafe {
        let mut ctx = EnumCtx {
            fg_hwnd: GetForegroundWindow(),
            self_hwnd,
            self_pid: GetCurrentProcessId(),
            seen: HashSet::new(),
            items: Vec::new(),
        };
        let _ = EnumWindows(Some(enum_windows_cb), LPARAM(&mut ctx as *mut EnumCtx as isize));

        // Maintain stable taskbar order (prevent Z-order jumping when switching windows)
        let current_hwnds: Vec<isize> = ctx.items.iter().map(|i| i.info.hwnd).collect();
        prune_closed_hwnd_icons(&current_hwnds);
        if let Ok(mut order) = window_order().lock() {
            order.retain(|h| current_hwnds.contains(h));
            for &h in &current_hwnds {
                if !order.contains(&h) {
                    order.push(h);
                }
            }
            ctx.items.sort_by_key(|item| {
                order
                    .iter()
                    .position(|&h| h == item.info.hwnd)
                    .unwrap_or(usize::MAX)
            });
        }
        ctx.items
    }
}

#[allow(dead_code)]
pub fn list_open_windows(self_hwnd: HWND) -> Vec<OpenWindowInfo> {
    collect_ordered_windows(self_hwnd)
        .into_iter()
        .map(|w| w.info)
        .collect()
}

pub fn list_app_windows(
    self_hwnd: HWND,
    target_exe: &str,
    target_proc: &str,
    target_hwnd: isize,
) -> Vec<PreviewWindowInfo> {
    collect_ordered_windows(self_hwnd)
        .into_iter()
        .filter(|w| {
            window_belongs_to_app(
                target_exe,
                target_proc,
                target_hwnd,
                &w.info.exe_path,
                &w.info.process_name,
                w.info.hwnd,
            )
        })
        .map(|w| PreviewWindowInfo {
            id: w.info.id,
            hwnd: w.info.hwnd,
            effective_hwnd: w.effective_hwnd,
            title: w.info.title,
            process_name: w.info.process_name,
            exe_path: w.info.exe_path,
            is_active: w.info.is_active,
            is_minimized: w.is_minimized,
            monitor_left: w.monitor_rect.left,
            monitor_top: w.monitor_rect.top,
            monitor_right: w.monitor_rect.right,
            monitor_bottom: w.monitor_rect.bottom,
            source_width: w.source_width,
            source_height: w.source_height,
            icon_data_url: w.info.icon_data_url,
        })
        .collect()
}

pub fn activate_or_minimize_window(hwnd_val: isize) {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if hwnd.0.is_null() || !IsWindow(hwnd).as_bool() {
            return;
        }
        let fg = GetForegroundWindow();
        if fg == hwnd && !IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_MINIMIZE);
            return;
        }
        if IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_RESTORE);
        }
        if !SetForegroundWindow(hwnd).as_bool() && !fg.0.is_null() {
            let cur_tid = GetCurrentThreadId();
            let fg_tid = GetWindowThreadProcessId(fg, None);
            if fg_tid != 0 && fg_tid != cur_tid {
                let _ = AttachThreadInput(cur_tid, fg_tid, true);
                let _ = SetForegroundWindow(hwnd);
                let _ = AttachThreadInput(cur_tid, fg_tid, false);
            }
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

pub fn activate_preview_window(hwnd_val: isize) -> bool {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if hwnd.0.is_null() || !IsWindow(hwnd).as_bool() {
            return false;
        }
        if IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_RESTORE);
        }
        let fg = GetForegroundWindow();
        if fg == hwnd {
            return true;
        }
        let mut ok = SetForegroundWindow(hwnd).as_bool();
        if !ok && !fg.0.is_null() {
            let cur_tid = GetCurrentThreadId();
            let fg_tid = GetWindowThreadProcessId(fg, None);
            if fg_tid != 0 && fg_tid != cur_tid {
                let _ = AttachThreadInput(cur_tid, fg_tid, true);
                ok = SetForegroundWindow(hwnd).as_bool();
                let _ = AttachThreadInput(cur_tid, fg_tid, false);
            }
        }
        let after_fg = GetForegroundWindow();
        ok || after_fg == hwnd
    }
}

pub fn close_window(hwnd_val: isize) {
    let _ = close_window_checked(hwnd_val);
}

pub fn close_window_checked(hwnd_val: isize) -> bool {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if !hwnd.0.is_null() && IsWindow(hwnd).as_bool() {
            return PostMessageW(hwnd, WM_CLOSE, WPARAM(0), LPARAM(0)).is_ok();
        }
    }
    false
}

pub fn minimize_window(hwnd_val: isize) {
    unsafe {
        let hwnd = HWND(hwnd_val as *mut c_void);
        if !hwnd.0.is_null() && IsWindow(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_MINIMIZE);
        }
    }
}

pub fn is_rect_covering_monitor(wr: RECT, m: RECT) -> bool {
    wr.left <= m.left && wr.top <= m.top && wr.right >= m.right && wr.bottom >= m.bottom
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

        let fg_mon = MonitorFromWindow(fg, MONITOR_DEFAULTTOPRIMARY);
        if !self_hwnd.0.is_null() {
            let self_mon = MonitorFromWindow(self_hwnd, MONITOR_DEFAULTTOPRIMARY);
            if fg_mon != self_mon {
                return false;
            }
        }

        let mut wr = RECT::default();
        if GetWindowRect(fg, &mut wr).is_err() {
            return false;
        }
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if !GetMonitorInfoW(fg_mon, &mut mi).as_bool() {
            return false;
        }
        is_rect_covering_monitor(wr, mi.rcMonitor)
    }
}

pub fn is_point_outside_rect(pt: POINT, rect: RECT) -> bool {
    pt.x < rect.left || pt.x >= rect.right || pt.y < rect.top || pt.y >= rect.bottom
}

#[allow(dead_code)]
pub fn is_point_in_rel_rects(rel_x: i32, rel_y: i32, rects: &[RECT]) -> bool {
    rects
        .iter()
        .any(|r| rel_x >= r.left && rel_x < r.right && rel_y >= r.top && rel_y < r.bottom)
}

fn slot_contains_point(slot: &DockHookSlot, pt: POINT, wr: RECT) -> bool {
    if is_point_outside_rect(pt, wr) {
        return false;
    }
    let count = (slot.hit_rect_count.load(Ordering::Acquire) as usize).min(MAX_TRIAD_HIT_RECTS);
    if count == 0 {
        return true;
    }
    let rel_x = pt.x - wr.left;
    let rel_y = pt.y - wr.top;
    for r in slot.hit_rects.iter().take(count) {
        let l = r.left.load(Ordering::Relaxed);
        let t = r.top.load(Ordering::Relaxed);
        let ri = r.right.load(Ordering::Relaxed);
        let b = r.bottom.load(Ordering::Relaxed);
        if rel_x >= l && rel_x < ri && rel_y >= t && rel_y < b {
            return true;
        }
    }
    false
}

pub fn is_screen_point_in_dock_hit_rects(hwnd: HWND, pt: POINT) -> bool {
    let raw = hwnd.0 as isize;
    if raw == 0 {
        return true;
    }
    for slot in &DOCK_HOOK_SLOTS {
        if slot.hwnd.load(Ordering::Relaxed) == raw && slot.visible.load(Ordering::Acquire) {
            let wr = RECT {
                left: slot.left.load(Ordering::Relaxed),
                top: slot.top.load(Ordering::Relaxed),
                right: slot.right.load(Ordering::Relaxed),
                bottom: slot.bottom.load(Ordering::Relaxed),
            };
            return slot_contains_point(slot, pt, wr);
        }
    }
    true
}

pub fn sync_triad_hit_rects(self_hwnd: HWND, rel_phys_rects: &[RECT]) {
    let raw = self_hwnd.0 as isize;
    if raw == 0 {
        return;
    }
    sync_outside_click_hook_bounds(self_hwnd);
    if let Some(slot) = DOCK_HOOK_SLOTS
        .iter()
        .find(|s| s.hwnd.load(Ordering::Relaxed) == raw)
    {
        let count = rel_phys_rects.len().min(MAX_TRIAD_HIT_RECTS);
        for (i, r) in rel_phys_rects.iter().take(count).enumerate() {
            slot.hit_rects[i].left.store(r.left, Ordering::Relaxed);
            slot.hit_rects[i].top.store(r.top, Ordering::Relaxed);
            slot.hit_rects[i].right.store(r.right, Ordering::Relaxed);
            slot.hit_rects[i].bottom.store(r.bottom, Ordering::Relaxed);
        }
        slot.hit_rect_count.store(count as u32, Ordering::Release);
        if count == 0 && slot.hit_transparent.swap(false, Ordering::AcqRel) {
            unsafe {
                let _ = PostMessageW(self_hwnd, WM_APP_TRIAD_HITTEST, WPARAM(0), LPARAM(0));
            }
        }
    }
}

pub fn remove_outside_click_hook_bounds(self_hwnd: HWND) {
    let raw = self_hwnd.0 as isize;
    if raw == 0 {
        return;
    }
    for slot in &DOCK_HOOK_SLOTS {
        if slot.hwnd.load(Ordering::Relaxed) == raw {
            slot.visible.store(false, Ordering::Release);
            slot.hwnd.store(0, Ordering::Release);
        }
    }
}

/// Refreshes lock-free dock visibility and bounds read by the WH_MOUSE_LL callback so the
/// low-level OS mouse hook performs ZERO Win32 syscalls (`GetWindowRect`/`IsWindowVisible`).
pub fn sync_outside_click_hook_bounds(self_hwnd: HWND) {
    if self_hwnd.0.is_null() {
        DOCK_HOOK_VISIBLE.store(false, Ordering::Release);
        return;
    }
    let raw = self_hwnd.0 as isize;
    if DOCK_HWND_FOR_HOOK.load(Ordering::Relaxed) == 0 {
        DOCK_HWND_FOR_HOOK.store(raw, Ordering::Relaxed);
    }
    let mut target_slot: Option<&DockHookSlot> = DOCK_HOOK_SLOTS
        .iter()
        .find(|s| s.hwnd.load(Ordering::Relaxed) == raw);
    if target_slot.is_none() {
        for slot in &DOCK_HOOK_SLOTS {
            if slot
                .hwnd
                .compare_exchange(0, raw, Ordering::AcqRel, Ordering::Relaxed)
                .is_ok()
            {
                target_slot = Some(slot);
                break;
            }
        }
    }
    unsafe {
        let vis = IsWindowVisible(self_hwnd).as_bool();
        if vis {
            let mut wr = RECT::default();
            if GetWindowRect(self_hwnd, &mut wr).is_ok() {
                if let Some(slot) = target_slot {
                    slot.left.store(wr.left, Ordering::Relaxed);
                    slot.top.store(wr.top, Ordering::Relaxed);
                    slot.right.store(wr.right, Ordering::Relaxed);
                    slot.bottom.store(wr.bottom, Ordering::Relaxed);
                    slot.visible.store(true, Ordering::Release);
                }
                if DOCK_HWND_FOR_HOOK.load(Ordering::Relaxed) == raw {
                    DOCK_HOOK_LEFT.store(wr.left, Ordering::Relaxed);
                    DOCK_HOOK_TOP.store(wr.top, Ordering::Relaxed);
                    DOCK_HOOK_RIGHT.store(wr.right, Ordering::Relaxed);
                    DOCK_HOOK_BOTTOM.store(wr.bottom, Ordering::Relaxed);
                    DOCK_HOOK_VISIBLE.store(true, Ordering::Release);
                }
                return;
            }
        }
        if let Some(slot) = target_slot {
            slot.visible.store(false, Ordering::Release);
        }
        if DOCK_HWND_FOR_HOOK.load(Ordering::Relaxed) == raw {
            DOCK_HOOK_VISIBLE.store(false, Ordering::Release);
        }
    }
}

pub fn sync_preview_outside_click_bounds(preview_hwnd: HWND) {
    if preview_hwnd.0.is_null() {
        PREVIEW_HOOK_VISIBLE.store(false, Ordering::Release);
        return;
    }
    PREVIEW_HWND_FOR_HOOK.store(preview_hwnd.0 as isize, Ordering::Relaxed);
    unsafe {
        if IsWindowVisible(preview_hwnd).as_bool() {
            let mut wr = RECT::default();
            if GetWindowRect(preview_hwnd, &mut wr).is_ok() {
                PREVIEW_HOOK_LEFT.store(wr.left, Ordering::Relaxed);
                PREVIEW_HOOK_TOP.store(wr.top, Ordering::Relaxed);
                PREVIEW_HOOK_RIGHT.store(wr.right, Ordering::Relaxed);
                PREVIEW_HOOK_BOTTOM.store(wr.bottom, Ordering::Relaxed);
                PREVIEW_HOOK_VISIBLE.store(true, Ordering::Release);
                return;
            }
        }
        PREVIEW_HOOK_VISIBLE.store(false, Ordering::Release);
    }
}

unsafe extern "system" fn outside_mouse_ll_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code >= 0 && !crate::win32_shell::is_shutdown_in_progress() {
        let msg = wparam.0 as u32;
        if msg == WM_MOUSEMOVE && lparam.0 != 0 {
            let info = &*(lparam.0 as *const MSLLHOOKSTRUCT);
            for slot in &DOCK_HOOK_SLOTS {
                let raw = slot.hwnd.load(Ordering::Relaxed);
                if raw == 0 || !slot.visible.load(Ordering::Acquire) {
                    continue;
                }
                let count = slot.hit_rect_count.load(Ordering::Acquire);
                if count == 0 {
                    continue;
                }
                let wr = RECT {
                    left: slot.left.load(Ordering::Relaxed),
                    top: slot.top.load(Ordering::Relaxed),
                    right: slot.right.load(Ordering::Relaxed),
                    bottom: slot.bottom.load(Ordering::Relaxed),
                };
                if wr.right <= wr.left || wr.bottom <= wr.top {
                    continue;
                }
                let inside_wr = !is_point_outside_rect(info.pt, wr);
                let want_transparent = inside_wr && !slot_contains_point(slot, info.pt, wr);
                if slot.hit_transparent.swap(want_transparent, Ordering::AcqRel) != want_transparent {
                    let _ = PostMessageW(
                        HWND(raw as *mut c_void),
                        WM_APP_TRIAD_HITTEST,
                        WPARAM(want_transparent as usize),
                        LPARAM(0),
                    );
                }
            }
        }
        if msg == WM_LBUTTONDOWN || msg == WM_RBUTTONDOWN || msg == WM_MBUTTONDOWN {
            if lparam.0 != 0 {
                let info = &*(lparam.0 as *const MSLLHOOKSTRUCT);
                let mut any_dock_visible = false;
                let mut inside_any_dock = false;
                for slot in &DOCK_HOOK_SLOTS {
                    if slot.visible.load(Ordering::Acquire) {
                        let wr = RECT {
                            left: slot.left.load(Ordering::Relaxed),
                            top: slot.top.load(Ordering::Relaxed),
                            right: slot.right.load(Ordering::Relaxed),
                            bottom: slot.bottom.load(Ordering::Relaxed),
                        };
                        if wr.right > wr.left && wr.bottom > wr.top {
                            any_dock_visible = true;
                            if slot_contains_point(slot, info.pt, wr) {
                                inside_any_dock = true;
                                break;
                            }
                        }
                    }
                }
                if !any_dock_visible && DOCK_HOOK_VISIBLE.load(Ordering::Acquire) {
                    let wr = RECT {
                        left: DOCK_HOOK_LEFT.load(Ordering::Relaxed),
                        top: DOCK_HOOK_TOP.load(Ordering::Relaxed),
                        right: DOCK_HOOK_RIGHT.load(Ordering::Relaxed),
                        bottom: DOCK_HOOK_BOTTOM.load(Ordering::Relaxed),
                    };
                    if wr.right > wr.left && wr.bottom > wr.top {
                        any_dock_visible = true;
                        inside_any_dock = !is_point_outside_rect(info.pt, wr);
                    }
                }
                if any_dock_visible && !inside_any_dock {
                    let inside_preview = if PREVIEW_HOOK_VISIBLE.load(Ordering::Acquire) {
                        let pwr = RECT {
                            left: PREVIEW_HOOK_LEFT.load(Ordering::Relaxed),
                            top: PREVIEW_HOOK_TOP.load(Ordering::Relaxed),
                            right: PREVIEW_HOOK_RIGHT.load(Ordering::Relaxed),
                            bottom: PREVIEW_HOOK_BOTTOM.load(Ordering::Relaxed),
                        };
                        pwr.right > pwr.left && pwr.bottom > pwr.top && !is_point_outside_rect(info.pt, pwr)
                    } else {
                        false
                    };
                    if !inside_preview {
                        OUTSIDE_CLICK_SEQ.fetch_add(1, Ordering::SeqCst);
                    }
                }
            }
        }
    }
    CallNextHookEx(None, code, wparam, lparam)
}

pub fn start_outside_click_hook(self_hwnd: HWND) {
    if self_hwnd.0.is_null() {
        return;
    }
    HOOK_STOP_REQUESTED.store(false, Ordering::SeqCst);
    sync_outside_click_hook_bounds(self_hwnd);
    if HOOK_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(move || unsafe {
        if HOOK_STOP_REQUESTED.load(Ordering::SeqCst) || crate::win32_shell::is_shutdown_in_progress() {
            HOOK_STARTED.store(false, Ordering::SeqCst);
            return;
        }
        HOOK_THREAD_ID.store(GetCurrentThreadId(), Ordering::SeqCst);
        let Ok(hook) = SetWindowsHookExW(WH_MOUSE_LL, Some(outside_mouse_ll_proc), None, 0) else {
            eprintln!("[LiquidTaskbar] WH_MOUSE_LL installation failed");
            HOOK_THREAD_ID.store(0, Ordering::SeqCst);
            HOOK_STARTED.store(false, Ordering::SeqCst);
            return;
        };
        if HOOK_STOP_REQUESTED.load(Ordering::SeqCst) || crate::win32_shell::is_shutdown_in_progress() {
            let _ = UnhookWindowsHookEx(hook);
            HOOK_THREAD_ID.store(0, Ordering::SeqCst);
            HOOK_STARTED.store(false, Ordering::SeqCst);
            return;
        }
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, HWND::default(), 0, 0).into() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        let _ = UnhookWindowsHookEx(hook);
        HOOK_THREAD_ID.store(0, Ordering::SeqCst);
        HOOK_STARTED.store(false, Ordering::SeqCst);
    });
}

pub fn stop_outside_click_hook() {
    HOOK_STOP_REQUESTED.store(true, Ordering::SeqCst);
    DOCK_HOOK_VISIBLE.store(false, Ordering::Release);
    DOCK_HWND_FOR_HOOK.store(0, Ordering::SeqCst);
    let tid = HOOK_THREAD_ID.load(Ordering::SeqCst);
    if tid != 0 {
        unsafe {
            let _ = PostThreadMessageW(tid, WM_QUIT, WPARAM(0), LPARAM(0));
        }
    }
    let tip_hwnd = TOOLTIP_HWND.load(Ordering::SeqCst);
    if tip_hwnd != 0 {
        unsafe {
            let _ = PostMessageW(HWND(tip_hwnd as *mut _), WM_CLOSE, WPARAM(0), LPARAM(0));
        }
    }
    let tip_tid = TOOLTIP_THREAD_ID.load(Ordering::SeqCst);
    if tip_tid != 0 {
        unsafe {
            let _ = PostThreadMessageW(tip_tid, WM_QUIT, WPARAM(0), LPARAM(0));
        }
    }
}

/// Computes non-overlapping, monitor-clamped native tooltip bounds outside the dock pill.
/// - Bottom dock: places tooltip `8px` above `dock_top`.
/// - Top dock (`dock_top <= mon.top + 80` or insufficient space above): places `8px` below `dock_bottom`.
pub fn compute_tooltip_rect(
    anchor_x: i32,
    dock_top: i32,
    dock_bottom: i32,
    tip_w: i32,
    tip_h: i32,
    mon: RECT,
) -> RECT {
    let w = tip_w.max(40).min((mon.right - mon.left - 16).max(40));
    let h = tip_h.max(22);
    let gap = 8;
    let margin = 8;

    let min_x = mon.left + margin;
    let max_x = (mon.right - w - margin).max(min_x);
    let x = (anchor_x - w / 2).clamp(min_x, max_x);

    let space_above = dock_top - mon.top;
    let place_below = space_above < h + gap + margin;
    let y = if place_below {
        (dock_bottom + gap).min(mon.bottom - h - margin).max(mon.top + margin)
    } else {
        (dock_top - h - gap).max(mon.top + margin)
    };

    RECT { left: x, top: y, right: x + w, bottom: y + h }
}

pub fn scale_tooltip_metrics(scale: f64, text_w: i32, text_h: i32) -> (i32, i32, i32) {
    let s = scale.clamp(1.0, 3.0);
    let font_px = -((14.0 * s).round() as i32);
    let pad_w = (20.0 * s).round() as i32;
    let pad_h = (10.0 * s).round() as i32;
    let max_w = (460.0 * s).round() as i32;
    let max_h = (44.0 * s).round() as i32;
    let min_w = (48.0 * s).round() as i32;
    let min_h = (24.0 * s).round() as i32;
    let w = (text_w + pad_w).clamp(min_w, max_w);
    let h = (text_h + pad_h).clamp(min_h, max_h);
    (font_px, w, h)
}

unsafe fn get_tooltip_dpi_scale(hwnd: HWND) -> f64 {
    let dpi = GetDpiForWindow(hwnd);
    if dpi > 0 {
        dpi as f64 / 96.0
    } else {
        1.0
    }
}

unsafe extern "system" fn tooltip_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match msg {
        WM_APP_SHOW_TOOLTIP => {
            let payload = tooltip_data().lock().ok().map(|g| g.clone()).unwrap_or_default();
            if payload.text.is_empty() || crate::win32_shell::is_shutdown_in_progress() {
                let _ = ShowWindow(hwnd, SW_HIDE);
                return LRESULT(0);
            }

            let scale = get_tooltip_dpi_scale(hwnd);
            let font_px = -((14.0 * scale).round() as i32);
            let mut wide: Vec<u16> = payload.text.encode_utf16().collect();
            let hdc = GetDC(hwnd);
            let hfont = CreateFontW(
                font_px, 0, 0, 0, 500, 0, 0, 0, 1, 0, 0, 5, 0, w!("Segoe UI"),
            );
            let old_font = SelectObject(hdc, hfont);
            let mut text_rc = RECT {
                left: 0,
                top: 0,
                right: (440.0 * scale).round() as i32,
                bottom: (32.0 * scale).round() as i32,
            };
            if !wide.is_empty() {
                let _ = DrawTextW(hdc, &mut wide, &mut text_rc, DT_CALCRECT | DT_SINGLELINE);
            }
            SelectObject(hdc, old_font);
            let _ = DeleteObject(hfont);
            ReleaseDC(hwnd, hdc);

            let (_, tip_w, tip_h) = scale_tooltip_metrics(
                scale,
                text_rc.right - text_rc.left,
                text_rc.bottom - text_rc.top,
            );
            let pt = POINT { x: payload.anchor_x, y: (payload.dock_top + payload.dock_bottom) / 2 };
            let hmon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
            let mut mi = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            let mon = if GetMonitorInfoW(hmon, &mut mi).as_bool() {
                mi.rcMonitor
            } else {
                RECT { left: 0, top: 0, right: 1920, bottom: 1080 }
            };
            let rc = compute_tooltip_rect(
                payload.anchor_x,
                payload.dock_top,
                payload.dock_bottom,
                tip_w,
                tip_h,
                mon,
            );
            let _ = SetWindowPos(
                hwnd,
                HWND_TOPMOST,
                rc.left,
                rc.top,
                rc.right - rc.left,
                rc.bottom - rc.top,
                SWP_NOACTIVATE | SWP_SHOWWINDOW,
            );
            let _ = InvalidateRect(hwnd, None, true);
            LRESULT(0)
        }
        WM_APP_HIDE_TOOLTIP => {
            let _ = ShowWindow(hwnd, SW_HIDE);
            LRESULT(0)
        }
        WM_APP_SYNC_TOOLTIP_AFFINITY => {
            let excl = crate::win32_shell::is_capture_excluded();
            let _ = SetWindowDisplayAffinity(
                hwnd,
                if excl { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE },
            );
            LRESULT(0)
        }
        WM_PAINT => {
            let mut ps = PAINTSTRUCT::default();
            let hdc = BeginPaint(hwnd, &mut ps);
            let payload = tooltip_data().lock().ok().map(|g| g.clone()).unwrap_or_default();
            let mut cr = RECT::default();
            let _ = GetWindowRect(hwnd, &mut cr);
            let w = (cr.right - cr.left).max(1);
            let h = (cr.bottom - cr.top).max(1);
            let box_rc = RECT { left: 0, top: 0, right: w, bottom: h };

            // 0x00BBGGRR
            let bg_col = if payload.is_light { 0x00FAFAFC } else { 0x001E1916 };
            let bd_col = if payload.is_light { 0x00D8D0C8 } else { 0x00524840 };
            let fg_col = if payload.is_light { 0x00241A12 } else { 0x00FAF6F2 };

            let scale = get_tooltip_dpi_scale(hwnd);
            let rad = (8.0 * scale).round() as i32;
            let font_px = -((14.0 * scale).round() as i32);
            let pad_x = (8.0 * scale).round() as i32;
            let pad_y = (2.0 * scale).round() as i32;

            let bg_brush = CreateSolidBrush(COLORREF(bg_col));
            let bd_pen = CreatePen(PS_SOLID, 1, COLORREF(bd_col));
            let _ = FillRect(hdc, &box_rc, bg_brush);
            let old_b = SelectObject(hdc, bg_brush);
            let old_p = SelectObject(hdc, bd_pen);
            let _ = RoundRect(hdc, 0, 0, w, h, rad, rad);
            SelectObject(hdc, old_p);
            SelectObject(hdc, old_b);
            let _ = DeleteObject(bd_pen);
            let _ = DeleteObject(bg_brush);

            let hfont = CreateFontW(
                font_px, 0, 0, 0, 500, 0, 0, 0, 1, 0, 0, 5, 0, w!("Segoe UI"),
            );
            let old_font = SelectObject(hdc, hfont);
            let _ = SetBkMode(hdc, TRANSPARENT);
            let _ = SetTextColor(hdc, COLORREF(fg_col));
            let mut wide: Vec<u16> = payload.text.encode_utf16().collect();
            let mut draw_rc = RECT { left: pad_x, top: pad_y, right: (w - pad_x).max(pad_x + 1), bottom: (h - pad_y).max(pad_y + 1) };
            if !wide.is_empty() {
                let _ = DrawTextW(
                    hdc,
                    &mut wide,
                    &mut draw_rc,
                    DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                );
            }
            SelectObject(hdc, old_font);
            let _ = DeleteObject(hfont);
            let _ = EndPaint(hwnd, &ps);
            LRESULT(0)
        }
        WM_CLOSE => {
            let _ = ShowWindow(hwnd, SW_HIDE);
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
        WM_DESTROY => {
            TOOLTIP_HWND.store(0, Ordering::SeqCst);
            PostQuitMessage(0);
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn ensure_tooltip_thread() {
    if TOOLTIP_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(move || unsafe {
        TOOLTIP_THREAD_ID.store(GetCurrentThreadId(), Ordering::SeqCst);
        let hinst = GetModuleHandleW(None).unwrap_or_default();
        let cls_name = w!("LiquidTaskbarTooltipClass");
        let wc = WNDCLASSW {
            style: CS_HREDRAW | CS_VREDRAW,
            lpfnWndProc: Some(tooltip_wnd_proc),
            hInstance: hinst.into(),
            lpszClassName: cls_name,
            ..Default::default()
        };
        let _ = RegisterClassW(&wc);
        let Ok(hwnd) = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
            cls_name,
            w!(""),
            WS_POPUP,
            0, 0, 100, 28,
            None,
            None,
            hinst,
            None,
        ) else {
            TOOLTIP_THREAD_ID.store(0, Ordering::SeqCst);
            TOOLTIP_STARTED.store(false, Ordering::SeqCst);
            return;
        };
        let corner_pref: u32 = 3; // DWMWCP_ROUNDSMALL
        let _ = DwmSetWindowAttribute(
            hwnd,
            windows::Win32::Graphics::Dwm::DWMWINDOWATTRIBUTE(33),
            &corner_pref as *const u32 as *const c_void,
            std::mem::size_of::<u32>() as u32,
        );
        let excl = crate::win32_shell::is_capture_excluded();
        let _ = SetWindowDisplayAffinity(
            hwnd,
            if excl { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE },
        );
        TOOLTIP_HWND.store(hwnd.0 as isize, Ordering::SeqCst);
        let _ = PostMessageW(hwnd, WM_APP_SHOW_TOOLTIP, WPARAM(0), LPARAM(0));

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, HWND::default(), 0, 0).into() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        TOOLTIP_HWND.store(0, Ordering::SeqCst);
        TOOLTIP_THREAD_ID.store(0, Ordering::SeqCst);
        TOOLTIP_STARTED.store(false, Ordering::SeqCst);
    });
}

pub fn show_dock_tooltip(
    text: &str,
    anchor_x: i32,
    dock_top: i32,
    dock_bottom: i32,
    is_light: bool,
) {
    if text.trim().is_empty() || crate::win32_shell::is_shutdown_in_progress() {
        hide_dock_tooltip();
        return;
    }
    if let Ok(mut g) = tooltip_data().lock() {
        *g = TooltipPayload {
            text: text.trim().to_string(),
            anchor_x,
            dock_top,
            dock_bottom,
            is_light,
        };
    }
    ensure_tooltip_thread();
    let h = TOOLTIP_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(HWND(h as *mut _), WM_APP_SHOW_TOOLTIP, WPARAM(0), LPARAM(0));
        }
    }
}

pub fn hide_dock_tooltip() {
    if let Ok(mut g) = tooltip_data().lock() {
        g.text.clear();
    }
    let h = TOOLTIP_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(HWND(h as *mut _), WM_APP_HIDE_TOOLTIP, WPARAM(0), LPARAM(0));
        }
    }
}

pub fn sync_tooltip_display_affinity(_exclude: bool) {
    let h = TOOLTIP_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe {
            let _ = PostMessageW(
                HWND(h as *mut _),
                WM_APP_SYNC_TOOLTIP_AFFINITY,
                WPARAM(0),
                LPARAM(0),
            );
        }
    }
}

/// Tracks foreground changes plus low-level mouse clicks occurring outside `self_hwnd`,
/// allowing `WS_EX_NOACTIVATE` popups/menus to dismiss reliably even on sub-millisecond clicks
/// over the already-active foreground window or wallpaper.
    pub fn poll_outside_interaction_seq(self_hwnd: HWND) -> u64 {
    sync_outside_click_hook_bounds(self_hwnd);
    let p_hwnd = HWND(PREVIEW_HWND_FOR_HOOK.load(Ordering::Relaxed) as *mut _);
    if !p_hwnd.0.is_null() {
        sync_preview_outside_click_bounds(p_hwnd);
    }
    unsafe {
        let fg = GetForegroundWindow();
        let fg_raw = fg.0 as isize;
        let prev_fg = PREV_FG_HWND.swap(fg_raw, Ordering::SeqCst);
        if prev_fg != 0 && fg_raw != 0 && fg_raw != prev_fg && fg != self_hwnd && fg != p_hwnd {
            OUTSIDE_CLICK_SEQ.fetch_add(1, Ordering::SeqCst);
        }
    }
    OUTSIDE_CLICK_SEQ.load(Ordering::SeqCst)
}

pub fn launch_executable(exe_path: &str) {
    if exe_path.is_empty() {
        return;
    }
    let _ = std::process::Command::new(exe_path).spawn();
}

pub fn is_os_reduced_motion() -> bool {
    let mut anim: i32 = 1;
    let ok = unsafe {
        SystemParametersInfoW(
            SPI_GETCLIENTAREAANIMATION,
            0,
            Some(&mut anim as *mut i32 as *mut c_void),
            SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
        )
    };
    ok.is_ok() && anim == 0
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
    fn encodes_multi_block_512x48_png_without_truncating_zlib_block_len() {
        let rgba = vec![120u8; 512 * 48 * 4];
        let png = encode_rgba_png_bytes(512, 48, &rgba);
        // Raw scanlines = (512*4 + 1) * 48 = 98,352 bytes -> 2 DEFLATE stored blocks (5 bytes header each) + 2B zlib + 4B adler32
        let idat_pos = png.windows(4).position(|w| w == b"IDAT").expect("IDAT chunk missing");
        let idat_len = u32::from_be_bytes([png[idat_pos - 4], png[idat_pos - 3], png[idat_pos - 2], png[idat_pos - 1]]);
        assert_eq!(idat_len as usize, 2 + (5 + 65535) + (5 + (98352 - 65535)) + 4);
        assert_eq!(png[idat_pos + 6], 0x00); // first block BFINAL=0
        assert_eq!(png[idat_pos + 6 + 5 + 65535], 0x01); // final block BFINAL=1
    }

    #[test]
    fn launch_empty_path_is_noop() {
        launch_executable("");
    }

    #[test]
    fn icon_cache_skips_none_and_prunes_closed_hwnds() {
        cache_icon_url("hwnd:999991", None);
        {
            let guard = icon_cache().lock().unwrap();
            assert!(!guard.contains_key("hwnd:999991"));
        }
        cache_icon_url("hwnd:999992", Some("data:image/png;base64,abc"));
        prune_closed_hwnd_icons(&[]);
        let guard = icon_cache().lock().unwrap();
        assert!(!guard.contains_key("hwnd:999992"));
    }

    #[test]
    fn fullscreen_rect_check_matches_exact_monitor_coverage() {
        let mon = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        let fs = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        let partial = RECT { left: 0, top: 0, right: 1920, bottom: 1040 };
        assert!(is_rect_covering_monitor(fs, mon));
        assert!(!is_rect_covering_monitor(partial, mon));
    }

    #[test]
    fn invalid_hwnd_window_actions_are_safe_noops() {
        activate_or_minimize_window(0);
        activate_or_minimize_window(-12345);
        minimize_window(0);
        close_window(0);
    }

    #[test]
    fn outside_rect_hit_test_matches_window_bounds() {
        let wr = RECT { left: 580, top: 1000, right: 1340, bottom: 1070 };
        assert!(!is_point_outside_rect(POINT { x: 580, y: 1000 }, wr));
        assert!(!is_point_outside_rect(POINT { x: 900, y: 1035 }, wr));
        assert!(is_point_outside_rect(POINT { x: 1340, y: 1035 }, wr));
        assert!(is_point_outside_rect(POINT { x: 900, y: 999 }, wr));
    }

    #[test]
    fn tooltip_rect_positions_above_bottom_below_top_and_clamps_multimonitor() {
        let primary = RECT { left: 0, top: 0, right: 1920, bottom: 1080 };
        // Bottom dock: tooltip sits cleanly 8px above dock_top without overlapping dock UI
        let bot = compute_tooltip_rect(1200, 1008, 1070, 220, 28, primary);
        assert_eq!(bot.bottom, 1000);
        assert_eq!(bot.top, 972);
        assert!(bot.left >= 8 && bot.right <= 1912);

        // Top dock: tooltip sits cleanly 8px below dock_bottom
        let top = compute_tooltip_rect(960, 10, 72, 180, 28, primary);
        assert_eq!(top.top, 80);
        assert_eq!(top.bottom, 108);

        // Negative secondary monitor left/top coordinates with right-edge clamp
        let sec = RECT { left: -1440, top: -180, right: 0, bottom: 720 };
        let sec_edge = compute_tooltip_rect(-20, 648, 710, 200, 28, sec);
        assert_eq!(sec_edge.right, -8);
        assert_eq!(sec_edge.left, -208);
        assert_eq!(sec_edge.bottom, 640);
    }

    #[test]
    fn uwp_active_matches_frame_or_core_child_and_tooltip_scales_dpi() {
        assert!(is_window_active_match(100, 200, 100));
        assert!(is_window_active_match(100, 200, 200));
        assert!(!is_window_active_match(100, 200, 300));
        assert!(!is_window_active_match(0, 0, 0));

        let (f96, w96, h96) = scale_tooltip_metrics(1.0, 140, 18);
        let (f150, w150, h150) = scale_tooltip_metrics(1.5, 210, 27);
        assert_eq!(f96, -14);
        assert_eq!(f150, -21);
        assert!(w150 > w96 && h150 > h96);
    }

    #[test]
    fn app_identity_grouping_matches_exe_then_proc_and_excludes_self_watchdog() {
        assert!(window_belongs_to_app(
            r"C:\Windows\System32\notepad.exe",
            "notepad.exe",
            100,
            r"c:\windows\system32\NOTEPAD.EXE",
            "notepad.exe",
            200
        ));
        assert!(!window_belongs_to_app(
            r"C:\Program Files\AppA\app.exe",
            "app.exe",
            100,
            r"C:\Program Files\AppB\app.exe",
            "app.exe",
            200
        ));
        assert!(window_belongs_to_app("", "Code.exe", 0, "", "code.exe", 555));
        assert!(!window_belongs_to_app("", "app.exe", 10, "", "app.exe", 20));
        assert!(is_excluded_executable_or_pid(42, 42, "anything.exe"));
        assert!(is_excluded_executable_or_pid(99, 42, "taskbar-watchdog.exe"));
        assert!(!is_excluded_executable_or_pid(99, 42, "notepad.exe"));
        assert!(!activate_preview_window(0));
        assert!(!close_window_checked(0));
    }

    #[test]
    fn triad_rel_hit_rects_pass_through_gaps_and_hit_capsules() {
        let capsules = [
            RECT { left: 0, top: 0, right: 34, bottom: 60 },
            RECT { left: 50, top: 0, right: 810, bottom: 60 },
            RECT { left: 826, top: 0, right: 860, bottom: 60 },
        ];
        // Inside Left, Center, Right capsules
        assert!(is_point_in_rel_rects(16, 30, &capsules));
        assert!(is_point_in_rel_rects(400, 30, &capsules));
        assert!(is_point_in_rel_rects(840, 30, &capsules));
        // Inside 16px gaps between Left<->Center and Center<->Right
        assert!(!is_point_in_rel_rects(42, 30, &capsules));
        assert!(!is_point_in_rel_rects(818, 30, &capsules));
    }
}
