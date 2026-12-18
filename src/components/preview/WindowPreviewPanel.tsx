import React, { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { AnimatePresence, motion } from "framer-motion";
import { AppWindow } from "lucide-react";
import { PreviewSessionPayload, PreviewSlotSpec } from "../../types";
import { resolvePreviewBloomSpec } from "../../motion/MotionPresets";
import { PreviewCard } from "./PreviewCard";

interface Props {
  session: PreviewSessionPayload;
  webglGlass?: boolean;
  onActivateWindow: (hwnd: number) => void;
  onCloseWindow: (hwnd: number) => void;
  onDismiss: (reason: string) => void;
}

export const WindowPreviewPanel: React.FC<Props> = ({
  session,
  webglGlass = false,
  onActivateWindow,
  onCloseWindow,
  onDismiss,
}) => {
  const slotElsRef = useRef<Map<number, HTMLDivElement>>(new Map());
  const gridRef = useRef<HTMLDivElement>(null);
  const [interactiveReady, setInteractiveReady] = useState(false);

  const registerSlot = useCallback((hwnd: number, el: HTMLDivElement | null) => {
    if (!el) {
      slotElsRef.current.delete(hwnd);
    } else {
      slotElsRef.current.set(hwnd, el);
    }
  }, []);

  const syncNativeSlots = useCallback(
    (opacityScale = 1) => {
      if (!session.open || session.windows.length === 0) {
        return;
      }
      const gridRect = gridRef.current?.getBoundingClientRect();
      const specs: PreviewSlotSpec[] = [];
      for (const win of session.windows) {
        const el = slotElsRef.current.get(win.hwnd);
        if (!el) continue;
        const r = el.getBoundingClientRect();
        if (r.width <= 4 || r.height <= 4) continue;
        // Clip against scrollable grid viewport so off-scroll cards never float outside container
        const topClamp = gridRect ? Math.max(r.top, gridRect.top) : r.top;
        const botClamp = gridRect ? Math.min(r.bottom, gridRect.bottom) : r.bottom;
        const visH = botClamp - topClamp;
        if (visH <= 12) continue;

        specs.push({
          hwnd: win.hwnd,
          x: Math.round(r.left + 1),
          y: Math.round(topClamp + 1),
          width: Math.max(8, Math.round(r.width - 2)),
          height: Math.max(8, Math.round(visH - 2)),
          radius: 9,
          opacity: win.isMinimized ? 242 : 255,
        });
      }
      invoke("sync_dwm_preview_slots", {
        slots: specs,
        opacityScale,
      }).catch(() => {});
    },
    [session.open, session.windows],
  );

  useEffect(() => {
    if (!session.open) {
      setInteractiveReady(false);
      return;
    }
    setInteractiveReady(false);
    const guardMs = session.reducedMotion ? 45 : 155;
    const t = window.setTimeout(() => setInteractiveReady(true), guardMs);
    return () => window.clearTimeout(t);
  }, [session.open, session.processName, session.reducedMotion]);

  const bloom = resolvePreviewBloomSpec(session.motionProfile, session.reducedMotion);

  useLayoutEffect(() => {
    if (!session.open) return;
    if (session.exiting) {
      syncNativeSlots(0.28);
      return;
    }
    if (bloom.dwmDelayMs > 0 && !session.reducedMotion) {
      const tFadeIn = window.setTimeout(() => syncNativeSlots(0.72), bloom.dwmDelayMs);
      const tSettle = window.setTimeout(
        () => syncNativeSlots(1),
        bloom.dwmDelayMs + 145,
      );
      return () => {
        window.clearTimeout(tFadeIn);
        window.clearTimeout(tSettle);
      };
    }
    const raf1 = window.requestAnimationFrame(() => syncNativeSlots(1));
    const tSettle = window.setTimeout(() => syncNativeSlots(1), 120);
    return () => {
      window.cancelAnimationFrame(raf1);
      window.clearTimeout(tSettle);
    };
  }, [
    session.open,
    session.exiting,
    session.requestId,
    session.windows,
    session.reducedMotion,
    bloom.dwmDelayMs,
    syncNativeSlots,
  ]);

  useEffect(() => {
    if (!session.open || session.windows.length === 0) return;
    const onResize = () => syncNativeSlots(1);
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, [session.open, session.windows.length, syncNativeSlots]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape" && session.open) {
        onDismiss("escape");
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [session.open, onDismiss]);

  if (!session.open || session.windows.length === 0) {
    return null;
  }

  const singleMode = session.windows.length === 1;
  const multiGrid = session.windows.length > 4;
  const ySign = session.isTopEdge ? -1 : 1;
  const originX = session.originX ?? 50;
  const originY = session.isTopEdge ? 0 : 100;

  return (
    <motion.div
      className={`window-preview-panel profile-${session.motionProfile} ${webglGlass ? "has-webgl-glass" : "is-css-fallback"} ${session.isLightBackdrop ? "is-light-backdrop" : ""} ${singleMode ? "is-single" : ""} ${session.exiting ? "is-exiting" : ""}`}
      style={{ transformOrigin: `${originX}% ${originY}%` }}
      initial={
        session.reducedMotion
          ? { opacity: 0 }
          : {
              opacity: 0,
              scale: bloom.initialScale,
              y: ySign * bloom.initialY,
            }
      }
      animate={
        session.exiting
          ? session.reducedMotion
            ? { opacity: 0 }
            : {
                opacity: 0,
                scale: bloom.exitScale,
                y: ySign * bloom.exitY,
              }
          : { opacity: 1, scale: 1, y: 0 }
      }
      transition={
        session.exiting
          ? { duration: bloom.exitMs / 1000, ease: "easeIn" }
          : bloom.spring
      }
      onAnimationComplete={() => {
        if (!session.exiting && session.open) {
          syncNativeSlots(1);
        }
      }}
    >
      <div className="preview-panel-specular" />
      <div className="preview-panel-header">
        <span className="preview-panel-app-icon">
          {session.iconDataUrl ? (
            <img src={session.iconDataUrl} alt="" draggable={false} />
          ) : (
            <AppWindow size={13} />
          )}
        </span>
        <span className="preview-panel-app-name">{session.processName || session.appTitle}</span>
        <span className="preview-panel-count">
          {session.windows.length} {session.windows.length === 1 ? "window" : "windows"}
        </span>
      </div>

      <div
        ref={gridRef}
        className={`preview-cards-grid ${multiGrid ? "is-wrap" : ""}`}
        onScroll={() => syncNativeSlots(1)}
      >
        <AnimatePresence mode="popLayout" initial={false}>
          {session.windows.map((w, idx) => (
            <PreviewCard
              key={`${session.appSwitchKey ?? session.processName}-${w.hwnd}`}
              win={w}
              cardIndex={idx}
              singleMode={singleMode}
              motionProfile={session.motionProfile}
              reducedMotion={session.reducedMotion}
              interactiveReady={interactiveReady && !session.exiting}
              switchDirection={session.switchDirection}
              cardStaggerSec={bloom.cardStaggerSec}
              cardRevealY={bloom.cardRevealY}
              cardDurationSec={bloom.cardDurationSec}
              registerSlot={registerSlot}
              onActivate={onActivateWindow}
              onClose={onCloseWindow}
            />
          ))}
        </AnimatePresence>
      </div>
    </motion.div>
  );
};
