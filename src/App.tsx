import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { AnimatePresence, motion, useMotionValue } from "framer-motion";
import { Bell, Layers, LayoutGrid, SlidersHorizontal } from "lucide-react";
import { CustomizerPanel } from "./components/CustomizerPanel";
import { DockContextMenu } from "./components/DockContextMenu";
import { DockItem } from "./components/DockItem";
import { LiquidBackdropCanvas } from "./components/LiquidBackdropCanvas";
import { LiquidGlassFilter } from "./components/LiquidGlassFilter";
import { LiquidGlassSurface, WebglSurfaceStats } from "./components/LiquidGlassSurface";
import { MediaControls } from "./components/MediaControls";
import { MemoryMetrics, SystemStatus, SystemTrayCluster } from "./components/SystemTrayCluster";
import { usePersistentState } from "./hooks/usePersistentState";
import { useSystemClock } from "./hooks/useSystemClock";
import { DEFAULT_THEME, DockAppItem, GlassRendererMode, PinnedApp, ThemeConfig } from "./types";
import { hexToRgb } from "./utils/color";

const STORAGE_KEY = "liquid_taskbar_theme_v7";
const PINNED_KEY = "liquid_taskbar_pinned_v1";

interface DockEnvironment {
  windows: DockAppItem[];
  isFullscreen: boolean;
  cursorAtBottom: boolean;
}

interface ContextMenuState {
  item: DockAppItem;
  x: number;
}

