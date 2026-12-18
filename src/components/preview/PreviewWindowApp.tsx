import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { emitTo, listen } from "@tauri-apps/api/event";
import { PreviewSessionPayload, ThemeConfig } from "../../types";
import { LiquidGlassSurface } from "../LiquidGlassSurface";
import { WindowPreviewPanel } from "./WindowPreviewPanel";

const DEFAULT_PREVIEW_THEME: Pick<
  ThemeConfig,
  "refractionStrength" | "glassOpacity" | "cornerRadius" | "dockHeight" | "dockMode" | "blurMode"
> = {
  refractionStrength: 8,
  glassOpacity: 0.03,
  cornerRadius: 20,
  dockHeight: 220,
  dockMode: "floating",
  blurMode: "acrylic",
};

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
  const [previewIsLight, setPreviewIsLight] = useState(false);
  const [webglFallback, setWebglFallback] = useState(false);
  const sessionRef = useRef(session);
  sessionRef.current = session;
  const insideRef = useRef(false);
  const pointerNormXRef = useRef(0);
  const hoverMixRef = useRef(0);
  const shaderRedrawRef = useRef<(() => void) | null>(null);

  useEffect(() => {
    setPreviewIsLight(session.isLightBackdrop);
  }, [session.requestId, session.isLightBackdrop]);

  const effectiveTheme = useMemo(
    () => ({
      refractionStrength: session.theme?.refractionStrength ?? DEFAULT_PREVIEW_THEME.refractionStrength,
      glassOpacity: session.theme?.glassOpacity ?? DEFAULT_PREVIEW_THEME.glassOpacity,
      cornerRadius: session.theme?.cornerRadius ?? DEFAULT_PREVIEW_THEME.cornerRadius,
      dockHeight: DEFAULT_PREVIEW_THEME.dockHeight,
      dockMode: session.theme?.dockMode ?? DEFAULT_PREVIEW_THEME.dockMode,
      blurMode: session.theme?.blurMode ?? DEFAULT_PREVIEW_THEME.blurMode,
    }),
    [session.theme],
  );

  const getShaderHoverState = useCallback(
    () => ({
      active: hoverMixRef.current > 0.01,
      normX: pointerNormXRef.current,
      mix: hoverMixRef.current,
      intensity: session.motionProfile === "subtle" ? 0.35 : session.motionProfile === "balanced" ? 0.55 : 0.72,
    }),
    [session.motionProfile],
  );

  const handleLumaFlip = useCallback((light: boolean) => {
    setPreviewIsLight(light);
  }, []);

  const handleFallback = useCallback(() => {
    setWebglFallback(true);
  }, []);

  const handleRegisterRedraw = useCallback((fn: (() => void) | null) => {
    shaderRedrawRef.current = fn;
  }, []);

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

  const isVisible = session.open && session.windows.length > 0;
  const effectiveSession = useMemo(
    () => ({ ...session, isLightBackdrop: previewIsLight }),
    [session, previewIsLight],
  );

  return (
    <div
      className="window-preview-shell"
      onMouseEnter={() => {
        hoverMixRef.current = 0.85;
        shaderRedrawRef.current?.();
        if (sessionRef.current.open) {
          notifyInside(true);
        }
      }}
      onMouseMove={(e) => {
        const w = Math.max(1, window.innerWidth);
        pointerNormXRef.current = Math.max(-1, Math.min(1, (e.clientX / w) * 2 - 1));
        hoverMixRef.current = 0.9;
        shaderRedrawRef.current?.();
        if (sessionRef.current.open) {
          notifyInside(true);
        }
      }}
      onMouseLeave={() => {
        insideRef.current = false;
        hoverMixRef.current = 0;
        shaderRedrawRef.current?.();
        if (sessionRef.current.open) {
          emitTo("main", "preview-pointer", { inside: false }).catch(() => {});
        }
      }}
    >
      <div
        className={`preview-glass-frame ${isVisible ? "is-open" : "is-hidden"} ${!webglFallback ? "has-webgl-glass" : "is-css-fallback"}`}
      >
        {!webglFallback && (
          <div className="preview-glass-surface-layer" aria-hidden="true">
            <LiquidGlassSurface
              active={isVisible}
              surfaceKind="preview"
              theme={effectiveTheme}
              pointerNormXRef={pointerNormXRef}
              getShaderHoverState={getShaderHoverState}
              onRegisterPointerRedraw={handleRegisterRedraw}
              isLightBackdrop={previewIsLight}
              onLumaFlip={handleLumaFlip}
              onFallback={handleFallback}
            />
          </div>
        )}
        <WindowPreviewPanel
          session={effectiveSession}
          webglGlass={!webglFallback}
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
    </div>
  );
}
