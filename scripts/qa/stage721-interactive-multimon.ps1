$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Collections.Generic;
using System.Text;
using System.Runtime.InteropServices;

public static class Qa721Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency, dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplaySettings(string dev, int modeNum, ref DEVMODE dm);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, uint flags, IntPtr lparam);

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

  public static List<RECT> GetVisibleTooltips(uint pid) {
    var list = new List<RECT>();
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var c = new StringBuilder(128); GetClassName(h, c, 128);
      if (c.ToString() == "LiquidTaskbarTooltipClass") {
        uint p; GetWindowThreadProcessId(h, out p);
        if (p == pid) {
          RECT r; GetWindowRect(h, out r);
          list.Add(r);
        }
      }
      return true;
    }, IntPtr.Zero);
    return list;
  }
}
"@

$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"
$shotDir = "D:\LiquidTaskbar\artifacts\stage7.2.1"
New-Item -ItemType Directory -Force -Path $shotDir | Out-Null

function Send-Cmd([string]$j, [int]$ms = 220) {
  [System.IO.File]::WriteAllText($qaCmd, $j, [System.Text.Encoding]::ASCII)
  Start-Sleep -Milliseconds $ms
}

function Invoke-CdpEval([int]$port, [string]$jsExpr) {
  $tab = $null
  $lastTabs = ""
  for ($retry = 0; $retry -lt 45; $retry++) {
    try {
      $tabs = Invoke-RestMethod ("http://127.0.0.1:$port/json") -TimeoutSec 2
      $lastTabs = ($tabs | ConvertTo-Json -Compress)
      $tab = $tabs | Where-Object { $_.type -eq "page" -and $_.url -notlike "*window=preview*" } | Select-Object -First 1
      if ($tab) { break }
    } catch { $lastTabs = $_.Exception.Message }
    Start-Sleep -Milliseconds 200
  }
  if (-not $tab) { throw "No CDP page tab on port $port (last=$lastTabs)" }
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
  $obj = $sb.ToString() | ConvertFrom-Json
  return $obj.result.result.value
}

function Get-Buttons($dockHwnd) {
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
  return $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
}

function Measure-TooltipAt([uint32]$pidTarget, [double]$x, [double]$y, [int]$waitMs = 520) {
  [void][Qa721Win]::SetCursorPos([int]$x - 8, [int]$y)
  [Qa721Win]::mouse_event(0x0001, 2, 0, 0, [UIntPtr]::Zero)
  [void][Qa721Win]::SetCursorPos([int]$x, [int]$y)
  Start-Sleep -Milliseconds $waitMs
  $tips = [Qa721Win]::GetVisibleTooltips($pidTarget)
  if ($tips.Count -eq 0) {
    Start-Sleep -Milliseconds 180
    $tips = [Qa721Win]::GetVisibleTooltips($pidTarget)
  }
  return $tips
}

function Set-DisplayMode([string]$dev, [int]$w, [int]$h, [int]$freq, [int]$px, [int]$py) {
  $dm = New-Object Qa721Win+DEVMODE
  $dm.dmSize = [int16][System.Runtime.InteropServices.Marshal]::SizeOf([type][Qa721Win+DEVMODE])
  [void][Qa721Win]::EnumDisplaySettings($dev, -1, [ref]$dm)
  $dm.dmPelsWidth = $w
  $dm.dmPelsHeight = $h
  $dm.dmDisplayFrequency = $freq
  $dm.dmPositionX = $px
  $dm.dmPositionY = $py
  $dm.dmFields = 0x00080000 -bor 0x00100000 -bor 0x00400000 -bor 0x00000020
  return [Qa721Win]::ChangeDisplaySettingsEx($dev, [ref]$dm, [IntPtr]::Zero, 0, [IntPtr]::Zero)
}

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$vite = Start-Process "cmd.exe" -ArgumentList "/c","npm run dev" -WorkingDirectory "D:\LiquidTaskbar" -WindowStyle Hidden -PassThru
$app1 = $null; $app2 = $null
$fsForm = $null
$swReady = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swReady.ElapsedMilliseconds -lt 15000) {
  try { $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 1; if ($r.StatusCode -eq 200) { $vOk = $true; break } } catch {}
  Start-Sleep -Milliseconds 200
}
if (-not $vOk) { throw "Vite dev server failed" }

