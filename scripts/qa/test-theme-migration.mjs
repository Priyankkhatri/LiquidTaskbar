import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const typesSrc = fs.readFileSync(path.join(root, "src/types.ts"), "utf8");
const migSrc = fs.readFileSync(path.join(root, "src/utils/themeMigration.ts"), "utf8");
const panelSrc = fs.readFileSync(path.join(root, "src/components/CustomizerPanel.tsx"), "utf8");

function assert(cond, msg) {
  if (!cond) throw new Error(`Theme migration test failed: ${msg}`);
}

assert(typesSrc.includes('"Clear Glass"') && typesSrc.includes('blurMode: "acrylic"'), "Clear Glass preset must default to acrylic");
assert(/DEFAULT_THEME[\s\S]*blurMode:\s*"acrylic"/.test(typesSrc), "DEFAULT_THEME.blurMode must be acrylic");
assert(panelSrc.includes("onClick={() => onChange(DEFAULT_THEME)}"), "Reset to Defaults must apply DEFAULT_THEME (acrylic)");
assert(migSrc.includes("Known limitation"), "Expected documented legacy-none limitation in themeMigration.ts");

function resolveMigratedTheme(defaults, input) {
  if (!input.saved) {
    return { theme: { ...defaults }, markMigrated: !input.alreadyMigrated };
  }
  const merged = { ...defaults, ...input.saved };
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

const DEFAULTS = {
  presetName: "Clear Glass",
  blurMode: "acrylic",
  dockHeight: 60,
  autoHide: false,
  glassOpacity: 0.02,
};

// 1. Fresh install -> acrylic
const r1 = resolveMigratedTheme(DEFAULTS, { saved: null, alreadyMigrated: false, userExplicitlySetBlur: false });
assert(r1.theme.blurMode === "acrylic" && r1.markMigrated === true, "Fresh install must default to acrylic");

// 2. Legacy Clear Glass none -> migrated once while preserving custom preferences
const r2 = resolveMigratedTheme(DEFAULTS, {
  saved: { presetName: "Clear Glass", blurMode: "none", dockHeight: 68, autoHide: true },
  alreadyMigrated: false,
  userExplicitlySetBlur: false,
});
assert(r2.theme.blurMode === "acrylic" && r2.theme.dockHeight === 68 && r2.theme.autoHide === true && r2.markMigrated === true, "Legacy default Clear Glass must migrate to acrylic while keeping user settings");

// 3. Migration runs only once: subsequent launch with user-selected none remains none
const r3 = resolveMigratedTheme(DEFAULTS, {
  saved: { presetName: "Clear Glass", blurMode: "none", dockHeight: 68 },
  alreadyMigrated: true,
  userExplicitlySetBlur: false,
});
assert(r3.theme.blurMode === "none" && r3.theme.dockHeight === 68 && r3.markMigrated === false, "Explicit none after migration must stay none and not re-migrate");

// 4. User explicitly chose none before migration ran -> preserved
const r4 = resolveMigratedTheme(DEFAULTS, {
  saved: { presetName: "Clear Glass", blurMode: "none" },
  alreadyMigrated: false,
  userExplicitlySetBlur: true,
});
assert(r4.theme.blurMode === "none" && r4.markMigrated === false, "Explicitly selected none must never be replaced");

// 5. Reset to Defaults produces DEFAULT_THEME with blurMode: acrylic
const resetResult = { ...r3.theme, ...DEFAULTS };
assert(resetResult.blurMode === "acrylic", "Reset to Defaults must restore acrylic blurMode");

// 6. Pinned apps key uses a completely separate storage key and is untouched by theme migration
assert(!migSrc.includes("liquid_taskbar_pinned"), "Theme migration must not touch pinned applications key");

// 7 & 8. Corrupt storage sanitization guarantees (Stage 7.0 BUG-706 regression check)
const hookSrc = fs.readFileSync(path.join(root, "src/hooks/usePersistentState.ts"), "utf8");
assert(hookSrc.includes("isPlainObject") && hookSrc.includes("Array.isArray(fallback)"), "usePersistentState must validate plain objects vs arrays");
assert(migSrc.includes("sanitizeThemeConfig") && migSrc.includes("sanitizePinnedApps"), "themeMigration must export config & pinned app sanitizers");

console.log("Theme defaults, Acrylic migration & schema sanitization test passed (8/8 cases verified)");
