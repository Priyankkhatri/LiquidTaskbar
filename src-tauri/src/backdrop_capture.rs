use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, Ordering};
use std::sync::{Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use windows::core::Interface;
use windows::Win32::Foundation::{HWND, RECT};
use windows::Win32::Graphics::Direct3D::{D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_UNKNOWN, D3D_FEATURE_LEVEL_11_0};
use windows::Win32::Graphics::Direct3D11::{
    D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D, D3D11_BOX,
    D3D11_CPU_ACCESS_READ, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAP_READ,
    D3D11_MAPPED_SUBRESOURCE, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
};
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC};
use windows::Win32::Graphics::Dxgi::{
    CreateDXGIFactory1, IDXGIAdapter, IDXGIFactory1, IDXGIOutput, IDXGIOutput1,
    IDXGIOutputDuplication, DXGI_ERROR_WAIT_TIMEOUT, DXGI_OUTDUPL_FRAME_INFO, DXGI_OUTPUT_DESC,
};
use windows::Win32::Graphics::Gdi::{
    CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, GetDC, ReleaseDC, SelectObject,
    SetStretchBltMode, StretchBlt, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, COLORONCOLOR,
    DIB_RGB_COLORS, HBITMAP, HDC, HGDIOBJ, SRCCOPY,
};
use windows::Win32::UI::WindowsAndMessaging::{GetWindowRect, IsWindowVisible};

use crate::win32_shell;

const HEADER_BYTES: usize = 24;
const GDI_FALLBACK_INTERVAL_MS: u64 = 40; // ~25Hz sustained GDI fallback
const POLL_INACTIVE_PARK_MS: u64 = 1200; // Park worker if no IPC poll for >1.2s

/// Adaptive sleep (ms) for multi-target capture loop when 2+ monitors are active.
pub fn compute_multi_target_sleep_ms(any_updated: bool, idle_cycles: u32) -> u64 {
    if any_updated {
        4
    } else if idle_cycles <= 8 {
        16
    } else {
        80
    }
}

/// Bounded exponential backoff (ms) for DXGI OutputDuplication reacquisition.
pub fn compute_dxgi_retry_backoff_ms(consecutive_failures: u32) -> u64 {
    match consecutive_failures {
        0 => 0,
        1 => 500,
        2 => 1000,
        3 => 2000,
        _ => 4000,
    }
}

#[derive(Clone)]
struct LatestBinaryFrame {
    seq: u64,
    avg_luma: f32,
    capture_us: u32,
    packet: Vec<u8>, // 24-byte header + RGBA bytes
}

static DXGI_ACTIVE: AtomicBool = AtomicBool::new(false);
static LAST_DXGI_ERR: OnceLock<Mutex<String>> = OnceLock::new();
fn set_last_dxgi_err(msg: String) {
    if let Ok(mut g) = LAST_DXGI_ERR.get_or_init(|| Mutex::new(String::new())).lock() {
        *g = msg;
    }
}
pub fn get_capture_backend_diag() -> (bool, String) {
    let active = DXGI_ACTIVE.load(Ordering::SeqCst);
    let err = LAST_DXGI_ERR
        .get_or_init(|| Mutex::new(String::new()))
        .lock()
        .map(|g| g.clone())
        .unwrap_or_default();
    (active, err)
}

static WORKER_STARTED: AtomicBool = AtomicBool::new(false);
static WORKER_PARKED: AtomicBool = AtomicBool::new(false);
static POWER_SUSPENDED: AtomicBool = AtomicBool::new(false);
static DXGI_RESET_REQUESTED: AtomicBool = AtomicBool::new(false);
static TARGET_HWND_RAW: AtomicIsize = AtomicIsize::new(0);
static LAST_POLL_EPOCH_MS: AtomicU64 = AtomicU64::new(0);
static ACTIVE_REQUESTED: AtomicBool = AtomicBool::new(false);

pub fn set_power_suspended(suspended: bool) {
    POWER_SUSPENDED.store(suspended, Ordering::SeqCst);
    if !suspended {
        DXGI_RESET_REQUESTED.store(true, Ordering::SeqCst);
        wake_worker();
    } else if WORKER_STARTED.load(Ordering::SeqCst) {
        DXGI_ACTIVE.store(false, Ordering::SeqCst);
        let (lock, cvar) = wake_pair();
        if let Ok(mut woken) = lock.lock() {
            *woken = true;
            cvar.notify_all();
        }
    }
}

pub fn is_power_suspended() -> bool {
    POWER_SUSPENDED.load(Ordering::SeqCst)
}

pub fn request_dxgi_reset() {
    DXGI_RESET_REQUESTED.store(true, Ordering::SeqCst);
    wake_worker();
}

struct TargetCaptureSlot {
    last_poll_ms: u64,
    last_hash: u64,
    last_roi: (i32, i32, i32, i32, bool),
    last_dims: (u32, u32),
    next_seq: u64,
    latest: Option<LatestBinaryFrame>,
}

impl TargetCaptureSlot {
    fn new(now_ms: u64) -> Self {
        Self {
            last_poll_ms: now_ms,
            last_hash: 0,
            last_roi: (0, 0, 0, 0, true),
            last_dims: (0, 0),
            next_seq: 1,
            latest: None,
        }
    }
}

fn target_slots() -> &'static Mutex<HashMap<isize, TargetCaptureSlot>> {
    static SLOTS: OnceLock<Mutex<HashMap<isize, TargetCaptureSlot>>> = OnceLock::new();
    SLOTS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn unregister_target(hwnd: HWND) {
    let raw = hwnd.0 as isize;
    if raw != 0 {
        if let Ok(mut map) = target_slots().lock() {
            map.remove(&raw);
        }
    }
}

