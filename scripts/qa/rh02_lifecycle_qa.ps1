$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) { throw "BLOCKED: Lock screen active." }

Add-Type @"
using System;
using System.Collections.Generic;
using System.Text;
using System.Runtime.InteropServices;

public static class Rh02Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct APPBARDATA {
    public uint cbSize; public IntPtr hWnd; public uint uCallbackMessage; public uint uEdge; public RECT rc; public IntPtr lParam;
  }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields;
    public int dmPositionX, dmPositionY;
    public int dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint Msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint act, uint p1, ref RECT pv, uint f);
  [DllImport("shell32.dll")] public static extern UIntPtr SHAppBarMessage(uint msg, ref APPBARDATA data);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool TerminateProcess(IntPtr hProc, uint code);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, uint flags, IntPtr lparam);

  public static RECT GetWorkArea() { RECT r = new RECT(); SystemParametersInfo(0x0030, 0, ref r, 0); return r; }
  public static uint GetAbmState() {
    var d = new APPBARDATA(); d.cbSize = (uint)Marshal.SizeOf(typeof(APPBARDATA)); d.hWnd = FindWindow("Shell_TrayWnd", null);
    return (uint)SHAppBarMessage(0x00000004, ref d);
  }
  public static List<IntPtr> FindDocks(uint pid) {
    var list = new List<IntPtr>();
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid && IsWindowVisible(h)) {
        var s = new StringBuilder(128); GetWindowText(h, s, 128);
        RECT r; GetWindowRect(h, out r);
        if ((s.ToString() == "LiquidTaskbar" || s.ToString() == "LiquidTaskbarSecondary") && (r.Right - r.Left) >= 240) list.Add(h);
      }
      return true;
    }, IntPtr.Zero);
    return list;
  }
  public static int SetRes(string dev, int w, int h) {
    DEVMODE dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (!EnumDisplaySettings(dev, -1, ref dm)) return -999;
    dm.dmPelsWidth = w; dm.dmPelsHeight = h; dm.dmFields = 0x00080000 | 0x00100000;
    return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, 0, IntPtr.Zero);
  }
}
"@

$relExe = "D:\LiquidTaskbar\src-tauri\target\release\liquid-taskbar.exe"
if (-not (Test-Path $relExe)) { throw "Missing release binary: $relExe" }

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 400

$tray1 = [Rh02Win]::FindWindow("Shell_TrayWnd", $null)
$tray2 = [Rh02Win]::FindWindow("Shell_SecondaryTrayWnd", $null)
$waBefore = [Rh02Win]::GetWorkArea()
$abmBefore = [Rh02Win]::GetAbmState()

$expectedDocks = [Math]::Max(1, [System.Windows.Forms.Screen]::AllScreens.Count)
function Wait-Docks([uint32]$procId, [int]$expected = 1, [int]$timeoutMs = 15000) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
    $d = [Rh02Win]::FindDocks($procId)
    if ($d.Count -ge $expected) { return $d }
    Start-Sleep -Milliseconds 120
  }
  throw "Timed out waiting for $expected docks for PID $procId"
}

