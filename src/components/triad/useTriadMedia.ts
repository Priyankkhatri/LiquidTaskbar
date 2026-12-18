import { useCallback, useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import {
  TriadMediaPlaybackPayload,
  TriadMediaState,
  TriadMediaTimelinePayload,
} from "./triadTypes";

const EMPTY_MEDIA: TriadMediaState = {
  hasSession: false,
  appId: "",
  title: "",
  artist: "",
  album: "",
  playbackStatus: "closed",
  canPlay: false,
  canPause: false,
  canPrevious: false,
  canNext: false,
  artworkDataUrl: null,
  positionMs: 0,
  durationMs: 0,
  hasTimeline: false,
  lastUpdatedEpochMs: 0,
  sessionCount: 0,
};

export function useTriadMedia(enabled: boolean, expanded: boolean) {
  const [media, setMedia] = useState<TriadMediaState>(EMPTY_MEDIA);
  const [commandPending, setCommandPending] = useState(false);
  const [displayPosMs, setDisplayPosMs] = useState(0);
  const pendingRef = useRef(false);

  useEffect(() => {
    if (!enabled) return;
    let active = true;

    invoke<TriadMediaState>("get_media_session")
      .then((next) => {
        if (active && next) {
          setMedia(next);
          setDisplayPosMs(next.positionMs);
        }
      })
      .catch(() => {});

    const u1 = listen<TriadMediaState>("media-session-updated", (ev) => {
      if (!active || !ev.payload) return;
      setMedia(ev.payload);
      setDisplayPosMs(ev.payload.positionMs);
    });
    const u2 = listen<TriadMediaPlaybackPayload>("media-playback-updated", (ev) => {
      if (!active || !ev.payload) return;
      setMedia((prev) => ({
        ...prev,
        hasSession: ev.payload.hasSession,
        playbackStatus: ev.payload.playbackStatus,
        canPlay: ev.payload.canPlay,
        canPause: ev.payload.canPause,
        canPrevious: ev.payload.canPrevious,
        canNext: ev.payload.canNext,
        sessionCount: ev.payload.sessionCount,
      }));
    });
    const u3 = listen<TriadMediaTimelinePayload>("media-timeline-updated", (ev) => {
      if (!active || !ev.payload) return;
      setMedia((prev) => ({
        ...prev,
        positionMs: ev.payload.positionMs,
        durationMs: ev.payload.durationMs,
        hasTimeline: ev.payload.hasTimeline,
        lastUpdatedEpochMs: ev.payload.lastUpdatedEpochMs,
      }));
      setDisplayPosMs(ev.payload.positionMs);
    });

    return () => {
      active = false;
      u1.then((f) => f()).catch(() => {});
      u2.then((f) => f()).catch(() => {});
      u3.then((f) => f()).catch(() => {});
    };
  }, [enabled]);

  // Lightweight 1s interpolation ONLY while expanded and playing with valid timeline
  useEffect(() => {
    if (
      !expanded ||
      !media.hasSession ||
      !media.hasTimeline ||
      media.durationMs <= 0 ||
      media.playbackStatus !== "playing"
    ) {
      setDisplayPosMs(media.positionMs);
      return;
    }
    const id = window.setInterval(() => {
      const elapsed = Math.max(0, Date.now() - media.lastUpdatedEpochMs);
      setDisplayPosMs(Math.min(media.durationMs, media.positionMs + elapsed));
    }, 1000);
    return () => window.clearInterval(id);
  }, [
    expanded,
    media.hasSession,
    media.hasTimeline,
    media.durationMs,
    media.positionMs,
    media.playbackStatus,
    media.lastUpdatedEpochMs,
  ]);

  const sendCommand = useCallback((cmd: "media_previous" | "media_play_pause" | "media_next") => {
    if (pendingRef.current) return;
    pendingRef.current = true;
    setCommandPending(true);
    invoke<boolean>(cmd)
      .catch(() => false)
      .finally(() => {
        pendingRef.current = false;
        setCommandPending(false);
      });
  }, []);

  return {
    media,
    displayPosMs,
    commandPending,
    playPause: useCallback(() => sendCommand("media_play_pause"), [sendCommand]),
    next: useCallback(() => sendCommand("media_next"), [sendCommand]),
    previous: useCallback(() => sendCommand("media_previous"), [sendCommand]),
  };
}
