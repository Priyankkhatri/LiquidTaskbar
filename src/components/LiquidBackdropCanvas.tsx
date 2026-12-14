import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { buildLensLut } from "../utils/lensLut";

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
  isLightBackdrop: boolean;
  onLumaFlip: (isLightBackdrop: boolean) => void;
  onSampleTiming?: (captureUs: number) => void;
}

export function LiquidBackdropCanvas({
  active,
  refractionStrength,
  glassOpacity,
  borderRadius,
  isLightBackdrop,
  onLumaFlip,
  onSampleTiming,
}: Props) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const offscreenRef = useRef<HTMLCanvasElement | null>(null);
  const lutRef = useRef<{ w: number; h: number; strength: number; lut: Int32Array } | null>(null);
  const warpedBufRef = useRef<Uint8ClampedArray<ArrayBuffer> | null>(null);
  const isLightRef = useRef(isLightBackdrop);
  isLightRef.current = isLightBackdrop;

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
          const srcBytes = new Uint8ClampedArray(bin.length);
          for (let i = 0; i < bin.length; i++) {
            srcBytes[i] = bin.charCodeAt(i);
          }

          // Precompute 256x24 UV refraction LUT once per dimension/strength change
          if (
            refractionStrength > 0 &&
            (!lutRef.current ||
              lutRef.current.w !== sample.width ||
              lutRef.current.h !== sample.height ||
              lutRef.current.strength !== refractionStrength)
          ) {
            lutRef.current = {
              w: sample.width,
              h: sample.height,
              strength: refractionStrength,
              lut: buildLensLut(sample.width, sample.height, refractionStrength),
            };
          }

          let displayBytes: Uint8ClampedArray<ArrayBuffer> = srcBytes;
          if (refractionStrength > 0 && lutRef.current) {
            const needed = srcBytes.length;
            if (!warpedBufRef.current || warpedBufRef.current.length !== needed) {
              warpedBufRef.current = new Uint8ClampedArray(new ArrayBuffer(needed));
            }
            const dst = warpedBufRef.current;
            const lut = lutRef.current.lut;
            const src32 = new Uint32Array(srcBytes.buffer);
            const dst32 = new Uint32Array(dst.buffer);
            for (let i = 0; i < lut.length; i++) {
              dst32[i] = src32[lut[i]];
            }
            displayBytes = dst;
          }

          const off = offscreenRef.current;
          if (off.width !== sample.width || off.height !== sample.height) {
            off.width = sample.width;
            off.height = sample.height;
          }
          const offCtx = off.getContext("2d");
          if (!offCtx) return;
          offCtx.putImageData(
            new ImageData(displayBytes, sample.width, sample.height),
            0,
            0
          );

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

          // 1. Spatially varying core diffusion (14px preserves optical depth & reduces bright cloudiness without increasing opacity)
          ctx.globalAlpha = 1.0;
          ctx.fillStyle = isLightRef.current ? "rgba(244, 247, 251, 0.85)" : "rgba(10, 13, 18, 0.90)";
          ctx.fillRect(0, 0, cw, ch);
          ctx.filter = "blur(14px) saturate(148%)";
          ctx.drawImage(off, -16, -5, cw + 32, ch + 10);

          // 2. Crisp meniscus edge bands sample the UV-warped edge pixels
          if (refractionStrength > 0) {
            const strengthNorm = Math.min(1, refractionStrength / 10);
            const bands = [
              { h: 10, blur: 5.0, alpha: 0.30 * strengthNorm, bright: 1.03 },
              { h: 5, blur: 2.2, alpha: 0.46 * strengthNorm, bright: 1.08 },
            ];
            for (const b of bands) {
              const srcSlice = Math.max(3, Math.round((b.h / ch) * sample.height));
              ctx.filter = `blur(${b.blur}px) saturate(155%) brightness(${b.bright})`;
              ctx.globalAlpha = b.alpha;
              ctx.drawImage(off, 0, 0, sample.width, srcSlice, 0, 0, cw, b.h);
              ctx.drawImage(
                off,
                0,
                Math.max(0, sample.height - srcSlice),
                sample.width,
                srcSlice,
                0,
                ch - b.h,
                cw,
                b.h
              );
            }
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
