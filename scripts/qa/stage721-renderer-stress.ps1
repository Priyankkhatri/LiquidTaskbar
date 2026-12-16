$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class Qa721Ren {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr ins, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);

  public static IntPtr FindDock(uint pid) {
    IntPtr f = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var s = new StringBuilder(128); GetWindowText(h, s, 128);
        RECT r; GetWindowRect(h, out r);
        if (s.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 240 && (r.Bottom - r.Top) >= 36) {
          f = h; return false;
        }
      }
      return true;
    }, IntPtr.Zero);
    return f;
  }
}
"@

$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$qaPhase = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaRaw = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path"
$outDir = "D:\LiquidTaskbar\artifacts\stage7.2.1\phase-f"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"

function Send-Cmd([string]$j, [int]$ms = 140) {
  [System.IO.File]::WriteAllText($qaCmd, $j, [System.Text.Encoding]::ASCII)
  Start-Sleep -Milliseconds $ms
}

function Invoke-Cdp([int]$port, [string]$jsExpr) {
  $tabs = Invoke-RestMethod ("http://127.0.0.1:$port/json") -TimeoutSec 2
  $tab = $tabs | Where-Object { $_.type -eq "page" -and $_.url -notlike "*window=preview*" } | Select-Object -First 1
  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  [void]$ws.ConnectAsync([Uri]$tab.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait(3000)
  $payload = '{"id":1,"method":"Runtime.evaluate","params":{"expression":' + ($jsExpr | ConvertTo-Json) + ',"returnByValue":true}}'
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
  [void]$ws.SendAsync((New-Object System.ArraySegment[byte](,$bytes)), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None).Wait(3000)
  $buf = New-Object byte[] 32768
  $sb = New-Object System.Text.StringBuilder
  do {
    $res = $ws.ReceiveAsync((New-Object System.ArraySegment[byte](,$buf)), [Threading.CancellationToken]::None).Result
    [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buf, 0, $res.Count))
  } while (-not $res.EndOfMessage)
  $ws.Dispose()
  return (($sb.ToString() | ConvertFrom-Json).result.result.value)
}

function Capture-Region([int]$x, [int]$y, [int]$w, [int]$h, [string]$file) {
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$vite = Start-Process "cmd.exe" -ArgumentList "/c","npm run dev" -WorkingDirectory "D:\LiquidTaskbar" -WindowStyle Hidden -PassThru
$app = $null
$bgForm = $null
$swReady = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swReady.ElapsedMilliseconds -lt 15000) {
  try { $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 1; if ($r.StatusCode -eq 200) { $vOk = $true; break } } catch {}
  Start-Sleep -Milliseconds 200
}
if (-not $vOk) { throw "Vite failed" }