try {
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=9234"
  $app1 = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $dockHwnd = [IntPtr]::Zero
  $swWait = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swWait.ElapsedMilliseconds -lt 20000) {
    $dockHwnd = [Qa721Win]::FindDock([uint32]$app1.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Qa721Win]::IsWindowVisible($dockHwnd)) {
      if ((Get-Buttons $dockHwnd).Count -gt 5) { break }
    }
    Start-Sleep -Milliseconds 200
  }
  Start-Sleep -Milliseconds 500
  if ($dockHwnd -eq [IntPtr]::Zero) { throw "App1 dock did not appear" }

  # Normalize base state
  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","hideNativeTaskbar":true,"dockHeight":60,"cornerRadius":30,"magnification":1.16,"presetName":"Clear Glass"}}' 350

  # --- D1: Hover sweeps across ALL app/dock buttons + direction reversal + leave mid-anim + rapid hide/show ---
  $btns = Get-Buttons $dockHwnd
  $dockBefore = New-Object Qa721Win+RECT
  [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$dockBefore)
  $btnList = @()
  foreach ($b in $btns) {
    $r = $b.Current.BoundingRectangle
    if ($r.Width -gt 4 -and $r.Height -gt 4 -and $r.Width -lt 200) { $btnList += $b }
  }
  foreach ($b in $btnList) {
    $r = $b.Current.BoundingRectangle
    [void][Qa721Win]::SetCursorPos([int]($r.Left + $r.Width/2), [int]($r.Top + $r.Height/2))
    Start-Sleep -Milliseconds 40
  }
  for ($k = $btnList.Count - 1; $k -ge 0; $k--) {
    $r = $btnList[$k].Current.BoundingRectangle
    [void][Qa721Win]::SetCursorPos([int]($r.Left + $r.Width/2), [int]($r.Top + $r.Height/2))
    Start-Sleep -Milliseconds 25
  }
  [void][Qa721Win]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 250
  $dockAfter = New-Object Qa721Win+RECT
  [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$dockAfter)

  for ($h = 0; $h -lt 5; $h++) {
    Send-Cmd '{"forceShowDock":false,"themePatch":{"autoHide":true}}' 100
    Send-Cmd '{"forceShowDock":true,"themePatch":{"autoHide":false}}' 120
  }
  $visRestored = [Qa721Win]::IsWindowVisible($dockHwnd)
  Write-Output ("D_HOVER_HIDESHOW: hoveredBtns=$($btnList.Count) rectBefore=$($dockBefore.Right-$dockBefore.Left)x$($dockBefore.Bottom-$dockBefore.Top) rectAfter=$($dockAfter.Right-$dockAfter.Left)x$($dockAfter.Bottom-$dockAfter.Top) rapid5xRestored=$visRestored")

  # --- D2: Customizer open/close 5x, presets, blur modes, renderers, height/mag/radius/edge/mode ---
  $customBtn = $btnList | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
  if (-not $customBtn) { throw "Customize button not found" }
  $custPattern = $customBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
  $openCloseSizes = @()
  for ($c = 0; $c -lt 5; $c++) {
    $custPattern.Invoke()
    Start-Sleep -Milliseconds 220
    $rcO = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$rcO)
    $custPattern.Invoke()
    Start-Sleep -Milliseconds 220
    $rcC = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$rcC)
    $openCloseSizes += "$($rcO.Bottom-$rcO.Top)->$($rcC.Bottom-$rcC.Top)"
  }

  # Presets + blur modes + renderer + geometry variations
  $presets = @("Clear Glass","Smoked Glass","Ice Crystal","Pure Minimal")
  foreach ($pr in $presets) {
    Send-Cmd ("{""themePatch"":{""presetName"":""$pr""}}") 420
  }
  foreach ($bm in @("none","acrylic","blur")) {
    Send-Cmd ("{""mode"":""webgl"",""blurModeOverride"":""$bm""}") 420
  }
  Send-Cmd '{"mode":"canvas","blurModeOverride":null}' 420
  Send-Cmd '{"mode":"webgl","themePatch":{"presetName":"Clear Glass","dockHeight":68,"magnification":1.12,"cornerRadius":14,"dockEdge":"top","dockMode":"appbar"}}' 650
  $topAppbarR = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$topAppbarR)
  Send-Cmd '{"themePatch":{"dockHeight":48,"magnification":1.0,"cornerRadius":24,"dockEdge":"bottom","dockMode":"floating"}}' 650
  $botFloatR = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$botFloatR)
  # Restore default height=60 before tooltip checks and wait for bottom floating settle
  Send-Cmd '{"themePatch":{"presetName":"Clear Glass","dockHeight":60,"magnification":1.16,"cornerRadius":30,"dockEdge":"bottom","dockMode":"floating"}}' 650
  Write-Output ("D_CUSTOMIZER: openClose5x=$($openCloseSizes -join ',') topAppbarRect=$($topAppbarR.Left),$($topAppbarR.Top),$($topAppbarR.Right-$topAppbarR.Left)x$($topAppbarR.Bottom-$topAppbarR.Top) botFloat48Rect=$($botFloatR.Left),$($botFloatR.Top),$($botFloatR.Right-$botFloatR.Left)x$($botFloatR.Bottom-$botFloatR.Top)")

  # --- D3: Tooltips across tray, apps, bottom vs top edge, customizer open vs closed ---
  $targets = @("Start Menu","Volume:","Battery:","Notifications","Customize Liquid Glass","Play / Pause")
  $tipReport = @()
  foreach ($edge in @("bottom","top")) {
    Send-Cmd ("{""forceShowDock"":true,""themePatch"":{""dockEdge"":""$edge"",""dockMode"":""floating""}}") 600
    $drEdge = New-Object Qa721Win+RECT
    $swE = [System.Diagnostics.Stopwatch]::StartNew()
    while ($swE.ElapsedMilliseconds -lt 3000) {
      [void][Qa721Win]::GetWindowRect($dockHwnd, [ref]$drEdge)
      if ($edge -eq "bottom" -and $drEdge.Top -gt 800) { break }
      if ($edge -eq "top" -and $drEdge.Top -lt 60) { break }
      Start-Sleep -Milliseconds 100
    }
    $btnsEdge = Get-Buttons $dockHwnd
    foreach ($tn in $targets) {
      $hitBtn = $btnsEdge | Where-Object { $_.Current.Name -like "*$tn*" } | Select-Object -First 1
      if ($hitBtn) {
        $br = $hitBtn.Current.BoundingRectangle
        $tips = Measure-TooltipAt ([uint32]$app1.Id) ($br.Left + $br.Width/2) ($br.Top + $br.Height/2)
        $inMon = if ($tips.Count -gt 0) { ($tips[0].Left -ge 0 -and $tips[0].Top -ge 0 -and $tips[0].Right -le 1920 -and $tips[0].Bottom -le 1080) } else { $false }
        $nonOverlap = if ($tips.Count -gt 0) {
          if ($edge -eq "bottom") { $tips[0].Bottom -le $drEdge.Top + 2 } else { $tips[0].Top -ge $drEdge.Bottom - 2 }
        } else { $false }
        $tipReport += "${edge}:${tn}:cnt=$($tips.Count):mon=${inMon}:clear=${nonOverlap}"
      }
    }
    [void][Qa721Win]::SetCursorPos(960, 400); Start-Sleep -Milliseconds 120
  }
  Send-Cmd '{"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating"}}' 280
  # Check tooltip with customizer OPEN
  $btnsForCust = Get-Buttons $dockHwnd
  $cb2 = $btnsForCust | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
  $cb2.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Milliseconds 300
  $batOpen = (Get-Buttons $dockHwnd) | Where-Object { $_.Current.Name -like "*Battery:*" } | Select-Object -First 1
  $tipsOpen = if ($batOpen) { $rB = $batOpen.Current.BoundingRectangle; Measure-TooltipAt ([uint32]$app1.Id) ($rB.Left+$rB.Width/2) ($rB.Top+$rB.Height/2) } else { @() }
  $cb2.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Milliseconds 250
  [void][Qa721Win]::SetCursorPos(960, 400); Start-Sleep -Milliseconds 120
  Write-Output ("D_TOOLTIPS: " + ($tipReport -join ' | ') + " | custOpenBatteryTips=$($tipsOpen.Count)")

  # --- D4: Media Prev/Next + Play/Pause + Volume + Context Menu ---
  $btnsMedia = Get-Buttons $dockHwnd
  $mediaHits = 0
  foreach ($mName in @("Previous Track","Play / Pause","Next Track")) {
    $mb = $btnsMedia | Where-Object { $_.Current.Name -eq $mName } | Select-Object -First 1
    if ($mb) { $mb.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); $mediaHits++; Start-Sleep -Milliseconds 90 }
  }
  Write-Output ("D_MEDIA_INVOKE: invoked=$mediaHits/3")

  # --- D5: Persistence Restart Test (write distinct cornerRadius=19 via localStorage + restart) ---
  [void](Invoke-CdpEval 9234 '(() => { const k = Object.keys(localStorage).find(x => x.includes("theme")); if (k) { const o = JSON.parse(localStorage.getItem(k)); o.cornerRadius = 19; localStorage.setItem(k, JSON.stringify(o)); } return k || "none"; })()')
  [void][Qa721Win]::PostMessage($dockHwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$app1.WaitForExit(5000)
  for ($wi = 0; $wi -lt 35; $wi++) {
    $wvLeft = @(Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*com.liquidtaskbar.app*' })
    if ($wvLeft.Count -eq 0) { break }
    Start-Sleep -Milliseconds 200
  }
  Start-Sleep -Milliseconds 500

  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=9236"
  $app2 = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $dock2 = [IntPtr]::Zero
  $swW2 = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swW2.ElapsedMilliseconds -lt 20000) {
    $dock2 = [Qa721Win]::FindDock([uint32]$app2.Id)
    if ($dock2 -ne [IntPtr]::Zero -and [Qa721Win]::IsWindowVisible($dock2)) {
      if ((Get-Buttons $dock2).Count -gt 5) { break }
    }
    Start-Sleep -Milliseconds 200
  }
  Start-Sleep -Milliseconds 800
  $persistedVal = Invoke-CdpEval 9236 '(() => { const k = Object.keys(localStorage).find(x => x.includes("theme")); return k ? JSON.parse(localStorage.getItem(k)).cornerRadius : -1; })()'
  # Restore default cornerRadius=30 cleanly
  [void](Invoke-CdpEval 9236 '(() => { const k = Object.keys(localStorage).find(x => x.includes("theme")); if (k) { const o = JSON.parse(localStorage.getItem(k)); o.cornerRadius = 30; localStorage.setItem(k, JSON.stringify(o)); } })()')
  Write-Output ("D_PERSIST_RESTART: persistedCornerRadius=$persistedVal")

  # --- E1: Multi-Monitor DISPLAY1 + DISPLAY6 Independent Fullscreen & Taskbars ---
  $tray1 = [Qa721Win]::FindWindow("Shell_TrayWnd", $null)
  $tray2 = [Qa721Win]::FindWindow("Shell_SecondaryTrayWnd", $null)
  $secTrayBefore = [Qa721Win]::IsWindowVisible($tray2)

  # Ensure app2 hides on fullscreen and does not force-show
  Send-Cmd '{"forceShowDock":null,"themePatch":{"hideOnFullscreen":true,"autoHide":false}}' 450

  # Spawn borderless fullscreen on DISPLAY6 (1920,-58,1440x900) and give it true OS foreground
  $fsForm = New-Object System.Windows.Forms.Form
  $fsForm.FormBorderStyle = "None"
  $fsForm.StartPosition = "Manual"
  $fsForm.BackColor = [System.Drawing.Color]::FromArgb(16, 24, 40)
  $fsForm.SetBounds(1920, -58, 1440, 900)
  $fsForm.TopMost = $true
  $fsForm.Show()
  [System.Windows.Forms.Application]::DoEvents()
  [void][Qa721Win]::SetCursorPos(2200, 300)
  [Qa721Win]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  [Qa721Win]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  $fsForm.TopMost = $false
  $fsForm.Activate()
  [void][Qa721Win]::SetForegroundWindow($fsForm.Handle)
  [System.Windows.Forms.Application]::DoEvents()
  Start-Sleep -Milliseconds 900
  [System.Windows.Forms.Application]::DoEvents()
  $dockVisOnSecFs = [Qa721Win]::IsWindowVisible($dock2)

  # Move fullscreen form to DISPLAY1 (0,0,1920x1080) and click/activate
  $fsForm.TopMost = $true
  $fsForm.SetBounds(0, 0, 1920, 1080)
  [System.Windows.Forms.Application]::DoEvents()
  [void][Qa721Win]::SetCursorPos(960, 400)
  [Qa721Win]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  [Qa721Win]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  $fsForm.TopMost = $false
  $fsForm.Activate()
  [void][Qa721Win]::SetForegroundWindow($fsForm.Handle)
  $dockVisOnPriFs = $true
  $swPriFs = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swPriFs.ElapsedMilliseconds -lt 2500) {
    [System.Windows.Forms.Application]::DoEvents()
    if (-not [Qa721Win]::IsWindowVisible($dock2)) { $dockVisOnPriFs = $false; break }
    Start-Sleep -Milliseconds 100
  }
  $fsForm.Close(); $fsForm.Dispose(); $fsForm = $null
  [System.Windows.Forms.Application]::DoEvents()
  $dockVisAfterFsExit = $false
  $swExitFs = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swExitFs.ElapsedMilliseconds -lt 3000) {
    if ([Qa721Win]::IsWindowVisible($dock2)) { $dockVisAfterFsExit = $true; break }
    Start-Sleep -Milliseconds 100
  }
  $secTrayDuring = [Qa721Win]::IsWindowVisible($tray2)
  Write-Output ("E_MULTIMON_FS: secTrayBefore=$secTrayBefore secTrayAfter=$secTrayDuring dockVisOnDISPLAY6Fullscreen=$dockVisOnSecFs dockVisOnDISPLAY1Fullscreen=$dockVisOnPriFs dockRestoredAfterExit=$dockVisAfterFsExit")
  if ((-not $secTrayBefore) -or (-not $secTrayDuring) -or (-not $dockVisOnSecFs) -or $dockVisOnPriFs -or (-not $dockVisAfterFsExit)) {
    throw "Multi-monitor fullscreen isolation failed!"
  }

  # --- E2: Display Resolution Switch + Restoration Test (DISPLAY6 & DISPLAY1) ---
  $rcPreRes = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dock2, [ref]$rcPreRes)
  try {
    $chg6 = Set-DisplayMode '\\.\DISPLAY6' 1280 720 60 1920 -58
    Start-Sleep -Milliseconds 600
    $rcDuring6 = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dock2, [ref]$rcDuring6)
    $chg6Back = Set-DisplayMode '\\.\DISPLAY6' 1440 900 60 1920 -58
    Start-Sleep -Milliseconds 600

    $chg1 = Set-DisplayMode '\\.\DISPLAY1' 1600 900 144 0 0
    Start-Sleep -Milliseconds 700
    $rcDuring1 = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dock2, [ref]$rcDuring1)
    $dock1600Bottom = $rcDuring1.Bottom
    $chg1Back = Set-DisplayMode '\\.\DISPLAY1' 1920 1080 144 0 0
    Start-Sleep -Milliseconds 700
    $rcAfter1 = New-Object Qa721Win+RECT; [void][Qa721Win]::GetWindowRect($dock2, [ref]$rcAfter1)
    $live2 = -not $app2.HasExited
    Write-Output ("E_RES_SWITCH: chg6=$chg6 chg6Back=$chg6Back chg1=$chg1 chg1Back=$chg1Back preBottom=$($rcPreRes.Bottom) during1600x900Bottom=$dock1600Bottom restored1080Bottom=$($rcAfter1.Bottom) appAlive=$live2")
  } finally {
    [void](Set-DisplayMode '\\.\DISPLAY6' 1440 900 60 1920 -58)
    [void](Set-DisplayMode '\\.\DISPLAY1' 1920 1080 144 0 0)
  }

  [void][Qa721Win]::PostMessage($dock2, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$app2.WaitForExit(5000)
  Write-Output "STAGE721_INTERACTIVE_MULTIMON_PASS"
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  if ($fsForm) { try { $fsForm.Close(); $fsForm.Dispose() } catch {} }
  if ($app1 -and -not $app1.HasExited) { Stop-Process -Id $app1.Id -Force -ErrorAction SilentlyContinue }
  if ($app2 -and -not $app2.HasExited) { Stop-Process -Id $app2.Id -Force -ErrorAction SilentlyContinue }
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 400
  $trayEnd = [Qa721Win]::FindWindow("Shell_TrayWnd", $null)
  $waEnd = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $orphEnd = @(Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("E_TEARDOWN: orphans=$orphEnd trayVisible=$([Qa721Win]::IsWindowVisible($trayEnd)) workArea=$($waEnd.Left),$($waEnd.Top),$($waEnd.Right),$($waEnd.Bottom)")
}
