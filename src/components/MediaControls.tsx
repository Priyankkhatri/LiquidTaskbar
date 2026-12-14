import { invoke } from "@tauri-apps/api/core";
import { Play, SkipBack, SkipForward } from "lucide-react";

export function MediaControls() {
  return (
    <div className="tray-cluster media-cluster">
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("media_control", { action: "prev" }).catch(() => {})}
        title="Previous Track"
      >
        <SkipBack size={13} />
      </button>
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("media_control", { action: "play_pause" }).catch(() => {})}
        title="Play / Pause"
      >
        <Play size={13} />
      </button>
      <button
        type="button"
        className="tray-icon-btn"
        onClick={() => invoke("media_control", { action: "next" }).catch(() => {})}
        title="Next Track"
      >
        <SkipForward size={13} />
      </button>
    </div>
  );
}
