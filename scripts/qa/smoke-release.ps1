Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class ReleaseSmokeWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct APPBARDATA {
    public uint cbSize; public IntPtr hWnd; public uint uCallbackMessage; public uint uEdge; public RECT rc; public IntPtr lParam;
  }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc f, IntPtr lp);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
  [DllImport("shell32.dll")] public static extern UIntPtr SHAppBarMessage(uint dwMessage, ref APPBARDATA pData);
  [DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);

  public static IntPtr FindDock(uint pidTarget) {
    IntPtr res = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == pidTarget) {
        var sb = new StringBuilder(128); GetWindowText(h, sb, 128);
        RECT r; GetWindowRect(h, out r);
        if (sb.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 500 && (r.Bottom - r.Top) >= 40) {
          res = h; return false;
        }
      }
      return true;
    }, IntPtr.Zero);
    return res;
  }

  public static uint GetAbmState() {
    var abd = new APPBARDATA();
    abd.cbSize = (uint)Marshal.SizeOf(typeof(APPBARDATA));
    abd.hWnd = FindWindow("Shell_TrayWnd", null);
    return (uint)SHAppBarMessage(0x00000004, ref abd);
  }
}
"@

$releaseApp = "D:\LiquidTaskbar\src-tauri\target\release\liquid-taskbar.exe"
$releaseWd  = "D:\LiquidTaskbar\src-tauri\target\release\taskbar-watchdog.exe"
if (-not (Test-Path $releaseApp)) { throw "Missing release app binary: $releaseApp" }
if (-not (Test-Path $releaseWd))  { throw "Missing release watchdog binary: $releaseWd" }

# Ensure no lingering dev processes
Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 700

$tray = [ReleaseSmokeWin]::FindWindow("Shell_TrayWnd", $null)
$abmBefore = [ReleaseSmokeWin]::GetAbmState()
$waBefore = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
Write-Output ("Release Smoke Baseline: trayVisible=$([ReleaseSmokeWin]::IsWindowVisible($tray)) abm=$abmBefore workArea=$($waBefore.Left),$($waBefore.Top),$($waBefore.Right),$($waBefore.Bottom)")

function Start-And-Await-Release {
  $p = Start-Process -FilePath $releaseApp -PassThru
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $hwnd = [IntPtr]::Zero
  while ($sw.ElapsedMilliseconds -lt 20000) {
    $hwnd = [ReleaseSmokeWin]::FindDock([uint32]$p.Id)
    if ($hwnd -ne [IntPtr]::Zero -and [ReleaseSmokeWin]::IsWindowVisible($hwnd)) {
      $wd = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $releaseWd } | Select-Object -First 1
      if ($wd -and -not [ReleaseSmokeWin]::IsWindowVisible($tray)) {
        return @{ Proc = $p; Hwnd = $hwnd; Watchdog = $wd }
      }
    }
    Start-Sleep -Milliseconds 250
  }
  Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
  throw "Release liquid-taskbar or release taskbar-watchdog failed to become active cleanly."
}

# Smoke 1: Release startup + WM_CLOSE clean shutdown
$r1 = Start-And-Await-Release
$dr = New-Object ReleaseSmokeWin+RECT
[void][ReleaseSmokeWin]::GetWindowRect($r1.Hwnd, [ref]$dr)
Write-Output ("Release Active (Clean Run): pid=$($r1.Proc.Id) dockRect=$($dr.Right-$dr.Left)x$($dr.Bottom-$dr.Top) watchdogPath=$($r1.Watchdog.Path) trayHidden=$(-not [ReleaseSmokeWin]::IsWindowVisible($tray)) abm=$([ReleaseSmokeWin]::GetAbmState())")

[void][ReleaseSmokeWin]::PostMessage($r1.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) # WM_CLOSE
$cleanExited = $r1.Proc.WaitForExit(7000)
Start-Sleep -Milliseconds 600
$orphans1 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
$trayAfter1 = [ReleaseSmokeWin]::IsWindowVisible($tray)
$waAfter1 = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
Write-Output ("Release Clean Shutdown: exited=$cleanExited exitCode=$(if ($cleanExited) { $r1.Proc.ExitCode } else { 'timeout' }) trayRestored=$trayAfter1 workArea=$($waAfter1.Left),$($waAfter1.Top),$($waAfter1.Right),$($waAfter1.Bottom) abm=$([ReleaseSmokeWin]::GetAbmState()) orphans=$orphans1")
if (-not $cleanExited -or $r1.Proc.ExitCode -ne 0 -or -not $trayAfter1 -or $orphans1 -ne 0) {
  throw "Release clean shutdown smoke test failed!"
}

# Smoke 2: Release TerminateProcess + Release Watchdog auto-recovery
$r2 = Start-And-Await-Release
$termOk = [ReleaseSmokeWin]::TerminateProcess($r2.Proc.Handle, 99)
[void]$r2.Proc.WaitForExit(3000)
$swRec = [System.Diagnostics.Stopwatch]::StartNew()
$recOk = $false
while ($swRec.ElapsedMilliseconds -lt 5000) {
  Start-Sleep -Milliseconds 150
  if ([ReleaseSmokeWin]::IsWindowVisible($tray)) {
    $o2 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
    if ($o2 -eq 0) { $recOk = $true; break }
  }
}
$waAfter2 = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
Write-Output ("Release TerminateProcess Recovery: terminated=$termOk recovered=$recOk elapsedMs=$($swRec.ElapsedMilliseconds) trayRestored=$([ReleaseSmokeWin]::IsWindowVisible($tray)) workArea=$($waAfter2.Left),$($waAfter2.Top),$($waAfter2.Right),$($waAfter2.Bottom) abm=$([ReleaseSmokeWin]::GetAbmState())")
if (-not $recOk) { throw "Release TerminateProcess watchdog recovery failed!" }

Write-Output "RELEASE_SMOKE_PASSED"
