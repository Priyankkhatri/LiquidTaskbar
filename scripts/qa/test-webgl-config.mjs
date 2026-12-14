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

console.log("WebGL shader & dock config unit test passed (GLSL symbols, MIT attribution, dock tuning verified)");
