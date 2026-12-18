use serde::Serialize;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Condvar, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::Duration;
use tauri::Emitter;
use windows::core::{implement, PCWSTR};
use windows::Win32::Foundation::{BOOL, HANDLE};
use windows::Win32::Media::Audio::Endpoints::{
    IAudioEndpointVolume, IAudioEndpointVolumeCallback, IAudioEndpointVolumeCallback_Impl,
};
use windows::Win32::Media::Audio::{
    eMultimedia, eRender, EDataFlow, ERole, IMMDeviceEnumerator, IMMNotificationClient,
    IMMNotificationClient_Impl, MMDeviceEnumerator, AUDIO_VOLUME_NOTIFICATION_DATA,
    DEVICE_STATE,
};
use windows::Win32::NetworkManagement::IpHelper::{
    CancelMibChangeNotify2, GetIfTable, NotifyIpInterfaceChange, MIB_IFROW, MIB_IFTABLE,
    MIB_IPINTERFACE_ROW, MIB_NOTIFICATION_TYPE,
};
use windows::Win32::NetworkManagement::WiFi::{
    wlan_interface_state_connected, wlan_intf_opcode_current_connection, WlanCloseHandle,
    WlanEnumInterfaces, WlanFreeMemory, WlanOpenHandle, WlanQueryInterface,
    WlanRegisterNotification, L2_NOTIFICATION_DATA, WLAN_CONNECTION_ATTRIBUTES,
    WLAN_INTERFACE_INFO_LIST, WLAN_NOTIFICATION_SOURCE_ACM, WLAN_NOTIFICATION_SOURCE_NONE,
};
use windows::Win32::Networking::WinSock::AF_UNSPEC;
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_MULTITHREADED,
};
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
use windows::Win32::UI::Shell::PropertiesSystem::PROPERTYKEY;

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadNetworkStatus {
    pub connected: bool,
    pub kind: String, // "wifi" | "ethernet" | "none"
    pub ssid: Option<String>,
    pub signal_percent: Option<u8>,
}

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadAudioStatus {
    pub available: bool,
    pub volume_percent: u8,
    pub is_muted: bool,
}

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadBatteryStatus {
    pub has_battery: bool,
    pub percent: u8,
    pub is_charging: bool,
    pub ac_online: bool,
    pub state: String, // "charging" | "full" | "discharging" | "critical" | "unknown" | "unavailable"
}

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadNotificationStatus {
    pub can_open_center: bool,
    pub unread_count: Option<u32>,
}

#[derive(Serialize, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TriadSystemStatus {
    pub network: TriadNetworkStatus,
    pub audio: TriadAudioStatus,
    pub battery: TriadBatteryStatus,
    pub notifications: TriadNotificationStatus,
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

pub fn classify_battery_state(ac_line: u8, battery_flag: u8, life_percent: u8) -> TriadBatteryStatus {
    let no_battery = (battery_flag & 128) != 0 || battery_flag == 255;
    if no_battery {
        return TriadBatteryStatus {
            has_battery: false,
            percent: 0,
            is_charging: false,
            ac_online: ac_line == 1,
            state: "unavailable".to_string(),
        };
    }
    let ac_online = ac_line == 1;
    let percent = if life_percent <= 100 { life_percent } else { 0 };
    let is_charging = (battery_flag & 8) != 0 || (ac_online && percent < 99);
    let is_critical = (battery_flag & 4) != 0;
    let state = if is_critical && !is_charging {
        "critical"
    } else if is_charging {
        "charging"
    } else if ac_online && percent >= 99 {
        "full"
    } else if ac_line == 0 {
        "discharging"
    } else {
        "unknown"
    };
    TriadBatteryStatus {
        has_battery: true,
        percent,
        is_charging,
        ac_online,
        state: state.to_string(),
    }
}

pub fn read_triad_battery() -> TriadBatteryStatus {
    unsafe {
        let mut sps = SYSTEM_POWER_STATUS::default();
        if GetSystemPowerStatus(&mut sps).is_ok() {
            return classify_battery_state(sps.ACLineStatus, sps.BatteryFlag, sps.BatteryLifePercent);
        }
    }
    TriadBatteryStatus {
        has_battery: false,
        percent: 0,
        is_charging: false,
        ac_online: false,
        state: "unavailable".to_string(),
    }
}

