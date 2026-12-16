/**
 * Adaptive backdrop IPC cadence helper (Phase 4A / AUD-01).
 *
 * Keeps full vsync responsiveness while pixels are changing or pointer is active,
 * then backs off smoothly on a completely static desktop to eliminate idle IPC churn.
 */

export function computeBackdropPollIntervalMs(
  unchangedStreak: number,
  isPointerActive: boolean,
): number {
  if (isPointerActive || unchangedStreak < 6) {
    return 0;
  }
  if (unchangedStreak < 24) {
    return 50;
  }
  return 140;
}

export function shouldPollBackdrop(
  nowMs: number,
  lastPollMs: number,
  unchangedStreak: number,
  isPointerActive: boolean,
): boolean {
  const minInterval = computeBackdropPollIntervalMs(unchangedStreak, isPointerActive);
  if (minInterval <= 0) {
    return true;
  }
  return lastPollMs <= 0 || nowMs - lastPollMs >= minInterval;
}
