param(
  [ValidateSet("before", "after")]
  [string]$Tag = "before"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) { throw "BLOCKED: Lock screen active." }

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class P2Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr ins, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  public static IntPtr FindDock(uint pid) {
    IntPtr f = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var s = new StringBuilder(128); GetWindowText(h, s, 128);
        RECT r; GetWindowRect(h, out r);
        if (s.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 240 && (r.Bottom - r.Top) >= 36) { f = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return f;
  }
}
"@

$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaPhase = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaRaw = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path"
$outDir = "D:\LiquidTaskbar\artifacts\phase2\$Tag"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"

function Safe-Read([string]$path) {
  try {
    if ([System.IO.File]::Exists($path)) { return [System.IO.File]::ReadAllText($path).Trim() }
  } catch {}
  return ""
}

function Send-Cmd([string]$j, [int]$ms = 180) {
  [System.IO.File]::WriteAllText($qaCmd, $j, [System.Text.Encoding]::ASCII)
  if ($ms -gt 0) { Start-Sleep -Milliseconds $ms }
}

function Capture-Region([int]$x, [int]$y, [int]$w, [int]$h, [string]$file) {
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function Capture-Dock-Prod([string]$file, [string]$rawFile) {
  $rNow = New-Object P2Win+RECT; [void][P2Win]::GetWindowRect($script:dockHwnd, [ref]$rNow)
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  if ($rawFile) { [System.IO.File]::WriteAllText($qaRaw, $rawFile, [System.Text.Encoding]::ASCII) }
  [System.IO.File]::WriteAllText($qaPhase, "freeze", [System.Text.Encoding]::ASCII)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 2500) {
    if ((Safe-Read $qaReady) -eq "frozen") { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 80
  [System.IO.File]::WriteAllText($qaPhase, "reveal", [System.Text.Encoding]::ASCII)
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 2500) {
    if ((Safe-Read $qaReady) -eq "revealed") { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 90
  Capture-Region ($rNow.Left - 8) ($rNow.Top - 6) (($rNow.Right - $rNow.Left) + 16) (($rNow.Bottom - $rNow.Top) + 12) $file
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 60
}

function Invoke-Cdp([int]$port, [string]$jsExpr) {
  $tabs = Invoke-RestMethod ("http://127.0.0.1:$port/json") -TimeoutSec 3
  $tab = $tabs | Where-Object { $_.type -eq "page" -and $_.url -notlike "*window=preview*" } | Select-Object -First 1
  if (-not $tab) { throw "No CDP page tab on port $port" }
  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  [void]$ws.ConnectAsync([Uri]$tab.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait(3000)
  $payload = '{"id":1,"method":"Runtime.evaluate","params":{"expression":' + ($jsExpr | ConvertTo-Json) + ',"returnByValue":true}}'
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
  [void]$ws.SendAsync((New-Object System.ArraySegment[byte](,$bytes)), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None).Wait(3000)
  $buf = New-Object byte[] 65536
  $sb = New-Object System.Text.StringBuilder
  do {
    $res = $ws.ReceiveAsync((New-Object System.ArraySegment[byte](,$buf)), [Threading.CancellationToken]::None).Result
    [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buf, 0, $res.Count))
  } while (-not $res.EndOfMessage)
  $ws.Dispose()
  $parsed = $sb.ToString() | ConvertFrom-Json
  if ($parsed.result.exceptionDetails) {
    throw "CDP JS error: $($parsed.result.exceptionDetails | ConvertTo-Json -Compress)"
  }
  return $parsed.result.result.value
}

function Start-DebugDock([int]$cdpPort) {
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=$cdpPort"
  $proc = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $hwnd = [IntPtr]::Zero
  $ready = $false
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 25000) {
    if ($hwnd -eq [IntPtr]::Zero) {
      $hwnd = [P2Win]::FindDock([uint32]$proc.Id)
    }
    if ($hwnd -ne [IntPtr]::Zero -and [P2Win]::IsWindowVisible($hwnd)) {
      try {
        $probe = Invoke-Cdp $cdpPort 'JSON.stringify({ dock: !!document.querySelector(".liquid-dock"), wgl: (window.__LIQUID_WEBGL_QA__?.getState()?.fboW || 0) > 0, btns: document.querySelectorAll(".dock-icon-btn").length })' | ConvertFrom-Json
        if ($probe.dock -and $probe.wgl -and $probe.btns -ge 1) {
          $ready = $true
          break
        }
      } catch {}
    }
    Start-Sleep -Milliseconds 250
  }
  if (-not $ready) { throw "Timed out waiting for React + WebGL + dock icons on port $cdpPort (hwnd=$hwnd)" }
  Start-Sleep -Milliseconds 350
  return @{ proc = $proc; hwnd = $hwnd }
}

function Stop-DebugDock($proc, [IntPtr]$hwnd) {
  if ($hwnd -ne [IntPtr]::Zero) {
    [void][P2Win]::PostMessage($hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    if ($proc) { [void]$proc.WaitForExit(5000) }
  }
  if ($proc -and -not $proc.HasExited) {
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
  }
}

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$vite = Start-Process "cmd.exe" -ArgumentList "/c","npm run dev" -WorkingDirectory "D:\LiquidTaskbar" -WindowStyle Hidden -PassThru
$app = $null; $script:dockHwnd = [IntPtr]::Zero; $bgForm = $null
$sample1 = $null; $sample2 = $null

$swV = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swV.ElapsedMilliseconds -lt 20000) {
  try {
    $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 2
    if ($r.StatusCode -eq 200) {
      # Warm up Vite transform pipeline before WebView2 navigates
      try { Invoke-WebRequest "http://localhost:1420/src/main.tsx" -UseBasicParsing -TimeoutSec 5 | Out-Null } catch {}
      $vOk = $true; break
    }
  } catch {}
  Start-Sleep -Milliseconds 250
}
if (-not $vOk) { throw "Vite failed" }

try {
  # Launch two lightweight taskbar apps so dock always has real icons to hover & measure
  $sample1 = Start-Process "notepad.exe" -PassThru
  $sample2 = Start-Process "cmd.exe" -ArgumentList "/k","title QA Window" -PassThru
  Start-Sleep -Milliseconds 500

  $inst = Start-DebugDock 9245
  $app = $inst.proc; $script:dockHwnd = $inst.hwnd

  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true,"forceReducedMotion":null,"themePatch":{"dockEdge":"bottom","dockMode":"floating","presetName":"Clear Glass","dockHeight":60,"cornerRadius":30,"blurMode":"acrylic","motionProfile":"expressive","magnification":1.20,"glassOpacity":0.02,"refractionStrength":6,"excludeFromCapture":true}}' 350

  [void][P2Win]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 350

  # Scenario 11 & 7: Normal desktop wallpaper (idle glass)
  Capture-Dock-Prod "$outDir\07_desktop_idle.png" "$outDir\07_desktop_raw.png"

  # Background form covering full 1920x1080 behind dock
  $script:bgPat = "black"; $script:dragX = -1
  $bgForm = New-Object System.Windows.Forms.Form
  $bgForm.FormBorderStyle = "None"; $bgForm.StartPosition = "Manual"; $bgForm.ShowInTaskbar = $false
  $bgForm.Bounds = New-Object System.Drawing.Rectangle 0, 0, 1920, 1080
  $bgForm.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    switch ($script:bgPat) {
      "black" { $g.Clear([System.Drawing.Color]::Black) }
      "white" { $g.Clear([System.Drawing.Color]::White) }
      "dark_color" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(420,960)), ([System.Drawing.Point]::new(1500,1080)), ([System.Drawing.Color]::FromArgb(14,26,64)), ([System.Drawing.Color]::FromArgb(88,20,58))
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
      "bright_color" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(420,960)), ([System.Drawing.Point]::new(1500,1080)), ([System.Drawing.Color]::FromArgb(255,146,122)), ([System.Drawing.Color]::FromArgb(118,224,255))
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
      "checker" {
        $g.Clear([System.Drawing.Color]::FromArgb(18, 22, 30))
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(245, 248, 252))
        for ($row = 0; $row -lt 10; $row++) { for ($col = 0; $col -lt 64; $col++) { if ((($row + $col) % 2) -eq 0) { $g.FillRectangle($b, 460 + $col*16, 940 + $row*16, 16, 16) } } }
        $b.Dispose()
      }
      "fine_text" {
        $g.Clear([System.Drawing.Color]::FromArgb(24, 28, 36))
        $f = New-Object System.Drawing.Font "Segoe UI", 12, ([System.Drawing.FontStyle]::Bold)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(240, 244, 250))
        for ($yy = 965; $yy -lt 1075; $yy += 18) { $g.DrawString("LIQUID FROST OPTICAL TRANSMISSION CHECK 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ", $f, $b, 500, $yy) }
        $f.Dispose(); $b.Dispose()
      }
    }
    if ($script:dragX -ge 0) {
      $b1 = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 196, 54))
      $b2 = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(32, 212, 168))
      $g.FillRectangle($b1, 420 + $script:dragX, 930, 140, 150)
      $g.FillRectangle($b2, 1180 - [int]($script:dragX * 0.5), 930, 140, 150)
      $b1.Dispose(); $b2.Dispose()
    }
  })
  $bgForm.Show()
  [void][P2Win]::SetWindowPos($bgForm.Handle, $script:dockHwnd, 0, 0, 1920, 1080, 0x0010)

  $scenarios = @(
    @{ pat = "black";        file = "01_pure_black.png";       raw = "01_pure_black_raw.png" },
    @{ pat = "white";        file = "02_pure_white.png";       raw = "02_pure_white_raw.png" },
    @{ pat = "dark_color";   file = "03_dark_colorful.png";    raw = "03_dark_colorful_raw.png" },
    @{ pat = "bright_color"; file = "04_bright_colorful.png";  raw = "04_bright_colorful_raw.png" },
    @{ pat = "checker";      file = "05_checkerboard.png";     raw = "05_checkerboard_raw.png" },
    @{ pat = "fine_text";    file = "06_fine_text.png";        raw = "06_fine_text_raw.png" }
  )
  $polarityLog = @()
  foreach ($sc in $scenarios) {
    $script:bgPat = $sc.pat
    $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    [void][P2Win]::SetWindowPos($bgForm.Handle, $script:dockHwnd, 0, 0, 1920, 1080, 0x0010)
    Start-Sleep -Milliseconds 320
    $isLight = Invoke-Cdp 9245 'document.querySelector(".liquid-dock")?.classList.contains("is-light-backdrop")'
    $polarityLog += "$($sc.pat)=$isLight"
    Capture-Dock-Prod "$outDir\$($sc.file)" "$outDir\$($sc.raw)"
  }

  # Pointer hover scenarios on dark_color
  $script:bgPat = "dark_color"
  $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
  [void][P2Win]::SetWindowPos($bgForm.Handle, $script:dockHwnd, 0, 0, 1920, 1080, 0x0010)
  Start-Sleep -Milliseconds 250

  $dr = New-Object P2Win+RECT; [void][P2Win]::GetWindowRect($script:dockHwnd, [ref]$dr)
  $btnMid = Invoke-Cdp 9245 'JSON.stringify((() => { const b = document.querySelectorAll(".dock-icon-btn"); const i = Math.floor(b.length / 2); const r = b[i].getBoundingClientRect(); return { x: r.left + r.width/2, y: r.top + r.height/2 }; })())' | ConvertFrom-Json

  # Expressive hover
  Send-Cmd '{"themePatch":{"motionProfile":"expressive","magnification":1.20}}' 150
  [void][P2Win]::SetCursorPos($dr.Left + [int]$btnMid.x - 8, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 30
  [void][P2Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 320
  Capture-Dock-Prod "$outDir\08_hover_expressive.png" $null

  # Balanced hover
  Send-Cmd '{"themePatch":{"motionProfile":"balanced","magnification":1.14}}' 180
  Start-Sleep -Milliseconds 240
  Capture-Dock-Prod "$outDir\09_hover_balanced.png" $null

  # Subtle hover
  Send-Cmd '{"themePatch":{"motionProfile":"subtle","magnification":1.08}}' 180
  Start-Sleep -Milliseconds 240
  Capture-Dock-Prod "$outDir\10_hover_subtle.png" $null

  # Pointer moving across the dock (right tray side sweep under Expressive)
  Send-Cmd '{"themePatch":{"motionProfile":"expressive","magnification":1.20}}' 150
  for ($s = 0; $s -le 12; $s++) {
    [void][P2Win]::SetCursorPos($dr.Left + 80 + ($s * 42), $dr.Top + 26)
    Start-Sleep -Milliseconds 18
  }
  Capture-Dock-Prod "$outDir\12_pointer_sweep_right.png" $null

  # Reset cursor & measure 60Hz drag telemetry + GPU timer queries
  [void][P2Win]::SetCursorPos(960, 400)
  Invoke-Cdp 9245 'window.__LIQUID_BACKDROP_PERF__?.reset()' | Out-Null
  $swDrag = [System.Diagnostics.Stopwatch]::StartNew()
  for ($f = 1; $f -le 120; $f++) {
    $script:dragX = ($f * 5) % 600
    $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 15
  }
  $dragMs = $swDrag.ElapsedMilliseconds
  $script:dragX = -1
  $bgForm.Close(); $bgForm.Dispose(); $bgForm = $null

  $perf = Invoke-Cdp 9245 'JSON.stringify({ perf: window.__LIQUID_BACKDROP_PERF__?.snapshot(), wgl: window.__LIQUID_WEBGL_QA__?.getState() })' | ConvertFrom-Json
  $lastMetrics = Get-Content "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json" -Raw -ErrorAction SilentlyContinue

  # Blur modes snapshot (none vs blur) over desktop
  Send-Cmd '{"blurModeOverride":"none"}' 240
  Capture-Dock-Prod "$outDir\mode_none.png" $null
  Send-Cmd '{"blurModeOverride":"blur"}' 240
  Capture-Dock-Prod "$outDir\mode_blur.png" $null
  Send-Cmd '{"blurModeOverride":null,"forceShowDock":null,"themePatch":{"motionProfile":"expressive","magnification":1.20,"blurMode":"acrylic","refractionStrength":6,"glassOpacity":0.02}}' 200

  Write-Output ("P2_${Tag}_POLARITY: $($polarityLog -join ' ')")
  Write-Output ("P2_${Tag}_DRAG: ticks=$($perf.perf.ticks) changed=$($perf.perf.changedFrames) skips=$($perf.perf.inFlightSkips) dragHz=$([Math]::Round(($perf.perf.ticks / ($dragMs / 1000.0)),1)) activeCtx=$($perf.wgl.activeContexts) creations=$($perf.wgl.creations) disposals=$($perf.wgl.disposals) fbo=$($perf.wgl.fboW)x$($perf.wgl.fboH) gpuUs=$($perf.wgl.lastGpuElapsedUs) pendingQ=$($perf.wgl.pendingQueries)")
  Write-Output ("P2_${Tag}_METRICS: $lastMetrics")
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  if ($bgForm) { try { $bgForm.Close(); $bgForm.Dispose() } catch {} }
  [void][P2Win]::SetCursorPos(960, 400)
  Stop-DebugDock $app $script:dockHwnd
  if ($sample1 -and -not $sample1.HasExited) { Stop-Process -Id $sample1.Id -Force -ErrorAction SilentlyContinue }
  if ($sample2 -and -not $sample2.HasExited) { cmd /c "taskkill /PID $($sample2.Id) /T /F" 2>$null | Out-Null }
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 300
}
