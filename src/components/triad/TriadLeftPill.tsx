import React, { useEffect, useMemo, useState } from "react";
import {
  Cloud,
  CloudFog,
  CloudLightning,
  CloudRain,
  CloudSnow,
  Moon,
  Music2,
  Pause,
  Pin,
  PinOff,
  Play,
  RefreshCw,
  SkipBack,
  SkipForward,
  Sun,
} from "lucide-react";
import { TriadCapsuleBounds, TriadPillMode, TriadWeatherState } from "./triadTypes";
import { useTriadMedia } from "./useTriadMedia";
import { describeWmoWeather } from "./useTriadWeather";

function WeatherConditionIcon({ code, isDay }: { code: number; isDay: boolean }) {
  if (code === 0) return isDay ? <Sun size={13} /> : <Moon size={13} />;
  if (code === 45 || code === 48) return <CloudFog size={13} />;
  if ((code >= 51 && code <= 67) || (code >= 80 && code <= 82)) return <CloudRain size={13} />;
  if ((code >= 71 && code <= 77) || (code >= 85 && code <= 86)) return <CloudSnow size={13} />;
  if (code >= 95) return <CloudLightning size={13} />;
  return <Cloud size={13} />;
}

interface TriadLeftPillProps {
  bounds: TriadCapsuleBounds;
  windowWidth: number;
  mode: TriadPillMode;
  pinned: boolean;
  contentVisible: boolean;
  reducedMotion: boolean;
  isLightBackdrop: boolean;
  isTopEdge: boolean;
  weather: TriadWeatherState & { refresh: () => void };
  weatherPopoverOpen: boolean;
  onWeatherPopoverChange: (open: boolean) => void;
  pillElRef: React.MutableRefObject<HTMLDivElement | null>;
  onSyncBounds: (bounds: TriadCapsuleBounds) => void;
  onPointerEnter: () => void;
  onPointerLeave: () => void;
  onToggleExpand: () => void;
  onTogglePin: () => void;
}

