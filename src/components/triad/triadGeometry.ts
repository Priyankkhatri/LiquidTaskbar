import { TriadCapsuleDraw } from "../../graphics/LiquidGlassRenderer";
import { TriadGeometryParams, TriadLayoutGeometry, TriadPillMode } from "./triadTypes";

export const TRIAD_LAYOUT_TOKENS = {
  gap: 16,
  edgeMargin: 12,
  minVisiblePillWidth: 28,
  leftCollapsedWidth: 34,
  leftExpandedWidth: 296,
  rightCollapsedWidth: 34,
  rightExpandedWidth: 280,
} as const;

function targetWidthFor(
  side: "left" | "right",
  mode: TriadPillMode,
  leftExpandedOverride?: number,
): number {
  if (mode === "hidden") return 0;
  if (side === "left") {
    return mode === "expanded"
      ? (leftExpandedOverride ?? TRIAD_LAYOUT_TOKENS.leftExpandedWidth)
      : TRIAD_LAYOUT_TOKENS.leftCollapsedWidth;
  }
  return mode === "expanded"
    ? TRIAD_LAYOUT_TOKENS.rightExpandedWidth
    : TRIAD_LAYOUT_TOKENS.rightCollapsedWidth;
}

/**
 * Computes non-overlapping Triad capsule bounds while keeping the Center Dock
 * horizontally centered on the monitor and completely stationary.
 */
export function computeTriadGeometry(params: TriadGeometryParams): TriadLayoutGeometry {
  const gap = TRIAD_LAYOUT_TOKENS.gap;
  const edgeMargin = TRIAD_LAYOUT_TOKENS.edgeMargin;
  const monW = Math.max(320, Math.round(params.monitorLogicalWidth));
  const centerWidth = Math.min(monW, Math.max(280, Math.round(params.centerWidth)));
  const height = Math.max(36, Math.round(params.dockHeight));
  const radius = params.isAppBar ? 0 : Math.min(params.cornerRadius, Math.floor(height / 2));

  // Center Dock's absolute logical X inside the monitor
  const monCenterLeft = Math.floor((monW - centerWidth) / 2);
  const monCenterRight = monCenterLeft + centerWidth;

  const leftAvailableWidth = Math.max(0, monCenterLeft - gap - edgeMargin);
  const rightAvailableWidth = Math.max(0, monW - edgeMargin - (monCenterRight + gap));

  const leftTarget = targetWidthFor("left", params.leftMode, params.leftExpandedWidth);
  const rightTarget = targetWidthFor("right", params.rightMode);

  const leftWidth =
    params.leftMode === "hidden" || leftAvailableWidth < TRIAD_LAYOUT_TOKENS.minVisiblePillWidth
      ? 0
      : Math.min(leftTarget, leftAvailableWidth);
  const rightWidth =
    params.rightMode === "hidden" || rightAvailableWidth < TRIAD_LAYOUT_TOKENS.minVisiblePillWidth
      ? 0
      : Math.min(rightTarget, rightAvailableWidth);

  const leftVisible = leftWidth >= TRIAD_LAYOUT_TOKENS.minVisiblePillWidth;
  const rightVisible = rightWidth >= TRIAD_LAYOUT_TOKENS.minVisiblePillWidth;

  // Symmetric window width around Center Dock guarantees `position_dock_inner`
  // keeps Center Dock at the exact monitor center without shifting when sides expand.
  const leftReach = leftVisible ? leftWidth + gap : 0;
  const rightReach = rightVisible ? rightWidth + gap : 0;
  const maxReach = Math.max(leftReach, rightReach);
  const windowWidth = params.isAppBar
    ? monW
    : Math.min(monW, centerWidth + maxReach * 2);

  const winOffsetInMon = Math.floor((monW - windowWidth) / 2);
  const centerX = monCenterLeft - winOffsetInMon;
  const leftX = centerX - gap - leftWidth;
  const rightX = centerX + centerWidth + gap;

  return {
    windowWidth,
    monitorLogicalWidth: monW,
    gap,
    left: {
      x: leftX,
      y: 0,
      width: leftVisible ? leftWidth : 0,
      height,
      radius: leftVisible ? Math.min(radius, Math.floor(leftWidth / 2)) : 0,
      visible: leftVisible,
    },
    center: {
      x: centerX,
      y: 0,
      width: centerWidth,
      height,
      radius,
      visible: true,
    },
    right: {
      x: rightX,
      y: 0,
      width: rightVisible ? rightWidth : 0,
      height,
      radius: rightVisible ? Math.min(radius, Math.floor(rightWidth / 2)) : 0,
      visible: rightVisible,
    },
    leftAvailableWidth,
    rightAvailableWidth,
    clampedLeft: params.leftMode !== "hidden" && leftWidth < leftTarget,
    clampedRight: params.rightMode !== "hidden" && rightWidth < rightTarget,
  };
}

export function buildTriadWebglCapsules(
  geom: TriadLayoutGeometry,
  yOffset = 0,
  centerHover?: { pointerX: number; hoverMix: number },
): TriadCapsuleDraw[] {
  const out: TriadCapsuleDraw[] = [];
  if (geom.left.visible) {
    out.push({
      centerX: geom.left.x + geom.left.width * 0.5,
      centerY: yOffset + geom.left.height * 0.5,
      width: geom.left.width,
      height: geom.left.height,
      radius: geom.left.radius,
      hoverMix: 0,
      pointerX: 0,
    });
  }
  out.push({
    centerX: geom.center.x + geom.center.width * 0.5,
    centerY: yOffset + geom.center.height * 0.5,
    width: geom.center.width,
    height: geom.center.height,
    radius: geom.center.radius,
    hoverMix: centerHover?.hoverMix,
    pointerX: centerHover?.pointerX,
  });
  if (geom.right.visible) {
    out.push({
      centerX: geom.right.x + geom.right.width * 0.5,
      centerY: yOffset + geom.right.height * 0.5,
      width: geom.right.width,
      height: geom.right.height,
      radius: geom.right.radius,
      hoverMix: 0,
      pointerX: 0,
    });
  }
  return out;
}