$p1 = $null; $p2 = $null; $p3 = $null; $p4 = $null
try {
  # 1. Normal Startup & Clean Exit
  $p1 = Start-Process $relExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $d1 = Wait-Docks ([uint32]$p1.Id) $expectedDocks 15000
  Start-Sleep -Milliseconds 400
  $wd1 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  $t1VisActive = [Rh02Win]::IsWindowVisible($tray1)
  $t2VisActive = [Rh02Win]::IsWindowVisible($tray2)
  $null = [Rh02Win]::PostMessage($d1[0], 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  $exited1 = $p1.WaitForExit(6000)
  Start-Sleep -Milliseconds 500
  $wa1 = [Rh02Win]::GetWorkArea()
  $wd1After = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  if (-not $exited1 -or -not [Rh02Win]::IsWindowVisible($tray1) -or ($expectedDocks -gt 1 -and -not [Rh02Win]::IsWindowVisible($tray2)) -or $wd1After -ne 0) {
    throw "Test 1 Normal Exit failed: exited=$exited1 t1=$([Rh02Win]::IsWindowVisible($tray1)) t2=$([Rh02Win]::IsWindowVisible($tray2)) wdAfter=$wd1After"
  }
  Write-Output "RH02_TEST1_NORMAL: pid=$($p1.Id) docks=$($d1.Count) wdActive=$wd1 tActive=($t1VisActive,$t2VisActive) exited=$exited1 waRestored=$($wa1.Bottom -eq $waBefore.Bottom) wdOrphans=$wd1After"

  # 2. Single-Instance Enforcement (Release ignores --allow-multi-instance too)
  $p2 = Start-Process $relExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $d2 = Wait-Docks ([uint32]$p2.Id) $expectedDocks 15000
  Start-Sleep -Milliseconds 300
  $dup = Start-Process $relExe -ArgumentList "--allow-multi-instance" -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $dupExited = $dup.WaitForExit(5000)
  $ltCount = @(Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue).Count
  $wdCount = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  if (-not $dupExited -or $ltCount -ne 1 -or $wdCount -ne 1) {
    throw "Test 2 Single-Instance failed: dupExited=$dupExited ltCount=$ltCount wdCount=$wdCount"
  }
  Write-Output "RH02_TEST2_SINGLE_INSTANCE: primaryPid=$($p2.Id) dupExited=$dupExited ltCount=$ltCount wdCount=$wdCount"

  # 3. Force-Termination Crash Recovery + Relaunch
  $swCrash = [System.Diagnostics.Stopwatch]::StartNew()
  [void][Rh02Win]::TerminateProcess($p2.Handle, 9)
  $null = $p2.WaitForExit(3000)
  $recovered = $false
  while ($swCrash.ElapsedMilliseconds -lt 4000) {
    if ([Rh02Win]::IsWindowVisible($tray1) -and ($expectedDocks -le 1 -or [Rh02Win]::IsWindowVisible($tray2))) {
      $wdRem = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
      if ($wdRem -eq 0) { $recovered = $true; break }
    }
    Start-Sleep -Milliseconds 50
  }
  if (-not $recovered) { throw "Test 3 Crash Recovery failed within 4s" }
  $waCrash = [Rh02Win]::GetWorkArea()

  # Relaunch after abnormal termination
  $p3 = Start-Process $relExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru
  $d3 = Wait-Docks ([uint32]$p3.Id) $expectedDocks 15000
  Write-Output "RH02_TEST3_CRASH_RELAUNCH: recoveredMs=$($swCrash.ElapsedMilliseconds) waRestored=$($waCrash.Bottom -eq $waBefore.Bottom) relaunchPid=$($p3.Id) relaunchDocks=$($d3.Count)"

  # 4. Secondary Monitor Resolution Change & Restore while active
  $secMon = [System.Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary } | Select-Object -First 1
  $rc720 = -1; $rcBack = -1; $secBottom720 = 0; $secBottomBack = 0
  if ($secMon) {
    $rc720 = [Rh02Win]::SetRes($secMon.DeviceName, 1280, 720)
    Start-Sleep -Milliseconds 800
    $d3Now = [Rh02Win]::FindDocks([uint32]$p3.Id)
    $secDock = $d3Now | Where-Object { $r = New-Object Rh02Win+RECT; [void][Rh02Win]::GetWindowRect($_, [ref]$r); $r.Left -ge 1920 } | Select-Object -First 1
    if ($secDock) { $r720 = New-Object Rh02Win+RECT; [void][Rh02Win]::GetWindowRect($secDock, [ref]$r720); $secBottom720 = $r720.Bottom }
    $rcBack = [Rh02Win]::SetRes($secMon.DeviceName, 1440, 900)
    Start-Sleep -Milliseconds 800
    $d3Back = [Rh02Win]::FindDocks([uint32]$p3.Id)
    $secDockBack = $d3Back | Where-Object { $r = New-Object Rh02Win+RECT; [void][Rh02Win]::GetWindowRect($_, [ref]$r); $r.Left -ge 1920 } | Select-Object -First 1
    if ($secDockBack) { $rBack = New-Object Rh02Win+RECT; [void][Rh02Win]::GetWindowRect($secDockBack, [ref]$rBack); $secBottomBack = $rBack.Bottom }
  }
  $null = [Rh02Win]::PostMessage($d3[0], 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  $null = $p3.WaitForExit(6000)
  Start-Sleep -Milliseconds 400
  Write-Output "RH02_TEST4_DISPLAY_CHANGE: rc720=$rc720 secBottom720=$secBottom720 rcBack=$rcBack secBottomBack=$secBottomBack t1After=$([Rh02Win]::IsWindowVisible($tray1)) t2After=$([Rh02Win]::IsWindowVisible($tray2)) abmAfter=$([Rh02Win]::GetAbmState())"
} finally {
  $secMonCleanup = [System.Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary } | Select-Object -First 1
  if ($secMonCleanup -and ($secMonCleanup.Bounds.Width -ne 1440 -or $secMonCleanup.Bounds.Height -ne 900)) {
    [void][Rh02Win]::SetRes($secMonCleanup.DeviceName, 1440, 900)
  }
  foreach ($proc in @($p1, $p2, $p3, $p4)) {
    if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
  }
  Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 300
}
