import { useCallback, useEffect, useMemo, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { AnimatePresence, motion, useMotionValue } from "framer-motion";
import {
  BatteryCharging,
  BatteryFull,
  BatteryMedium,
  Bell,
  Layers,
  LayoutGrid,
  Minus,
  Pin,
  PinOff,
  Play,
  SkipBack,
  SkipForward,
  SlidersHorizontal,
  Volume2,
  VolumeX,
  Wifi,
  WifiOff,
  XCircle,
} from "lucide-react";
import { CustomizerPanel } from "./components/CustomizerPanel";
import { DockItem } from "./components/DockItem";
import { LiquidBackdropCanvas } from "./components/LiquidBackdropCanvas";
import { LiquidGlassFilter } from "./components/LiquidGlassFilter";
import { DEFAULT_THEME, DockAppItem, PinnedApp, ThemeConfig } from "./types";

const STORAGE_KEY = "liquid_taskbar_theme_v6";
const PINNED_KEY = "liquid_taskbar_pinned_v1";

interface SystemStatus {
  batteryPercent: number;
  isCharging: boolean;
  hasBattery: boolean;
  volumePercent: number;
  isMuted: boolean;
  wifiConnected: boolean;
}

interface DockEnvironment {
  windows: DockAppItem[];
  isFullscreen: boolean;
  cursorAtBottom: boolean;
}

interface MemoryMetrics {
  memoryLoadPercent: number;
  usedGb: number;
  totalGb: number;
}

interface ContextMenuState {
  item: DockAppItem;
  x: number;
}

function hexToRgb(hex: string): string {
  const clean = hex.replace("#", "");
  const full =
    clean.length === 3
      ? clean
          .split("")
          .map((c) => c + c)
          .join("")
      : clean;
  const num = parseInt(full, 16);
  if (Number.isNaN(num)) return "20, 25, 38";
  return `${(num >> 16) & 255}, ${(num >> 8) & 255}, ${num & 255}`;
}

export default function App() {
  const [theme, setTheme] = useState<ThemeConfig>(() => {
    try {
      const saved = localStorage.getItem(STORAGE_KEY);
      return saved ? { ...DEFAULT_THEME, ...JSON.parse(saved) } : DEFAULT_THEME;
    } catch {
      return DEFAULT_THEME;
    }
  });

  const [pinnedApps, setPinnedApps] = useState<PinnedApp[]>(() => {
    try {
      const saved = localStorage.getItem(PINNED_KEY);
      return saved ? JSON.parse(saved) : [];
    } catch {
      return [];
    }
  });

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
  const [spotX, setSpotX] = useState(50);
  const [now, setNow] = useState(() => new Date());

  useEffect(() => {
    invoke<boolean>("get_run_at_startup")
      .then(setRunAtStartup)
      .catch(() => {});
  }, []);

  const handleLumaFlip = useCallback((light: boolean) => {
    setIsLightBackdrop(light);
  }, []);

  const mouseX = useMotionValue(Infinity);

  useEffect(() => {
    const timer = setInterval(() => setNow(new Date()), 1000);
    return () => clearInterval(timer);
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

  useEffect(() => {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(theme));
    } catch {
      // ignore
    }
  }, [theme]);

  useEffect(() => {
    try {
      localStorage.setItem(PINNED_KEY, JSON.stringify(pinnedApps));
    } catch {
      // ignore
    }
  }, [pinnedApps]);

  // Smart visibility: hide during fullscreen or idle auto-hide, peek on bottom edge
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

  // Merge pinned apps + open windows cleanly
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
  const timeText = now.toLocaleTimeString([], {
    hour: "2-digit",
    minute: "2-digit",
    hour12: !theme.use24HourClock,
  });
  const dateText = now
    .toLocaleDateString("en-GB", {
      day: "2-digit",
      month: "2-digit",
      year: "numeric",
    })
    .replace(/\//g, "-");

  const BatteryIcon = sys.isCharging
    ? BatteryCharging
    : sys.batteryPercent > 60
      ? BatteryFull
      : BatteryMedium;

  return (
    <div
      className={`dock-root ${customizerOpen || ctxMenu ? "with-drawer" : ""}`}
      onClick={() => setCtxMenu(null)}
    >
      <LiquidGlassFilter strength={theme.refractionStrength} />

      <AnimatePresence>
        {customizerOpen && (
          <CustomizerPanel
            theme={theme}
            runAtStartup={runAtStartup}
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
          <motion.div
            className="dock-context-menu"
            style={{
              left: Math.max(12, Math.min(ctxMenu.x - 75, dockWidth - 170)),
              bottom: theme.dockHeight + 10,
            }}
            initial={{ opacity: 0, y: 8, scale: 0.94 }}
            animate={{ opacity: 1, y: 0, scale: 1 }}
            exit={{ opacity: 0, y: 6, scale: 0.94 }}
            transition={{ type: "spring", stiffness: 500, damping: 30 }}
            onClick={(e) => e.stopPropagation()}
          >
            <div className="ctx-title">{ctxMenu.item.processName}</div>
            <button type="button" onClick={() => togglePin(ctxMenu.item)}>
              {ctxMenu.item.isPinned ? <PinOff size={13} /> : <Pin size={13} />}
              <span>{ctxMenu.item.isPinned ? "Unpin from Dock" : "Pin to Dock"}</span>
            </button>
            {ctxMenu.item.hwnd && (
              <>
                <button
                  type="button"
                  onClick={() => {
                    invoke("minimize_window", { hwnd: ctxMenu.item.hwnd }).catch(() => {});
                    setCtxMenu(null);
                  }}
                >
                  <Minus size={13} />
                  <span>Minimize Window</span>
                </button>
                <button
                  type="button"
                  className="danger"
                  onClick={() => {
                    invoke("close_window", { hwnd: ctxMenu.item.hwnd }).catch(() => {});
                    setCtxMenu(null);
                  }}
                >
                  <XCircle size={13} />
                  <span>Close Window</span>
                </button>
              </>
            )}
          </motion.div>
        )}
      </AnimatePresence>

      <motion.div
        className={`liquid-dock ${isLightBackdrop ? "is-light-backdrop" : ""}`}
        style={{
          width: customizerOpen ? undefined : "100%",
          height: theme.dockHeight,
          borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius,
          backgroundColor: `rgba(${tintRgb}, ${theme.glassOpacity})`,
          borderColor: isLightBackdrop
            ? `rgba(15, 23, 42, ${Math.min(0.22, theme.borderOpacity)})`
            : `rgba(255, 255, 255, ${theme.borderOpacity})`,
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
        <LiquidBackdropCanvas
          active={shouldShowDock}
          refractionStrength={theme.refractionStrength}
          glassOpacity={theme.glassOpacity}
          borderRadius={theme.dockMode === "appbar" ? 0 : theme.cornerRadius}
          onLumaFlip={handleLumaFlip}
        />

        {theme.refractionStrength > 0 && (
          <div
            className="liquid-refract-layer"
            style={{
              borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius,
              filter: "url(#liquid-glass-refract)",
            }}
          />
        )}

        <div
          className="liquid-gloss-arc"
          style={{ borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius }}
        />

        <div
          className="liquid-specular-sheen"
          style={{ borderRadius: theme.dockMode === "appbar" ? 0 : theme.cornerRadius }}
        />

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
                onContextMenu={(e, it) =>
                  setCtxMenu({ item: it, x: e.clientX })
                }
              />
            ))}
          </AnimatePresence>
        </div>

        <div className="dock-divider" />

        {theme.showMediaControls && (
          <>
            <div className="tray-cluster media-cluster">
              <button
                type="button"
                className="tray-icon-btn"
                onClick={() => invoke("media_control", { action: "prev" }).catch(() => {})}
                title="Previous Track"
              >
                <SkipBack size={13} />
              </button>
              <button
                type="button"
                className="tray-icon-btn"
                onClick={() => invoke("media_control", { action: "play_pause" }).catch(() => {})}
                title="Play / Pause"
              >
                <Play size={13} />
              </button>
              <button
                type="button"
                className="tray-icon-btn"
                onClick={() => invoke("media_control", { action: "next" }).catch(() => {})}
                title="Next Track"
              >
                <SkipForward size={13} />
              </button>
            </div>
          </>
        )}

        <div className="dock-right">
          <div className="tray-cluster">
            <button
              type="button"
              className="tray-icon-btn"
              onClick={() => invoke("open_quick_settings").catch(() => {})}
              onContextMenu={(e) => {
                e.preventDefault();
                invoke("open_ms_settings", { page: "network-wifi" }).catch(() => {});
              }}
              title={sys.wifiConnected ? "Click: Quick Settings | Right-click: Wi-Fi Settings" : "Disconnected"}
            >
              {sys.wifiConnected ? <Wifi size={15} /> : <WifiOff size={15} />}
            </button>

            <button
              type="button"
              className="tray-icon-btn"
              onClick={() => invoke("toggle_mute").catch(() => {})}
              onWheel={(e) => {
                e.preventDefault();
                invoke("adjust_volume", { delta: e.deltaY < 0 ? 1 : -1 }).catch(() => {});
              }}
              title={`Volume: ${sys.isMuted ? "Muted" : `${sys.volumePercent}%`} (Click to mute, scroll to adjust)`}
            >
              {sys.isMuted || sys.volumePercent === 0 ? (
                <VolumeX size={15} />
              ) : (
                <Volume2 size={15} />
              )}
            </button>

            {theme.showSystemStats && mem && (
              <span
                className="tray-battery-btn"
                title={`RAM: ${mem.usedGb.toFixed(1)} / ${mem.totalGb.toFixed(1)} GB`}
              >
                {mem.memoryLoadPercent}% RAM
              </span>
            )}

            {sys.hasBattery && (
              <button
                type="button"
                className="tray-battery-btn"
                onClick={() => invoke("open_quick_settings").catch(() => {})}
                onContextMenu={(e) => {
                  e.preventDefault();
                  invoke("open_ms_settings", { page: "powersleep" }).catch(() => {});
                }}
                title={`Battery: ${sys.batteryPercent}%${sys.isCharging ? " (Charging)" : ""} | Right-click: Power Settings`}
              >
                <BatteryIcon size={15} className={sys.isCharging ? "battery-charging" : ""} />
                <span>{sys.batteryPercent}%</span>
              </button>
            )}
          </div>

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
