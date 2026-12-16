import { invoke } from "@tauri-apps/api/core";
import {
  BatteryCharging,
  BatteryFull,
  BatteryMedium,
  Volume2,
  VolumeX,
  Wifi,
  WifiOff,
} from "lucide-react";

export interface SystemStatus {
  batteryPercent: number;
  isCharging: boolean;
  hasBattery: boolean;
  volumePercent: number;
  isMuted: boolean;
  wifiConnected: boolean;
}

export interface MemoryMetrics {
  memoryLoadPercent: number;
  usedGb: number;
  totalGb: number;
}

interface Props {
  sys: SystemStatus;
  mem: MemoryMetrics | null;
  showSystemStats: boolean;
}

export function SystemTrayCluster({ sys, mem, showSystemStats }: Props) {
  const BatteryIcon = sys.isCharging
    ? BatteryCharging
    : sys.batteryPercent > 60
      ? BatteryFull
      : BatteryMedium;

  return (
    <div className="tray-cluster">
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("open_quick_settings").catch(() => {})}
        onContextMenu={(e) => {
          e.preventDefault();
          invoke("open_ms_settings", { page: "network-wifi" }).catch(() => {});
        }}
        data-tooltip={sys.wifiConnected ? "Click: Quick Settings | Right-click: Wi-Fi Settings" : "Disconnected"}
        aria-label={sys.wifiConnected ? "Click: Quick Settings | Right-click: Wi-Fi Settings" : "Disconnected"}
      >
        {sys.wifiConnected ? <Wifi size={15} /> : <WifiOff size={15} />}
      </button>

      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("toggle_mute").catch(() => {})}
        onWheel={(e) => {
          e.preventDefault();
          invoke("adjust_volume", { delta: e.deltaY < 0 ? 1 : -1 }).catch(() => {});
        }}
        data-tooltip={`Volume: ${sys.isMuted ? "Muted" : `${sys.volumePercent}%`} (Click to mute, scroll to adjust)`}
        aria-label={`Volume: ${sys.isMuted ? "Muted" : `${sys.volumePercent}%`} (Click to mute, scroll to adjust)`}
      >
        {sys.isMuted || sys.volumePercent === 0 ? <VolumeX size={15} /> : <Volume2 size={15} />}
      </button>

      {showSystemStats && mem && (
        <span
          className="tray-battery-btn"
          data-tooltip={`RAM: ${mem.usedGb.toFixed(1)} / ${mem.totalGb.toFixed(1)} GB`}
          aria-label={`RAM: ${mem.usedGb.toFixed(1)} / ${mem.totalGb.toFixed(1)} GB`}
        >
          {mem.memoryLoadPercent}% RAM
        </span>
      )}

      {sys.hasBattery && (
        <button
          type="button"
          className="tray-battery-btn"
          onClick={() => invoke("open_quick_settings").catch(() => {})}
          onContextMenu={(e) => {
            e.preventDefault();
            invoke("open_ms_settings", { page: "powersleep" }).catch(() => {});
          }}
          data-tooltip={`Battery: ${sys.batteryPercent}%${sys.isCharging ? " (Charging)" : ""} | Right-click: Power Settings`}
          aria-label={`Battery: ${sys.batteryPercent}%${sys.isCharging ? " (Charging)" : ""} | Right-click: Power Settings`}
        >
          <BatteryIcon size={15} className={sys.isCharging ? "battery-charging" : ""} />
          <span>{sys.batteryPercent}%</span>
        </button>
      )}
    </div>
  );
}
