import { useCallback, useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { TriadSystemStatus } from "./triadTypes";

const DEFAULT_TRIAD_SYSTEM_STATUS: TriadSystemStatus = {
  network: { connected: false, kind: "none", ssid: null, signalPercent: null },
  audio: { available: true, volumePercent: 100, isMuted: false },
  battery: {
    hasBattery: false,
    percent: 0,
    isCharging: false,
    acOnline: false,
    state: "unavailable",
  },
  notifications: { canOpenCenter: true, unreadCount: null },
};

function isSameTriadStatus(a: TriadSystemStatus, b: TriadSystemStatus): boolean {
  return (
    a.network.connected === b.network.connected &&
    a.network.kind === b.network.kind &&
    a.network.ssid === b.network.ssid &&
    a.network.signalPercent === b.network.signalPercent &&
    a.audio.available === b.audio.available &&
    a.audio.volumePercent === b.audio.volumePercent &&
    a.audio.isMuted === b.audio.isMuted &&
    a.battery.hasBattery === b.battery.hasBattery &&
    a.battery.percent === b.battery.percent &&
    a.battery.isCharging === b.battery.isCharging &&
    a.battery.acOnline === b.battery.acOnline &&
    a.battery.state === b.battery.state &&
    a.notifications.canOpenCenter === b.notifications.canOpenCenter &&
    a.notifications.unreadCount === b.notifications.unreadCount
  );
}

export function useTriadSystemStatus(enabled: boolean) {
  const [status, setStatus] = useState<TriadSystemStatus>(DEFAULT_TRIAD_SYSTEM_STATUS);

  useEffect(() => {
    if (!enabled) return;
    let active = true;
    invoke<TriadSystemStatus>("get_triad_system_status")
      .then((next) => {
        if (active && next) {
          setStatus((prev) => (isSameTriadStatus(prev, next) ? prev : next));
        }
      })
      .catch(() => {});

    const unlistenPromise = listen<TriadSystemStatus>("triad-system-status", (ev) => {
      if (!active || !ev.payload) return;
      setStatus((prev) => (isSameTriadStatus(prev, ev.payload) ? prev : ev.payload));
    });

    return () => {
      active = false;
      unlistenPromise.then((u) => u()).catch(() => {});
    };
  }, [enabled]);

  const setVolume = useCallback((percent: number) => {
    const clamped = Math.max(0, Math.min(100, Math.round(percent)));
    setStatus((prev) => ({
      ...prev,
      audio: { ...prev.audio, volumePercent: clamped, isMuted: clamped === 0 ? true : prev.audio.isMuted },
    }));
    invoke<boolean>("set_triad_volume", { percent: clamped }).catch(() => {});
  }, []);

  const setMuted = useCallback((muted: boolean) => {
    setStatus((prev) => ({
      ...prev,
      audio: { ...prev.audio, isMuted: muted },
    }));
    invoke<boolean>("set_triad_mute", { muted }).catch(() => {});
  }, []);

  return { status, setVolume, setMuted };
}
