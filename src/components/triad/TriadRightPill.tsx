import React, { useEffect, useMemo } from "react";
import { invoke } from "@tauri-apps/api/core";
import {
  BatteryCharging,
  BatteryFull,
  BatteryLow,
  BatteryMedium,
  BatteryWarning,
  Bell,
  Cable,
  Pin,
  PinOff,
  Volume1,
  Volume2,
  VolumeX,
  Wifi,
  WifiOff,
} from "lucide-react";
import { useSystemClock } from "../../hooks/useSystemClock";
import { TriadCapsuleBounds, TriadPillMode, TriadRightPopoverKind } from "./triadTypes";
import { useTriadSystemStatus } from "./useTriadSystemStatus";

interface TriadClockProps {
  use24HourClock: boolean;
  showDate: boolean;
  active: boolean;
  onTogglePopover: () => void;
}

const TriadClockDisplay = React.memo(function TriadClockDisplay({
  use24HourClock,
  showDate,
  active,
  onTogglePopover,
}: TriadClockProps) {
  const { timeText, dateText } = useSystemClock(use24HourClock);

  return (
    <button
      type="button"
      className={`triad-clock-btn ${active ? "is-active" : ""}`}
      onClick={onTogglePopover}
      onDoubleClick={() => invoke("open_ms_settings", { page: "dateandtime" }).catch(() => {})}
      data-tooltip="Click: Date & Time | Double-click: Date & Time Settings"
      aria-label="Date and Time"
      aria-expanded={active}
    >
      <span className="triad-clock-time">{timeText}</span>
      {showDate && <span className="triad-clock-date">{dateText}</span>}
    </button>
  );
});

const TriadClockPopoverContent = React.memo(function TriadClockPopoverContent({
  use24HourClock,
}: {
  use24HourClock: boolean;
}) {
  const { timeText, fullDateText } = useSystemClock(use24HourClock);
  return (
    <div className="triad-popover-inner">
      <div className="triad-popover-title">{timeText}</div>
      <div className="triad-popover-sub">{fullDateText}</div>
      <button
        type="button"
        className="triad-popover-link"
        onClick={() => invoke("open_ms_settings", { page: "dateandtime" }).catch(() => {})}
      >
        Date &amp; Time Settings
      </button>
    </div>
  );
});

interface TriadRightPillProps {
  bounds: TriadCapsuleBounds;
  windowWidth: number;
  mode: TriadPillMode;
  pinned: boolean;
  contentVisible: boolean;
  reducedMotion: boolean;
  isLightBackdrop: boolean;
  use24HourClock: boolean;
  showDate: boolean;
  isTopEdge: boolean;
  activePopover: TriadRightPopoverKind;
  pillElRef: React.MutableRefObject<HTMLDivElement | null>;
  onSyncBounds: (bounds: TriadCapsuleBounds) => void;
  onPointerEnter: () => void;
  onPointerLeave: () => void;
  onActivePopoverChange: (next: TriadRightPopoverKind) => void;
  onToggleExpand: () => void;
  onTogglePin: () => void;
}

