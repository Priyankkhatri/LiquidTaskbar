$ErrorActionPreference = "Stop"

$logon = Get-Process -Name LogonUI -ErrorAction SilentlyContinue
if ($logon) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class Win32P4C {
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc f, IntPtr lp);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint act, uint p, out RECT r, uint f);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, uint flags, IntPtr lparam);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, IntPtr dm, IntPtr hwnd, uint flags, IntPtr lparam);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool EnumDisplaySettings(string dev, int modeNum, ref DEVMODE dm);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  public static List<IntPtr> FindVisibleDocks(uint pidTarget) {
    var list = new List<IntPtr>();
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == pidTarget && IsWindowVisible(h)) {
        RECT r; GetWindowRect(h, out r);
        if ((r.R - r.L) >= 400 && (r.B - r.T) >= 40 && (r.B - r.T) <= 120) {
          list.Add(h);
        }
      }
      return true;
    }, IntPtr.Zero);
    return list;
  }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
}
"@

Add-Type -AssemblyName System.Windows.Forms

function Get-LiveRes([string]$dev) {
  $dm = New-Object Win32P4C+DEVMODE
  $dm.dmSize = [System.Runtime.InteropServices.Marshal]::SizeOf([type][Win32P4C+DEVMODE])
  [Win32P4C]::EnumDisplaySettings($dev, -1, [ref]$dm) | Out-Null
  return @{ w = $dm.dmPelsWidth; h = $dm.dmPelsHeight }
}
function Set-DisplayRes([string]$dev, [int]$w, [int]$h) {
  $dm = New-Object Win32P4C+DEVMODE
  $dm.dmSize = [System.Runtime.InteropServices.Marshal]::SizeOf([type][Win32P4C+DEVMODE])
  [Win32P4C]::EnumDisplaySettings($dev, -1, [ref]$dm) | Out-Null
  $dm.dmPelsWidth = $w
  $dm.dmPelsHeight = $h
  $dm.dmFields = 0x180000 # DM_PELSWIDTH | DM_PELSHEIGHT
  return [Win32P4C]::ChangeDisplaySettingsEx($dev, [ref]$dm, [IntPtr]::Zero, 0, [IntPtr]::Zero)
}

$exe = "D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64\liquid-taskbar.exe"
$screens = [System.Windows.Forms.Screen]::AllScreens
if ($screens.Count -lt 2) {
  throw "Expected at least 2 monitors for Phase 4C QA (found $($screens.Count))"
}

