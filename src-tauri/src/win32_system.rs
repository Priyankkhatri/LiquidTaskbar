use serde::Serialize;
use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS};
use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
use windows::Win32::Media::Audio::{eMultimedia, eRender, IMMDeviceEnumerator, MMDeviceEnumerator};
use windows::Win32::NetworkManagement::IpHelper::{GetIfTable, MIB_IFROW, MIB_IFTABLE};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_MULTITHREADED,
};
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
use windows::Win32::System::Registry::{
    RegCloseKey, RegCreateKeyExW, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW,
    HKEY, HKEY_CURRENT_USER, KEY_READ, KEY_SET_VALUE, REG_OPTION_NON_VOLATILE, REG_SZ,
    REG_VALUE_TYPE,
};
use windows::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, VIRTUAL_KEY, VK_A,
    VK_D, VK_LWIN, VK_MEDIA_NEXT_TRACK, VK_MEDIA_PLAY_PAUSE, VK_MEDIA_PREV_TRACK, VK_N, VK_S,
    VK_TAB, VK_VOLUME_DOWN, VK_VOLUME_MUTE, VK_VOLUME_UP,
};

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct SystemStatus {
    pub battery_percent: u8,
    pub is_charging: bool,
    pub has_battery: bool,
    pub volume_percent: u8,
    pub is_muted: bool,
    pub wifi_connected: bool,
}

fn read_battery() -> (u8, bool, bool) {
    unsafe {
        let mut sps = SYSTEM_POWER_STATUS::default();
        if GetSystemPowerStatus(&mut sps).is_ok() {
            let has_battery = (sps.BatteryFlag & 128) == 0;
            let pct = if sps.BatteryLifePercent <= 100 {
                sps.BatteryLifePercent
            } else {
                100
            };
            let charging = sps.ACLineStatus == 1 || (sps.BatteryFlag & 8) != 0;
            return (pct, charging, has_battery);
        }
    }
    (100, false, false)
}

struct ComGuard {
    should_uninit: bool,
}

impl Drop for ComGuard {
    fn drop(&mut self) {
        if self.should_uninit {
            unsafe {
                CoUninitialize();
            }
        }
    }
}

fn read_volume() -> (u8, bool) {
    unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        let _com_guard = ComGuard {
            should_uninit: hr.is_ok(),
        };
        if let Ok(enumerator) =
            CoCreateInstance::<_, IMMDeviceEnumerator>(&MMDeviceEnumerator, None, CLSCTX_ALL)
        {
            if let Ok(device) = enumerator.GetDefaultAudioEndpoint(eRender, eMultimedia) {
                if let Ok(ep) = device.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) {
                    let muted = ep.GetMute().map(|b| b.as_bool()).unwrap_or(false);
                    let scalar = ep.GetMasterVolumeLevelScalar().unwrap_or(1.0);
                    return ((scalar * 100.0).round().clamp(0.0, 100.0) as u8, muted);
                }
            }
        }
    }
    (100, false)
}

fn read_network_connected() -> bool {
    unsafe {
        let mut size: u32 = 0;
        let _ = GetIfTable(None, &mut size, false);
        if (size as usize) < std::mem::size_of::<u32>() {
            return false;
        }
        let mut buf = vec![0u8; size as usize];
        let ptr = buf.as_mut_ptr() as *mut MIB_IFTABLE;
        if GetIfTable(Some(ptr), &mut size, false) == 0 {
            let table = &*ptr;
            let row_offset = std::mem::size_of::<u32>();
            let max_rows = (size as usize).saturating_sub(row_offset) / std::mem::size_of::<MIB_IFROW>();
            let count = (table.dwNumEntries as usize).min(max_rows);
            let rows = std::slice::from_raw_parts(table.table.as_ptr(), count);
            for row in rows {
                // IF_TYPE_IEEE80211 = 71 (Wi-Fi), IF_TYPE_ETHERNET_CSMACD = 6 (Ethernet)
                if (row.dwType == 71 || row.dwType == 6) && row.dwOperStatus.0 == 5 {
                    return true;
                }
            }
        }
    }
    false
}

pub fn get_system_status() -> SystemStatus {
    let (battery_percent, is_charging, has_battery) = read_battery();
    let (volume_percent, is_muted) = read_volume();
    let wifi_connected = read_network_connected();
    SystemStatus {
        battery_percent,
        is_charging,
        has_battery,
        volume_percent,
        is_muted,
        wifi_connected,
    }
}

