import assert from "node:assert/strict";
import { performance } from "node:perf_hooks";
import { readFileSync } from "node:fs";

// Parse and execute buildLensLut from src/utils/lensLut.ts (strip TS annotations cleanly)
const src = readFileSync("D:\\LiquidTaskbar\\src\\utils\\lensLut.ts", "utf8")
  .replace(/export function buildLensLut\([^)]*\): Int32Array/, "function buildLensLut(w, h, strength)");
const buildLensLut = new Function(`${src}; return buildLensLut;`)();

const w = 256;
const h = 24;

const t0 = performance.now();
const lut = buildLensLut(w, h, 6);
const lutMs = performance.now() - t0;

// Benchmark Uint32Array remap (n=100 iterations)
const src32 = new Uint32Array(w * h);
const dst32 = new Uint32Array(w * h);
const t1 = performance.now();
for (let iter = 0; iter < 100; iter++) {
  for (let i = 0; i < lut.length; i++) dst32[i] = src32[lut[i]];
}
const remapUs = ((performance.now() - t1) / 100) * 1000;

function sample(x, y) {
  const idx = lut[y * w + x];
  const sx = idx % w;
  const sy = Math.floor(idx / w);
  return { sx, sy, dx: sx - x, dy: sy - y };
}

// 1. Bounds check
for (let i = 0; i < lut.length; i++) {
  assert.ok(lut[i] >= 0 && lut[i] < w * h, `Out of bounds at ${i}`);
}

// 2. Center identity (|ny| <= 0.45 && |nx| <= 0.72)
let centerIdentityCount = 0;
let centerTotal = 0;
for (let y = 7; y <= 16; y++) {
  for (let x = 40; x <= 215; x++) {
    centerTotal++;
    const s = sample(x, y);
    if (s.dx === 0 && s.dy === 0) centerIdentityCount++;
  }
}

// 3. Symmetry & continuity check
let maxStepX = 0;
let maxStepY = 0;
let maxSymErr = 0;
for (let y = 0; y < h; y++) {
  for (let x = 0; x < w; x++) {
    const a = sample(x, y);
    const bx = sample(w - 1 - x, y);
    const by = sample(x, h - 1 - y);
    maxSymErr = Math.max(maxSymErr, Math.abs(a.dx + bx.dx), Math.abs(a.dy + by.dy));
    if (x + 1 < w) {
      const nx = sample(x + 1, y);
      maxStepX = Math.max(maxStepX, Math.abs((nx.sx - a.sx) - 1));
    }
    if (y + 1 < h) {
      const ny = sample(x, y + 1);
      maxStepY = Math.max(maxStepY, Math.abs((ny.sy - a.sy) - 1));
    }
  }
}

console.log(JSON.stringify({
  lutBuildMs: Number(lutMs.toFixed(3)),
  remapAvgUs: Number(remapUs.toFixed(2)),
  centerIdentityRatio: `${centerIdentityCount}/${centerTotal}`,
  centerPixel: sample(128, 12),
  topCenter: sample(128, 0),
  bottomCenter: sample(128, 23),
  leftMid: sample(0, 12),
  rightMid: sample(255, 12),
  topLeftCorner: sample(0, 0),
  maxSymmetryErrorPx: maxSymErr,
  maxAdjacentStepDeltaX: maxStepX,
  maxAdjacentStepDeltaY: maxStepY,
}, null, 2));