export const TriadRightPill = React.memo(function TriadRightPill({
  bounds,
  windowWidth,
  mode,
  pinned,
  contentVisible,
  reducedMotion,
  isLightBackdrop,
  use24HourClock,
  showDate,
  isTopEdge,
  activePopover,
  pillElRef,
  onSyncBounds,
  onPointerEnter,
  onPointerLeave,
  onActivePopoverChange,
  onToggleExpand,
  onTogglePin,
}: TriadRightPillProps) {
  const { status, setVolume, setMuted } = useTriadSystemStatus(bounds.visible && mode !== "hidden");

  useEffect(() => {
    onSyncBounds(bounds);
  }, [bounds, onSyncBounds]);

  const popoverLeft = useMemo(() => {
    const popW = 216;
    const minLeft = Math.max(4, bounds.x);
    const maxLeft = Math.max(minLeft, windowWidth - popW - 4);
    return Math.min(maxLeft, Math.max(minLeft, bounds.x + bounds.width - popW));
  }, [bounds.x, bounds.width, windowWidth]);

  if (!bounds.visible || mode === "hidden") return null;
  const expanded = mode === "expanded";

  const togglePopover = (kind: Exclude<TriadRightPopoverKind, null>) => {
    onActivePopoverChange(activePopover === kind ? null : kind);
  };

  const NetworkIcon = !status.network.connected
    ? WifiOff
    : status.network.kind === "ethernet"
      ? Cable
      : Wifi;

  const networkTooltip = !status.network.connected
    ? "Network: Disconnected (Click: Quick Settings)"
    : status.network.kind === "wifi"
      ? `Wi-Fi: ${status.network.ssid ?? "Connected"}${status.network.signalPercent !== null ? ` (${status.network.signalPercent}%)` : ""} | Right-click: Wi-Fi Settings`
      : "Ethernet: Connected | Right-click: Network Settings";

  const VolumeIcon = !status.audio.available || status.audio.isMuted || status.audio.volumePercent === 0
    ? VolumeX
    : status.audio.volumePercent < 45
      ? Volume1
      : Volume2;

  const volumeTooltip = !status.audio.available
    ? "Audio: No output device"
    : `Volume: ${status.audio.isMuted ? "Muted" : `${status.audio.volumePercent}%`} (Click: Controls, Scroll: Adjust)`;

  const BatteryIcon = status.battery.isCharging
    ? BatteryCharging
    : status.battery.state === "critical"
      ? BatteryWarning
      : status.battery.percent >= 80
        ? BatteryFull
        : status.battery.percent >= 35
          ? BatteryMedium
          : BatteryLow;

  const batteryStateLabel =
    status.battery.state === "charging"
      ? "Charging"
      : status.battery.state === "full"
        ? "Fully Charged"
        : status.battery.state === "critical"
          ? "Critical Battery"
          : status.battery.state === "discharging"
            ? "On Battery"
            : "Power Connected";

  return (
    <>
      {expanded && activePopover && (
        <div
          className={`triad-right-popover ${isLightBackdrop ? "is-light-backdrop" : ""} ${isTopEdge ? "is-top-edge" : ""}`}
          style={{
            left: popoverLeft,
            width: 216,
            ...(isTopEdge ? { top: bounds.height + 8 } : { bottom: bounds.height + 8 }),
          }}
          role="dialog"
          aria-label="System quick control"
        >
          {activePopover === "volume" && (
            <div className="triad-popover-inner">
              <div className="triad-popover-row">
                <span className="triad-popover-title">Sound</span>
                <span className="triad-popover-value">
                  {!status.audio.available
                    ? "Unavailable"
                    : status.audio.isMuted
                      ? "Muted"
                      : `${status.audio.volumePercent}%`}
                </span>
              </div>
              <div className="triad-popover-row">
                <button
                  type="button"
                  className={`triad-sys-btn ${status.audio.isMuted ? "is-active" : ""}`}
                  disabled={!status.audio.available}
                  onClick={() => setMuted(!status.audio.isMuted)}
                  aria-label={status.audio.isMuted ? "Unmute" : "Mute"}
                >
                  <VolumeIcon size={14} />
                </button>
                <input
                  type="range"
                  min={0}
                  max={100}
                  disabled={!status.audio.available}
                  value={status.audio.isMuted ? 0 : status.audio.volumePercent}
                  onChange={(e) => {
                    const v = Number(e.target.value);
                    if (status.audio.isMuted && v > 0) setMuted(false);
                    setVolume(v);
                  }}
                  className="triad-volume-slider"
                  aria-label="Master Volume"
                />
              </div>
            </div>
          )}

          {activePopover === "battery" && status.battery.hasBattery && (
            <div className="triad-popover-inner">
              <div className="triad-popover-row">
                <span className="triad-popover-title">{batteryStateLabel}</span>
                <span className="triad-popover-value">{status.battery.percent}%</span>
              </div>
              <div className="triad-popover-sub">
                {status.battery.acOnline ? "AC Power Connected" : "Running on Battery"}
              </div>
              <button
                type="button"
                className="triad-popover-link"
                onClick={() => invoke("open_ms_settings", { page: "powersleep" }).catch(() => {})}
              >
                Power &amp; Battery Settings
              </button>
            </div>
          )}

          {activePopover === "clock" && (
            <TriadClockPopoverContent use24HourClock={use24HourClock} />
          )}
        </div>
      )}

      <div
        ref={pillElRef}
        className={`triad-side-pill triad-right-pill ${expanded ? "is-expanded" : "is-collapsed"} ${contentVisible ? "is-content-visible" : ""} ${reducedMotion ? "is-reduced-motion" : ""} ${isLightBackdrop ? "is-light-backdrop" : ""}`}
        style={{
          left: bounds.x,
          width: bounds.width,
          height: bounds.height,
          borderRadius: bounds.radius,
        }}
        onPointerEnter={onPointerEnter}
        onPointerLeave={onPointerLeave}
        role="region"
        aria-label="System and Control surface"
      >
        {!expanded ? (
          <button
            type="button"
            className="triad-pill-trigger"
            onClick={onToggleExpand}
            aria-expanded={false}
            aria-label="Expand System & Control surface"
            data-tooltip="System & Control (Hover or click to expand)"
          >
            <span className="triad-collapsed-dot" aria-hidden="true" />
          </button>
        ) : (
          <div className={`triad-right-controls ${contentVisible ? "is-revealed" : ""}`}>
            <button
              type="button"
              className="triad-sys-btn triad-stagger-item"
              style={{ ["--stagger-idx" as string]: 0 }}
              onClick={() => invoke("open_quick_settings").catch(() => {})}
              onContextMenu={(e) => {
                e.preventDefault();
                invoke("open_ms_settings", { page: "network-wifi" }).catch(() => {});
              }}
              data-tooltip={networkTooltip}
              aria-label={networkTooltip}
            >
              <NetworkIcon size={14} />
            </button>

            <button
              type="button"
              className={`triad-sys-btn triad-stagger-item ${activePopover === "volume" ? "is-active" : ""}`}
              style={{ ["--stagger-idx" as string]: 1 }}
              onClick={() => togglePopover("volume")}
              onAuxClick={(e) => {
                if (e.button === 1 && status.audio.available) setMuted(!status.audio.isMuted);
              }}
              onWheel={(e) => {
                if (!status.audio.available) return;
                e.preventDefault();
                const step = e.deltaY < 0 ? 5 : -5;
                setVolume(status.audio.volumePercent + step);
              }}
              data-tooltip={volumeTooltip}
              aria-label={volumeTooltip}
              aria-expanded={activePopover === "volume"}
            >
              <VolumeIcon size={14} />
            </button>

            {status.battery.hasBattery && (
              <button
                type="button"
                className={`triad-sys-battery triad-stagger-item ${activePopover === "battery" ? "is-active" : ""} ${status.battery.state === "critical" ? "is-critical" : ""}`}
                style={{ ["--stagger-idx" as string]: 2 }}
                onClick={() => togglePopover("battery")}
                data-tooltip={`Battery: ${status.battery.percent}% (${batteryStateLabel})`}
                aria-label={`Battery ${status.battery.percent}% ${batteryStateLabel}`}
                aria-expanded={activePopover === "battery"}
              >
                <BatteryIcon
                  size={14}
                  className={status.battery.isCharging ? "battery-charging" : ""}
                />
                <span>{status.battery.percent}%</span>
              </button>
            )}

            <div className="triad-stagger-item" style={{ ["--stagger-idx" as string]: 3 }}>
              <TriadClockDisplay
                use24HourClock={use24HourClock}
                showDate={showDate}
                active={activePopover === "clock"}
                onTogglePopover={() => togglePopover("clock")}
              />
            </div>

            <button
              type="button"
              className="triad-sys-btn triad-stagger-item"
              style={{ ["--stagger-idx" as string]: 4 }}
              onClick={() => invoke("open_notifications").catch(() => {})}
              data-tooltip="Notifications (Win+N)"
              aria-label="Open Notification Center"
            >
              <Bell size={14} />
            </button>

            <button
              type="button"
              className={`triad-pin-btn triad-stagger-item ${pinned ? "is-pinned" : ""}`}
              style={{ ["--stagger-idx" as string]: 4 }}
              onClick={onTogglePin}
              data-tooltip={pinned ? "Unpin Right Pill" : "Pin Right Pill"}
              aria-label={pinned ? "Unpin Right Pill" : "Pin Right Pill"}
              aria-pressed={pinned}
            >
              {pinned ? <PinOff size={12} /> : <Pin size={12} />}
            </button>
          </div>
        )}
      </div>
    </>
  );
});
