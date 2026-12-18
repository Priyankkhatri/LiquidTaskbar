/**
 * Single-context WebGL 1 Liquid Glass renderer for LiquidTaskbar.
 *
 * Selectively adapted from `@ybouane/liquidglass` (`src/GlassRenderer.ts`) — MIT License.
 * See THIRD_PARTY_LICENSES.md for full attribution.
 *
 * Architecture differences for Windows desktop integration:
 * - Uploads raw native RGBA byte arrays directly (`gl.texImage2D(..., Uint8Array)`)
 *   without intermediate DOM capture or 2D canvas copies.
 * - Tracks `frameHash` and blur parameters to skip redundant texture uploads and
 *   Gaussian blur passes whenever the underlying desktop sample is unchanged.
 * - Attaches to the persistent `<canvas>` inside `.liquid-dock` with explicit
 *   context-loss callbacks and full resource disposal.
 */

import { LiquidGlassShaderConfig } from "./liquidGlassConfig";
import { FS_BLIT, FS_BLUR, FS_GLASS, VS_GLASS, VS_QUAD } from "./liquidGlassShaders";

interface FBO {
  fbo: WebGLFramebuffer;
  tex: WebGLTexture;
  w: number;
  h: number;
}

interface FBOSet {
  bg: FBO;
  blurA: FBO;
  blurB: FBO;
}

type UniformMap = Record<string, WebGLUniformLocation | null>;

export interface TriadCapsuleDraw {
  centerX: number;
  centerY: number;
  width: number;
  height: number;
  radius: number;
  hoverMix?: number;
  pointerX?: number;
}

export interface RenderFrameTimings {
  submitUploadUs: number;
  submitBlurUs: number;
  submitShaderUs: number;
  submitTotalUs: number;
  gpuElapsedUs: number | null;
  gpuTimerSupported: boolean;
  skippedUpload: boolean;
  skippedBlur: boolean;
}

interface ExtDisjointTimerQuery {
  QUERY_RESULT_AVAILABLE_EXT: number;
  QUERY_RESULT_EXT: number;
  TIME_ELAPSED_EXT: number;
  GPU_DISJOINT_EXT: number;
  createQueryEXT(): unknown;
  deleteQueryEXT(query: unknown): void;
  beginQueryEXT(target: number, query: unknown): void;
  endQueryEXT(target: number): void;
  getQueryObjectEXT(query: unknown, pname: number): unknown;
}

export interface LiquidGlassRendererCallbacks {
  onContextLost?: () => void;
  onContextRestored?: () => void;
}

export class LiquidGlassRenderer {
  readonly canvas: HTMLCanvasElement;
  readonly gl: WebGLRenderingContext;
  private readonly callbacks: LiquidGlassRendererCallbacks;

  private blitP!: WebGLProgram;
  private blitU!: UniformMap;
  private blurP!: WebGLProgram;
  private blurU!: UniformMap;
  private glassP!: WebGLProgram;
  private glassU!: UniformMap;

  private quadBuf!: WebGLBuffer;
  private panelBuf!: WebGLBuffer;

  private fboSet: FBOSet | null = null;
  private bgTex: WebGLTexture | null = null;

  private lastFrameHash = "";
  private lastSampleW = 0;
  private lastSampleH = 0;
  private lastBgTexW = 0;
  private lastBgTexH = 0;
  private lastBlurAmount = -1;
  private lastBlurIterations = -1;
  private fboW = 0;
  private fboH = 0;

  private timerExt: ExtDisjointTimerQuery | null = null;
  private pendingQueries: unknown[] = [];
  private lastGpuElapsedUs: number | null = null;

  contextLost = false;

  private readonly handleContextLost: (e: Event) => void;
  private readonly handleContextRestored: () => void;