fn wake_pair() -> &'static (Mutex<bool>, Condvar) {
    static PAIR: OnceLock<(Mutex<bool>, Condvar)> = OnceLock::new();
    PAIR.get_or_init(|| (Mutex::new(false), Condvar::new()))
}

fn worker_join() -> &'static Mutex<Option<std::thread::JoinHandle<()>>> {
    static JOIN: OnceLock<Mutex<Option<std::thread::JoinHandle<()>>>> = OnceLock::new();
    JOIN.get_or_init(|| Mutex::new(None))
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub fn fast_hash64(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325 ^ (bytes.len() as u64);
    let chunks = bytes.chunks_exact(8);
    let rem = chunks.remainder();
    for c in chunks {
        let v = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
        h = (h ^ v).wrapping_mul(0x9e3779b97f4a7c15).rotate_left(27);
    }
    for &b in rem {
        h = (h ^ b as u64).wrapping_mul(0x100000001b3);
    }
    h ^ (h >> 33)
}

/// Fast single-pass 2x2 bilinear downsample + BGRA->RGBA + Rec.709 integer luma.
/// Reuses `dst_rgba` buffer without allocating when size matches.
fn downsample_bgra_to_rgba_and_luma(
    src_bgra: *const u8,
    src_pitch: usize,
    src_w: usize,
    src_h: usize,
    dst_w: usize,
    dst_h: usize,
    dst_rgba: &mut Vec<u8>,
) -> f32 {
    let needed = dst_w * dst_h * 4;
    if dst_rgba.len() != needed {
        dst_rgba.resize(needed, 0);
    }
    if src_w == 0 || src_h == 0 || dst_w == 0 || dst_h == 0 {
        return 0.5;
    }

    let mut luma_sum: u64 = 0;
    let src_max_x = src_w - 1;
    let src_max_y = src_h - 1;
    let dst_ptr = dst_rgba.as_mut_ptr();

    // 16.16 fixed-point source step
    let step_x = if dst_w > 1 && src_w > 1 {
        ((src_max_x as u64) << 16) / ((dst_w - 1) as u64)
    } else {
        0
    };
    let step_y = if dst_h > 1 && src_h > 1 {
        ((src_max_y as u64) << 16) / ((dst_h - 1) as u64)
    } else {
        0
    };

    unsafe {
        if src_w == dst_w && src_h == dst_h {
            for y in 0..dst_h {
                let row = src_bgra.add(y * src_pitch) as *const u32;
                let out_row = dst_ptr.add(y * dst_w * 4) as *mut u32;
                for x in 0..dst_w {
                    let bgra = row.add(x).read_unaligned();
                    let b = bgra & 0xFF;
                    let g = (bgra >> 8) & 0xFF;
                    let r = (bgra >> 16) & 0xFF;
                    out_row
                        .add(x)
                        .write_unaligned(r | (g << 8) | (b << 16) | 0xFF00_0000);
                    luma_sum += (54 * r + 183 * g + 19 * b) as u64;
                }
            }
        } else {
            let mut sy_fp = 0u64;
            for y in 0..dst_h {
                let y0 = (sy_fp >> 16).min(src_max_y as u64) as usize;
                let y1 = (y0 + 1).min(src_max_y);
                let wy1 = ((sy_fp >> 8) & 0xFF) as u32; // 0..255
                let wy0 = 256 - wy1;
                let row0 = src_bgra.add(y0 * src_pitch) as *const u32;
                let row1 = src_bgra.add(y1 * src_pitch) as *const u32;
                let out_row = dst_ptr.add(y * dst_w * 4) as *mut u32;
                let mut sx_fp = 0u64;
                for x in 0..dst_w {
                    let x0 = (sx_fp >> 16).min(src_max_x as u64) as usize;
                    let x1 = (x0 + 1).min(src_max_x);
                    let wx1 = ((sx_fp >> 8) & 0xFF) as u32;
                    let wx0 = 256 - wx1;

                    let c00 = row0.add(x0).read_unaligned();
                    let c10 = row0.add(x1).read_unaligned();
                    let c01 = row1.add(x0).read_unaligned();
                    let c11 = row1.add(x1).read_unaligned();

                    let w00 = wx0 * wy0;
                    let w10 = wx1 * wy0;
                    let w01 = wx0 * wy1;
                    let w11 = wx1 * wy1;

                    let b = (((c00 & 0xFF) * w00
                        + (c10 & 0xFF) * w10
                        + (c01 & 0xFF) * w01
                        + (c11 & 0xFF) * w11)
                        >> 16)
                        & 0xFF;
                    let g = ((((c00 >> 8) & 0xFF) * w00
                        + ((c10 >> 8) & 0xFF) * w10
                        + ((c01 >> 8) & 0xFF) * w01
                        + ((c11 >> 8) & 0xFF) * w11)
                        >> 16)
                        & 0xFF;
                    let r = ((((c00 >> 16) & 0xFF) * w00
                        + ((c10 >> 16) & 0xFF) * w10
                        + ((c01 >> 16) & 0xFF) * w01
                        + ((c11 >> 16) & 0xFF) * w11)
                        >> 16)
                        & 0xFF;

                    out_row
                        .add(x)
                        .write_unaligned(r | (g << 8) | (b << 16) | 0xFF00_0000);
                    luma_sum += (54 * r + 183 * g + 19 * b) as u64;
                    sx_fp += step_x;
                }
                sy_fp += step_y;
            }
        }
    }

    let count = (dst_w * dst_h) as f64;
    ((luma_sum as f64) / (count * 255.0 * 256.0)) as f32
}