# Cleanup any leftover processes
Get-Process -Name liquid-taskbar,taskbar-watchdog -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$proc = Start-Process -FilePath $exe -PassThru
try {
  Start-Sleep -Seconds 5
  $docks = [Win32P4C]::FindVisibleDocks([uint32]$proc.Id)
  $d1 = [IntPtr]::Zero
  $d2 = [IntPtr]::Zero
  $priBounds = ($screens | Where-Object { $_.Primary } | Select-Object -First 1).Bounds
  foreach ($dh in $docks) {
    $dr = New-Object Win32P4C+RECT
    [Win32P4C]::GetWindowRect($dh, [ref]$dr) | Out-Null
    $cx = ($dr.L + $dr.R) / 2
    if ($cx -ge $priBounds.Left -and $cx -lt $priBounds.Right) { $d1 = $dh } else { $d2 = $dh }
  }
  $t1 = [Win32P4C]::FindWindow("Shell_TrayWnd", $null)
  $t2 = [Win32P4C]::FindWindow("Shell_SecondaryTrayWnd", $null)
  $r1 = New-Object Win32P4C+RECT
  $r2 = New-Object Win32P4C+RECT
  if ($d1 -ne [IntPtr]::Zero) { [Win32P4C]::GetWindowRect($d1, [ref]$r1) | Out-Null }
  if ($d2 -ne [IntPtr]::Zero) { [Win32P4C]::GetWindowRect($d2, [ref]$r2) | Out-Null }
  $vis1 = ($d1 -ne [IntPtr]::Zero) -and [Win32P4C]::IsWindowVisible($d1)
  $vis2 = ($d2 -ne [IntPtr]::Zero) -and [Win32P4C]::IsWindowVisible($d2)
  $tray1Vis = [Win32P4C]::IsWindowVisible($t1)
  $tray2Vis = [Win32P4C]::IsWindowVisible($t2)
  Write-Host "P4C_STARTUP: dockCount=$($docks.Count) d1Vis=$vis1 d1Rect=$($r1.L),$($r1.T),$($r1.R),$($r1.B) | d2Vis=$vis2 d2Rect=$($r2.L),$($r2.T),$($r2.R),$($r2.B) | tray1Vis=$tray1Vis tray2Vis=$tray2Vis"
  if (-not ($vis1 -and $vis2 -and (-not $tray1Vis) -and (-not $tray2Vis))) {
    throw "Expected both docks visible and both native taskbars hidden"
  }

  # Resolution change on secondary (DISPLAY6: 1440x900 -> 1280x720 -> 1440x900)
  $secDev = ($screens | Where-Object { -not $_.Primary } | Select-Object -First 1).DeviceName
  $priDev = ($screens | Where-Object { $_.Primary } | Select-Object -First 1).DeviceName
  $cSec1 = Set-DisplayRes $secDev 1280 720
  Start-Sleep -Milliseconds 1100
  $r2_720 = New-Object Win32P4C+RECT
  [Win32P4C]::GetWindowRect($d2, [ref]$r2_720) | Out-Null
  $secRes720 = Get-LiveRes $secDev
  $cSec2 = Set-DisplayRes $secDev 1440 900
  Start-Sleep -Milliseconds 1100
  $r2_back = New-Object Win32P4C+RECT
  [Win32P4C]::GetWindowRect($d2, [ref]$r2_back) | Out-Null
  $secResBack = Get-LiveRes $secDev
  Write-Host "P4C_RES_SEC: dispChangeRc=$cSec1/$cSec2 (0=DISP_CHANGE_SUCCESSFUL) mon720=$($secRes720.w)x$($secRes720.h) d2_720Bottom=$($r2_720.B) monBack=$($secResBack.w)x$($secResBack.h) d2_backBottom=$($r2_back.B)"
  if ($cSec1 -ne 0 -or $cSec2 -ne 0 -or $secRes720.h -ne 720 -or $r2_720.B -ge $r2_back.B) {
    throw "Secondary monitor resolution change did not reposition d2 cleanly"
  }

  # Resolution change on primary (DISPLAY1: 1920x1080 -> 1600x900 -> 1920x1080)
  $cPri1 = Set-DisplayRes $priDev 1600 900
  Start-Sleep -Milliseconds 1100
  $r1_900 = New-Object Win32P4C+RECT
  [Win32P4C]::GetWindowRect($d1, [ref]$r1_900) | Out-Null
  $priRes900 = Get-LiveRes $priDev
  $cPri2 = Set-DisplayRes $priDev 1920 1080
  Start-Sleep -Milliseconds 1100
  $r1_back = New-Object Win32P4C+RECT
  [Win32P4C]::GetWindowRect($d1, [ref]$r1_back) | Out-Null
  $priResBack = Get-LiveRes $priDev
  $waPriBack = New-Object Win32P4C+RECT
  [Win32P4C]::SystemParametersInfo(48, 0, [ref]$waPriBack, 0) | Out-Null
  Write-Host "P4C_RES_PRI: dispChangeRc=$cPri1/$cPri2 (0=DISP_CHANGE_SUCCESSFUL) mon900=$($priRes900.w)x$($priRes900.h) d1_900Bottom=$($r1_900.B) monBack=$($priResBack.w)x$($priResBack.h) d1_backBottom=$($r1_back.B) priWa=$($waPriBack.L),$($waPriBack.T),$($waPriBack.R),$($waPriBack.B)"
  if ($cPri1 -ne 0 -or $cPri2 -ne 0 -or $priRes900.h -ne 900 -or $r1_900.B -ge $r1_back.B) {
    throw "Primary monitor resolution change did not reposition d1 cleanly"
  }

  # Forced termination recovery check across both displays (poll up to 2500ms like smoke-release)
  $proc.Kill()
  $proc.WaitForExit(3000) | Out-Null
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $tray1After = $false
  $tray2After = $false
  $orphans = 1
  while ($sw.ElapsedMilliseconds -lt 2500) {
    $tray1After = [Win32P4C]::IsWindowVisible($t1)
    $tray2After = [Win32P4C]::IsWindowVisible($t2)
    $orphans = @(Get-Process -Name liquid-taskbar,taskbar-watchdog -ErrorAction SilentlyContinue).Count
    if ($tray1After -and $tray2After -and $orphans -eq 0) { break }
    Start-Sleep -Milliseconds 50
  }
  Write-Host "P4C_FORCE_TERM: elapsedMs=$($sw.ElapsedMilliseconds) tray1After=$tray1After tray2After=$tray2After orphans=$orphans"
  if (-not ($tray1After -and $tray2After -and $orphans -eq 0)) {
    throw "Forced termination did not restore both native taskbars cleanly"
  }
} finally {
  if ($proc -and -not $proc.HasExited) {
    $proc.Kill()
    $proc.WaitForExit(2000) | Out-Null
  }
  Get-Process -Name liquid-taskbar,taskbar-watchdog -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

Write-Host "PHASE4C_MULTIMON_QA_PASSED"
