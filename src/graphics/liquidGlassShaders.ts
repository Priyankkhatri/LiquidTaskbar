/**
 * WebGL 1 (GLSL ES 1.0) shaders for LiquidTaskbar's optical glass compositor.
 *
 * Selectively ported and adapted from `@ybouane/liquidglass` (`src/shaders.ts`):
 * https://github.com/ybouane/liquidglass — Copyright (c) 2026 Yassine Bouanane (@ybouane)
 * Licensed under the MIT License (see THIRD_PARTY_LICENSES.md).
 *
 * Dock adaptations:
 * - Parameterized center pull (`u_centerPull`) so wide shallow pills keep an
 *   undistorted interior while preserving strong perimeter biconvex refraction.
 * - Adaptive optical veil (`u_veilColor`, `u_veilAlpha`) driven by native
 *   desktop luminance (`isLightBackdrop`) to avoid cloudy whites or murky blacks.
 * - Optional pointer X light modulation (`u_pointerX`) for cursor-reactive specular.
 */

export const VS_QUAD = `
attribute vec2 a_pos;
varying vec2 v_uv;
void main() {
	v_uv = a_pos * 0.5 + 0.5;
	gl_Position = vec4(a_pos, 0.0, 1.0);
}`;

export const FS_BLIT = `
precision mediump float;
uniform sampler2D u_tex;
uniform vec2 u_scale;
uniform vec2 u_offset;
varying vec2 v_uv;
void main() {
	gl_FragColor = texture2D(u_tex, v_uv * u_scale + u_offset);
}`;

export const FS_BLUR = `
precision mediump float;
uniform sampler2D u_tex;
uniform vec2 u_dir;
varying vec2 v_uv;
void main() {
	vec4 s  = texture2D(u_tex, v_uv) * 0.227027;
	s += texture2D(u_tex, v_uv + u_dir * 1.0) * 0.194594;
	s += texture2D(u_tex, v_uv - u_dir * 1.0) * 0.194594;
	s += texture2D(u_tex, v_uv + u_dir * 2.0) * 0.121622;
	s += texture2D(u_tex, v_uv - u_dir * 2.0) * 0.121622;
	s += texture2D(u_tex, v_uv + u_dir * 3.0) * 0.054054;
	s += texture2D(u_tex, v_uv - u_dir * 3.0) * 0.054054;
	s += texture2D(u_tex, v_uv + u_dir * 4.0) * 0.016216;
	s += texture2D(u_tex, v_uv - u_dir * 4.0) * 0.016216;
	gl_FragColor = s;
}`;

export const VS_GLASS = `
attribute vec2 a_pos;
uniform vec2 u_center;   // panel centre in root-pixel coords (top-left origin)
uniform vec2 u_size;     // panel size in px
uniform vec2 u_res;      // viewport size in px
uniform float u_pad;     // shadow padding in px
varying vec2 v_localPx;
varying vec2 v_screenUV;

void main() {
	vec2 total = u_size + vec2(u_pad * 2.0);
	v_localPx = a_pos * total;
	vec2 px = u_center + a_pos * total;
	v_screenUV = vec2(px.x / u_res.x, 1.0 - px.y / u_res.y);
	vec2 ndc = (px / u_res) * 2.0 - 1.0;
	ndc.y = -ndc.y;
	gl_Position = vec4(ndc, 0.0, 1.0);
}`;

