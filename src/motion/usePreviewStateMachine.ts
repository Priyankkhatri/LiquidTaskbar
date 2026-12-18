import { useCallback, useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { emitTo, listen } from "@tauri-apps/api/event";
import {
  DockAppItem,
  MotionProfile,
  PreviewThemeConfig,
  PreviewWindowInfo,
} from "../types";
import { resolvePreviewBloomSpec } from "./MotionPresets";

export type PreviewMachineState = "idle" | "pending_open" | "open" | "pending_close";

export interface PreviewHoverAnchor {
  item: DockAppItem;
  relIconCenterX: number;
  relDockTop: number;
  relDockBottom: number;
}

interface UsePreviewStateMachineOptions {
  motionProfile: MotionProfile;
  reducedMotion: boolean;
  isLightBackdrop: boolean;
  isTopEdge: boolean;
  theme?: PreviewThemeConfig;
  blocked: boolean; // true when customizerOpen, ctxMenu, isFullscreen, or !shouldShowDock
  onPreviewOpening?: () => void;
  onWindowClosed?: () => void;
}

const HOVER_ACTIVATION_DELAY_MS = 300;
const SWITCH_APP_DEBOUNCE_MS = 45;
const DISMISS_GRACE_DELAY_MS = 185;
const LIVE_REFRESH_INTERVAL_MS = 420;

export function computePreviewPanelSize(count: number): { width: number; height: number } {
  if (count <= 1) {
    return { width: 320, height: 222 };
  }
  const cols = Math.min(4, count);
  const rows = Math.ceil(count / 4);
  const cardW = 228;
  const gap = 10;
  const padX = 24;
  const headerH = 34;
  const cardH = 164;
  const width = Math.min(960, cols * cardW + (cols - 1) * gap + padX);
  const height = Math.min(420, headerH + rows * cardH + (rows - 1) * gap + 22);
  return { width, height };
}

function sameAppKey(a: DockAppItem | null, b: DockAppItem): boolean {
  if (!a) return false;
  if (a.exePath && b.exePath) {
    return a.exePath.toLowerCase() === b.exePath.toLowerCase();
  }
  if (a.hwnd && b.hwnd && a.hwnd === b.hwnd) return true;
  return a.processName.toLowerCase() === b.processName.toLowerCase();
}

export function usePreviewStateMachine({
  motionProfile,
  reducedMotion,
  isLightBackdrop,
  isTopEdge,
  theme,
  blocked,
  onPreviewOpening,
  onWindowClosed,
}: UsePreviewStateMachineOptions) {
  const [status, setStatus] = useState<PreviewMachineState>("idle");
  const [originItemId, setOriginItemId] = useState<string | null>(null);
  const statusRef = useRef<PreviewMachineState>("idle");
  statusRef.current = status;

  const activeAnchorRef = useRef<PreviewHoverAnchor | null>(null);
  const activeWindowsRef = useRef<PreviewWindowInfo[]>([]);
  const pointerInsidePreviewRef = useRef(false);
  const pointerInDockIconRef = useRef(false);
  const requestSeqRef = useRef(0);
  const openTimerRef = useRef<number | null>(null);
  const closeTimerRef = useRef<number | null>(null);
  const exitTimerRef = useRef<number | null>(null);
  const closingHwndsRef = useRef<Set<number>>(new Set());
  const prevAnchorXRef = useRef<number | null>(null);
  const prevAppKeyRef = useRef<string | null>(null);
  const originXRef = useRef<number>(50);

  const optsRef = useRef({
    motionProfile,
    reducedMotion,
    isLightBackdrop,
    isTopEdge,
    theme,
    onPreviewOpening,
    onWindowClosed,
  });
  optsRef.current = {
    motionProfile,
    reducedMotion,
    isLightBackdrop,
    isTopEdge,
    theme,
    onPreviewOpening,
    onWindowClosed,
  };

  const firstHoverMarkedRef = useRef(false);
  const prewarmedRef = useRef(false);

  const clearTimers = useCallback(() => {
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
      openTimerRef.current = null;
    }
    if (closeTimerRef.current !== null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
    if (exitTimerRef.current !== null) {
      window.clearTimeout(exitTimerRef.current);
      exitTimerRef.current = null;
    }
  }, []);

  const dismissNow = useCallback(() => {
    clearTimers();
    requestSeqRef.current += 1;
    pointerInsidePreviewRef.current = false;
    pointerInDockIconRef.current = false;
    activeAnchorRef.current = null;
    activeWindowsRef.current = [];
    prevAnchorXRef.current = null;
    prevAppKeyRef.current = null;
    originXRef.current = 50;
    closingHwndsRef.current.clear();
    setOriginItemId(null);
    setStatus("idle");
    emitTo("preview", "preview-render", {
      open: false,
      exiting: false,
      requestId: requestSeqRef.current,
      appTitle: "",
      processName: "",
      windows: [],
      motionProfile: optsRef.current.motionProfile,
      reducedMotion: optsRef.current.reducedMotion,
      isLightBackdrop: optsRef.current.isLightBackdrop,
      isTopEdge: optsRef.current.isTopEdge,
    }).catch(() => {});
    invoke("hide_window_previews").catch(() => {});
  }, [clearTimers]);

  const dismissAnimated = useCallback(() => {
    const anchor = activeAnchorRef.current;
    const wins = activeWindowsRef.current;
    if (!anchor || wins.length === 0 || statusRef.current === "idle") {
      dismissNow();
      return;
    }
    clearTimers();
    const exitSeq = ++requestSeqRef.current;
    const bloom = resolvePreviewBloomSpec(
      optsRef.current.motionProfile,
      optsRef.current.reducedMotion,
    );
    setStatus("pending_close");
    emitTo("preview", "preview-render", {
      open: true,
      exiting: true,
      requestId: exitSeq,
      appTitle: anchor.item.title || anchor.item.processName,
      processName: anchor.item.processName,
      iconDataUrl: anchor.item.iconDataUrl,
      windows: wins,
      motionProfile: optsRef.current.motionProfile,
      reducedMotion: optsRef.current.reducedMotion,
      isLightBackdrop: optsRef.current.isLightBackdrop,
      isTopEdge: optsRef.current.isTopEdge,
      theme: optsRef.current.theme,
      originX: originXRef.current,
      switchDirection: 0,
      appSwitchKey: prevAppKeyRef.current ?? undefined,
    }).catch(() => {});
    exitTimerRef.current = window.setTimeout(() => {
      exitTimerRef.current = null;
      if (exitSeq !== requestSeqRef.current) return;
      dismissNow();
    }, bloom.exitMs);
  }, [clearTimers, dismissNow]);

  const executeOpenOrRefresh = useCallback(
    async (anchor: PreviewHoverAnchor, seq: number) => {
      if (!firstHoverMarkedRef.current) {
        firstHoverMarkedRef.current = true;
        invoke("mark_preview_stage", { stage: "dwell_complete" }).catch(() => {});
      }
      try {
        const wins = await invoke<PreviewWindowInfo[]>("enumerate_app_windows", {
          exePath: anchor.item.exePath || "",
          processName: anchor.item.processName || "",
          hwnd: anchor.item.hwnd ?? 0,
        });
        // Discard stale async response if pointer moved away or another request superseded
        if (seq !== requestSeqRef.current) return;
        const liveWins = wins.filter((w) => !closingHwndsRef.current.has(w.hwnd));
        if (liveWins.length === 0) {
          if (statusRef.current !== "idle") {
            dismissNow();
          }
          return;
        }

        optsRef.current.onPreviewOpening?.();
        const appKey = (
          anchor.item.exePath ||
          anchor.item.processName ||
          String(anchor.item.hwnd ?? "")
        ).toLowerCase();
        const switchDirection: -1 | 0 | 1 =
          prevAppKeyRef.current &&
          prevAppKeyRef.current !== appKey &&
          prevAnchorXRef.current !== null
            ? anchor.relIconCenterX > prevAnchorXRef.current
              ? 1
              : anchor.relIconCenterX < prevAnchorXRef.current
                ? -1
                : 0
            : 0;
        prevAppKeyRef.current = appKey;
        prevAnchorXRef.current = anchor.relIconCenterX;

        activeAnchorRef.current = anchor;
        activeWindowsRef.current = liveWins;
        const size = computePreviewPanelSize(liveWins.length);

        setOriginItemId(anchor.item.id);
        setStatus("open");
        const payload = {
          open: true,
          exiting: false,
          requestId: seq,
          appTitle: anchor.item.title || anchor.item.processName,
          processName: anchor.item.processName,
          iconDataUrl: anchor.item.iconDataUrl,
          windows: liveWins,
          motionProfile: optsRef.current.motionProfile,
          reducedMotion: optsRef.current.reducedMotion,
          isLightBackdrop: optsRef.current.isLightBackdrop,
          isTopEdge: optsRef.current.isTopEdge,
          theme: optsRef.current.theme,
          originX: originXRef.current,
          switchDirection,
          appSwitchKey: appKey,
        };
        // Cache BEFORE position_and_show_preview_window so a newly lazy-created PreviewWindowApp
        // always finds the active session on mount via get_latest_preview_session().
        await invoke("cache_preview_session", { payload }).catch(() => {});
        if (seq !== requestSeqRef.current) return;

        const rect = await invoke<number[] | null>("position_and_show_preview_window", {
          relIconCenterX: anchor.relIconCenterX,
          relDockTop: anchor.relDockTop,
          relDockBottom: anchor.relDockBottom,
          width: size.width,
          height: size.height,
          isTopEdge: optsRef.current.isTopEdge,
        });
        if (seq !== requestSeqRef.current) {
          invoke("hide_window_previews").catch(() => {});
          return;
        }
        if (Array.isArray(rect) && rect.length >= 5 && Number.isFinite(rect[4])) {
          originXRef.current = rect[4];
          payload.originX = rect[4];
        }

        await emitTo("preview", "preview-render", payload);
      } catch {
        if (seq === requestSeqRef.current) {
          dismissNow();
        }
      }
    },
    [dismissNow],
  );

  const onHoverAppIcon = useCallback(
    (anchor: PreviewHoverAnchor) => {
      if (blocked || !anchor.item.hwnd) {
        return;
      }
      pointerInDockIconRef.current = true;
      pointerInsidePreviewRef.current = false;
      if (closeTimerRef.current !== null) {
        window.clearTimeout(closeTimerRef.current);
        closeTimerRef.current = null;
      }
      if (exitTimerRef.current !== null) {
        window.clearTimeout(exitTimerRef.current);
        exitTimerRef.current = null;
      }

      if (
        (statusRef.current === "open" || statusRef.current === "pending_close") &&
        sameAppKey(activeAnchorRef.current?.item ?? null, anchor.item)
      ) {
        const wasExiting = statusRef.current === "pending_close";
        setStatus("open");
        setOriginItemId(anchor.item.id);
        activeAnchorRef.current = anchor;
        if (wasExiting && activeWindowsRef.current.length > 0) {
          emitTo("preview", "preview-render", {
            open: true,
            exiting: false,
            requestId: ++requestSeqRef.current,
            appTitle: anchor.item.title || anchor.item.processName,
            processName: anchor.item.processName,
            iconDataUrl: anchor.item.iconDataUrl,
            windows: activeWindowsRef.current,
            motionProfile: optsRef.current.motionProfile,
            reducedMotion: optsRef.current.reducedMotion,
            isLightBackdrop: optsRef.current.isLightBackdrop,
            isTopEdge: optsRef.current.isTopEdge,
            theme: optsRef.current.theme,
            originX: originXRef.current,
            switchDirection: 0,
            appSwitchKey: prevAppKeyRef.current ?? undefined,
          }).catch(() => {});
        }
        return;
      }

      if (openTimerRef.current !== null) {
        window.clearTimeout(openTimerRef.current);
        openTimerRef.current = null;
      }

      const seq = ++requestSeqRef.current;
      const delay =
        statusRef.current === "open" || statusRef.current === "pending_close"
          ? SWITCH_APP_DEBOUNCE_MS
          : HOVER_ACTIVATION_DELAY_MS;
      if (statusRef.current === "idle") {
        if (!firstHoverMarkedRef.current) {
          invoke("mark_preview_stage", { stage: "hover_eligible" }).catch(() => {});
        }
        if (!prewarmedRef.current) {
          prewarmedRef.current = true;
          invoke("prewarm_preview_window").catch(() => {});
        }
        setStatus("pending_open");
      }

      openTimerRef.current = window.setTimeout(() => {
        openTimerRef.current = null;
        if (seq !== requestSeqRef.current) return;
        void executeOpenOrRefresh(anchor, seq);
      }, delay);
    },
    [blocked, executeOpenOrRefresh],
  );

  const scheduleDismiss = useCallback(() => {
    if (openTimerRef.current !== null) {
      window.clearTimeout(openTimerRef.current);
      openTimerRef.current = null;
      requestSeqRef.current += 1;
      if (statusRef.current === "pending_open") {
        setStatus("idle");
        return;
      }
    }
    if (statusRef.current === "idle") return;
    if (pointerInsidePreviewRef.current) return;

    if (closeTimerRef.current !== null) {
      window.clearTimeout(closeTimerRef.current);
    }
    setStatus("pending_close");
    closeTimerRef.current = window.setTimeout(() => {
      closeTimerRef.current = null;
      if (!pointerInsidePreviewRef.current) {
        dismissAnimated();
      }
    }, DISMISS_GRACE_DELAY_MS);
  }, [dismissAnimated]);

  // Dismiss immediately if dock hides / fullscreen / context menu / customizer opens
  useEffect(() => {
    if (blocked && statusRef.current !== "idle") {
      dismissNow();
    }
  }, [blocked, dismissNow]);

  // Re-push style updates while preview stays open across theme/backdrop changes
  useEffect(() => {
    if (statusRef.current !== "open" || !activeAnchorRef.current) return;
    emitTo("preview", "preview-render", {
      open: true,
      requestId: requestSeqRef.current,
      appTitle: activeAnchorRef.current.item.title || activeAnchorRef.current.item.processName,
      processName: activeAnchorRef.current.item.processName,
      iconDataUrl: activeAnchorRef.current.item.iconDataUrl,
      windows: activeWindowsRef.current,
      motionProfile,
      reducedMotion,
      isLightBackdrop,
      isTopEdge,
      theme,
    }).catch(() => {});
  }, [motionProfile, reducedMotion, isLightBackdrop, isTopEdge, theme]);

  // Listen for actions emitted from the preview WebviewWindow
  useEffect(() => {
    const unlistenPointer = listen<{ inside: boolean }>("preview-pointer", (ev) => {
      pointerInsidePreviewRef.current = Boolean(ev.payload?.inside);
      if (pointerInsidePreviewRef.current) {
        if (closeTimerRef.current !== null) {
          window.clearTimeout(closeTimerRef.current);
          closeTimerRef.current = null;
        }
        if (exitTimerRef.current !== null) {
          window.clearTimeout(exitTimerRef.current);
          exitTimerRef.current = null;
          if (activeAnchorRef.current && activeWindowsRef.current.length > 0) {
            emitTo("preview", "preview-render", {
              open: true,
              exiting: false,
              requestId: ++requestSeqRef.current,
              appTitle:
                activeAnchorRef.current.item.title ||
                activeAnchorRef.current.item.processName,
              processName: activeAnchorRef.current.item.processName,
              iconDataUrl: activeAnchorRef.current.item.iconDataUrl,
              windows: activeWindowsRef.current,
              motionProfile: optsRef.current.motionProfile,
              reducedMotion: optsRef.current.reducedMotion,
              isLightBackdrop: optsRef.current.isLightBackdrop,
              isTopEdge: optsRef.current.isTopEdge,
              theme: optsRef.current.theme,
              originX: originXRef.current,
              switchDirection: 0,
              appSwitchKey: prevAppKeyRef.current ?? undefined,
            }).catch(() => {});
          }
        }
        if (statusRef.current === "pending_close") {
          setStatus("open");
        }
      } else if (
        !pointerInDockIconRef.current &&
        openTimerRef.current === null &&
        (statusRef.current === "open" || statusRef.current === "pending_close")
      ) {
        scheduleDismiss();
      }
    });

    const unlistenActivate = listen<{ hwnd: number }>("preview-activate-win", (ev) => {
      const targetHwnd = ev.payload?.hwnd;
      if (!targetHwnd) return;
      invoke<boolean>("activate_preview_window", { hwnd: targetHwnd })
        .then((ok) => {
          if (ok) {
            dismissNow();
          }
        })
        .catch(() => {});
    });

    const unlistenClose = listen<{ hwnd: number }>("preview-close-win", (ev) => {
      const targetHwnd = ev.payload?.hwnd;
      if (!targetHwnd) return;
      invoke<boolean>("close_preview_window", { hwnd: targetHwnd })
        .then((sent) => {
          if (!sent) return;
          // Poll briefly until the target HWND actually closes instead of lying if app vetoes WM_CLOSE
          let attempts = 0;
          const anchorSnapshot = activeAnchorRef.current;
          const seqSnapshot = requestSeqRef.current;
          const checkClosed = () => {
            if (!anchorSnapshot || seqSnapshot !== requestSeqRef.current) return;
            invoke<PreviewWindowInfo[]>("enumerate_app_windows", {
              exePath: anchorSnapshot.item.exePath || "",
              processName: anchorSnapshot.item.processName || "",
              hwnd: anchorSnapshot.item.hwnd ?? 0,
            })
              .then((wins) => {
                if (seqSnapshot !== requestSeqRef.current) return;
                const stillThere = wins.some((w) => w.hwnd === targetHwnd);
                if (!stillThere) {
                  optsRef.current.onWindowClosed?.();
                  if (wins.length === 0) {
                    dismissNow();
                  } else {
                    void executeOpenOrRefresh(anchorSnapshot, seqSnapshot);
                  }
                } else if (attempts < 10) {
                  attempts += 1;
                  window.setTimeout(checkClosed, 110);
                }
              })
              .catch(() => {});
          };
          window.setTimeout(checkClosed, 90);
        })
        .catch(() => {});
    });

    const unlistenDismiss = listen("preview-dismiss", () => {
      dismissNow();
    });

    return () => {
      unlistenPointer.then((u) => u()).catch(() => {});
      unlistenActivate.then((u) => u()).catch(() => {});
      unlistenClose.then((u) => u()).catch(() => {});
      unlistenDismiss.then((u) => u()).catch(() => {});
    };
  }, [dismissNow, executeOpenOrRefresh, scheduleDismiss]);

  // Lightweight live sync ONLY while preview panel is open (reflects external closes/renames/minimizes)
  useEffect(() => {
    if (status !== "open") return;
    const id = window.setInterval(() => {
      const anchor = activeAnchorRef.current;
      const seq = requestSeqRef.current;
      if (!anchor) return;
      invoke<PreviewWindowInfo[]>("enumerate_app_windows", {
        exePath: anchor.item.exePath || "",
        processName: anchor.item.processName || "",
        hwnd: anchor.item.hwnd ?? 0,
      })
        .then((wins) => {
          if (seq !== requestSeqRef.current || statusRef.current !== "open") return;
          if (wins.length === 0) {
            dismissNow();
            return;
          }
          const prev = activeWindowsRef.current;
          const sameList =
            prev.length === wins.length &&
            prev.every(
              (p, idx) =>
                p.hwnd === wins[idx].hwnd &&
                p.title === wins[idx].title &&
                p.isActive === wins[idx].isActive &&
                p.isMinimized === wins[idx].isMinimized,
            );
          if (!sameList) {
            void executeOpenOrRefresh(anchor, seq);
          }
        })
        .catch(() => {});
    }, LIVE_REFRESH_INTERVAL_MS);
    return () => window.clearInterval(id);
  }, [status, dismissNow, executeOpenOrRefresh]);

  useEffect(() => {
    return () => {
      clearTimers();
      invoke("hide_window_previews").catch(() => {});
    };
  }, [clearTimers]);

  const onLeaveAppIcon = useCallback(() => {
    pointerInDockIconRef.current = false;
    scheduleDismiss();
  }, [scheduleDismiss]);

  return {
    previewStatus: status,
    originItemId,
    onHoverAppIcon,
    onLeaveAppIcon,
    dismissPreview: dismissNow,
    getSnapshot: () => ({
      status: statusRef.current,
      requestId: requestSeqRef.current,
      windowCount: activeWindowsRef.current.length,
      hwnds: activeWindowsRef.current.map((w) => w.hwnd),
      pointerInsidePreview: pointerInsidePreviewRef.current,
      app: activeAnchorRef.current?.item.processName ?? null,
    }),
  };
}
