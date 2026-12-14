import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { buildDockShaderConfig } from "../graphics/liquidGlassConfig";
import { LiquidGlassRenderer, RenderFrameTimings } from "../graphics/LiquidGlassRenderer";
import { BlurMode, ThemeConfig } from "../types";

export interface BackdropSample {
  width: number;
  height: number;
  avgLuma: number;
  captureUs: number;
  frameHash?: string;
  rgbaBase64: string;
}

export interface WebglSurfaceStats extends RenderFrameTimings {
  captureUs: number;
  sampleWidth: number;
  sampleHeight: number;
}

interface Props {
  active: boolean;
  theme: Pick<
    ThemeConfig,
    "refractionStrength" | "glassOpacity" | "cornerRadius" | "dockHeight" | "dockMode" | "blurMode"
  >;
  pointerNormX: number;
  veilAlphaOverride?: number | null;
  blurModeOverride?: BlurMode | null;
  contextLostHidden?: boolean;
  forceInitFailure?: boolean;
  isLightBackdrop?: boolean;
  onLumaFlip: (isLightBackdrop: boolean) => void;
  onSampleTiming?: (captureUs: number) => void;
  onRenderStats?: (stats: WebglSurfaceStats) => void;
  onContextLost?: () => void;
  onContextRestored?: () => void;
  onFallback: (reason: string) => void;
}

const MODULE_LIFECYCLE = {
  creations: 0,
  disposals: 0,
  contextLosses: 0,
  restorations: 0,
  activeContexts: 0,
};

export function getWebglLifecycleSnapshot() {
  return { ...MODULE_LIFECYCLE };
}

