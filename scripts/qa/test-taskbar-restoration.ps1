$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class ResQaWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct APPBARDATA {
    public int cbSize; public IntPtr hWnd; public uint uCallbackMessage; public uint uEdge; public RECT rc; public IntPtr lParam;
  }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct MONITORINFOEX {
    public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string szDevice;
  }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool GetMonitorInfo(IntPtr hm, ref MONITORINFOEX mi);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("shell32.dll")] public static extern IntPtr SHAppBarMessage(uint msg, ref APPBARDATA abd);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref RECT pvParam, uint fWinIni);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool TerminateProcess(IntPtr hProc, uint exitCode);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool CloseHandle(IntPtr h);

  public static uint GetAbmState() {
    var a = new APPBARDATA { cbSize = Marshal.SizeOf(typeof(APPBARDATA)) };
    return (uint)SHAppBarMessage(4, ref a).ToInt64();
  }
  public static void SetAbmState(uint st) {
    var a = new APPBARDATA { cbSize = Marshal.SizeOf(typeof(APPBARDATA)), lParam = (IntPtr)st };
    SHAppBarMessage(10, ref a);
  }
  public static RECT GetWorkArea() {
    RECT r = new RECT(); SystemParametersInfo(0x0030, 0, ref r, 0); return r;
  }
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
  public static List<Dictionary<string, object>> SnapshotTrays() {
    var list = new List<Dictionary<string, object>>();
    EnumWindows((h, l) => {
      var c = new StringBuilder(128); GetClassName(h, c, 128);
      var cls = c.ToString();
      if (cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd") {
        uint pid; GetWindowThreadProcessId(h, out pid);
        RECT wr; GetWindowRect(h, out wr);
        var hm = MonitorFromWindow(h, 2);
        var mi = new MONITORINFOEX(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
        GetMonitorInfo(hm, ref mi);
        var d = new Dictionary<string, object>();
        d["className"] = cls;
        d["hwnd"] = h.ToInt64();
        d["valid"] = IsWindow(h);
        d["visible"] = IsWindowVisible(h);
        d["explorerPid"] = (int)pid;
        d["monitor"] = mi.szDevice;
        d["monRect"] = string.Format("{0},{1},{2},{3}", mi.rcMonitor.Left, mi.rcMonitor.Top, mi.rcMonitor.Right, mi.rcMonitor.Bottom);
        d["monWork"] = string.Format("{0},{1},{2},{3}", mi.rcWork.Left, mi.rcWork.Top, mi.rcWork.Right, mi.rcWork.Bottom);
        d["trayRect"] = string.Format("{0},{1},{2},{3}", wr.Left, wr.Top, wr.Right, wr.Bottom);
        list.Add(d);
      }
      return true;
    }, IntPtr.Zero);
    return list;
  }
  public static bool ForceKill(uint pid) {
    IntPtr h = OpenProcess(0x0001 | 0x1000, false, pid);
    if (h == IntPtr.Zero) return false;
    bool ok = TerminateProcess(h, 9);
    CloseHandle(h);
    return ok;
  }
}
"@

$pkgDir = "D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64"
$pkgExe = "$pkgDir\liquid-taskbar.exe"
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"
$outDir = "D:\LiquidTaskbar\artifacts\restoration"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

function Capture-VirtualDesktop([string]$path) {
  $v = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $v.Width, $v.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($v.Left, $v.Top, 0, 0, $bmp.Size)
  $g.Dispose()
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
}

function Get-DiagSnapshot([string]$label) {
  $trays = [ResQaWin]::SnapshotTrays()
  $wa = [ResQaWin]::GetWorkArea()
  $abm = [ResQaWin]::GetAbmState()
  $lt = @(Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
  $wd = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
  return [ordered]@{
    step = $label
    abmState = $abm
    workArea = "$($wa.Left),$($wa.Top),$($wa.Right),$($wa.Bottom)"
    liquidPids = $lt
    watchdogPids = $wd
    trays = $trays
  }
}

function Start-AndWaitActive([string]$exe, [string]$workDir, [bool]$expectHidden = $true) {
  $proc = Start-Process $exe -WorkingDirectory $workDir -PassThru
  $dock = [IntPtr]::Zero
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 20000) {
    if ($dock -eq [IntPtr]::Zero) { $dock = [ResQaWin]::FindDock([uint32]$proc.Id) }
    $wdOk = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count -ge 1
    $h1 = [ResQaWin]::FindWindow("Shell_TrayWnd", $null)
    $trayHidden = ($h1 -ne [IntPtr]::Zero) -and (-not [ResQaWin]::IsWindowVisible($h1))
    if ($dock -ne [IntPtr]::Zero -and [ResQaWin]::IsWindowVisible($dock)) {
      if (-not $expectHidden) { Start-Sleep -Milliseconds 600; break }
      if ($wdOk -and $trayHidden) { break }
    }
    Start-Sleep -Milliseconds 120
  }
  Start-Sleep -Milliseconds 350
  return @{ proc = $proc; dock = $dock }
}