pub fn read_triad_audio() -> TriadAudioStatus {
    unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        let _com = ComGuard {
            should_uninit: hr.is_ok(),
        };
        if let Ok(enumerator) =
            CoCreateInstance::<_, IMMDeviceEnumerator>(&MMDeviceEnumerator, None, CLSCTX_ALL)
        {
            if let Ok(device) = enumerator.GetDefaultAudioEndpoint(eRender, eMultimedia) {
                if let Ok(ep) = device.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) {
                    let muted = ep.GetMute().map(|b| b.as_bool()).unwrap_or(false);
                    let scalar = ep.GetMasterVolumeLevelScalar().unwrap_or(1.0);
                    return TriadAudioStatus {
                        available: true,
                        volume_percent: (scalar * 100.0).round().clamp(0.0, 100.0) as u8,
                        is_muted: muted,
                    };
                }
            }
        }
    }
    TriadAudioStatus {
        available: false,
        volume_percent: 0,
        is_muted: false,
    }
}

pub fn set_triad_volume(percent: u8) -> bool {
    let clamped = (percent.min(100) as f32) / 100.0;
    unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        let _com = ComGuard {
            should_uninit: hr.is_ok(),
        };
        if let Ok(enumerator) =
            CoCreateInstance::<_, IMMDeviceEnumerator>(&MMDeviceEnumerator, None, CLSCTX_ALL)
        {
            if let Ok(device) = enumerator.GetDefaultAudioEndpoint(eRender, eMultimedia) {
                if let Ok(ep) = device.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) {
                    return ep
                        .SetMasterVolumeLevelScalar(clamped, std::ptr::null())
                        .is_ok();
                }
            }
        }
    }
    false
}

pub fn set_triad_mute(muted: bool) -> bool {
    unsafe {
        let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
        let _com = ComGuard {
            should_uninit: hr.is_ok(),
        };
        if let Ok(enumerator) =
            CoCreateInstance::<_, IMMDeviceEnumerator>(&MMDeviceEnumerator, None, CLSCTX_ALL)
        {
            if let Ok(device) = enumerator.GetDefaultAudioEndpoint(eRender, eMultimedia) {
                if let Ok(ep) = device.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) {
                    return ep.SetMute(muted, std::ptr::null()).is_ok();
                }
            }
        }
    }
    false
}

fn read_wifi_from_wlan() -> Option<(String, u8)> {
    unsafe {
        let mut neg_ver: u32 = 0;
        let mut handle = HANDLE::default();
        if WlanOpenHandle(2, None, &mut neg_ver, &mut handle) != 0 || handle.is_invalid() {
            return None;
        }
        let mut list_ptr: *mut WLAN_INTERFACE_INFO_LIST = std::ptr::null_mut();
        let mut result: Option<(String, u8)> = None;
        if WlanEnumInterfaces(handle, None, &mut list_ptr) == 0 && !list_ptr.is_null() {
            let list = &*list_ptr;
            let count = list.dwNumberOfItems as usize;
            let items = std::slice::from_raw_parts(list.InterfaceInfo.as_ptr(), count);
            for iface in items {
                if iface.isState == wlan_interface_state_connected {
                    let mut data_size: u32 = 0;
                    let mut data_ptr: *mut c_void = std::ptr::null_mut();
                    if WlanQueryInterface(
                        handle,
                        &iface.InterfaceGuid,
                        wlan_intf_opcode_current_connection,
                        None,
                        &mut data_size,
                        &mut data_ptr,
                        None,
                    ) == 0
                        && !data_ptr.is_null()
                    {
                        let attrs = &*(data_ptr as *const WLAN_CONNECTION_ATTRIBUTES);
                        let ssid_len = (attrs.wlanAssociationAttributes.dot11Ssid.uSSIDLength as usize)
                            .min(32);
                        let ssid = String::from_utf8_lossy(
                            &attrs.wlanAssociationAttributes.dot11Ssid.ucSSID[..ssid_len],
                        )
                        .trim_end_matches('\0')
                        .to_string();
                        let sig = attrs.wlanAssociationAttributes.wlanSignalQuality.min(100) as u8;
                        WlanFreeMemory(data_ptr);
                        result = Some((ssid, sig));
                        break;
                    }
                }
            }
            WlanFreeMemory(list_ptr as *const c_void);
        }
        let _ = WlanCloseHandle(handle, None);
        result
    }
}

