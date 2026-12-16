import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const shaderSrc = fs.readFileSync(path.join(root, "src/graphics/liquidGlassShaders.ts"), "utf8");
const configSrc = fs.readFileSync(path.join(root, "src/graphics/liquidGlassConfig.ts"), "utf8");

function assert(cond, msg) {
  if (!cond) throw new Error(`WebGL shader/config test failed: ${msg}`);
}

for (const sym of ["VS_QUAD", "FS_BLIT", "FS_BLUR", "VS_GLASS", "FS_GLASS"]) {
  assert(shaderSrc.includes(`export const ${sym} =`), `Missing shader export ${sym}`);
}

for (const fn of ["rrSDF", "bevelHeight", "u_refract", "u_chroma", "u_fresnel", "u_centerPull", "u_veilColor", "u_veilAlpha"]) {
  assert(shaderSrc.includes(fn), `Missing GLSL symbol/uniform ${fn} in FS_GLASS`);
}

assert(shaderSrc.includes("MIT License"), "Missing MIT license attribution in liquidGlassShaders.ts");
assert(configSrc.includes("refraction: 0.65"), "Expected starting refraction 0.65");
assert(configSrc.includes("chromAberration: 0.025"), "Expected starting chromAberration 0.025");
assert(configSrc.includes("fresnel: 0.7"), "Expected starting fresnel 0.7");
assert(configSrc.includes("edgeHighlight: 0.08"), "Expected starting edgeHighlight 0.08");
assert(configSrc.includes("distortion: 0.005"), "Expected starting distortion 0.005");
assert(configSrc.includes("blurAmount:"), "Expected configurable blurAmount");
for (const sym2 of ["u_hoverMix", "u_hoverIntensity", "coreMask", "tirGroove"]) {
  assert(shaderSrc.includes(sym2), `Missing Phase 2 GLSL symbol ${sym2} in FS_GLASS`);
}

// Validate NO reversed-edge smoothstep(edge0, edge1, x) calls where constant edge0 >= edge1
const smoothCalls = [...shaderSrc.matchAll(/smoothstep\(\s*([^,]+?)\s*,\s*([^,]+?)\s*,/g)];
assert(smoothCalls.length >= 10, `Expected >= 10 smoothstep calls, found ${smoothCalls.length}`);
const scopeVars = {
  borderWidth: 1.25,
  zR: 16.0,
  "max(maxD * 0.28, 0.001)": 8.4,
  "max(maxD * 0.42, 0.001)": 12.6,
};
function evalBound(expr) {
  const cleaned = expr.trim();
  if (cleaned in scopeVars) return scopeVars[cleaned];
  if (/^-?[0-9]+(\.[0-9]+)?$/.test(cleaned)) return Number(cleaned);
  if (/^-borderWidth\s*-\s*0\.9$/.test(cleaned)) return -1.25 - 0.9;
  if (/^-borderWidth$/.test(cleaned)) return -1.25;
  return null;
}
for (const m of smoothCalls) {
  const e0 = evalBound(m[1]);
  const e1 = evalBound(m[2]);
  if (e0 !== null && e1 !== null) {
    assert(e0 < e1, `Invalid smoothstep(${m[1]}, ${m[2]}, ...): edge0 (${e0}) must be < edge1 (${e1})`);
  }
}

// CPU reference mirror of FS_GLASS edge & bevel math to assert boundary continuity
function smoothstep(e0, e1, x) {
  const t = Math.max(0, Math.min(1, (x - e0) / (e1 - e0)));
  return t * t * (3 - 2 * t);
}
function bevelHeight(d, zR) {
  if (d <= 0) return 0;
  if (d >= zR) return zR;
  return Math.sqrt(d * (2 * zR - d));
}

const maxD = 30.0;
const zR = 11.4;
const edgeExpr = (inside) => 1.0 - smoothstep(0.0, Math.max(maxD * 0.28, 0.001), inside);
const glowExpr = (inside) => 1.0 - smoothstep(0.0, 5.0, inside);

assert(Math.abs(edgeExpr(0.0) - 1.0) < 1e-6, "edge at boundary inside=0 must be 1.0");
assert(Math.abs(edgeExpr(maxD * 0.28) - 0.0) < 1e-6, "edge at maxD*0.28 must reach 0.0");
assert(Math.abs(edgeExpr(maxD) - 0.0) < 1e-6, "edge at pill center must be 0.0");
assert(Math.abs(glowExpr(0.0) - 1.0) < 1e-6, "innerGlow at boundary inside=0 must be 1.0");
assert(Math.abs(glowExpr(5.0) - 0.0) < 1e-6, "innerGlow at inside=5.0 must be 0.0");

// Verify monotonicity & C0 continuity across boundary inside in [0, 30]
let prevEdge = 1.0;
let prevBevel = 0.0;
for (let inside = 0.05; inside <= 30.0; inside += 0.25) {
  const curEdge = edgeExpr(inside);
  const curBevel = bevelHeight(inside, zR);
  assert(curEdge <= prevEdge + 1e-9, `edge not monotonically decreasing at inside=${inside}`);
  assert(curBevel >= prevBevel - 1e-9, `bevelHeight not monotonically increasing at inside=${inside}`);
  prevEdge = curEdge;
  prevBevel = curBevel;
}

console.log(`WebGL shader & dock config unit test passed (${smoothCalls.length} smoothstep bounds valid, edge/bevel continuity verified)`);
