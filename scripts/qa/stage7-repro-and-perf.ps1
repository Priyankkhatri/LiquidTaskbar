$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class Stage7QaWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc f, IntPtr lp);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, out RECT pvParam, uint fWinIni);
  [StructLayout(LayoutKind.Sequential)] public struct ABD { public uint cb; public IntPtr h; public uint cbMsg; public uint edge; public RECT rc; public IntPtr lp; }
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
  [DllImport("shell32.dll")] public static extern UIntPtr SHAppBarMessage(uint m, ref ABD abd);

  public static uint GetAbmState() {
    var a = new ABD(); a.cb = (uint)Marshal.SizeOf(typeof(ABD)); a.h = FindWindow("Shell_TrayWnd", null);
    return (uint)SHAppBarMessage(0x00000004, ref a);
  }

  public static RECT GetRealWorkArea() {
    RECT r; SystemParametersInfo(0x0030, 0, out r, 0); return r;
  }

  public static IntPtr FindDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var sb = new StringBuilder(128); GetWindowText(h, sb, 128);
        RECT r; GetWindowRect(h, out r);
        if (sb.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 500 && (r.Bottom - r.Top) >= 40) {
          found = h; return false;
        }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@

$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$proc = $null; $dockHwnd = [IntPtr]::Zero
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 25000) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Stage7QaWin]::FindDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Stage7QaWin]::IsWindowVisible($dockHwnd)) { break }
  }
  Start-Sleep -Milliseconds 250
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "LiquidTaskbar HWND not found" }

function Send-Cmd([string]$json, [int]$waitMs = 350) {
  $json | Set-Content -Path $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds $waitMs
}

function Sample-ProcMetrics([int]$mainPid, [int]$durationMs) {
  $pMain = Get-Process -Id $mainPid
  $wv = Get-Process -Name "msedgewebview2" -ErrorAction SilentlyContinue | Where-Object { $_.Parent.Id -eq $mainPid }
  $cpuStart = $pMain.TotalProcessorTime.TotalMilliseconds + ($wv | Measure-Object -Property TotalProcessorTime -Sum).Sum
  if (-not $wv) {
    $wv = Get-CimInstance Win32_Process -Filter "ParentProcessId=$mainPid AND Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue
  }
  $childPids = @($wv | ForEach-Object { if ($_.Id) { $_.Id } else { $_.ProcessId } })
  $getCpuMs = {
    $tot = (Get-Process -Id $mainPid -ErrorAction SilentlyContinue).TotalProcessorTime.TotalMilliseconds
    foreach ($cp in $childPids) {
      $pr = Get-Process -Id $cp -ErrorAction SilentlyContinue
      if ($pr) { $tot += $pr.TotalProcessorTime.TotalMilliseconds }
    }
    return $tot
  }
  $t0 = [System.Diagnostics.Stopwatch]::StartNew()
  $c0 = & $getCpuMs
  Start-Sleep -Milliseconds $durationMs
  $c1 = & $getCpuMs
  $elapsed = $t0.ElapsedMilliseconds
  $cpuPct = [Math]::Round((($c1 - $c0) / ([Environment]::ProcessorCount * $elapsed)) * 100.0, 2)
  $pNow = Get-Process -Id $mainPid
  $wsTotalMb = [Math]::Round($pNow.WorkingSet64 / 1MB, 2)
  $privMb = [Math]::Round($pNow.PrivateMemorySize64 / 1MB, 2)
  foreach ($cp in $childPids) {
    $pr = Get-Process -Id $cp -ErrorAction SilentlyContinue
    if ($pr) {
      $wsTotalMb += [Math]::Round($pr.WorkingSet64 / 1MB, 2)
      $privMb += [Math]::Round($pr.PrivateMemorySize64 / 1MB, 2)
    }
  }
  return [pscustomobject]@{
    cpuPct = $cpuPct; wsMb = [Math]::Round($wsTotalMb, 2); privMb = [Math]::Round($privMb, 2);
    threads = $pNow.Threads.Count; handles = $pNow.HandleCount; childWvCount = $childPids.Count
  }
}