struct GdiCachedCapturer {
    mem_dc: HDC,
    bitmap: HBITMAP,
    old_obj: HGDIOBJ,
    bits_ptr: *mut c_void,
    buf_w: i32,
    buf_h: i32,
}

impl GdiCachedCapturer {
    fn new() -> Self {
        Self {
            mem_dc: HDC::default(),
            bitmap: HBITMAP::default(),
            old_obj: HGDIOBJ::default(),
            bits_ptr: std::ptr::null_mut(),
            buf_w: 0,
            buf_h: 0,
        }
    }

    fn ensure_surface(&mut self, w: i32, h: i32) -> bool {
        unsafe {
            if !self.mem_dc.0.is_null() && self.buf_w == w && self.buf_h == h && !self.bits_ptr.is_null()
            {
                return true;
            }
            self.cleanup();
            let screen_dc = GetDC(None);
            if screen_dc.0.is_null() {
                return false;
            }
            let mem_dc = CreateCompatibleDC(screen_dc);
            if mem_dc.0.is_null() {
                ReleaseDC(None, screen_dc);
                return false;
            }
            let bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: w,
                    biHeight: -h,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits: *mut c_void = std::ptr::null_mut();
            let hbm = match CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &mut bits, None, 0) {
                Ok(b) if !b.0.is_null() && !bits.is_null() => b,
                _ => {
                    let _ = DeleteDC(mem_dc);
                    ReleaseDC(None, screen_dc);
                    return false;
                }
            };
            let old = SelectObject(mem_dc, hbm);
            let _ = SetStretchBltMode(mem_dc, COLORONCOLOR);
            ReleaseDC(None, screen_dc);

            self.mem_dc = mem_dc;
            self.bitmap = hbm;
            self.old_obj = old;
            self.bits_ptr = bits;
            self.buf_w = w;
            self.buf_h = h;
            true
        }
    }

    fn capture_into(
        &mut self,
        sx: i32,
        sy: i32,
        sw: i32,
        sh: i32,
        dst_w: i32,
        dst_h: i32,
        rgba_out: &mut Vec<u8>,
    ) -> Option<f32> {
        if !self.ensure_surface(dst_w, dst_h) {
            return None;
        }
        unsafe {
            let screen_dc = GetDC(None);
            if screen_dc.0.is_null() {
                return None;
            }
            let ok = StretchBlt(
                self.mem_dc,
                0,
                0,
                dst_w,
                dst_h,
                screen_dc,
                sx,
                sy,
                sw,
                sh,
                SRCCOPY,
            )
            .as_bool();
            ReleaseDC(None, screen_dc);
            if !ok {
                return None;
            }
            let avg_luma = downsample_bgra_to_rgba_and_luma(
                self.bits_ptr as *const u8,
                (dst_w * 4) as usize,
                dst_w as usize,
                dst_h as usize,
                dst_w as usize,
                dst_h as usize,
                rgba_out,
            );
            Some(avg_luma)
        }
    }

    fn cleanup(&mut self) {
        unsafe {
            if !self.mem_dc.0.is_null() {
                if !self.old_obj.0.is_null() {
                    SelectObject(self.mem_dc, self.old_obj);
                    self.old_obj = HGDIOBJ::default();
                }
                if !self.bitmap.0.is_null() {
                    let _ = DeleteObject(self.bitmap);
                    self.bitmap = HBITMAP::default();
                }
                let _ = DeleteDC(self.mem_dc);
                self.mem_dc = HDC::default();
            }
            self.bits_ptr = std::ptr::null_mut();
            self.buf_w = 0;
            self.buf_h = 0;
        }
    }
}

impl Drop for GdiCachedCapturer {
    fn drop(&mut self) {
        self.cleanup();
    }
}

enum DxgiAcquireOutcome {
    Updated(f32, u32), // (avg_luma, copy_read_downsample_us)
    Unchanged,
    Unavailable,
}

struct DxgiCapturer {
    device: Option<ID3D11Device>,
    context: Option<ID3D11DeviceContext>,
    dupl: Option<IDXGIOutputDuplication>,
    output_rect: RECT,
    staging: Option<ID3D11Texture2D>,
    staging_w: u32,
    staging_h: u32,
    has_initial_frame: bool,
    last_copy_roi: (u32, u32, u32, u32),
    last_retry_at: Option<Instant>,
    consecutive_failures: u32,
}

impl DxgiCapturer {
    fn new() -> Self {
        Self {
            device: None,
            context: None,
            dupl: None,
            output_rect: RECT::default(),
            staging: None,
            staging_w: 0,
            staging_h: 0,
            has_initial_frame: false,
            last_copy_roi: (0, 0, 0, 0),
            last_retry_at: None,
            consecutive_failures: 0,
        }
    }

    fn reset_duplication(&mut self) {
        self.dupl = None;
        self.has_initial_frame = false;
        DXGI_ACTIVE.store(false, Ordering::SeqCst);
    }

