export type DockMode = "floating" | "appbar";
export type DockEdge = "bottom" | "top";
export type BlurMode = "none" | "acrylic" | "blur";
export type GlassRendererMode = "canvas" | "webgl";
export type ThemePresetName = "Clear Glass" | "Smoked Glass" | "Ice Crystal" | "Pure Minimal";

export interface ThemeConfig {
  presetName: string;
  dockMode: DockMode;
  dockEdge: DockEdge;
  blurMode: BlurMode;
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
}

export interface DockAppItem {
  id: string;
  title: string;
  processName: string;
  exePath?: string;
  hwnd?: number;
  isActive?: boolean;
  isPinned?: boolean;
  iconDataUrl?: string;
}

export interface PinnedApp {
  processName: string;
  exePath: string;
  title: string;
  iconDataUrl?: string;
}

export const THEME_PRESETS: Record<string, Partial<ThemeConfig>> = {
  "Clear Glass": {
    presetName: "Clear Glass",
    blurMode: "acrylic",
    glassOpacity: 0.02,
    tintColor: "#ffffff",
    accentColor: "#ffffff",
    borderOpacity: 0.14,
    cornerRadius: 30,
    magnification: 1.16,
    springStiffness: 420,
    springDamping: 38,
    refractionStrength: 6,
  },
  "Smoked Glass": {
    presetName: "Smoked Glass",
    blurMode: "none",
    glassOpacity: 0.24,
    tintColor: "#0a0d12",
    accentColor: "#e2e8f0",
    borderOpacity: 0.14,
    cornerRadius: 28,
    magnification: 1.12,
    springStiffness: 420,
    springDamping: 38,
    refractionStrength: 4,
  },
  "Ice Crystal": {
    presetName: "Ice Crystal",
    blurMode: "none",
    glassOpacity: 0.16,
    tintColor: "#f8fafc",
    accentColor: "#ffffff",
    borderOpacity: 0.24,
    cornerRadius: 30,
    magnification: 1.14,
    springStiffness: 420,
    springDamping: 38,
    refractionStrength: 7,
  },
  "Pure Minimal": {
    presetName: "Pure Minimal",
    blurMode: "none",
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
  magnification: 1.16,
  springStiffness: 420,
  springDamping: 38,
  refractionStrength: 6,
};
