export type TriadPillSide = "left" | "right";
export type TriadPillMode = "collapsed" | "expanded" | "hidden";
export type TriadRightPopoverKind = "volume" | "battery" | "clock" | null;
export type RightPillDropState =
  | "collapsed"
  | "hover-intent"
  | "expanding"
  | "expanded"
  | "collapsing";
export type LeftPillDropState = RightPillDropState;

export interface TriadWeatherSnapshot {
  locationQuery: string;
  resolvedName: string;
  tempC: number;
  feelsLikeC: number;
  humidity: number;
  windKmh: number;
  weatherCode: number;
  isDay: boolean;
  updatedAtMs: number;
  isStale: boolean;
}

export interface TriadWeatherState {
  enabled: boolean;
  location: string;
  snapshot: TriadWeatherSnapshot | null;
  loading: boolean;
  error: string | null;
}

export interface TriadNetworkStatus {
  connected: boolean;
  kind: "wifi" | "ethernet" | "none";
  ssid: string | null;
  signalPercent: number | null;
}

export interface TriadAudioStatus {
  available: boolean;
  volumePercent: number;
  isMuted: boolean;
}

export interface TriadBatteryStatus {
  hasBattery: boolean;
  percent: number;
  isCharging: boolean;
  acOnline: boolean;
  state: "charging" | "full" | "discharging" | "critical" | "unknown" | "unavailable";
}

export interface TriadNotificationStatus {
  canOpenCenter: boolean;
  unreadCount: number | null;
}

export interface TriadMediaState {
  hasSession: boolean;
  appId: string;
  title: string;
  artist: string;
  album: string;
  playbackStatus: "playing" | "paused" | "stopped" | "closed" | "changing" | "opened";
  canPlay: boolean;
  canPause: boolean;
  canPrevious: boolean;
  canNext: boolean;
  artworkDataUrl: string | null;
  positionMs: number;
  durationMs: number;
  hasTimeline: boolean;
  lastUpdatedEpochMs: number;
  sessionCount: number;
}

export interface TriadMediaPlaybackPayload {
  hasSession: boolean;
  playbackStatus: TriadMediaState["playbackStatus"];
  canPlay: boolean;
  canPause: boolean;
  canPrevious: boolean;
  canNext: boolean;
  sessionCount: number;
}

export interface TriadMediaTimelinePayload {
  positionMs: number;
  durationMs: number;
  hasTimeline: boolean;
  lastUpdatedEpochMs: number;
}

export interface TriadSystemStatus {
  network: TriadNetworkStatus;
  audio: TriadAudioStatus;
  battery: TriadBatteryStatus;
  notifications: TriadNotificationStatus;
}

export interface TriadCapsuleBounds {
  x: number;
  y: number;
  width: number;
  height: number;
  radius: number;
  visible: boolean;
}

export interface TriadLayoutGeometry {
  windowWidth: number;
  monitorLogicalWidth: number;
  gap: number;
  left: TriadCapsuleBounds;
  center: TriadCapsuleBounds;
  right: TriadCapsuleBounds;
  leftAvailableWidth: number;
  rightAvailableWidth: number;
  clampedLeft: boolean;
  clampedRight: boolean;
}

export interface TriadGeometryParams {
  monitorLogicalWidth: number;
  centerWidth: number;
  dockHeight: number;
  cornerRadius: number;
  isAppBar: boolean;
  leftExpandedWidth?: number;
  leftMode: TriadPillMode;
  rightMode: TriadPillMode;
}
