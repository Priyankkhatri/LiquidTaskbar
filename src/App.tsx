import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { AnimatePresence, motion } from "framer-motion";
import { Bell, Layers, LayoutGrid, SlidersHorizontal } from "lucide-react";
import { CustomizerPanel } from "./components/CustomizerPanel";
import { DockClock } from "./components/DockClock";
import { DockContextMenu } from "./components/DockContextMenu";
import { DockItem } from "./components/DockItem";
import { LiquidBackdropCanvas } from "./components/LiquidBackdropCanvas";
import { LiquidGlassFilter } from "./components/LiquidGlassFilter";
import { getWebglLifecycleSnapshot, LiquidGlassSurface, WebglSurfaceStats } from "./components/LiquidGlassSurface";
import { MediaControls } from "./components/MediaControls";
import { MemoryMetrics, SystemStatus, SystemTrayCluster } from "./components/SystemTrayCluster";
import { TriadLeftPill } from "./components/triad/TriadLeftPill";
import { TriadRightPill } from "./components/triad/TriadRightPill";
import { buildTriadWebglCapsules, computeTriadGeometry, TRIAD_LAYOUT_TOKENS } from "./components/triad/triadGeometry";
import { TriadPillMode, TriadRightPopoverKind } from "./components/triad/triadTypes";
import { useLeftPillDrop } from "./components/triad/useLeftPillDrop";
import { useRightPillDrop } from "./components/triad/useRightPillDrop";
import { useTriadState } from "./components/triad/useTriadState";
import { useTriadWeather } from "./components/triad/useTriadWeather";
import { usePersistentState } from "./hooks/usePersistentState";
import { useDockMotion } from "./motion/useDockMotion";
import { usePreviewStateMachine } from "./motion/usePreviewStateMachine";
import { BlurMode, DEFAULT_THEME, DockAppItem, GlassRendererMode, PinnedApp, ThemeConfig } from "./types";
import { hexToRgb } from "./utils/color";
import { areDockWindowsEqual, areMemoryMetricsEqual, areSystemStatusesEqual } from "./utils/stateDiff";
import { migrateStoredTheme, sanitizePinnedApps } from "./utils/themeMigration";

const STORAGE_KEY = "liquid_taskbar_theme_v7";
const PINNED_KEY = "liquid_taskbar_pinned_v1";
const IS_SECONDARY_DOCK =
  typeof window !== "undefined" &&
  new URLSearchParams(window.location.search).get("window") === "dock";

interface DockEnvironment {
  windows: DockAppItem[];
  isFullscreen: boolean;
  cursorAtBottom: boolean;
  outsideClickSeq?: number;
  nativeTaskbarHidden?: boolean;
  osReducedMotion?: boolean;
}

interface ContextMenuState {
  item: DockAppItem;
  x: number;
}

