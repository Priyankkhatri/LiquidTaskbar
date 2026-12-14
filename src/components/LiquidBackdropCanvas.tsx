import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";

interface BackdropSample {
  width: number;
  height: number;
  avgLuma: number;
  captureUs: number;
  rgbaBase64: string;
}

interface Props {
  active: boolean;
  refractionStrength: number;
  glassOpacity: number;
  borderRadius: number;
  onLumaFlip: (isLightBackdrop: boolean) => void;
  onSampleTiming?: (captureUs: number) => void;
}

export function LiquidBackdropCanvas({
  active,
  refractionStrength,
  glassOpacity,
  borderRadius,
  onLumaFlip,
  onSampleTiming,
}: Props) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const offscreenRef = useRef<HTMLCanvasElement | null>(null);
  const isLightRef = useRef(false);

  useEffect(() => {
    if (!active) return;
    let mounted = true;

    if (!offscreenRef.current) {
      offscreenRef.current = document.createElement("canvas");
    }

    const tick = () => {
      invoke<BackdropSample | null>("get_backdrop_sample")
        .then((sample) => {
          if (!mounted || !sample || !canvasRef.current || !offscreenRef.current) return;
          onSampleTiming?.(sample.captureUs);

          if (!isLightRef.current && sample.avgLuma > 0.62) {
            isLightRef.current = true;
            onLumaFlip(true);
          } else if (isLightRef.current && sample.avgLuma < 0.52) {
            isLightRef.current = false;
            onLumaFlip(false);
          }

          const bin = atob(sample.rgbaBase64);
          const bytes = new Uint8ClampedArray(bin.length);
          for (let i = 0; i < bin.length; i++) {
            bytes[i] = bin.charCodeAt(i);
          }

          const off = offscreenRef.current;
          if (off.width !== sample.width || off.height !== sample.height) {
            off.width = sample.width;
            off.height = sample.height;
          }
          const offCtx = off.getContext("2d");
          if (!offCtx) return;
          offCtx.putImageData(new ImageData(bytes, sample.width, sample.height), 0, 0);

          const canvas = canvasRef.current;
          const cw = canvas.clientWidth || 720;
          const ch = canvas.clientHeight || 60;
          if (canvas.width !== cw || canvas.height !== ch) {
            canvas.width = cw;
            canvas.height = ch;
          }
          const ctx = canvas.getContext("2d");
          if (!ctx) return;

          // 1. Real desktop color transmission (slightly zoomed core for lens thickness)
          ctx.save();
          ctx.clearRect(0, 0, cw, ch);
          ctx.globalAlpha = 0.86;
          ctx.filter = "blur(11px) saturate(145%)";
          ctx.drawImage(off, -14, -5, cw + 28, ch + 10);

          // 2. Optical meniscus edge lensing (top & bottom curved rims refract sharper, condensed edge pixels)
          if (refractionStrength > 0) {
            const band = 7;
            const edgeSlice = Math.max(4, Math.round(sample.height * 0.25));
            ctx.filter = "blur(3.5px) saturate(165%) brightness(1.08)";
            ctx.globalAlpha = Math.min(0.62, 0.24 + refractionStrength * 0.038);

            // Top meniscus: slightly magnified horizontally
            ctx.drawImage(off, 0, 0, sample.width, edgeSlice, -22, 0, cw + 44, band);
            // Bottom meniscus: slightly magnified horizontally
            ctx.drawImage(
              off,
              0,
              Math.max(0, sample.height - edgeSlice),
              sample.width,
              edgeSlice,
              -22,
              ch - band,
              cw + 44,
              band
            );
          }
          ctx.restore();
        })
        .catch(() => {});
    };

    tick();
    const id = setInterval(tick, 90);
    return () => {
      mounted = false;
      clearInterval(id);
    };
  }, [active, refractionStrength, onLumaFlip, onSampleTiming]);

  return (
    <canvas
      ref={canvasRef}
      className="liquid-backdrop-canvas"
      style={{
        borderRadius,
        opacity: Math.max(0.55, 1 - glassOpacity * 0.45),
      }}
    />
  );
}
