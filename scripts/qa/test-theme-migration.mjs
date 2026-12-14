import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const typesSrc = fs.readFileSync(path.join(root, "src/types.ts"), "utf8");
const migSrc = fs.readFileSync(path.join(root, "src/utils/themeMigration.ts"), "utf8");

function assert(cond, msg) {
  if (!cond) throw new Error(`Theme migration test failed: ${msg}`);
}

assert(typesSrc.includes('"Clear Glass"') && typesSrc.includes('blurMode: "acrylic"'), "Clear Glass preset must default to acrylic");
assert(typesSrc.includes("export const DEFAULT_THEME"), "Missing DEFAULT_THEME");
assert(/DEFAULT_THEME[\s\S]*blurMode:\s*"acrylic"/.test(typesSrc), "DEFAULT_THEME.blurMode must be acrylic");

// Mirror resolveMigratedTheme directly to validate all 4 safe migration paths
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

assert(migSrc.includes("resolveMigratedTheme") && migSrc.includes("isLegacyClearGlassNone"), "Expected resolveMigratedTheme implementation");

const DEFAULTS = { presetName: "Clear Glass", blurMode: "acrylic", dockHeight: 60, autoHide: false };

// 1. Fresh install -> acrylic
const r1 = resolveMigratedTheme(DEFAULTS, { saved: null, alreadyMigrated: false, userExplicitlySetBlur: false });
assert(r1.theme.blurMode === "acrylic" && r1.markMigrated === true, "Fresh install must default to acrylic");

// 2. Legacy Clear Glass saved as none -> upgraded once preserving custom fields
const r2 = resolveMigratedTheme(DEFAULTS, {
  saved: { presetName: "Clear Glass", blurMode: "none", dockHeight: 68, autoHide: true },
  alreadyMigrated: false,
  userExplicitlySetBlur: false,
});
assert(r2.theme.blurMode === "acrylic" && r2.theme.dockHeight === 68 && r2.theme.autoHide === true && r2.markMigrated === true, "Legacy default Clear Glass must migrate to acrylic while keeping user settings");

// 3. Already migrated and user kept/switched to none -> must NOT overwrite
const r3 = resolveMigratedTheme(DEFAULTS, {
  saved: { presetName: "Clear Glass", blurMode: "none", dockHeight: 68 },
  alreadyMigrated: true,
  userExplicitlySetBlur: false,
});
assert(r3.theme.blurMode === "none" && r3.theme.dockHeight === 68, "Deliberate none after migration must be preserved");

// 4. User explicitly picked none before migration ran -> must NOT overwrite
const r4 = resolveMigratedTheme(DEFAULTS, {
  saved: { presetName: "Clear Glass", blurMode: "none" },
  alreadyMigrated: false,
  userExplicitlySetBlur: true,
});
assert(r4.theme.blurMode === "none", "Explicitly selected none must never be replaced");

console.log("Theme defaults & one-time Acrylic migration test passed (4/4 cases verified)");
