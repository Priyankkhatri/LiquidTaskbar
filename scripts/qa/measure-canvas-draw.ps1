param(
    [int]$Iterations = 120
)

$edge = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
if (-not (Test-Path $edge)) {
    Write-Output "ERROR: msedge.exe not found"
    exit 1
}

$tmpHtml = Join-Path $env:TEMP "liquid_canvas_bench.html"
$html = @"
<!doctype html>
<html>
<body>
<canvas id="main" width="900" height="60"></canvas>
<pre id="out"></pre>
<script>
const W = 256, H = 24, CW = 900, CH = 60;
const lut = new Int16Array(W * H);
for (let y = 0; y < H; y++) {
  for (let x = 0; x < W; x++) {
    const ny = (y - (H - 1) / 2) / ((H - 1) / 2);
    const nx = (x - (W - 1) / 2) / ((W - 1) / 2);
    const dx = Math.abs(nx) > 0.72 ? Math.round(-Math.sign(nx) * 5 * ((Math.abs(nx) - 0.72) / 0.28)) : 0;
    const dy = Math.abs(ny) > 0.65 ? Math.round(-Math.sign(ny) * 3 * ((Math.abs(ny) - 0.65) / 0.35)) : 0;
    const sx = Math.max(0, Math.min(W - 1, x + dx));
    const sy = Math.max(0, Math.min(H - 1, y + dy));
    lut[y * W + x] = sy * W + sx;
  }
}

const src = new Uint8ClampedArray(W * H * 4);
for (let i = 0; i < src.length; i += 4) {
  src[i] = (i * 7) & 255;
  src[i + 1] = (i * 13) & 255;
  src[i + 2] = (i * 23) & 255;
  src[i + 3] = 255;
}
const src32 = new Uint32Array(src.buffer);
const dst = new Uint8ClampedArray(W * H * 4);
const dst32 = new Uint32Array(dst.buffer);

const off = document.createElement('canvas');
off.width = W; off.height = H;
const offCtx = off.getContext('2d');

const main = document.getElementById('main');
const ctx = main.getContext('2d');

const lutTimes = [];
const drawTimes = [];
const totalTimes = [];

const N = $Iterations;
for (let it = -10; it < N; it++) {
  const t0 = performance.now();
  for (let i = 0; i < lut.length; i++) dst32[i] = src32[lut[i]];
  const t1 = performance.now();

  offCtx.putImageData(new ImageData(dst, W, H), 0, 0);

  ctx.save();
  ctx.clearRect(0, 0, CW, CH);
  ctx.globalAlpha = 1.0;
  ctx.fillStyle = "rgba(244, 247, 251, 0.85)";
  ctx.fillRect(0, 0, CW, CH);
  ctx.filter = "blur(14px) saturate(148%)";
  ctx.drawImage(off, -16, -5, CW + 32, CH + 10);

  const bands = [
    { h: 10, blur: 5.0, alpha: 0.30, bright: 1.03 },
    { h: 5, blur: 2.2, alpha: 0.46, bright: 1.08 }
  ];
  for (const b of bands) {
    const srcSlice = Math.max(3, Math.round((b.h / CH) * H));
    ctx.filter = "blur(" + b.blur + "px) saturate(155%) brightness(" + b.bright + ")";
    ctx.globalAlpha = b.alpha;
    ctx.drawImage(off, 0, 0, W, srcSlice, 0, 0, CW, b.h);
    ctx.drawImage(off, 0, Math.max(0, H - srcSlice), W, srcSlice, 0, CH - b.h, CW, b.h);
  }
  ctx.restore();
  // Sync 1px readback to force Chromium 2D canvas rasterization flush
  ctx.getImageData(0, 0, 1, 1);
  const t2 = performance.now();

  if (it >= 0) {
    lutTimes.push((t1 - t0) * 1000);
    drawTimes.push((t2 - t1) * 1000);
    totalTimes.push((t2 - t0) * 1000);
  }
}

function stats(arr) {
  const s = [...arr].sort((a, b) => a - b);
  const avg = arr.reduce((a, b) => a + b, 0) / arr.length;
  const p95 = s[Math.min(s.length - 1, Math.ceil(s.length * 0.95) - 1)];
  const max = s[s.length - 1];
  return { avgUs: Number(avg.toFixed(1)), p95Us: Number(p95.toFixed(1)), maxUs: Number(max.toFixed(1)) };
}

document.getElementById('out').textContent = JSON.stringify({
  iterations: N,
  lutRemap: stats(lutTimes),
  canvasDrawFlushed: stats(drawTimes),
  combined: stats(totalTimes)
});
</script>
</body>
</html>
"@
Set-Content -Path $tmpHtml -Value $html -Encoding UTF8

$tmpProfile = Join-Path $env:TEMP ("edge_prof_" + [guid]::NewGuid().ToString("N"))
$tmpOut = Join-Path $env:TEMP ("edge_out_" + [guid]::NewGuid().ToString("N") + ".txt")
$uri = ([System.Uri]$tmpHtml).AbsoluteUri
Start-Process $edge -ArgumentList @("--headless=new", "--user-data-dir=$tmpProfile", "--no-first-run", "--dump-dom", $uri) -Wait -NoNewWindow -RedirectStandardOutput $tmpOut
$out = Get-Content -Path $tmpOut -Raw -ErrorAction SilentlyContinue
Remove-Item $tmpHtml, $tmpOut -ErrorAction SilentlyContinue
Remove-Item $tmpProfile -Recurse -Force -ErrorAction SilentlyContinue
$m = [regex]::Match($out, '<pre id="out">(.*?)</pre>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
if ($m.Success) {
    Write-Output $m.Groups[1].Value
} else {
    Write-Output $out
}
