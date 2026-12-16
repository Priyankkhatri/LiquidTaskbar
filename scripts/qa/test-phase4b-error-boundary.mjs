import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import {
  buildStructuredFrontendError,
  MAX_RECOVERABLE_RETRIES,
} from "../../src/utils/errorBoundaryState.ts";

const root = process.cwd();
const mainSrc = fs.readFileSync(path.join(root, "src/main.tsx"), "utf8");
const ebSrc = fs.readFileSync(path.join(root, "src/components/ErrorBoundary.tsx"), "utf8");

assert.ok(mainSrc.includes('<ErrorBoundary kind={isPreviewWindow ? "preview" : "dock"}>'));
assert.ok(ebSrc.includes("buildStructuredFrontendError"));
assert.ok(ebSrc.includes("report_frontend_error"));
assert.equal(MAX_RECOVERABLE_RETRIES, 2);

for (const kind of ["dock", "preview"]) {
  const first = buildStructuredFrontendError(
    kind,
    new Error(`Simulated ${kind} crash`),
    "\n at TestChild",
    0,
  );
  assert.equal(first.kind, kind);
  assert.equal(first.unrecoverable, false);

  const second = buildStructuredFrontendError(
    kind,
    new Error(`Simulated ${kind} crash 2`),
    "\n at TestChild",
    1,
  );
  assert.equal(second.unrecoverable, false);

  const third = buildStructuredFrontendError(
    kind,
    new Error(`Repeated ${kind} crash`),
    "\n at TestChild",
    2,
  );
  assert.equal(third.unrecoverable, true);
}

console.log("Phase 4B ErrorBoundary fault-injection test passed (dock & preview recoverable -> unrecoverable transitions verified)");
