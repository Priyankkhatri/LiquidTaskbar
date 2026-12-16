param(
  [int]$IdleSec = 300,
  [int]$InteractSec = 300,
  [int]$SoakSec = 900
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen active."
}

Add-Type @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class Stage71SoakWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lp);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hAfter, int x, int y, int w, int h, uint f);
  [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);

  public static IntPtr FindDock(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var sb = new StringBuilder(128); GetWindowText(h, sb, 128);
        if (sb.ToString() == "LiquidTaskbar") { found = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }

  public static int CountTooltips(uint pid) {
    int n = 0;
    EnumWindows((h, lp) => {
      if (!IsWindowVisible(h)) return true;
      var cls = new StringBuilder(128); GetClassName(h, cls, 128);
      if (cls.ToString() == "LiquidTaskbarTooltipClass") {
        uint p; GetWindowThreadProcessId(h, out p);
        if (p == pid) n++;
      }
      return true;
    }, IntPtr.Zero);
    return n;
  }
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\stage7.1"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$resultsJson = "$outDir\soak_results.json"

$proc = $null; $dockHwnd = [IntPtr]::Zero
$swFind = [System.Diagnostics.Stopwatch]::StartNew()
while ($swFind.ElapsedMilliseconds -lt 25000) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Stage71SoakWin]::FindDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Stage71SoakWin]::IsWindowVisible($dockHwnd)) { break }
  }
  Start-Sleep -Milliseconds 250
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "LiquidTaskbar HWND not found" }

# Keep display & system awake cleanly during non-interactive automated soak
[void][Stage71SoakWin]::SetThreadExecutionState([Convert]::ToUInt32("80000003", 16)) # ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED

$script:bgColor = [System.Drawing.Color]::FromArgb(14, 18, 28)
$bg = New-Object System.Windows.Forms.Form
$bg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$bg.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$bg.Bounds = New-Object System.Drawing.Rectangle(0, 960, 1920, 120)
$bg.ShowInTaskbar = $false
$bg.Add_Paint({
  param($s, $e)
  $e.Graphics.Clear($script:bgColor)
})
$bg.Show()
[void][Stage71SoakWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 960, 1920, 120, 0x0010)
[System.Windows.Forms.Application]::DoEvents()

function Send-Cmd([string]$json, [int]$waitMs = 150) {
  [System.IO.File]::WriteAllText($qaCmd, $json, [System.Text.Encoding]::ASCII)
  if ($waitMs -gt 0) { Start-Sleep -Milliseconds $waitMs }
}

function Read-QaMetrics {
  try {
    if (Test-Path $qaMetrics) {
      return (Get-Content $qaMetrics -Raw -ErrorAction Stop | ConvertFrom-Json)
    }
  } catch {}
  return $null
}

function Get-TreeSnapshot([int]$mainPid) {
  $pMain = Get-Process -Id $mainPid -ErrorAction Stop
  $cims = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$mainPid AND Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue)
  $pids = @($mainPid) + @($cims | ForEach-Object { [int]$_.ProcessId })
  $ws = 0L; $priv = 0L; $cpuMs = 0.0; $handles = 0; $threads = 0
  foreach ($id in $pids) {
    $pr = Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($pr) {
      $ws += $pr.WorkingSet64
      $priv += $pr.PrivateMemorySize64
      $cpuMs += $pr.TotalProcessorTime.TotalMilliseconds
      $handles += $pr.HandleCount
      $threads += $pr.Threads.Count
    }
  }
  $qm = Read-QaMetrics
  return [pscustomobject]@{
    wsMb = [Math]::Round($ws / 1MB, 2)
    privMb = [Math]::Round($priv / 1MB, 2)
    mainWsMb = [Math]::Round($pMain.WorkingSet64 / 1MB, 2)
    mainPrivMb = [Math]::Round($pMain.PrivateMemorySize64 / 1MB, 2)
    handles = $handles
    mainHandles = $pMain.HandleCount
    threads = $threads
    mainThreads = $pMain.Threads.Count
    wvCount = $cims.Count
    cpuMs = $cpuMs
    captureUs = if ($qm -and $null -ne $qm.captureUs) { [int]$qm.captureUs } else { $null }
    submitTotalUs = if ($qm -and $null -ne $qm.submitTotalUs) { [int]$qm.submitTotalUs } else { $null }
    gpuElapsedUs = if ($qm -and $null -ne $qm.gpuElapsedUs) { [int]$qm.gpuElapsedUs } else { $null }
    activeContexts = if ($qm -and $qm.lifecycle) { [int]$qm.lifecycle.activeContexts } else { $null }
    losses = if ($qm -and $qm.lifecycle) { [int]$qm.lifecycle.contextLosses } else { $null }
    restores = if ($qm -and $qm.lifecycle) { [int]$qm.lifecycle.restorations } else { $null }
    fboW = if ($qm -and $qm.lifecycle) { [int]$qm.lifecycle.fboW } else { $null }
    fboH = if ($qm -and $qm.lifecycle) { [int]$qm.lifecycle.fboH } else { $null }
  }
}