fn read_if_table_kinds() -> (bool, bool) {
    let mut has_eth = false;
    let mut has_wifi = false;
    unsafe {
        let mut size: u32 = 0;
        let _ = GetIfTable(None, &mut size, false);
        if (size as usize) < std::mem::size_of::<u32>() {
            return (false, false);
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
                if row.dwOperStatus.0 == 5 {
                    if row.dwType == 6 {
                        has_eth = true;
                    } else if row.dwType == 71 {
                        has_wifi = true;
                    }
                }
            }
        }
    }
    (has_eth, has_wifi)
}

pub fn read_triad_network() -> TriadNetworkStatus {
    if let Some((ssid, sig)) = read_wifi_from_wlan() {
        return TriadNetworkStatus {
            connected: true,
            kind: "wifi".to_string(),
            ssid: if ssid.is_empty() { None } else { Some(ssid) },
            signal_percent: Some(sig),
        };
    }
    let (has_eth, has_wifi) = read_if_table_kinds();
    if has_eth {
        return TriadNetworkStatus {
            connected: true,
            kind: "ethernet".to_string(),
            ssid: None,
            signal_percent: None,
        };
    }
    if has_wifi {
        return TriadNetworkStatus {
            connected: true,
            kind: "wifi".to_string(),
            ssid: None,
            signal_percent: None,
        };
    }
    TriadNetworkStatus {
        connected: false,
        kind: "none".to_string(),
        ssid: None,
        signal_percent: None,
    }
}

pub fn get_triad_system_status() -> TriadSystemStatus {
    TriadSystemStatus {
        network: read_triad_network(),
        audio: read_triad_audio(),
        battery: read_triad_battery(),
        notifications: TriadNotificationStatus {
            can_open_center: true,
            unread_count: None,
        },
    }
}

// ---------- Event-driven watcher ----------

static WATCHER_STARTED: AtomicBool = AtomicBool::new(false);
static WATCHER_STOP: AtomicBool = AtomicBool::new(false);
static WATCHER_REHOOK_AUDIO: AtomicBool = AtomicBool::new(false);
static WATCHER_WAKE: OnceLock<(Mutex<bool>, Condvar)> = OnceLock::new();
static WATCHER_HANDLE: OnceLock<Mutex<Option<JoinHandle<()>>>> = OnceLock::new();

fn watcher_wake_pair() -> &'static (Mutex<bool>, Condvar) {
    WATCHER_WAKE.get_or_init(|| (Mutex::new(false), Condvar::new()))
}

pub fn wake_triad_system_watcher() {
    if !WATCHER_STARTED.load(Ordering::Acquire) {
        return;
    }
    let (lock, cvar) = watcher_wake_pair();
    if let Ok(mut dirty) = lock.lock() {
        *dirty = true;
        cvar.notify_all();
    }
}

#[implement(IAudioEndpointVolumeCallback)]
struct VolumeCallback;

impl IAudioEndpointVolumeCallback_Impl for VolumeCallback_Impl {
    fn OnNotify(&self, _pdata: *mut AUDIO_VOLUME_NOTIFICATION_DATA) -> windows::core::Result<()> {
        wake_triad_system_watcher();
        Ok(())
    }
}

#[implement(IMMNotificationClient)]
struct DeviceNotifyClient;

