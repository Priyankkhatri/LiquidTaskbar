import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import * as cadence from "../../src/utils/backdropCadence.ts";
import * as diff from "../../src/utils/stateDiff.ts";

const root = process.cwd();

// 1. Adaptive backdrop cadence tests (AUD-01)
assert.equal(cadence.computeBackdropPollIntervalMs(0, false), 0);
assert.equal(cadence.computeBackdropPollIntervalMs(5, false), 0);
assert.equal(cadence.computeBackdropPollIntervalMs(6, false), 50);
assert.equal(cadence.computeBackdropPollIntervalMs(23, false), 50);
assert.equal(cadence.computeBackdropPollIntervalMs(24, false), 140);
assert.equal(cadence.computeBackdropPollIntervalMs(200, true), 0);

// Simulate 6s (360 vsyncs at 60Hz) on static desktop vs active drag
let staticPolls = 0;
let lastPoll = 0;
let streak = 0;
for (let f = 0; f < 360; f++) {
  const now = f * 16.67;
  if (cadence.shouldPollBackdrop(now, lastPoll, streak, false)) {
    staticPolls += 1;
    lastPoll = now;
    streak += 1;
  }
}
assert.ok(staticPolls < 60, `Expected <60 idle polls in 6s (was ${staticPolls})`);

let activePolls = 0;
for (let f = 0; f < 360; f++) {
  const now = f * 16.67;
  if (cadence.shouldPollBackdrop(now, now - 16.67, 0, false)) {
    activePolls += 1;
  }
}
assert.equal(activePolls, 360);

// 2. React state diffing tests (AUD-06)
const wA = [
  { id: "1", hwnd: 101, title: "Code", exePath: "C:\\Code.exe", isActive: true, needsAttention: false, isPinned: true, iconDataUrl: "data:image/png;base64,AAA" },
];
const wAClone = [{ ...wA[0] }];
const wB = [{ ...wA[0], title: "Code - edited" }];
const wC = [{ ...wA[0], isActive: false }];
assert.equal(diff.areDockWindowsEqual(wA, wAClone), true);
assert.equal(diff.areDockWindowsEqual(wA, wB), false);
assert.equal(diff.areDockWindowsEqual(wA, wC), false);

const sysA = { batteryPercent: 95, isCharging: true, hasBattery: true, volumePercent: 60, isMuted: false, wifiConnected: true };
assert.equal(diff.areSystemStatusesEqual(sysA, { ...sysA }), true);
assert.equal(diff.areSystemStatusesEqual(sysA, { ...sysA, volumePercent: 61 }), false);

const memA = { memoryLoadPercent: 45, usedGb: 7.21, totalGb: 16.0 };
assert.equal(diff.areMemoryMetricsEqual(null, memA), false);
assert.equal(diff.areMemoryMetricsEqual(memA, { memoryLoadPercent: 45, usedGb: 7.22, totalGb: 16.0 }), true);
assert.equal(diff.areMemoryMetricsEqual(memA, { memoryLoadPercent: 46, usedGb: 7.4, totalGb: 16.0 }), false);

// Verify App.tsx uses stateDiff and LiquidGlassSurface uses shouldPollBackdrop
const appSrc = fs.readFileSync(path.join(root, "src/App.tsx"), "utf8");
const surfSrc = fs.readFileSync(path.join(root, "src/components/LiquidGlassSurface.tsx"), "utf8");
assert.ok(appSrc.includes("areDockWindowsEqual"));
assert.ok(appSrc.includes("areSystemStatusesEqual"));
assert.ok(appSrc.includes("areMemoryMetricsEqual"));
assert.ok(surfSrc.includes("computeBackdropPollIntervalMs"));

console.log(`Phase 4A efficiency unit test passed (6s staticPolls=${staticPolls}/360 vs activePolls=${activePolls}/360, stateDiff verified)`);
