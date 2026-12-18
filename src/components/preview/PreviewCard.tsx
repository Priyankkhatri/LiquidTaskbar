import React from "react";
import { motion } from "framer-motion";
import { AppWindow, Minimize2, X } from "lucide-react";
import { MotionProfile, PreviewWindowInfo } from "../../types";

interface PreviewCardProps {
  win: PreviewWindowInfo;
  cardIndex?: number;
  singleMode: boolean;
  motionProfile: MotionProfile;
  reducedMotion: boolean;
  interactiveReady: boolean;
  switchDirection?: -1 | 0 | 1;
  cardStaggerSec?: number;
  cardRevealY?: number;
  cardDurationSec?: number;
  registerSlot: (hwnd: number, el: HTMLDivElement | null) => void;
  onActivate: (hwnd: number) => void;
  onClose: (hwnd: number) => void;
}

const CARD_PROFILE_MOTION: Record<
  MotionProfile,
  { hoverY: number; hoverScale: number; duration: number }
> = {
  subtle: { hoverY: -1, hoverScale: 1.006, duration: 0.14 },
  balanced: { hoverY: -2, hoverScale: 1.012, duration: 0.16 },
  expressive: { hoverY: -3, hoverScale: 1.018, duration: 0.18 },
};

export const PreviewCard = React.memo(function PreviewCard({
  win,
  cardIndex = 0,
  singleMode,
  motionProfile,
  reducedMotion,
  interactiveReady,
  switchDirection = 0,
  cardStaggerSec = 0.024,
  cardRevealY = 6,
  cardDurationSec,
  registerSlot,
  onActivate,
  onClose,
}: PreviewCardProps) {
  const mp = CARD_PROFILE_MOTION[motionProfile] ?? CARD_PROFILE_MOTION.expressive;
  const enterDelay = reducedMotion ? 0 : Math.min(cardIndex, 4) * cardStaggerSec;
  const duration = reducedMotion ? 0.1 : (cardDurationSec ?? mp.duration);
  const slideOffset = reducedMotion || !switchDirection ? 0 : switchDirection * 14;
  const revealY = reducedMotion ? 0 : cardRevealY;

  return (
    <motion.div
      role="button"
      tabIndex={0}
      data-preview-hwnd={win.hwnd}
      className={`preview-card ${singleMode ? "is-single" : ""} ${win.isActive ? "is-active" : ""} ${win.isMinimized ? "is-minimized" : ""}`}
      initial={
        reducedMotion
          ? { opacity: 0 }
          : { opacity: 0, x: slideOffset, y: revealY, scale: 0.965 }
      }
      animate={{ opacity: 1, x: 0, y: 0, scale: 1 }}
      exit={
        reducedMotion
          ? { opacity: 0, transition: { duration: 0.08 } }
          : {
              opacity: 0,
              x: -slideOffset * 0.6,
              y: 4,
              scale: 0.96,
              transition: { duration: 0.11, ease: "easeIn" },
            }
      }
      transition={{ duration, delay: enterDelay, ease: "easeOut" }}
      whileHover={
        reducedMotion
          ? undefined
          : {
              y: mp.hoverY,
              scale: mp.hoverScale,
              transition: { duration: mp.duration, ease: "easeOut" },
            }
      }
      onClick={() => onActivate(win.hwnd)}
      onKeyDown={(e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          onActivate(win.hwnd);
        }
      }}
      aria-label={win.title}
    >
      <div className="preview-card-header">
        <span className="preview-card-icon">
          {win.iconDataUrl ? (
            <img src={win.iconDataUrl} alt="" draggable={false} />
          ) : (
            <AppWindow size={13} strokeWidth={1.9} />
          )}
        </span>
        <span className="preview-card-title" title={win.title}>
          {win.title}
        </span>
        {win.isMinimized && (
          <span className="preview-badge-min" title="Minimized window">
            <Minimize2 size={10} />
          </span>
        )}
        <button
          type="button"
          className="preview-close-btn"
          disabled={!interactiveReady}
          aria-label={`Close ${win.title}`}
          title="Close window"
          onClick={(e) => {
            e.stopPropagation();
            if (!interactiveReady) return;
            onClose(win.hwnd);
          }}
        >
          <X size={12} strokeWidth={2.2} />
        </button>
      </div>

      <div
        ref={(el) => registerSlot(win.hwnd, el)}
        data-thumb-slot={win.hwnd}
        className="preview-card-thumb"
      />
    </motion.div>
  );
});
