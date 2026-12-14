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
  acrylic: { blurAmount: 0.3, blurIterations: 3 },
  blur: { blurAmount: 0.62, blurIterations: 6 },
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
  specular: 0.14,
  fresnel: 0.7,
  distortion: 0.005,
  cornerRadius: 30,
  zRadius: 16,
  opacity: 1.0,
  saturation: 0.22,
  tintStrength: 0.12,
  brightness: 0.0,
  shadowOpacity: 0.0,
  shadowSpread: 0,
  shadowOffsetY: 0,
  bevelMode: 0,
  centerPull: 0.4,
  edgeSharpness: 0.45,
  veilColor: [0.02, 0.03, 0.05],
  veilAlpha: 0.16,
};

export interface DockShaderBuildOptions {
  veilAlphaOverride?: number | null;
  blurModeOverride?: BlurMode | null;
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
  const radius = theme.dockMode === "appbar" ? 0 : theme.cornerRadius;
  const bevelDepth = Math.max(10, Math.min(20, theme.dockHeight * 0.27));
  const refractScale = Math.max(0, Math.min(1.5, theme.refractionStrength / 9.2));

  const effectiveBlurMode: BlurMode = options.blurModeOverride ?? theme.blurMode;
  const blurProfile = BLUR_PROFILES[effectiveBlurMode] ?? BLUR_PROFILES.acrylic;

  // Stage 6.1 calibrated veil (verified across 0.10..0.28): eliminates cloudy grey
  // washout while preserving icon readability (~0.17 light / ~0.15 dark on Clear Glass).
  const baseVeil = isLightBackdrop ? 0.16 : 0.14;
  const computedVeil = Math.min(0.55, baseVeil + theme.glassOpacity * 0.45);
  const veilAlpha =
    options.veilAlphaOverride !== undefined && options.veilAlphaOverride !== null
      ? Math.max(0, Math.min(0.92, options.veilAlphaOverride))
      : computedVeil;

  return {
    ...DOCK_GLASS_DEFAULTS,
    cornerRadius: radius,
    zRadius: bevelDepth,
    refraction: DOCK_GLASS_DEFAULTS.refraction * refractScale,
    chromAberration: DOCK_GLASS_DEFAULTS.chromAberration * Math.max(0.4, refractScale),
    blurAmount: blurProfile.blurAmount,
    blurIterations: blurProfile.blurIterations,
    veilColor: isLightBackdrop ? [0.95, 0.97, 0.99] : [0.02, 0.03, 0.05],
    veilAlpha,
    edgeHighlight: isLightBackdrop ? 0.09 : 0.11,
    fresnel: isLightBackdrop ? 0.55 : 0.78,
    specular: isLightBackdrop ? 0.11 : 0.15,
    brightness: isLightBackdrop ? 0.02 : -0.01,
  };
}
