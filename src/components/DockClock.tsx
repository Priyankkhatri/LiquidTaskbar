import React from "react";
import { invoke } from "@tauri-apps/api/core";
import { useSystemClock } from "../hooks/useSystemClock";

interface DockClockProps {
  use24HourClock: boolean;
  showDate: boolean;
}

export const DockClock = React.memo(function DockClock({
  use24HourClock,
  showDate,
}: DockClockProps) {
  const { timeText, dateText } = useSystemClock(use24HourClock);

  return (
    <button
      type="button"
      className="dock-clock-btn"
      onClick={() => invoke("open_notifications").catch(() => {})}
      onDoubleClick={() => invoke("open_ms_settings", { page: "dateandtime" }).catch(() => {})}
      data-tooltip="Click: Notifications | Double-click: Date & Time Settings"
      aria-label="Click: Notifications | Double-click: Date & Time Settings"
    >
      <span className="clock-time">{timeText}</span>
      {showDate && <span className="clock-date">{dateText}</span>}
    </button>
  );
});
