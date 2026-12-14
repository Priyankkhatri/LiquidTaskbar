param(
    [int]$Iterations = 120
)

$edge = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
if (-not (Test-Path $edge)) {
    Write-Output "ERROR: msedge.exe not found"
    exit 1
}

$tmpHtml = Join-Path $env:TEMP "liquid_webgl_res_bench.html"
$html = @"
<!doctype html>
<html>
<body>
<canvas id="glc" width="900" height="60"></canvas>
<pre id="out"></pre>
<script>
const VS_QUAD = "attribute vec2 a_pos; varying vec2 v_uv; void main(){ v_uv = a_pos * 0.5 + 0.5; gl_Position = vec4(a_pos,0.0,1.0); }";
const FS_BLIT = "precision mediump float; uniform sampler2D u_tex; varying vec2 v_uv; void main(){ gl_FragColor = texture2D(u_tex, v_uv); }";
const FS_BLUR = "precision mediump float; uniform sampler2D u_tex; uniform vec2 u_dir; varying vec2 v_uv; void main(){ vec4 s = texture2D(u_tex, v_uv)*0.227027; s += texture2D(u_tex, v_uv+u_dir)*0.194594 + texture2D(u_tex, v_uv-u_dir)*0.194594; s += texture2D(u_tex, v_uv+u_dir*2.0)*0.121622 + texture2D(u_tex, v_uv-u_dir*2.0)*0.121622; s += texture2D(u_tex, v_uv+u_dir*3.0)*0.054054 + texture2D(u_tex, v_uv-u_dir*3.0)*0.054054; s += texture2D(u_tex, v_uv+u_dir*4.0)*0.016216 + texture2D(u_tex, v_uv-u_dir*4.0)*0.016216; gl_FragColor = s; }";
const VS_GLASS = "attribute vec2 a_pos; uniform vec2 u_res; varying vec2 v_localPx; varying vec2 v_screenUV; void main(){ v_localPx = a_pos * u_res; vec2 px = u_res * 0.5 + a_pos * u_res; v_screenUV = vec2(px.x / u_res.x, 1.0 - px.y / u_res.y); vec2 ndc = (px / u_res) * 2.0 - 1.0; ndc.y = -ndc.y; gl_Position = vec4(ndc, 0.0, 1.0); }";
const FS_GLASS = `precision highp float;
uniform sampler2D u_bgTex; uniform sampler2D u_blurTex; uniform vec2 u_size; uniform float u_radius; uniform vec2 u_res;
varying vec2 v_localPx; varying vec2 v_screenUV;
float rrSDF(vec2 p, vec2 b, float r){ vec2 q = abs(p)-b+vec2(r); return min(max(q.x,q.y),0.0)+length(max(q,vec2(0.0)))-r; }
float bevelHeight(float d, float zR){ if(d<=0.0) return 0.0; if(d>=zR) return zR; return sqrt(d*(2.0*zR-d)); }
void main(){
  vec2 half_ = u_size*0.5; float r = min(u_radius, min(half_.x, half_.y));
  float sdf = rrSDF(v_localPx, half_, r);
  if(sdf > 0.0){ gl_FragColor = vec4(0.0); return; }
  float inside = -sdf; float zR = 16.0; float e = 2.0;
  vec2 hGrad = vec2(bevelHeight(-rrSDF(v_localPx+vec2(e,0.0),half_,r),zR) - bevelHeight(-rrSDF(v_localPx-vec2(e,0.0),half_,r),zR),
                    bevelHeight(-rrSDF(v_localPx+vec2(0.0,e),half_,r),zR) - bevelHeight(-rrSDF(v_localPx-vec2(0.0,e),half_,r),zR)) / (2.0*e);
  vec3 N = normalize(vec3(-hGrad, 1.0));
  vec2 pxToUV = vec2(1.0, -1.0)/u_res;
  vec2 refr = hGrad * 0.6667 * 0.65 * 30.0 * pxToUV;
  float edge = smoothstep(half_.y * 0.42, 0.0, inside);
  vec2 caD = N.xy * 0.025 * 36.0 * (edge*0.8+0.2) * pxToUV;
  vec2 base = clamp(v_screenUV + refr, vec2(0.002), vec2(0.998));
  vec3 sCol = vec3(texture2D(u_bgTex, base+caD).r, texture2D(u_bgTex, base).g, texture2D(u_bgTex, base-caD).b);
  vec3 bCol = vec3(texture2D(u_blurTex, base+caD).r, texture2D(u_blurTex, base).g, texture2D(u_blurTex, base-caD).b);
  gl_FragColor = vec4(mix(sCol, bCol, clamp(1.0 - edge*0.45, 0.0, 1.0)), 1.0);
}`;

