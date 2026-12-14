$edge = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
if (-not (Test-Path $edge)) {
  Write-Output "ERROR: msedge.exe not found"
  exit 1
}

$shaderPath = "D:\LiquidTaskbar\src\graphics\liquidGlassShaders.ts"
$shaderSrc = Get-Content -Path $shaderPath -Raw

function ExtractShader([string]$name) {
  $m = [regex]::Match($shaderSrc, "export const $name = ``(.*?)``;", [System.Text.RegularExpressions.RegexOptions]::Singleline)
  if (-not $m.Success) { throw "Failed to extract $name" }
  return $m.Groups[1].Value
}

$vsQuad  = ExtractShader "VS_QUAD"
$fsBlit  = ExtractShader "FS_BLIT"
$fsBlur  = ExtractShader "FS_BLUR"
$vsGlass = ExtractShader "VS_GLASS"
$fsGlass = ExtractShader "FS_GLASS"

$tmpHtml = Join-Path $env:TEMP "stage6_shader_verify.html"
$html = @"
<!doctype html>
<html>
<body>
<canvas id="glc" width="900" height="60"></canvas>
<pre id="out"></pre>
<script>
const VS_QUAD  = $(ConvertTo-Json $vsQuad);
const FS_BLIT  = $(ConvertTo-Json $fsBlit);
const FS_BLUR  = $(ConvertTo-Json $fsBlur);
const VS_GLASS = $(ConvertTo-Json $vsGlass);
const FS_GLASS = $(ConvertTo-Json $fsGlass);

const canvas = document.getElementById("glc");
const gl = canvas.getContext("webgl", { alpha: true, premultipliedAlpha: false, preserveDrawingBuffer: true });
function mkShader(src, t) {
  const s = gl.createShader(t); gl.shaderSource(s, src); gl.compileShader(s);
  if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
  return s;
}
function mkProg(vs, fs) {
  const p = gl.createProgram();
  gl.attachShader(p, mkShader(vs, gl.VERTEX_SHADER));
  gl.attachShader(p, mkShader(fs, gl.FRAGMENT_SHADER));
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
  return p;
}

const blitP = mkProg(VS_QUAD, FS_BLIT);
const blurP = mkProg(VS_QUAD, FS_BLUR);
const glassP = mkProg(VS_GLASS, FS_GLASS);
const quadBuf = gl.createBuffer();
gl.bindBuffer(gl.ARRAY_BUFFER, quadBuf);
gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1,1,-1,-1,1,1,1]), gl.STATIC_DRAW);
const panelBuf = gl.createBuffer();
gl.bindBuffer(gl.ARRAY_BUFFER, panelBuf);
gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-0.5,-0.5,0.5,-0.5,-0.5,0.5,0.5,0.5]), gl.STATIC_DRAW);

function mkFBO(w,h){
  const t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D,t);
  gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,w,h,0,gl.RGBA,gl.UNSIGNED_BYTE,null);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR); gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
  const f = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER,f);
  gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,t,0);
  gl.bindFramebuffer(gl.FRAMEBUFFER,null);
  return {f,t,w,h};
}
function draw(p, b){
  const loc = gl.getAttribLocation(p, "a_pos");
  gl.bindBuffer(gl.ARRAY_BUFFER, b); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
  gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
}

const W = 900, H = 60, SW = 512, SH = 48;
const bgF = mkFBO(W,H), bA = mkFBO(W,H), bB = mkFBO(W,H);
const bgTex = gl.createTexture();

