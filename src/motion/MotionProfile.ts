export type MotionProfileName = "subtle" | "balanced" | "expressive";

export interface MotionProfileSpec {
  name: MotionProfileName;
  label: string;
  maxScale: number;
  liftPx: number;
  neighborPushPx: number;
  influenceRadius: number;
  hoverGlow: number;
  edgeDeform: number;
  bounceHeight: number;
  pressScale: number;
  overshootAllowed: boolean;
  reducedMotion: boolean;
}

export const MOTION_PROFILES: Record<MotionProfileName, Omit<MotionProfileSpec, "reducedMotion">> = {
  subtle: {
    name: "subtle",
    label: "Subtle",
    maxScale: 1.08,
    liftPx: 2,
    neighborPushPx: 2.5,
    influenceRadius: 96,
    hoverGlow: 0.28,
    edgeDeform: 0.22,
    bounceHeight: 5,
    pressScale: 0.94,
    overshootAllowed: false,
  },
  balanced: {
    name: "balanced",
    label: "Balanced",
    maxScale: 1.14,
    liftPx: 4,
    neighborPushPx: 5.5,
    influenceRadius: 116,
    hoverGlow: 0.56,
    edgeDeform: 0.52,
    bounceHeight: 9,
    pressScale: 0.91,
    overshootAllowed: true,
  },
  expressive: {
    name: "expressive",
    label: "Expressive",
    maxScale: 1.20,
    liftPx: 6,
    neighborPushPx: 8.5,
    influenceRadius: 136,
    hoverGlow: 0.85,
    edgeDeform: 0.85,
    bounceHeight: 13,
    pressScale: 0.88,
    overshootAllowed: true,
  },
};

export function resolveEffectiveMotionProfile(
  profileName: MotionProfileName,
  reducedMotion: boolean,
  dockHeight = 60,
  customMagnification?: number,
): MotionProfileSpec {
  const base = MOTION_PROFILES[profileName] ?? MOTION_PROFILES.expressive;
  // Scale physical lift/push gently with dock height so shallow 52px and tall 76px docks both look proportional
  const heightScale = Math.max(0.85, Math.min(1.22, dockHeight / 60));

  if (reducedMotion) {
    return {
      name: base.name,
      label: base.label,
      maxScale: 1.04,
      liftPx: 1,
      neighborPushPx: 0,
      influenceRadius: 92,
      hoverGlow: 0.16,
      edgeDeform: 0,
      bounceHeight: 0,
      pressScale: 0.96,
      overshootAllowed: false,
      reducedMotion: true,
    };
  }

  const maxScale =
    typeof customMagnification === "number" && Number.isFinite(customMagnification)
      ? Math.max(1.0, Math.min(1.24, customMagnification))
      : base.maxScale;

  return {
    ...base,
    maxScale,
    liftPx: +(base.liftPx * heightScale).toFixed(2),
    neighborPushPx: +(base.neighborPushPx * heightScale).toFixed(2),
    influenceRadius: Math.round(base.influenceRadius * Math.sqrt(heightScale)),
    bounceHeight: +(base.bounceHeight * heightScale).toFixed(2),
    reducedMotion: false,
  };
}