  constructor(canvas: HTMLCanvasElement, callbacks: LiquidGlassRendererCallbacks = {}) {
    this.canvas = canvas;
    this.callbacks = callbacks;

    const gl = canvas.getContext("webgl", {
      alpha: true,
      premultipliedAlpha: false,
      antialias: false,
      preserveDrawingBuffer: true,
    });
    if (!gl) {
      throw new Error("LiquidGlassRenderer: WebGL 1.0 context unavailable.");
    }
    this.gl = gl;

    this.initPrograms();
    this.initBuffers();
    this.initTimerExtension();

    this.handleContextLost = (e: Event) => {
      e.preventDefault();
      this.contextLost = true;
      this.pendingQueries = [];
      this.lastGpuElapsedUs = null;
      this.callbacks.onContextLost?.();
    };

    this.handleContextRestored = () => {
      this.contextLost = false;
      this.fboSet = null;
      this.bgTex = null;
      this.lastBgTexW = 0;
      this.lastBgTexH = 0;
      this.pendingQueries = [];
      this.lastGpuElapsedUs = null;
      this.invalidateCache();
      try {
        this.initPrograms();
        this.initBuffers();
        this.initTimerExtension();
        this.callbacks.onContextRestored?.();
      } catch {
        this.contextLost = true;
        this.callbacks.onContextLost?.();
      }
    };

    this.canvas.addEventListener("webglcontextlost", this.handleContextLost);
    this.canvas.addEventListener("webglcontextrestored", this.handleContextRestored);
  }

  invalidateCache(): void {
    this.lastFrameHash = "";
    this.lastBlurAmount = -1;
    this.lastBlurIterations = -1;
  }

  resize(widthPx: number, heightPx: number): boolean {
    const w = Math.max(2, Math.round(widthPx));
    const h = Math.max(2, Math.round(heightPx));
    if (this.canvas.width !== w || this.canvas.height !== h) {
      this.canvas.width = w;
      this.canvas.height = h;
    }
    if (this.fboSet && this.fboW === w && this.fboH === h) {
      return false;
    }
    if (this.fboSet) {
      this.freeFBOSet(this.fboSet);
      this.fboSet = null;
    }
    this.fboSet = {
      bg: this.makeFBO(w, h),
      blurA: this.makeFBO(w, h),
      blurB: this.makeFBO(w, h),
    };
    this.fboW = w;
    this.fboH = h;
    this.lastBlurAmount = -1;
    return true;
  }

  renderFrame(params: {
    rgba: Uint8Array;
    sampleWidth: number;
    sampleHeight: number;
    frameHash: string;
    cssWidth: number;
    cssHeight: number;
    dpr: number;
    config: LiquidGlassShaderConfig;
    pointerNormX?: number;
    hoverMix?: number;
    hoverIntensity?: number;
    capsules?: TriadCapsuleDraw[];
  }): RenderFrameTimings | null {
    if (this.contextLost) return null;
    const tStart = performance.now();
    const { rgba, sampleWidth, sampleHeight, frameHash, cssWidth, cssHeight, dpr, config } = params;
    const pointerX = params.pointerNormX ?? 0;
    const hoverMix = params.hoverMix ?? 0;
    const hoverIntensity = params.hoverIntensity ?? 0.55;
    if (sampleWidth <= 0 || sampleHeight <= 0 || rgba.length < sampleWidth * sampleHeight * 4) {
      return null;
    }

    const resized = this.resize(cssWidth * dpr, cssHeight * dpr);
    const fboSet = this.fboSet;
    if (!fboSet) return null;

    const gl = this.gl;
    const W = this.fboW;
    const H = this.fboH;

    const sampleChanged =
      resized ||
      frameHash !== this.lastFrameHash ||
      sampleWidth !== this.lastSampleW ||
      sampleHeight !== this.lastSampleH;

    const blurChanged =
      sampleChanged ||
      Math.abs(config.blurAmount - this.lastBlurAmount) > 1e-4 ||
      config.blurIterations !== this.lastBlurIterations;

    let submitUploadUs = 0;
    let submitBlurUs = 0;

    this.pollGpuTimers();
    const activeQuery = this.beginGpuTimer();

    if (sampleChanged) {
      const tUp = performance.now();
      let allocated = false;
      if (!this.bgTex) {
        this.bgTex = gl.createTexture();
        allocated = true;
      }
      gl.bindTexture(gl.TEXTURE_2D, this.bgTex);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1);
      if (allocated || sampleWidth !== this.lastBgTexW || sampleHeight !== this.lastBgTexH) {
        gl.texImage2D(
          gl.TEXTURE_2D,
          0,
          gl.RGBA,
          sampleWidth,
          sampleHeight,
          0,
          gl.RGBA,
          gl.UNSIGNED_BYTE,
          rgba,
        );
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        this.lastBgTexW = sampleWidth;
        this.lastBgTexH = sampleHeight;
      } else {
        gl.texSubImage2D(
          gl.TEXTURE_2D,
          0,
          0,
          0,
          sampleWidth,
          sampleHeight,
          gl.RGBA,
          gl.UNSIGNED_BYTE,
          rgba,
        );
      }
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);