function renderPattern(mode) {
  const bytes = new Uint8Array(SW * SH * 4);
  for (let y = 0; y < SH; y++) {
    for (let x = 0; x < SW; x++) {
      let v = 255;
      if (mode === "vertical") v = (Math.floor((x / SW) * 900 / 12) % 2 === 0) ? 0 : 255;
      else v = (Math.floor((y / SH) * 60 / 6) % 2 === 0) ? 0 : 255;
      const i = (y * SW + x) * 4;
      bytes[i] = v; bytes[i+1] = v; bytes[i+2] = v; bytes[i+3] = 255;
    }
  }
  gl.bindTexture(gl.TEXTURE_2D, bgTex);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, SW, SH, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);

  gl.bindFramebuffer(gl.FRAMEBUFFER, bgF.f); gl.viewport(0,0,W,H);
  gl.useProgram(blitP); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, bgTex);
  gl.uniform1i(gl.getUniformLocation(blitP,"u_tex"), 0);
  gl.uniform2f(gl.getUniformLocation(blitP,"u_scale"), 1, 1);
  gl.uniform2f(gl.getUniformLocation(blitP,"u_offset"), 0, 0);
  draw(blitP, quadBuf);

  gl.bindFramebuffer(gl.FRAMEBUFFER, bA.f); gl.viewport(0,0,W,H);
  gl.bindTexture(gl.TEXTURE_2D, bgF.t); draw(blitP, quadBuf);
  gl.useProgram(blurP);
  gl.uniform1i(gl.getUniformLocation(blurP,"u_tex"), 0);
  for (let p = 0; p < 5; p++) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, bB.f); gl.bindTexture(gl.TEXTURE_2D, bA.t); gl.uniform2f(gl.getUniformLocation(blurP,"u_dir"), (0.42*2.5)/W, 0); draw(blurP, quadBuf);
    gl.bindFramebuffer(gl.FRAMEBUFFER, bA.f); gl.bindTexture(gl.TEXTURE_2D, bB.t); gl.uniform2f(gl.getUniformLocation(blurP,"u_dir"), 0, (0.42*2.5)/H); draw(blurP, quadBuf);
  }

  gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.viewport(0,0,W,H);
  gl.clearColor(0,0,0,0); gl.clear(gl.COLOR_BUFFER_BIT);
  gl.useProgram(glassP);
  gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, bgF.t); gl.uniform1i(gl.getUniformLocation(glassP,"u_bgTex"),0);
  gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, bA.t); gl.uniform1i(gl.getUniformLocation(glassP,"u_blurTex"),1);
  gl.uniform2f(gl.getUniformLocation(glassP,"u_res"), W, H);
  gl.uniform2f(gl.getUniformLocation(glassP,"u_center"), W*0.5, H*0.5);
  gl.uniform2f(gl.getUniformLocation(glassP,"u_size"), W, H);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_pad"), 0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_radius"), 30);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_refract"), 0.42);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_chroma"), 0.016);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_edgeHL"), 0.08);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_spec"), 0.14);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_fresnel"), 0.7);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_distort"), 0.005);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_alpha"), 1.0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_sat"), 0.22);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_tint"), 0.12);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_zRadius"), 16.2);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_brightness"), 0.0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_shadowAlpha"), 0.0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_shadowSpread"), 0.0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_shadowOffY"), 0.0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_bevelMode"), 0.0);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_centerPull"), 0.4);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_edgeSharpness"), 0.45);
  gl.uniform3f(gl.getUniformLocation(glassP,"u_veilColor"), 0.04, 0.05, 0.07);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_veilAlpha"), 0.29);
  gl.uniform1f(gl.getUniformLocation(glassP,"u_pointerX"), 0.0);
  draw(glassP, panelBuf);

  const px = new Uint8Array(W * H * 4);
  gl.readPixels(0, 0, W, H, gl.RGBA, gl.UNSIGNED_BYTE, px);
  return px;
}

