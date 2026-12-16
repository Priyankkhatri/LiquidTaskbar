import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { AnimationController } from "./AnimationController";
import { resolveMotionPresets } from "./MotionPresets";
import { MotionProfileName, resolveEffectiveMotionProfile } from "./MotionProfile";

export function useReducedMotion(externalReducedMotion = false): boolean {
  const [reduced, setReduced] = useState<boolean>(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
      return false;
    }
    return window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  });

  useEffect(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") return;
    const mq = window.matchMedia("(prefers-reduced-motion: reduce)");
    const update = () => setReduced(mq.matches);
    update();
    if (typeof mq.addEventListener === "function") {
      mq.addEventListener("change", update);
      return () => mq.removeEventListener("change", update);
    }
    mq.addListener(update);
    return () => mq.removeListener(update);
  }, []);

  return reduced || externalReducedMotion;
}

export function useMotionProfile(
  profileName: MotionProfileName,
  dockHeight: number,
  customMagnification?: number,
  externalReducedMotion = false,
) {
  const reducedMotion = useReducedMotion(externalReducedMotion);
  const profile = useMemo(
    () => resolveEffectiveMotionProfile(profileName, reducedMotion, dockHeight, customMagnification),
    [profileName, reducedMotion, dockHeight, customMagnification],
  );
  const presets = useMemo(() => resolveMotionPresets(profile), [profile]);
  return { profile, presets, reducedMotion };
}

export function useDockMotion(
  profileName: MotionProfileName,
  dockHeight: number,
  dockEdge: "bottom" | "top",
  itemIds: string[],
  customMagnification?: number,
  attentionIds?: Set<string>,
  externalReducedMotion = false,
) {
  const { profile, presets, reducedMotion } = useMotionProfile(
    profileName,
    dockHeight,
    customMagnification,
    externalReducedMotion,
  );
  const controllerRef = useRef<AnimationController | null>(null);
  if (!controllerRef.current) {
    controllerRef.current = new AnimationController(profile);
  }

  useEffect(() => {
    controllerRef.current?.setProfile(profile, dockEdge === "top");
  }, [profile, dockEdge]);

  useEffect(() => {
    controllerRef.current?.syncActiveIds(itemIds, attentionIds);
  }, [itemIds, attentionIds]);

  useEffect(() => {
    const onResize = () => controllerRef.current?.invalidateRects();
    window.addEventListener("resize", onResize);
    return () => {
      window.removeEventListener("resize", onResize);
      controllerRef.current?.dispose();
    };
  }, []);

  const registerIcon = useCallback((id: string, el: HTMLElement | null) => {
    controllerRef.current?.registerIcon(id, el);
  }, []);

  const onDockPointerMove = useCallback((clientX: number, normX: number) => {
    controllerRef.current?.setPointer(clientX, normX);
  }, []);

  const onDockPointerLeave = useCallback(() => {
    controllerRef.current?.clearPointer();
  }, []);

  const triggerLaunch = useCallback((id: string, kind: "launch" | "activate") => {
    controllerRef.current?.triggerLaunch(id, kind);
  }, []);

  const setShaderRedraw = useCallback((cb: (() => void) | null) => {
    controllerRef.current?.setShaderRedraw(cb);
  }, []);

  return {
    controllerRef,
    profile,
    presets,
    reducedMotion,
    registerIcon,
    onDockPointerMove,
    onDockPointerLeave,
    triggerLaunch,
    setShaderRedraw,
  };
}
