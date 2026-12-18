import type { MotionProfileName } from "./motion/MotionProfile";

export type DockMode = "floating" | "appbar";
export type DockEdge = "bottom" | "top";
export type BlurMode = "none" | "acrylic" | "blur";
export type GlassRendererMode = "canvas" | "webgl";
export type MotionProfile = MotionProfileName;
export type ThemePresetName = "Clear Glass" | "Smoked Glass" | "Ice Crystal" | "Pure Minimal";

export interface ThemeConfig {
  presetName: string;
  dockMode: DockMode;
  dockEdge: DockEdge;
  blurMode: BlurMode;
  motionProfile: MotionProfile;
  hideNativeTaskbar: boolean;
  hideOnFullscreen: boolean;
  autoHide: boolean;
  showMediaControls: boolean;
  showSystemStats: boolean;
  showTaskView: boolean;
  showDate: boolean;
  use24HourClock: boolean;
  excludeFromCapture: boolean;
  glassOpacity: number;
  tintColor: string;
  accentColor: string;
  borderOpacity: number;
  cornerRadius: number;
  dockHeight: number;
  marginBottom: number;
  magnification: number;
  springStiffness: number;
  springDamping: number;
  refractionStrength: number;
  weatherEnabled: boolean;
  weatherLocation: string;
  leftPillPinned: boolean;
  rightPillPinned: boolean;
}

export interface DockAppItem {
  id: string;
  title: string;
  processName: string;
  exePath?: string;
  hwnd?: number;
  isActive?: boolean;
  isPinned?: boolean;
  needsAttention?: boolean;
  iconDataUrl?: string;
}

export interface PinnedApp {
  processName: string;
  exePath: string;
  title: string;
  iconDataUrl?: string;
}

export interface PreviewWindowInfo {
  id: string;
  hwnd: number;
  effectiveHwnd: number;
  title: string;
  processName: string;
  exePath: string;
  isActive: boolean;
  isMinimized: boolean;
  monitorLeft: number;
  monitorTop: number;
  monitorRight: number;
  monitorBottom: number;
  sourceWidth: number;
  sourceHeight: number;
  iconDataUrl?: string;
}

export interface PreviewSlotSpec {
  hwnd: number;
  x: number;
  y: number;
  width: number;
  height: number;
  radius: number;
  opacity?: number;
}

export interface PreviewThemeConfig {
  refractionStrength: number;
  glassOpacity: number;
  cornerRadius: number;
  dockMode: DockMode;
  blurMode: BlurMode;
}

export interface PreviewSessionPayload {
  open: boolean;
  exiting?: boolean;
  requestId: number;
  appTitle: string;
  processName: string;
  iconDataUrl?: string;
  windows: PreviewWindowInfo[];
  motionProfile: MotionProfile;
  reducedMotion: boolean;
  isLightBackdrop: boolean;
  isTopEdge: boolean;
  originX?: number;
  switchDirection?: -1 | 0 | 1;
  appSwitchKey?: string;
  theme?: PreviewThemeConfig;
}

export interface PreviewDiagnostics {
  hostHwnd: number;
  hostCreations: number;
  activeThumbnails: number;
  registrationsTotal: number;
  unregistrationsTotal: number;
  activeSources: number[];
}

export const THEME_PRESETS: Record<string, Partial<ThemeConfig>> = {
  "Clear Glass": {
    presetName: "Clear Glass",
    blurMode: "acrylic",
    motionProfile: "expressive",
    glassOpacity: 0.02,
    tintColor: "#ffffff",
    accentColor: "#ffffff",
    borderOpacity: 0.14,
    cornerRadius: 30,
    magnification: 1.20,
    springStiffness: 420,
    springDamping: 38,
    refractionStrength: 6,
  },
  "Smoked Glass": {
    presetName: "Smoked Glass",
    blurMode: "none",
    motionProfile: "balanced",
    glassOpacity: 0.24,
    tintColor: "#0a0d12",
    accentColor: "#e2e8f0",
    borderOpacity: 0.14,
    cornerRadius: 28,
    magnification: 1.14,
    springStiffness: 420,
    springDamping: 38,
    refractionStrength: 4,
  },
  "Ice Crystal": {
    presetName: "Ice Crystal",
    blurMode: "none",
    motionProfile: "expressive",
    glassOpacity: 0.16,
    tintColor: "#f8fafc",
    accentColor: "#ffffff",
    borderOpacity: 0.24,
    cornerRadius: 30,
    magnification: 1.18,
    springStiffness: 420,
    springDamping: 38,
    refractionStrength: 7,
  },
  "Pure Minimal": {
    presetName: "Pure Minimal",
    blurMode: "none",
    motionProfile: "subtle",
    glassOpacity: 0.12,
    tintColor: "#14161a",
    accentColor: "#f4f4f5",
    borderOpacity: 0.12,
    cornerRadius: 18,
    magnification: 1.08,
    springStiffness: 440,
    springDamping: 40,
    refractionStrength: 0,
  },
};

export const PRESET_NAMES = Object.keys(THEME_PRESETS) as ThemePresetName[];

export const DEFAULT_THEME: ThemeConfig = {
  presetName: "Clear Glass",
  dockMode: "floating",
  dockEdge: "bottom",
  blurMode: "acrylic",
  motionProfile: "expressive",
  hideNativeTaskbar: true,
  hideOnFullscreen: true,
  autoHide: false,
  showMediaControls: true,
  showSystemStats: false,
  showTaskView: true,
  showDate: true,
  use24HourClock: true,
  excludeFromCapture: false,
  glassOpacity: 0.02,
  tintColor: "#ffffff",
  accentColor: "#ffffff",
  borderOpacity: 0.14,
  cornerRadius: 30,
  dockHeight: 60,
  marginBottom: 10,
  magnification: 1.20,
  springStiffness: 420,
  springDamping: 38,
  refractionStrength: 6,
  weatherEnabled: false,
  weatherLocation: "",
  leftPillPinned: false,
  rightPillPinned: false,
};
