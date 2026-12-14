/**
 * Liquid Glass WebGL configuration tailored for LiquidTaskbar's shallow 60px pill dock.
 *
 * Adapted from `@ybouane/liquidglass` (`src/defaults.ts`) — MIT License.
 * See THIRD_PARTY_LICENSES.md for full attribution.
 */

import { ThemeConfig } from "../types";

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

/**
 * Dedicated starting preset for the wide, shallow 60px taskbar pill.
 * Keeps center icons readable & unmagnified while accentuating the
 * curved outer perimeter meniscus and rounded caps.
 */
export const DOCK_GLASS_DEFAULTS: LiquidGlassShaderConfig = {
  blurAmount: 0.42,
  blurIterations: 5,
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
  veilColor: [0.04, 0.05, 0.07],
  veilAlpha: 0.22,
};

/**
 * Derives per-frame shader uniforms from LiquidTaskbar's ThemeConfig and
 * detected backdrop luminance polarity (`isLightBackdrop`), keeping the central
 * interior readable on text windows without making bright backgrounds cloudy.
 */
export function buildDockShaderConfig(
  theme: Pick<ThemeConfig, "refractionStrength" | "glassOpacity" | "cornerRadius" | "dockHeight" | "dockMode" | "blurMode">,
  isLightBackdrop: boolean,
): LiquidGlassShaderConfig {
  const radius = theme.dockMode === "appbar" ? 0 : theme.cornerRadius;
  const bevelDepth = Math.max(10, Math.min(20, theme.dockHeight * 0.27));
  const refractScale = Math.max(0, Math.min(1.5, theme.refractionStrength / 9.2));

  // Adaptive readability veil: subtle translucent tint so text behind icons stays
  // attenuated while broad desktop colors remain vivid.
  const baseVeil = isLightBackdrop ? 0.34 : 0.28;
  const veilAlpha = Math.min(0.68, baseVeil + theme.glassOpacity * 0.55);

  return {
    ...DOCK_GLASS_DEFAULTS,
    cornerRadius: radius,
    zRadius: bevelDepth,
    refraction: DOCK_GLASS_DEFAULTS.refraction * refractScale,
    chromAberration: DOCK_GLASS_DEFAULTS.chromAberration * Math.max(0.4, refractScale),
    blurAmount: theme.blurMode === "none" ? 0.42 : 0.52,
    veilColor: isLightBackdrop ? [0.95, 0.97, 0.99] : [0.04, 0.05, 0.07],
    veilAlpha,
    edgeHighlight: isLightBackdrop ? 0.09 : 0.08,
    fresnel: isLightBackdrop ? 0.55 : 0.7,
    specular: isLightBackdrop ? 0.11 : 0.14,
    brightness: isLightBackdrop ? 0.02 : -0.02,
  };
}
