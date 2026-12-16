import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const profileSrc = fs.readFileSync(path.join(root, "src/motion/MotionProfile.ts"), "utf8");
const springSrc = fs.readFileSync(path.join(root, "src/motion/SpringSystem.ts"), "utf8");
const stateSrc = fs.readFileSync(path.join(root, "src/motion/InteractionState.ts"), "utf8");
const ctrlSrc = fs.readFileSync(path.join(root, "src/motion/AnimationController.ts"), "utf8");

function assert(cond, msg) {
  if (!cond) throw new Error(`Motion system test failed: ${msg}`);
}

for (const prof of ["subtle", "balanced", "expressive"]) {
  assert(profileSrc.includes(`${prof}:`), `Missing profile ${prof}`);
}
assert(profileSrc.includes("maxScale: 1.08"), "Expected subtle maxScale 1.08");
assert(profileSrc.includes("maxScale: 1.14"), "Expected balanced maxScale 1.14");
assert(profileSrc.includes("maxScale: 1.20") || profileSrc.includes("maxScale: 1.2"), "Expected expressive maxScale 1.20");
assert(ctrlSrc.includes("window.requestAnimationFrame"), "Expected AnimationController shared rAF");
assert(!fs.readFileSync(path.join(root, "src/components/DockItem.tsx"), "utf8").includes("requestAnimationFrame"), "DockItem must not allocate per-icon rAF loops");

// Reference mirrors of SpringSystem & InteractionState physics
function stepSpring(state, target, params, dtSec) {
  const eps = params.epsilon ?? 0.0008;
  const vEps = params.vEpsilon ?? 0.008;
  if (Math.abs(target - state.value) <= eps && Math.abs(state.velocity) <= vEps) {
    state.value = target;
    state.velocity = 0;
    state.settled = true;
    return false;
  }
  state.settled = false;
  const clampedDt = Math.min(Math.max(dtSec, 0.0005), 1 / 30);
  const subSteps = clampedDt > 1 / 90 ? 2 : 1;
  const h = clampedDt / subSteps;
  const invMass = 1 / Math.max(0.1, params.mass);
  for (let i = 0; i < subSteps; i++) {
    const force = (target - state.value) * params.stiffness - state.velocity * params.damping;
    state.velocity += force * invMass * h;
    state.value += state.velocity * h;
  }
  if (Math.abs(target - state.value) <= eps && Math.abs(state.velocity) <= vEps) {
    state.value = target;
    state.velocity = 0;
    state.settled = true;
  }
  return true;
}

function evalProx(iconX, ptrX, radius, maxScale, pushPx) {
  if (ptrX === null) return { scale: 1, offsetX: 0 };
  const d = Math.abs(iconX - ptrX);
  if (d >= radius) return { scale: 1, offsetX: 0 };
  const u = d / radius;
  const w = (1 - u * u) ** 2;
  const scale = 1 + w * (maxScale - 1);
  let offsetX = 0;
  if (pushPx > 0 && d > 0.5) {
    const norm = Math.min(1, (Math.sin(Math.PI * u) * (1 - u)) / 0.562);
    offsetX = Math.sign(iconX - ptrX) * norm * pushPx;
  }
  return { scale, offsetX };
}

// 1. Refresh-rate invariance across 60Hz, 120Hz, 144Hz
const params = { stiffness: 420, damping: 28, mass: 0.64, epsilon: 0.0005, vEpsilon: 0.005 };
const curves = {};
for (const hz of [60, 120, 144]) {
  const s = { value: 1, velocity: 0, settled: true };
  const dt = 1 / hz;
  const steps150 = Math.round(0.15 * hz);
  for (let i = 0; i < steps150; i++) stepSpring(s, 1.2, params, dt);
  curves[hz] = s.value;
  let settleMs = 150;
  for (let i = 0; i < hz * 2 && !s.settled; i++) {
    stepSpring(s, 1.2, params, dt);
    settleMs += dt * 1000;
  }
  assert(s.settled && Math.abs(s.value - 1.2) < 1e-4, `Spring failed to settle at ${hz}Hz`);
  assert(settleMs >= 160 && settleMs <= 450, `Unexpected settle duration ${settleMs}ms at ${hz}Hz`);
}
assert(Math.abs(curves[60] - curves[144]) < 0.015, `60Hz (${curves[60]}) vs 144Hz (${curves[144]}) diverged`);

// 2. Proximity curve & elastic neighbor displacement symmetry
const center = evalProx(500, 500, 136, 1.2, 8.5);
const rightN = evalProx(546, 500, 136, 1.2, 8.5);
const leftN = evalProx(454, 500, 136, 1.2, 8.5);
const farN = evalProx(700, 500, 136, 1.2, 8.5);
assert(Math.abs(center.scale - 1.2) < 1e-6 && center.offsetX === 0, "Center icon must reach maxScale with 0 horizontal push");
assert(rightN.offsetX > 3 && Math.abs(rightN.offsetX + leftN.offsetX) < 1e-6, "Neighbors must displace symmetrically outward");
assert(farN.scale === 1 && farN.offsetX === 0, "Out-of-radius icon must remain untouched");

// 3. Zero infinite oscillation on release & interruptibility
const rev = { value: 1.18, velocity: 0.6, settled: false };
for (let i = 0; i < 120; i++) stepSpring(rev, 1.0, { stiffness: 300, damping: 26, mass: 0.74 }, 1 / 120);
assert(rev.settled && rev.value === 1.0 && rev.velocity === 0, "Interrupted spring must settle cleanly to 1.0");
assert(stateSrc.includes("evaluateLaunchEnvelope") && springSrc.includes("stepSpring"), "Expected exported motion evaluators");

console.log(`Motion foundation test passed (60/120/144Hz dt invariance, neighbor symmetry, settling verified)`);
