Add-Type @"
using System;
using System.Runtime.InteropServices;

public class WatchdogQaWin {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)]
  public struct APPBARDATA {
    public int cbSize; public IntPtr hWnd; public uint uCallbackMessage; public uint uEdge; public RECT rc; public IntPtr lParam;
  }
  public const uint SPI_GETWORKAREA = 0x0030;
  public const uint ABM_GETSTATE = 0x00000004;

  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref RECT pvParam, uint fWinIni);
  [DllImport("shell32.dll")] public static extern uint SHAppBarMessage(uint dwMessage, ref APPBARDATA pData);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
  [DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder lpString, int nMaxCount);

  public static IntPtr FindDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var sb = new System.Text.StringBuilder(128);
        GetWindowText(h, sb, 128);
        if (sb.ToString() == "LiquidTaskbar") { found = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@

function Get-WorkArea {
  $r = New-Object WatchdogQaWin+RECT
  [void][WatchdogQaWin]::SystemParametersInfo([WatchdogQaWin]::SPI_GETWORKAREA, 0, [ref]$r, 0)
  return "$($r.Left),$($r.Top),$($r.Right),$($r.Bottom)"
}

function Get-TrayVisible {
  $h = [WatchdogQaWin]::FindWindow("Shell_TrayWnd", $null)
  if ($h -eq [IntPtr]::Zero) { return $false }
  return [WatchdogQaWin]::IsWindowVisible($h)
}

function Get-TrayState {
  $abd = New-Object WatchdogQaWin+APPBARDATA
  $abd.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($abd)
  return [WatchdogQaWin]::SHAppBarMessage([WatchdogQaWin]::ABM_GETSTATE, [ref]$abd)
}

$watchdogExe = "D:\LiquidTaskbar\src-tauri\target\debug\taskbar-watchdog.exe"
$mainExe     = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"
if (-not (Test-Path $watchdogExe) -or -not (Test-Path $mainExe)) {
  throw "Missing binaries: ensure cargo build --bin taskbar-watchdog and --bin liquid-taskbar have run."
}

$origWorkArea = Get-WorkArea
$origTrayVis  = Get-TrayVisible
$origState    = Get-TrayState
Write-Output ("Initial OS State: trayVisible=$origTrayVis workArea=$origWorkArea abmState=$origState")

function Cleanup-Procs {
  Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 300
}

try {
  # Test 1: Hard TerminateProcess (Task Manager / SIGKILL style kill)
  Cleanup-Procs
  $p = Start-Process $mainExe -PassThru
  $wd = $null
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 7000) {
    $wd = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wd -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 100
  }
  if (-not $wd) { throw "Watchdog did not spawn for liquid-taskbar" }
  $wdPid1 = $wd.Id
  $wdCmd1 = (Get-CimInstance Win32_Process -Filter "ProcessId=$wdPid1" -ErrorAction SilentlyContinue).CommandLine
  $hasParentHandle = ($wdCmd1 -match "--parent-handle\s+\d+")
  $waDuring = Get-WorkArea
  $visDuring = Get-TrayVisible
  Write-Output ("Case 1 Running: mainPid=$($p.Id) watchdogPid=$wdPid1 hasParentHandle=$hasParentHandle trayVisible=$visDuring workAreaDuring=$waDuring")
  if (-not $hasParentHandle) { throw "Watchdog was not passed --parent-handle!" }

  # Direct Win32 TerminateProcess (exit code 9) — bypasses Rust unwind, Drop, RunEvent::Exit, SetConsoleCtrlHandler
  $killed = [WatchdogQaWin]::TerminateProcess($p.Handle, 9)
  Write-Output ("Case 1 TerminateProcess(main) invoked -> ok=$killed")
  Start-Sleep -Milliseconds 700

  $visAfterKill = Get-TrayVisible
  $waAfterKill  = Get-WorkArea
  $stateAfterKill = Get-TrayState
  $orphanCount1 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 1 Recovered: trayVisible=$visAfterKill workArea=$waAfterKill abmState=$stateAfterKill orphans=$orphanCount1")
  if (-not $visAfterKill -or $waAfterKill -ne $origWorkArea -or $stateAfterKill -ne $origState -or $orphanCount1 -ne 0) {
    throw "Case 1 TerminateProcess recovery failed!"
  }

  # Test 2: Helper termination while main stays alive -> verify start_tray_guard respawns helper -> then kill main
  $p2 = Start-Process $mainExe -PassThru
  $wd2 = $null
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 7000) {
    $wd2 = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wd2 -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 100
  }
  if (-not $wd2) { throw "Case 2 initial watchdog missing" }
  $oldWdPid = $wd2.Id
  Stop-Process -Id $oldWdPid -Force
  Start-Sleep -Milliseconds 950
  $wdRespawn = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $wdRespawn -or $wdRespawn.Id -eq $oldWdPid) { throw "Case 2 watchdog did not respawn after termination!" }
  Write-Output ("Case 2 Watchdog Respawned: oldPid=$oldWdPid newPid=$($wdRespawn.Id)")
  [void][WatchdogQaWin]::TerminateProcess($p2.Handle, 9)
  Start-Sleep -Milliseconds 700
  $visAfter2 = Get-TrayVisible
  $waAfter2  = Get-WorkArea
  $orphans2  = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 2 Post-Kill Recovery: trayVisible=$visAfter2 workArea=$waAfter2 orphans=$orphans2")
  if (-not $visAfter2 -or $waAfter2 -ne $origWorkArea -or $orphans2 -ne 0) { throw "Case 2 recovery failed!" }

  # Test 3: Normal Shutdown Idempotency (WM_CLOSE -> RunEvent::Exit + TaskbarRestoreGuard -> stop_event signaled, zero orphans)
  $p3 = Start-Process $mainExe -PassThru
  $wd3 = $null
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 7000) {
    $wd3 = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wd3 -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 100
  }
  $dockHwnd3 = [WatchdogQaWin]::FindDock([uint32]$p3.Id)
  $sent = $false
  if ($dockHwnd3 -ne [IntPtr]::Zero) {
    $sent = [WatchdogQaWin]::PostMessage($dockHwnd3, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  } else {
    $sent = $p3.CloseMainWindow()
  }
  $exitedClean = $p3.WaitForExit(4000)
  Start-Sleep -Milliseconds 400
  $visAfter3 = Get-TrayVisible
  $waAfter3  = Get-WorkArea
  $orphans3  = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 3 Normal Exit: closeSent=$sent cleanExit=$exitedClean trayVisible=$visAfter3 workArea=$waAfter3 orphans=$orphans3")
  if (-not $visAfter3 -or $waAfter3 -ne $origWorkArea -or $orphans3 -ne 0) { throw "Case 3 normal shutdown failed!" }

  # Test 4: Watchdog invoked standalone with dead/invalid PID recovers safely & exits with 0 orphans
  $wdDead = Start-Process $watchdogExe -ArgumentList @("--pid","999999","--work-area",$origWorkArea) -PassThru -WindowStyle Hidden
  $wdDead.WaitForExit(3000) | Out-Null
  Write-Output ("Case 4 Watchdog missing-PID safe exit: exitCode=$($wdDead.ExitCode) trayVisible=$(Get-TrayVisible) workArea=$(Get-WorkArea)")

  # Test 5: Helper startup failure (missing watchdog binary) -> fail-closed safe mode (native tray stays visible!)
  $env:LIQUID_TASKBAR_WATCHDOG_PATH = "Z:\nonexistent\missing-taskbar-watchdog.exe"
  $p5 = Start-Process $mainExe -PassThru
  $dock5 = [IntPtr]::Zero
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 7000) {
    $dock5 = [WatchdogQaWin]::FindDock([uint32]$p5.Id)
    if ($dock5 -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 150
  }
  Start-Sleep -Milliseconds 350
  $visDuring5 = Get-TrayVisible; $waDuring5 = Get-WorkArea
  $wdCount5 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  if ($dock5 -eq [IntPtr]::Zero -or $wdCount5 -ne 0 -or (-not $visDuring5) -or $waDuring5 -ne $origWorkArea) {
    throw "Case 5 fail-closed mismatch! dock=$dock5 wdCount=$wdCount5 trayVis=$visDuring5 wa=$waDuring5"
  }
  [void][WatchdogQaWin]::PostMessage($dock5, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  $exit5 = $p5.WaitForExit(4000)
  Start-Sleep -Milliseconds 350
  Remove-Item Env:LIQUID_TASKBAR_WATCHDOG_PATH -ErrorAction SilentlyContinue
  $visAfter5 = Get-TrayVisible; $waAfter5 = Get-WorkArea; $stateAfter5 = Get-TrayState
  Write-Output ("Case 5 Helper Startup Failure Fail-Closed Safe Mode: cleanExit=$exit5 watchdogCount=$wdCount5 trayVisibleDuring=$visDuring5 trayVisibleAfter=$visAfter5 workArea=$waAfter5 abmState=$stateAfter5")
  if (-not $exit5 -or -not $visAfter5 -or $waAfter5 -ne $origWorkArea -or $stateAfter5 -ne $origState) { throw "Case 5 fallback failed!" }

  # Test 6: Rust panic/unwind recovery (--debug-panic)
  $p6 = Start-Process $mainExe -ArgumentList @("--debug-panic") -PassThru
  $hidDuringPanicTest = $false
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 2500) {
    if (-not (Get-TrayVisible)) { $hidDuringPanicTest = $true; break }
    Start-Sleep -Milliseconds 60
  }
  $panicExited = $p6.WaitForExit(5000)
  Start-Sleep -Milliseconds 600
  $visAfter6 = Get-TrayVisible; $waAfter6 = Get-WorkArea; $orphans6 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 6 Panic/Unwind Recovery: hidDuringRun=$hidDuringPanicTest exited=$panicExited trayVisible=$visAfter6 workArea=$waAfter6 orphans=$orphans6")
  if (-not $hidDuringPanicTest -or -not $panicExited -or -not $visAfter6 -or $waAfter6 -ne $origWorkArea -or $orphans6 -ne 0) { throw "Case 6 panic recovery failed!" }

  # Test 7: External taskkill /F (Task Manager End Task equivalent)
  $p7 = Start-Process $mainExe -PassThru
  $wd7 = $null
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 7000) {
    $wd7 = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wd7 -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 100
  }
  if (-not $wd7) { throw "Case 7 watchdog did not spawn" }
  $null = & taskkill.exe /F /PID $p7.Id 2>&1
  $null = $p7.WaitForExit(4000)
  Start-Sleep -Milliseconds 700
  $visAfter7 = Get-TrayVisible; $waAfter7 = Get-WorkArea; $stateAfter7 = Get-TrayState; $orphans7 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 7 Taskkill /F Recovery: trayVisible=$visAfter7 workArea=$waAfter7 abmState=$stateAfter7 orphans=$orphans7")
  if (-not $visAfter7 -or $waAfter7 -ne $origWorkArea -or $stateAfter7 -ne $origState -or $orphans7 -ne 0) { throw "Case 7 taskkill recovery failed!" }

  Write-Output "ALL_WATCHDOG_RECOVERY_TESTS_PASSED"
} finally {
  Cleanup-Procs
}