fn send_vk(vk: VIRTUAL_KEY) {
    unsafe {
        let inputs = [
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: vk,
                        ..Default::default()
                    },
                },
            },
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: vk,
                        dwFlags: KEYEVENTF_KEYUP,
                        ..Default::default()
                    },
                },
            },
        ];
        SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
    }
}

fn send_win_chord(vk: VIRTUAL_KEY) {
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
                        wVk: vk,
                        ..Default::default()
                    },
                },
            },
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: vk,
                        dwFlags: KEYEVENTF_KEYUP,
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

pub fn toggle_mute() {
    send_vk(VK_VOLUME_MUTE);
}

pub fn open_quick_settings() {
    send_win_chord(VK_A);
}

pub fn open_notifications() {
    send_win_chord(VK_N);
}

pub fn open_search() {
    send_win_chord(VK_S);
}

pub fn open_task_view() {
    send_win_chord(VK_TAB);
}

pub fn open_ms_settings(page: &str) {
    let uri = if page.is_empty() {
        "ms-settings:".to_string()
    } else {
        format!("ms-settings:{}", page)
    };
    let _ = std::process::Command::new("explorer").arg(uri).spawn();
}

pub fn show_desktop() {
    send_win_chord(VK_D);
}

pub fn media_action(action: &str) {
    let vk = match action {
        "prev" => VK_MEDIA_PREV_TRACK,
        "next" => VK_MEDIA_NEXT_TRACK,
        _ => VK_MEDIA_PLAY_PAUSE,
    };
    send_vk(vk);
}

pub fn adjust_volume(delta: i32) {
    if delta > 0 {
        send_vk(VK_VOLUME_UP);
    } else if delta < 0 {
        send_vk(VK_VOLUME_DOWN);
    }
}

struct RegKeyGuard(HKEY);

impl Drop for RegKeyGuard {
    fn drop(&mut self) {
        if !self.0.is_invalid() {
            unsafe {
                let _ = RegCloseKey(self.0);
            }
        }
    }
}

const RUN_SUBKEY: PCWSTR = w!(r"Software\Microsoft\Windows\CurrentVersion\Run");
const RUN_VALUE_NAME: PCWSTR = w!("LiquidTaskbar");

fn query_reg_sz_present(subkey: PCWSTR, value_name: PCWSTR) -> bool {
    unsafe {
        let mut hkey = HKEY::default();
        if RegOpenKeyExW(HKEY_CURRENT_USER, subkey, 0, KEY_READ, &mut hkey) != ERROR_SUCCESS {
            return false;
        }
        let _guard = RegKeyGuard(hkey);
        let mut reg_type = REG_VALUE_TYPE::default();
        let mut cb_data = 0u32;
        RegQueryValueExW(
            hkey,
            value_name,
            None,
            Some(&mut reg_type),
            None,
            Some(&mut cb_data),
        ) == ERROR_SUCCESS
            && reg_type == REG_SZ
            && cb_data > 2
    }
}

#[allow(dead_code)]
fn read_reg_sz_string(subkey: PCWSTR, value_name: PCWSTR) -> Option<String> {
    unsafe {
        let mut hkey = HKEY::default();
        if RegOpenKeyExW(HKEY_CURRENT_USER, subkey, 0, KEY_READ, &mut hkey) != ERROR_SUCCESS {
            return None;
        }
        let _guard = RegKeyGuard(hkey);
        let mut reg_type = REG_VALUE_TYPE::default();
        let mut cb_data = 0u32;
        if RegQueryValueExW(
            hkey,
            value_name,
            None,
            Some(&mut reg_type),
            None,
            Some(&mut cb_data),
        ) != ERROR_SUCCESS
            || reg_type != REG_SZ
            || cb_data < 2
        {
            return None;
        }
        let mut buf = vec![0u16; (cb_data as usize).div_ceil(2)];
        if RegQueryValueExW(
            hkey,
            value_name,
            None,
            Some(&mut reg_type),
            Some(buf.as_mut_ptr() as *mut u8),
            Some(&mut cb_data),
        ) != ERROR_SUCCESS
        {
            return None;
        }
        let len = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
        Some(String::from_utf16_lossy(&buf[..len]))
    }
}

