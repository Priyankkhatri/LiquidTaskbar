import { useCallback, useEffect, useRef, useState } from "react";
import { TriadCapsuleDraw } from "../../graphics/LiquidGlassRenderer";
import { createSpring, SpringParams, stepSpring } from "../../motion/SpringSystem";
import { TRIAD_LAYOUT_TOKENS } from "./triadGeometry";
import { LeftPillDropState, TriadCapsuleBounds } from "./triadTypes";

const HOVER_INTENT_MS = 65;
const LEAVE_GRACE_MS = 150;

const EXPAND_SPRING: SpringParams = {
  stiffness: 340,
  damping: 37,
  mass: 1,
  epsilon: 0.002,
  vEpsilon: 0.015,
};

const COLLAPSE_SPRING: SpringParams = {
  stiffness: 460,
  damping: 43,
  mass: 1,
  epsilon: 0.002,
  vEpsilon: 0.015,
};

interface UseLeftPillDropOptions {
  pinned: boolean;
  reducedMotion: boolean;
  popoverOpen: boolean;
  onFrameRedraw: () => void;
  onForceClosePopover: () => void;
}

export function useLeftPillDrop({
  pinned,
  reducedMotion,
  popoverOpen,
  onFrameRedraw,
  onForceClosePopover,
}: UseLeftPillDropOptions) {
  const [dropState, setDropState] = useState<LeftPillDropState>(() => (pinned ? "expanded" : "collapsed"));
  const [contentVisible, setContentVisible] = useState(pinned);
  const pinnedRef = useRef(pinned);
  pinnedRef.current = pinned;
  const pointerInsideRef = useRef(false);

  const stateRef = useRef<LeftPillDropState>(pinned ? "expanded" : "collapsed");
  stateRef.current = dropState;
  const reducedRef = useRef(reducedMotion);
  reducedRef.current = reducedMotion;
  const popoverOpenRef = useRef(popoverOpen);
  popoverOpenRef.current = popoverOpen;

  const pillElRef = useRef<HTMLDivElement | null>(null);
  const boundsRef = useRef<TriadCapsuleBounds>({
    x: 0,
    y: 0,
    width: TRIAD_LAYOUT_TOKENS.leftCollapsedWidth,
    height: 60,
    radius: 30,
    visible: true,
  });

  const springRef = useRef(createSpring(pinned ? 1 : 0));
  const rafRef = useRef(0);
  const lastMsRef = useRef(0);
  const intentTimerRef = useRef<number | null>(null);
  const leaveTimerRef = useRef<number | null>(null);
  const redrawRef = useRef(onFrameRedraw);
  redrawRef.current = onFrameRedraw;
  const closePopoverRef = useRef(onForceClosePopover);
  closePopoverRef.current = onForceClosePopover;

  const clearTimers = useCallback(() => {
    if (intentTimerRef.current !== null) {
      window.clearTimeout(intentTimerRef.current);
      intentTimerRef.current = null;
    }
    if (leaveTimerRef.current !== null) {
      window.clearTimeout(leaveTimerRef.current);
      leaveTimerRef.current = null;
    }
  }, []);

  // Mirrored: Left Pill anchors at its right/center-facing edge and stretches leftward
  const applyDomVisual = useCallback((p: number) => {
    const el = pillElRef.current;
    if (!el) return;
    const b = boundsRef.current;
    const collapsedW = TRIAD_LAYOUT_TOKENS.leftCollapsedWidth;
    const expandedW = Math.max(collapsedW, b.width);
    const curW = collapsedW + (expandedW - collapsedW) * p;
    const clipLeft = Math.max(0, expandedW - curW);
    const r = Math.min(b.radius, curW * 0.5);
    el.style.clipPath =
      clipLeft > 0.5 ? `inset(0px 0px 0px ${clipLeft.toFixed(1)}px round ${r.toFixed(1)}px)` : "";
    const swell = p > 0 && p < 0.28 ? 1 + 0.035 * Math.sin((p / 0.28) * Math.PI) : 1;
    el.style.transform = swell !== 1 ? `scaleY(${swell.toFixed(4)})` : "";
  }, []);

  const stopRaf = useCallback(() => {
    if (rafRef.current) {
      window.cancelAnimationFrame(rafRef.current);
      rafRef.current = 0;
    }
  }, []);

  const startLoop = useCallback(
    (target: 0 | 1) => {
      if (reducedRef.current) {
        stopRaf();
        springRef.current.value = target;
        springRef.current.velocity = 0;
        springRef.current.settled = true;
        applyDomVisual(target);
        setContentVisible(target === 1);
        setDropState(target === 1 ? "expanded" : "collapsed");
        redrawRef.current();
        return;
      }

      if (rafRef.current) return;
      lastMsRef.current = performance.now();

      const tick = (now: number) => {
        rafRef.current = 0;
        const dt = Math.max(0.001, (now - lastMsRef.current) / 1000);
        lastMsRef.current = now;

        const curState = stateRef.current;
        const curTarget = curState === "expanding" || curState === "expanded" ? 1 : 0;
        const params = curTarget === 1 ? EXPAND_SPRING : COLLAPSE_SPRING;
        const moving = stepSpring(springRef.current, curTarget, params, dt);
        const p = Math.max(0, Math.min(1, springRef.current.value));

        applyDomVisual(p);
        if (curTarget === 1 && p >= 0.28) {
          setContentVisible((prev) => (prev ? prev : true));
        } else if (curTarget === 0 && p < 0.45) {
          setContentVisible((prev) => (prev ? false : prev));
        }
        redrawRef.current();

        if (moving) {
          rafRef.current = window.requestAnimationFrame(tick);
        } else {
          springRef.current.value = curTarget;
          if (curTarget === 0 && pillElRef.current) {
            pillElRef.current.style.clipPath = "";
            pillElRef.current.style.transform = "";
          } else {
            applyDomVisual(curTarget);
          }
          setContentVisible(curTarget === 1);
          stateRef.current = curTarget === 1 ? "expanded" : "collapsed";
          setDropState(stateRef.current);
          redrawRef.current();
        }
      };

      rafRef.current = window.requestAnimationFrame(tick);
    },
    [applyDomVisual, stopRaf],
  );

  const beginExpand = useCallback(() => {
    clearTimers();
    if (stateRef.current === "expanded") return;
    const next: LeftPillDropState = reducedRef.current ? "expanded" : "expanding";
    stateRef.current = next;
    setDropState(next);
    startLoop(1);
  }, [clearTimers, startLoop]);

  const beginCollapse = useCallback(() => {
    clearTimers();
    if (pinnedRef.current || popoverOpenRef.current) return;
    if (stateRef.current === "collapsed" || stateRef.current === "hover-intent") {
      stateRef.current = "collapsed";
      setDropState("collapsed");
      setContentVisible(false);
      return;
    }
    setContentVisible(false);
    const next: LeftPillDropState = reducedRef.current ? "collapsed" : "collapsing";
    stateRef.current = next;
    setDropState(next);
    startLoop(0);
  }, [clearTimers, startLoop]);

  const forceCollapse = useCallback(() => {
    clearTimers();
    closePopoverRef.current();
    if (pinnedRef.current) return;
    if (stateRef.current === "collapsed" || stateRef.current === "hover-intent") {
      stateRef.current = "collapsed";
      setDropState("collapsed");
      setContentVisible(false);
      return;
    }
    setContentVisible(false);
    const next: LeftPillDropState = reducedRef.current ? "collapsed" : "collapsing";
    stateRef.current = next;
    setDropState(next);
    startLoop(0);
  }, [clearTimers, startLoop]);

  const onPointerEnter = useCallback(() => {
    pointerInsideRef.current = true;
    if (leaveTimerRef.current !== null) {
      window.clearTimeout(leaveTimerRef.current);
      leaveTimerRef.current = null;
    }
    const st = stateRef.current;
    if (st === "expanded" || st === "expanding") return;
    if (st === "collapsing") {
      beginExpand();
      return;
    }
    if (st === "collapsed") {
      stateRef.current = "hover-intent";
      setDropState("hover-intent");
      intentTimerRef.current = window.setTimeout(() => {
        intentTimerRef.current = null;
        if (stateRef.current === "hover-intent") {
          beginExpand();
        }
      }, reducedRef.current ? 15 : HOVER_INTENT_MS);
    }
  }, [beginExpand]);

  const onPointerLeave = useCallback(() => {
    pointerInsideRef.current = false;
    if (intentTimerRef.current !== null) {
      window.clearTimeout(intentTimerRef.current);
      intentTimerRef.current = null;
    }
    const st = stateRef.current;
    if (st === "hover-intent") {
      stateRef.current = "collapsed";
      setDropState("collapsed");
      return;
    }
    if (st === "collapsed" || st === "collapsing") return;
    if (pinnedRef.current || popoverOpenRef.current) return;

    if (leaveTimerRef.current !== null) {
      window.clearTimeout(leaveTimerRef.current);
    }
    leaveTimerRef.current = window.setTimeout(() => {
      leaveTimerRef.current = null;
      beginCollapse();
    }, LEAVE_GRACE_MS);
  }, [beginCollapse]);

  useEffect(() => {
    if (pinned) {
      if (stateRef.current !== "expanded" && stateRef.current !== "expanding") {
        beginExpand();
      }
    } else if (!pointerInsideRef.current && !popoverOpenRef.current) {
      if (stateRef.current === "expanded" || stateRef.current === "expanding") {
        beginCollapse();
      }
    }
  }, [pinned, beginExpand, beginCollapse]);

  const syncBounds = useCallback(
    (bounds: TriadCapsuleBounds) => {
      boundsRef.current = bounds;
      applyDomVisual(springRef.current.value);
    },
    [applyDomVisual],
  );

  const getDynamicLeftCapsule = useCallback((base: TriadCapsuleBounds): TriadCapsuleDraw | null => {
    if (!base.visible) return null;
    const p = Math.max(0, Math.min(1, springRef.current.value));
    const collapsedW = TRIAD_LAYOUT_TOKENS.leftCollapsedWidth;
    const expandedW = Math.max(collapsedW, base.width);
    const w = collapsedW + (expandedW - collapsedW) * p;
    const dropletSwell = p > 0 && p < 0.28 ? 1 + 0.035 * Math.sin((p / 0.28) * Math.PI) : 1;
    const h = base.height * dropletSwell;
    const r = Math.min(base.radius, w * 0.5, h * 0.5);
    const hoverGlow =
      stateRef.current === "hover-intent"
        ? 0.45
        : p > 0 && p < 1
          ? 0.65 * (1 - p * 0.5)
          : 0;
    return {
      // Right edge stays pinned at (base.x + expandedW) facing Center Dock
      centerX: base.x + expandedW - w * 0.5,
      centerY: base.height * 0.5,
      width: w,
      height: h,
      radius: r,
      hoverMix: hoverGlow,
      pointerX: 0.85,
    };
  }, []);

  useEffect(() => {
    return () => {
      clearTimers();
      stopRaf();
    };
  }, [clearTimers, stopRaf]);

  const isExpandedLayout =
    dropState === "expanding" || dropState === "expanded" || dropState === "collapsing";

  return {
    dropState,
    isExpandedLayout,
    contentVisible,
    pillElRef,
    onPointerEnter,
    onPointerLeave,
    beginExpand,
    beginCollapse,
    forceCollapse,
    syncBounds,
    getDynamicLeftCapsule,
    getProgress: () => springRef.current.value,
  };
}