    fn ensure_duplication(&mut self, mon: RECT) -> bool {
        if self.dupl.is_some()
            && self.output_rect.left == mon.left
            && self.output_rect.top == mon.top
            && self.output_rect.right == mon.right
            && self.output_rect.bottom == mon.bottom
        {
            return true;
        }
        if self.output_rect != mon {
            self.consecutive_failures = 0;
            self.last_retry_at = None;
        }
        let backoff_ms = compute_dxgi_retry_backoff_ms(self.consecutive_failures);
        if backoff_ms > 0 {
            if let Some(t) = self.last_retry_at {
                if t.elapsed() < Duration::from_millis(backoff_ms) {
                    return false;
                }
            }
        }
        self.last_retry_at = Some(Instant::now());
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
        self.reset_duplication();
        self.staging = None;
        self.staging_w = 0;
        self.staging_h = 0;

        unsafe {
            self.device = None;
            self.context = None;

            let factory: IDXGIFactory1 = match CreateDXGIFactory1() {
                Ok(f) => f,
                Err(e) => {
                    set_last_dxgi_err(format!("CreateDXGIFactory1: {:?}", e));
                    return false;
                }
            };

            let mut matched: Option<(IDXGIAdapter, IDXGIOutput, DXGI_OUTPUT_DESC)> = None;
            let mut a_idx = 0u32;
            while let Ok(adapter1) = factory.EnumAdapters1(a_idx) {
                a_idx += 1;
                let mut o_idx = 0u32;
                while let Ok(out) = adapter1.EnumOutputs(o_idx) {
                    o_idx += 1;
                    let Ok(desc) = out.GetDesc() else {
                        continue;
                    };
                    if desc.AttachedToDesktop.as_bool()
                        && desc.DesktopCoordinates.left == mon.left
                        && desc.DesktopCoordinates.top == mon.top
                        && desc.DesktopCoordinates.right == mon.right
                        && desc.DesktopCoordinates.bottom == mon.bottom
                    {
                        if let Ok(adapter) = adapter1.cast::<IDXGIAdapter>() {
                            matched = Some((adapter, out, desc));
                            break;
                        }
                    }
                }
                if matched.is_some() {
                    break;
                }
            }

            let Some((adapter, output, desc)) = matched else {
                set_last_dxgi_err(format!(
                    "no_matching_output mon=({},{},{},{})",
                    mon.left, mon.top, mon.right, mon.bottom
                ));
                return false;
            };

            let mut dev = None;
            let mut ctx = None;
            let dev_res = D3D11CreateDevice(
                Some(&adapter),
                D3D_DRIVER_TYPE_UNKNOWN,
                None,
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                Some(&[D3D_FEATURE_LEVEL_11_0]),
                D3D11_SDK_VERSION,
                Some(&mut dev),
                None,
                Some(&mut ctx),
            );
            if let Err(e) = dev_res {
                // Retry generic hardware adapter fallback
                let _ = D3D11CreateDevice(
                    None,
                    D3D_DRIVER_TYPE_HARDWARE,
                    None,
                    D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                    Some(&[D3D_FEATURE_LEVEL_11_0]),
                    D3D11_SDK_VERSION,
                    Some(&mut dev),
                    None,
                    Some(&mut ctx),
                );
                if dev.is_none() {
                    set_last_dxgi_err(format!("D3D11CreateDevice: {:?}", e));
                    return false;
                }
            }
            let (Some(device), Some(context)) = (dev, ctx) else {
                return false;
            };
            let Ok(output1): Result<IDXGIOutput1, _> = output.cast() else {
                set_last_dxgi_err("cast_IDXGIOutput1_failed".into());
                return false;
            };
            let dupl = match output1.DuplicateOutput(&device) {
                Ok(d) => d,
                Err(e) => {
                    set_last_dxgi_err(format!("DuplicateOutput: {:?}", e));
                    return false;
                }
            };

            self.device = Some(device);
            self.context = Some(context);
            self.output_rect = desc.DesktopCoordinates;
            self.dupl = Some(dupl);
            self.consecutive_failures = 0;
            DXGI_ACTIVE.store(true, Ordering::SeqCst);
            set_last_dxgi_err("ok".into());
            true
        }
    }

    fn ensure_staging(&mut self, w: u32, h: u32) -> bool {
        if self.staging.is_some() && self.staging_w == w && self.staging_h == h {
            return true;
        }
        let Some(ref device) = self.device else {
            return false;
        };
        let desc = D3D11_TEXTURE2D_DESC {
            Width: w,
            Height: h,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_STAGING,
            BindFlags: 0,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            MiscFlags: 0,
        };
        let mut tex = None;
        unsafe {
            if device.CreateTexture2D(&desc, None, Some(&mut tex)).is_err() {
                return false;
            }
        }
        self.staging = tex;
        self.staging_w = w;
        self.staging_h = h;
        true
    }

