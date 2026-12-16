import React, { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { motion } from "framer-motion";
import { AppWindow } from "lucide-react";
import { PreviewSessionPayload, PreviewSlotSpec } from "../../types";
import { PreviewCard } from "./PreviewCard";

interface Props {
  session: PreviewSessionPayload;
  onActivateWindow: (hwnd: number) => void;
  onCloseWindow: (hwnd: number) => void;
  onDismiss: (reason: string) => void;
}

export const WindowPreviewPanel: React.FC<Props> = ({
  session,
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
          x: Math.round(r.left + 2),
          y: Math.round(topClamp + 2),
          width: Math.max(8, Math.round(r.width - 4)),
          height: Math.max(8, Math.round(visH - 4)),
          radius: 9,
          opacity: win.isMinimized ? 236 : 255,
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

  useLayoutEffect(() => {
    if (!session.open) return;
    const raf1 = window.requestAnimationFrame(() => syncNativeSlots(1));
    const raf2 = window.requestAnimationFrame(() => {
      window.setTimeout(() => syncNativeSlots(1), 40);
    });
    const tSettle = window.setTimeout(() => syncNativeSlots(1), 220);
    return () => {
      window.cancelAnimationFrame(raf1);
      window.cancelAnimationFrame(raf2);
      window.clearTimeout(tSettle);
    };
  }, [session.open, session.requestId, session.windows, syncNativeSlots]);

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

  const enterDuration = session.reducedMotion
    ? 0.11
    : session.motionProfile === "subtle"
      ? 0.17
      : session.motionProfile === "balanced"
        ? 0.2
        : 0.22;

  return (
    <motion.div
      className={`window-preview-panel profile-${session.motionProfile} ${session.isLightBackdrop ? "is-light-backdrop" : ""} ${singleMode ? "is-single" : ""}`}
      initial={
        session.reducedMotion
          ? { opacity: 0 }
          : { opacity: 0, y: session.isTopEdge ? -8 : 8 }
      }
      animate={{ opacity: 1, y: 0 }}
      transition={
        session.reducedMotion
          ? { duration: enterDuration }
          : { type: "spring", stiffness: 420, damping: 32, mass: 0.72 }
      }
      onAnimationComplete={() => syncNativeSlots(1)}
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
        {session.windows.map((w) => (
          <PreviewCard
            key={w.hwnd}
            win={w}
            singleMode={singleMode}
            motionProfile={session.motionProfile}
            reducedMotion={session.reducedMotion}
            interactiveReady={interactiveReady}
            registerSlot={registerSlot}
            onActivate={onActivateWindow}
            onClose={onCloseWindow}
          />
        ))}
      </div>
    </motion.div>
  );
};