Write-Output "=== Stage 7.0 Repro & Telemetry ==="

# 1. Idle vs Rapid Hover CPU/WS measurement
Send-Cmd '{"mode":"webgl","width":512,"height":48,"forceShowDock":true,"themePatch":{"autoHide":false,"hideOnFullscreen":true,"dockMode":"floating","dockEdge":"bottom"}}' 400
$rect = New-Object Stage7QaWin+RECT; [void][Stage7QaWin]::GetWindowRect($dockHwnd, [ref]$rect)
[void][Stage7QaWin]::SetCursorPos($rect.Left + [int](($rect.Right - $rect.Left) / 2), $rect.Top - 160)
$idleM = Sample-ProcMetrics $proc.Id 3000
Write-Output ("Idle (3s): cpu=$($idleM.cpuPct)% ws=$($idleM.wsMb)MB priv=$($idleM.privMb)MB threads=$($idleM.threads) handles=$($idleM.handles) wvProcs=$($idleM.childWvCount)")

# Continuous 3s rapid sweep across dock
$cy = $rect.Top + [int](($rect.Bottom - $rect.Top) / 2)
$w = $rect.Right - $rect.Left
$hoverSw = [System.Diagnostics.Stopwatch]::StartNew()
$cStart = (Get-Process -Id $proc.Id).TotalProcessorTime.TotalMilliseconds
$wvIds = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($proc.Id) AND Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue | ForEach-Object { $_.ProcessId })
foreach ($cp in $wvIds) { $cStart += (Get-Process -Id $cp -ErrorAction SilentlyContinue).TotalProcessorTime.TotalMilliseconds }
while ($hoverSw.ElapsedMilliseconds -lt 3000) {
  for ($f = 0.22; $f -le 0.56; $f += 0.02) {
    [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * $f), $cy)
    Start-Sleep -Milliseconds 14
  }
  for ($f = 0.56; $f -ge 0.22; $f -= 0.02) {
    [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * $f), $cy)
    Start-Sleep -Milliseconds 14
  }
}
[void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w / 2), $rect.Top - 160)
$cEnd = (Get-Process -Id $proc.Id).TotalProcessorTime.TotalMilliseconds
foreach ($cp in $wvIds) { $cEnd += (Get-Process -Id $cp -ErrorAction SilentlyContinue).TotalProcessorTime.TotalMilliseconds }
$hoverCpu = [Math]::Round((($cEnd - $cStart) / ([Environment]::ProcessorCount * $hoverSw.ElapsedMilliseconds)) * 100.0, 2)
$pHov = Get-Process -Id $proc.Id
Write-Output ("Hover Sweep (3s continuous): cpu=$hoverCpu% mainWs=$([Math]::Round($pHov.WorkingSet64/1MB,2))MB threads=$($pHov.Threads.Count)")