    fn acquire_and_read(
        &mut self,
        mon: RECT,
        sx: i32,
        sy: i32,
        sw: i32,
        sh: i32,
        dst_w: i32,
        dst_h: i32,
        wait_ms: u32,
        rgba_out: &mut Vec<u8>,
    ) -> DxgiAcquireOutcome {
        if !self.ensure_duplication(mon) {
            return DxgiAcquireOutcome::Unavailable;
        }
        let out_w = (self.output_rect.right - self.output_rect.left).max(1);
        let out_h = (self.output_rect.bottom - self.output_rect.top).max(1);
        let lx = (sx - self.output_rect.left).clamp(0, out_w - 1) as u32;
        let ly = (sy - self.output_rect.top).clamp(0, out_h - 1) as u32;
        let lw = (sw.max(1).min(out_w - lx as i32)) as u32;
        let lh = (sh.max(1).min(out_h - ly as i32)) as u32;

        if !self.ensure_staging(lw, lh) {
            return DxgiAcquireOutcome::Unavailable;
        }

        let (Some(ref dupl), Some(ref ctx), Some(ref staging)) =
            (&self.dupl, &self.context, &self.staging)
        else {
            return DxgiAcquireOutcome::Unavailable;
        };

        let roi_tuple = (lx, ly, lw, lh);
        let roi_changed = roi_tuple != self.last_copy_roi;

        unsafe {
            let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
            let mut desktop_res = None;
            let acq_res = dupl.AcquireNextFrame(wait_ms, &mut info, &mut desktop_res);
            match acq_res {
                Err(e) if e.code() == DXGI_ERROR_WAIT_TIMEOUT => {
                    if self.has_initial_frame && !roi_changed {
                        return DxgiAcquireOutcome::Unchanged;
                    }
                    // ROI moved on a static screen: yield cleanly once initial frame exists or capture GDI
                    return DxgiAcquireOutcome::Unavailable;
                }
                Err(e) => {
                    set_last_dxgi_err(format!("AcquireNextFrame: {:?}", e));
                    self.reset_duplication();
                    return DxgiAcquireOutcome::Unavailable;
                }
                Ok(()) => {}
            }

            if self.has_initial_frame && !roi_changed && info.LastPresentTime == 0 {
                // Mouse-only update with no desktop frame presentation.
                let _ = dupl.ReleaseFrame();
                return DxgiAcquireOutcome::Unchanged;
            }

            let Some(res_iface) = desktop_res else {
                let _ = dupl.ReleaseFrame();
                return DxgiAcquireOutcome::Unavailable;
            };
            let Ok(tex): Result<ID3D11Texture2D, _> = res_iface.cast() else {
                let _ = dupl.ReleaseFrame();
                return DxgiAcquireOutcome::Unavailable;
            };

            let t_work = Instant::now();
            let src_box = D3D11_BOX {
                left: lx,
                top: ly,
                front: 0,
                right: lx + lw,
                bottom: ly + lh,
                back: 1,
            };
            ctx.CopySubresourceRegion(staging, 0, 0, 0, 0, &tex, 0, Some(&src_box));
            let _ = dupl.ReleaseFrame();

            let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
            if ctx
                .Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))
                .is_err()
            {
                return DxgiAcquireOutcome::Unavailable;
            }
            let avg_luma = downsample_bgra_to_rgba_and_luma(
                mapped.pData as *const u8,
                mapped.RowPitch as usize,
                lw as usize,
                lh as usize,
                dst_w as usize,
                dst_h as usize,
                rgba_out,
            );
            ctx.Unmap(staging, 0);

            self.has_initial_frame = true;
            self.last_copy_roi = roi_tuple;
            DxgiAcquireOutcome::Updated(avg_luma, t_work.elapsed().as_micros() as u32)
        }
    }
}

fn write_header(
    buf: &mut [u8],
    seq: u64,
    width: u32,
    height: u32,
    avg_luma: f32,
    capture_us: u32,
) {
    buf[0..8].copy_from_slice(&seq.to_le_bytes());
    buf[8..12].copy_from_slice(&width.to_le_bytes());
    buf[12..16].copy_from_slice(&height.to_le_bytes());
    buf[16..20].copy_from_slice(&avg_luma.to_bits().to_le_bytes());
    buf[20..24].copy_from_slice(&capture_us.to_le_bytes());
}

fn make_unchanged_packet(seq: u64, avg_luma: f32, capture_us: u32) -> Vec<u8> {
    let mut pkt = vec![0u8; HEADER_BYTES];
    write_header(&mut pkt, seq, 0, 0, avg_luma, capture_us);
    pkt
}

pub fn wake_worker() {
    if !WORKER_STARTED.load(Ordering::SeqCst) {
        return;
    }
    LAST_POLL_EPOCH_MS.store(now_epoch_ms(), Ordering::SeqCst);
    let (lock, cvar) = wake_pair();
    if let Ok(mut woken) = lock.lock() {
        *woken = true;
        cvar.notify_all();
    }
}

pub fn ensure_worker_started(hwnd: HWND) {
    let raw = hwnd.0 as isize;
    let now_ms = now_epoch_ms();
    TARGET_HWND_RAW.store(raw, Ordering::SeqCst);
    LAST_POLL_EPOCH_MS.store(now_ms, Ordering::SeqCst);
    ACTIVE_REQUESTED.store(true, Ordering::SeqCst);

    if raw != 0 {
        if let Ok(mut map) = target_slots().lock() {
            let entry = map.entry(raw).or_insert_with(|| TargetCaptureSlot::new(now_ms));
            entry.last_poll_ms = now_ms;
        }
    }

    if WORKER_STARTED.swap(true, Ordering::SeqCst) {
        if WORKER_PARKED.load(Ordering::SeqCst) {
            let (lock, cvar) = wake_pair();
            if let Ok(mut woken) = lock.lock() {
                *woken = true;
                cvar.notify_all();
            }
        }
        return;
    }

    let handle = std::thread::Builder::new()
        .name("backdrop-capture".to_string())
        .spawn(|| {
            worker_loop();
        })
        .ok();
    if let Ok(mut j) = worker_join().lock() {
        *j = handle;
    }
}

pub fn deactivate_target_hwnd(hwnd: HWND) {
    let raw = hwnd.0 as isize;
    if raw == 0 {
        return;
    }
    if let Ok(mut map) = target_slots().lock() {
        if let Some(slot) = map.get_mut(&raw) {
            slot.last_poll_ms = 0;
            slot.last_hash = 0;
            slot.latest = None;
        }
    }
}