fn write_or_delete_reg_sz(subkey: PCWSTR, value_name: PCWSTR, value: Option<&str>) -> bool {
    unsafe {
        if let Some(val) = value {
            let mut hkey = HKEY::default();
            let status = RegCreateKeyExW(
                HKEY_CURRENT_USER,
                subkey,
                0,
                None,
                REG_OPTION_NON_VOLATILE,
                KEY_SET_VALUE,
                None,
                &mut hkey,
                None,
            );
            if status != ERROR_SUCCESS {
                return false;
            }
            let _guard = RegKeyGuard(hkey);
            let wide: Vec<u16> = val.encode_utf16().chain(std::iter::once(0)).collect();
            let bytes = std::slice::from_raw_parts(wide.as_ptr() as *const u8, wide.len() * 2);
            RegSetValueExW(hkey, value_name, 0, REG_SZ, Some(bytes)) == ERROR_SUCCESS
        } else {
            let mut hkey = HKEY::default();
            let open_status = RegOpenKeyExW(HKEY_CURRENT_USER, subkey, 0, KEY_SET_VALUE, &mut hkey);
            if open_status == ERROR_FILE_NOT_FOUND {
                return true;
            }
            if open_status != ERROR_SUCCESS {
                return false;
            }
            let _guard = RegKeyGuard(hkey);
            let del_status = RegDeleteValueW(hkey, value_name);
            del_status == ERROR_SUCCESS || del_status == ERROR_FILE_NOT_FOUND
        }
    }
}

pub fn get_run_at_startup() -> bool {
    query_reg_sz_present(RUN_SUBKEY, RUN_VALUE_NAME)
}

pub fn set_run_at_startup(enable: bool) -> bool {
    if enable {
        let Ok(exe_path) = std::env::current_exe() else {
            return false;
        };
        let val = format!("\"{}\"", exe_path.to_string_lossy());
        if !write_or_delete_reg_sz(RUN_SUBKEY, RUN_VALUE_NAME, Some(&val)) {
            return false;
        }
    } else if !write_or_delete_reg_sz(RUN_SUBKEY, RUN_VALUE_NAME, None) {
        return false;
    }
    get_run_at_startup()
}

/// If the user has already opted into Windows startup, keep the Run entry
/// pointing at the current executable path across upgrades or relocations.
pub fn sync_run_at_startup_path_if_enabled() {
    if get_run_at_startup() {
        let _ = set_run_at_startup(true);
    }
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct MemoryMetrics {
    pub memory_load_percent: u32,
    pub used_gb: f32,
    pub total_gb: f32,
}

pub fn get_memory_metrics() -> MemoryMetrics {
    unsafe {
        let mut ms = MEMORYSTATUSEX {
            dwLength: std::mem::size_of::<MEMORYSTATUSEX>() as u32,
            ..Default::default()
        };
        if GlobalMemoryStatusEx(&mut ms).is_ok() {
            let total_gb = (ms.ullTotalPhys as f64 / 1_073_741_824.0) as f32;
            let avail_gb = (ms.ullAvailPhys as f64 / 1_073_741_824.0) as f32;
            return MemoryMetrics {
                memory_load_percent: ms.dwMemoryLoad,
                used_gb: (total_gb - avail_gb).max(0.0),
                total_gb,
            };
        }
    }
    MemoryMetrics {
        memory_load_percent: 0,
        used_gb: 0.0,
        total_gb: 0.0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn memory_metrics_are_valid() {
        let m = get_memory_metrics();
        assert!(m.total_gb > 0.0);
        assert!(m.memory_load_percent <= 100);
    }

    #[test]
    fn system_status_is_within_bounds() {
        let s = get_system_status();
        assert!(s.battery_percent <= 100);
        assert!(s.volume_percent <= 100);
    }

    #[test]
    fn repeated_system_status_polls_remain_balanced() {
        for _ in 0..50 {
            let s = get_system_status();
            assert!(s.volume_percent <= 100);
        }
    }

    #[test]
    fn native_registry_startup_round_trip() {
        let qa_subkey = w!(r"Software\LiquidTaskbarQA");
        let qa_val = w!("StartupRoundTripTest");
        let expected = format!("\"{}\"", std::env::current_exe().unwrap().to_string_lossy());
        assert!(write_or_delete_reg_sz(qa_subkey, qa_val, Some(&expected)));
        assert!(query_reg_sz_present(qa_subkey, qa_val));
        assert_eq!(read_reg_sz_string(qa_subkey, qa_val).as_deref(), Some(expected.as_str()));
        assert!(write_or_delete_reg_sz(qa_subkey, qa_val, None));
        assert!(!query_reg_sz_present(qa_subkey, qa_val));
        unsafe {
            let _ = windows::Win32::System::Registry::RegDeleteTreeW(HKEY_CURRENT_USER, qa_subkey);
        }
    }
}
