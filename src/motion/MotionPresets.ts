import { MotionProfileName, MotionProfileSpec } from "./MotionProfile";
import { SpringParams } from "./SpringSystem";

export interface ProfileMotionPresets {
  proximityEnter: SpringParams;
  proximityExit: SpringParams;
  neighborX: SpringParams;
  launchY: SpringParams;
  launchScale: SpringParams;
  liquidHoverAttack: SpringParams;
  liquidHoverRelease: SpringParams;
  indicatorTransition: {
    type: "spring" | "tween";
    stiffness?: number;
    damping?: number;
    mass?: number;
    duration?: number;
  };
  panelPreviewTransition: {
    type: "spring" | "tween";
    stiffness?: number;
    damping?: number;
    mass?: number;
    duration?: number;
  };
}

const PROFILE_PRESETS: Record<MotionProfileName, ProfileMotionPresets> = {
  subtle: {
    // Overdamped / near-critical (~180-220ms)
    proximityEnter: { stiffness: 460, damping: 42, mass: 0.72, epsilon: 0.0005, vEpsilon: 0.005 },
    proximityExit: { stiffness: 360, damping: 38, mass: 0.78, epsilon: 0.0005, vEpsilon: 0.005 },
    neighborX: { stiffness: 400, damping: 40, mass: 0.75, epsilon: 0.02, vEpsilon: 0.15 },
    launchY: { stiffness: 380, damping: 34, mass: 0.85, epsilon: 0.03, vEpsilon: 0.25 },
    launchScale: { stiffness: 480, damping: 36, mass: 0.7, epsilon: 0.0008, vEpsilon: 0.01 },
    liquidHoverAttack: { stiffness: 420, damping: 36, mass: 0.65, epsilon: 0.002, vEpsilon: 0.01 },
    liquidHoverRelease: { stiffness: 260, damping: 30, mass: 0.75, epsilon: 0.002, vEpsilon: 0.01 },
    indicatorTransition: { type: "spring", stiffness: 440, damping: 38, mass: 0.7 },
    panelPreviewTransition: { type: "spring", stiffness: 420, damping: 36, mass: 0.75 },
  },
  balanced: {
    // Crisp ~170-210ms response, gentle ~210-250ms release
    proximityEnter: { stiffness: 430, damping: 33, mass: 0.68, epsilon: 0.0005, vEpsilon: 0.005 },
    proximityExit: { stiffness: 320, damping: 30, mass: 0.76, epsilon: 0.0005, vEpsilon: 0.005 },
    neighborX: { stiffness: 340, damping: 29, mass: 0.72, epsilon: 0.02, vEpsilon: 0.15 },
    launchY: { stiffness: 360, damping: 26, mass: 0.74, epsilon: 0.04, vEpsilon: 0.3 },
    launchScale: { stiffness: 460, damping: 31, mass: 0.64, epsilon: 0.001, vEpsilon: 0.012 },
    liquidHoverAttack: { stiffness: 450, damping: 32, mass: 0.6, epsilon: 0.002, vEpsilon: 0.015 },
    liquidHoverRelease: { stiffness: 330, damping: 30, mass: 0.65, epsilon: 0.003, vEpsilon: 0.02 },
    indicatorTransition: { type: "spring", stiffness: 430, damping: 34, mass: 0.65 },
    panelPreviewTransition: { type: "spring", stiffness: 400, damping: 32, mass: 0.75 },
  },
  expressive: {
    // Lively ~160-200ms attack with subtle controlled elastic settle (~220-260ms release)
    proximityEnter: { stiffness: 420, damping: 28, mass: 0.64, epsilon: 0.0005, vEpsilon: 0.005 },
    proximityExit: { stiffness: 315, damping: 28, mass: 0.70, epsilon: 0.0005, vEpsilon: 0.005 },
    neighborX: { stiffness: 315, damping: 25, mass: 0.68, epsilon: 0.02, vEpsilon: 0.15 },
    launchY: { stiffness: 340, damping: 23, mass: 0.72, epsilon: 0.04, vEpsilon: 0.3 },
    launchScale: { stiffness: 440, damping: 28, mass: 0.62, epsilon: 0.001, vEpsilon: 0.012 },
    liquidHoverAttack: { stiffness: 470, damping: 28, mass: 0.58, epsilon: 0.002, vEpsilon: 0.015 },
    liquidHoverRelease: { stiffness: 340, damping: 29, mass: 0.64, epsilon: 0.003, vEpsilon: 0.02 },
    indicatorTransition: { type: "spring", stiffness: 420, damping: 31, mass: 0.65 },
    panelPreviewTransition: { type: "spring", stiffness: 380, damping: 29, mass: 0.74 },
  },
};

