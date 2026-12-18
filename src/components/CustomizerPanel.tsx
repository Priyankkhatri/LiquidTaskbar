import { useState } from "react";
import { motion } from "framer-motion";
import { Check, Copy, RotateCcw, X } from "lucide-react";
import { BlurMode, DEFAULT_THEME, DockEdge, DockMode, GlassRendererMode, MotionProfile, THEME_PRESETS, ThemeConfig } from "../types";
import { MOTION_PROFILES } from "../motion/MotionProfile";
import { markUserBlurChoice } from "../utils/themeMigration";
import { TriadWeatherState } from "./triad/triadTypes";

interface Props {
  theme: ThemeConfig;
  runAtStartup: boolean;
  captureUs: number | null;
  reducedMotion?: boolean;
  rendererMode?: GlassRendererMode;
  weather?: TriadWeatherState & { refresh: () => void };
  onRendererModeChange?: (mode: GlassRendererMode) => void;
  onToggleStartup: (enable: boolean) => void;
  onChange: (patch: Partial<ThemeConfig>) => void;
  onClose: () => void;
}

export function CustomizerPanel({
  theme,
  runAtStartup,
  captureUs,
  reducedMotion = false,
  rendererMode,
  weather,
  onRendererModeChange,
  onToggleStartup,
  onChange,
  onClose,
}: Props) {
  const [copied, setCopied] = useState(false);
  const [cityDraft, setCityDraft] = useState(theme.weatherLocation);

  const handleCopyTheme = () => {
    navigator.clipboard?.writeText(JSON.stringify(theme, null, 2)).then(() => {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    }).catch(() => {});
  };

  return (
    <motion.div
      className="customizer-drawer"
      initial={{ opacity: 0, y: 18, scale: 0.96 }}
      animate={{ opacity: 1, y: 0, scale: 1 }}
      exit={{ opacity: 0, y: 16, scale: 0.96 }}
      transition={{ type: "spring", stiffness: 420, damping: 30 }}
    >
      <div className="customizer-header">
        <div>
          <div className="customizer-title">Liquid Glass Studio</div>
          <div className="customizer-sub">
            Live theme, Win32 shell & spring physics
            {captureUs !== null ? ` • Backdrop ${captureUs}µs` : ""}
          </div>
        </div>
        <div style={{ display: "flex", gap: 6 }}>
          <button
            type="button"
            className="icon-close-btn"
            onClick={handleCopyTheme}
            data-tooltip="Copy Theme JSON"
            aria-label="Copy Theme JSON"
          >
            {copied ? <Check size={13} /> : <Copy size={13} />}
          </button>
          <button
            type="button"
            className="icon-close-btn"
            onClick={() => onChange(DEFAULT_THEME)}
            data-tooltip="Reset to Defaults"
            aria-label="Reset to Defaults"
          >
            <RotateCcw size={13} />
          </button>
          <button type="button" className="icon-close-btn" onClick={onClose} data-tooltip="Close" aria-label="Close">
            <X size={15} />
          </button>
        </div>
      </div>

      <div className="preset-row">
        {Object.keys(THEME_PRESETS).map((name) => (
          <button
            key={name}
            type="button"
            className={`preset-chip ${theme.presetName === name ? "selected" : ""}`}
            onClick={() => onChange(THEME_PRESETS[name])}
          >
            {name}
          </button>
        ))}
      </div>

      <div className="customizer-grid">
        <label className="control-toggle">
          <span>Hide Windows Taskbar</span>
          <input
            type="checkbox"
            checked={theme.hideNativeTaskbar}
            onChange={(e) => onChange({ hideNativeTaskbar: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Hide in Fullscreen</span>
          <input
            type="checkbox"
            checked={theme.hideOnFullscreen}
            onChange={(e) => onChange({ hideOnFullscreen: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Auto-Hide Dock</span>
          <input
            type="checkbox"
            checked={theme.autoHide}
            onChange={(e) => onChange({ autoHide: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Media Controls</span>
          <input
            type="checkbox"
            checked={theme.showMediaControls}
            onChange={(e) => onChange({ showMediaControls: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Hide from Capture</span>
          <input
            type="checkbox"
            checked={theme.excludeFromCapture}
            onChange={(e) => onChange({ excludeFromCapture: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Start with Windows</span>
          <input
            type="checkbox"
            checked={runAtStartup}
            onChange={(e) => onToggleStartup(e.target.checked)}
          />
        </label>

        <label className="control-toggle">
          <span>RAM Usage Pill</span>
          <input
            type="checkbox"
            checked={theme.showSystemStats}
            onChange={(e) => onChange({ showSystemStats: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>24-Hour Clock</span>
          <input
            type="checkbox"
            checked={theme.use24HourClock}
            onChange={(e) => onChange({ use24HourClock: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Task View Button</span>
          <input
            type="checkbox"
            checked={theme.showTaskView}
            onChange={(e) => onChange({ showTaskView: e.target.checked })}
          />
        </label>

        <label className="control-toggle">
          <span>Show Date</span>
          <input
            type="checkbox"
            checked={theme.showDate}
            onChange={(e) => onChange({ showDate: e.target.checked })}
          />
        </label>

        <div className="control-row">
          <span>Dock Mode</span>
          <select
            value={theme.dockMode}
            onChange={(e) => onChange({ dockMode: e.target.value as DockMode })}
          >
            <option value="floating">Floating Pill</option>
            <option value="appbar">Docked AppBar</option>
          </select>
        </div>

        <div className="control-row">
          <span>Dock Edge</span>
          <select
            value={theme.dockEdge}
            onChange={(e) => onChange({ dockEdge: e.target.value as DockEdge })}
          >
            <option value="bottom">Bottom</option>
            <option value="top">Top</option>
          </select>
        </div>

        <div className="control-row">
          <span>
            Motion Profile{reducedMotion ? " (Reduced)" : ""}
          </span>
          <select
            value={theme.motionProfile}
            onChange={(e) => {
              const next = e.target.value as MotionProfile;
              onChange({
                motionProfile: next,
                magnification: MOTION_PROFILES[next].maxScale,
              });
            }}
          >
            <option value="subtle">Subtle (1.08x)</option>
            <option value="balanced">Balanced (1.14x)</option>
            <option value="expressive">Expressive (1.20x)</option>
          </select>
        </div>

        <div className="control-row">
          <span>Blur Mode</span>
          <select
            value={theme.blurMode}
            onChange={(e) => {
              markUserBlurChoice();
              onChange({ blurMode: e.target.value as BlurMode });
            }}
          >
            <option value="none">None (Sharp)</option>
            <option value="acrylic">Acrylic (Light Diffusion)</option>
            <option value="blur">Blur (Deep Diffusion)</option>
          </select>
        </div>

        {import.meta.env.DEV && rendererMode && onRendererModeChange && (
          <div className="control-row">
            <span>Renderer (Dev)</span>
            <select
              value={rendererMode}
              onChange={(e) => onRendererModeChange(e.target.value as GlassRendererMode)}
            >
              <option value="webgl">WebGL Shader</option>
              <option value="canvas">Canvas 2D LUT</option>
            </select>
          </div>
        )}

        <div className="control-row">
          <span>Tint & Accent</span>
          <div className="color-pair">
            <input
              type="color"
              value={theme.tintColor}
              onChange={(e) => onChange({ tintColor: e.target.value })}
              data-tooltip="Glass Tint"
              aria-label="Glass Tint"
            />
            <input
              type="color"
              value={theme.accentColor}
              onChange={(e) => onChange({ accentColor: e.target.value })}
              data-tooltip="Accent Glow"
              aria-label="Accent Glow"
            />
          </div>
        </div>

        <div className="control-row">
          <span>Dock Height ({theme.dockHeight}px)</span>
          <input
            type="range"
            min={52}
            max={76}
            step={2}
            value={theme.dockHeight}
            onChange={(e) => onChange({ dockHeight: parseInt(e.target.value, 10) })}
          />
        </div>

        <div className="control-row">
          <span>Bottom Gap ({theme.marginBottom}px)</span>
          <input
            type="range"
            min={0}
            max={28}
            step={1}
            value={theme.marginBottom}
            onChange={(e) => onChange({ marginBottom: parseInt(e.target.value, 10) })}
          />
        </div>

        <div className="control-row">
          <span>Glass Opacity ({Math.round(theme.glassOpacity * 100)}%)</span>
          <input
            type="range"
            min={0.05}
            max={0.75}
            step={0.01}
            value={theme.glassOpacity}
            onChange={(e) => onChange({ glassOpacity: parseFloat(e.target.value) })}
          />
        </div>

        <div className="control-row">
          <span>Magnification ({theme.magnification.toFixed(2)}x)</span>
          <input
            type="range"
            min={1.0}
            max={1.22}
            step={0.01}
            value={Math.min(1.22, theme.magnification)}
            onChange={(e) => onChange({ magnification: parseFloat(e.target.value) })}
          />
        </div>

        <div className="control-row">
          <span>Refraction ({theme.refractionStrength})</span>
          <input
            type="range"
            min={0}
            max={14}
            step={1}
            value={theme.refractionStrength}
            onChange={(e) => onChange({ refractionStrength: parseInt(e.target.value, 10) })}
          />
        </div>

        <div className="control-row">
          <span>Corner Radius ({theme.cornerRadius}px)</span>
          <input
            type="range"
            min={8}
            max={34}
            step={1}
            value={theme.cornerRadius}
            onChange={(e) => onChange({ cornerRadius: parseInt(e.target.value, 10) })}
          />
        </div>

        <div className="control-row">
          <span>Spring Stiffness ({theme.springStiffness})</span>
          <input
            type="range"
            min={180}
            max={700}
            step={10}
            value={theme.springStiffness}
            onChange={(e) => onChange({ springStiffness: parseInt(e.target.value, 10) })}
          />
        </div>

        <label className="toggle-chip">
          <input
            type="checkbox"
            checked={theme.leftPillPinned}
            onChange={(e) => onChange({ leftPillPinned: e.target.checked })}
          />
          <span>Pin Left Pill</span>
        </label>

        <label className="toggle-chip">
          <input
            type="checkbox"
            checked={theme.rightPillPinned}
            onChange={(e) => onChange({ rightPillPinned: e.target.checked })}
          />
          <span>Pin Right Pill</span>
        </label>

        <label className="toggle-chip">
          <input
            type="checkbox"
            checked={theme.weatherEnabled}
            onChange={(e) => onChange({ weatherEnabled: e.target.checked })}
          />
          <span>Triad Weather (Opt-In)</span>
        </label>

        {theme.weatherEnabled && (
          <div className="control-row">
            <span>City (Open-Meteo, manual only)</span>
            <div style={{ display: "flex", gap: 6, alignItems: "center" }}>
              <input
                type="text"
                placeholder="e.g. London, Mumbai"
                value={cityDraft}
                onChange={(e) => setCityDraft(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") {
                    onChange({ weatherLocation: cityDraft.trim() });
                  }
                }}
                style={{
                  flex: 1,
                  minWidth: 0,
                  borderRadius: 8,
                  border: "1px solid rgba(255,255,255,0.16)",
                  background: "rgba(255,255,255,0.08)",
                  color: "inherit",
                  padding: "4px 8px",
                  fontSize: 11,
                }}
              />
              <button
                type="button"
                className="preset-pill"
                onClick={() => onChange({ weatherLocation: cityDraft.trim() })}
              >
                Apply
              </button>
              {weather && (
                <button
                  type="button"
                  className="preset-pill"
                  onClick={weather.refresh}
                >
                  {weather.error ? "Retry" : "Refresh"}
                </button>
              )}
            </div>
            {weather && (
              <span style={{ fontSize: 10, opacity: 0.72 }}>
                {weather.loading
                  ? "Updating weather..."
                  : weather.error
                    ? `Error: ${weather.error}${weather.snapshot ? " (showing cached)" : ""}`
                    : weather.snapshot
                      ? `${weather.snapshot.resolvedName} • ${weather.snapshot.tempC}°C • Updated ${new Date(weather.snapshot.updatedAtMs).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })}`
                      : "Enter a city and click Apply"}
              </span>
            )}
          </div>
        )}
      </div>
    </motion.div>
  );
}