impl IMMNotificationClient_Impl for DeviceNotifyClient_Impl {
    fn OnDeviceStateChanged(&self, _pwstrdeviceid: &PCWSTR, _dwnewstate: DEVICE_STATE) -> windows::core::Result<()> {
        WATCHER_REHOOK_AUDIO.store(true, Ordering::Release);
        wake_triad_system_watcher();
        Ok(())
    }
    fn OnDeviceAdded(&self, _pwstrdeviceid: &PCWSTR) -> windows::core::Result<()> {
        Ok(())
    }
    fn OnDeviceRemoved(&self, _pwstrdeviceid: &PCWSTR) -> windows::core::Result<()> {
        WATCHER_REHOOK_AUDIO.store(true, Ordering::Release);
        wake_triad_system_watcher();
        Ok(())
    }
    fn OnDefaultDeviceChanged(
        &self,
        flow: EDataFlow,
        _role: ERole,
        _pwstrdefaultdeviceid: &PCWSTR,
    ) -> windows::core::Result<()> {
        if flow == eRender {
            WATCHER_REHOOK_AUDIO.store(true, Ordering::Release);
            wake_triad_system_watcher();
        }
        Ok(())
    }
    fn OnPropertyValueChanged(&self, _pwstrdeviceid: &PCWSTR, _key: &PROPERTYKEY) -> windows::core::Result<()> {
        Ok(())
    }
}

unsafe extern "system" fn wlan_notify_cb(_data: *mut L2_NOTIFICATION_DATA, _ctx: *mut c_void) {
    wake_triad_system_watcher();
}

unsafe extern "system" fn ip_iface_notify_cb(
    _ctx: *const c_void,
    _row: *const MIB_IPINTERFACE_ROW,
    _notification_type: MIB_NOTIFICATION_TYPE,
) {
    wake_triad_system_watcher();
}

pub fn start_triad_system_watcher(app: tauri::AppHandle) {
    if WATCHER_STARTED.swap(true, Ordering::AcqRel) {
        return;
    }
    WATCHER_STOP.store(false, Ordering::Release);
    let handle = std::thread::Builder::new()
        .name("triad-sys-watcher".into())
        .spawn(move || unsafe {
            let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
            let _com = ComGuard {
                should_uninit: hr.is_ok(),
            };

            let enumerator = CoCreateInstance::<_, IMMDeviceEnumerator>(
                &MMDeviceEnumerator,
                None,
                CLSCTX_ALL,
            )
            .ok();
            let dev_client: Option<IMMNotificationClient> = enumerator.as_ref().and_then(|e| {
                let c: IMMNotificationClient = DeviceNotifyClient.into();
                if e.RegisterEndpointNotificationCallback(&c).is_ok() {
                    Some(c)
                } else {
                    None
                }
            });

            let mut bound_ep: Option<IAudioEndpointVolume> = None;
            let mut vol_cb: Option<IAudioEndpointVolumeCallback> = None;
            let rehook_audio = |ep_slot: &mut Option<IAudioEndpointVolume>,
                                cb_slot: &mut Option<IAudioEndpointVolumeCallback>| {
                if let (Some(ep), Some(cb)) = (ep_slot.take(), cb_slot.take()) {
                    let _ = ep.UnregisterControlChangeNotify(&cb);
                }
                if let Some(ref e) = enumerator {
                    if let Ok(dev) = e.GetDefaultAudioEndpoint(eRender, eMultimedia) {
                        if let Ok(ep) = dev.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None) {
                            let cb: IAudioEndpointVolumeCallback = VolumeCallback.into();
                            if ep.RegisterControlChangeNotify(&cb).is_ok() {
                                *ep_slot = Some(ep);
                                *cb_slot = Some(cb);
                            }
                        }
                    }
                }
            };
            rehook_audio(&mut bound_ep, &mut vol_cb);

            let mut wlan_handle = HANDLE::default();
            let mut neg_ver: u32 = 0;
            let wlan_ok = WlanOpenHandle(2, None, &mut neg_ver, &mut wlan_handle) == 0
                && !wlan_handle.is_invalid()
                && WlanRegisterNotification(
                    wlan_handle,
                    WLAN_NOTIFICATION_SOURCE_ACM,
                    BOOL(1),
                    Some(wlan_notify_cb),
                    None,
                    None,
                    None,
                ) == 0;

            let mut ip_handle = HANDLE::default();
            let ip_ok = NotifyIpInterfaceChange(
                AF_UNSPEC,
                Some(ip_iface_notify_cb),
                None,
                false,
                &mut ip_handle,
            ) == windows::Win32::Foundation::WIN32_ERROR(0);

            let mut last_status = get_triad_system_status();
            let _ = app.emit("triad-system-status", &last_status);

            let (lock, cvar) = watcher_wake_pair();
            let fallback_wait = if wlan_ok && ip_ok {
                Duration::from_secs(30)
            } else {
                Duration::from_secs(10)
            };

            while !WATCHER_STOP.load(Ordering::Acquire) {
                {
                    if let Ok(mut dirty) = lock.lock() {
                        if !*dirty && !WATCHER_STOP.load(Ordering::Acquire) {
                            let (g, _) = cvar.wait_timeout(dirty, fallback_wait).unwrap();
                            dirty = g;
                        }
                        *dirty = false;
                    }
                }
                if WATCHER_STOP.load(Ordering::Acquire) {
                    break;
                }
                // Coalesce bursty OS notifications (e.g. volume drag or Wi-Fi handshake)
                std::thread::sleep(Duration::from_millis(28));
                if WATCHER_STOP.load(Ordering::Acquire) {
                    break;
                }
                if WATCHER_REHOOK_AUDIO.swap(false, Ordering::AcqRel) {
                    rehook_audio(&mut bound_ep, &mut vol_cb);
                }
                let next = get_triad_system_status();
                if next != last_status {
                    last_status = next.clone();
                    let _ = app.emit("triad-system-status", &next);
                }
            }

            if ip_ok && !ip_handle.is_invalid() {
                let _ = CancelMibChangeNotify2(ip_handle);
            }
            if !wlan_handle.is_invalid() {
                let _ = WlanRegisterNotification(
                    wlan_handle,
                    WLAN_NOTIFICATION_SOURCE_NONE,
                    BOOL(1),
                    None,
                    None,
                    None,
                    None,
                );
                let _ = WlanCloseHandle(wlan_handle, None);
            }
            if let (Some(ep), Some(cb)) = (bound_ep.take(), vol_cb.take()) {
                let _ = ep.UnregisterControlChangeNotify(&cb);
            }
            if let (Some(ref e), Some(ref c)) = (enumerator, dev_client) {
                let _ = e.UnregisterEndpointNotificationCallback(c);
            }
        });

    if let Ok(h) = handle {
        if let Ok(mut g) = WATCHER_HANDLE.get_or_init(|| Mutex::new(None)).lock() {
            *g = Some(h);
        }
    } else {
        WATCHER_STARTED.store(false, Ordering::Release);
    }
}