function decodeBase64Into(b64: string, existing: Uint8Array | null, neededLen: number): Uint8Array {
  const bin = atob(b64);
  const out = existing && existing.length === neededLen ? existing : new Uint8Array(neededLen);
  const n = Math.min(bin.length, neededLen);
  for (let i = 0; i < n; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

/**
 * Hosts a single reusable WebGL 1 LiquidGlassRenderer behind the dock UI.
 * Falls back cleanly to Canvas 2D via `onFallback` if WebGL init or shader compile fails
 * or if the GPU context is lost without recovery.
 */
export function LiquidGlassSurface({
  active,
  theme,
  pointerNormX,
  veilAlphaOverride,
  blurModeOverride,
  contextLostHidden = false,
  forceInitFailure = false,
  isLightBackdrop = false,
  onLumaFlip,
  onSampleTiming,
  onRenderStats,
  onContextLost,
  onContextRestored,
  onFallback,
}: Props) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const rendererRef = useRef<LiquidGlassRenderer | null>(null);
  const rgbaBufRef = useRef<Uint8Array | null>(null);
  const isLightRef = useRef(isLightBackdrop);
  isLightRef.current = isLightBackdrop;
  const activeRef = useRef(active);
  const themeRef = useRef(theme);
  const pointerRef = useRef(pointerNormX);
  const overridesRef = useRef({ veilAlphaOverride, blurModeOverride });
  const callbacksRef = useRef({
    onLumaFlip,
    onSampleTiming,
    onRenderStats,
    onContextLost,
    onContextRestored,
    onFallback,
  });
  const latestSampleRef = useRef<{
    rgba: Uint8Array;
    width: number;
    height: number;
    frameHash: string;
    captureUs: number;
  } | null>(null);

  activeRef.current = active;
  themeRef.current = theme;
  pointerRef.current = pointerNormX;
  overridesRef.current = { veilAlphaOverride, blurModeOverride };
  callbacksRef.current = {
    onLumaFlip,
    onSampleTiming,
    onRenderStats,
    onContextLost,
    onContextRestored,
    onFallback,
  };

  const drawLatest = () => {
    const renderer = rendererRef.current;
    const canvas = canvasRef.current;
    const latest = latestSampleRef.current;
    if (!renderer || !canvas || !latest || renderer.contextLost) return;

    const cw = canvas.clientWidth || 720;
    const ch = canvas.clientHeight || themeRef.current.dockHeight || 60;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const shaderCfg = buildDockShaderConfig(themeRef.current, isLightRef.current, {
      veilAlphaOverride: overridesRef.current.veilAlphaOverride,
      blurModeOverride: overridesRef.current.blurModeOverride,
    });

    const timings = renderer.renderFrame({
      rgba: latest.rgba,
      sampleWidth: latest.width,
      sampleHeight: latest.height,
      frameHash: latest.frameHash,
      cssWidth: cw,
      cssHeight: ch,
      dpr,
      config: shaderCfg,
      pointerNormX: pointerRef.current,
    });
    if (timings) {
      callbacksRef.current.onRenderStats?.({
        ...timings,
        captureUs: latest.captureUs,
        sampleWidth: latest.width,
        sampleHeight: latest.height,
      });
    }
  };

  // Single reusable WebGL context created once for component lifetime
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    let disposed = false;

    if (forceInitFailure) {
      callbacksRef.current.onFallback("Simulated WebGL initialization failure");
      return;
    }

    try {
      const instance = new LiquidGlassRenderer(canvas, {
        onContextLost: () => {
          MODULE_LIFECYCLE.contextLosses += 1;
          if (!disposed) {
            if (callbacksRef.current.onContextLost) {
              callbacksRef.current.onContextLost();
            } else {
              callbacksRef.current.onFallback("WebGL context lost");
            }
          }
        },
        onContextRestored: () => {
          MODULE_LIFECYCLE.restorations += 1;
          if (!disposed) {
            callbacksRef.current.onContextRestored?.();
            drawLatest();
          }
        },
      });
      rendererRef.current = instance;
      MODULE_LIFECYCLE.creations += 1;
      MODULE_LIFECYCLE.activeContexts += 1;
    } catch (err) {
      const msg = err instanceof Error ? err.message : "WebGL initialization failed";
      callbacksRef.current.onFallback(msg);
      return;
    }

    const onResize = () => drawLatest();
    window.addEventListener("resize", onResize);

    const ro = typeof ResizeObserver !== "undefined" ? new ResizeObserver(() => drawLatest()) : null;
    ro?.observe(canvas);

    let loseExt: WEBGL_lose_context | null = null;
    if (import.meta.env.DEV) {
      loseExt = rendererRef.current.gl.getExtension("WEBGL_lose_context");
      (window as unknown as Record<string, unknown>).__LIQUID_WEBGL_QA__ = {
        loseContext: () => loseExt?.loseContext(),
        restoreContext: () => loseExt?.restoreContext(),
        getState: () => ({
          ...MODULE_LIFECYCLE,
          ...(rendererRef.current?.getDebugState() ?? { disposed: true }),
        }),
      };
    }

    return () => {
      disposed = true;
      window.removeEventListener("resize", onResize);
      ro?.disconnect();
      if (rendererRef.current) {
        rendererRef.current.dispose();
        rendererRef.current = null;
        MODULE_LIFECYCLE.disposals += 1;
        MODULE_LIFECYCLE.activeContexts = Math.max(0, MODULE_LIFECYCLE.activeContexts - 1);
      }
      if (import.meta.env.DEV) {
        delete (window as unknown as Record<string, unknown>).__LIQUID_WEBGL_QA__;
      }
    };
  }, [forceInitFailure]);

  // Fast shader-only re-composite when theme, overrides, or pointer specular changes
  useEffect(() => {
    if (active) {
      drawLatest();
    }
  }, [
    active,
    theme.refractionStrength,
    theme.glassOpacity,
    theme.cornerRadius,
    theme.dockHeight,
    theme.dockMode,
    theme.blurMode,
    veilAlphaOverride,
    blurModeOverride,
    pointerNormX,
  ]);

  // Preserve 11Hz (90ms) native desktop sampling
  useEffect(() => {
    if (!active || forceInitFailure) return;
    let mounted = true;
    let inFlight = false;

    const tick = () => {
      if (inFlight || !rendererRef.current || rendererRef.current.contextLost) return;
      inFlight = true;
      invoke<BackdropSample | null>("get_backdrop_sample")
        .then((sample) => {
          inFlight = false;
          if (!mounted || !sample) return;
          callbacksRef.current.onSampleTiming?.(sample.captureUs);

          if (!isLightRef.current && sample.avgLuma > 0.62) {
            isLightRef.current = true;
            callbacksRef.current.onLumaFlip(true);
          } else if (isLightRef.current && sample.avgLuma < 0.52) {
            isLightRef.current = false;
            callbacksRef.current.onLumaFlip(false);
          }

          const needed = sample.width * sample.height * 4;
          const prev = latestSampleRef.current;
          const sameFrame =
            Boolean(sample.frameHash) &&
            prev !== null &&
            prev.frameHash === sample.frameHash &&
            prev.width === sample.width &&
            prev.height === sample.height;

          if (!sameFrame) {
            const bytes = decodeBase64Into(sample.rgbaBase64, rgbaBufRef.current, needed);
            rgbaBufRef.current = bytes;
            latestSampleRef.current = {
              rgba: bytes,
              width: sample.width,
              height: sample.height,
              frameHash: sample.frameHash || `${sample.width}x${sample.height}:${sample.captureUs}`,
              captureUs: sample.captureUs,
            };
            drawLatest();
          } else if (prev) {
            prev.captureUs = sample.captureUs;
          }
        })
        .catch(() => {
          inFlight = false;
        });
    };

    tick();
    const id = setInterval(tick, 90);
    return () => {
      mounted = false;
      clearInterval(id);
    };
  }, [active]);

  const radius = theme.dockMode === "appbar" ? 0 : theme.cornerRadius;

  return (
    <canvas
      ref={canvasRef}
      className="liquid-backdrop-canvas"
      style={{ borderRadius: radius, opacity: contextLostHidden ? 0 : 1 }}
    />
  );
}
