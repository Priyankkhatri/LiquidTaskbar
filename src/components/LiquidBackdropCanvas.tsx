import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { parseBackdropBinaryPacket } from "../utils/backdropBinary";
import { computeBackdropPollIntervalMs } from "../utils/backdropCadence";
import { buildLensLut } from "../utils/lensLut";

import { TriadCapsuleDraw } from "../graphics/LiquidGlassRenderer";

interface Props {
  active: boolean;
  refractionStrength: number;
  glassOpacity: number;
  borderRadius: number;
  isLightBackdrop: boolean;
  capsules?: TriadCapsuleDraw[];
  getDynamicCapsules?: () => TriadCapsuleDraw[] | null;
  onLumaFlip: (isLightBackdrop: boolean) => void;
  onSampleTiming?: (captureUs: number) => void;
}

export function LiquidBackdropCanvas({
  active,
  refractionStrength,
  glassOpacity,
  borderRadius,
  isLightBackdrop,
  capsules,
  getDynamicCapsules,
  onLumaFlip,
  onSampleTiming,
}: Props) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const offscreenRef = useRef<HTMLCanvasElement | null>(null);
  const offImageDataRef = useRef<ImageData | null>(null);
  const lutRef = useRef<{ w: number; h: number; strength: number; lut: Int32Array } | null>(null);
  const lastSeqRef = useRef<number>(0);
  const lastPayloadRef = useRef<{
    rgba: Uint8Array;
    w: number;
    h: number;
    seq: number;
  } | null>(null);
  const lastCompositeRef = useRef<{ seq: number; strength: number; cw: number; ch: number } | null>(null);
  const isLightRef = useRef(isLightBackdrop);
  isLightRef.current = isLightBackdrop;
  const capsulesRef = useRef(capsules);
  capsulesRef.current = capsules;
  const getDynamicCapsulesRef = useRef(getDynamicCapsules);
  getDynamicCapsulesRef.current = getDynamicCapsules;
  const callbacksRef = useRef({ onLumaFlip, onSampleTiming });
  callbacksRef.current = { onLumaFlip, onSampleTiming };

  useEffect(() => {
    if (!active) return;
    let mounted = true;
    let inFlight = false;
    let rafId = 0;

    if (!offscreenRef.current) {
      offscreenRef.current = document.createElement("canvas");
    }

    const composite = (srcBytes: Uint8Array, w: number, h: number, seq: number) => {
      const canvas = canvasRef.current;
      const off = offscreenRef.current;
      if (!canvas || !off) return;
      const cw = canvas.clientWidth || 720;
      const ch = canvas.clientHeight || 60;
      const prevComp = lastCompositeRef.current;
      if (
        prevComp &&
        prevComp.seq === seq &&
        prevComp.strength === refractionStrength &&
        prevComp.cw === cw &&
        prevComp.ch === ch
      ) {
        return;
      }

      if (refractionStrength > 0 && (!lutRef.current || lutRef.current.w !== w || lutRef.current.h !== h || lutRef.current.strength !== refractionStrength)) {
        lutRef.current = {
          w,
          h,
          strength: refractionStrength,
          lut: buildLensLut(w, h, refractionStrength),
        };
      }

      if (off.width !== w || off.height !== h) {
        off.width = w;
        off.height = h;
      }
      const offCtx = off.getContext("2d");
      if (!offCtx) return;

      if (!offImageDataRef.current || offImageDataRef.current.width !== w || offImageDataRef.current.height !== h) {
        offImageDataRef.current = offCtx.createImageData(w, h);
      }
      const imgData = offImageDataRef.current;
      if (refractionStrength > 0 && lutRef.current) {
        const lut = lutRef.current.lut;
        const src32 = new Uint32Array(srcBytes.buffer, srcBytes.byteOffset, w * h);
        const dst32 = new Uint32Array(imgData.data.buffer, imgData.data.byteOffset, w * h);
        for (let i = 0; i < lut.length; i++) {
          dst32[i] = src32[lut[i]];
        }
      } else {
        imgData.data.set(srcBytes);
      }
      offCtx.putImageData(imgData, 0, 0);

      if (canvas.width !== cw || canvas.height !== ch) {
        canvas.width = cw;
        canvas.height = ch;
      }
      const ctx = canvas.getContext("2d");
      if (!ctx) return;

      ctx.save();
      ctx.clearRect(0, 0, cw, ch);

      const caps = getDynamicCapsulesRef.current?.() ?? capsulesRef.current;
      if (caps && caps.length > 0) {
        ctx.beginPath();
        for (const cap of caps) {
          if (cap.width <= 0 || cap.height <= 0) continue;
          const x = cap.centerX - cap.width * 0.5;
          const y = cap.centerY - cap.height * 0.5;
          const r = Math.min(cap.radius, cap.width * 0.5, cap.height * 0.5);
          ctx.moveTo(x + r, y);
          ctx.arcTo(x + cap.width, y, x + cap.width, y + cap.height, r);
          ctx.arcTo(x + cap.width, y + cap.height, x, y + cap.height, r);
          ctx.arcTo(x, y + cap.height, x, y, r);
          ctx.arcTo(x, y, x + cap.width, y, r);
          ctx.closePath();
        }
        ctx.clip();
      }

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
          const srcSlice = Math.max(3, Math.round((b.h / ch) * h));
          ctx.filter = `blur(${b.blur}px) saturate(155%) brightness(${b.bright})`;
          ctx.globalAlpha = b.alpha;
          ctx.drawImage(off, 0, 0, w, srcSlice, 0, 0, cw, b.h);
          ctx.drawImage(off, 0, Math.max(0, h - srcSlice), w, srcSlice, 0, ch - b.h, cw, b.h);
        }
      }

      ctx.restore();
      lastCompositeRef.current = {
        seq,
        strength: refractionStrength,
        cw,
        ch,
      };
    };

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
        scheduleNext(0);
        return;
      }
      inFlight = true;

      invoke<ArrayBuffer>("get_backdrop_binary", { lastSeq: lastSeqRef.current })
        .then((buf) => {
          inFlight = false;
          if (!mounted) return;
          const pkt = parseBackdropBinaryPacket(buf);
          if (!pkt) {
            scheduleNext(50);
            return;
          }
          callbacksRef.current.onSampleTiming?.(pkt.captureUs);

          if (!isLightRef.current && pkt.avgLuma > 0.62) {
            isLightRef.current = true;
            callbacksRef.current.onLumaFlip(true);
          } else if (isLightRef.current && pkt.avgLuma < 0.52) {
            isLightRef.current = false;
            callbacksRef.current.onLumaFlip(false);
          }

          if (pkt.rgba && pkt.seq !== lastSeqRef.current) {
            unchangedStreak = 0;
            lastSeqRef.current = pkt.seq;
            lastPayloadRef.current = {
              rgba: pkt.rgba,
              w: pkt.width,
              h: pkt.height,
              seq: pkt.seq,
            };
            composite(pkt.rgba, pkt.width, pkt.height, pkt.seq);
          } else {
            unchangedStreak = Math.min(unchangedStreak + 1, 1000);
            if (lastPayloadRef.current) {
              // If refractionStrength or dock size changed while backdrop was static, re-composite cached buffer
              const p = lastPayloadRef.current;
              composite(p.rgba, p.w, p.h, p.seq);
            }
          }
          scheduleNext(computeBackdropPollIntervalMs(unchangedStreak, false));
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
  }, [active, refractionStrength, borderRadius]);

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