$origAbm = [ResQaWin]::GetAbmState()
$report = New-Object System.Collections.ArrayList

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500
if (-not [ResQaWin]::IsWindowVisible([ResQaWin]::FindWindow("Shell_TrayWnd", $null))) {
  throw "Precondition failed: primary Shell_TrayWnd not visible before QA start"
}

try {
  [void]$report.Add((Get-DiagSnapshot "baseline"))

  # === TEST 1: Normal Exit (Packaged Release) ===
  $t1 = Start-AndWaitActive $pkgExe $pkgDir $true
  $t1Active = Get-DiagSnapshot "test1_active"
  [void]$report.Add($t1Active)
  Capture-VirtualDesktop "$outDir\test1_active_both_displays.png"
  [void][ResQaWin]::PostMessage($t1.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  $t1Exited = $t1.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 500
  $t1After = Get-DiagSnapshot "test1_after_normal_exit"
  [void]$report.Add($t1After)
  Capture-VirtualDesktop "$outDir\test1_after_normal_exit_both_displays.png"
  $t1Pri = $t1After.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1
  $t1Sec = $t1After.trays | Where-Object { $_.className -eq "Shell_SecondaryTrayWnd" } | Select-Object -First 1
  Write-Output ("TEST1_NORMAL_EXIT: exited=$t1Exited exitCode=$($t1.proc.ExitCode) priVis=$($t1Pri.visible) secVis=$($t1Sec.visible) wa=$($t1After.workArea) secWork=$($t1Sec.monWork) abm=$($t1After.abmState) orphans=$($t1After.liquidPids.Count + $t1After.watchdogPids.Count)")
  if (-not ($t1Exited -and $t1Pri.visible -and $t1Sec.visible)) {
    throw "TEST1 failed: both primary and secondary native taskbars must be visible after normal exit"
  }

  # === TEST 2: Forced Termination (TerminateProcess) ===
  $t2 = Start-AndWaitActive $pkgExe $pkgDir $true
  $killed = [ResQaWin]::ForceKill([uint32]$t2.proc.Id)
  [void]$t2.proc.WaitForExit(3000)
  $swRec = [System.Diagnostics.Stopwatch]::StartNew()
  $recOk = $false
  while ($swRec.ElapsedMilliseconds -lt 4000) {
    $h1 = [ResQaWin]::FindWindow("Shell_TrayWnd", $null)
    $waNow = [ResQaWin]::GetWorkArea()
    $orph = @(Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue).Count
    if ([ResQaWin]::IsWindowVisible($h1) -and $waNow.Bottom -eq 1032 -and $orph -eq 0) { $recOk = $true; break }
    Start-Sleep -Milliseconds 35
  }
  $recMs = $swRec.ElapsedMilliseconds
  $t2After = Get-DiagSnapshot "test2_after_forced_termination"
  [void]$report.Add($t2After)
  Capture-VirtualDesktop "$outDir\test2_after_forced_term_both_displays.png"
  $t2Pri = $t2After.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1
  $t2Sec = $t2After.trays | Where-Object { $_.className -eq "Shell_SecondaryTrayWnd" } | Select-Object -First 1
  Write-Output ("TEST2_FORCED_TERM: killed=$killed recovered=$recOk elapsedMs=$recMs priVis=$($t2Pri.visible) secVis=$($t2Sec.visible) wa=$($t2After.workArea) secWork=$($t2Sec.monWork) abm=$($t2After.abmState) orphans=$($t2After.liquidPids.Count + $t2After.watchdogPids.Count)")
  if (-not ($recOk -and $t2Pri.visible -and $t2Sec.visible)) {
    throw "TEST2 failed: both primary and secondary native taskbars must be restored after forced termination"
  }

  # === TEST 3: Primary / Secondary Consistency ===
  $t3 = Start-AndWaitActive $pkgExe $pkgDir $true
  $t3Snap = Get-DiagSnapshot "test3_active_consistency"
  [void]$report.Add($t3Snap)
  $t3Pri = $t3Snap.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1
  $t3Sec = $t3Snap.trays | Where-Object { $_.className -eq "Shell_SecondaryTrayWnd" } | Select-Object -First 1
  [void][ResQaWin]::PostMessage($t3.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$t3.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 400
  $t3After = Get-DiagSnapshot "test3_after_exit"
  [void]$report.Add($t3After)
  $t3SecAfter = $t3After.trays | Where-Object { $_.className -eq "Shell_SecondaryTrayWnd" } | Select-Object -First 1
  Write-Output ("TEST3_CONSISTENCY: priActiveVis=$($t3Pri.visible) priMon=$($t3Pri.monitor) priHwnd=$($t3Pri.hwnd) secActiveVis=$($t3Sec.visible) secMon=$($t3Sec.monitor) secHwnd=$($t3Sec.hwnd) secWorkActive=$($t3Sec.monWork) secWorkRestored=$($t3SecAfter.monWork)")
  if ($t3Pri.visible -or $t3Sec.visible) {
    throw "TEST3 failed: both primary and secondary native taskbars should be hidden while Phase 4C dual docks are active"
  }
  if (-not $t3SecAfter.visible) {
    throw "TEST3 failed: secondary native taskbar must be restored after exit"
  }

  # === TEST 4: Watchdog Termination (Respawn) + Unavailable Safe Mode ===
  $t4 = Start-AndWaitActive $pkgExe $pkgDir $true
  $oldWd = (Get-Process -Name "taskbar-watchdog" | Select-Object -First 1).Id
  Stop-Process -Id $oldWd -Force
  $swResp = [System.Diagnostics.Stopwatch]::StartNew()
  $newWd = 0
  while ($swResp.ElapsedMilliseconds -lt 5000) {
    $wd = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wd -and $wd.Id -ne $oldWd) { $newWd = $wd.Id; break }
    Start-Sleep -Milliseconds 100
  }
  [void][ResQaWin]::PostMessage($t4.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$t4.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 450
  # Missing watchdog dir test (safe mode keeps native taskbar visible!)
  $safeDir = "$outDir\safe-mode-missing-wd"
  New-Item -ItemType Directory -Force -Path $safeDir | Out-Null
  Copy-Item $pkgExe "$safeDir\liquid-taskbar.exe" -Force
  Copy-Item "$pkgDir\WebView2Loader.dll" "$safeDir\WebView2Loader.dll" -Force
  $t4Safe = Start-AndWaitActive "$safeDir\liquid-taskbar.exe" $safeDir $false
  $t4SafeSnap = Get-DiagSnapshot "test4_safe_mode_no_watchdog"
  [void]$report.Add($t4SafeSnap)
  [void][ResQaWin]::PostMessage($t4Safe.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$t4Safe.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 400
  Remove-Item $safeDir -Recurse -Force -ErrorAction SilentlyContinue
  $t4SafePri = $t4SafeSnap.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1
  Write-Output ("TEST4_WATCHDOG: oldWd=$oldWd respawnedWd=$newWd safeModePriVis=$($t4SafePri.visible) safeModeWa=$($t4SafeSnap.workArea) safeModeWdCount=$($t4SafeSnap.watchdogPids.Count)")

  # === TEST 5: Explorer Restart While Running -> Reacquisition -> Clean Exit Restoration ===
  $t5 = Start-AndWaitActive $pkgExe $pkgDir $true
  $oldTrayHwnd = [ResQaWin]::FindWindow("Shell_TrayWnd", $null).ToInt64()
  $oldExpPid = (Get-Process -Name "explorer" | Select-Object -First 1).Id
  Stop-Process -Name "explorer" -Force
  Start-Sleep -Milliseconds 800
  if (-not (Get-Process -Name "explorer" -ErrorAction SilentlyContinue)) {
    Start-Process "explorer.exe"
  }
  $swExp = [System.Diagnostics.Stopwatch]::StartNew()
  $newTrayHwnd = 0; $reHiddenOk = $false
  while ($swExp.ElapsedMilliseconds -lt 15000) {
    $curH = [ResQaWin]::FindWindow("Shell_TrayWnd", $null)
    if ($curH -ne [IntPtr]::Zero -and $curH.ToInt64() -ne $oldTrayHwnd) {
      $newTrayHwnd = $curH.ToInt64()
      if (-not [ResQaWin]::IsWindowVisible($curH)) { $reHiddenOk = $true; break }
    }
    Start-Sleep -Milliseconds 200
  }
  $t5During = Get-DiagSnapshot "test5_during_explorer_reacquired"
  [void]$report.Add($t5During)
  [void][ResQaWin]::PostMessage($t5.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$t5.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 600
  $t5After = Get-DiagSnapshot "test5_after_explorer_restart_exit"
  [void]$report.Add($t5After)
  $t5Pri = $t5After.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1
  $t5Sec = $t5After.trays | Where-Object { $_.className -eq "Shell_SecondaryTrayWnd" } | Select-Object -First 1
  Write-Output ("TEST5_EXPLORER_RESTART: oldHwnd=$oldTrayHwnd newHwnd=$newTrayHwnd reHidden=$reHiddenOk afterPriVis=$($t5Pri.visible) afterSecVis=$($t5Sec.visible) wa=$($t5After.workArea) orphans=$($t5After.liquidPids.Count + $t5After.watchdogPids.Count)")

  # === TEST 6: Windows Auto-Hide Preservation (Disabled=0 AND Enabled=1) ===
  [ResQaWin]::SetAbmState(0)
  Start-Sleep -Milliseconds 600
  $t6Off = Start-AndWaitActive $pkgExe $pkgDir $true
  $abmDuringOff = [ResQaWin]::GetAbmState()
  [void][ResQaWin]::PostMessage($t6Off.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$t6Off.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 450
  $t6AfterOff = Get-DiagSnapshot "test6_autohide_off_after_exit"
  [void]$report.Add($t6AfterOff)
  $t6PriOff = $t6AfterOff.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1

  [ResQaWin]::SetAbmState(1)
  Start-Sleep -Milliseconds 900
  $t6 = Start-AndWaitActive $pkgExe $pkgDir $true
  $abmDuringOn = [ResQaWin]::GetAbmState()
  [void][ResQaWin]::PostMessage($t6.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$t6.proc.WaitForExit(6000)
  Start-Sleep -Milliseconds 600
  $t6AfterOn = Get-DiagSnapshot "test6_autohide_on_after_exit"
  [void]$report.Add($t6AfterOn)
  $t6PriOn = $t6AfterOn.trays | Where-Object { $_.className -eq "Shell_TrayWnd" } | Select-Object -First 1
  [ResQaWin]::SetAbmState($origAbm)
  Start-Sleep -Milliseconds 700
  Write-Output ("TEST6_AUTOHIDE: offDuring=$abmDuringOff offAfter=$($t6AfterOff.abmState) offPriVis=$($t6PriOff.visible) offWa=$($t6AfterOff.workArea) | onDuring=$abmDuringOn onAfter=$($t6AfterOn.abmState) onPriVis=$($t6PriOn.visible) onWa=$($t6AfterOn.workArea) restoredAbm=$([ResQaWin]::GetAbmState())")

  # === TEST 7: 5x Repeated Start/Exit Cycles ===
  $cycOk = 0
  for ($c = 1; $c -le 5; $c++) {
    $tc = Start-AndWaitActive $pkgExe $pkgDir $true
    [void][ResQaWin]::PostMessage($tc.dock, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    $ex = $tc.proc.WaitForExit(5000)
    Start-Sleep -Milliseconds 300
    $h1 = [ResQaWin]::FindWindow("Shell_TrayWnd", $null)
    $h2 = [ResQaWin]::FindWindow("Shell_SecondaryTrayWnd", $null)
    $waC = [ResQaWin]::GetWorkArea()
    $orphC = @(Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue).Count
    if ($ex -and [ResQaWin]::IsWindowVisible($h1) -and [ResQaWin]::IsWindowVisible($h2) -and $waC.Bottom -eq 1032 -and $orphC -eq 0) {
      $cycOk++
    }
  }
  $t7Final = Get-DiagSnapshot "test7_after_5_cycles"
  [void]$report.Add($t7Final)
  Write-Output ("TEST7_5X_CYCLES: passed=$cycOk/5 orphans=$($t7Final.liquidPids.Count + $t7Final.watchdogPids.Count) wa=$($t7Final.workArea) abm=$($t7Final.abmState)")

  $report | ConvertTo-Json -Depth 6 | Out-File "$outDir\restoration_qa.json" -Encoding UTF8
} finally {
  [ResQaWin]::SetAbmState($origAbm)
  Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 400
}