      // Upsample raw native backdrop into panel-sized bg FBO once per changed sample
      gl.bindFramebuffer(gl.FRAMEBUFFER, fboSet.bg.fbo);
      gl.viewport(0, 0, W, H);
      gl.useProgram(this.blitP);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this.bgTex);
      gl.uniform1i(this.blitU.u_tex, 0);
      gl.uniform2f(this.blitU.u_scale, 1, 1);
      gl.uniform2f(this.blitU.u_offset, 0, 0);
      this.drawQuad(this.blitP, this.quadBuf);

      this.lastFrameHash = frameHash;
      this.lastSampleW = sampleWidth;
      this.lastSampleH = sampleHeight;
      submitUploadUs = (performance.now() - tUp) * 1000;
    }

    if (blurChanged) {
      const tBlur = performance.now();
      const bw = fboSet.blurA.w;
      const bh = fboSet.blurA.h;

      gl.bindFramebuffer(gl.FRAMEBUFFER, fboSet.blurA.fbo);
      gl.viewport(0, 0, bw, bh);
      gl.useProgram(this.blitP);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, fboSet.bg.tex);
      gl.uniform1i(this.blitU.u_tex, 0);
      gl.uniform2f(this.blitU.u_scale, 1, 1);
      gl.uniform2f(this.blitU.u_offset, 0, 0);
      this.drawQuad(this.blitP, this.quadBuf);

      if (config.blurAmount > 0 && config.blurIterations > 0) {
        const fboDprScale = Math.max(1, bh / 60);
        const spread = config.blurAmount * 4.8 * fboDprScale;
        gl.useProgram(this.blurP);
        gl.uniform1i(this.blurU.u_tex, 0);
        for (let i = 0; i < config.blurIterations; i++) {
          gl.bindFramebuffer(gl.FRAMEBUFFER, fboSet.blurB.fbo);
          gl.viewport(0, 0, bw, bh);
          gl.bindTexture(gl.TEXTURE_2D, fboSet.blurA.tex);
          gl.uniform2f(this.blurU.u_dir, spread / bw, 0);
          this.drawQuad(this.blurP, this.quadBuf);

          gl.bindFramebuffer(gl.FRAMEBUFFER, fboSet.blurA.fbo);
          gl.bindTexture(gl.TEXTURE_2D, fboSet.blurB.tex);
          gl.uniform2f(this.blurU.u_dir, 0, spread / bh);
          this.drawQuad(this.blurP, this.quadBuf);
        }
      }

      this.lastBlurAmount = config.blurAmount;
      this.lastBlurIterations = config.blurIterations;
      submitBlurUs = (performance.now() - tBlur) * 1000;
    }

    const tShader = performance.now();
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, W, H);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);

    gl.useProgram(this.glassP);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, fboSet.bg.tex);
    gl.uniform1i(this.glassU.u_bgTex, 0);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, fboSet.blurA.tex);
    gl.uniform1i(this.glassU.u_blurTex, 1);

    gl.uniform2f(this.glassU.u_res, W, H);
    gl.uniform2f(this.glassU.u_center, W * 0.5, H * 0.5);
    gl.uniform2f(this.glassU.u_size, cssWidth * dpr, cssHeight * dpr);
    gl.uniform1f(this.glassU.u_pad, 0);
    gl.uniform1f(this.glassU.u_radius, config.cornerRadius * dpr);
    gl.uniform1f(this.glassU.u_refract, config.refraction);
    gl.uniform1f(this.glassU.u_chroma, config.chromAberration);
    gl.uniform1f(this.glassU.u_edgeHL, config.edgeHighlight);
    gl.uniform1f(this.glassU.u_spec, config.specular);
    gl.uniform1f(this.glassU.u_fresnel, config.fresnel);
    gl.uniform1f(this.glassU.u_distort, config.distortion);
    gl.uniform1f(this.glassU.u_alpha, config.opacity);
    gl.uniform1f(this.glassU.u_sat, config.saturation);
    gl.uniform1f(this.glassU.u_tint, config.tintStrength);
    gl.uniform1f(this.glassU.u_zRadius, config.zRadius * dpr);
    gl.uniform1f(this.glassU.u_brightness, config.brightness);
    gl.uniform1f(this.glassU.u_shadowAlpha, config.shadowOpacity);
    gl.uniform1f(this.glassU.u_shadowSpread, config.shadowSpread * dpr);
    gl.uniform1f(this.glassU.u_shadowOffY, config.shadowOffsetY * dpr);
    gl.uniform1f(this.glassU.u_bevelMode, config.bevelMode);
    gl.uniform1f(this.glassU.u_centerPull, config.centerPull);
    gl.uniform1f(this.glassU.u_edgeSharpness, config.edgeSharpness);
    gl.uniform3f(
      this.glassU.u_veilColor,
      config.veilColor[0],
      config.veilColor[1],
      config.veilColor[2],
    );
    gl.uniform1f(this.glassU.u_veilAlpha, config.veilAlpha);
    gl.uniform1f(this.glassU.u_hoverIntensity, hoverIntensity);

    if (params.capsules && params.capsules.length > 0) {
      for (const cap of params.capsules) {
        if (cap.width <= 0 || cap.height <= 0) continue;
        gl.uniform2f(this.glassU.u_center, cap.centerX * dpr, cap.centerY * dpr);
        gl.uniform2f(this.glassU.u_size, cap.width * dpr, cap.height * dpr);
        gl.uniform1f(this.glassU.u_radius, cap.radius * dpr);
        gl.uniform1f(this.glassU.u_pointerX, cap.pointerX ?? pointerX);
        gl.uniform1f(this.glassU.u_hoverMix, cap.hoverMix ?? hoverMix);
        this.drawQuad(this.glassP, this.panelBuf);
      }
    } else {
      gl.uniform1f(this.glassU.u_pointerX, pointerX);
      gl.uniform1f(this.glassU.u_hoverMix, hoverMix);
      this.drawQuad(this.glassP, this.panelBuf);
    }
    gl.disable(gl.BLEND);
    this.endGpuTimer(activeQuery);
    const submitShaderUs = (performance.now() - tShader) * 1000;

    return {
      submitUploadUs: Math.round(submitUploadUs),
      submitBlurUs: Math.round(submitBlurUs),
      submitShaderUs: Math.round(submitShaderUs),
      submitTotalUs: Math.round((performance.now() - tStart) * 1000),
      gpuElapsedUs: this.lastGpuElapsedUs,
      gpuTimerSupported: this.timerExt !== null,
      skippedUpload: !sampleChanged,
      skippedBlur: !blurChanged,
    };
  }

  getDebugState() {
    return {
      contextLost: this.contextLost,
      fboW: this.fboW,
      fboH: this.fboH,
      pendingQueries: this.pendingQueries.length,
      lastGpuElapsedUs: this.lastGpuElapsedUs,
      gpuTimerSupported: this.timerExt !== null,
    };
  }

  dispose(): void {
    this.canvas.removeEventListener("webglcontextlost", this.handleContextLost);
    this.canvas.removeEventListener("webglcontextrestored", this.handleContextRestored);
    if (!this.contextLost) {
      const gl = this.gl;
      if (this.timerExt) {
        for (const q of this.pendingQueries) {
          this.timerExt.deleteQueryEXT(q);
        }
      }
      this.pendingQueries = [];
      if (this.fboSet) {
        this.freeFBOSet(this.fboSet);
        this.fboSet = null;
      }
      if (this.bgTex) {
        gl.deleteTexture(this.bgTex);
        this.bgTex = null;
      }
      if (this.quadBuf) gl.deleteBuffer(this.quadBuf);
      if (this.panelBuf) gl.deleteBuffer(this.panelBuf);
      if (this.blitP) gl.deleteProgram(this.blitP);
      if (this.blurP) gl.deleteProgram(this.blurP);
      if (this.glassP) gl.deleteProgram(this.glassP);
      // Shrink drawing buffer on teardown to release swapchain VRAM without poisoning
      // a shared <canvas> element under React StrictMode remounts.
      this.canvas.width = 1;
      this.canvas.height = 1;
      this.lastBgTexW = 0;
      this.lastBgTexH = 0;
    }
  }

  private initTimerExtension(): void {
    this.timerExt = this.gl.getExtension("EXT_disjoint_timer_query") as ExtDisjointTimerQuery | null;
  }

  private pollGpuTimers(): void {
    const ext = this.timerExt;
    if (!ext || this.pendingQueries.length === 0) return;
    if (this.gl.getParameter(ext.GPU_DISJOINT_EXT)) {
      for (const q of this.pendingQueries) ext.deleteQueryEXT(q);
      this.pendingQueries = [];
      return;
    }
    while (this.pendingQueries.length > 0) {
      const q = this.pendingQueries[0];
      const available = Boolean(ext.getQueryObjectEXT(q, ext.QUERY_RESULT_AVAILABLE_EXT));
      if (!available) break;
      const ns = Number(ext.getQueryObjectEXT(q, ext.QUERY_RESULT_EXT));
      ext.deleteQueryEXT(q);
      this.pendingQueries.shift();
      if (Number.isFinite(ns) && ns >= 0) {
        this.lastGpuElapsedUs = Math.round(ns / 1000);
      }
    }
  }

  private beginGpuTimer(): unknown | null {
    const ext = this.timerExt;
    if (!ext || this.pendingQueries.length >= 4) return null;
    const q = ext.createQueryEXT();
    if (!q) return null;
    ext.beginQueryEXT(ext.TIME_ELAPSED_EXT, q);
    return q;
  }

  private endGpuTimer(q: unknown | null): void {
    if (!q || !this.timerExt) return;
    this.timerExt.endQueryEXT(this.timerExt.TIME_ELAPSED_EXT);
    this.pendingQueries.push(q);
  }

  private initPrograms(): void {
    this.blitP = this.linkProgram(VS_QUAD, FS_BLIT);
    this.blitU = this.getUniforms(this.blitP, ["u_tex", "u_scale", "u_offset"]);

    this.blurP = this.linkProgram(VS_QUAD, FS_BLUR);
    this.blurU = this.getUniforms(this.blurP, ["u_tex", "u_dir"]);

    this.glassP = this.linkProgram(VS_GLASS, FS_GLASS);
    this.glassU = this.getUniforms(this.glassP, [
      "u_bgTex",
      "u_blurTex",
      "u_center",
      "u_size",
      "u_radius",
      "u_res",
      "u_pad",
      "u_refract",
      "u_chroma",
      "u_edgeHL",
      "u_spec",
      "u_fresnel",
      "u_distort",
      "u_alpha",
      "u_sat",
      "u_tint",
      "u_zRadius",
      "u_brightness",
      "u_shadowAlpha",
      "u_shadowSpread",
      "u_shadowOffY",
      "u_bevelMode",
      "u_centerPull",
      "u_edgeSharpness",
      "u_veilColor",
      "u_veilAlpha",
      "u_pointerX",
      "u_hoverMix",
      "u_hoverIntensity",
    ]);
  }

  private initBuffers(): void {
    const gl = this.gl;
    this.quadBuf = gl.createBuffer()!;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quadBuf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);

    this.panelBuf = gl.createBuffer()!;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.panelBuf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-0.5, -0.5, 0.5, -0.5, -0.5, 0.5, 0.5, 0.5]), gl.STATIC_DRAW);
  }

  private makeFBO(w: number, h: number): FBO {
    const gl = this.gl;
    const tex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);

    const fbo = gl.createFramebuffer()!;
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
    const status = gl.checkFramebufferStatus(gl.FRAMEBUFFER);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    if (status !== gl.FRAMEBUFFER_COMPLETE) {
      gl.deleteFramebuffer(fbo);
      gl.deleteTexture(tex);
      throw new Error(`LiquidGlassRenderer: incomplete FBO (${status}).`);
    }

    return { fbo, tex, w, h };
  }

  private freeFBO(target: FBO): void {
    this.gl.deleteFramebuffer(target.fbo);
    this.gl.deleteTexture(target.tex);
  }

  private freeFBOSet(set: FBOSet): void {
    this.freeFBO(set.bg);
    this.freeFBO(set.blurA);
    this.freeFBO(set.blurB);
  }

  private compileShader(src: string, type: number): WebGLShader {
    const shader = this.gl.createShader(type);
    if (!shader) {
      throw new Error("LiquidGlassRenderer: failed to allocate WebGL shader.");
    }
    this.gl.shaderSource(shader, src);
    this.gl.compileShader(shader);
    if (!this.gl.getShaderParameter(shader, this.gl.COMPILE_STATUS)) {
      const log = this.gl.getShaderInfoLog(shader) || "unknown compile error";
      this.gl.deleteShader(shader);
      throw new Error(`LiquidGlassRenderer shader error: ${log}`);
    }
    return shader;
  }

  private linkProgram(vsSrc: string, fsSrc: string): WebGLProgram {
    const vs = this.compileShader(vsSrc, this.gl.VERTEX_SHADER);
    const fs = this.compileShader(fsSrc, this.gl.FRAGMENT_SHADER);
    const program = this.gl.createProgram();
    if (!program) {
      this.gl.deleteShader(vs);
      this.gl.deleteShader(fs);
      throw new Error("LiquidGlassRenderer: failed to allocate WebGL program.");
    }
    this.gl.attachShader(program, vs);
    this.gl.attachShader(program, fs);
    this.gl.linkProgram(program);
    this.gl.deleteShader(vs);
    this.gl.deleteShader(fs);
    if (!this.gl.getProgramParameter(program, this.gl.LINK_STATUS)) {
      const log = this.gl.getProgramInfoLog(program) || "unknown link error";
      this.gl.deleteProgram(program);
      throw new Error(`LiquidGlassRenderer link error: ${log}`);
    }
    return program;
  }

  private getUniforms(prog: WebGLProgram, names: string[]): UniformMap {
    const map: UniformMap = {};
    for (const n of names) {
      map[n] = this.gl.getUniformLocation(prog, n);
    }
    return map;
  }

  private drawQuad(prog: WebGLProgram, buf: WebGLBuffer): void {
    const gl = this.gl;
    const loc = gl.getAttribLocation(prog, "a_pos");
    if (loc < 0) return;
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }
}
