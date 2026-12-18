import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { buildDockShaderConfig } from "../graphics/liquidGlassConfig";
import {
  LiquidGlassRenderer,
  RenderFrameTimings,
  TriadCapsuleDraw,
} from "../graphics/LiquidGlassRenderer";
import type { ShaderHoverState } from "../motion/AnimationController";
import { BlurMode, ThemeConfig } from "../types";
import { parseBackdropBinaryPacket } from "../utils/backdropBinary";
import { computeBackdropPollIntervalMs } from "../utils/backdropCadence";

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
  pointerNormX?: number;
  pointerNormXRef?: { current: number };
  getShaderHoverState?: () => ShaderHoverState;
  onRegisterPointerRedraw?: (redraw: (() => void) | null) => void;
  surfaceKind?: "dock" | "preview";
  capsules?: TriadCapsuleDraw[];
  getDynamicCapsules?: () => TriadCapsuleDraw[] | null;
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

/**
 * Hosts a single reusable WebGL 1 LiquidGlassRenderer behind the dock UI.
 * Falls back cleanly to Canvas 2D via `onFallback` if WebGL init or shader compile fails
 * or if the GPU context is lost without recovery.
 */
export function LiquidGlassSurface({
  active,
  theme,
  pointerNormX = 0,
  pointerNormXRef,
  getShaderHoverState,
  onRegisterPointerRedraw,
  surfaceKind = "dock",
  capsules,
  getDynamicCapsules,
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
  const lastSeqRef = useRef<number>(0);
  const isLightRef = useRef(isLightBackdrop);
  isLightRef.current = isLightBackdrop;
  const activeRef = useRef(active);
  const themeRef = useRef(theme);
  const pointerRef = useRef(pointerNormX);
  const capsulesRef = useRef(capsules);
  capsulesRef.current = capsules;
  const getDynamicCapsulesRef = useRef(getDynamicCapsules);
  getDynamicCapsulesRef.current = getDynamicCapsules;
  const overridesRef = useRef({ veilAlphaOverride, blurModeOverride, surfaceKind });
  const callbacksRef = useRef({
    onLumaFlip,
    onSampleTiming,
    onRenderStats,
    onContextLost,
    onContextRestored,
    onFallback,
    onRegisterPointerRedraw,
    getShaderHoverState,
  });
  const latestSampleRef = useRef<{
    rgba: Uint8Array;
    width: number;
    height: number;
    frameHash: string;
    captureUs: number;
  } | null>(null);
  const perfStatsRef = useRef({
    ticks: 0,
    inFlightSkips: 0,
    unchangedFrames: 0,
    changedFrames: 0,
    lastPresentMs: 0,
    lastChangedPresentMs: 0,
    recent: [] as Array<{
      tsEpoch: number;
      tCall: number;
      tRes: number;
      tPresent: number;
      captureUs: number;
      ipcMs: number;
      decodeMs: number;
      renderMs: number;
      gapMs: number;
      changedGapMs: number;
      submitTotalUs: number;
      gpuElapsedUs: number | null;
      changed: boolean;
      cxNorm: number;
    }>,
  });

  activeRef.current = active;
  themeRef.current = theme;
  pointerRef.current = pointerNormXRef ? pointerNormXRef.current : pointerNormX;
  overridesRef.current = { veilAlphaOverride, blurModeOverride, surfaceKind };
  callbacksRef.current = {
    onLumaFlip,
    onSampleTiming,
    onRenderStats,
    onContextLost,
    onContextRestored,
    onFallback,
    onRegisterPointerRedraw,
    getShaderHoverState,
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
      surfaceKind: overridesRef.current.surfaceKind,
    });

    const hoverState = callbacksRef.current.getShaderHoverState?.();
    const pNorm = hoverState ? hoverState.normX : pointerNormXRef ? pointerNormXRef.current : pointerRef.current;
    const timings = renderer.renderFrame({
      rgba: latest.rgba,
      sampleWidth: latest.width,
      sampleHeight: latest.height,
      frameHash: latest.frameHash,
      cssWidth: cw,
      cssHeight: ch,
      dpr,
      config: shaderCfg,
      pointerNormX: pNorm,
      hoverMix: hoverState ? hoverState.mix : 0,
      hoverIntensity: hoverState ? hoverState.intensity : 0.55,
      capsules: getDynamicCapsulesRef.current?.() ?? capsulesRef.current,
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
    callbacksRef.current.onRegisterPointerRedraw?.(() => {
      if (activeRef.current) drawLatest();
    });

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
      (window as unknown as Record<string, unknown>).__LIQUID_BACKDROP_PERF__ = {
        reset: () => {
          perfStatsRef.current.ticks = 0;
          perfStatsRef.current.inFlightSkips = 0;
          perfStatsRef.current.unchangedFrames = 0;
          perfStatsRef.current.changedFrames = 0;
          perfStatsRef.current.lastPresentMs = 0;
          perfStatsRef.current.lastChangedPresentMs = 0;
          perfStatsRef.current.recent = [];
        },
        snapshot: () => ({
          ticks: perfStatsRef.current.ticks,
          inFlightSkips: perfStatsRef.current.inFlightSkips,
          unchangedFrames: perfStatsRef.current.unchangedFrames,
          changedFrames: perfStatsRef.current.changedFrames,
          recent: perfStatsRef.current.recent.slice(),
        }),
      };
    }

    return () => {
      disposed = true;
      callbacksRef.current.onRegisterPointerRedraw?.(null);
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
        delete (window as unknown as Record<string, unknown>).__LIQUID_BACKDROP_PERF__;
      }
    };
  }, [forceInitFailure]);

  // Fast shader-only re-composite when theme, overrides, luma polarity, or pointer specular changes
  useEffect(() => {
    if (active) {
      drawLatest();
    }
  }, [
    active,
    isLightBackdrop,
    theme.refractionStrength,
    theme.glassOpacity,
    theme.cornerRadius,
    theme.dockHeight,
    theme.dockMode,
    theme.blurMode,
    veilAlphaOverride,
    blurModeOverride,
    pointerNormX,
    capsules,
  ]);

  // Vsync-paced (requestAnimationFrame) binary backdrop acquisition with adaptive idle backoff
  useEffect(() => {
    if (!active || forceInitFailure) return;
    let mounted = true;
    let inFlight = false;
    let rafId = 0;
    let timerId = 0;
    let unchangedStreak = 0;

    const scheduleNext = (delayMs: number) => {
      if (!mounted) return;
      if (delayMs > 0) {
        timerId = window.setTimeout(() => {
          timerId = 0;
          if (mounted) rafId = window.requestAnimationFrame(pump);
        }, delayMs);
      } else {
        rafId = window.requestAnimationFrame(pump);
      }
    };

    const pump = () => {
      rafId = 0;
      if (!mounted) return;

      if (inFlight) {
        if (import.meta.env.DEV) perfStatsRef.current.inFlightSkips += 1;
        scheduleNext(0);
        return;
      }
      if (!rendererRef.current || rendererRef.current.contextLost) {
        scheduleNext(100);
        return;
      }

      inFlight = true;
      if (import.meta.env.DEV) perfStatsRef.current.ticks += 1;
      const tCall = performance.now();
      invoke<ArrayBuffer>("get_backdrop_binary", { lastSeq: lastSeqRef.current })
        .then((buf) => {
          inFlight = false;
          if (!mounted) return;
          const pkt = parseBackdropBinaryPacket(buf);
          if (!pkt) {
            scheduleNext(50);
            return;
          }
          const tRes = performance.now();
          callbacksRef.current.onSampleTiming?.(pkt.captureUs);

          if (!isLightRef.current && pkt.avgLuma > 0.62) {
            isLightRef.current = true;
            callbacksRef.current.onLumaFlip(true);
          } else if (isLightRef.current && pkt.avgLuma < 0.52) {
            isLightRef.current = false;
            callbacksRef.current.onLumaFlip(false);
          }

          const changed = pkt.rgba !== null && pkt.seq !== lastSeqRef.current;
          if (changed && pkt.rgba) {
            unchangedStreak = 0;
            lastSeqRef.current = pkt.seq;
            latestSampleRef.current = {
              rgba: pkt.rgba,
              width: pkt.width,
              height: pkt.height,
              frameHash: String(pkt.seq),
              captureUs: pkt.captureUs,
            };
            drawLatest();
            if (import.meta.env.DEV) perfStatsRef.current.changedFrames += 1;
          } else {
            unchangedStreak = Math.min(unchangedStreak + 1, 1000);
            if (latestSampleRef.current) {
              latestSampleRef.current.captureUs = pkt.captureUs;
            }
            if (import.meta.env.DEV) perfStatsRef.current.unchangedFrames += 1;
          }

          if (import.meta.env.DEV) {
            const tPresent = performance.now();
            const ps = perfStatsRef.current;
            const gapMs = ps.lastPresentMs > 0 ? tPresent - ps.lastPresentMs : 0;
            ps.lastPresentMs = tPresent;
            let changedGapMs = 0;
            if (changed) {
              changedGapMs = ps.lastChangedPresentMs > 0 ? tPresent - ps.lastChangedPresentMs : 0;
              ps.lastChangedPresentMs = tPresent;
            }
            let cxNorm = -1;
            const cur = latestSampleRef.current;
            if (cur && cur.rgba.length > 0 && cur.width > 0 && cur.height > 0) {
              const midY = Math.floor(cur.height / 2);
              let sumX = 0;
              let wSum = 0;
              for (let x = 0; x < cur.width; x++) {
                const idx = (midY * cur.width + x) * 4;
                const mag = Math.max(0, cur.rgba[idx] + cur.rgba[idx + 2] - 2 * cur.rgba[idx + 1]);
                if (mag > 80) {
                  sumX += x * mag;
                  wSum += mag;
                }
              }
              if (wSum > 0) cxNorm = sumX / wSum / cur.width;
            }
            const dbg = rendererRef.current?.getDebugState();
            ps.recent.push({
              tsEpoch: Date.now(),
              tCall,
              tRes,
              tPresent,
              captureUs: pkt.captureUs,
              ipcMs: +(tRes - tCall).toFixed(2),
              decodeMs: 0,
              renderMs: +(tPresent - tRes).toFixed(2),
              gapMs: +gapMs.toFixed(2),
              changedGapMs: +changedGapMs.toFixed(2),
              submitTotalUs: rendererRef.current ? Math.round((tPresent - tRes) * 1000) : 0,
              gpuElapsedUs: (dbg as { lastGpuElapsedUs?: number | null } | undefined)?.lastGpuElapsedUs ?? null,
              changed,
              cxNorm: +cxNorm.toFixed(4),
            });
            if (ps.recent.length > 400) ps.recent.shift();
          }

          const pointerActive =
            (callbacksRef.current.getShaderHoverState?.()?.intensity ?? 0) > 0.02;
          scheduleNext(computeBackdropPollIntervalMs(unchangedStreak, pointerActive));
        })
        .catch(() => {
          inFlight = false;
          scheduleNext(100);
        });
    };

    rafId = window.requestAnimationFrame(pump);
    return () => {
      mounted = false;
      if (rafId) window.cancelAnimationFrame(rafId);
      if (timerId) window.clearTimeout(timerId);
    };
  }, [active, forceInitFailure]);

  const radius = theme.dockMode === "appbar" ? 0 : theme.cornerRadius;

  return (
    <canvas
      ref={canvasRef}
      className="liquid-backdrop-canvas"
      style={{ borderRadius: radius, opacity: contextLostHidden ? 0 : 1 }}
    />
  );
}
