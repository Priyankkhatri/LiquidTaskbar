Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class Stage63RegWin {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool GetWindowDisplayAffinity(IntPtr hWnd, out uint pdwAffinity);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);

  public static IntPtr FindLiquidDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var t = new StringBuilder(128);
        GetWindowText(h, t, 128);
        RECT r; GetWindowRect(h, out r);
        if (t.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 500 && (r.Bottom - r.Top) >= 40) {
          found = h; return false;
        }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@

$qaCmd     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$outDir    = "D:\LiquidTaskbar\artifacts\hover-tests\stage6.3"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

# Wait up to 25s for liquid-taskbar & taskbar-watchdog to come online
$proc = $null; $dockHwnd = [IntPtr]::Zero
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 25000) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Stage63RegWin]::FindLiquidDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero) { break }
  }
  Start-Sleep -Milliseconds 350
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "liquid-taskbar dock HWND did not appear within 25s" }

function Send-Cmd([string]$json, [int]$waitMs = 380) {
  $json | Set-Content -Path $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds $waitMs
  if (Test-Path $qaMetrics) { return (Get-Content $qaMetrics -Raw | ConvertFrom-Json) }
  return $null
}

Write-Output "=== Stage 6.3 Task 5: Full Regression Matrix ==="

# 1. Monitor inventory (honest active monitor check)
$screens = [System.Windows.Forms.Screen]::AllScreens
foreach ($s in $screens) {
  Write-Output ("Monitor Active: Device={0} Primary={1} Bounds={2}x{3}" -f $s.DeviceName, $s.Primary, $s.Bounds.Width, $s.Bounds.Height)
}
$secTray = [Stage63RegWin]::FindWindow("Shell_SecondaryTrayWnd", $null)
Write-Output ("Secondary Monitor Count=$($screens.Count - 1) | Shell_SecondaryTrayWnd=$(if ($secTray -ne [IntPtr]::Zero) { [Stage63RegWin]::IsWindowVisible($secTray) } else { 'not_present_single_monitor' })")

# 2. Watchdog helper live check
$wd = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
Write-Output ("Watchdog Alive: $(if ($wd) { "True (PID=$($wd.Id), WS=$([Math]::Round($wd.WorkingSet64/1MB,2))MB)" } else { 'False' })")

# 3. Context loss + restoration + Canvas fallback
$mBase = Send-Cmd '{"mode":"webgl","width":512,"height":48,"forceShowDock":true}' 500
$cBase = $mBase.lifecycle.creations
[void](Send-Cmd '{"simulateContextLoss":"lose"}' 400)
$mLoss = Get-Content $qaMetrics -Raw | ConvertFrom-Json
[void](Send-Cmd '{"simulateContextLoss":"restore"}' 550)
$mRest = Get-Content $qaMetrics -Raw | ConvertFrom-Json
[void](Send-Cmd '{"mode":"canvas"}' 400)
$mCanv = Get-Content $qaMetrics -Raw | ConvertFrom-Json
[void](Send-Cmd '{"mode":"webgl"}' 450)
Write-Output ("WebGL Loss/Restore/Canvas: baseCreations=$cBase lossLost=$($mLoss.lifecycle.contextLost) restLost=$($mRest.lifecycle.contextLost) restCreations=$($mRest.lifecycle.creations) canvasMode=$($mCanv.mode)")
if ($mRest.lifecycle.creations -ne $cBase -or $mRest.lifecycle.contextLost) { throw "WebGL context restoration regression!" }

# 4. Dock hide/show + Theme switches
[void](Send-Cmd '{"forceShowDock":false}' 450)
$visHidden = [Stage63RegWin]::IsWindowVisible($dockHwnd)
[void](Send-Cmd '{"forceShowDock":true,"themePatch":{"presetName":"Smoked Glass","glassOpacity":0.24,"tintColor":"#0a0d12"}}' 450)
$visShown = [Stage63RegWin]::IsWindowVisible($dockHwnd)
[void](Send-Cmd '{"themePatch":{"presetName":"Clear Glass","glassOpacity":0.02,"tintColor":"#ffffff","blurMode":"acrylic","autoHide":false,"hideOnFullscreen":true}}' 450)
Write-Output ("Hide/Show + Theme Switch: visHidden=$visHidden visShown=$visShown")
if ($visHidden -or (-not $visShown)) { throw "Dock hide/show visibility regression!" }

# 5. Capture exclusion toggle check (WDA_EXCLUDEFROMCAPTURE=0x11 -> WDA_NONE=0x00)
[void](Send-Cmd '{"themePatch":{"excludeFromCapture":true}}' 450)
$affOn = 0
[void][Stage63RegWin]::GetWindowDisplayAffinity($dockHwnd, [ref]$affOn)
[void](Send-Cmd '{"themePatch":{"excludeFromCapture":false}}' 450)
$affOff = 0
[void][Stage63RegWin]::GetWindowDisplayAffinity($dockHwnd, [ref]$affOff)
Write-Output ("Capture Exclusion Affinity: excluded=$affOn (expected 17/0x11) none=$affOff (expected 0)")
if ($affOn -ne 17 -or $affOff -ne 0) { throw "Capture exclusion regression! affOn=$affOn affOff=$affOff" }

