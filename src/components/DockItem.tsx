import React, { useEffect, useRef } from "react";
import { motion } from "framer-motion";
import { AppWindow } from "lucide-react";
import type { ProfileMotionPresets } from "../motion/MotionPresets";
import { DockAppItem, ThemeConfig } from "../types";

interface DockItemProps {
  item: DockAppItem;
  theme: Pick<ThemeConfig, "dockHeight" | "dockEdge">;
  indicatorTransition: ProfileMotionPresets["indicatorTransition"];
  reducedMotion: boolean;
  isPreviewOrigin?: boolean;
  registerIcon: (id: string, el: HTMLElement | null) => void;
  onClick: (item: DockAppItem) => void;
  onContextMenu?: (e: React.MouseEvent, item: DockAppItem) => void;
  onHoverPreview?: (item: DockAppItem, el: HTMLElement) => void;
  onLeavePreview?: (item: DockAppItem) => void;
}

export const DockItem = React.memo(function DockItem({
  item,
  theme,
  indicatorTransition,
  reducedMotion,
  isPreviewOrigin = false,
  registerIcon,
  onClick,
  onContextMenu,
  onHoverPreview,
  onLeavePreview,
}: DockItemProps) {
  const buttonRef = useRef<HTMLButtonElement>(null);
  const baseSize = Math.max(34, Math.round(theme.dockHeight * 0.6));
  const origin = theme.dockEdge === "top" ? "center top" : "center bottom";

  useEffect(() => {
    registerIcon(item.id, buttonRef.current);
    return () => registerIcon(item.id, null);
  }, [item.id, registerIcon]);

  return (
    <motion.div
      className="dock-item-wrapper"
      style={{ width: baseSize, height: baseSize }}
      initial={reducedMotion ? { opacity: 0 } : { opacity: 0, scale: 0.78 }}
      animate={reducedMotion ? { opacity: 1 } : { opacity: 1, scale: 1 }}
      exit={reducedMotion ? { opacity: 0 } : { opacity: 0, scale: 0.72 }}
      transition={reducedMotion ? { duration: 0.12 } : { duration: 0.17, ease: "easeOut" }}
    >
      <button
        ref={buttonRef}
        type="button"
        data-item-id={item.id}
        className={`dock-icon-btn ${item.isActive ? "is-active" : ""} ${item.needsAttention ? "needs-attention" : ""} ${isPreviewOrigin ? "is-preview-origin" : ""}`}
        style={{
          width: baseSize,
          height: baseSize,
          transformOrigin: origin,
        }}
        onClick={() => onClick(item)}
        onMouseEnter={(e) => {
          if (item.hwnd) {
            onHoverPreview?.(item, e.currentTarget);
          }
        }}
        onMouseLeave={() => {
          if (item.hwnd) {
            onLeavePreview?.(item);
          }
        }}
        onAuxClick={(e) => {
          if (e.button === 1 && item.hwnd) {
            e.preventDefault();
            onContextMenu?.(e, item);
          }
        }}
        onContextMenu={(e) => {
          if (onContextMenu) {
            e.preventDefault();
            onContextMenu(e, item);
          }
        }}
        data-tooltip={item.hwnd ? undefined : item.title}
        aria-label={item.title}
      >
        {item.isActive && (
          <motion.span
            layoutId="active-glass-pill"
            className="active-glass-pill"
            transition={indicatorTransition}
          />
        )}

        <span className="dock-icon-inner">
          {item.iconDataUrl ? (
            <img src={item.iconDataUrl} alt={item.title} draggable={false} />
          ) : (
            <AppWindow size={Math.round(baseSize * 0.56)} strokeWidth={1.8} />
          )}
        </span>

        <span
          className={`running-dot ${item.isActive ? "is-active" : item.hwnd ? "is-running" : "is-pinned"}`}
          style={{
            width: item.isActive ? 11 : item.hwnd ? 5 : 3,
            opacity: item.isActive ? 0.94 : item.hwnd ? 0.52 : 0.22,
          }}
        />
      </button>
    </motion.div>
  );
});
