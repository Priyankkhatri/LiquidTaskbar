export interface SpringState {
  value: number;
  velocity: number;
  settled: boolean;
}

export interface SpringParams {
  stiffness: number;
  damping: number;
  mass: number;
  epsilon?: number;
  vEpsilon?: number;
}

export function createSpring(initial = 0): SpringState {
  return {
    value: initial,
    velocity: 0,
    settled: true,
  };
}

/**
 * Integrates a second-order damped spring toward `target` using semi-implicit Euler
 * with capped delta-time and automatic sub-stepping for display refresh independence
 * across 60 Hz, 120 Hz, and 144 Hz panels.
 */
export function stepSpring(
  state: SpringState,
  target: number,
  params: SpringParams,
  dtSec: number,
): boolean {
  const eps = params.epsilon ?? 0.0008;
  const vEps = params.vEpsilon ?? 0.008;

  const dxCheck = target - state.value;
  if (Math.abs(dxCheck) <= eps && Math.abs(state.velocity) <= vEps) {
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
