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

          ctx.save();
          ctx.clearRect(0, 0, cw, ch);

          // 1. Opaque blurred core suppresses sharp unblurred background text while transmitting color
          ctx.globalAlpha = 1.0;
          ctx.fillStyle = isLightRef.current ? "rgba(244, 247, 251, 0.92)" : "rgba(10, 13, 18, 0.92)";
          ctx.fillRect(0, 0, cw, ch);
          ctx.filter = "blur(18px) saturate(142%)";
          ctx.drawImage(off, -24, -8, cw + 48, ch + 16);

          // 2. Spatially varying meniscus refraction along curved perimeter
          if (refractionStrength > 0) {
            const strengthNorm = Math.min(1, refractionStrength / 10);
            const bands = [
              { h: 10, padX: 16, blur: 6.5, alpha: 0.24 * strengthNorm, bright: 1.03 },
              { h: 6, padX: 28, blur: 3.5, alpha: 0.34 * strengthNorm, bright: 1.07 },
              { h: 3, padX: 40, blur: 2.0, alpha: 0.44 * strengthNorm, bright: 1.11 },
            ];

            for (const b of bands) {
              const srcSlice = Math.max(3, Math.round((b.h / ch) * sample.height));
              ctx.filter = `blur(${b.blur}px) saturate(155%) brightness(${b.bright})`;
              ctx.globalAlpha = b.alpha;

              // Top curved meniscus
              ctx.drawImage(off, 0, 0, sample.width, srcSlice, -b.padX, 0, cw + b.padX * 2, b.h);
              // Bottom curved meniscus
              ctx.drawImage(
                off,
                0,
                Math.max(0, sample.height - srcSlice),
                sample.width,
                srcSlice,
                -b.padX,
                ch - b.h,
                cw + b.padX * 2,
                b.h
              );
            }

            // Left & right pill end-cap lensing
            const capW = Math.min(28, Math.round(borderRadius * 0.9));
            const srcCapW = Math.max(6, Math.round((capW / cw) * sample.width));
            ctx.filter = "blur(4px) saturate(155%) brightness(1.06)";
            ctx.globalAlpha = 0.32 * strengthNorm;
            ctx.drawImage(off, 0, 0, srcCapW, sample.height, 0, -4, capW, ch + 8);
            ctx.drawImage(
              off,
              Math.max(0, sample.width - srcCapW),
              0,
              srcCapW,
              sample.height,
              cw - capW,
              -4,
              capW,
              ch + 8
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
  }, [active, refractionStrength, borderRadius, onLumaFlip, onSampleTiming]);

  return (
    <canvas
      ref={canvasRef}
      className="liquid-backdrop-canvas"
      style={{
        borderRadius,
        opacity: Math.max(0.85, 1 - glassOpacity * 0.25),
      }}
    />
  );
}