pub fn signal_stop_worker() {
    ACTIVE_REQUESTED.store(false, Ordering::SeqCst);
    let (lock, cvar) = wake_pair();
    if let Ok(mut woken) = lock.lock() {
        *woken = true;
        cvar.notify_all();
    }
}

pub fn stop_worker() {
    signal_stop_worker();
    if WORKER_STARTED.load(Ordering::SeqCst) {
        if let Ok(mut j) = worker_join().lock() {
            if let Some(h) = j.take() {
                let _ = h.join();
            }
        }
        WORKER_STARTED.store(false, Ordering::SeqCst);
    }
}

fn worker_loop() {
    let mut dxgi_by_mon: HashMap<(i32, i32, i32, i32), DxgiCapturer> = HashMap::new();
    let mut gdi = GdiCachedCapturer::new();
    let mut rgba_scratch = Vec::<u8>::with_capacity(512 * 48 * 4);
    let mut multi_idle_cycles: u32 = 0;

    loop {
        if win32_shell::is_shutdown_in_progress() {
            break;
        }

        if POWER_SUSPENDED.load(Ordering::SeqCst) {
            for dxgi in dxgi_by_mon.values_mut() {
                dxgi.reset_duplication();
            }
            WORKER_PARKED.store(true, Ordering::SeqCst);
            let (lock, cvar) = wake_pair();
            if let Ok(mut woken) = lock.lock() {
                *woken = false;
                drop(cvar.wait_while(woken, |w| {
                    !*w && POWER_SUSPENDED.load(Ordering::SeqCst) && !win32_shell::is_shutdown_in_progress()
                }));
            }
            WORKER_PARKED.store(false, Ordering::SeqCst);
            continue;
        }

        if DXGI_RESET_REQUESTED.swap(false, Ordering::SeqCst) {
            for dxgi in dxgi_by_mon.values_mut() {
                dxgi.reset_duplication();
                dxgi.consecutive_failures = 0;
                dxgi.last_retry_at = None;
            }
        }

        let now_ms = now_epoch_ms();
        let active_targets: Vec<isize> = if ACTIVE_REQUESTED.load(Ordering::SeqCst) {
            target_slots()
                .lock()
                .ok()
                .map(|map| {
                    map.iter()
                        .filter_map(|(&raw, slot)| {
                            if raw == 0 {
                                return None;
                            }
                            let age_ms = now_ms.saturating_sub(slot.last_poll_ms);
                            if age_ms > POLL_INACTIVE_PARK_MS {
                                return None;
                            }
                            let h = HWND(raw as *mut c_void);
                            if unsafe { IsWindowVisible(h).as_bool() } {
                                Some(raw)
                            } else {
                                None
                            }
                        })
                        .collect()
                })
                .unwrap_or_default()
        } else {
            Vec::new()
        };

        if active_targets.is_empty() {
            WORKER_PARKED.store(true, Ordering::SeqCst);
            let (lock, cvar) = wake_pair();
            if let Ok(mut woken) = lock.lock() {
                *woken = false;
                drop(cvar.wait_while(woken, |w| {
                    !*w && !win32_shell::is_shutdown_in_progress()
                }));
            }
            WORKER_PARKED.store(false, Ordering::SeqCst);
            continue;
        }

        #[cfg(debug_assertions)]
        if let Some((frozen, rgba)) = win32_shell::get_debug_frozen_frame_if_active() {
            if let Ok(mut map) = target_slots().lock() {
                for &raw in &active_targets {
                    if let Some(slot) = map.get_mut(&raw) {
                        let h = fast_hash64(&rgba);
                        let roi = (-1, -1, frozen.width as i32, frozen.height as i32, true);
                        if h != slot.last_hash || roi != slot.last_roi || (frozen.width, frozen.height) != slot.last_dims {
                            let seq = slot.next_seq;
                            slot.next_seq += 1;
                            slot.last_hash = h;
                            slot.last_roi = roi;
                            slot.last_dims = (frozen.width, frozen.height);
                            let mut packet = vec![0u8; HEADER_BYTES + rgba.len()];
                            write_header(&mut packet, seq, frozen.width, frozen.height, frozen.avg_luma, frozen.capture_us as u32);
                            packet[HEADER_BYTES..].copy_from_slice(&rgba);
                            slot.latest = Some(LatestBinaryFrame {
                                seq,
                                avg_luma: frozen.avg_luma,
                                capture_us: frozen.capture_us as u32,
                                packet,
                            });
                        }
                    }
                }
            }
            std::thread::sleep(Duration::from_millis(16));
            continue;
        }

        let multi_target = active_targets.len() > 1;
        let (base_dst_w, base_dst_h, phys_dock_h, is_top, exclude_cap) = win32_shell::get_backdrop_config();
        let mut any_updated = false;

        for &raw in &active_targets {
            if win32_shell::is_shutdown_in_progress() {
                break;
            }
            let hwnd = HWND(raw as *mut c_void);
            let mut wr = RECT::default();
            if unsafe { GetWindowRect(hwnd, &mut wr) }.is_err() || wr.right <= wr.left || wr.bottom <= wr.top {
                continue;
            }
            let mon = win32_shell::get_monitor_rect_for_hwnd(hwnd);
            let mon_key = (mon.left, mon.top, mon.right, mon.bottom);
            let is_preview = win32_shell::is_preview_hwnd(hwnd);
            let (dst_w, dst_h) = if is_preview {
                (256_i32, 128_i32)
            } else {
                (base_dst_w, base_dst_h)
            };
            let (sx, sy, sw, sh) = if is_preview {
                win32_shell::compute_preview_backdrop_capture_rect(wr, mon, exclude_cap)
            } else {
                win32_shell::compute_backdrop_capture_rect(wr, mon, phys_dock_h, is_top, exclude_cap)
            };
            let roi = (sx, sy, sw, sh, exclude_cap);

            let (prev_hash, prev_roi, prev_dims) = target_slots()
                .lock()
                .ok()
                .and_then(|m| m.get(&raw).map(|s| (s.last_hash, s.last_roi, s.last_dims)))
                .unwrap_or((0, (0, 0, 0, 0, true), (0, 0)));

            let dxgi = dxgi_by_mon.entry(mon_key).or_insert_with(DxgiCapturer::new);
            let wait_ms = if multi_target {
                if multi_idle_cycles > 0 || !dxgi.has_initial_frame {
                    0
                } else {
                    2
                }
            } else if dxgi.has_initial_frame {
                150
            } else {
                16
            };
            let dxgi_res = dxgi.acquire_and_read(
                mon,
                sx,
                sy,
                sw,
                sh,
                dst_w,
                dst_h,
                wait_ms,
                &mut rgba_scratch,
            );

            let (avg_luma, capture_us) = match dxgi_res {
                DxgiAcquireOutcome::Updated(luma, work_us) => (luma, work_us),
                DxgiAcquireOutcome::Unchanged => {
                    if roi == prev_roi && prev_hash != 0 {
                        continue;
                    }
                    let t_gdi = Instant::now();
                    let Some(luma) = gdi.capture_into(sx, sy, sw, sh, dst_w, dst_h, &mut rgba_scratch) else {
                        continue;
                    };
                    (luma, t_gdi.elapsed().as_micros() as u32)
                }
                DxgiAcquireOutcome::Unavailable => {
                    let t_gdi = Instant::now();
                    let res = gdi.capture_into(sx, sy, sw, sh, dst_w, dst_h, &mut rgba_scratch);
                    let work_us = t_gdi.elapsed().as_micros() as u32;
                    let elapsed = t_gdi.elapsed();
                    let target_interval = Duration::from_millis(GDI_FALLBACK_INTERVAL_MS);
                    if elapsed < target_interval && !multi_target {
                        std::thread::sleep(target_interval - elapsed);
                    }
                    let Some(luma) = res else {
                        continue;
                    };
                    (luma, work_us)
                }
            };

            let new_hash = fast_hash64(&rgba_scratch);
            let dims = (dst_w as u32, dst_h as u32);
            if new_hash == prev_hash && dims == prev_dims && roi == prev_roi {
                continue;
            }
            any_updated = true;

            if let Ok(mut map) = target_slots().lock() {
                if let Some(slot) = map.get_mut(&raw) {
                    let seq = slot.next_seq;
                    slot.next_seq += 1;
                    slot.last_hash = new_hash;
                    slot.last_dims = dims;
                    slot.last_roi = roi;
                    let mut packet = vec![0u8; HEADER_BYTES + rgba_scratch.len()];
                    write_header(&mut packet, seq, dims.0, dims.1, avg_luma, capture_us);
                    packet[HEADER_BYTES..].copy_from_slice(&rgba_scratch);
                    slot.latest = Some(LatestBinaryFrame {
                        seq,
                        avg_luma,
                        capture_us,
                        packet,
                    });
                }
            }
        }
        if multi_target {
            if any_updated {
                multi_idle_cycles = 0;
            } else {
                multi_idle_cycles = multi_idle_cycles.saturating_add(1);
            }
            std::thread::sleep(Duration::from_millis(compute_multi_target_sleep_ms(
                any_updated,
                multi_idle_cycles,
            )));
        } else {
            multi_idle_cycles = 0;
        }
    }
}