const REDUCED_PRESETS: ProfileMotionPresets = {
  proximityEnter: { stiffness: 580, damping: 50, mass: 0.6, epsilon: 0.0008, vEpsilon: 0.008 },
  proximityExit: { stiffness: 540, damping: 48, mass: 0.6, epsilon: 0.0008, vEpsilon: 0.008 },
  neighborX: { stiffness: 560, damping: 50, mass: 0.6, epsilon: 0.03, vEpsilon: 0.2 },
  launchY: { stiffness: 580, damping: 52, mass: 0.6, epsilon: 0.04, vEpsilon: 0.3 },
  launchScale: { stiffness: 580, damping: 52, mass: 0.6, epsilon: 0.001, vEpsilon: 0.015 },
  liquidHoverAttack: { stiffness: 560, damping: 48, mass: 0.55, epsilon: 0.003, vEpsilon: 0.015 },
  liquidHoverRelease: { stiffness: 480, damping: 44, mass: 0.6, epsilon: 0.003, vEpsilon: 0.015 },
  indicatorTransition: { type: "tween", duration: 0.14 },
  panelPreviewTransition: { type: "tween", duration: 0.14 },
};

export function resolveMotionPresets(profile: MotionProfileSpec): ProfileMotionPresets {
  if (profile.reducedMotion) {
    return REDUCED_PRESETS;
  }
  return PROFILE_PRESETS[profile.name] ?? PROFILE_PRESETS.expressive;
}

/**
 * Reusable transition primitive for future frosted floating panels (e.g. Window Previews).
 */
export function getPanelPreviewVariants(presets: ProfileMotionPresets, reducedMotion: boolean) {
  return {
    initial: reducedMotion ? { opacity: 0 } : { opacity: 0, y: 10, scale: 0.96 },
    animate: reducedMotion ? { opacity: 1 } : { opacity: 1, y: 0, scale: 1 },
    exit: reducedMotion ? { opacity: 0 } : { opacity: 0, y: 8, scale: 0.97 },
    transition: presets.panelPreviewTransition,
  };
}

export interface PreviewBloomSpec {
  initialScale: number;
  initialY: number;
  exitScale: number;
  exitY: number;
  exitMs: number;
  cardStaggerSec: number;
  cardRevealY: number;
  cardDurationSec: number;
  dwmDelayMs: number;
  spring: {
    type: "spring" | "tween";
    stiffness?: number;
    damping?: number;
    mass?: number;
    duration?: number;
  };
}

const PREVIEW_BLOOM_SPECS: Record<MotionProfileName, PreviewBloomSpec> = {
  subtle: {
    initialScale: 0.94,
    initialY: 8,
    exitScale: 0.955,
    exitY: 6,
    exitMs: 130,
    cardStaggerSec: 0.018,
    cardRevealY: 4,
    cardDurationSec: 0.16,
    dwmDelayMs: 65,
    spring: { type: "spring", stiffness: 460, damping: 38, mass: 0.72 },
  },
  balanced: {
    initialScale: 0.90,
    initialY: 11,
    exitScale: 0.935,
    exitY: 8,
    exitMs: 150,
    cardStaggerSec: 0.026,
    cardRevealY: 6,
    cardDurationSec: 0.19,
    dwmDelayMs: 75,
    spring: { type: "spring", stiffness: 420, damping: 32, mass: 0.72 },
  },
  expressive: {
    initialScale: 0.86,
    initialY: 14,
    exitScale: 0.915,
    exitY: 10,
    exitMs: 170,
    cardStaggerSec: 0.032,
    cardRevealY: 8,
    cardDurationSec: 0.21,
    dwmDelayMs: 85,
    spring: { type: "spring", stiffness: 390, damping: 28, mass: 0.72 },
  },
};

const REDUCED_PREVIEW_BLOOM: PreviewBloomSpec = {
  initialScale: 1,
  initialY: 0,
  exitScale: 1,
  exitY: 0,
  exitMs: 90,
  cardStaggerSec: 0,
  cardRevealY: 0,
  cardDurationSec: 0.10,
  dwmDelayMs: 0,
  spring: { type: "tween", duration: 0.11 },
};

export function resolvePreviewBloomSpec(
  profileName: MotionProfileName,
  reducedMotion: boolean,
): PreviewBloomSpec {
  if (reducedMotion) {
    return REDUCED_PREVIEW_BLOOM;
  }
  return PREVIEW_BLOOM_SPECS[profileName] ?? PREVIEW_BLOOM_SPECS.expressive;
}