$report = [ordered]@{
  startedAt = (Get-Date).ToString("o")
  idle = $null
  interaction = $null
  soak = $null
}

try {
  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 500
  [void][Stage71SoakWin]::SetCursorPos(200, 500)
  Start-Sleep -Milliseconds 400

  # ============================================================
  # PHASE A: 5-MINUTE IDLE TEST
  # ============================================================
  Write-Output "=== PHASE A: ${IdleSec}s Idle Test ==="
  $idleSamples = @()
  $s0 = Get-TreeSnapshot $proc.Id
  $idleSamples += [pscustomobject]@{ tSec = 0; cpuPct = 0.0; snap = $s0 }
  Write-Output ("Idle t=0s: ws=$($s0.wsMb)MB priv=$($s0.privMb)MB h=$($s0.mainHandles)($($s0.handles)) t=$($s0.mainThreads)($($s0.threads)) ctx=$($s0.activeContexts) fbo=$($s0.fboW)x$($s0.fboH) capUs=$($s0.captureUs)")

  $swIdle = [System.Diagnostics.Stopwatch]::StartNew()
  $prevCpu = $s0.cpuMs; $prevMs = 0L
  $nextLog = 60
  while ($swIdle.Elapsed.TotalSeconds -lt $IdleSec) {
    Start-Sleep -Seconds 5
    $curSec = [int][Math]::Round($swIdle.Elapsed.TotalSeconds)
    if ($curSec -ge $nextLog -or $swIdle.Elapsed.TotalSeconds -ge $IdleSec) {
      $sn = Get-TreeSnapshot $proc.Id
      $dtMs = [Math]::Max(1, $swIdle.ElapsedMilliseconds - $prevMs)
      $cpuPct = [Math]::Round((($sn.cpuMs - $prevCpu) / ([Environment]::ProcessorCount * $dtMs)) * 100.0, 2)
      $prevCpu = $sn.cpuMs; $prevMs = $swIdle.ElapsedMilliseconds
      $idleSamples += [pscustomobject]@{ tSec = $curSec; cpuPct = $cpuPct; snap = $sn }
      Write-Output ("Idle t=${curSec}s: cpu=${cpuPct}% ws=$($sn.wsMb)MB priv=$($sn.privMb)MB h=$($sn.mainHandles)($($sn.handles)) t=$($sn.mainThreads)($($sn.threads)) ctx=$($sn.activeContexts) capUs=$($sn.captureUs)")
      $nextLog += 60
    }
  }
  $idleEnd = $idleSamples[-1].snap
  $idleAvgCpu = [Math]::Round((($idleEnd.cpuMs - $s0.cpuMs) / ([Environment]::ProcessorCount * [Math]::Max(1, $swIdle.ElapsedMilliseconds))) * 100.0, 2)
  $report.idle = [pscustomobject]@{
    durationSec = $IdleSec
    avgCpuPct = $idleAvgCpu
    baseline = $s0
    final = $idleEnd
    samples = $idleSamples
  }

  # ============================================================
  # PHASE B: 5-MINUTE ACTIVE INTERACTION TEST
  # ============================================================
  Write-Output "=== PHASE B: ${InteractSec}s Active Interaction Test ==="
  $intSamples = @()
  $i0 = Get-TreeSnapshot $proc.Id
  $intSamples += [pscustomobject]@{ tSec = 0; cpuPct = 0.0; snap = $i0 }
  $rect = New-Object Stage71SoakWin+RECT
  [void][Stage71SoakWin]::GetWindowRect($dockHwnd, [ref]$rect)
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)

  $counts = [ordered]@{
    hoverSweeps = 0; tooltipActivations = 0; contextMenusDismissed = 0
    themeSwitches = 0; rendererSwitches = 0; webglLosses = 0
    hideShows = 0; customizerToggles = 0; bgChanges = 0; failures = 0
  }
  $bgPalette = @(
    [System.Drawing.Color]::FromArgb(14, 18, 28),
    [System.Drawing.Color]::FromArgb(245, 247, 250),
    [System.Drawing.Color]::FromArgb(190, 24, 93),
    [System.Drawing.Color]::FromArgb(2, 132, 199),
    [System.Drawing.Color]::FromArgb(17, 24, 39)
  )
  $blurModes = @("acrylic", "blur", "none")

  $swInt = [System.Diagnostics.Stopwatch]::StartNew()
  $prevCpu = $i0.cpuMs; $prevMs = 0L
  $nextLog = 60
  $cycle = 0
  while ($swInt.Elapsed.TotalSeconds -lt $InteractSec) {
    $cycle++
    # 1. Rapid hover sweep across icons + direction reversal
    [void][Stage71SoakWin]::GetWindowRect($dockHwnd, [ref]$rect)
    $w = $rect.Right - $rect.Left
    $y = $rect.Top + [int](($rect.Bottom - $rect.Top) / 2)
    for ($p = 0; $p -le 10; $p++) {
      [void][Stage71SoakWin]::SetCursorPos($rect.Left + 30 + [int](($w - 60) * ($p / 10.0)), $y)
      [Stage71SoakWin]::mouse_event(0x0001, 1, 0, 0, [UIntPtr]::Zero)
      Start-Sleep -Milliseconds 16
    }
    for ($p = 10; $p -ge 0; $p--) {
      [void][Stage71SoakWin]::SetCursorPos($rect.Left + 30 + [int](($w - 60) * ($p / 10.0)), $y)
      [Stage71SoakWin]::mouse_event(0x0001, 1, 0, 0, [UIntPtr]::Zero)
      Start-Sleep -Milliseconds 16
    }
    $counts.hoverSweeps++

    # 2. Tooltip hover dwell & exit
    Start-Sleep -Milliseconds 430
    if ([Stage71SoakWin]::CountTooltips([uint32]$proc.Id) -ge 1) { $counts.tooltipActivations++ }
    [void][Stage71SoakWin]::SetCursorPos(200, 500)
    [Stage71SoakWin]::mouse_event(0x0001, 1, 1, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80

    # 3. Background color change
    $script:bgColor = $bgPalette[$cycle % $bgPalette.Count]
    $bg.Invalidate(); $bg.Update(); [System.Windows.Forms.Application]::DoEvents()
    $counts.bgChanges++

    # 4. Context menu open & WH_MOUSE_LL outside-click dismissal (every 2nd cycle)
    if ($cycle % 2 -eq 0) {
      $all = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
      $btn = $all | Where-Object { $_.Current.Name -and $_.Current.ControlType.ProgrammaticName -eq "ControlType.Button" -and $_.Current.Name -notmatch "Start Menu|Task View|Previous|Play|Next|Quick Settings|Volume|Notifications|Customize|Show Desktop|%" } | Select-Object -First 1
      if ($btn) {
        $br = $btn.Current.BoundingRectangle
        [void][Stage71SoakWin]::SetCursorPos([int]($br.Left + $br.Width / 2), [int]($br.Top + $br.Height / 2))
        [Stage71SoakWin]::mouse_event(0x0008, 0, 0, 0, [UIntPtr]::Zero); [Stage71SoakWin]::mouse_event(0x0010, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 220
        [void][Stage71SoakWin]::SetCursorPos(200, 420)
        [Stage71SoakWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); [Stage71SoakWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 240
        $post = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
        $rem = @($post | Where-Object { $_.Current.Name -match "Pin to Dock|Unpin from Dock|Close Window" }).Count
        if ($rem -eq 0) { $counts.contextMenusDismissed++ } else { $counts.failures++ }
      }
    }

    # 5. Theme/Blur switch, Renderer switch, WebGL context loss/restore, Hide/Show, Customizer toggle
    $bm = $blurModes[$cycle % 3]
    Send-Cmd "{`"blurModeOverride`":`"$bm`"}" 140
    $counts.themeSwitches++

    if ($cycle % 3 -eq 0) {
      Send-Cmd '{"mode":"canvas"}' 180
      Send-Cmd '{"mode":"webgl"}' 220
      $counts.rendererSwitches++
    }
    if ($cycle % 4 -eq 0) {
      Send-Cmd '{"simulateContextLoss":"lose"}' 180
      Send-Cmd '{"simulateContextLoss":"restore"}' 220
      $counts.webglLosses++
    }
    if ($cycle % 5 -eq 0) {
      Send-Cmd '{"forceShowDock":false}' 340
      Send-Cmd '{"forceShowDock":true}' 180
      $counts.hideShows++
    }
    if ($cycle % 6 -eq 0) {
      $allc = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
      $cb = $allc | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
      if ($cb) {
        $cbr = $cb.Current.BoundingRectangle
        [void][Stage71SoakWin]::SetCursorPos([int]($cbr.Left + $cbr.Width / 2), [int]($cbr.Top + $cbr.Height / 2))
        [Stage71SoakWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); [Stage71SoakWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 260
        $allc2 = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
        $cb2 = $allc2 | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
        if ($cb2) {
          $cbr2 = $cb2.Current.BoundingRectangle
          [void][Stage71SoakWin]::SetCursorPos([int]($cbr2.Left + $cbr2.Width / 2), [int]($cbr2.Top + $cbr2.Height / 2))
          [Stage71SoakWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); [Stage71SoakWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
          Start-Sleep -Milliseconds 220
          $counts.customizerToggles++
        }
      }
    }

    $curSec = [int][Math]::Round($swInt.Elapsed.TotalSeconds)
    if ($curSec -ge $nextLog -or $swInt.Elapsed.TotalSeconds -ge $InteractSec) {
      $sn = Get-TreeSnapshot $proc.Id
      $dtMs = [Math]::Max(1, $swInt.ElapsedMilliseconds - $prevMs)
      $cpuPct = [Math]::Round((($sn.cpuMs - $prevCpu) / ([Environment]::ProcessorCount * $dtMs)) * 100.0, 2)
      $prevCpu = $sn.cpuMs; $prevMs = $swInt.ElapsedMilliseconds
      $intSamples += [pscustomobject]@{ tSec = $curSec; cpuPct = $cpuPct; snap = $sn }
      Write-Output ("Interact t=${curSec}s: cpu=${cpuPct}% ws=$($sn.wsMb)MB priv=$($sn.privMb)MB h=$($sn.mainHandles)($($sn.handles)) t=$($sn.mainThreads)($($sn.threads)) ctx=$($sn.activeContexts) losses=$($sn.losses)/$($sn.restores)")
      $nextLog += 60
    }
  }
  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":true}' 250
  [void][Stage71SoakWin]::SetCursorPos(200, 500)
  $intEnd = $intSamples[-1].snap
  $intAvgCpu = [Math]::Round((($intEnd.cpuMs - $i0.cpuMs) / ([Environment]::ProcessorCount * [Math]::Max(1, $swInt.ElapsedMilliseconds))) * 100.0, 2)
  $report.interaction = [pscustomobject]@{
    durationSec = $InteractSec
    avgCpuPct = $intAvgCpu
    actions = $counts
    baseline = $i0
    final = $intEnd
    samples = $intSamples
  }

  # ============================================================
  # PHASE C: 15-MINUTE CONTINUOUS RUNTIME SOAK
  # ============================================================
  Write-Output "=== PHASE C: ${SoakSec}s Continuous Runtime Soak ==="
  $soakSamples = @()
  $k0 = Get-TreeSnapshot $proc.Id
  $soakSamples += [pscustomobject]@{ tSec = 0; cpuPct = 0.0; snap = $k0 }
  Write-Output ("Soak t=0s: ws=$($k0.wsMb)MB priv=$($k0.privMb)MB h=$($k0.mainHandles)($($k0.handles)) t=$($k0.mainThreads)($($k0.threads)) ctx=$($k0.activeContexts) capUs=$($k0.captureUs)")

  $swSoak = [System.Diagnostics.Stopwatch]::StartNew()
  $prevCpu = $k0.cpuMs; $prevMs = 0L
  $nextLog = 180
  $bgTick = 0
  while ($swSoak.Elapsed.TotalSeconds -lt $SoakSec) {
    Start-Sleep -Seconds 15
    $bgTick++
    $script:bgColor = $bgPalette[$bgTick % $bgPalette.Count]
    $bg.Invalidate(); $bg.Update(); [System.Windows.Forms.Application]::DoEvents()
    $curSec = [int][Math]::Round($swSoak.Elapsed.TotalSeconds)
    if ($curSec -ge $nextLog -or $swSoak.Elapsed.TotalSeconds -ge $SoakSec) {
      $sn = Get-TreeSnapshot $proc.Id
      $dtMs = [Math]::Max(1, $swSoak.ElapsedMilliseconds - $prevMs)
      $cpuPct = [Math]::Round((($sn.cpuMs - $prevCpu) / ([Environment]::ProcessorCount * $dtMs)) * 100.0, 2)
      $prevCpu = $sn.cpuMs; $prevMs = $swSoak.ElapsedMilliseconds
      $soakSamples += [pscustomobject]@{ tSec = $curSec; cpuPct = $cpuPct; snap = $sn }
      Write-Output ("Soak t=${curSec}s: cpu=${cpuPct}% ws=$($sn.wsMb)MB priv=$($sn.privMb)MB h=$($sn.mainHandles)($($sn.handles)) t=$($sn.mainThreads)($($sn.threads)) ctx=$($sn.activeContexts) fbo=$($sn.fboW)x$($sn.fboH) capUs=$($sn.captureUs) gpuUs=$($sn.gpuElapsedUs)")
      $nextLog += 180
    }
  }
  $soakEnd = $soakSamples[-1].snap
  $soakAvgCpu = [Math]::Round((($soakEnd.cpuMs - $k0.cpuMs) / ([Environment]::ProcessorCount * [Math]::Max(1, $swSoak.ElapsedMilliseconds))) * 100.0, 2)
  $report.soak = [pscustomobject]@{
    durationSec = $SoakSec
    avgCpuPct = $soakAvgCpu
    baseline = $k0
    final = $soakEnd
    samples = $soakSamples
  }

  $report.finishedAt = (Get-Date).ToString("o")
  $report | ConvertTo-Json -Depth 8 | Set-Content -Path $resultsJson -Encoding UTF8
  Write-Output "STAGE71_EXTENDED_SOAK_COMPLETE"
} finally {
  [void][Stage71SoakWin]::SetThreadExecutionState([Convert]::ToUInt32("80000000", 16)) # Restore normal ES_CONTINUOUS
  Send-Cmd '{"mode":"webgl","blurModeOverride":null,"forceShowDock":null,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 150
  $bg.Close(); $bg.Dispose()
}