pub fn stop_triad_system_watcher() {
    WATCHER_STOP.store(true, Ordering::Release);
    wake_triad_system_watcher();
    if let Ok(mut g) = WATCHER_HANDLE.get_or_init(|| Mutex::new(None)).lock() {
        if let Some(h) = g.take() {
            let _ = h.join();
        }
    }
    WATCHER_STARTED.store(false, Ordering::Release);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn battery_classification_handles_all_hardware_states() {
        let no_bat = classify_battery_state(1, 128, 255);
        assert!(!no_bat.has_battery);
        assert_eq!(no_bat.state, "unavailable");

        let charging = classify_battery_state(1, 8, 64);
        assert!(charging.has_battery && charging.is_charging && charging.ac_online);
        assert_eq!(charging.state, "charging");

        let full = classify_battery_state(1, 1, 100);
        assert!(full.has_battery && !full.is_charging && full.ac_online);
        assert_eq!(full.state, "full");

        let discharging = classify_battery_state(0, 1, 52);
        assert!(discharging.has_battery && !discharging.is_charging && !discharging.ac_online);
        assert_eq!(discharging.state, "discharging");

        let critical = classify_battery_state(0, 4, 4);
        assert_eq!(critical.state, "critical");
    }

    #[test]
    fn triad_system_status_snapshot_is_valid() {
        let st = get_triad_system_status();
        assert!(st.audio.volume_percent <= 100);
        assert!(matches!(st.network.kind.as_str(), "wifi" | "ethernet" | "none"));
        assert!(st.notifications.can_open_center);
        assert!(st.notifications.unread_count.is_none());
    }
}
