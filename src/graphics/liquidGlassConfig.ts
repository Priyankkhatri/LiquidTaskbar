/**
 * Liquid Glass WebGL configuration tailored for LiquidTaskbar's shallow 60px pill dock.
 *
 * Adapted from `@ybouane/liquidglass` (`src/defaults.ts`) — MIT License.
 * See THIRD_PARTY_LICENSES.md for full attribution.
 */

import { BlurMode, ThemeConfig } from "../types";

export interface LiquidGlassShaderConfig {
  blurAmount: number;
  blurIterations: number;
  refraction: number;
  chromAberration: number;
  edgeHighlight: number;
  specular: number;
  fresnel: number;
  distortion: number;
  cornerRadius: number;
  zRadius: number;
  opacity: number;
  saturation: number;
  tintStrength: number;
  brightness: number;
  shadowOpacity: number;
  shadowSpread: number;
  shadowOffsetY: number;
  bevelMode: number;
  // LiquidTaskbar extensions
  centerPull: number;
  edgeSharpness: number;
  veilColor: [number, number, number];
  veilAlpha: number;
}

export const BLUR_PROFILES: Record<BlurMode, { blurAmount: number; blurIterations: number }> = {
  none: { blurAmount: 0.0, blurIterations: 0 },
  acrylic: { blurAmount: 0.48, blurIterations: 4 },
  blur: { blurAmount: 0.78, blurIterations: 6 },
};

/**
 * Dedicated starting preset for the wide, shallow 60px taskbar pill.
 * Keeps center icons readable & unmagnified while accentuating the
 * curved outer perimeter meniscus and rounded caps.
 */
export const DOCK_GLASS_DEFAULTS: LiquidGlassShaderConfig = {
  blurAmount: BLUR_PROFILES.acrylic.blurAmount,
  blurIterations: BLUR_PROFILES.acrylic.blurIterations,
  refraction: 0.65,
  chromAberration: 0.025,
  edgeHighlight: 0.08,
  specular: 0.16,
  fresnel: 0.7,
  distortion: 0.005,
  cornerRadius: 30,
  zRadius: 11.4,
  opacity: 1.0,
  saturation: 0.3,
  tintStrength: 0.05,
  brightness: 0.0,
  shadowOpacity: 0.0,
  shadowSpread: 0,
  shadowOffsetY: 0,
  bevelMode: 0,
  centerPull: 0.34,
  edgeSharpness: 0.68,
  veilColor: [0.02, 0.03, 0.05],
  veilAlpha: 0.15,
};

export interface DockShaderBuildOptions {
  veilAlphaOverride?: number | null;
  blurModeOverride?: BlurMode | null;
  surfaceKind?: "dock" | "preview";
}

/**
 * Derives per-frame shader uniforms from LiquidTaskbar's ThemeConfig and
 * detected backdrop luminance polarity (`isLightBackdrop`).
 */
export function buildDockShaderConfig(
  theme: Pick<ThemeConfig, "refractionStrength" | "glassOpacity" | "cornerRadius" | "dockHeight" | "dockMode" | "blurMode">,
  isLightBackdrop: boolean,
  options: DockShaderBuildOptions = {},
): LiquidGlassShaderConfig {
  const isPreview = options.surfaceKind === "preview";
  const radius = isPreview
    ? 20
    : theme.dockMode === "appbar"
      ? 0
      : theme.cornerRadius;
  const bevelDepth = isPreview
    ? DOCK_GLASS_DEFAULTS.zRadius
    : Math.max(8, Math.min(13, theme.dockHeight * 0.19));
  const refractScale = Math.max(0, Math.min(1.5, theme.refractionStrength / 9.2));

  const effectiveBlurMode: BlurMode = options.blurModeOverride ?? theme.blurMode;
  const blurProfile = BLUR_PROFILES[effectiveBlurMode] ?? BLUR_PROFILES.acrylic;

  // Phase 2 / Bug 01B calibrated adaptive veil:
  // Smoked Liquid Glass preview dampens extreme wallpaper chroma while retaining subtle environmental cues.
  const baseVeil = isPreview
    ? isLightBackdrop
      ? 0.44
      : 0.50
    : isLightBackdrop
      ? 0.13
      : 0.14;
  const computedVeil = Math.min(isPreview ? 0.70 : 0.54, baseVeil + theme.glassOpacity * (isPreview ? 0.30 : 0.45));
  const veilAlpha =
    options.veilAlphaOverride !== undefined && options.veilAlphaOverride !== null
      ? Math.max(0, Math.min(0.92, options.veilAlphaOverride))
      : computedVeil;

  return {
    ...DOCK_GLASS_DEFAULTS,
    cornerRadius: radius,
    zRadius: bevelDepth,
    refraction: DOCK_GLASS_DEFAULTS.refraction * refractScale * (isPreview ? 0.65 : 1.0),
    chromAberration: DOCK_GLASS_DEFAULTS.chromAberration * Math.max(0.35, refractScale * 0.85) * (isPreview ? 0.45 : 1.0),
    blurAmount:
      isPreview && blurProfile.blurIterations > 0
        ? Math.min(0.92, blurProfile.blurAmount + 0.26)
        : blurProfile.blurAmount,
    blurIterations:
      isPreview && blurProfile.blurIterations > 0
        ? Math.min(6, blurProfile.blurIterations + 1)
        : blurProfile.blurIterations,
    saturation: isPreview ? -0.44 : DOCK_GLASS_DEFAULTS.saturation,
    tintStrength: isPreview ? 0.035 : DOCK_GLASS_DEFAULTS.tintStrength,
    centerPull: isPreview ? 0.18 : DOCK_GLASS_DEFAULTS.centerPull,
    edgeSharpness: isPreview ? 0.18 : DOCK_GLASS_DEFAULTS.edgeSharpness,
    veilColor: isLightBackdrop
      ? [0.955, 0.968, 0.985]
      : isPreview
        ? [0.026, 0.033, 0.048]
        : [0.02, 0.03, 0.05],
    veilAlpha,
    edgeHighlight: isPreview ? (isLightBackdrop ? 0.072 : 0.092) : (isLightBackdrop ? 0.085 : 0.105),
    fresnel: isPreview ? (isLightBackdrop ? 0.46 : 0.68) : (isLightBackdrop ? 0.58 : 0.82),
    specular: isPreview ? (isLightBackdrop ? 0.095 : 0.125) : (isLightBackdrop ? 0.13 : 0.18),
    brightness: isPreview ? (isLightBackdrop ? 0.0 : -0.04) : (isLightBackdrop ? 0.01 : -0.005),
  };
}
