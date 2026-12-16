import { resolveMotionPresets } from "./MotionPresets";
import { MotionProfileSpec } from "./MotionProfile";
import { createSpring, SpringState, stepSpring } from "./SpringSystem";
import { evaluateLaunchEnvelope, evaluateProximityTargets } from "./InteractionState";

export interface ShaderHoverState {
  mix: number;
  normX: number;
  intensity: number;
  active: boolean;
}

interface IconMotionSlot {
  id: string;
  el: HTMLElement;
  centerX: number;
  scale: SpringState;
  liftY: SpringState;
  offsetX: SpringState;
  launchScale: SpringState;
  launchY: SpringState;
  launchKind: "launch" | "activate" | null;
  launchStartMs: number;
  attentionUntilMs: number;
  needsAttention: boolean;
}

/**
 * Single shared `requestAnimationFrame` coordinator driving:
 * - Fluid icon magnification & lift
 * - Elastic neighboring horizontal displacement (GPU transform only, zero layout reflow)
 * - Launch compression + controlled bounce + optional bounded attention lift
 * - Smooth WebGL liquid hover uniforms (`hoverMix`, `hoverNormX`)
 *
 * Parks `rAF` completely whenever all springs have settled so idle CPU stays ~0%.
 */
export class AnimationController {
  private icons = new Map<string, IconMotionSlot>();
  private profile: MotionProfileSpec;
  private isTopEdge = false;
  private pointerX: number | null = null;
  private hoverTargetMix = 0;
  private hoverTargetNormX = 0;
  private hoverMixSpring = createSpring(0);
  private hoverNormXSpring = createSpring(0);

  private rafId = 0;
  private lastTimeMs = 0;
  private rectsDirty = true;
  private shaderRedrawCb: (() => void) | null = null;
  private activeSubscribers = 0;

  // Diagnostic counters (read on demand; zero allocations per frame)
  private diagSteps = 0;
  private diagFrames: number[] = [];

  constructor(initialProfile: MotionProfileSpec) {
    this.profile = initialProfile;
  }

  setProfile(profile: MotionProfileSpec, isTopEdge: boolean) {
    const changed =
      this.profile.name !== profile.name ||
      this.profile.reducedMotion !== profile.reducedMotion ||
      this.profile.maxScale !== profile.maxScale ||
      this.profile.liftPx !== profile.liftPx ||
      this.profile.neighborPushPx !== profile.neighborPushPx ||
      this.isTopEdge !== isTopEdge;
    this.profile = profile;
    this.isTopEdge = isTopEdge;
    if (changed) {
      this.rectsDirty = true;
      this.ensureRunning();
    }
  }

  setShaderRedraw(cb: (() => void) | null) {
    this.shaderRedrawCb = cb;
  }

  registerIcon(id: string, el: HTMLElement | null) {
    if (!el) {
      this.icons.delete(id);
      return;
    }
    const existing = this.icons.get(id);
    if (existing) {
      existing.el = el;
      this.rectsDirty = true;
      return;
    }
    this.icons.set(id, {
      id,
      el,
      centerX: 0,
      scale: createSpring(1),
      liftY: createSpring(0),
      offsetX: createSpring(0),
      launchScale: createSpring(1),
      launchY: createSpring(0),
      launchKind: null,
      launchStartMs: 0,
      attentionUntilMs: 0,
      needsAttention: false,
    });
    this.rectsDirty = true;
    if (this.pointerX !== null) {
      this.ensureRunning();
    }
  }

  syncActiveIds(ids: string[], attentionIds?: Set<string>) {
    const keep = new Set(ids);
    for (const key of this.icons.keys()) {
      if (!keep.has(key)) this.icons.delete(key);
    }
    const now = performance.now();
    for (const [id, slot] of this.icons) {
      const wantsAttn = Boolean(attentionIds?.has(id)) && !this.profile.reducedMotion;
      if (wantsAttn && !slot.needsAttention) {
        slot.needsAttention = true;
        // Bounded attention cue: max 1.4s gentle double pulse, never infinite
        slot.attentionUntilMs = now + 1400;
        this.ensureRunning();
      } else if (!wantsAttn) {
        slot.needsAttention = false;
        slot.attentionUntilMs = 0;
      }
    }
    this.rectsDirty = true;
  }

