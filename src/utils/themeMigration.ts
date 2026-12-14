import { ThemeConfig } from "../types";

export const ACRYLIC_MIGRATION_KEY = "liquid_taskbar_migrated_acrylic_v1";
export const USER_BLUR_CHOICE_KEY = "liquid_taskbar_blur_user_set_v1";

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
    return { theme: { ...defaults }, markMigrated: !input.alreadyMigrated };
  }

  const merged: ThemeConfig = { ...defaults, ...input.saved };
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
    return res.theme;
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