const canvas = document.getElementById('glc');
const gl = canvas.getContext('webgl', { alpha: true, preserveDrawingBuffer: true });
function mkShader(src, t){ const s = gl.createShader(t); gl.shaderSource(s, src); gl.compileShader(s); return s; }
function mkProg(vs, fs){ const p = gl.createProgram(); gl.attachShader(p, mkShader(vs, gl.VERTEX_SHADER)); gl.attachShader(p, mkShader(fs, gl.FRAGMENT_SHADER)); gl.linkProgram(p); return p; }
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
function stats(arr){
  const s = [...arr].sort((a,b)=>a-b);
  const avg = arr.reduce((a,b)=>a+b,0)/arr.length;
  return { avgUs: Number(avg.toFixed(1)), p95Us: Number(s[Math.min(s.length-1, Math.ceil(s.length*0.95)-1)].toFixed(1)), maxUs: Number(s[s.length-1].toFixed(1)) };
}

const W = 900, H = 60;
const bgF = mkFBO(W,H), bA = mkFBO(W,H), bB = mkFBO(W,H);
const bgTex = gl.createTexture();
const px1 = new Uint8Array(4);
const results = [];
for (const [rw, rh] of [[256,24],[512,48],[768,60]]) {
  const bytes = new Uint8Array(rw * rh * 4);
  for (let i=0;i<bytes.length;i+=4){ bytes[i]=i&255; bytes[i+1]=(i*3)&255; bytes[i+2]=(i*7)&255; bytes[i+3]=255; }
  const up = [], bl = [], sh = [], tot = [];
  for (let it = -10; it < $Iterations; it++) {
    const t0 = performance.now();
    gl.bindTexture(gl.TEXTURE_2D, bgTex);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, rw, rh, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.bindFramebuffer(gl.FRAMEBUFFER, bgF.f); gl.viewport(0,0,W,H);
    gl.useProgram(blitP); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, bgTex);
    draw(blitP, quadBuf);
    const t1 = performance.now();

    gl.bindFramebuffer(gl.FRAMEBUFFER, bA.f); gl.viewport(0,0,W,H);
    gl.useProgram(blitP); gl.bindTexture(gl.TEXTURE_2D, bgF.t); draw(blitP, quadBuf);
    gl.useProgram(blurP);
    for(let p=0;p<5;p++){
      gl.bindFramebuffer(gl.FRAMEBUFFER, bB.f); gl.bindTexture(gl.TEXTURE_2D, bA.t); gl.uniform2f(gl.getUniformLocation(blurP,"u_dir"), 1.05/W, 0); draw(blurP, quadBuf);
      gl.bindFramebuffer(gl.FRAMEBUFFER, bA.f); gl.bindTexture(gl.TEXTURE_2D, bB.t); gl.uniform2f(gl.getUniformLocation(blurP,"u_dir"), 0, 1.05/H); draw(blurP, quadBuf);
    }
    const t2 = performance.now();

    gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.viewport(0,0,W,H);
    gl.useProgram(glassP);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, bgF.t); gl.uniform1i(gl.getUniformLocation(glassP,"u_bgTex"),0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, bA.t); gl.uniform1i(gl.getUniformLocation(glassP,"u_blurTex"),1);
    gl.uniform2f(gl.getUniformLocation(glassP,"u_res"), W, H);
    gl.uniform2f(gl.getUniformLocation(glassP,"u_size"), W, H);
    gl.uniform1f(gl.getUniformLocation(glassP,"u_radius"), 30);
    draw(glassP, panelBuf);
    gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px1);
    const t3 = performance.now();

    if (it >= 0) {
      up.push((t1-t0)*1000); bl.push((t2-t1)*1000); sh.push((t3-t2)*1000); tot.push((t3-t0)*1000);
    }
  }
  results.push({ resolution: rw + "x" + rh, bytes: rw * rh * 4, upload: stats(up), blur5Pass: stats(bl), glassShaderFlushed: stats(sh), total: stats(tot) });
}
document.getElementById('out').textContent = JSON.stringify(results, null, 2);
</script>
</body>
</html>
"@
Set-Content -Path $tmpHtml -Value $html -Encoding UTF8
$tmpProf = Join-Path $env:TEMP ("edge_gl_" + [guid]::NewGuid().ToString("N"))
$tmpOut = Join-Path $env:TEMP ("edge_gl_out_" + [guid]::NewGuid().ToString("N") + ".txt")
Start-Process $edge -ArgumentList @("--headless=new", "--user-data-dir=$tmpProf", "--no-first-run", "--dump-dom", ([System.Uri]$tmpHtml).AbsoluteUri) -Wait -NoNewWindow -RedirectStandardOutput $tmpOut
$out = Get-Content -Path $tmpOut -Raw -ErrorAction SilentlyContinue
Remove-Item $tmpHtml, $tmpOut -ErrorAction SilentlyContinue
Remove-Item $tmpProf -Recurse -Force -ErrorAction SilentlyContinue
$m = [regex]::Match($out, '<pre id="out">(.*?)</pre>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
if ($m.Success) { Write-Output $m.Groups[1].Value } else { Write-Output $out }
