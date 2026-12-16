import { invoke } from "@tauri-apps/api/core";
import { Play, SkipBack, SkipForward } from "lucide-react";

export function MediaControls() {
  return (
    <div className="tray-cluster media-cluster">
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("media_control", { action: "prev" }).catch(() => {})}
        data-tooltip="Previous Track"
        aria-label="Previous Track"
      >
        <SkipBack size={13} />
      </button>
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("media_control", { action: "play_pause" }).catch(() => {})}
        data-tooltip="Play / Pause"
        aria-label="Play / Pause"
      >
        <Play size={13} />
      </button>
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("media_control", { action: "next" }).catch(() => {})}
        data-tooltip="Next Track"
        aria-label="Next Track"
      >
        <SkipForward size={13} />
      </button>
    </div>
  );
}
