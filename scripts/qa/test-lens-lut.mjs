import assert from "node:assert/strict";

function buildLensLut(w, h, strength) {
  const lut = new Int32Array(w * h);
  const k = Math.min(1, Math.max(0, strength / 10));
  for (let y = 0; y < h; y++) {
    const ny = (y / Math.max(1, h - 1)) * 2 - 1;
    const ay = Math.abs(ny);
    const edgeY = ay > 0.45 ? Math.pow((ay - 0.45) / 0.55, 2.0) : 0;
    for (let x = 0; x < w; x++) {
      const nx = (x / Math.max(1, w - 1)) * 2 - 1;
      const ax = Math.abs(nx);
      const edgeX = ax > 0.72 ? Math.pow((ax - 0.72) / 0.28, 2.0) : 0;
      const radial = Math.min(1, edgeY + edgeX * 0.85);
      const sx = Math.round(x - nx * radial * k * 10.0);
      const sy = Math.round(y - ny * radial * k * 4.5);
      const cx = Math.max(0, Math.min(w - 1, sx));
      const cy = Math.max(0, Math.min(h - 1, sy));
      lut[y * w + x] = cy * w + cx;
    }
  }
  return lut;
}

const w = 256;
const h = 24;
const lut = buildLensLut(w, h, 6);
assert.equal(lut.length, w * h);
for (let i = 0; i < lut.length; i++) {
  assert.ok(lut[i] >= 0 && lut[i] < w * h, "LUT index out of bounds");
}
// Central pixel must remain identity (undistorted core)
const centerIdx = 12 * w + 128;
assert.equal(lut[centerIdx], centerIdx, "Center pixel must be undistorted");
// Outer edge pixel must displace inward
assert.notEqual(lut[0], 0, "Corner pixel should displace inward");
console.log("lensLut unit test passed (256x24, center identity, edge inward shift verified)");
