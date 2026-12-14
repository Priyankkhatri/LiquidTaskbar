use serde::Serialize;
use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
use windows::Win32::Media::Audio::{eMultimedia, eRender, IMMDeviceEnumerator, MMDeviceEnumerator};
use windows::Win32::NetworkManagement::IpHelper::{GetIfTable, MIB_IFTABLE};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CLSCTX_ALL, COINIT_MULTITHREADED,
};
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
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

fn read_volume() -> (u8, bool) {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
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
        if size == 0 {
            return false;
        }
        let mut buf = vec![0u8; size as usize];
        let ptr = buf.as_mut_ptr() as *mut MIB_IFTABLE;
        if GetIfTable(Some(ptr), &mut size, false) == 0 {
            let table = &*ptr;
            let rows = std::slice::from_raw_parts(table.table.as_ptr(), table.dwNumEntries as usize);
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

pub fn get_run_at_startup() -> bool {
    let output = std::process::Command::new("reg")
        .args([
            "query",
            r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
            "/v",
            "LiquidTaskbar",
        ])
        .output();
    matches!(output, Ok(o) if o.status.success())
}

pub fn set_run_at_startup(enable: bool) -> bool {
    if enable {
        let exe = std::env::current_exe()
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_else(|_| r"D:\LiquidTaskbar\src-tauri\target\release\liquid-taskbar.exe".to_string());
        let val = format!("\"{}\"", exe);
        let _ = std::process::Command::new("reg")
            .args([
                "add",
                r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                "/v",
                "LiquidTaskbar",
                "/t",
                "REG_SZ",
                "/d",
                &val,
                "/f",
            ])
            .output();
    } else {
        let _ = std::process::Command::new("reg")
            .args([
                "delete",
                r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                "/v",
                "LiquidTaskbar",
                "/f",
            ])
            .output();
    }
    get_run_at_startup()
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
}
