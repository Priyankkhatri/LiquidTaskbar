import { invoke } from "@tauri-apps/api/core";
import { motion } from "framer-motion";
import { Minus, Pin, PinOff, XCircle } from "lucide-react";
import { DockAppItem } from "../types";

interface Props {
  item: DockAppItem;
  left: number;
  anchorOffset: number;
  isTopEdge?: boolean;
  onTogglePin: (item: DockAppItem) => void;
  onClose: () => void;
}

export function DockContextMenu({
  item,
  left,
  anchorOffset,
  isTopEdge = false,
  onTogglePin,
  onClose,
}: Props) {
  return (
    <motion.div
      className="dock-context-menu"
      style={isTopEdge ? { left, top: anchorOffset, bottom: "auto" } : { left, bottom: anchorOffset }}
      initial={{ opacity: 0, y: isTopEdge ? -8 : 8, scale: 0.94 }}
      animate={{ opacity: 1, y: 0, scale: 1 }}
      exit={{ opacity: 0, y: isTopEdge ? -6 : 6, scale: 0.94, transition: { duration: 0.085 } }}
      transition={{ type: "spring", stiffness: 500, damping: 30 }}
      onClick={(e) => e.stopPropagation()}
    >
      <div className="ctx-title">{item.processName}</div>
      <button type="button" onClick={() => onTogglePin(item)}>
        {item.isPinned ? <PinOff size={13} /> : <Pin size={13} />}
        <span>{item.isPinned ? "Unpin from Dock" : "Pin to Dock"}</span>
      </button>
      {item.hwnd && (
        <>
          <button
            type="button"
            onClick={() => {
              invoke("minimize_window", { hwnd: item.hwnd }).catch(() => {});
              onClose();
            }}
          >
            <Minus size={13} />
            <span>Minimize Window</span>
          </button>
          <button
            type="button"
            className="danger"
            onClick={() => {
              invoke("close_window", { hwnd: item.hwnd }).catch(() => {});
              onClose();
            }}
          >
            <XCircle size={13} />
            <span>Close Window</span>
          </button>
        </>
      )}
    </motion.div>
  );
}