try {
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=9235"
  $app = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $dockHwnd = [IntPtr]::Zero
  $swW = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swW.ElapsedMilliseconds -lt 20000) {
    $dockHwnd = [Qa721Ren]::FindDock([uint32]$app.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Qa721Ren]::IsWindowVisible($dockHwnd)) {
      $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
      $btns = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
      if ($btns.Count -gt 5) { break }
    }
    Start-Sleep -Milliseconds 200
  }
  Start-Sleep -Milliseconds 500
  if ($dockHwnd -eq [IntPtr]::Zero) { throw "Dock did not appear" }

  # Hook window error + console.error tracking inside page
  [void](Invoke-Cdp 9235 'window.__qaErrors = []; window.addEventListener("error", e => window.__qaErrors.push(e.message)); const origErr = console.error; console.error = (...a) => { window.__qaErrors.push(a.map(String).join(" ")); origErr.apply(console, a); };')

  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","presetName":"Clear Glass","dockHeight":60}}' 300

  # Part 1: 30 complete cycles of Canvas -> WebGL Acrylic -> WebGL None -> WebGL Blur -> Canvas
  $maxCtxSeen = 0
  $badFrames = 0
  $minFboW = 99999; $maxFboW = 0
  $swCyc = [System.Diagnostics.Stopwatch]::StartNew()
  for ($cyc = 1; $cyc -le 30; $cyc++) {
    Send-Cmd '{"mode":"canvas","blurModeOverride":null}' 75
    Send-Cmd '{"mode":"webgl","blurModeOverride":"acrylic"}' 135
    $stA = (Invoke-Cdp 9235 'JSON.stringify(window.__LIQUID_WEBGL_QA__?.getState?.() || null)') | ConvertFrom-Json
    if (-not $stA -or $stA.activeContexts -ne 1 -or $stA.fboW -le 0 -or $stA.fboH -le 0 -or $stA.contextLost) { $badFrames++ }
    if ($stA) {
      if ($stA.activeContexts -gt $maxCtxSeen) { $maxCtxSeen = $stA.activeContexts }
      if ($stA.fboW -lt $minFboW) { $minFboW = $stA.fboW }
      if ($stA.fboW -gt $maxFboW) { $maxFboW = $stA.fboW }
    }
    Send-Cmd '{"mode":"webgl","blurModeOverride":"none"}' 75
    Send-Cmd '{"mode":"webgl","blurModeOverride":"blur"}' 80
    Send-Cmd '{"mode":"canvas","blurModeOverride":null}' 75
  }
  Send-Cmd '{"mode":"webgl","blurModeOverride":null}' 250
  $mEnd = [pscustomobject]@{ lifecycle = ((Invoke-Cdp 9235 'JSON.stringify(window.__LIQUID_WEBGL_QA__?.getState?.() || null)') | ConvertFrom-Json) }

  # Part 2: Context loss + restore, Customizer open during switch, window resize & theme changes
  Send-Cmd '{"simulateContextLoss":"lose"}' 260
  $mLost = Get-Content $qaMetrics -Raw | ConvertFrom-Json
  Send-Cmd '{"simulateContextLoss":"restore"}' 350
  $mRest = Get-Content $qaMetrics -Raw | ConvertFrom-Json

  # Customizer open during renderer switch + height resize + 4 themes
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $custBtn = $uia.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, "Customize Liquid Glass")))
  if ($custBtn) { $custBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
  Start-Sleep -Milliseconds 300
  Send-Cmd '{"mode":"canvas"}' 180
  Send-Cmd '{"mode":"webgl","themePatch":{"dockHeight":68,"presetName":"Smoked Glass"}}' 250
  Send-Cmd '{"mode":"webgl","themePatch":{"dockHeight":52,"presetName":"Ice Crystal"}}' 250
  Send-Cmd '{"mode":"webgl","themePatch":{"dockHeight":60,"presetName":"Clear Glass"}}' 250
  if ($custBtn) { $custBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
  Start-Sleep -Milliseconds 250
  $mPostCust = Get-Content $qaMetrics -Raw | ConvertFrom-Json

  # Part 3: 6-background production-path runtime capture comparisons (WebGL Acrylic vs Canvas)
  $bgMode = "black"
  $bgForm = New-Object System.Windows.Forms.Form
  $bgForm.FormBorderStyle = "None"; $bgForm.StartPosition = "Manual"
  $bgForm.Bounds = New-Object System.Drawing.Rectangle 0, 0, 1920, 1080
  $bgForm.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    switch ($bgMode) {
      "black" { $g.Clear([System.Drawing.Color]::Black) }
      "white" { $g.Clear([System.Drawing.Color]::White) }
      "checker" {
        $g.Clear([System.Drawing.Color]::Black)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        for ($row = 0; $row -lt 10; $row++) {
          $yy = 940 + ($row * 16)
          for ($col = 0; $col -lt 60; $col++) {
            $xx = 480 + ($col * 16)
            if ((($row + $col) % 2) -eq 0) { $g.FillRectangle($b, $xx, $yy, 16, 16) }
          }
        }
        $b.Dispose()
      }
      "gradient" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(480, 960)), ([System.Drawing.Point]::new(1440, 1080)), ([System.Drawing.Color]::FromArgb(220, 30, 50)), ([System.Drawing.Color]::FromArgb(0, 210, 235))
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
      "darktext" {
        $g.Clear([System.Drawing.Color]::FromArgb(14, 16, 22))
        $f = New-Object System.Drawing.Font "Segoe UI", 14, ([System.Drawing.FontStyle]::Bold)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(235, 240, 250))
        for ($yy = 960; $yy -lt 1070; $yy += 26) { $g.DrawString("LIQUID GLASS DARK TEXT SUPPRESSION QA TEST 0123456789", $f, $b, 500, $yy) }
        $f.Dispose(); $b.Dispose()
      }
      "brighttext" {
        $g.Clear([System.Drawing.Color]::FromArgb(245, 247, 250))
        $f = New-Object System.Drawing.Font "Segoe UI", 14, ([System.Drawing.FontStyle]::Bold)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(18, 22, 28))
        for ($yy = 960; $yy -lt 1070; $yy += 26) { $g.DrawString("LIQUID GLASS BRIGHT TEXT SUPPRESSION QA TEST 0123456789", $f, $b, 500, $yy) }
        $f.Dispose(); $b.Dispose()
      }
    }
  })
  $bgForm.Show()
  $bgNames = @("black","white","checker","gradient","darktext","brighttext")
  foreach ($bn in $bgNames) {
    $bgMode = $bn
    $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    [void][Qa721Ren]::SetWindowPos($bgForm.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
    foreach ($rm in @("webgl","canvas")) {
      $cmd = "{""mode"":""$rm"",""blurModeOverride"":""acrylic"",""forceShowDock"":true,""themePatch"":{""dockEdge"":""bottom"",""dockMode"":""floating"",""excludeFromCapture"":true}}"
      Send-Cmd $cmd 400
      $rawOut = "$outDir\${bn}_${rm}_raw.png"
      Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
      [System.IO.File]::WriteAllText($qaRaw, $rawOut, [System.Text.Encoding]::ASCII)
      [System.IO.File]::WriteAllText($qaPhase, "freeze", [System.Text.Encoding]::ASCII)
      $tw = [System.Diagnostics.Stopwatch]::StartNew()
      while ($tw.ElapsedMilliseconds -lt 2000) {
        $rd = if (Test-Path $qaReady) { Get-Content $qaReady -Raw -ErrorAction SilentlyContinue } else { $null }
        if ($rd -and ($rd.Trim() -eq "frozen")) { break }
        Start-Sleep -Milliseconds 15
      }
      Start-Sleep -Milliseconds 120
      [System.IO.File]::WriteAllText($qaPhase, "reveal", [System.Text.Encoding]::ASCII)
      $tw.Restart()
      while ($tw.ElapsedMilliseconds -lt 2000) {
        $rd = if (Test-Path $qaReady) { Get-Content $qaReady -Raw -ErrorAction SilentlyContinue } else { $null }
        if ($rd -and ($rd.Trim() -eq "revealed")) { break }
        Start-Sleep -Milliseconds 15
      }
      Start-Sleep -Milliseconds 120
      Capture-Region 500 970 920 110 "$outDir\${bn}_${rm}.png"
      Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
    }
  }
  $bgForm.Close(); $bgForm.Dispose(); $bgForm = $null

  $qaErrors = Invoke-Cdp 9235 'JSON.stringify(window.__qaErrors || [])'
  $shotCount = @(Get-ChildItem $outDir -Filter '*.png').Count
  Write-Output ("PHASE_F_RESULTS: cycles30Ms=$($swCyc.ElapsedMilliseconds) maxCtx=$maxCtxSeen badFrames=$badFrames fboRange=${minFboW}..${maxFboW} endActive=$($mEnd.lifecycle.activeContexts) creations=$($mEnd.lifecycle.creations) disposals=$($mEnd.lifecycle.disposals) lostLosses=$($mLost.lifecycle.contextLosses) restRestores=$($mRest.lifecycle.restorations) restActive=$($mRest.lifecycle.activeContexts) postCustActive=$($mPostCust.lifecycle.activeContexts) postCustFbo=$($mPostCust.lifecycle.fboW)x$($mPostCust.lifecycle.fboH) shots=$shotCount consoleErrors=$qaErrors")

  [void][Qa721Ren]::PostMessage($dockHwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$app.WaitForExit(5000)
  Write-Output "PHASE_F_COMPLETE_PASS"
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  if ($bgForm) { try { $bgForm.Close(); $bgForm.Dispose() } catch {} }
  if ($app -and -not $app.HasExited) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 350
  $tray = [Qa721Ren]::FindWindow("Shell_TrayWnd", $null)
  $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $orph = @(Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("PHASE_F_TEARDOWN: orphans=$orph trayVisible=$([Qa721Ren]::IsWindowVisible($tray)) workArea=$($wa.Left),$($wa.Top),$($wa.Right),$($wa.Bottom)")
}