/// Lock-free / instant cache read for `async fn get_backdrop_binary`.
/// Returns `None` only before the very first frame is captured so the caller can run initial sync capture.
pub fn try_get_cached_binary_packet(hwnd: HWND, last_seq: u64) -> Option<Vec<u8>> {
    ensure_worker_started(hwnd);
    let raw = hwnd.0 as isize;
    if let Ok(map) = target_slots().lock() {
        if let Some(slot) = map.get(&raw) {
            if let Some(ref f) = slot.latest {
                if f.seq == last_seq {
                    return Some(make_unchanged_packet(f.seq, f.avg_luma, f.capture_us));
                }
                return Some(f.packet.clone());
            }
        }
    }
    None
}

/// Non-blocking latest-frame-wins binary getter called per WebView2 vsync (requestAnimationFrame).
/// Returns ONLY 24 bytes when `seq === last_seq` (desktop pixels unchanged),
/// or `[24-byte header + raw RGBA]` whenever a newer frame is ready.
pub fn get_backdrop_binary_packet(hwnd: HWND, last_seq: u64) -> Vec<u8> {
    if POWER_SUSPENDED.load(Ordering::SeqCst) {
        return make_unchanged_packet(last_seq, 0.25, 0);
    }
    ensure_worker_started(hwnd);
    let raw = hwnd.0 as isize;

    if let Ok(map) = target_slots().lock() {
        if let Some(slot) = map.get(&raw) {
            if let Some(ref f) = slot.latest {
                if f.seq == last_seq {
                    return make_unchanged_packet(f.seq, f.avg_luma, f.capture_us);
                }
                return f.packet.clone();
            }
        }
    }

    // Very first call before the background thread publishes its initial frame:
    // perform one immediate cached GDI capture so frame 0 renders without delay.
    let (base_dst_w, base_dst_h, phys_dock_h, is_top, exclude_cap) = win32_shell::get_backdrop_config();
    let is_preview = win32_shell::is_preview_hwnd(hwnd);
    let (dst_w, dst_h) = if is_preview {
        (256_i32, 128_i32)
    } else {
        (base_dst_w, base_dst_h)
    };
    let mut wr = RECT::default();
    if unsafe { GetWindowRect(hwnd, &mut wr) }.is_ok() && wr.right > wr.left && wr.bottom > wr.top {
        let mon = win32_shell::get_monitor_rect_for_hwnd(hwnd);
        let (sx, sy, sw, sh) = if is_preview {
            win32_shell::compute_preview_backdrop_capture_rect(wr, mon, exclude_cap)
        } else {
            win32_shell::compute_backdrop_capture_rect(wr, mon, phys_dock_h, is_top, exclude_cap)
        };
        let t0 = Instant::now();
        let mut gdi = GdiCachedCapturer::new();
        let mut rgba = Vec::with_capacity((dst_w * dst_h * 4) as usize);
        if let Some(avg_luma) = gdi.capture_into(sx, sy, sw, sh, dst_w, dst_h, &mut rgba) {
            let cap_us = t0.elapsed().as_micros() as u32;
            let _ = fast_hash64(&rgba);
            let mut packet = vec![0u8; HEADER_BYTES + rgba.len()];
            write_header(&mut packet, 1, dst_w as u32, dst_h as u32, avg_luma, cap_us);
            packet[HEADER_BYTES..].copy_from_slice(&rgba);
            if let Ok(mut map) = target_slots().lock() {
                if let Some(slot) = map.get_mut(&raw) {
                    if slot.latest.is_none() {
                        slot.latest = Some(LatestBinaryFrame {
                            seq: 1,
                            avg_luma,
                            capture_us: cap_us,
                            packet: packet.clone(),
                        });
                    }
                }
            }
            return packet;
        }
    }

    make_unchanged_packet(0, 0.25, 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn downsample_converts_bgra_to_rgba_with_bilinear_smoothing_and_luma() {
        // 4x2 BGRA source: left half blue (B=255,G=0,R=0), right half red (B=0,G=0,R=255)
        let mut src = Vec::with_capacity(4 * 2 * 4);
        for _y in 0..2 {
            src.extend_from_slice(&[255, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255, 0, 0, 255, 255]);
        }
        let mut dst = Vec::new();
        let luma = downsample_bgra_to_rgba_and_luma(src.as_ptr(), 16, 4, 2, 2, 2, &mut dst);
        assert_eq!(dst.len(), 2 * 2 * 4);
        // Pixel (0,0) RGBA = red? No, x=0 samples src x=0 (blue BGRA -> RGBA [0,0,255,255])
        assert_eq!(&dst[0..4], &[0, 0, 255, 255]);
        // Pixel (1,0) samples src x=3 (red BGRA -> RGBA [255,0,0,255])
        assert_eq!(&dst[4..8], &[255, 0, 0, 255]);
        assert!(luma > 0.05 && luma < 0.35, "unexpected luma: {luma}");
    }

    #[test]
    fn binary_packet_header_is_24_bytes_and_little_endian() {
        let mut pkt = vec![0u8; HEADER_BYTES + 16];
        write_header(&mut pkt, 0x0102_0304_0506_0708, 512, 48, 0.5, 420);
        assert_eq!(u64::from_le_bytes(pkt[0..8].try_into().unwrap()), 0x0102_0304_0506_0708);
        assert_eq!(u32::from_le_bytes(pkt[8..12].try_into().unwrap()), 512);
        assert_eq!(u32::from_le_bytes(pkt[12..16].try_into().unwrap()), 48);
        assert!((f32::from_le_bytes(pkt[16..20].try_into().unwrap()) - 0.5).abs() < 1e-6);
        assert_eq!(u32::from_le_bytes(pkt[20..24].try_into().unwrap()), 420);

        let unch = make_unchanged_packet(99, 0.25, 12);
        assert_eq!(unch.len(), HEADER_BYTES);
        assert_eq!(u32::from_le_bytes(unch[8..12].try_into().unwrap()), 0);
    }

    #[test]
    fn fast_hash64_detects_single_pixel_change() {
        let a = vec![128u8; 512 * 48 * 4];
        let mut b = a.clone();
        b[12345] = 129;
        assert_ne!(fast_hash64(&a), fast_hash64(&b));
    }

    #[test]
    fn dxgi_retry_backoff_is_bounded_and_gdi_interval_is_20_to_30hz() {
        assert_eq!(compute_dxgi_retry_backoff_ms(0), 0);
        assert_eq!(compute_dxgi_retry_backoff_ms(1), 500);
        assert_eq!(compute_dxgi_retry_backoff_ms(2), 1000);
        assert_eq!(compute_dxgi_retry_backoff_ms(3), 2000);
        assert_eq!(compute_dxgi_retry_backoff_ms(10), 4000);
        let gdi_hz = 1000.0 / (GDI_FALLBACK_INTERVAL_MS as f64);
        assert!((20.0..=30.0).contains(&gdi_hz), "unexpected GDI Hz: {gdi_hz}");
        assert_eq!(compute_multi_target_sleep_ms(true, 50), 4);
        assert_eq!(compute_multi_target_sleep_ms(false, 1), 16);
        assert_eq!(compute_multi_target_sleep_ms(false, 9), 80);
    }
}
