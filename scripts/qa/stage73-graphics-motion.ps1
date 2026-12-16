$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) { throw "BLOCKED: Lock screen active." }

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Qa73GmWin {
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
$outDir = "D:\LiquidTaskbar\artifacts\stage7.3\phase-d"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"

function Send-Cmd([string]$j, [int]$ms = 180) {
  [System.IO.File]::WriteAllText($qaCmd, $j, [System.Text.Encoding]::ASCII)
  if ($ms -gt 0) { Start-Sleep -Milliseconds $ms }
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
$app = $null; $bgForm = $null
$swV = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swV.ElapsedMilliseconds -lt 15000) {
  try { $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 1; if ($r.StatusCode -eq 200) { $vOk = $true; break } } catch {}
  Start-Sleep -Milliseconds 200
}
if (-not $vOk) { throw "Vite failed" }

try {
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=9239"
  $app = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $dockHwnd = [IntPtr]::Zero
  $swW = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swW.ElapsedMilliseconds -lt 20000) {
    $dockHwnd = [Qa73GmWin]::FindDock([uint32]$app.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Qa73GmWin]::IsWindowVisible($dockHwnd)) {
      $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
      $btns = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
      if ($btns.Count -gt 5) { break }
    }
    Start-Sleep -Milliseconds 200
  }
  Start-Sleep -Milliseconds 400
  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","presetName":"Clear Glass","dockHeight":60,"cornerRadius":30,"magnification":1.16,"excludeFromCapture":true}}' 350

  # --- Phase E: Motion / Hover Sibling Layout Reflow & Transform Amplitude Check ---
  $idleWrappers = Invoke-Cdp 9239 'JSON.stringify(Array.from(document.querySelectorAll(".dock-item-wrapper")).map(el => { const r = el.getBoundingClientRect(); return { x: Math.round(r.left*10)/10, w: Math.round(r.width*10)/10 }; }))'
  $dr = New-Object Qa73GmWin+RECT; [void][Qa73GmWin]::GetWindowRect($dockHwnd, [ref]$dr)
  $btnFirst = Invoke-Cdp 9239 'JSON.stringify((() => { const b = document.querySelectorAll(".dock-icon-btn"); const idx = Math.floor(b.length / 2); const r = b[idx].getBoundingClientRect(); return { x: r.left + r.width/2, y: r.top + r.height/2, idx }; })())' | ConvertFrom-Json
  [void][Qa73GmWin]::SetCursorPos($dr.Left + [int]$btnFirst.x, $dr.Top + [int]$btnFirst.y)
  Start-Sleep -Milliseconds 350
  $hoverState = Invoke-Cdp 9239 'JSON.stringify((() => { const wr = Array.from(document.querySelectorAll(".dock-item-wrapper")).map(el => { const r = el.getBoundingClientRect(); return { x: Math.round(r.left*10)/10, w: Math.round(r.width*10)/10 }; }); const tr = Array.from(document.querySelectorAll(".dock-icon-btn")).map(el => getComputedStyle(el).transform); return { wr, tr }; })())' | ConvertFrom-Json
  $idleArr = $idleWrappers | ConvertFrom-Json
  $maxDx = 0.0; $maxDw = 0.0
  for ($k = 0; $k -lt [Math]::Min($idleArr.Count, $hoverState.wr.Count); $k++) {
    $dx = [Math]::Abs($idleArr[$k].x - $hoverState.wr[$k].x)
    $dw = [Math]::Abs($idleArr[$k].w - $hoverState.wr[$k].w)
    if ($dx -gt $maxDx) { $maxDx = $dx }
    if ($dw -gt $maxDw) { $maxDw = $dw }
  }
  $maxScaleSeen = 1.0; $minTy = 0.0
  foreach ($mStr in $hoverState.tr) {
    if ($mStr -match 'matrix\(([^)]+)\)') {
      $nums = $Matches[1].Split(',') | ForEach-Object { [double]$_.Trim() }
      if ($nums[0] -gt $maxScaleSeen) { $maxScaleSeen = $nums[0] }
      if ($nums[5] -lt $minTy) { $minTy = $nums[5] }
    }
  }
  # Rapid sweep + reversal + theme switch during hover + leave
  for ($s = 0; $s -le 8; $s++) { [void][Qa73GmWin]::SetCursorPos($dr.Left + 100 + ($s * 55), $dr.Top + 30); Start-Sleep -Milliseconds 20 }
  Send-Cmd '{"themePatch":{"dockHeight":66}}' 120
  for ($s = 8; $s -ge 0; $s--) { [void][Qa73GmWin]::SetCursorPos($dr.Left + 100 + ($s * 55), $dr.Top + 30); Start-Sleep -Milliseconds 20 }
  Send-Cmd '{"themePatch":{"dockHeight":60}}' 150
  [void][Qa73GmWin]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 400
  $postExitMaxScale = 1.0
  $exitTr = Invoke-Cdp 9239 'JSON.stringify(Array.from(document.querySelectorAll(".dock-icon-btn")).map(el => getComputedStyle(el).transform))' | ConvertFrom-Json
  foreach ($mStr in $exitTr) {
    if ($mStr -match 'matrix\(([^)]+)\)') {
      $nums = $Matches[1].Split(',') | ForEach-Object { [double]$_.Trim() }
      if ($nums[0] -gt $postExitMaxScale) { $postExitMaxScale = $nums[0] }
    }
  }
  Write-Output ("E_MOTION_AUDIT: maxSiblingDx=$maxDx maxSiblingDw=$maxDw hoverMaxScale=$([Math]::Round($maxScaleSeen,4)) hoverLiftY=$([Math]::Round($minTy,2)) postExitScale=$([Math]::Round($postExitMaxScale,4))")

  # --- Phase D: All 11 Visual Patterns (WebGL) + animated frames ---
  $script:bgPat = "black"
  $script:animHue = 0
  $bgForm = New-Object System.Windows.Forms.Form
  $bgForm.FormBorderStyle = "None"; $bgForm.StartPosition = "Manual"
  $bgForm.Bounds = New-Object System.Drawing.Rectangle 0, 0, 1920, 1080
  $bgForm.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    switch ($script:bgPat) {
      "black" { $g.Clear([System.Drawing.Color]::Black) }
      "white" { $g.Clear([System.Drawing.Color]::White) }
      "checker" {
        $g.Clear([System.Drawing.Color]::Black)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        for ($row = 0; $row -lt 10; $row++) { for ($col = 0; $col -lt 60; $col++) { if ((($row + $col) % 2) -eq 0) { $g.FillRectangle($b, 480 + $col*16, 940 + $row*16, 16, 16) } } }
        $b.Dispose()
      }
      "vstripes" {
        $g.Clear([System.Drawing.Color]::Black)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        for ($xx = 480; $xx -lt 1440; $xx += 24) { $g.FillRectangle($b, $xx, 940, 12, 140) }
        $b.Dispose()
      }
      "hstripes" {
        $g.Clear([System.Drawing.Color]::Black)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        for ($yy = 940; $yy -lt 1080; $yy += 16) { $g.FillRectangle($b, 480, $yy, 960, 8) }
        $b.Dispose()
      }
      "text" {
        $g.Clear([System.Drawing.Color]::FromArgb(16, 20, 28))
        $f = New-Object System.Drawing.Font "Segoe UI", 14, ([System.Drawing.FontStyle]::Bold)
        $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        for ($yy = 955; $yy -lt 1075; $yy += 24) { $g.DrawString("HIGH CONTRAST STAGE 7.3 GLASS OPTICAL CHECK 0123456789", $f, $b, 500, $yy) }
        $f.Dispose(); $b.Dispose()
      }
      "gradient" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(480,960)), ([System.Drawing.Point]::new(1440,1080)), ([System.Drawing.Color]::FromArgb(230,40,80)), ([System.Drawing.Color]::FromArgb(0,195,255))
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
      "brightwall" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(480,940)), ([System.Drawing.Point]::new(1440,1080)), ([System.Drawing.Color]::FromArgb(250,235,205)), ([System.Drawing.Color]::FromArgb(190,228,255))
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
      "darkwall" {
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(480,940)), ([System.Drawing.Point]::new(1440,1080)), ([System.Drawing.Color]::FromArgb(14,22,48)), ([System.Drawing.Color]::FromArgb(42,18,52))
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
      "video_anim" {
        $c1 = [System.Drawing.Color]::FromArgb(255, (($script:animHue * 40) % 240), 120, (255 - (($script:animHue * 35) % 220)))
        $c2 = [System.Drawing.Color]::FromArgb(255, 20, (($script:animHue * 55) % 240), 210)
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.Point]::new(480,940)), ([System.Drawing.Point]::new(1440,1080)), $c1, $c2
        $g.FillRectangle($br, 0, 0, 1920, 1080); $br.Dispose()
      }
    }
  })
  $bgForm.Show()
  $patterns = @("black","white","checker","vstripes","hstripes","text","gradient","brightwall","darkwall")
  foreach ($pat in $patterns) {
    $script:bgPat = $pat
    $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    [void][Qa73GmWin]::SetWindowPos($bgForm.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
    Start-Sleep -Milliseconds 260
    Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
    [System.IO.File]::WriteAllText($qaRaw, "$outDir\${pat}_raw.png", [System.Text.Encoding]::ASCII)
    [System.IO.File]::WriteAllText($qaPhase, "freeze", [System.Text.Encoding]::ASCII)
    $tw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($tw.ElapsedMilliseconds -lt 2000) {
      $rd = if (Test-Path $qaReady) { Get-Content $qaReady -Raw -ErrorAction SilentlyContinue } else { $null }
      if ($rd -and $rd.Trim() -eq "frozen") { break }; Start-Sleep -Milliseconds 15
    }
    Start-Sleep -Milliseconds 100
    [System.IO.File]::WriteAllText($qaPhase, "reveal", [System.Text.Encoding]::ASCII)
    $tw.Restart()
    while ($tw.ElapsedMilliseconds -lt 2000) {
      $rd = if (Test-Path $qaReady) { Get-Content $qaReady -Raw -ErrorAction SilentlyContinue } else { $null }
      if ($rd -and $rd.Trim() -eq "revealed") { break }; Start-Sleep -Milliseconds 15
    }
    Start-Sleep -Milliseconds 100
    Capture-Region 500 970 920 110 "$outDir\${pat}_webgl.png"
    Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  }

  # Simulated rapid video / animated background test (10 rapid frames)
  $script:bgPat = "video_anim"
  for ($vf = 1; $vf -le 10; $vf++) {
    $script:animHue = $vf
    $bgForm.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    [void][Qa73GmWin]::SetWindowPos($bgForm.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
    Start-Sleep -Milliseconds 110
  }
  $animMetrics = Get-Content "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json" -Raw -ErrorAction SilentlyContinue
  $bgForm.Close(); $bgForm.Dispose(); $bgForm = $null

  # Check Customizer renderer switch recovery when webglContextLost is true
  Send-Cmd '{"simulateContextLoss":"lose"}' 260
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $custBtn = $uia.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, "Customize Liquid Glass")))
  $custBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Milliseconds 250
  $selectCheck = Invoke-Cdp 9239 '(() => { const sels = Array.from(document.querySelectorAll(".customizer-drawer select")); const ren = sels.find(s => Array.from(s.options).some(o => o.value === "canvas")); return ren ? ren.value : "missing"; })()'
  $custBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Send-Cmd '{"simulateContextLoss":"restore"}' 260

  $pngCount = @(Get-ChildItem $outDir -Filter '*.png').Count
  Write-Output ("D_PATTERNS_11: pngCount=$pngCount lostDropdownVal=$selectCheck animMetrics=$animMetrics")
  [void][Qa73GmWin]::PostMessage($dockHwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$app.WaitForExit(5000)
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  if ($bgForm) { try { $bgForm.Close(); $bgForm.Dispose() } catch {} }
  if ($app -and -not $app.HasExited) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 300
}