export const FS_GLASS = `
precision highp float;

uniform sampler2D u_bgTex;
uniform sampler2D u_blurTex;
uniform vec2 u_size;           // panel px
uniform float u_radius;        // corner radius px
uniform vec2 u_res;

uniform float u_refract;
uniform float u_chroma;
uniform float u_edgeHL;
uniform float u_spec;
uniform float u_fresnel;
uniform float u_distort;
uniform float u_alpha;
uniform float u_sat;
uniform float u_tint;
uniform float u_zRadius;
uniform float u_brightness;
uniform float u_shadowAlpha;
uniform float u_shadowSpread;
uniform float u_shadowOffY;
uniform float u_bevelMode;

// LiquidTaskbar extensions
uniform float u_centerPull;
uniform float u_edgeSharpness;
uniform vec3 u_veilColor;
uniform float u_veilAlpha;
uniform float u_pointerX;
uniform float u_hoverMix;
uniform float u_hoverIntensity;

varying vec2 v_localPx;
varying vec2 v_screenUV;

// Rounded-rect signed distance
float rrSDF(vec2 p, vec2 b, float r) {
	vec2 q = abs(p) - b + vec2(r);
	return min(max(q.x, q.y), 0.0) + length(max(q, vec2(0.0))) - r;
}

// Bevel height field (half-circle profile; steep at edges, flat interior when d >= zR)
float bevelHeight(float d, float zR) {
	if (d <= 0.0) return 0.0;
	if (d >= zR) return zR;
	return sqrt(d * (2.0 * zR - d));
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void main() {
	vec2 half_ = u_size * 0.5;
	float r = min(u_radius, min(half_.x, half_.y));
	float sdf = rrSDF(v_localPx, half_, r);

	// Shadow / transparent outside rounded pill
	if (sdf > 0.0) {
		if (u_shadowAlpha <= 0.001) {
			gl_FragColor = vec4(0.0, 0.0, 0.0, 0.0);
			return;
		}
		float sdfShadow = rrSDF(v_localPx - vec2(0.0, u_shadowOffY), half_, r);
		float d = max(sdfShadow - 1.0, 0.0);
		float spread = max(u_shadowSpread, 1.0);
		float falloff = 1.0 / (spread * spread);
		float outerShadow = exp(-d * d * falloff) * 0.65;
		float contactShadow = exp(-d * 0.08 / max(spread * 0.04, 0.01)) * 0.35;
		float shadow = (outerShadow + contactShadow) * u_shadowAlpha;
		gl_FragColor = vec4(0.0, 0.0, 0.0, shadow);
		return;
	}

	// Anti-aliased pill mask
	float mask = 1.0 - smoothstep(-1.5, 0.5, sdf);

	float maxD = min(half_.x, half_.y);
	float inside = -sdf;
	float edge = 1.0 - smoothstep(0.0, max(maxD * 0.28, 0.001), inside);
	float coreMask = smoothstep(0.0, max(maxD * 0.42, 0.001), inside);

	// Localized cursor-responsive liquid frost proximity wave along the glass surface
	float pointerLocalX = u_pointerX * half_.x;
	float dxHover = (v_localPx.x - pointerLocalX) / max(half_.x * 0.23, 48.0);
	float hoverBell = exp(-dxHover * dxHover * 2.2) * clamp(u_hoverMix, 0.0, 1.0) * clamp(u_hoverIntensity, 0.0, 1.2);

	// Surface normal via bevel height field (subtle perimeter meniscus modulation on hover)
	float zR = max(u_zRadius * (1.0 + hoverBell * edge * 0.26), 1.0);
	float e = 2.0;
	float dC = inside;
	float dR = -rrSDF(v_localPx + vec2(e, 0.0), half_, r);
	float dL = -rrSDF(v_localPx - vec2(e, 0.0), half_, r);
	float dU = -rrSDF(v_localPx + vec2(0.0, e), half_, r);
	float dD = -rrSDF(v_localPx - vec2(0.0, e), half_, r);
	float hC = bevelHeight(dC, zR);
	float hR = bevelHeight(dR, zR);
	float hL = bevelHeight(dL, zR);
	float hU = bevelHeight(dU, zR);
	float hD = bevelHeight(dD, zR);
	vec2 hGrad = vec2(hR - hL, hU - hD) / (2.0 * e);
	vec3 N = normalize(vec3(-hGrad, 1.0));

	float depth = smoothstep(0.0, zR, inside);

	// Biconvex / Dome refraction
	vec2 pxToUV = vec2(1.0, -1.0) / u_res;
	float ior = 1.5;
	float refrPow = 1.0 - 1.0 / ior;
	float thickness = hC * 2.0;
	float thickNorm = thickness / max(zR * 2.0, 1.0);
	vec2 refrPx;
	if (u_bevelMode < 0.5) {
		vec2 exitRefr = hGrad * refrPow;
		vec2 entryRefr = hGrad * refrPow;
		vec2 throughRefr = entryRefr * thickNorm * 0.5;
		refrPx = (exitRefr + entryRefr + throughRefr) * u_refract * 26.0;
		vec2 centerDir = -v_localPx / max(half_, vec2(1.0));
		refrPx += centerDir * u_refract * u_centerPull * depth;
		refrPx.y += sign(v_localPx.y) * hoverBell * edge * 2.2;
		float maxRefrY = min(u_size.y * 0.20, 11.0);
		refrPx.y = clamp(refrPx.y, -maxRefrY, maxRefrY);
	} else {
		refrPx = -v_localPx * u_refract * depth * 0.35;
	}
	vec2 refr = refrPx * pxToUV;

	// Micro-distortion noise
	vec2 ns = v_localPx * 0.08;
	vec2 absPxToUV = vec2(1.0) / u_res;
	vec2 micro = (vec2(hash(ns), hash(ns + vec2(37.0))) - 0.5) * u_distort * 3.5 * absPxToUV;

	// Subtle optical chromatic dispersion strictly along steep curved meniscus normals
	float steepRim = pow(clamp(1.0 - abs(N.z), 0.0, 1.0), 1.4);
	float caS = u_chroma * 22.0 * steepRim;
	vec2 caD = N.xy * caS * pxToUV;
	vec2 base = clamp(v_screenUV + refr + micro, vec2(0.004), vec2(0.996));

	vec3 sharp = vec3(
		texture2D(u_bgTex, clamp(base + caD, vec2(0.001), vec2(0.999))).r,
		texture2D(u_bgTex, base).g,
		texture2D(u_bgTex, clamp(base - caD, vec2(0.001), vec2(0.999))).b
	);
	vec3 blur = vec3(
		texture2D(u_blurTex, clamp(base + caD, vec2(0.001), vec2(0.999))).r,
		texture2D(u_blurTex, base).g,
		texture2D(u_blurTex, clamp(base - caD, vec2(0.001), vec2(0.999))).b
	);

	// Spatially varying Liquid Frost transition:
	// Outer curved meniscus reveals crisp refracted environment; interior diffuses cleanly.
	float rimClarity = pow(edge, 1.35) * u_edgeSharpness + hoverBell * 0.14;
	float edgeMix = clamp(1.0 - rimClarity, 0.0, 1.0);
	vec3 col = mix(sharp, blur, edgeMix);

	// Brightness & Luminance-preserving vibrance
	col *= 1.0 + u_brightness;
	float lum = dot(col, vec3(0.299, 0.587, 0.114));
	float maxC = max(col.r, max(col.g, col.b));
	float minC = min(col.r, min(col.g, col.b));
	float chroma = maxC - minC;
	float vibScale = clamp(1.0 + u_sat * (1.0 - smoothstep(0.15, 0.65, chroma) * 0.45), 0.25, 1.45);
	col = mix(vec3(lum), col, vibScale);

	// Subtle neutral optical tint + spatially varying core readability veil
	// (keeps outer curved glass rim vividly transparent instead of washing it grey)
	col = mix(col, col * vec3(0.96, 0.985, 1.02), u_tint);
	float veilWeight = clamp(u_veilAlpha * (0.28 + 0.72 * coreMask), 0.0, 0.92);
	col = mix(col, u_veilColor, veilWeight);

	// Total-internal-reflection meniscus depth band right inside the outer curvature
	float tirDist = (inside - 3.2) / 2.2;
	float tirGroove = exp(-tirDist * tirDist) * edge;
	float lightBg = smoothstep(0.55, 0.90, lum);
	col *= 1.0 - tirGroove * mix(0.055, 0.085, lightBg);

	// Fresnel reflection
	float fres = pow(1.0 - abs(N.z), 3.6) * u_fresnel;

	// Multi-light Blinn-Phong specular (tracks pointer smoothly along curved top/cap glass)
	vec3 V = vec3(0.0, 0.0, 1.0);
	vec3 L1 = normalize(vec3(u_pointerX * 0.55 + 0.22, 0.76, 1.0));
	vec3 H1 = normalize(L1 + V);
	float sp1 = pow(max(dot(N, H1), 0.0), 84.0);
	vec3 L2 = normalize(vec3(-0.32, -0.52, 1.0));
	vec3 H2 = normalize(L2 + V);
	float sp2 = pow(max(dot(N, H2), 0.0), 56.0) * 0.22;
	vec3 L3 = normalize(vec3(0.08, 0.34, 1.0));
	float spB = pow(max(dot(N, L3), 0.0), 7.0) * 0.05;
	vec3 L4 = normalize(vec3(0.0, 0.92, 0.38));
	vec3 H4 = normalize(L4 + V);
	float sp4 = pow(max(dot(N, H4), 0.0), 120.0) * 0.48;
	float hoverSpecGain = 1.0 + hoverBell * 0.75;
	float totalSpec = (sp1 * (1.0 + hoverBell * 0.65) + sp2 + spB + sp4) * u_spec * hoverSpecGain;

	// Anisotropic curved meniscus rim highlight (accentuates top edge & rounded end caps)
	float borderWidth = 1.25;
	float innerStroke = smoothstep(-borderWidth - 0.9, -borderWidth, sdf)
	                  * (1.0 - smoothstep(-0.9, 0.0, sdf));
	float topBias = 0.5 + 0.5 * (-v_localPx.y / max(half_.y, 1.0));
	float capArc = abs(N.x) * 0.42 + max(-N.y, 0.0) * 0.65;
	innerStroke *= (0.24 + 0.48 * topBias + 0.36 * capArc);

	// Tight grazing Fresnel rim & subtle cursor-localized surface sheen (modulated cleanly for dark vs bright glass)
	float rim = pow(edge, 2.2) * u_edgeHL * mix(0.24, 0.08, lightBg);
	float innerGlow = (1.0 - smoothstep(0.0, 5.0, inside)) * u_edgeHL * mix(0.11, 0.04, lightBg);
	float topMeniscus = smoothstep(-0.8, 0.6, -v_localPx.y / max(half_.y, 1.0));
	float hoverSheen = hoverBell * (0.045 * topMeniscus + 0.085 * pow(edge, 1.25)) * mix(1.0, 0.42, lightBg);

	// Environment-like rim reflection
	float envRefl = (N.y * 0.5 + 0.5) * fres * mix(0.10, 0.03, lightBg);

	// Composite
	vec3 fin = col;
	fin += vec3(totalSpec * mix(1.0, 0.52, lightBg));
	fin += vec3(rim + innerGlow + hoverSheen);
	fin += vec3(innerStroke * u_edgeHL * mix(0.75, 0.38, lightBg) * (0.68 + hoverBell * 0.68));
	fin += vec3(envRefl);
	fin = mix(fin, vec3(1.0), clamp(fres * mix(0.16, 0.05, lightBg), 0.0, 0.28));

	// Hairline outer crystal definition on bright backgrounds so pure white glass retains crisp silhouette
	float outerEdgeHair = smoothstep(-1.1, -0.35, sdf) * (1.0 - smoothstep(-0.35, 0.35, sdf));
	fin = mix(fin, vec3(0.12, 0.16, 0.24), outerEdgeHair * lightBg * 0.14);

	gl_FragColor = vec4(clamp(fin, 0.0, 1.0), mask * u_alpha);
}`;