export default function App() {
  const [theme, setTheme] = usePersistentState<ThemeConfig>(STORAGE_KEY, DEFAULT_THEME);
  const [pinnedApps, setPinnedApps] = usePersistentState<PinnedApp[]>(PINNED_KEY, []);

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
  const [runAtStartup, setRunAtStartup] = useState(false);
  const [mem, setMem] = useState<MemoryMetrics | null>(null);
  const [captureUs, setCaptureUs] = useState<number | null>(null);
  const [spotX, setSpotX] = useState(50);
  const [rendererMode, setRendererMode] = useState<GlassRendererMode>("webgl");
  const [webglFallback, setWebglFallback] = useState(false);
  const lastMetricWriteRef = useRef(0);

  const effectiveRenderer: GlassRendererMode = webglFallback ? "canvas" : rendererMode;

  const handleWebglFallback = useCallback((reason: string) => {
    console.warn("LiquidGlassSurface fallback to Canvas:", reason);
    setWebglFallback(true);
  }, []);

  const handleRenderStats = useCallback((stats: WebglSurfaceStats) => {
    if (!import.meta.env.DEV) return;
    const now = performance.now();
    if (now - lastMetricWriteRef.current < 450) return;
    lastMetricWriteRef.current = now;
    invoke("debug_write_qa_metrics", {
      json: JSON.stringify({ ...stats, mode: "webgl", ts: Date.now() }),
    }).catch(() => {});
  }, []);

  const mouseX = useMotionValue(Infinity);
  const { timeText, dateText } = useSystemClock(theme.use24HourClock);

  const handleLumaFlip = useCallback((light: boolean) => {
    setIsLightBackdrop(light);
  }, []);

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
        };
        if (msg.width && msg.height) {
          invoke("set_backdrop_resolution", { width: msg.width, height: msg.height }).catch(() => {});
        }
        if (msg.mode === "canvas" || msg.mode === "webgl") {
          setWebglFallback(false);
          setRendererMode(msg.mode);
        }
      } catch {
        // Ignore malformed debug control payload
      }
    });
    return () => {
      unlistenPromise.then((u) => u()).catch(() => {});
    };
  }, []);

  useEffect(() => {
    const onBlur = () => setCtxMenu(null);
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        setCtxMenu(null);
        setCustomizerOpen(false);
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
    const pollEnv = () => {
      invoke<DockEnvironment>("get_dock_environment")
        .then((env) => {
          if (!active) return;
          setOpenWindows(env.windows);
          setIsFullscreen(env.isFullscreen);
          setCursorAtBottom(env.cursorAtBottom);
        })
        .catch(() => {});
    };
    const pollSystem = () => {
      invoke<SystemStatus>("get_system_status")
        .then((s) => {
          if (active) setSys(s);
        })
        .catch(() => {});
      invoke<MemoryMetrics>("get_memory_metrics")
        .then((m) => {
          if (active) setMem(m);
        })
        .catch(() => {});
    };
    pollEnv();
    pollSystem();
    const wId = setInterval(pollEnv, 450);
    const sId = setInterval(pollSystem, 2500);
    return () => {
      active = false;
      clearInterval(wId);
      clearInterval(sId);
    };
  }, []);

  const shouldShowDock = useMemo(() => {
    if (customizerOpen || ctxMenu) return true;
    if (theme.hideOnFullscreen && isFullscreen) {
      return cursorAtBottom || isHoveringDock;
    }
    if (theme.autoHide) {
      return cursorAtBottom || isHoveringDock;
    }
    return true;
  }, [
    customizerOpen,
    ctxMenu,
    theme.hideOnFullscreen,
    theme.autoHide,
    isFullscreen,
    cursorAtBottom,
    isHoveringDock,
  ]);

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

  const dockWidth = useMemo(() => {
    const itemStep = Math.max(38, Math.round(theme.dockHeight * 0.6) + 10);
    const appSpace = Math.max(1, apps.length) * itemStep;
    const mediaSpace = theme.showMediaControls ? 96 : 0;
    const taskViewSpace = theme.showTaskView ? 38 : 0;
    const statsSpace = theme.showSystemStats ? 58 : 0;
    const traySpace = sys.hasBattery ? 305 : 245;
    const base = appSpace + mediaSpace + taskViewSpace + statsSpace + traySpace + 92;
    return customizerOpen ? Math.max(base, 640) : base;
  }, [
    apps.length,
    theme.dockHeight,
    theme.showMediaControls,
    theme.showTaskView,
    theme.showSystemStats,
    sys.hasBattery,
    customizerOpen,
  ]);

  const windowHeight = customizerOpen
    ? theme.dockHeight + 430
    : ctxMenu
      ? theme.dockHeight + 130
      : theme.dockHeight;

  useEffect(() => {
    invoke("configure_dock", {
      mode: theme.dockMode,
      edge: theme.dockEdge,
      width: dockWidth,
      height: windowHeight,
      dockHeight: theme.dockHeight,
      marginBottom: theme.hideNativeTaskbar ? theme.marginBottom : theme.marginBottom + 54,
    }).catch(() => {});
  }, [
    theme.dockMode,
    theme.dockEdge,
    theme.dockHeight,
    theme.marginBottom,
    theme.hideNativeTaskbar,
    dockWidth,
    windowHeight,
  ]);

  useEffect(() => {
    invoke("set_native_taskbar_hidden", {
      hidden: theme.hideNativeTaskbar,
    }).catch(() => {});
  }, [theme.hideNativeTaskbar]);

  useEffect(() => {
    invoke("set_exclude_from_capture", {
      exclude: theme.excludeFromCapture,
    }).catch(() => {});
  }, [theme.excludeFromCapture]);

  const updateTheme = (patch: Partial<ThemeConfig>) => {
    setTheme((prev) => ({ ...prev, ...patch }));
  };

  const handleAppClick = (clicked: DockAppItem) => {
    setCtxMenu(null);
    if (clicked.hwnd) {
      invoke("activate_window", { hwnd: clicked.hwnd }).catch(() => {});
    } else if (clicked.exePath) {
      invoke("launch_app", { exePath: clicked.exePath }).catch(() => {});
    }
  };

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
      className={`dock-root ${customizerOpen || ctxMenu ? "with-drawer" : ""}`}
      onClick={() => setCtxMenu(null)}
    >
      <LiquidGlassFilter strength={effectiveRenderer === "canvas" ? theme.refractionStrength : 0} />

      <AnimatePresence>
        {customizerOpen && (
          <CustomizerPanel
            theme={theme}
            runAtStartup={runAtStartup}
            captureUs={customizerOpen ? captureUs : null}
            rendererMode={effectiveRenderer}
            onRendererModeChange={(m) => {
              setWebglFallback(false);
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
            left={Math.max(12, Math.min(ctxMenu.x - 75, dockWidth - 170))}
            bottom={theme.dockHeight + 10}
            onTogglePin={togglePin}
            onClose={() => setCtxMenu(null)}
          />
        )}
      </AnimatePresence>

      <motion.div
        className={`liquid-dock ${isLightBackdrop ? "is-light-backdrop" : ""}`}
        style={{
          width: customizerOpen ? undefined : "100%",
          height: theme.dockHeight,
          borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius,
          backgroundColor:
            effectiveRenderer === "webgl"
              ? "transparent"
              : `rgba(${tintRgb}, ${theme.glassOpacity})`,
          borderColor: isLightBackdrop
            ? `rgba(15, 23, 42, ${effectiveRenderer === "webgl" ? 0.1 : 0.14})`
            : `rgba(255, 255, 255, ${effectiveRenderer === "webgl" ? 0.12 : theme.borderOpacity})`,
          ["--spot-x" as string]: `${spotX}%`,
        }}
        initial={{ opacity: 0, y: 18, scale: 0.96 }}
        animate={{
          opacity: shouldShowDock ? 1 : 0,
          y: shouldShowDock ? 0 : theme.dockHeight + 20,
          scale: shouldShowDock ? 1 : 0.94,
        }}
        onMouseEnter={() => setIsHoveringDock(true)}
        onMouseMove={(e) => {
          mouseX.set(e.clientX);
          const rect = e.currentTarget.getBoundingClientRect();
          if (rect.width > 0) {
            setSpotX(((e.clientX - rect.left) / rect.width) * 100);
          }
        }}
        onMouseLeave={() => {
          mouseX.set(Infinity);
          setIsHoveringDock(false);
        }}
        transition={{
          type: "spring",
          stiffness: theme.springStiffness,
          damping: theme.springDamping,
        }}
      >
        {effectiveRenderer === "webgl" ? (
          <LiquidGlassSurface
            active={shouldShowDock}
            theme={theme}
            pointerNormX={(spotX - 50) / 50}
            onLumaFlip={handleLumaFlip}
            onSampleTiming={customizerOpen || import.meta.env.DEV ? setCaptureUs : undefined}
            onRenderStats={import.meta.env.DEV ? handleRenderStats : undefined}
            onFallback={handleWebglFallback}
          />
        ) : (
          <LiquidBackdropCanvas
            active={shouldShowDock}
            refractionStrength={theme.refractionStrength}
            glassOpacity={theme.glassOpacity}
            borderRadius={theme.dockMode === "appbar" ? 0 : theme.cornerRadius}
            onLumaFlip={handleLumaFlip}
            onSampleTiming={customizerOpen ? setCaptureUs : undefined}
          />
        )}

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
          title="Click: Start Menu | Right-click: Windows Search"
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
            title="Task View (Win+Tab)"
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
                mouseX={mouseX}
                theme={theme}
                onClick={handleAppClick}
                onContextMenu={(e, it) => setCtxMenu({ item: it, x: e.clientX })}
              />
            ))}
          </AnimatePresence>
        </div>

        <div className="dock-divider" />

        {theme.showMediaControls && <MediaControls />}

        <div className="dock-right">
          <SystemTrayCluster sys={sys} mem={mem} showSystemStats={theme.showSystemStats} />

          <button
            type="button"
            className="dock-clock-btn"
            onClick={() => invoke("open_notifications").catch(() => {})}
            onDoubleClick={() => invoke("open_ms_settings", { page: "dateandtime" }).catch(() => {})}
            title="Click: Notifications | Double-click: Date & Time Settings"
          >
            <span className="clock-time">{timeText}</span>
            {theme.showDate && <span className="clock-date">{dateText}</span>}
          </button>

          <motion.button
            type="button"
            className="tray-icon-btn"
            whileHover={{ scale: 1.1 }}
            whileTap={{ scale: 0.9 }}
            onClick={() => invoke("open_notifications").catch(() => {})}
            title="Notifications"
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
            title="Customize Liquid Glass"
          >
            <SlidersHorizontal size={15} />
          </motion.button>

          <button
            type="button"
            className="show-desktop-sliver"
            onClick={() => invoke("show_desktop").catch(() => {})}
            title="Show Desktop"
          />
        </div>
      </motion.div>
    </div>
  );
}
