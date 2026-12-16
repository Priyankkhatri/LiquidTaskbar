import type { DockAppItem } from "../types";

export interface SystemStatusLike {
  batteryPercent: number;
  isCharging: boolean;
  hasBattery: boolean;
  volumePercent: number;
  isMuted: boolean;
  wifiConnected: boolean;
}

export interface MemoryMetricsLike {
  memoryLoadPercent: number;
  usedGb: number;
  totalGb: number;
}

export function areDockWindowsEqual(a: DockAppItem[], b: DockAppItem[]): boolean {
  if (a === b) return true;
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i += 1) {
    const x = a[i];
    const y = b[i];
    if (
      x.id !== y.id ||
      x.hwnd !== y.hwnd ||
      x.title !== y.title ||
      x.exePath !== y.exePath ||
      x.isActive !== y.isActive ||
      x.needsAttention !== y.needsAttention ||
      x.isPinned !== y.isPinned ||
      (x.iconDataUrl?.length ?? 0) !== (y.iconDataUrl?.length ?? 0)
    ) {
      return false;
    }
  }
  return true;
}

export function areSystemStatusesEqual(a: SystemStatusLike, b: SystemStatusLike): boolean {
  if (a === b) return true;
  return (
    a.batteryPercent === b.batteryPercent &&
    a.isCharging === b.isCharging &&
    a.hasBattery === b.hasBattery &&
    a.volumePercent === b.volumePercent &&
    a.isMuted === b.isMuted &&
    a.wifiConnected === b.wifiConnected
  );
}

export function areMemoryMetricsEqual(
  a: MemoryMetricsLike | null,
  b: MemoryMetricsLike,
): boolean {
  if (a === null) return false;
  if (a === b) return true;
  return (
    a.memoryLoadPercent === b.memoryLoadPercent &&
    Math.round(a.usedGb * 10) === Math.round(b.usedGb * 10) &&
    Math.round(a.totalGb * 10) === Math.round(b.totalGb * 10)
  );
}