export const TriadLeftPill = React.memo(function TriadLeftPill({
  bounds,
  windowWidth,
  mode,
  pinned,
  contentVisible,
  reducedMotion,
  isLightBackdrop,
  isTopEdge,
  weather,
  weatherPopoverOpen,
  onWeatherPopoverChange,
  pillElRef,
  onSyncBounds,
  onPointerEnter,
  onPointerLeave,
  onToggleExpand,
  onTogglePin,
}: TriadLeftPillProps) {
  const expanded = mode === "expanded";
  const { media, displayPosMs, commandPending, playPause, next, previous } = useTriadMedia(
    bounds.visible && mode !== "hidden",
    expanded,
  );
  const [artFailed, setArtFailed] = useState(false);

  useEffect(() => {
    onSyncBounds(bounds);
  }, [bounds, onSyncBounds]);

  useEffect(() => {
    setArtFailed(false);
  }, [media.artworkDataUrl, media.appId, media.title]);

  const popoverLeft = useMemo(() => {
    const popW = 216;
    const minLeft = Math.max(4, bounds.x);
    const maxLeft = Math.max(minLeft, Math.min(windowWidth - popW - 4, bounds.x + bounds.width - popW));
    return Math.min(maxLeft, Math.max(minLeft, bounds.x + bounds.width - popW));
  }, [bounds.x, bounds.width, windowWidth]);

  if (!bounds.visible || mode === "hidden") return null;

  const isPlaying = media.playbackStatus === "playing";
  const canTogglePlayPause = isPlaying ? media.canPause || media.canPlay : media.canPlay || media.canPause;
  const progressPct =
    media.hasSession && media.hasTimeline && media.durationMs > 0
      ? Math.max(0, Math.min(100, (displayPosMs / media.durationMs) * 100))
      : 0;

  const showWeatherChip = weather.enabled && (weather.snapshot !== null || weather.loading || Boolean(weather.error));
  const snap = weather.snapshot;
  const updatedTime = snap
    ? new Date(snap.updatedAtMs).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })
    : "";

  return (
    <>
      {expanded && weatherPopoverOpen && weather.enabled && (
        <div
          className={`triad-left-popover ${isLightBackdrop ? "is-light-backdrop" : ""} ${isTopEdge ? "is-top-edge" : ""}`}
          style={{
            left: popoverLeft,
            width: 216,
            ...(isTopEdge ? { top: bounds.height + 8 } : { bottom: bounds.height + 8 }),
          }}
          role="dialog"
          aria-label="Weather details"
        >
          <div className="triad-popover-inner">
            <div className="triad-popover-row">
              <span className="triad-popover-title">
                {snap ? snap.resolvedName : weather.location || "Weather"}
              </span>
              <button
                type="button"
                className="triad-sys-btn"
                onClick={weather.refresh}
                aria-label="Refresh weather"
                title="Refresh weather"
              >
                <RefreshCw size={12} />
              </button>
            </div>
            {snap ? (
              <>
                <div className="triad-popover-sub">
                  {describeWmoWeather(snap.weatherCode)} • {snap.tempC}°C (Feels {snap.feelsLikeC}°C)
                </div>
                <div className="triad-popover-sub">
                  Humidity {snap.humidity}% • Wind {snap.windKmh} km/h
                </div>
                <div className="triad-popover-sub">
                  {snap.isStale ? "Offline / Cached" : `Updated ${updatedTime}`}
                </div>
              </>
            ) : (
              <div className="triad-popover-sub">
                {weather.loading
                  ? "Fetching weather..."
                  : weather.error || "Enter a city in Liquid Glass Studio"}
              </div>
            )}
          </div>
        </div>
      )}

      <div
        ref={pillElRef}
        className={`triad-side-pill triad-left-pill ${expanded ? "is-expanded" : "is-collapsed"} ${contentVisible ? "is-content-visible" : ""} ${reducedMotion ? "is-reduced-motion" : ""} ${isLightBackdrop ? "is-light-backdrop" : ""}`}
        style={{
          left: bounds.x,
          width: bounds.width,
          height: bounds.height,
          borderRadius: bounds.radius,
        }}
        onPointerEnter={onPointerEnter}
        onPointerLeave={onPointerLeave}
        role="region"
        aria-label="Media and Weather surface"
      >
        {!expanded ? (
          <button
            type="button"
            className="triad-pill-trigger"
            onClick={onToggleExpand}
            aria-expanded={false}
            aria-label="Expand Media & Context surface"
            data-tooltip={
              media.hasSession && media.title
                ? `${media.title}${media.artist ? ` — ${media.artist}` : ""} (Hover or click to expand)`
                : "Media & Weather (Hover or click to expand)"
            }
          >
            <span
              className={`triad-collapsed-dot ${isPlaying ? "is-playing" : ""}`}
              aria-hidden="true"
            />
          </button>
        ) : (
          <div className="triad-left-expanded-inner">
            {!media.hasSession ? (
              <div className="triad-media-empty">
                <button
                  type="button"
                  className={`triad-pin-btn triad-stagger-item ${pinned ? "is-pinned" : ""}`}
                  style={{ ["--stagger-idx" as string]: 0 }}
                  onClick={onTogglePin}
                  data-tooltip={pinned ? "Unpin Left Pill" : "Pin Left Pill"}
                  aria-label={pinned ? "Unpin Left Pill" : "Pin Left Pill"}
                  aria-pressed={pinned}
                >
                  {pinned ? <PinOff size={12} /> : <Pin size={12} />}
                </button>
                <div
                  className="triad-media-art-fallback triad-stagger-item"
                  style={{ ["--stagger-idx" as string]: 1 }}
                  aria-hidden="true"
                >
                  <Music2 size={15} />
                </div>
                <span
                  className="triad-placeholder-label triad-stagger-item"
                  style={{ ["--stagger-idx" as string]: 2 }}
                >
                  No media playing
                </span>
              </div>
            ) : (
              <div className="triad-media-player">
                <button
                  type="button"
                  className={`triad-pin-btn triad-stagger-item ${pinned ? "is-pinned" : ""}`}
                  style={{ ["--stagger-idx" as string]: 0 }}
                  onClick={onTogglePin}
                  data-tooltip={pinned ? "Unpin Left Pill" : "Pin Left Pill"}
                  aria-label={pinned ? "Unpin Left Pill" : "Pin Left Pill"}
                  aria-pressed={pinned}
                >
                  {pinned ? <PinOff size={12} /> : <Pin size={12} />}
                </button>

                <div className="triad-media-art triad-stagger-item" style={{ ["--stagger-idx" as string]: 1 }}>
                  {media.artworkDataUrl && !artFailed ? (
                    <img
                      src={media.artworkDataUrl}
                      alt=""
                      draggable={false}
                      onError={() => setArtFailed(true)}
                    />
                  ) : (
                    <div className="triad-media-art-fallback" aria-hidden="true">
                      <Music2 size={15} />
                    </div>
                  )}
                </div>

                <div className="triad-media-meta triad-stagger-item" style={{ ["--stagger-idx" as string]: 2 }}>
                  <span className="triad-media-title" title={media.title || "Unknown Track"}>
                    {media.title || "Unknown Track"}
                  </span>
                  <span
                    className="triad-media-artist"
                    title={media.artist || media.album || media.appId}
                  >
                    {media.artist || media.album || (isPlaying ? "Playing" : "Paused")}
                  </span>
                </div>

                <div className="triad-media-transport triad-stagger-item" style={{ ["--stagger-idx" as string]: 3 }}>
                  <button
                    type="button"
                    className="triad-sys-btn"
                    disabled={!media.canPrevious || commandPending}
                    onClick={previous}
                    data-tooltip="Previous Track"
                    aria-label="Previous Track"
                  >
                    <SkipBack size={13} />
                  </button>
                  <button
                    type="button"
                    className="triad-sys-btn"
                    disabled={!canTogglePlayPause || commandPending}
                    onClick={playPause}
                    data-tooltip={isPlaying ? "Pause" : "Play"}
                    aria-label={isPlaying ? "Pause" : "Play"}
                  >
                    {isPlaying ? <Pause size={13} /> : <Play size={13} />}
                  </button>
                  <button
                    type="button"
                    className="triad-sys-btn"
                    disabled={!media.canNext || commandPending}
                    onClick={next}
                    data-tooltip="Next Track"
                    aria-label="Next Track"
                  >
                    <SkipForward size={13} />
                  </button>
                </div>
              </div>
            )}

            {showWeatherChip && (
              <button
                type="button"
                className={`triad-weather-chip triad-stagger-item ${weatherPopoverOpen ? "is-active" : ""} ${snap?.isStale ? "is-stale" : ""}`}
                style={{ ["--stagger-idx" as string]: 4 }}
                onClick={() => onWeatherPopoverChange(!weatherPopoverOpen)}
                data-tooltip={
                  snap
                    ? `${snap.resolvedName}: ${snap.tempC}°C (${describeWmoWeather(snap.weatherCode)})${snap.isStale ? " • Cached" : ""}`
                    : weather.error || "Loading weather..."
                }
                aria-label="Weather details"
                aria-expanded={weatherPopoverOpen}
              >
                <WeatherConditionIcon
                  code={snap?.weatherCode ?? 3}
                  isDay={snap?.isDay ?? true}
                />
                <span className="triad-weather-temp">
                  {snap ? `${snap.tempC}°` : weather.loading ? "…" : "!"}
                </span>
              </button>
            )}

            {media.hasSession && media.hasTimeline && media.durationMs > 0 && (
              <div className="triad-media-progress-track" aria-hidden="true">
                <div
                  className="triad-media-progress-fill"
                  style={{ width: `${progressPct.toFixed(1)}%` }}
                />
              </div>
            )}
          </div>
        )}
      </div>
    </>
  );
});
