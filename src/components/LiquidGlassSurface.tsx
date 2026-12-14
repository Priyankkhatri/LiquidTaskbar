import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { buildDockShaderConfig } from "../graphics/liquidGlassConfig";
import { LiquidGlassRenderer, RenderFrameTimings } from "../graphics/LiquidGlassRenderer";
import { ThemeConfig } from "../types";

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
  onLumaFlip: (isLightBackdrop: boolean) => void;
  onSampleTiming?: (captureUs: number) => void;
  onRenderStats?: (stats: WebglSurfaceStats) => void;
  onFallback: (reason: string) => void;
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
  onLumaFlip,
  onSampleTiming,
  onRenderStats,
  onFallback,
}: Props) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const rendererRef = useRef<LiquidGlassRenderer | null>(null);
  const rgbaBufRef = useRef<Uint8Array | null>(null);
  const isLightRef = useRef(false);
  const activeRef = useRef(active);
  const themeRef = useRef(theme);
  const pointerRef = useRef(pointerNormX);
  const callbacksRef = useRef({ onLumaFlip, onSampleTiming, onRenderStats, onFallback });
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
  callbacksRef.current = { onLumaFlip, onSampleTiming, onRenderStats, onFallback };

  const drawLatest = () => {
    const renderer = rendererRef.current;
    const canvas = canvasRef.current;
    const latest = latestSampleRef.current;
    if (!renderer || !canvas || !latest || renderer.contextLost) return;

    const cw = canvas.clientWidth || 720;
    const ch = canvas.clientHeight || themeRef.current.dockHeight || 60;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const shaderCfg = buildDockShaderConfig(themeRef.current, isLightRef.current);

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

    try {
      rendererRef.current = new LiquidGlassRenderer(canvas, {
        onContextLost: () => {
          if (!disposed) {
            callbacksRef.current.onFallback("WebGL context lost");
          }
        },
        onContextRestored: () => {
          if (!disposed) drawLatest();
        },
      });
    } catch (err) {
      const msg = err instanceof Error ? err.message : "WebGL initialization failed";
      callbacksRef.current.onFallback(msg);
      return;
    }

    const onResize = () => drawLatest();
    window.addEventListener("resize", onResize);

    return () => {
      disposed = true;
      window.removeEventListener("resize", onResize);
      rendererRef.current?.dispose();
      rendererRef.current = null;
    };
  }, []);

  // Fast shader-only re-composite when theme or pointer specular changes without re-sampling desktop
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
    pointerNormX,
  ]);

  // Preserve 11Hz (90ms) native desktop sampling
  useEffect(() => {
    if (!active) return;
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
      style={{ borderRadius: radius }}
    />
  );
}
