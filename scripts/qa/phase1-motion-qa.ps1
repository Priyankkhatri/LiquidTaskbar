$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) { throw "BLOCKED: Lock screen active." }

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class P1Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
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
$outDir = "D:\LiquidTaskbar\artifacts\phase1"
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

function Capture-Dock-Prod([string]$file, [P1Win+RECT]$dr, [int]$cdpPort) {
  # Refresh position in case drawer or width changed
  $rNow = New-Object P1Win+RECT; [void][P1Win]::GetWindowRect($script:dockHwnd, [ref]$rNow)
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  [System.IO.File]::WriteAllText($qaPhase, "freeze", [System.Text.Encoding]::ASCII)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 2000) {
    if ((Safe-Read $qaReady) -eq "frozen") { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 80
  [System.IO.File]::WriteAllText($qaPhase, "reveal", [System.Text.Encoding]::ASCII)
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 2000) {
    if ((Safe-Read $qaReady) -eq "revealed") { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 80
  Capture-Region $rNow.Left $rNow.Top ($rNow.Right - $rNow.Left) ($rNow.Bottom - $rNow.Top) $file
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 60
}

function Invoke-Cdp([int]$port, [string]$jsExpr) {
  $tabs = Invoke-RestMethod ("http://127.0.0.1:$port/json") -TimeoutSec 3
  $tab = $tabs | Where-Object { $_.type -eq "page" -and $_.url -notlike "*window=preview*" } | Select-Object -First 1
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
  return (($sb.ToString() | ConvertFrom-Json).result.result.value)
}

$summaryJs = @'
(() => {
  const s = window.__LIQUID_MOTION_QA__?.getState();
  if (!s) return null;
  const vals = Object.values(s.icons || {});
  const maxScale = vals.reduce((m, v) => Math.max(m, v.scale), 1);
  const minScale = vals.reduce((m, v) => Math.min(m, v.scale), 99);
  const minTy = vals.reduce((m, v) => Math.min(m, v.ty), 0);
  const maxTx = vals.reduce((m, v) => Math.max(m, Math.abs(v.tx)), 0);
  const dts = (s.recentDtMs || []).slice().sort((a, b) => a - b);
  const p50Dt = dts.length ? dts[Math.floor(dts.length / 2)] : 0;
  return JSON.stringify({
    profile: s.profile,
    reducedMotion: s.reducedMotion,
    running: s.running,
    steps: s.steps,
    hoverMix: s.hoverMix,
    hoverIntensity: s.hoverIntensity,
    maxScale: +maxScale.toFixed(4),
    minScale: +minScale.toFixed(4),
    minTy: +minTy.toFixed(2),
    maxTx: +maxTx.toFixed(2),
    p50DtMs: +p50Dt.toFixed(2),
    wraps: Array.from(document.querySelectorAll(".dock-item-wrapper")).map(el => Math.round(el.getBoundingClientRect().left * 10) / 10)
  });
})()
'@

function Start-DebugDock([int]$cdpPort) {
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=$cdpPort"
  $proc = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $hwnd = [IntPtr]::Zero
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 20000) {
    $hwnd = [P1Win]::FindDock([uint32]$proc.Id)
    if ($hwnd -ne [IntPtr]::Zero -and [P1Win]::IsWindowVisible($hwnd)) {
      try {
        $uia = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
        $btns = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
        if ($btns.Count -gt 5) { break }
      } catch {}
    }
    Start-Sleep -Milliseconds 180
  }
  Start-Sleep -Milliseconds 350
  return @{ proc = $proc; hwnd = $hwnd }
}

function Stop-DebugDock($proc, [IntPtr]$hwnd) {
  if ($hwnd -ne [IntPtr]::Zero) {
    [void][P1Win]::PostMessage($hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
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
$swV = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swV.ElapsedMilliseconds -lt 15000) {
  try { $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 1; if ($r.StatusCode -eq 200) { $vOk = $true; break } } catch {}
  Start-Sleep -Milliseconds 200
}
if (-not $vOk) { throw "Vite failed" }

try {
  $inst = Start-DebugDock 9241
  $app = $inst.proc; $script:dockHwnd = $inst.hwnd

  # Seed a simulated pre-Phase-1 stored theme (magnification 1.16, no motionProfile) and clear MOTION_MIGRATION_KEY, then restart cleanly
  Invoke-Cdp 9241 '(() => { const t = JSON.parse(localStorage.getItem("liquid_taskbar_theme_v7") || "{}"); delete t.motionProfile; t.magnification = 1.16; t.dockHeight = 60; t.cornerRadius = 30; localStorage.setItem("liquid_taskbar_theme_v7", JSON.stringify(t)); localStorage.removeItem("liquid_taskbar_migrated_motion_v1"); })()' | Out-Null
  Stop-DebugDock $app $script:dockHwnd
  $app = $null; $script:dockHwnd = [IntPtr]::Zero

  # Restart 1: verify legacy migration upgrades 1.16 + undefined -> expressive + 1.20 once!
  $inst = Start-DebugDock 9241
  $app = $inst.proc; $script:dockHwnd = $inst.hwnd
  $migTheme = Invoke-Cdp 9241 'localStorage.getItem("liquid_taskbar_theme_v7")' | ConvertFrom-Json
  Write-Output ("P1_LEGACY_MIGRATION: profile=$($migTheme.motionProfile) mag=$($migTheme.magnification) blur=$($migTheme.blurMode)")

  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true,"forceReducedMotion":null,"themePatch":{"dockEdge":"bottom","dockMode":"floating","presetName":"Clear Glass","dockHeight":60,"cornerRadius":30,"motionProfile":"expressive","magnification":1.20,"excludeFromCapture":true}}' 280
  $dr = New-Object P1Win+RECT; [void][P1Win]::GetWindowRect($script:dockHwnd, [ref]$dr)
  [void][P1Win]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 350
  $idleState = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json
  Capture-Dock-Prod "$outDir\after_expressive_idle.png" $dr 9241

  # Expressive hover
  $btnMid = Invoke-Cdp 9241 'JSON.stringify((() => { const b = document.querySelectorAll(".dock-icon-btn"); const i = Math.floor(b.length / 2); const r = b[i].getBoundingClientRect(); return { x: r.left + r.width/2, y: r.top + r.height/2, id: b[i].getAttribute("data-item-id") }; })())' | ConvertFrom-Json
  Invoke-Cdp 9241 'window.__LIQUID_MOTION_QA__?.reset()' | Out-Null
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 320
  $expState = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json
  Capture-Dock-Prod "$outDir\after_expressive_hover.png" $dr 9241

  # Rapid sweep + abrupt reversal + pointer exit settle
  for ($s = 0; $s -le 6; $s++) { [void][P1Win]::SetCursorPos($dr.Left + 130 + ($s * 44), $dr.Top + 32); Start-Sleep -Milliseconds 16 }
  $revMid = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json
  for ($s = 6; $s -ge 0; $s--) { [void][P1Win]::SetCursorPos($dr.Left + 130 + ($s * 44), $dr.Top + 32); Start-Sleep -Milliseconds 16 }
  [void][P1Win]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 420
  $exitState = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json

  # Launch click compression + bounce
  Invoke-Cdp 9241 "window.__LIQUID_MOTION_QA__?.triggerLaunch('$($btnMid.id)', 'launch')" | Out-Null
  Start-Sleep -Milliseconds 38
  $compSample = Invoke-Cdp 9241 "JSON.stringify(window.__LIQUID_MOTION_QA__?.getState()?.icons['$($btnMid.id)'])" | ConvertFrom-Json
  Start-Sleep -Milliseconds 85
  $bounceSample = Invoke-Cdp 9241 "JSON.stringify(window.__LIQUID_MOTION_QA__?.getState()?.icons['$($btnMid.id)'])" | ConvertFrom-Json
  Start-Sleep -Milliseconds 500
  $launchEnd = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json

  # Balanced profile
  Send-Cmd '{"themePatch":{"motionProfile":"balanced","magnification":1.14}}' 150
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 300
  $balState = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json
  Capture-Dock-Prod "$outDir\after_balanced_hover.png" $dr 9241

  # Subtle profile + persistence across restart
  Send-Cmd '{"themePatch":{"motionProfile":"subtle","magnification":1.08}}' 150
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 300
  $subState = Invoke-Cdp 9241 $summaryJs | ConvertFrom-Json
  Capture-Dock-Prod "$outDir\after_subtle_hover.png" $dr 9241

  [void][P1Win]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 150
  Stop-DebugDock $app $script:dockHwnd
  $app = $null; $script:dockHwnd = [IntPtr]::Zero

  # Restart 2: confirm subtle persisted across restart (one-time migration did not clobber explicit choice)
  $inst2 = Start-DebugDock 9242
  $app = $inst2.proc; $script:dockHwnd = $inst2.hwnd
  $persisted = Invoke-Cdp 9242 'JSON.parse(localStorage.getItem("liquid_taskbar_theme_v7") || "{}").motionProfile'

  # Reduced motion verification
  Send-Cmd '{"themePatch":{"motionProfile":"expressive","magnification":1.20},"forceReducedMotion":true}' 220
  $dr = New-Object P1Win+RECT; [void][P1Win]::GetWindowRect($script:dockHwnd, [ref]$dr)
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 280
  $rmState = Invoke-Cdp 9242 $summaryJs | ConvertFrom-Json

  # Disable reduced motion override, test dark/bright/colorful polarity + 60Hz drag + Canvas fallback
  Send-Cmd '{"forceReducedMotion":null,"forceShowDock":true}' 180
  $script:bgPat = "dark"; $script:dragOffset = 0
  $bgForm = New-Object System.Windows.Forms.Form
  $bgForm.FormBorderStyle = "None"; $bgForm.StartPosition = "Manual"
  $bgForm.Bounds = New-Object System.Drawing.Rectangle 0, 0, 1920, 1080
  $bgForm.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    switch ($script:bgPat) {
      "dark" { $g.Clear([System.Drawing.Color]::FromArgb(16, 18, 24)) }
      "bright" { $g.Clear([System.Drawing.Color]::FromArgb(245, 247, 250)) }
      "colorful" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush (New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Point 1920,0), ([System.Drawing.Color]::FromArgb(235,64,96)), ([System.Drawing.Color]::FromArgb(52,152,235))
        $g.FillRectangle($br, 0, 0, 1920, 1080)
        $br.Dispose()
      }
    }
    if ($script:dragOffset -gt 0) {
      $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(250, 190, 60))
      $g.FillRectangle($b, 350 + $script:dragOffset, 880, 180, 200)
      $b.Dispose()
    }
  })
  $bgForm.Show()
  [void][P1Win]::SetWindowPos($bgForm.Handle, $script:dockHwnd, 0, 0, 1920, 1080, 0x0010)
  Start-Sleep -Milliseconds 320
  $darkLight = Invoke-Cdp 9242 'document.querySelector(".liquid-dock")?.classList.contains("is-light-backdrop")'
  Capture-Dock-Prod "$outDir\after_dark_bg.png" $dr 9242

  $script:bgPat = "bright"; $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 320
  $brightLight = Invoke-Cdp 9242 'document.querySelector(".liquid-dock")?.classList.contains("is-light-backdrop")'
  Capture-Dock-Prod "$outDir\after_bright_bg.png" $dr 9242

  $script:bgPat = "colorful"; $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 320
  Capture-Dock-Prod "$outDir\after_colorful_bg.png" $dr 9242

  # 60Hz backdrop drag while hovered
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x - 10, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 40
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Invoke-Cdp 9242 'window.__LIQUID_BACKDROP_PERF__?.reset()' | Out-Null
  $swDrag = [System.Diagnostics.Stopwatch]::StartNew()
  for ($f = 1; $f -le 120; $f++) {
    $script:dragOffset = ($f * 6) % 900
    $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 15
  }
  $dragMs = $swDrag.ElapsedMilliseconds
  $dragStats = Invoke-Cdp 9242 'JSON.stringify({ perf: window.__LIQUID_BACKDROP_PERF__?.snapshot(), wgl: window.__LIQUID_WEBGL_QA__?.getState() })' | ConvertFrom-Json
  $bgForm.Close(); $bgForm.Dispose(); $bgForm = $null

  # Canvas fallback check
  Send-Cmd '{"mode":"canvas"}' 240
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x - 12, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 35
  [void][P1Win]::SetCursorPos($dr.Left + [int]$btnMid.x, $dr.Top + [int]$btnMid.y)
  Start-Sleep -Milliseconds 280
  $canvasHover = Invoke-Cdp 9242 $summaryJs | ConvertFrom-Json
  Send-Cmd '{"mode":"webgl","forceShowDock":null}' 180

  $maxWrapDx = 0.0
  for ($k = 0; $k -lt [Math]::Min($idleState.wraps.Count, $expState.wraps.Count); $k++) {
    $d = [Math]::Abs($idleState.wraps[$k] - $expState.wraps[$k])
    if ($d -gt $maxWrapDx) { $maxWrapDx = $d }
  }

  Write-Output ("P1_EXPRESSIVE: scale=$($expState.maxScale) minTy=$($expState.minTy) maxTx=$($expState.maxTx) hoverMix=$($expState.hoverMix) hoverIntensity=$($expState.hoverIntensity) p50Dt=$($expState.p50DtMs) steps=$($expState.steps) maxWrapDx=$maxWrapDx revMidMaxScale=$($revMid.maxScale)")
  Write-Output ("P1_EXIT_SETTLED: maxScale=$($exitState.maxScale) minTy=$($exitState.minTy) maxTx=$($exitState.maxTx) running=$($exitState.running) hoverMix=$($exitState.hoverMix)")
  Write-Output ("P1_LAUNCH_BOUNCE: compScale=$($compSample.scale) compTy=$($compSample.ty) bounceScale=$($bounceSample.scale) bounceTy=$($bounceSample.ty) endScale=$($launchEnd.maxScale) endTy=$($launchEnd.minTy) endRunning=$($launchEnd.running)")
  Write-Output ("P1_BALANCED: scale=$($balState.maxScale) minTy=$($balState.minTy) maxTx=$($balState.maxTx)")
  Write-Output ("P1_SUBTLE: scale=$($subState.maxScale) minTy=$($subState.minTy) maxTx=$($subState.maxTx) persisted=$persisted")
  Write-Output ("P1_REDUCED_MOTION: reduced=$($rmState.reducedMotion) scale=$($rmState.maxScale) minTy=$($rmState.minTy) maxTx=$($rmState.maxTx) intensity=$($rmState.hoverIntensity)")
  Write-Output ("P1_BACKDROP_DRAG: darkLight=$darkLight brightLight=$brightLight ticks=$($dragStats.perf.ticks) changed=$($dragStats.perf.changedFrames) dragHz=$([Math]::Round(($dragStats.perf.ticks / ($dragMs / 1000.0)),1)) activeCtx=$($dragStats.wgl.activeContexts) fbo=$($dragStats.wgl.fboW)x$($dragStats.wgl.fboH) gpuUs=$($dragStats.wgl.lastGpuElapsedUs) pendingQ=$($dragStats.wgl.pendingQueries)")
  Write-Output ("P1_CANVAS_FALLBACK: scale=$($canvasHover.maxScale) minTy=$($canvasHover.minTy) maxTx=$($canvasHover.maxTx)")
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  if ($bgForm) { try { $bgForm.Close(); $bgForm.Dispose() } catch {} }
  [void][P1Win]::SetCursorPos(960, 400)
  Stop-DebugDock $app $script:dockHwnd
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 300
}
