import { useRef } from "react";
import { motion, MotionValue, useSpring, useTransform } from "framer-motion";
import { AppWindow } from "lucide-react";
import { DockAppItem, ThemeConfig } from "../types";

interface DockItemProps {
  item: DockAppItem;
  mouseX: MotionValue<number>;
  theme: ThemeConfig;
  onClick: (item: DockAppItem) => void;
  onContextMenu?: (e: React.MouseEvent, item: DockAppItem) => void;
}

const INTERACTION_RADIUS = 108;

export function DockItem({ item, mouseX, theme, onClick, onContextMenu }: DockItemProps) {
  const wrapperRef = useRef<HTMLDivElement>(null);

  const baseSize = Math.max(34, Math.round(theme.dockHeight * 0.6));
  const maxScale = Math.min(1.16, Math.max(1.04, theme.magnification));

  const targetScale = useTransform(mouseX, (val) => {
    if (!Number.isFinite(val) || !wrapperRef.current) return 1;
    const rect = wrapperRef.current.getBoundingClientRect();
    const center = rect.left + rect.width / 2;
    const dist = Math.abs(val - center);
    if (dist >= INTERACTION_RADIUS) return 1;
    // Smooth cosine falloff with zero sharp edges
    const t = 0.5 * (1 + Math.cos((Math.PI * dist) / INTERACTION_RADIUS));
    return 1 + (maxScale - 1) * t;
  });

  const targetLift = useTransform(targetScale, [1, maxScale], [0, -3]);

  // Overdamped spring: responsive with zero overshoot
  const scale = useSpring(targetScale, {
    mass: 0.45,
    stiffness: 420,
    damping: 38,
  });

  const y = useSpring(targetLift, {
    mass: 0.45,
    stiffness: 420,
    damping: 38,
  });

  return (
    <motion.div
      ref={wrapperRef}
      className="dock-item-wrapper"
      style={{ width: baseSize, height: baseSize }}
      initial={{ opacity: 0, scale: 0.7 }}
      animate={{ opacity: 1, scale: 1 }}
      exit={{ opacity: 0, scale: 0.65 }}
      transition={{ duration: 0.18, ease: "easeOut" }}
    >
      <motion.button
        type="button"
        className={`dock-icon-btn ${item.isActive ? "is-active" : ""}`}
        style={{
          width: baseSize,
          height: baseSize,
          scale,
          y,
          transformOrigin: "center bottom",
        }}
        whileTap={{ scale: 0.92 }}
        onClick={() => onClick(item)}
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
        title={item.title}
        aria-label={item.title}
      >
        {item.isActive && (
          <motion.span
            layoutId="active-glass-pill"
            className="active-glass-pill"
            transition={{
              type: "spring",
              stiffness: 420,
              damping: 36,
            }}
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
          className="running-dot"
          style={{
            width: item.isActive ? 10 : 4,
            opacity: item.isActive ? 0.92 : item.hwnd ? 0.45 : 0.2,
          }}
        />
      </motion.button>
    </motion.div>
  );
}