function luma(px, x, y) {
  const i = ((H - 1 - y) * W + x) * 4;
  return 0.2126*px[i] + 0.7152*px[i+1] + 0.0722*px[i+2];
}
function bestShift(ref, cur, maxD) {
  let bd = 0, bc = -1e9;
  const n = ref.length;
  const mr = ref.reduce((a,b)=>a+b,0)/n, mc = cur.reduce((a,b)=>a+b,0)/n;
  for (let d = -maxD; d <= maxD; d++) {
    let num=0, da=0, db=0;
    for (let i = maxD; i < n - maxD; i++) {
      const a = ref[i]-mr, b = cur[i+d]-mc;
      num += a*b; da += a*a; db += b*b;
    }
    const c = num / (Math.sqrt(da*db) + 1e-9);
    if (c > bc) { bc = c; bd = d; }
  }
  return { d: bd, corr: Number(bc.toFixed(3)), cRef: Number((Math.max(...ref)-Math.min(...ref)).toFixed(1)), cOut: Number((Math.max(...cur)-Math.min(...cur)).toFixed(1)) };
}

const vp = renderPattern("vertical");
const hp = renderPattern("horizontal");

function xProf(px, x0, x1, y0, y1, refFn) {
  const out = [];
  for (let x = x0; x < x1; x++) {
    let s = 0;
    for (let y = y0; y < y1; y++) s += refFn ? refFn(x,y) : luma(px, x, y);
    out.push(s / (y1 - y0));
  }
  return out;
}
function yProf(px, x0, x1, y0, y1, refFn) {
  const out = [];
  for (let y = y0; y < y1; y++) {
    let s = 0;
    for (let x = x0; x < x1; x++) s += refFn ? refFn(x,y) : luma(px, x, y);
    out.push(s / (x1 - x0));
  }
  return out;
}

const vRefFn = (x,y) => (Math.floor(x / 12) % 2 === 0 ? 0 : 255);
const hRefFn = (x,y) => (Math.floor(y / 6) % 2 === 0 ? 0 : 255);

const out = {
  vertical: {
    center: bestShift(xProf(vp, 410, 490, 20, 40, vRefFn), xProf(vp, 410, 490, 20, 40, null), 12),
    leftCap: bestShift(xProf(vp, 8, 60, 20, 40, vRefFn), xProf(vp, 8, 60, 20, 40, null), 12),
    rightCap: bestShift(xProf(vp, 840, 892, 20, 40, vRefFn), xProf(vp, 840, 892, 20, 40, null), 12),
  },
  horizontal: {
    centerBand: bestShift(yProf(hp, 410, 490, 14, 46, hRefFn), yProf(hp, 410, 490, 14, 46, null), 6),
    topMeniscus: bestShift(yProf(hp, 410, 490, 0, 20, hRefFn), yProf(hp, 410, 490, 0, 20, null), 6),
    bottomMeniscus: bestShift(yProf(hp, 410, 490, 40, 60, hRefFn), yProf(hp, 410, 490, 40, 60, null), 6),
  }
};
document.getElementById("out").textContent = JSON.stringify(out, null, 2);
</script>
</body>
</html>
"@
Set-Content -Path $tmpHtml -Value $html -Encoding UTF8
$tmpProf = Join-Path $env:TEMP ("edge_s6_" + [guid]::NewGuid().ToString("N"))
$tmpOut = Join-Path $env:TEMP ("edge_s6_out_" + [guid]::NewGuid().ToString("N") + ".txt")
Start-Process $edge -ArgumentList @("--headless=new", "--user-data-dir=$tmpProf", "--enable-unsafe-swiftshader", "--no-first-run", "--dump-dom", ([System.Uri]$tmpHtml).AbsoluteUri) -Wait -NoNewWindow -RedirectStandardOutput $tmpOut
$out = Get-Content -Path $tmpOut -Raw -ErrorAction SilentlyContinue
Remove-Item $tmpHtml, $tmpOut -ErrorAction SilentlyContinue
Remove-Item $tmpProf -Recurse -Force -ErrorAction SilentlyContinue
$m = [regex]::Match($out, '<pre id="out">(.*?)</pre>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
if ($m.Success) { Write-Output $m.Groups[1].Value } else { Write-Output $out }