export default function App() {
  const [theme, setTheme] = usePersistentState<ThemeConfig>(
    STORAGE_KEY,
    DEFAULT_THEME,
    migrateStoredTheme,
  );
  const [pinnedApps, setPinnedApps] = usePersistentState<PinnedApp[]>(
    PINNED_KEY,
    [],
    (merged) => sanitizePinnedApps(merged),
  );

  const [openWindows, setOpenWindows] = useState<DockAppItem[]>([]);
  const [isFullscreen, setIsFullscreen] = useState(false);
  const [cursorAtBottom, setCursorAtBottom] = useState(false);
  const [isHoveringDock, setIsHoveringDock] = useState(false);
  const [sys, setSys] = useState<SystemStatus>({
    batteryPercent: 100,
    isCharging: true,
    hasBattery: true,
    volumePercent: 100,
    isMuted: false,
    wifiConnected: true,
  });
  const [customizerOpen, setCustomizerOpen] = useState(false);
  const [ctxMenu, setCtxMenu] = useState<ContextMenuState | null>(null);
  const [isLightBackdrop, setIsLightBackdrop] = useState(false);
  const [nativeTaskbarHidden, setNativeTaskbarHidden] = useState(theme.hideNativeTaskbar);
  const [runAtStartup, setRunAtStartup] = useState(false);
  const [mem, setMem] = useState<MemoryMetrics | null>(null);
  const [captureUs, setCaptureUs] = useState<number | null>(null);
  const lastCaptureUiSyncRef = useRef(0);
  const handleSampleTiming = useCallback((us: number) => {
    const now = performance.now();
    if (now - lastCaptureUiSyncRef.current >= 250) {
      lastCaptureUiSyncRef.current = now;
      setCaptureUs(us);
    }
  }, []);
  const pointerNormXRef = useRef(0);
  const pointerRedrawRef = useRef<(() => void) | null>(null);
  const lastOutsideSeqRef = useRef<number | null>(null);
  const didMountTaskbarSyncRef = useRef(false);
  const pollEnvRef = useRef<(() => void) | null>(null);
  const dismissPreviewRef = useRef<(() => void) | null>(null);
  const [rendererMode, setRendererMode] = useState<GlassRendererMode>("webgl");
  const [webglFallback, setWebglFallback] = useState(false);
  const [webglContextLost, setWebglContextLost] = useState(false);
  const [qaVeilOverride, setQaVeilOverride] = useState<number | null>(null);
  const [qaBlurOverride, setQaBlurOverride] = useState<BlurMode | null>(null);
  const [qaForceInitFail, setQaForceInitFail] = useState(false);
  const [qaForceShowDock, setQaForceShowDock] = useState<boolean | null>(null);
  const [osReducedMotion, setOsReducedMotion] = useState(false);
  const [qaForceReducedMotion, setQaForceReducedMotion] = useState<boolean | null>(null);
  const [monitorLogicalWidth, setMonitorLogicalWidth] = useState<number>(() =>
    typeof window !== "undefined" ? Math.max(320, window.screen?.width || 1920) : 1920,
  );
  const triad = useTriadState();
  const [rightPopover, setRightPopover] = useState<TriadRightPopoverKind>(null);
  const [weatherPopoverOpen, setWeatherPopoverOpen] = useState(false);
  const leftDropRef = useRef<{ forceCollapse: () => void } | null>(null);
  const rightDropRef = useRef<{ forceCollapse: () => void } | null>(null);
  const weather = useTriadWeather(theme.weatherEnabled, theme.weatherLocation, !IS_SECONDARY_DOCK);
  const interactionRef = useRef<{ dismiss: (reason: "escape" | "outside" | "blur" | "fullscreen") => void } | null>(null);
  const lastMetricWriteRef = useRef(0);

  const effectiveRenderer: GlassRendererMode =
    webglFallback || webglContextLost ? "canvas" : rendererMode;
  const effectiveRendererRef = useRef<GlassRendererMode>(effectiveRenderer);
  effectiveRendererRef.current = effectiveRenderer;

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    const qaApi = (window as unknown as Record<string, { getState?: () => unknown }>).__LIQUID_WEBGL_QA__;
    invoke("debug_write_qa_metrics", {
      json: JSON.stringify({
        mode: effectiveRenderer,
        webglFallback,
        webglContextLost,
        lifecycle: qaApi?.getState?.() ?? getWebglLifecycleSnapshot(),
        ts: Date.now(),
      }),
    }).catch(() => {});
  }, [effectiveRenderer, webglFallback, webglContextLost]);

  const handleWebglFallback = useCallback((reason: string) => {
    console.warn("LiquidGlassSurface fallback to Canvas:", reason);
    setWebglFallback(true);
  }, []);

  const handleWebglContextLost = useCallback(() => {
    console.warn("LiquidGlassSurface context lost — activating temporary Canvas fallback");
    setWebglContextLost(true);
  }, []);

  const handleWebglContextRestored = useCallback(() => {
    console.info("LiquidGlassSurface context restored — resuming WebGL shader");
    setWebglContextLost(false);
    setWebglFallback(false);
  }, []);

  const handleRenderStats = useCallback((stats: WebglSurfaceStats) => {
    if (!import.meta.env.DEV || effectiveRendererRef.current !== "webgl") return;
    const now = performance.now();
    if (now - lastMetricWriteRef.current < 450) return;
    lastMetricWriteRef.current = now;
    const qaApi = (window as unknown as Record<string, { getState?: () => unknown }>).__LIQUID_WEBGL_QA__;
    invoke("debug_write_qa_metrics", {
      json: JSON.stringify({
        ...stats,
        mode: effectiveRendererRef.current,
        lifecycle: qaApi?.getState?.() ?? getWebglLifecycleSnapshot(),
        ts: Date.now(),
      }),
    }).catch(() => {});
  }, []);

  const handleLumaFlip = useCallback((light: boolean) => {
    setIsLightBackdrop(light);
  }, []);

  const tooltipTimerRef = useRef<number | null>(null);
  const tooltipVisibleRef = useRef(false);
  const tooltipTargetRef = useRef<HTMLElement | null>(null);
  const isLightBackdropRef = useRef(isLightBackdrop);
  isLightBackdropRef.current = isLightBackdrop;

  const dismissTooltip = useCallback(() => {
    if (tooltipTimerRef.current !== null) {
      window.clearTimeout(tooltipTimerRef.current);
      tooltipTimerRef.current = null;
    }
    tooltipTargetRef.current = null;
    if (tooltipVisibleRef.current) {
      tooltipVisibleRef.current = false;
      invoke("hide_dock_tooltip").catch(() => {});
    }
  }, []);

  useEffect(() => {
    return () => {
      dismissTooltip();
    };
  }, [dismissTooltip]);

  useEffect(() => {
    if (ctxMenu) dismissTooltip();
  }, [ctxMenu, dismissTooltip]);

  useEffect(() => {
    invoke<boolean>("get_run_at_startup").then(setRunAtStartup).catch(() => {});
  }, []);

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    const unlistenPromise = listen<string>("qa-control", (ev) => {
      try {
        const msg = JSON.parse(ev.payload) as {
          mode?: GlassRendererMode;
          width?: number;
          height?: number;
          veilAlphaOverride?: number | null;
          blurModeOverride?: BlurMode | null;
          simulateContextLoss?: "lose" | "restore" | null;
          simulateInitFail?: boolean | null;
          forceShowDock?: boolean | null;
          forceReducedMotion?: boolean | null;
          themePatch?: Partial<ThemeConfig>;
        };
        if (msg.width && msg.height) {
          invoke("set_backdrop_resolution", { width: msg.width, height: msg.height }).catch(() => {});
        }
        if ("veilAlphaOverride" in msg) {
          setQaVeilOverride(msg.veilAlphaOverride ?? null);
        }
        if ("blurModeOverride" in msg) {
          setQaBlurOverride(msg.blurModeOverride ?? null);
        }
        if ("forceShowDock" in msg) {
          setQaForceShowDock(msg.forceShowDock ?? null);
        }
        if ("forceReducedMotion" in msg) {
          setQaForceReducedMotion(msg.forceReducedMotion ?? null);
        }
        if (msg.themePatch) {
          updateTheme(msg.themePatch);
        }
        if ("simulateInitFail" in msg) {
          const fail = Boolean(msg.simulateInitFail);
          setQaForceInitFail(fail);
          if (!fail) setWebglFallback(false);
        }
        if (msg.simulateContextLoss === "lose" || msg.simulateContextLoss === "restore") {
          const qaApi = (window as unknown as Record<string, {
            loseContext?: () => void;
            restoreContext?: () => void;
            getState?: () => unknown;
          }>).__LIQUID_WEBGL_QA__;
          if (msg.simulateContextLoss === "lose") qaApi?.loseContext?.();
          else qaApi?.restoreContext?.();
        }
        if (msg.mode === "canvas" || msg.mode === "webgl") {
          setWebglFallback(false);
          setWebglContextLost(false);
          setRendererMode(msg.mode);
        }
        setTimeout(() => {
          const qaApi = (window as unknown as Record<string, { getState?: () => unknown }>).__LIQUID_WEBGL_QA__;
          const snap = qaApi?.getState?.() ?? { ...getWebglLifecycleSnapshot(), contextLost: false };
          invoke("debug_write_qa_metrics", {
            json: JSON.stringify({
              mode: msg.simulateInitFail ? "canvas" : (msg.mode ?? effectiveRenderer),
              lifecycle: snap,
              ts: Date.now(),
            }),
          }).catch(() => {});
        }, 160);
      } catch {
        // Ignore malformed debug control payload
      }
    });
    return () => {
      unlistenPromise.then((u) => u()).catch(() => {});
    };
  }, []);

  useEffect(() => {
    const onBlur = () => {
      interactionRef.current?.dismiss("blur");
      onDockPointerLeave();
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        interactionRef.current?.dismiss("escape");
      }
    };
    window.addEventListener("blur", onBlur);
    window.addEventListener("keydown", onKeyDown);
    return () => {
      window.removeEventListener("blur", onBlur);
      window.removeEventListener("keydown", onKeyDown);
    };
  }, []);

  useEffect(() => {
    let active = true;
    const pollEnv = (includeWindows = false) => {
      invoke<DockEnvironment>("get_dock_environment", { includeWindows })
        .then((env) => {
          if (!active) return;
          if (includeWindows) {
            setOpenWindows((prev) => (areDockWindowsEqual(prev, env.windows) ? prev : env.windows));
          }
          setIsFullscreen((prev) => (prev === env.isFullscreen ? prev : env.isFullscreen));
          setCursorAtBottom((prev) => (prev === env.cursorAtBottom ? prev : env.cursorAtBottom));
          if (typeof env.outsideClickSeq === "number") {
            if (lastOutsideSeqRef.current !== null && env.outsideClickSeq !== lastOutsideSeqRef.current) {
              interactionRef.current?.dismiss("outside");
              dismissPreviewRef.current?.();
            }
            lastOutsideSeqRef.current = env.outsideClickSeq;
          }
          if (typeof env.nativeTaskbarHidden === "boolean") {
            const nextHidden = env.nativeTaskbarHidden;
            setNativeTaskbarHidden((prev) => (prev === nextHidden ? prev : nextHidden));
          }
          if (typeof env.osReducedMotion === "boolean") {
            const nextRm = env.osReducedMotion;
            setOsReducedMotion((prev) => (prev === nextRm ? prev : nextRm));
          }
          if (env.isFullscreen) {
            interactionRef.current?.dismiss("fullscreen");
            dismissPreviewRef.current?.();
          }
        })
        .catch(() => {});
    };
    pollEnvRef.current = () => pollEnv(true);
    const pollSystem = () => {
      invoke<SystemStatus>("get_system_status")
        .then((s) => {
          if (active) {
            setSys((prev) => (areSystemStatusesEqual(prev, s) ? prev : s));
          }
        })
        .catch(() => {});
      invoke<MemoryMetrics>("get_memory_metrics")
        .then((m) => {
          if (active) {
            setMem((prev) => (areMemoryMetricsEqual(prev, m) ? prev : m));
          }
        })
        .catch(() => {});
    };
    pollEnv(true);
    pollSystem();
    const wId = setInterval(() => pollEnv(false), 450);
    const sId = setInterval(pollSystem, 2500);
    const unlistenWindowsPromise = listen<DockAppItem[]>("dock-windows-updated", (ev) => {
      if (!active || !Array.isArray(ev.payload)) return;
      setOpenWindows((prev) => (areDockWindowsEqual(prev, ev.payload) ? prev : ev.payload));
    });
    const unlistenWakePromise = listen("dock-env-refresh", () => {
      if (active) {
        pollEnv(true);
        invoke<[number, number]>("get_monitor_logical_size")
          .then((sz) => {
            if (active && Array.isArray(sz) && sz[0] >= 320) {
              setMonitorLogicalWidth(sz[0]);
            }
          })
          .catch(() => {});
      }
    });
    invoke<[number, number]>("get_monitor_logical_size")
      .then((sz) => {
        if (active && Array.isArray(sz) && sz[0] >= 320) {
          setMonitorLogicalWidth(sz[0]);
        }
      })
      .catch(() => {});
    const unlistenOutsidePromise = listen("dock-outside-click", () => {
      if (active) {
        interactionRef.current?.dismiss("outside");
        dismissPreviewRef.current?.();
      }
    });
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        interactionRef.current?.dismiss("escape");
        dismissPreviewRef.current?.();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => {
      active = false;
      pollEnvRef.current = null;
      clearInterval(wId);
      clearInterval(sId);
      window.removeEventListener("keydown", onKeyDown);
      unlistenWindowsPromise.then((u) => u()).catch(() => {});
      unlistenWakePromise.then((u) => u()).catch(() => {});
      unlistenOutsidePromise.then((u) => u()).catch(() => {});
    };
  }, []);

  const dockHoverLeaveTimerRef = useRef<number | null>(null);
  const handleStageMouseEnter = useCallback(() => {
    if (dockHoverLeaveTimerRef.current !== null) {
      window.clearTimeout(dockHoverLeaveTimerRef.current);
      dockHoverLeaveTimerRef.current = null;
    }
    setIsHoveringDock(true);
  }, []);
  const handleStageMouseLeave = useCallback(() => {
    if (dockHoverLeaveTimerRef.current !== null) {
      window.clearTimeout(dockHoverLeaveTimerRef.current);
    }
    dockHoverLeaveTimerRef.current = window.setTimeout(() => {
      dockHoverLeaveTimerRef.current = null;
      setIsHoveringDock(false);
    }, 180);
  }, []);

  const shouldShowDock = useMemo(() => {
    if (import.meta.env.DEV && qaForceShowDock !== null) return qaForceShowDock;
    if (customizerOpen || ctxMenu || rightPopover !== null || weatherPopoverOpen) return true;
    if (theme.hideOnFullscreen && isFullscreen) {
      return cursorAtBottom || isHoveringDock;
    }
    if (theme.autoHide) {
      return cursorAtBottom || isHoveringDock;
    }
    return true;
  }, [
    qaForceShowDock,
    customizerOpen,
    ctxMenu,
    rightPopover,
    weatherPopoverOpen,
    theme.hideOnFullscreen,
    theme.autoHide,
    isFullscreen,
    cursorAtBottom,
    isHoveringDock,
  ]);

  useEffect(() => {
    if (!shouldShowDock || isFullscreen) {
      dismissTooltip();
    }
  }, [shouldShowDock, isFullscreen, dismissTooltip]);

  useEffect(() => {
    if (shouldShowDock) {
      invoke("set_dock_visible", { visible: true }).catch(() => {});
      return;
    }
    const t = setTimeout(() => {
      invoke("set_dock_visible", { visible: false }).catch(() => {});
    }, 240);
    return () => clearTimeout(t);
  }, [shouldShowDock]);

  const apps = useMemo<DockAppItem[]>(() => {
    const pinnedSet = new Set(pinnedApps.map((p) => p.processName.toLowerCase()));
    const result: DockAppItem[] = [];

    for (const win of openWindows) {
      result.push({
        ...win,
        isPinned: pinnedSet.has(win.processName.toLowerCase()),
      });
    }

    const openProcs = new Set(openWindows.map((w) => w.processName.toLowerCase()));
    for (const pin of pinnedApps) {
      if (!openProcs.has(pin.processName.toLowerCase())) {
        result.push({
          id: `pin:${pin.processName}`,
          title: pin.title,
          processName: pin.processName,
          exePath: pin.exePath,
          iconDataUrl: pin.iconDataUrl,
          isPinned: true,
          isActive: false,
        });
      }
    }
    return result;
  }, [openWindows, pinnedApps]);

  const itemIds = useMemo(() => apps.map((a) => a.id), [apps]);
  const attentionIds = useMemo(() => {
    const s = new Set<string>();
    for (const a of apps) {
      if (a.needsAttention) s.add(a.id);
    }
    return s;
  }, [apps]);

  const {
    controllerRef,
    presets: motionPresets,
    reducedMotion,
    registerIcon,
    onDockPointerMove,
    onDockPointerLeave,
    triggerLaunch,
    setShaderRedraw,
  } = useDockMotion(
    theme.motionProfile,
    theme.dockHeight,
    theme.dockEdge,
    itemIds,
    theme.magnification,
    attentionIds,
    Boolean(osReducedMotion || qaForceReducedMotion === true),
  );

  const {
    originItemId: previewOriginItemId,
    onHoverAppIcon,
    onLeaveAppIcon,
    dismissPreview,
    getSnapshot: getPreviewSnapshot,
  } = usePreviewStateMachine({
    motionProfile: theme.motionProfile,
    reducedMotion,
    isLightBackdrop,
    isTopEdge: theme.dockEdge === "top",
    theme: {
      refractionStrength: theme.refractionStrength,
      glassOpacity: theme.glassOpacity,
      cornerRadius: theme.cornerRadius,
      dockMode: theme.dockMode,
      blurMode: theme.blurMode,
    },
    blocked: customizerOpen || Boolean(ctxMenu) || !shouldShowDock || (theme.hideOnFullscreen && isFullscreen),
    onPreviewOpening: dismissTooltip,
    onWindowClosed: () => {
      pollEnvRef.current?.();
    },
  });
  dismissPreviewRef.current = dismissPreview;

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    (window as unknown as Record<string, unknown>).__LIQUID_PREVIEW_MAIN_QA__ = {
      getState: () => getPreviewSnapshot(),
      dismiss: () => dismissPreview(),
    };
    return () => {
      delete (window as unknown as Record<string, unknown>).__LIQUID_PREVIEW_MAIN_QA__;
    };
  }, [getPreviewSnapshot, dismissPreview]);

  const handleDockItemHoverPreview = useCallback(
    (hovered: DockAppItem, el: HTMLElement) => {
      if (!hovered.hwnd) return;
      const dockEl = el.closest(".liquid-dock");
      const dockRect = dockEl ? dockEl.getBoundingClientRect() : el.getBoundingClientRect();
      const er = el.getBoundingClientRect();
      const w = Math.max(1, window.innerWidth);
      const h = Math.max(1, window.innerHeight);
      onHoverAppIcon({
        item: hovered,
        relIconCenterX: (er.left + er.width * 0.5) / w,
        relDockTop: dockRect.top / h,
        relDockBottom: dockRect.bottom / h,
      });
    },
    [onHoverAppIcon],
  );

  const handleDockItemLeavePreview = useCallback(() => {
    onLeaveAppIcon();
  }, [onLeaveAppIcon]);

  useEffect(() => {
    setShaderRedraw(() => pointerRedrawRef.current?.());
    return () => setShaderRedraw(null);
  }, [setShaderRedraw]);

  const getShaderHoverState = useCallback(() => {
    return (
      controllerRef.current?.getShaderHoverState() ?? {
        mix: 0,
        normX: pointerNormXRef.current,
        intensity: 0.55,
        active: false,
      }
    );
  }, [controllerRef]);

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    (window as unknown as Record<string, unknown>).__LIQUID_MOTION_QA__ = {
      getState: () => controllerRef.current?.getDiagnostics() ?? null,
      reset: () => controllerRef.current?.resetDiagnostics(),
      triggerLaunch: (id: string, kind: "launch" | "activate" = "launch") =>
        controllerRef.current?.triggerLaunch(id, kind),
      setPointer: (clientX: number, normX: number) =>
        controllerRef.current?.setPointer(clientX, normX),
      clearPointer: () => controllerRef.current?.clearPointer(),
    };
    return () => {
      delete (window as unknown as Record<string, unknown>).__LIQUID_MOTION_QA__;
    };
  }, [controllerRef]);

  const dockItemTheme = useMemo(
    () => ({ dockHeight: theme.dockHeight, dockEdge: theme.dockEdge }),
    [theme.dockHeight, theme.dockEdge],
  );

  const dockWidth = useMemo(() => {
    const itemStep = Math.max(38, Math.round(theme.dockHeight * 0.6) + 10);
    const appSpace = Math.max(1, apps.length) * itemStep;
    const mediaSpace = theme.showMediaControls ? 96 : 0;
    const taskViewSpace = theme.showTaskView ? 38 : 0;
    const statsSpace = theme.showSystemStats ? 58 : 0;
    const clockDelta = (!theme.use24HourClock ? 18 : 0) + (!theme.showDate ? -22 : 0);
    const traySpace = (sys.hasBattery ? 305 : 245) + clockDelta;
    const raw = appSpace + mediaSpace + taskViewSpace + statsSpace + traySpace + 92;
    const base = customizerOpen ? Math.max(raw, 640) : raw;
    if (theme.dockMode === "appbar") return base;
    const anyPinned = theme.leftPillPinned || theme.rightPillPinned;
    const minSideWidth = anyPinned && monitorLogicalWidth >= 1100 ? 160 : TRIAD_LAYOUT_TOKENS.leftCollapsedWidth;
    const sideReserve = 2 * (TRIAD_LAYOUT_TOKENS.edgeMargin + TRIAD_LAYOUT_TOKENS.gap + minSideWidth);
    const maxCenter = Math.max(280, monitorLogicalWidth - sideReserve);
    return Math.min(base, maxCenter);
  }, [
    apps.length,
    theme.dockHeight,
    theme.showMediaControls,
    theme.showTaskView,
    theme.showSystemStats,
    theme.use24HourClock,
    theme.showDate,
    theme.dockMode,
    theme.leftPillPinned,
    theme.rightPillPinned,
    sys.hasBattery,
    customizerOpen,
    monitorLogicalWidth,
  ]);

  const leftDrop = useLeftPillDrop({
    pinned: theme.leftPillPinned,
    reducedMotion,
    popoverOpen: weatherPopoverOpen,
    onFrameRedraw: () => pointerRedrawRef.current?.(),
    onForceClosePopover: () => setWeatherPopoverOpen(false),
  });
  leftDropRef.current = leftDrop;
  const effectiveLeftMode: TriadPillMode =
    triad.leftMode === "hidden" ? "hidden" : leftDrop.isExpandedLayout ? "expanded" : "collapsed";

  const rightDrop = useRightPillDrop({
    pinned: theme.rightPillPinned,
    reducedMotion,
    popoverOpen: rightPopover !== null,
    onFrameRedraw: () => pointerRedrawRef.current?.(),
    onForceClosePopover: () => setRightPopover(null),
  });
  rightDropRef.current = rightDrop;
  const effectiveRightMode: TriadPillMode =
    triad.rightMode === "hidden" ? "hidden" : rightDrop.isExpandedLayout ? "expanded" : "collapsed";

  interactionRef.current = {
    dismiss: (reason) => {
      dismissTooltip();
      if (reason === "escape") {
        if (ctxMenu || customizerOpen) {
          setCtxMenu(null);
          setCustomizerOpen(false);
          return;
        }
        if (rightPopover !== null || weatherPopoverOpen) {
          setRightPopover(null);
          setWeatherPopoverOpen(false);
          return;
        }
        leftDrop.forceCollapse();
        rightDrop.forceCollapse();
        return;
      }
      setCtxMenu(null);
      if (reason === "fullscreen") {
        setCustomizerOpen(false);
      }
      setRightPopover(null);
      setWeatherPopoverOpen(false);
      leftDrop.forceCollapse();
      rightDrop.forceCollapse();
    },
  };

  const anyTriadPopover =
    (rightPopover !== null && effectiveRightMode === "expanded") ||
    (weatherPopoverOpen && effectiveLeftMode === "expanded" && theme.weatherEnabled);

  const windowHeight = customizerOpen
    ? theme.dockHeight + 464
    : ctxMenu
      ? theme.dockHeight + 172
      : anyTriadPopover
        ? theme.dockHeight + 132
        : theme.dockHeight;

  const triadGeometry = useMemo(
    () =>
      computeTriadGeometry({
        monitorLogicalWidth,
        centerWidth: dockWidth,
        dockHeight: theme.dockHeight,
        cornerRadius: theme.cornerRadius,
        isAppBar: theme.dockMode === "appbar",
        leftExpandedWidth: theme.weatherEnabled ? 340 : 296,
        leftMode: effectiveLeftMode,
        rightMode: effectiveRightMode,
      }),
    [
      monitorLogicalWidth,
      dockWidth,
      theme.dockHeight,
      theme.cornerRadius,
      theme.dockMode,
      theme.weatherEnabled,
      effectiveLeftMode,
      effectiveRightMode,
    ],
  );

  const triadCapsules = useMemo(
    () => buildTriadWebglCapsules(triadGeometry, 0),
    [triadGeometry],
  );

  const getDynamicTriadCapsules = useCallback(() => {
    const base = triadCapsules;
    const out = base.slice();
    let idx = 0;
    if (triadGeometry.left.visible) {
      const dynLeft = leftDrop.getDynamicLeftCapsule(triadGeometry.left);
      if (dynLeft) out[idx] = dynLeft;
      idx += 1;
    }
    idx += 1; // Center Pill
    if (triadGeometry.right.visible && idx < out.length) {
      const dynRight = rightDrop.getDynamicRightCapsule(triadGeometry.right);
      if (dynRight) out[idx] = dynRight;
    }
    return out;
  }, [triadCapsules, triadGeometry.left, triadGeometry.right, leftDrop, rightDrop]);

  const latestHitRectsRef = useRef<Array<[number, number, number, number]>>([]);

  useEffect(() => {
    if (!shouldShowDock) {
      latestHitRectsRef.current = [];
      invoke("set_triad_hit_rects", { rects: [] }).catch(() => {});
      return;
    }
    const pillY = theme.dockEdge === "top" ? 0 : windowHeight - theme.dockHeight;
    const rects: Array<[number, number, number, number]> = [];
    if (triadGeometry.left.visible) {
      rects.push([
        triadGeometry.left.x,
        pillY,
        triadGeometry.left.x + triadGeometry.left.width,
        pillY + theme.dockHeight,
      ]);
    }
    rects.push([
      triadGeometry.center.x,
      pillY,
      triadGeometry.center.x + triadGeometry.center.width,
      pillY + theme.dockHeight,
    ]);
    if (triadGeometry.right.visible) {
      rects.push([
        triadGeometry.right.x,
        pillY,
        triadGeometry.right.x + triadGeometry.right.width,
        pillY + theme.dockHeight,
      ]);
    }
    if (customizerOpen || ctxMenu) {
      rects.push([0, 0, triadGeometry.windowWidth, windowHeight]);
    } else {
      if (rightPopover && effectiveRightMode === "expanded" && triadGeometry.right.visible) {
        const popW = 216;
        const minL = Math.max(4, triadGeometry.right.x);
        const maxL = Math.max(minL, triadGeometry.windowWidth - popW - 4);
        const popLeft = Math.min(maxL, Math.max(minL, triadGeometry.right.x + triadGeometry.right.width - popW));
        rects.push([popLeft, 0, popLeft + popW, windowHeight]);
      }
      if (weatherPopoverOpen && effectiveLeftMode === "expanded" && theme.weatherEnabled && triadGeometry.left.visible) {
        const popW = 216;
        const minL = Math.max(4, triadGeometry.left.x);
        const maxL = Math.max(minL, Math.min(triadGeometry.windowWidth - popW - 4, triadGeometry.left.x + triadGeometry.left.width - popW));
        const popLeft = Math.min(maxL, Math.max(minL, triadGeometry.left.x + triadGeometry.left.width - popW));
        rects.push([popLeft, 0, popLeft + popW, windowHeight]);
      }
    }
    latestHitRectsRef.current = rects;
    invoke("set_triad_hit_rects", { rects }).catch(() => {});
  }, [shouldShowDock, triadGeometry, windowHeight, theme.dockHeight, theme.dockEdge, theme.weatherEnabled, customizerOpen, ctxMenu, rightPopover, effectiveRightMode, weatherPopoverOpen, effectiveLeftMode]);

  useEffect(() => {
    let cancelled = false;
    invoke("configure_dock", {
      mode: theme.dockMode,
      edge: theme.dockEdge,
      width: triadGeometry.windowWidth,
      height: windowHeight,
      dockHeight: theme.dockHeight,
      marginBottom: nativeTaskbarHidden ? theme.marginBottom : theme.marginBottom + 54,
    })
      .then(() => {
        if (!cancelled && shouldShowDock) {
          invoke("set_triad_hit_rects", { rects: latestHitRectsRef.current }).catch(() => {});
        }
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [
    theme.dockMode,
    theme.dockEdge,
    theme.dockHeight,
    theme.marginBottom,
    nativeTaskbarHidden,
    triadGeometry.windowWidth,
    windowHeight,
    shouldShowDock,
  ]);

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    (window as unknown as Record<string, unknown>).__LIQUID_TRIAD_QA__ = {
      getState: () => ({
        leftMode: effectiveLeftMode,
        leftPinned: theme.leftPillPinned,
        leftDropState: leftDrop.dropState,
        leftProgress: leftDrop.getProgress(),
        leftContentVisible: leftDrop.contentVisible,
        weatherPopoverOpen,
        weather,
        rightMode: effectiveRightMode,
        rightPinned: theme.rightPillPinned,
        rightDropState: rightDrop.dropState,
        rightProgress: rightDrop.getProgress(),
        contentVisible: rightDrop.contentVisible,
        rightPopover,
        monitorLogicalWidth,
        geometry: triadGeometry,
      }),
      setLeftPinned: (p: boolean) => updateTheme({ leftPillPinned: p }),
      setRightPinned: (p: boolean) => updateTheme({ rightPillPinned: p }),
      setLeftMode: (mode: TriadPillMode) => {
        if (mode === "expanded") {
          leftDrop.beginExpand();
        } else if (mode === "collapsed") {
          leftDrop.forceCollapse();
        } else {
          triad.setLeftMode(mode);
        }
      },
      setWeatherPopover: (open: boolean) => setWeatherPopoverOpen(open),
      setRightMode: (mode: TriadPillMode) => {
        if (mode === "expanded") {
          rightDrop.beginExpand();
        } else if (mode === "collapsed") {
          rightDrop.forceCollapse();
        } else {
          triad.setRightMode(mode);
        }
      },
      setRightPopover: (kind: TriadRightPopoverKind) => setRightPopover(kind),
      toggleLeft: () => {
        if (leftDrop.isExpandedLayout) leftDrop.forceCollapse();
        else leftDrop.beginExpand();
      },
      toggleRight: () => {
        if (rightDrop.isExpandedLayout) rightDrop.forceCollapse();
        else rightDrop.beginExpand();
      },
      getSystemStatus: () => invoke("get_triad_system_status"),
      getMediaSession: () => invoke("get_media_session"),
    };
    return () => {
      delete (window as unknown as Record<string, unknown>).__LIQUID_TRIAD_QA__;
    };
  }, [triad, leftDrop, rightDrop, effectiveLeftMode, effectiveRightMode, theme.leftPillPinned, theme.rightPillPinned, weatherPopoverOpen, weather, rightPopover, monitorLogicalWidth, triadGeometry]);

  useEffect(() => {
    if (!didMountTaskbarSyncRef.current) {
      didMountTaskbarSyncRef.current = true;
      if (theme.hideNativeTaskbar) {
        invoke<{ nativeTaskbarHidden: boolean }>("get_watchdog_status")
          .then((st) => setNativeTaskbarHidden(Boolean(st.nativeTaskbarHidden)))
          .catch(() => {});
        return;
      }
    }
    if (IS_SECONDARY_DOCK) return;
    invoke<boolean>("set_native_taskbar_hidden", {
      hidden: theme.hideNativeTaskbar,
    })
      .then((actual) => setNativeTaskbarHidden(actual))
      .catch(() => {});
  }, [theme.hideNativeTaskbar]);

  useEffect(() => {
    if (IS_SECONDARY_DOCK) return;
    invoke("set_exclude_from_capture", {
      exclude: theme.excludeFromCapture,
    }).catch(() => {});
  }, [theme.excludeFromCapture]);

  useEffect(() => {
    if (openWindows.length === 0 || pinnedApps.length === 0) return;
    setPinnedApps((prev) => {
      let changed = false;
      const next = prev.map((p) => {
        if (p.exePath && p.iconDataUrl) return p;
        const match = openWindows.find(
          (w) => w.processName.toLowerCase() === p.processName.toLowerCase(),
        );
        if (!match) return p;
        const nextExe = p.exePath || match.exePath || "";
        const nextIcon = p.iconDataUrl || match.iconDataUrl;
        if (nextExe !== p.exePath || nextIcon !== p.iconDataUrl) {
          changed = true;
          return { ...p, exePath: nextExe, iconDataUrl: nextIcon };
        }
        return p;
      });
      return changed ? next : prev;
    });
  }, [openWindows, pinnedApps.length, setPinnedApps]);

  const updateTheme = (patch: Partial<ThemeConfig>) => {
    setTheme((prev) => ({ ...prev, ...patch }));
  };

  const handleAppClick = useCallback(
    (clicked: DockAppItem) => {
      setCtxMenu(null);
      dismissPreview();
      if (clicked.hwnd) {
        triggerLaunch(clicked.id, "activate");
        invoke("activate_window", { hwnd: clicked.hwnd }).catch(() => {});
      } else if (clicked.exePath) {
        triggerLaunch(clicked.id, "launch");
        invoke("launch_app", { exePath: clicked.exePath }).catch(() => {});
      }
    },
    [triggerLaunch, dismissPreview],
  );

  const handleItemContextMenu = useCallback(
    (e: React.MouseEvent, it: DockAppItem) => {
      dismissPreview();
      setCtxMenu({ item: it, x: e.clientX });
    },
    [dismissPreview],
  );

  const togglePin = (item: DockAppItem) => {
    const key = item.processName.toLowerCase();
    setPinnedApps((prev) => {
      const exists = prev.some((p) => p.processName.toLowerCase() === key);
      if (exists) {
        return prev.filter((p) => p.processName.toLowerCase() !== key);
      }
      return [
        ...prev,
        {
          processName: item.processName,
          exePath: item.exePath || "",
          title: item.title,
          iconDataUrl: item.iconDataUrl,
        },
      ];
    });
    setCtxMenu(null);
  };

  const tintRgb = hexToRgb(theme.tintColor);

  return (
    <div
      className={`dock-root ${customizerOpen || ctxMenu ? "with-drawer" : ""} ${theme.dockEdge === "top" ? "edge-top" : ""}`}
      onClick={() => setCtxMenu(null)}
      onMouseDown={dismissTooltip}
      onMouseLeave={dismissTooltip}
      onMouseOver={(e) => {
        if (ctxMenu) return;
        const el = (e.target as HTMLElement | null)?.closest<HTMLElement>("[data-tooltip]") ?? null;
        if (!el || !el.dataset.tooltip) {
          dismissTooltip();
          return;
        }
        if (el === tooltipTargetRef.current) return;
        if (tooltipTimerRef.current !== null) {
          window.clearTimeout(tooltipTimerRef.current);
        }
        tooltipTargetRef.current = el;
        const delay = tooltipVisibleRef.current ? 40 : 380;
        tooltipTimerRef.current = window.setTimeout(() => {
          tooltipTimerRef.current = null;
          if (tooltipTargetRef.current !== el) return;
          const text = el.dataset.tooltip;
          if (!text) return;
          const w = Math.max(1, window.innerWidth);
          const h = Math.max(1, window.innerHeight);
          const er = el.getBoundingClientRect();
          const dockEl = el.closest(".liquid-dock");
          const anchorRect = dockEl ? dockEl.getBoundingClientRect() : er;
          tooltipVisibleRef.current = true;
          invoke("show_dock_tooltip", {
            text,
            relX: (er.left + er.width * 0.5) / w,
            relTop: anchorRect.top / h,
            relBottom: anchorRect.bottom / h,
            isLight: isLightBackdropRef.current,
          }).catch(() => {});
        }, delay);
      }}
    >
      <LiquidGlassFilter strength={effectiveRenderer === "canvas" ? theme.refractionStrength : 0} />

      <AnimatePresence>
        {customizerOpen && (
          <CustomizerPanel
            theme={theme}
            runAtStartup={runAtStartup}
            captureUs={customizerOpen ? captureUs : null}
            reducedMotion={reducedMotion}
            rendererMode={effectiveRenderer}
            weather={weather}
            onRendererModeChange={(m) => {
              setWebglFallback(false);
              setWebglContextLost(false);
              setRendererMode(m);
            }}
            onToggleStartup={(enable) => {
              invoke<boolean>("set_run_at_startup", { enable })
                .then(setRunAtStartup)
                .catch(() => {});
            }}
            onChange={updateTheme}
            onClose={() => setCustomizerOpen(false)}
          />
        )}
      </AnimatePresence>

      <AnimatePresence>
        {ctxMenu && (
          <DockContextMenu
            item={ctxMenu.item}
            left={triadGeometry.center.x + Math.max(12, Math.min(ctxMenu.x - triadGeometry.center.x - 75, dockWidth - 170))}
            anchorOffset={theme.dockHeight + 10}
            isTopEdge={theme.dockEdge === "top"}
            onTogglePin={togglePin}
            onClose={() => setCtxMenu(null)}
          />
        )}
      </AnimatePresence>

      <div
        className="triad-stage"
        style={{
          width: triadGeometry.windowWidth,
          height: theme.dockHeight,
        }}
        onMouseEnter={handleStageMouseEnter}
        onMouseLeave={handleStageMouseLeave}
      >
        <div
          className="triad-glass-backdrop"
          style={{
            opacity: shouldShowDock ? 1 : 0,
            transition: "opacity 160ms ease-out",
          }}
        >
          {rendererMode === "webgl" && !webglFallback && (
            <LiquidGlassSurface
              active={shouldShowDock}
              theme={theme}
              capsules={triadCapsules}
              getDynamicCapsules={getDynamicTriadCapsules}
              pointerNormXRef={pointerNormXRef}
              getShaderHoverState={getShaderHoverState}
              onRegisterPointerRedraw={(fn) => {
                pointerRedrawRef.current = fn;
              }}
              veilAlphaOverride={import.meta.env.DEV ? qaVeilOverride : null}
              blurModeOverride={import.meta.env.DEV ? qaBlurOverride : null}
              contextLostHidden={webglContextLost}
              forceInitFailure={import.meta.env.DEV ? qaForceInitFail : false}
              isLightBackdrop={isLightBackdrop}
              onLumaFlip={handleLumaFlip}
              onSampleTiming={customizerOpen ? handleSampleTiming : undefined}
              onRenderStats={import.meta.env.DEV ? handleRenderStats : undefined}
              onContextLost={handleWebglContextLost}
              onContextRestored={handleWebglContextRestored}
              onFallback={handleWebglFallback}
            />
          )}
          {effectiveRenderer === "canvas" && (
            <LiquidBackdropCanvas
              active={shouldShowDock}
              refractionStrength={theme.refractionStrength}
              glassOpacity={theme.glassOpacity}
              borderRadius={theme.dockMode === "appbar" ? 0 : theme.cornerRadius}
              isLightBackdrop={isLightBackdrop}
              capsules={triadCapsules}
              getDynamicCapsules={getDynamicTriadCapsules}
              onLumaFlip={handleLumaFlip}
              onSampleTiming={customizerOpen ? handleSampleTiming : undefined}
            />
          )}
        </div>

        <TriadLeftPill
          bounds={triadGeometry.left}
          windowWidth={triadGeometry.windowWidth}
          mode={effectiveLeftMode}
          pinned={theme.leftPillPinned}
          contentVisible={leftDrop.contentVisible}
          reducedMotion={reducedMotion}
          isLightBackdrop={isLightBackdrop}
          isTopEdge={theme.dockEdge === "top"}
          weather={weather}
          weatherPopoverOpen={weatherPopoverOpen}
          onWeatherPopoverChange={setWeatherPopoverOpen}
          pillElRef={leftDrop.pillElRef}
          onSyncBounds={leftDrop.syncBounds}
          onPointerEnter={leftDrop.onPointerEnter}
          onPointerLeave={leftDrop.onPointerLeave}
          onToggleExpand={() => {
            if (leftDrop.isExpandedLayout) leftDrop.forceCollapse();
            else leftDrop.beginExpand();
          }}
          onTogglePin={() => updateTheme({ leftPillPinned: !theme.leftPillPinned })}
        />

        <motion.div
          className={`liquid-dock ${isLightBackdrop ? "is-light-backdrop" : ""} ${effectiveRenderer === "webgl" ? "is-webgl-surface" : ""}`}
          style={{
            position: "absolute",
            top: 0,
            left: triadGeometry.center.x,
            width: triadGeometry.center.width,
            height: theme.dockHeight,
            borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius,
            backgroundColor:
              effectiveRenderer === "webgl"
                ? "transparent"
                : `rgba(${tintRgb}, ${theme.glassOpacity})`,
            borderColor:
              effectiveRenderer === "webgl"
                ? "transparent"
                : isLightBackdrop
                  ? "rgba(15, 23, 42, 0.14)"
                  : `rgba(255, 255, 255, ${theme.borderOpacity})`,
            ["--spot-x" as string]: "50%",
          }}
          initial={{ opacity: 0, y: 18, scale: 0.96 }}
          animate={{
            opacity: shouldShowDock ? 1 : 0,
            y: shouldShowDock ? 0 : theme.dockEdge === "top" ? -(theme.dockHeight + 20) : theme.dockHeight + 20,
            scale: shouldShowDock ? 1 : 0.94,
          }}
          onMouseMove={(e) => {
            const el = e.currentTarget;
            const rect = el.getBoundingClientRect();
            if (rect.width > 0) {
              const pct = ((e.clientX - rect.left) / rect.width) * 100;
              el.style.setProperty("--spot-x", `${pct}%`);
              const normX = (pct - 50) / 50;
              pointerNormXRef.current = normX;
              onDockPointerMove(e.clientX, normX);
            }
          }}
          onMouseLeave={() => {
            onDockPointerLeave();
          }}
          transition={{
            type: "spring",
            stiffness: theme.springStiffness,
            damping: theme.springDamping,
          }}
        >
          {effectiveRenderer === "canvas" && theme.refractionStrength > 0 && (
            <div
              className="liquid-refract-layer"
              style={{
                borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius,
                filter: "url(#liquid-glass-refract)",
              }}
            />
          )}

          {effectiveRenderer === "canvas" && (
            <>
              <div
                className="liquid-gloss-arc"
                style={{ borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius }}
              />

              <div
                className="liquid-specular-sheen"
                style={{ borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius }}
              />
            </>
          )}

        <motion.button
          type="button"
          className="dock-utility-btn"
          whileHover={{ scale: 1.08 }}
          whileTap={{ scale: 0.9 }}
          onClick={() => invoke("open_start_menu").catch(() => {})}
          onContextMenu={(e) => {
            e.preventDefault();
            invoke("open_search").catch(() => {});
          }}
          data-tooltip="Click: Start Menu | Right-click: Windows Search"
          aria-label="Click: Start Menu | Right-click: Windows Search"
        >
          <LayoutGrid size={16} />
        </motion.button>

        {theme.showTaskView && (
          <motion.button
            type="button"
            className="dock-utility-btn"
            whileHover={{ scale: 1.08 }}
            whileTap={{ scale: 0.9 }}
            onClick={() => invoke("open_task_view").catch(() => {})}
            data-tooltip="Task View (Win+Tab)"
            aria-label="Task View (Win+Tab)"
          >
            <Layers size={15} />
          </motion.button>
        )}

        <div className="dock-divider" />

        <div className="dock-apps">
          <AnimatePresence>
            {apps.map((item) => (
              <DockItem
                key={item.id}
                item={item}
                theme={dockItemTheme}
                indicatorTransition={motionPresets.indicatorTransition}
                reducedMotion={reducedMotion}
                isPreviewOrigin={previewOriginItemId === item.id}
                registerIcon={registerIcon}
                onClick={handleAppClick}
                onContextMenu={handleItemContextMenu}
                onHoverPreview={handleDockItemHoverPreview}
                onLeavePreview={handleDockItemLeavePreview}
              />
            ))}
          </AnimatePresence>
        </div>

        <div className="dock-divider" />

        {theme.showMediaControls && <MediaControls />}

        <div className="dock-right">
          <SystemTrayCluster sys={sys} mem={mem} showSystemStats={theme.showSystemStats} />

          <DockClock use24HourClock={theme.use24HourClock} showDate={theme.showDate} />

          <motion.button
            type="button"
            className="tray-icon-btn"
            whileHover={{ scale: 1.1 }}
            whileTap={{ scale: 0.9 }}
            onClick={() => invoke("open_notifications").catch(() => {})}
            data-tooltip="Notifications"
            aria-label="Notifications"
          >
            <Bell size={14} />
          </motion.button>

          <motion.button
            type="button"
            className={`dock-utility-btn ${customizerOpen ? "open" : ""}`}
            whileHover={{ scale: 1.08 }}
            whileTap={{ scale: 0.9 }}
            onClick={() => {
              setCtxMenu(null);
              setCustomizerOpen((v) => !v);
            }}
            data-tooltip="Customize Liquid Glass"
            aria-label="Customize Liquid Glass"
          >
            <SlidersHorizontal size={15} />
          </motion.button>

          <button
            type="button"
            className="show-desktop-sliver"
            onClick={() => invoke("show_desktop").catch(() => {})}
            data-tooltip="Show Desktop"
            aria-label="Show Desktop"
          />
        </div>
      </motion.div>

        <TriadRightPill
          bounds={triadGeometry.right}
          windowWidth={triadGeometry.windowWidth}
          mode={effectiveRightMode}
          pinned={theme.rightPillPinned}
          contentVisible={rightDrop.contentVisible}
          reducedMotion={reducedMotion}
          isLightBackdrop={isLightBackdrop}
          use24HourClock={theme.use24HourClock}
          showDate={theme.showDate}
          isTopEdge={theme.dockEdge === "top"}
          activePopover={rightPopover}
          pillElRef={rightDrop.pillElRef}
          onSyncBounds={rightDrop.syncBounds}
          onPointerEnter={rightDrop.onPointerEnter}
          onPointerLeave={rightDrop.onPointerLeave}
          onActivePopoverChange={setRightPopover}
          onToggleExpand={() => {
            if (rightDrop.isExpandedLayout) rightDrop.forceCollapse();
            else rightDrop.beginExpand();
          }}
          onTogglePin={() => updateTheme({ rightPillPinned: !theme.rightPillPinned })}
        />
      </div>
    </div>
  );
}
