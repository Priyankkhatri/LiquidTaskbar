import { MotionProfileSpec } from "./MotionProfile";

export interface ProximityTargets {
  scale: number;
  liftY: number;
  offsetX: number;
  weight: number;
}

/**
 * Evaluates smooth pointer-proximity targets for an icon centered at `iconCenterX`.
 *
 * Uses the quartic bell curve `w = (1 - (d / radius)^2)^2`:
 * - Zero derivative at `d = 0` and `d = radius` (eliminates sharp radius edge snaps)
 * - Signed elastic displacement `sin(pi * u) * (1 - u)` pushes neighbors cleanly outward
 *   around the hovered icon without ever altering DOM layout widths or causing sibling reflow.
 */
export function evaluateProximityTargets(
  iconCenterX: number,
  pointerX: number | null,
  profile: MotionProfileSpec,
  isTopEdge: boolean,
): ProximityTargets {
  if (pointerX === null || !Number.isFinite(pointerX)) {
    return { scale: 1, liftY: 0, offsetX: 0, weight: 0 };
  }

  const radius = Math.max(48, profile.influenceRadius);
  const delta = iconCenterX - pointerX;
  const dist = Math.abs(delta);
  if (dist >= radius) {
    return { scale: 1, liftY: 0, offsetX: 0, weight: 0 };
  }

  const u = dist / radius;
  const oneMinusU2 = 1 - u * u;
  const weight = oneMinusU2 * oneMinusU2;

  const scale = 1 + weight * (profile.maxScale - 1);
  // Bottom dock lifts upward (-Y); top dock dips softly downward (+Y * 0.65) so icons never clip off-screen
  const liftDir = isTopEdge ? 0.65 : -1;
  const liftY = liftDir * weight * profile.liftPx;

  // Peak elastic displacement occurs cleanly on adjacent neighbors (~0.32 * radius), zero at dead center (delta = 0)
  let offsetX = 0;
  if (profile.neighborPushPx > 0 && dist > 0.5) {
    const pushBell = Math.sin(Math.PI * u) * (1 - u);
    // Normalize peak of sin(pi*u)*(1-u) (~0.562 at u=0.31) so neighborPushPx is the true max pixel shift
    const normalizedBell = Math.min(1, pushBell / 0.562);
    offsetX = Math.sign(delta) * normalizedBell * profile.neighborPushPx;
  }

  return { scale, liftY, offsetX, weight };
}

export interface LaunchEnvelopeState {
  phase: "idle" | "compress" | "bounce" | "activate";
  elapsedMs: number;
  targetScaleMul: number;
  targetOffsetY: number;
  active: boolean;
}

/**
 * Computes press-compression, upward bounce, and settling envelopes for launch/activate events.
 * Always terminates within ~280ms so animations never loop indefinitely.
 */
export function evaluateLaunchEnvelope(
  kind: "launch" | "activate" | null,
  elapsedMs: number,
  profile: MotionProfileSpec,
  isTopEdge: boolean,
): LaunchEnvelopeState {
  if (!kind) {
    return { phase: "idle", elapsedMs: 0, targetScaleMul: 1, targetOffsetY: 0, active: false };
  }

  const dir = isTopEdge ? 1 : -1;

  if (profile.reducedMotion) {
    if (elapsedMs < 110) {
      return {
        phase: "compress",
        elapsedMs,
        targetScaleMul: profile.pressScale,
        targetOffsetY: 0,
        active: true,
      };
    }
    return { phase: "idle", elapsedMs, targetScaleMul: 1, targetOffsetY: 0, active: false };
  }

  if (kind === "activate") {
    // Snappy tap squeeze (~75ms) -> crisp settle
    if (elapsedMs < 75) {
      return {
        phase: "activate",
        elapsedMs,
        targetScaleMul: Math.max(profile.pressScale, 0.92),
        targetOffsetY: -dir * 1.5,
        active: true,
      };
    }
    return { phase: "idle", elapsedMs, targetScaleMul: 1, targetOffsetY: 0, active: false };
  }

  // Launch: compression (0..85ms) -> primary bounce apex (85..215ms) -> soft settle
  if (elapsedMs < 85) {
    return {
      phase: "compress",
      elapsedMs,
      targetScaleMul: profile.pressScale,
      targetOffsetY: -dir * 2.0,
      active: true,
    };
  }
  if (elapsedMs < 215) {
    return {
      phase: "bounce",
      elapsedMs,
      targetScaleMul: 1.03,
      targetOffsetY: dir * profile.bounceHeight,
      active: true,
    };
  }
  return { phase: "idle", elapsedMs, targetScaleMul: 1, targetOffsetY: 0, active: false };
}
