import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";

interface BackdropSample {
  width: number;
  height: number;
  avgLuma: number;
  rgbaBase64: string;
}

interface Props {
  active: boolean;
  refractionStrength: number;
  glassOpacity: number;
  borderRadius: number;
  onLumaFlip: (isLightBackdrop: boolean) => void;
}

export function LiquidBackdropCanvas({
  active,
  refractionStrength,
  glassOpacity,
  borderRadius,
  onLumaFlip,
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

          // Hysteresis prevents flicker on mid-tone wallpapers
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

          ctx.save();
          ctx.globalAlpha = 0.36;
          ctx.filter = "blur(18px) saturate(135%)";
          ctx.drawImage(off, -10, -6, cw + 20, ch + 12);

          // Subtle edge curvature lensing along top & bottom meniscus
          if (refractionStrength > 0) {
            ctx.filter = "blur(8px) saturate(145%)";
            ctx.globalAlpha = Math.min(0.32, refractionStrength * 0.028);
            const band = 6;
            ctx.drawImage(off, 0, 0, sample.width, 3, -6, 0, cw + 12, band);
            ctx.drawImage(
              off,
              0,
              Math.max(0, sample.height - 3),
              sample.width,
              3,
              -6,
              ch - band,
              cw + 12,
              band
            );
          }
          ctx.restore();
        })
        .catch(() => {});
    };

    tick();
    const id = setInterval(tick, 110);
    return () => {
      mounted = false;
      clearInterval(id);
    };
  }, [active, refractionStrength, onLumaFlip]);

  return (
    <canvas
      ref={canvasRef}
      className="liquid-backdrop-canvas"
      style={{
        borderRadius,
        opacity: Math.max(0.35, 1 - glassOpacity * 0.65),
      }}
    />
  );
}