  invalidateRects() {
    this.rectsDirty = true;
  }

  setPointer(clientX: number, normX: number) {
    if (this.pointerX === null) {
      this.rectsDirty = true;
    }
    this.pointerX = clientX;
    this.hoverTargetMix = 1;
    if (this.hoverMixSpring.value < 0.02) {
      // Snap initial entry spot cleanly so specular highlight doesn't sweep from the previous exit edge
      this.hoverNormXSpring.value = normX;
      this.hoverNormXSpring.velocity = 0;
      this.hoverNormXSpring.settled = true;
    }
    this.hoverTargetNormX = Math.max(-1, Math.min(1, normX));
    this.ensureRunning();
  }

  clearPointer() {
    this.pointerX = null;
    this.hoverTargetMix = 0;
    this.ensureRunning();
  }

  triggerLaunch(id: string, kind: "launch" | "activate") {
    const slot = this.icons.get(id);
    if (!slot) return;
    slot.launchKind = kind;
    slot.launchStartMs = performance.now();
    this.ensureRunning();
  }

  getShaderHoverState(): ShaderHoverState {
    return {
      mix: this.hoverMixSpring.value,
      normX: this.hoverNormXSpring.value,
      intensity: this.profile.hoverGlow,
      active: this.hoverMixSpring.value > 0.002,
    };
  }

  getEdgeDeformAmount(): number {
    return this.profile.edgeDeform * this.hoverMixSpring.value;
  }

  getDiagnostics() {
    const iconSnapshot: Record<string, { scale: number; tx: number; ty: number }> = {};
    for (const [id, s] of this.icons) {
      iconSnapshot[id] = {
        scale: +(s.scale.value * s.launchScale.value).toFixed(4),
        tx: +s.offsetX.value.toFixed(2),
        ty: +(s.liftY.value + s.launchY.value).toFixed(2),
      };
    }
    return {
      running: this.rafId !== 0,
      iconCount: this.icons.size,
      steps: this.diagSteps,
      profile: this.profile.name,
      reducedMotion: this.profile.reducedMotion,
      hoverMix: +this.hoverMixSpring.value.toFixed(3),
      hoverNormX: +this.hoverNormXSpring.value.toFixed(3),
      hoverIntensity: +this.profile.hoverGlow.toFixed(3),
      recentDtMs: this.diagFrames.slice(-120),
      icons: iconSnapshot,
    };
  }

  resetDiagnostics() {
    this.diagSteps = 0;
    this.diagFrames = [];
  }

  dispose() {
    if (this.rafId) {
      window.cancelAnimationFrame(this.rafId);
      this.rafId = 0;
    }
    this.icons.clear();
    this.shaderRedrawCb = null;
  }

  private refreshRestCenters() {
    if (!this.rectsDirty) return;
    this.rectsDirty = false;
    for (const slot of this.icons.values()) {
      // Wrapper's bounding rect is unaffected by child button's GPU transform
      const parent = slot.el.parentElement;
      const rect = (parent ?? slot.el).getBoundingClientRect();
      slot.centerX = rect.left + rect.width * 0.5;
    }
  }

  private ensureRunning() {
    if (this.rafId !== 0) return;
    this.lastTimeMs = performance.now();
    this.rafId = window.requestAnimationFrame(this.tick);
  }