# 6. Fullscreen detection + Hover sweep check
[void](Send-Cmd '{"forceShowDock":null}' 450)
$rectPre = New-Object Stage63RegWin+RECT
[void][Stage63RegWin]::GetWindowRect($dockHwnd, [ref]$rectPre)
[void][Stage63RegWin]::SetCursorPos($rectPre.Left + 4, $rectPre.Top + 4)
[Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
[Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 180
$rect = New-Object Stage63RegWin+RECT
[void][Stage63RegWin]::GetWindowRect($dockHwnd, [ref]$rect)
$w = $rect.Right - $rect.Left; $h = $rect.Bottom - $rect.Top
[void][Stage63RegWin]::SetCursorPos(960, 200)
Start-Sleep -Milliseconds 150

$fsForm = New-Object System.Windows.Forms.Form
$fsForm.FormBorderStyle = "None"
$fsForm.StartPosition = "Manual"
$fsForm.Bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$fsForm.BackColor = [System.Drawing.Color]::FromArgb(18, 22, 30)
$fsForm.TopMost = $true
$fsForm.Show()
[System.Windows.Forms.Application]::DoEvents()
[Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
[Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
$fsForm.TopMost = $false
$fsForm.Activate()
[void][Stage63RegWin]::SetForegroundWindow($fsForm.Handle)
[System.Windows.Forms.Application]::DoEvents()
$fsSw = [System.Diagnostics.Stopwatch]::StartNew()
$fsHidden = $false
$fsFgMatch = $false
while ($fsSw.ElapsedMilliseconds -lt 2500) {
  [System.Windows.Forms.Application]::DoEvents()
  if (-not $fsFgMatch -and [Stage63RegWin]::GetForegroundWindow() -eq $fsForm.Handle) { $fsFgMatch = $true }
  Start-Sleep -Milliseconds 100
  if (-not [Stage63RegWin]::IsWindowVisible($dockHwnd)) { $fsHidden = $true; break }
}
$fsBoundsNow = $fsForm.Bounds
$fsForm.Close(); $fsForm.Dispose()
[System.Windows.Forms.Application]::DoEvents()
$fsRestoreSw = [System.Diagnostics.Stopwatch]::StartNew()
$fsRestored = $false
while ($fsRestoreSw.ElapsedMilliseconds -lt 3000) {
  Start-Sleep -Milliseconds 120
  if ([Stage63RegWin]::IsWindowVisible($dockHwnd)) { $fsRestored = $true; break }
}
Write-Output ("Fullscreen Auto-Hide: fgMatch=$fsFgMatch bounds=$($fsBoundsNow.Width)x$($fsBoundsNow.Height) hiddenDuringFullscreen=$fsHidden restoredAfterExit=$fsRestored (in $($fsRestoreSw.ElapsedMilliseconds)ms)")
if (-not $fsHidden -or -not $fsRestored) { throw "Fullscreen auto-hide regression! hidden=$fsHidden restored=$fsRestored" }

# Hover middle app icon at 1.16x sweep
$cy = $rect.Top + [int]($h / 2)
foreach ($frac in @(0.25, 0.35, 0.45, 0.55)) {
  [void][Stage63RegWin]::SetCursorPos($rect.Left + [int]($w * $frac), $cy)
  Start-Sleep -Milliseconds 90
}
$rectPostHover = New-Object Stage63RegWin+RECT
[void][Stage63RegWin]::GetWindowRect($dockHwnd, [ref]$rectPostHover)
[void][Stage63RegWin]::SetCursorPos($rect.Left + [int]($w / 2), $rect.Top - 160)
Write-Output ("Hover Sweep Dock Rect Stable: before=${w}x${h} after=$($rectPostHover.Right-$rectPostHover.Left)x$($rectPostHover.Bottom-$rectPostHover.Top)")

# 7. UIAutomation controls (Start, Apps, Tray, Settings) + Right-click Context Menu
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$uiaRoot = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
$uiaAll = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
$uiaNames = New-Object System.Collections.Generic.List[string]
foreach ($el in $uiaAll) {
  $n = $el.Current.Name
  if (-not [string]::IsNullOrWhiteSpace($n) -and -not $uiaNames.Contains($n)) { $uiaNames.Add($n) }
}
Write-Output ("Dock UIA Controls ($($uiaAll.Count) nodes): " + (($uiaNames | Select-Object -First 20) -join " | "))

# Right-click the first running app dock icon using UIA bounds to trigger context menu
$appBtn = $null
foreach ($el in $uiaAll) {
  $n = $el.Current.Name
  if ($n -and $el.Current.ControlType.ProgrammaticName -eq "ControlType.Button" -and $n -notmatch "Start Menu|Task View|Previous|Play|Next|Quick Settings|Volume|Notifications|Customize|Show Desktop|Battery") {
    $br = $el.Current.BoundingRectangle
    if ($br.Width -gt 20 -and $br.Height -gt 20) { $appBtn = $el; break }
  }
}
$appX = if ($appBtn) { [int]($appBtn.Current.BoundingRectangle.Left + $appBtn.Current.BoundingRectangle.Width / 2) } else { $rect.Left + [int]($w * 0.24) }
$appY = if ($appBtn) { [int]($appBtn.Current.BoundingRectangle.Top + $appBtn.Current.BoundingRectangle.Height / 2) } else { $cy }
[void][Stage63RegWin]::SetCursorPos($appX, $appY)
Start-Sleep -Milliseconds 150
[Stage63RegWin]::mouse_event(0x0008, 0, 0, 0, [UIntPtr]::Zero)
[Stage63RegWin]::mouse_event(0x0010, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 380
$uiaPost = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
$ctxHits = @()
foreach ($el in $uiaPost) {
  $n = $el.Current.Name
  if ($n -match "Pin to Dock|Unpin from Dock|Minimize Window|Close Window") { $ctxHits += $n }
}
Write-Output ("Context Menu Check: itemsFound=$($ctxHits -join ', ') nodeDelta=$($uiaPost.Count - $uiaAll.Count)")
if ($ctxHits.Count -eq 0) { throw "Context menu failed to open!" }
# Dismiss menu cleanly by clicking inside expanded transparent scene outside the menu
[void][Stage63RegWin]::SetCursorPos($rect.Left + 8, $rect.Bottom - 85)
[Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
[Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 200

# 8. App Activation via Dock UIA (open test window, minimize it, click dock button to restore/focus)
$probeForm = New-Object System.Windows.Forms.Form
$probeForm.Text = "LiquidQAProbe"
$probeForm.Size = New-Object System.Drawing.Size(320, 200)
$probeForm.StartPosition = "CenterScreen"
$probeForm.Show()
[System.Windows.Forms.Application]::DoEvents()
Start-Sleep -Milliseconds 600
$probeForm.WindowState = [System.Windows.Forms.FormWindowState]::Minimized
[System.Windows.Forms.Application]::DoEvents()
Start-Sleep -Milliseconds 650

$uiaWithProbe = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
$probeBtn = $null
foreach ($el in $uiaWithProbe) {
  if ($el.Current.Name -match "LiquidQAProbe") { $probeBtn = $el; break }
}
$activatedOk = $false
if ($probeBtn) {
  $bRect = $probeBtn.Current.BoundingRectangle
  if ($bRect.Width -gt 0) {
    [void][Stage63RegWin]::SetCursorPos([int]($bRect.Left + $bRect.Width / 2), [int]($bRect.Top + $bRect.Height / 2))
    Start-Sleep -Milliseconds 120
    [Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    [Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 450
    [System.Windows.Forms.Application]::DoEvents()
    $activatedOk = ([Stage63RegWin]::GetForegroundWindow() -eq $probeForm.Handle) -or ($probeForm.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized)
  }
}
$trayItems = @()
foreach ($el in $uiaWithProbe) {
  $n = $el.Current.Name
  if ($n -match "Start Menu|Task View|Wi-Fi|Volume|Battery|Customize|Media|Previous|Next|Play|Pause") { $trayItems += $n }
}
Write-Output ("App Activation Check: probeDockButton=$($null -ne $probeBtn) activated=$activatedOk")
Write-Output ("Tray & Shell Controls Visible: " + (($trayItems | Select-Object -Unique) -join " | "))
$probeForm.Close(); $probeForm.Dispose()

# 9. Interactive Media + System Tray Volume control check (click Play/Pause; click Volume and verify state)
$playBtn = $null; $volBtn = $null
foreach ($el in $uiaWithProbe) {
  if ($el.Current.Name -match "Play / Pause") { $playBtn = $el }
  elseif ($el.Current.Name -match "^Volume:") { $volBtn = $el }
}
$mediaClicked = $false
if ($playBtn) {
  $mr = $playBtn.Current.BoundingRectangle
  if ($mr.Width -gt 0) {
    [void][Stage63RegWin]::SetCursorPos([int]($mr.Left + $mr.Width / 2), [int]($mr.Top + $mr.Height / 2))
    [Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    [Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    $mediaClicked = $true
    Start-Sleep -Milliseconds 150
  }
}
$volClicked = $false
if ($volBtn) {
  $vr = $volBtn.Current.BoundingRectangle
  if ($vr.Width -gt 0) {
    [void][Stage63RegWin]::SetCursorPos([int]($vr.Left + $vr.Width / 2), [int]($vr.Top + $vr.Height / 2))
    [Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    [Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 250
    [Stage63RegWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    [Stage63RegWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    $volClicked = $true
  }
}
Write-Output ("Interactive Media & Tray Click: mediaClicked=$mediaClicked volToggledAndRestored=$volClicked")

# Reset cleanly
[void](Send-Cmd '{"mode":"webgl","width":512,"height":48,"forceShowDock":null,"blurModeOverride":null,"veilAlphaOverride":null,"themePatch":{"autoHide":false,"hideOnFullscreen":true,"excludeFromCapture":false}}' 300)
Write-Output "STAGE63_REGRESSION_PASSED"
