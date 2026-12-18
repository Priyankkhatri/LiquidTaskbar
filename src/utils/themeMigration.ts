import { PinnedApp, ThemeConfig } from "../types";

export const ACRYLIC_MIGRATION_KEY = "liquid_taskbar_migrated_acrylic_v1";
export const USER_BLUR_CHOICE_KEY = "liquid_taskbar_blur_user_set_v1";
export const MOTION_MIGRATION_KEY = "liquid_taskbar_migrated_motion_v1";

function clampNum(val: unknown, min: number, max: number, fallback: number): number {
  return typeof val === "number" && Number.isFinite(val) ? Math.min(max, Math.max(min, val)) : fallback;
}

export function sanitizeThemeConfig(candidate: ThemeConfig, defaults: ThemeConfig): ThemeConfig {
  return {
    ...defaults,
    ...candidate,
    presetName: typeof candidate.presetName === "string" && candidate.presetName ? candidate.presetName : defaults.presetName,
    dockMode: candidate.dockMode === "floating" || candidate.dockMode === "appbar" ? candidate.dockMode : defaults.dockMode,
    dockEdge: candidate.dockEdge === "bottom" || candidate.dockEdge === "top" ? candidate.dockEdge : defaults.dockEdge,
    blurMode:
      candidate.blurMode === "none" || candidate.blurMode === "acrylic" || candidate.blurMode === "blur"
        ? candidate.blurMode
        : defaults.blurMode,
    motionProfile:
      candidate.motionProfile === "subtle" ||
      candidate.motionProfile === "balanced" ||
      candidate.motionProfile === "expressive"
        ? candidate.motionProfile
        : defaults.motionProfile,
    dockHeight: clampNum(candidate.dockHeight, 44, 84, defaults.dockHeight),
    marginBottom: clampNum(candidate.marginBottom, 0, 48, defaults.marginBottom),
    cornerRadius: clampNum(candidate.cornerRadius, 0, 40, defaults.cornerRadius),
    glassOpacity: clampNum(candidate.glassOpacity, 0, 0.9, defaults.glassOpacity),
    borderOpacity: clampNum(candidate.borderOpacity, 0, 0.9, defaults.borderOpacity),
    magnification: clampNum(candidate.magnification, 1.0, 1.25, defaults.magnification),
    springStiffness: clampNum(candidate.springStiffness, 120, 900, defaults.springStiffness),
    springDamping: clampNum(candidate.springDamping, 10, 90, defaults.springDamping),
    refractionStrength: clampNum(candidate.refractionStrength, 0, 20, defaults.refractionStrength),
    weatherEnabled: typeof candidate.weatherEnabled === "boolean" ? candidate.weatherEnabled : defaults.weatherEnabled,
    weatherLocation: typeof candidate.weatherLocation === "string" ? candidate.weatherLocation.slice(0, 80) : defaults.weatherLocation,
    leftPillPinned: typeof candidate.leftPillPinned === "boolean" ? candidate.leftPillPinned : defaults.leftPillPinned,
    rightPillPinned: typeof candidate.rightPillPinned === "boolean" ? candidate.rightPillPinned : defaults.rightPillPinned,
  };
}

export function sanitizePinnedApps(raw: unknown): PinnedApp[] {
  if (!Array.isArray(raw)) return [];
  return raw
    .filter(
      (item): item is Record<string, unknown> =>
        typeof item === "object" &&
        item !== null &&
        typeof (item as Record<string, unknown>).processName === "string" &&
        (item as Record<string, unknown>).processName !== "",
    )
    .map((item) => ({
      processName: String(item.processName),
      exePath: typeof item.exePath === "string" ? item.exePath : "",
      title: typeof item.title === "string" ? item.title : String(item.processName),
      iconDataUrl: typeof item.iconDataUrl === "string" ? item.iconDataUrl : undefined,
    }));
}

export interface MigrationInput {
  saved: Partial<ThemeConfig> | null;
  alreadyMigrated: boolean;
  userExplicitlySetBlur: boolean;
}

/**
 * Pure one-time migration helper for Stage 6.2/6.3.
 * Upgrades legacy Clear Glass (`blurMode: "none"`) defaults to `"acrylic"` once
 * without touching any other saved preferences or overriding deliberate `"none"` picks.
 *
 * Known limitation: pre-Stage-6.1 installations shipped `DEFAULT_THEME.blurMode = "none"`
 * without a separate "user explicitly chose blurMode" flag. A pre-Stage-6.1 user who
 * kept `"Clear Glass"` while specifically preferring `"none"` is migrated once on first
 * launch (`liquid_taskbar_migrated_acrylic_v1`) and can re-select `"none"` permanently
 * thereafter (`liquid_taskbar_blur_user_set_v1`).
 */
export function resolveMigratedTheme(
  defaults: ThemeConfig,
  input: MigrationInput,
): { theme: ThemeConfig; markMigrated: boolean } {
  if (!input.saved) {
    return { theme: sanitizeThemeConfig(defaults, defaults), markMigrated: !input.alreadyMigrated };
  }

  const merged: ThemeConfig = sanitizeThemeConfig({ ...defaults, ...input.saved } as ThemeConfig, defaults);
  if (input.alreadyMigrated || input.userExplicitlySetBlur) {
    return { theme: merged, markMigrated: false };
  }

  const isLegacyClearGlassNone =
    input.saved.blurMode === "none" &&
    (!input.saved.presetName || input.saved.presetName === "Clear Glass");

  if (isLegacyClearGlassNone) {
    merged.blurMode = "acrylic";
  }

  return { theme: merged, markMigrated: true };
}

export function migrateStoredTheme(merged: ThemeConfig, rawSaved: Partial<ThemeConfig> | null): ThemeConfig {
  try {
    const alreadyMigrated = localStorage.getItem(ACRYLIC_MIGRATION_KEY) === "1";
    const userExplicitlySetBlur = localStorage.getItem(USER_BLUR_CHOICE_KEY) === "1";
    const res = resolveMigratedTheme(merged, {
      saved: rawSaved,
      alreadyMigrated,
      userExplicitlySetBlur,
    });
    if (res.markMigrated) {
      localStorage.setItem(ACRYLIC_MIGRATION_KEY, "1");
    }

    let finalTheme = res.theme;
    const alreadyMigratedMotion = localStorage.getItem(MOTION_MIGRATION_KEY) === "1";
    if (!alreadyMigratedMotion) {
      if (rawSaved && rawSaved.motionProfile === undefined) {
        const legacyDefaultMag =
          rawSaved.magnification === undefined || Math.abs(rawSaved.magnification - 1.16) < 0.005;
        finalTheme = {
          ...finalTheme,
          motionProfile: "expressive",
          magnification: legacyDefaultMag ? 1.2 : finalTheme.magnification,
        };
      }
      localStorage.setItem(MOTION_MIGRATION_KEY, "1");
    }
    return finalTheme;
  } catch {
    return merged;
  }
}

export function markUserBlurChoice(): void {
  try {
    localStorage.setItem(USER_BLUR_CHOICE_KEY, "1");
    localStorage.setItem(ACRYLIC_MIGRATION_KEY, "1");
  } catch {
    // ignore storage quota errors
  }
}