  private tick = (nowMs: number) => {
    this.rafId = 0;
    const dtSec = Math.max(0.001, (nowMs - this.lastTimeMs) / 1000);
    const frameDtMs = nowMs - this.lastTimeMs;
    this.lastTimeMs = nowMs;
    this.diagSteps += 1;
    if (frameDtMs > 0 && frameDtMs < 200) {
      this.diagFrames.push(+frameDtMs.toFixed(2));
      if (this.diagFrames.length > 240) this.diagFrames.shift();
    }

    this.refreshRestCenters();
    const presets = resolveMotionPresets(this.profile);
    const proxSpring = this.pointerX !== null ? presets.proximityEnter : presets.proximityExit;
    const hoverSpring =
      this.hoverTargetMix > 0.5 ? presets.liquidHoverAttack : presets.liquidHoverRelease;

    let anyMoving = false;

    if (stepSpring(this.hoverMixSpring, this.hoverTargetMix, hoverSpring, dtSec)) {
      anyMoving = true;
    }
    if (stepSpring(this.hoverNormXSpring, this.hoverTargetNormX, presets.liquidHoverAttack, dtSec)) {
      anyMoving = true;
    }

    for (const slot of this.icons.values()) {
      const prox = evaluateProximityTargets(slot.centerX, this.pointerX, this.profile, this.isTopEdge);
      const scaleMoved = stepSpring(slot.scale, prox.scale, proxSpring, dtSec);
      const liftMoved = stepSpring(slot.liftY, prox.liftY, proxSpring, dtSec);
      const xMoved = stepSpring(slot.offsetX, prox.offsetX, presets.neighborX, dtSec);

      let targetLScale = 1;
      let targetLY = 0;
      if (slot.launchKind) {
        const lEnv = evaluateLaunchEnvelope(
          slot.launchKind,
          nowMs - slot.launchStartMs,
          this.profile,
          this.isTopEdge,
        );
        targetLScale = lEnv.targetScaleMul;
        targetLY = lEnv.targetOffsetY;
        if (!lEnv.active) {
          slot.launchKind = null;
        } else {
          anyMoving = true;
        }
      } else if (slot.needsAttention && nowMs < slot.attentionUntilMs && !this.profile.reducedMotion) {
        // Gentle bounded 2-pulse attention lift (0..1.4s), never indefinite
        const u = (nowMs - (slot.attentionUntilMs - 1400)) / 1400;
        const pulse = Math.max(0, Math.sin(u * Math.PI * 2));
        targetLY = (this.isTopEdge ? 1 : -1) * pulse * (this.profile.liftPx * 0.75);
        anyMoving = true;
      } else if (slot.needsAttention && nowMs >= slot.attentionUntilMs) {
        slot.needsAttention = false;
      }

      const lScaleMoved = stepSpring(slot.launchScale, targetLScale, presets.launchScale, dtSec);
      const lYMoved = stepSpring(slot.launchY, targetLY, presets.launchY, dtSec);

      if (scaleMoved || liftMoved || xMoved || lScaleMoved || lYMoved || this.activeSubscribers > 0) {
        const finalScale = slot.scale.value * slot.launchScale.value;
        const finalX = slot.offsetX.value;
        const finalY = slot.liftY.value + slot.launchY.value;

        if (
          Math.abs(finalScale - 1) < 0.0005 &&
          Math.abs(finalX) < 0.02 &&
          Math.abs(finalY) < 0.02 &&
          slot.scale.settled &&
          slot.offsetX.settled &&
          slot.liftY.settled &&
          slot.launchScale.settled &&
          slot.launchY.settled
        ) {
          slot.el.style.transform = "";
        } else {
          slot.el.style.transform = `translate3d(${finalX.toFixed(2)}px, ${finalY.toFixed(2)}px, 0) scale(${finalScale.toFixed(4)})`;
        }
      }

      if (scaleMoved || liftMoved || xMoved || lScaleMoved || lYMoved) {
        anyMoving = true;
      }
    }

    if (anyMoving || this.hoverMixSpring.value > 0.002) {
      this.shaderRedrawCb?.();
    }

    if (anyMoving) {
      this.rafId = window.requestAnimationFrame(this.tick);
    }
  };
}