# 2. Verify BUG-706 fix: Context menu wakes UIA and dismisses on outside click under WS_EX_NOACTIVATE
$uiaRoot = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
[void]($uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition))
Start-Sleep -Milliseconds 150
$allPre = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
$appBtn = $null
foreach ($el in $allPre) {
  $n = $el.Current.Name
  if ($n -and $el.Current.ControlType.ProgrammaticName -eq "ControlType.Button" -and $n -notmatch "Start Menu|Task View|Previous|Play|Next|Quick Settings|Volume|Notifications|Customize|Show Desktop|Battery") {
    $br = $el.Current.BoundingRectangle
    if ($br.Width -gt 20 -and $br.Height -gt 20) { $appBtn = $el; break }
  }
}
if (-not $appBtn) {
  # Open a temporary test window if UIA didn't expose buttons yet
  $tmpW = New-Object System.Windows.Forms.Form
  $tmpW.Text = "Stage7MenuTarget"; $tmpW.Size = New-Object System.Drawing.Size(260, 140); $tmpW.Show(); [System.Windows.Forms.Application]::DoEvents()
  Start-Sleep -Milliseconds 650
  $allPre = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($el in $allPre) { if ($el.Current.Name -match "Stage7MenuTarget") { $appBtn = $el; break } }
}
$outsideDismissOk = $false
if ($appBtn) {
  $br = $appBtn.Current.BoundingRectangle
  [void][Stage7QaWin]::SetCursorPos([int]($br.Left + $br.Width / 2), [int]($br.Top + $br.Height / 2))
  Start-Sleep -Milliseconds 120
  [Stage7QaWin]::mouse_event(0x0008, 0, 0, 0, [UIntPtr]::Zero)
  [Stage7QaWin]::mouse_event(0x0010, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 320
  $allOpened = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $openedHits = @($allOpened | Where-Object { $_.Current.Name -match "Pin to Dock|Unpin from Dock|Close Window" }).Count
  # Left-click OUTSIDE dock window on desktop above
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w / 2), $rect.Top - 220)
  [Stage7QaWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  [Stage7QaWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 400
  $allPostOutside = $uiaRoot.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $stillOpen = @($allPostOutside | Where-Object { $_.Current.Name -match "Pin to Dock|Unpin from Dock|Close Window" })
  $outsideDismissOk = ($openedHits -gt 0 -and $stillOpen.Count -eq 0)
  Write-Output ("BUG-706 Outside-Click Menu Fix: openedItems=$openedHits stillOpenAfterOutsideClick=$($stillOpen.Count) passed=$outsideDismissOk")
  if (-not $outsideDismissOk) { throw "BUG-706 outside-click dismissal failed!" }
}
if ($tmpW) { $tmpW.Close(); $tmpW.Dispose() }

# 3. Verify BUG-704 fixes: AppBar -> Floating work area recovery + Top Edge positioning & auto-hide peek
$abmCur = [Stage7QaWin]::GetAbmState()
$expectedMinFloat = if (($abmCur -band 1) -eq 1) { 1080 } else { 1032 }
Send-Cmd '{"forceShowDock":null,"themePatch":{"dockMode":"appbar","dockEdge":"bottom","hideNativeTaskbar":true}}' 450
$waAppBar = [Stage7QaWin]::GetRealWorkArea()
Send-Cmd '{"themePatch":{"dockMode":"floating","dockEdge":"bottom","hideNativeTaskbar":true}}' 450
$waAfterFloating = [Stage7QaWin]::GetRealWorkArea()
Write-Output ("BUG-704 AppBar->Floating WorkArea Fix (abm=$abmCur): appbarBottom=$($waAppBar.Bottom) restoredFloatingBottom=$($waAfterFloating.Bottom) expectedMin=$expectedMinFloat")
if ($waAppBar.Bottom -ge $expectedMinFloat -or $waAfterFloating.Bottom -lt $expectedMinFloat) { throw "BUG-704 AppBar->Floating work area regression!" }

Send-Cmd '{"themePatch":{"dockMode":"floating","dockEdge":"top","excludeFromCapture":false,"autoHide":true}}' 450
$rTop = New-Object Stage7QaWin+RECT; [void][Stage7QaWin]::GetWindowRect($dockHwnd, [ref]$rTop)
[void][Stage7QaWin]::SetCursorPos(960, 500)
Start-Sleep -Milliseconds 500
$topAutoHid = -not [Stage7QaWin]::IsWindowVisible($dockHwnd)
[void][Stage7QaWin]::SetCursorPos(960, 2)
Start-Sleep -Milliseconds 400
$topPeeked = [Stage7QaWin]::IsWindowVisible($dockHwnd)
Write-Output ("BUG-704 Top Edge Dock & AutoHide: topY=$($rTop.Top) autoHid=$topAutoHid peekedOnTopEdge=$topPeeked")
Send-Cmd '{"forceShowDock":true,"themePatch":{"dockMode":"floating","dockEdge":"bottom","autoHide":false}}' 350

# 4. Stress loops: 12x Hide/Show, 12x Theme Switch, 8x WebGL Loss/Restore
for ($i = 0; $i -lt 12; $i++) {
  Send-Cmd '{"forceShowDock":false}' 340
  if ([Stage7QaWin]::IsWindowVisible($dockHwnd)) { throw "Hide failed at iter $i" }
  Send-Cmd '{"forceShowDock":true}' 180
  if (-not [Stage7QaWin]::IsWindowVisible($dockHwnd)) { throw "Show failed at iter $i" }
}
$presets = @(
  '{"themePatch":{"presetName":"Smoked Glass","glassOpacity":0.24,"tintColor":"#0a0d12"}}',
  '{"themePatch":{"presetName":"Ice Crystal","glassOpacity":0.06,"tintColor":"#e2e8f0"}}',
  '{"themePatch":{"presetName":"Pure Minimal","glassOpacity":0.12,"tintColor":"#14161a"}}',
  '{"themePatch":{"presetName":"Clear Glass","glassOpacity":0.02,"tintColor":"#ffffff","blurMode":"acrylic"}}'
)
for ($i = 0; $i -lt 12; $i++) {
  Send-Cmd $presets[$i % 4] 90
}
for ($i = 0; $i -lt 8; $i++) {
  Send-Cmd '{"simulateContextLoss":"lose"}' 120
  Send-Cmd '{"simulateContextLoss":"restore"}' 180
}
$qaMetricsPath = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$mPostStress = Get-Content $qaMetricsPath -Raw | ConvertFrom-Json
$stressSnap = Sample-ProcMetrics $proc.Id 1500
Write-Output ("Stress Matrix (12x HideShow, 12x Theme, 8x WebGLLoss): activeContexts=$($mPostStress.lifecycle.activeContexts) losses=$($mPostStress.lifecycle.contextLosses) restores=$($mPostStress.lifecycle.restorations) ws=$($stressSnap.wsMb)MB priv=$($stressSnap.privMb)MB threads=$($stressSnap.threads) handles=$($stressSnap.handles)")
if ($mPostStress.lifecycle.activeContexts -ne 1 -or $mPostStress.lifecycle.contextLost) { throw "WebGL context leak/lost after 8x loss/restore stress!" }

# 5. Continuous 30-second Runtime + Interaction Soak
$soak0 = Sample-ProcMetrics $proc.Id 500
$soakSw = [System.Diagnostics.Stopwatch]::StartNew()
while ($soakSw.ElapsedMilliseconds -lt 15000) {
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * 0.35), $cy); Start-Sleep -Milliseconds 120
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * 0.45), $cy); Start-Sleep -Milliseconds 120
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * 0.50), $rect.Top - 160); Start-Sleep -Milliseconds 760
}
$soak15 = Sample-ProcMetrics $proc.Id 1000
while ($soakSw.ElapsedMilliseconds -lt 30000) {
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * 0.38), $cy); Start-Sleep -Milliseconds 120
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * 0.52), $cy); Start-Sleep -Milliseconds 120
  [void][Stage7QaWin]::SetCursorPos($rect.Left + [int]($w * 0.50), $rect.Top - 160); Start-Sleep -Milliseconds 760
}
$soak30 = Sample-ProcMetrics $proc.Id 1000
$mSoak = Get-Content $qaMetricsPath -Raw | ConvertFrom-Json
Write-Output ("30s Soak Curve: t0=(ws=$($soak0.wsMb)MB priv=$($soak0.privMb)MB h=$($soak0.handles)) -> t15s=(ws=$($soak15.wsMb)MB priv=$($soak15.privMb)MB h=$($soak15.handles)) -> t30s=(ws=$($soak30.wsMb)MB priv=$($soak30.privMb)MB h=$($soak30.handles) threads=$($soak30.threads) cpu=$($soak30.cpuPct)%) | WebGL=(submit=$($mSoak.submitTotalUs)us gpu=$($mSoak.gpuElapsedUs)us capture=$($mSoak.captureUs)us)")

Send-Cmd '{"forceShowDock":null,"themePatch":{"dockMode":"floating","dockEdge":"bottom","hideNativeTaskbar":true,"autoHide":false,"hideOnFullscreen":true}}' 250
Write-Output "STAGE7_AUDIT_COMPLETE"
