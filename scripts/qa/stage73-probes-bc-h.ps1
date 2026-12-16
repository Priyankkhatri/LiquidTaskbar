$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Lock screen active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class Qa73Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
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
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"

function Send-Cmd([string]$j, [int]$ms = 40) {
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

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$vite = Start-Process "cmd.exe" -ArgumentList "/c","npm run dev" -WorkingDirectory "D:\LiquidTaskbar" -WindowStyle Hidden -PassThru
$app = $null
$swV = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swV.ElapsedMilliseconds -lt 15000) {
  try { $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 1; if ($r.StatusCode -eq 200) { $vOk = $true; break } } catch {}
  Start-Sleep -Milliseconds 200
}
if (-not $vOk) { throw "Vite failed" }

try {
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=9237"
  $app = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $dockHwnd = [IntPtr]::Zero
  $swW = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swW.ElapsedMilliseconds -lt 20000) {
    $dockHwnd = [Qa73Win]::FindDock([uint32]$app.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Qa73Win]::IsWindowVisible($dockHwnd)) {
      $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
      $btns = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
      if ($btns.Count -gt 5) { break }
    }
    Start-Sleep -Milliseconds 200
  }
  Start-Sleep -Milliseconds 400
  [void](Invoke-Cdp 9237 'window.__qa73Err = []; window.addEventListener("error", e => window.__qa73Err.push(e.message)); const oe = console.error; console.error = (...a) => { window.__qa73Err.push(a.join(" ")); oe.apply(console, a); };')

  Send-Cmd '{"mode":"webgl","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","presetName":"Clear Glass","dockHeight":60,"cornerRadius":30,"magnification":1.16,"autoHide":false}}' 350

  # 1. Inspect Customizer drawer clipping & bounds!
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $custBtn = $uia.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, "Customize Liquid Glass")))
  $custPattern = $custBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
  $custPattern.Invoke()
  Start-Sleep -Milliseconds 350
  $drawerGeom = Invoke-Cdp 9237 '(() => { const d = document.querySelector(".customizer-drawer"); const dk = document.querySelector(".liquid-dock"); const dr = d?.getBoundingClientRect(); const dkr = dk?.getBoundingClientRect(); return JSON.stringify({ winH: window.innerHeight, winW: window.innerWidth, drawerTop: dr?.top, drawerBottom: dr?.bottom, drawerH: dr?.height, drawerScrollH: d?.scrollHeight, dockTop: dkr?.top, dockH: dkr?.height, gapBetween: dkr && dr ? Math.round(dkr.top - dr.bottom) : null, clippedTop: dr ? dr.top < 0 : null, clippedScroll: d ? d.scrollHeight > d.clientHeight + 2 : null }); })()'
  $custPattern.Invoke()
  Start-Sleep -Milliseconds 300
  Write-Output ("C_DRAWER_GEOM: $drawerGeom")

  # 2. Stress 100x hide/show + 100x themes + 100x renderers + 50x customizer + 50x positions
  $pStart = Get-Process -Id $app.Id
  $hStart = $pStart.HandleCount

  # 100 rapid hide/show (50 pairs = 100 toggles)
  for ($i = 0; $i -lt 50; $i++) {
    Send-Cmd '{"forceShowDock":false,"themePatch":{"autoHide":true}}' 25
    Send-Cmd '{"forceShowDock":true,"themePatch":{"autoHide":false}}' 25
  }
  Start-Sleep -Milliseconds 250
  $hsVis = [Qa73Win]::IsWindowVisible($dockHwnd)

  # 100 theme changes
  $themePatches = @(
    '{"themePatch":{"presetName":"Clear Glass","glassOpacity":0.02,"blurMode":"acrylic"}}',
    '{"themePatch":{"presetName":"Smoked Glass","glassOpacity":0.24,"blurMode":"none"}}',
    '{"themePatch":{"presetName":"Ice Crystal","glassOpacity":0.16,"blurMode":"blur"}}',
    '{"themePatch":{"presetName":"Pure Minimal","glassOpacity":0.12,"blurMode":"none"}}'
  )
  for ($i = 0; $i -lt 100; $i++) {
    Send-Cmd ($themePatches[$i % 4]) 22
  }
  Send-Cmd ($themePatches[0]) 180

  # 100 renderer switches (50 canvas + 50 webgl)
  for ($i = 0; $i -lt 50; $i++) {
    Send-Cmd '{"mode":"canvas"}' 28
    Send-Cmd '{"mode":"webgl"}' 32
  }
  Start-Sleep -Milliseconds 300
  $renState = Invoke-Cdp 9237 'JSON.stringify(window.__LIQUID_WEBGL_QA__?.getState?.() || null)'

  # 50 customizer open/close cycles (25 open + 25 close pairs -> 50 toggles)
  $custOk = 0
  for ($i = 0; $i -lt 25; $i++) {
    $custPattern.Invoke(); Start-Sleep -Milliseconds 45
    $custPattern.Invoke(); Start-Sleep -Milliseconds 45
    $custOk += 2
  }
  Start-Sleep -Milliseconds 300
  $rcPostCust = New-Object Qa73Win+RECT; [void][Qa73Win]::GetWindowRect($dockHwnd, [ref]$rcPostCust)

  # 50 dock position changes (edge bottom<->top)
  for ($i = 0; $i -lt 25; $i++) {
    Send-Cmd '{"themePatch":{"dockEdge":"top"}}' 28
    Send-Cmd '{"themePatch":{"dockEdge":"bottom"}}' 28
  }
  Start-Sleep -Milliseconds 400
  $rcPostPos = New-Object Qa73Win+RECT; [void][Qa73Win]::GetWindowRect($dockHwnd, [ref]$rcPostPos)

  $pEnd = Get-Process -Id $app.Id
  $errs = Invoke-Cdp 9237 'JSON.stringify(window.__qa73Err || [])'
  Write-Output ("C_STRESS_100X: hideShow100Vis=$hsVis handlesStart=$hStart handlesEnd=$($pEnd.HandleCount) postCustH=$($rcPostCust.Bottom-$rcPostCust.Top) postPosTop=$($rcPostPos.Top) webgl100=$renState errs=$errs")

  # 3. Phase H: Root-cause latency instrumentation for 74/75 outside-click dismissal (75 trials!)
  Send-Cmd '{"mode":"webgl","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating"}}' 400
  $appBtns = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
  $targetBtn = $appBtns | Where-Object { $_.Current.Name -and $_.Current.Name -notmatch "Start Menu|Task View|Previous|Play|Next|Quick Settings|Volume|Notifications|Customize|Show Desktop|%" } | Select-Object -First 1
  if (-not $targetBtn) { throw "No app button found for Phase H" }
  $br = $targetBtn.Current.BoundingRectangle
  $bx = [int]($br.Left + $br.Width / 2); $by = [int]($br.Top + $br.Height / 2)

  $latDom = New-Object System.Collections.Generic.List[int]
  $latUia = New-Object System.Collections.Generic.List[int]
  $over240Uia = 0
  $neverDismissed = 0
  for ($t = 1; $t -le 75; $t++) {
    [void][Qa73Win]::SetCursorPos($bx, $by)
    [Qa73Win]::mouse_event(0x0008, 0, 0, 0, [UIntPtr]::Zero); [Qa73Win]::mouse_event(0x0010, 0, 0, 0, [UIntPtr]::Zero)
    $opened = $false
    $swO = [System.Diagnostics.Stopwatch]::StartNew()
    while ($swO.ElapsedMilliseconds -lt 1000) {
      $hasDom = Invoke-Cdp 9237 '!!document.querySelector(".dock-context-menu")'
      if ($hasDom) { $opened = $true; break }
      Start-Sleep -Milliseconds 15
    }
    if (-not $opened) { continue }
    # Click outside dock at (200, 420) and timestamp exact dismissal in React DOM vs UIA
    [void][Qa73Win]::SetCursorPos(200, 420)
    $swD = [System.Diagnostics.Stopwatch]::StartNew()
    [Qa73Win]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); [Qa73Win]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    $domMs = -1; $uiaMs = -1
    while ($swD.ElapsedMilliseconds -lt 1200) {
      if ($domMs -lt 0) {
        $stillDom = Invoke-Cdp 9237 '!!document.querySelector(".dock-context-menu")'
        if (-not $stillDom) { $domMs = [int]$swD.ElapsedMilliseconds }
      }
      $allPost = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
      $remUia = @($allPost | Where-Object { $_.Current.Name -match "Pin to Dock|Unpin from Dock|Close Window" }).Count
      if ($remUia -eq 0) {
        $uiaMs = [int]$swD.ElapsedMilliseconds
        if ($domMs -lt 0) { $domMs = $uiaMs }
        break
      }
      Start-Sleep -Milliseconds 15
    }
    if ($uiaMs -lt 0) {
      $neverDismissed++
    } else {
      $latDom.Add($domMs); $latUia.Add($uiaMs)
      if ($uiaMs -gt 240) { $over240Uia++ }
    }
  }
  $arrU = ($latUia | Sort-Object)
  $avgU = if ($arrU.Count -gt 0) { [Math]::Round(($arrU | Measure-Object -Average).Average, 1) } else { 0 }
  $p95U = if ($arrU.Count -gt 0) { $arrU[[int]([Math]::Floor($arrU.Count * 0.95))] } else { 0 }
  $maxU = if ($arrU.Count -gt 0) { $arrU[$arrU.Count - 1] } else { 0 }
  $minU = if ($arrU.Count -gt 0) { $arrU[0] } else { 0 }
  Write-Output ("H_OUTSIDE_CLICK_75: trials=$($latUia.Count) neverDismissed=$neverDismissed over240ms=$over240Uia uiaMs(min=$minU,avg=$avgU,p95=$p95U,max=$maxU)")

  [void][Qa73Win]::PostMessage($dockHwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$app.WaitForExit(5000)
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  if ($app -and -not $app.HasExited) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 350
  $tray = [Qa73Win]::FindWindow("Shell_TrayWnd", $null)
  $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $orph = @(Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("PROBE_BCH_TEARDOWN: orphans=$orph trayVis=$([Qa73Win]::IsWindowVisible($tray)) wa=$($wa.Left),$($wa.Top),$($wa.Right),$($wa.Bottom)")
}
