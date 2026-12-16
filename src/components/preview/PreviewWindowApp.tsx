import { useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { emitTo, listen } from "@tauri-apps/api/event";
import { PreviewSessionPayload } from "../../types";
import { WindowPreviewPanel } from "./WindowPreviewPanel";

const INITIAL_SESSION: PreviewSessionPayload = {
  open: false,
  requestId: 0,
  appTitle: "",
  processName: "",
  windows: [],
  motionProfile: "expressive",
  reducedMotion: false,
  isLightBackdrop: false,
  isTopEdge: false,
};

export function PreviewWindowApp() {
  const [session, setSession] = useState<PreviewSessionPayload>(INITIAL_SESSION);
  const sessionRef = useRef(session);
  sessionRef.current = session;
  const insideRef = useRef(false);

  const notifyInside = (next: boolean) => {
    if (insideRef.current === next) return;
    insideRef.current = next;
    emitTo("main", "preview-pointer", { inside: next }).catch(() => {});
  };

  useEffect(() => {
    let active = true;
    const unlistenPromise = listen<PreviewSessionPayload>("preview-render", (ev) => {
      if (ev.payload) {
        if (!ev.payload.open) {
          insideRef.current = false;
        }
        setSession(ev.payload);
      }
    });
    invoke<PreviewSessionPayload | null>("get_latest_preview_session")
      .then((cached) => {
        if (!active || !cached || !cached.open) return;
        setSession((prev) => (prev.requestId >= cached.requestId ? prev : cached));
      })
      .catch(() => {});
    return () => {
      active = false;
      unlistenPromise.then((u) => u()).catch(() => {});
    };
  }, []);

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    (window as unknown as Record<string, unknown>).__LIQUID_PREVIEW_QA__ = {
      getState: () => ({
        open: sessionRef.current.open,
        requestId: sessionRef.current.requestId,
        processName: sessionRef.current.processName,
        motionProfile: sessionRef.current.motionProfile,
        reducedMotion: sessionRef.current.reducedMotion,
        isLightBackdrop: sessionRef.current.isLightBackdrop,
        windowCount: sessionRef.current.windows.length,
        windows: sessionRef.current.windows.map((w) => ({
          hwnd: w.hwnd,
          title: w.title,
          isActive: w.isActive,
          isMinimized: w.isMinimized,
        })),
        slots: Array.from(document.querySelectorAll("[data-thumb-slot]")).map((el) => {
          const r = el.getBoundingClientRect();
          return {
            hwnd: Number(el.getAttribute("data-thumb-slot")),
            left: Math.round(r.left),
            top: Math.round(r.top),
            width: Math.round(r.width),
            height: Math.round(r.height),
          };
        }),
      }),
    };
    return () => {
      delete (window as unknown as Record<string, unknown>).__LIQUID_PREVIEW_QA__;
    };
  }, []);

  return (
    <div
      className="window-preview-shell"
      onMouseEnter={() => {
        if (sessionRef.current.open) {
          notifyInside(true);
        }
      }}
      onMouseMove={() => {
        if (sessionRef.current.open) {
          notifyInside(true);
        }
      }}
      onMouseLeave={() => {
        insideRef.current = false;
        if (sessionRef.current.open) {
          emitTo("main", "preview-pointer", { inside: false }).catch(() => {});
        }
      }}
    >
      <WindowPreviewPanel
        session={session}
        onActivateWindow={(hwnd) => {
          emitTo("main", "preview-activate-win", { hwnd }).catch(() => {});
        }}
        onCloseWindow={(hwnd) => {
          emitTo("main", "preview-close-win", { hwnd }).catch(() => {});
        }}
        onDismiss={(reason) => {
          emitTo("main", "preview-dismiss", { reason }).catch(() => {});
        }}
      />
    </div>
  );
}
