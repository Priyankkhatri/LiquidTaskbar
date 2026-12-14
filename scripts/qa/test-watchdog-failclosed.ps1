$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class FailClosedQaWin {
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
  [DllImport("kernel32.dll", SetLastError = true)] public static extern bool DuplicateHandle(IntPtr hSrcProc, IntPtr hSrc, IntPtr hTgtProc, out IntPtr hTgt, uint access, bool inherit, uint opts);
  [DllImport("kernel32.dll")] public static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);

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

  public static uint GetAbmState() {
    var abd = new APPBARDATA { cbSize = (uint)Marshal.SizeOf(typeof(APPBARDATA)) };
    abd.hWnd = FindWindow("Shell_TrayWnd", null);
    return (uint)SHAppBarMessage(0x00000004, ref abd);
  }
}
"@

$pkgDir      = "D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64"
$pkgMain     = Join-Path $pkgDir "liquid-taskbar.exe"
$pkgWd       = Join-Path $pkgDir "taskbar-watchdog.exe"
$stageQaRoot = "D:\LiquidTaskbar\artifacts\qa-staged-failclosed"
$telFile     = Join-Path $stageQaRoot "watchdog-telemetry.json"

if (-not (Test-Path $pkgMain) -or -not (Test-Path $pkgWd)) {
  throw "Missing staged portable package binaries under $pkgDir"
}

function Get-TrayVisible {
  $t = [FailClosedQaWin]::FindWindow("Shell_TrayWnd", $null)
  return [FailClosedQaWin]::IsWindowVisible($t)
}
function Get-WorkArea {
  $w = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  return "$($w.Left),$($w.Top),$($w.Right),$($w.Bottom)"
}
function Cleanup-Procs {
  Get-Process -Name "liquid-taskbar","taskbar-watchdog","watchdog_stub_exit","watchdog_stub_sleep","decoy_child" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 300
  [void](& $pkgWd "--pid" "999999" "--work-area" "0,0,1920,1080" 2>&1)
  Remove-Item Env:LIQUID_TASKBAR_WATCHDOG_TELEMETRY -ErrorAction SilentlyContinue
}

function Stage-TempCopy([string]$subName, [bool]$includeWatchdog, [string]$customWatchdogExe = $null) {
  $dir = Join-Path $stageQaRoot $subName
  if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  Copy-Item $pkgMain (Join-Path $dir "liquid-taskbar.exe") -Force
  $dll = Join-Path $pkgDir "WebView2Loader.dll"
  if (Test-Path $dll) { Copy-Item $dll (Join-Path $dir "WebView2Loader.dll") -Force }
  if ($customWatchdogExe) {
    Copy-Item $customWatchdogExe (Join-Path $dir "taskbar-watchdog.exe") -Force
  } elseif ($includeWatchdog) {
    Copy-Item $pkgWd (Join-Path $dir "taskbar-watchdog.exe") -Force
  }
  return $dir
}

Cleanup-Procs
New-Item -ItemType Directory -Path $stageQaRoot -Force | Out-Null

# Compile tiny real Win32 test helper stubs (immediate exit + slow sleep) into artifacts\qa-staged-failclosed
$stubExit  = Join-Path $stageQaRoot "watchdog_stub_exit.exe"
$stubSleep = Join-Path $stageQaRoot "watchdog_stub_sleep.exe"
Add-Type -OutputType ConsoleApplication -OutputAssembly $stubExit  -TypeDefinition "using System; public class P { public static void Main() { Environment.Exit(0); } }"
Add-Type -OutputType ConsoleApplication -OutputAssembly $stubSleep -TypeDefinition "using System; using System.Threading; public class P { public static void Main() { Thread.Sleep(30000); } }"

$origWorkArea = Get-WorkArea
$origState    = [FailClosedQaWin]::GetAbmState()
Write-Output ("Baseline OS State: trayVisible=$(Get-TrayVisible) workArea=$origWorkArea abmState=$origState")

try {
  # 1. Watchdog executable missing -> staged Release liquid-taskbar stays in Safe Mode (native tray visible, workArea untouched)
  $d1 = Stage-TempCopy "case1-missing" $false
  $p1 = Start-Process (Join-Path $d1 "liquid-taskbar.exe") -PassThru
  $sw = [System.Diagnostics.Stopwatch]::StartNew(); $hwnd1 = [IntPtr]::Zero
  while ($sw.ElapsedMilliseconds -lt 15000) {
    $hwnd1 = [FailClosedQaWin]::FindDock([uint32]$p1.Id)
    if ($hwnd1 -ne [IntPtr]::Zero -and [FailClosedQaWin]::IsWindowVisible($hwnd1)) { break }
    Start-Sleep -Milliseconds 150
  }
  Start-Sleep -Milliseconds 500
  $vis1 = Get-TrayVisible; $wa1 = Get-WorkArea; $wd1 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  [void][FailClosedQaWin]::PostMessage($hwnd1, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$p1.WaitForExit(5000)
  Write-Output ("Case 1 Missing Helper (Fail-Closed Safe Mode): dockShown=$($hwnd1 -ne [IntPtr]::Zero) trayVisible=$vis1 workArea=$wa1 watchdogs=$wd1")
  if ($hwnd1 -eq [IntPtr]::Zero -or (-not $vis1) -or $wa1 -ne $origWorkArea -or $wd1 -ne 0) { throw "Case 1 failed!" }

  # 2. Watchdog executable corrupt / fails to launch -> stays in Safe Mode
  $d2 = Stage-TempCopy "case2-corrupt" $false
  Set-Content (Join-Path $d2 "taskbar-watchdog.exe") -Value "CORRUPT_NON_PE_BINARY" -Encoding Ascii
  $p2 = Start-Process (Join-Path $d2 "liquid-taskbar.exe") -PassThru
  $sw.Restart(); $hwnd2 = [IntPtr]::Zero
  while ($sw.ElapsedMilliseconds -lt 15000) {
    $hwnd2 = [FailClosedQaWin]::FindDock([uint32]$p2.Id)
    if ($hwnd2 -ne [IntPtr]::Zero -and [FailClosedQaWin]::IsWindowVisible($hwnd2)) { break }
    Start-Sleep -Milliseconds 150
  }
  Start-Sleep -Milliseconds 500
  $vis2 = Get-TrayVisible; $wa2 = Get-WorkArea; $wd2 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  [void][FailClosedQaWin]::PostMessage($hwnd2, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$p2.WaitForExit(5000)
  Write-Output ("Case 2 Launch Failure (Corrupt Helper): dockShown=$($hwnd2 -ne [IntPtr]::Zero) trayVisible=$vis2 workArea=$wa2 watchdogs=$wd2")
  if ($hwnd2 -eq [IntPtr]::Zero -or (-not $vis2) -or $wa2 -ne $origWorkArea -or $wd2 -ne 0) { throw "Case 2 failed!" }

  # 3. Watchdog exits immediately after launch without signaling ready -> fails closed
  $d3 = Stage-TempCopy "case3-exit-immediately" $false $stubExit
  $p3 = Start-Process (Join-Path $d3 "liquid-taskbar.exe") -PassThru
  $sw.Restart(); $hwnd3 = [IntPtr]::Zero
  while ($sw.ElapsedMilliseconds -lt 15000) {
    $hwnd3 = [FailClosedQaWin]::FindDock([uint32]$p3.Id)
    if ($hwnd3 -ne [IntPtr]::Zero -and [FailClosedQaWin]::IsWindowVisible($hwnd3)) { break }
    Start-Sleep -Milliseconds 150
  }
  Start-Sleep -Milliseconds 500
  $vis3 = Get-TrayVisible; $wa3 = Get-WorkArea; $wd3 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  [void][FailClosedQaWin]::PostMessage($hwnd3, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$p3.WaitForExit(5000)
  Write-Output ("Case 3 Immediate-Exit Stub (No Ready Signal): dockShown=$($hwnd3 -ne [IntPtr]::Zero) trayVisible=$vis3 workArea=$wa3 watchdogs=$wd3")
  if ($hwnd3 -eq [IntPtr]::Zero -or (-not $vis3) -or $wa3 -ne $origWorkArea -or $wd3 -ne 0) { throw "Case 3 failed!" }

  # 4. Watchdog readiness handshake timeout (sleeps > 1800ms without signaling ready) -> fails closed & kills hung helper
  $d4 = Stage-TempCopy "case4-timeout" $false $stubSleep
  $p4 = Start-Process (Join-Path $d4 "liquid-taskbar.exe") -PassThru
  $sw.Restart(); $hwnd4 = [IntPtr]::Zero
  while ($sw.ElapsedMilliseconds -lt 18000) {
    $hwnd4 = [FailClosedQaWin]::FindDock([uint32]$p4.Id)
    if ($hwnd4 -ne [IntPtr]::Zero -and [FailClosedQaWin]::IsWindowVisible($hwnd4)) { break }
    Start-Sleep -Milliseconds 150
  }
  Start-Sleep -Milliseconds 500
  $vis4 = Get-TrayVisible; $wa4 = Get-WorkArea; $wd4 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  [void][FailClosedQaWin]::PostMessage($hwnd4, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  [void]$p4.WaitForExit(5000)
  Write-Output ("Case 4 Handshake Timeout (Hung Helper Killed): dockShown=$($hwnd4 -ne [IntPtr]::Zero) trayVisible=$vis4 workArea=$wa4 watchdogs=$wd4")
  if ($hwnd4 -eq [IntPtr]::Zero -or (-not $vis4) -or $wa4 -ne $origWorkArea -or $wd4 -ne 0) { throw "Case 4 failed!" }

  # 5. Invalid/Mismatched Inherited Handle Proof (GetProcessId mismatch -> rejected -> OpenProcess fallback monitors REAL parent!)
  # Launch decoy (target for wrong handle) + realTarget (intended --pid parent)
  Remove-Item $telFile -ErrorAction SilentlyContinue
  $wdPidFile   = Join-Path $stageQaRoot "case5.pid"
  Remove-Item $wdPidFile -ErrorAction SilentlyContinue
  $launcherExe = Join-Path $stageQaRoot "mismatch_launcher.exe"
  $launcherCs = @"
using System;
using System.IO;
using System.Diagnostics;
using System.Runtime.InteropServices;
public class MismatchLauncher {
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool DuplicateHandle(IntPtr hSrcP, IntPtr hSrc, IntPtr hTgtP, out IntPtr hTgt, uint acc, bool inherit, uint opt);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  public static int Main(string[] args) {
    string wdExe = args[0]; int decoyPid = int.Parse(args[1]); int realPid = int.Parse(args[2]);
    string tel = args[3]; string readyName = args[4]; string stopName = args[5]; string wa = args[6]; string pidOut = args[7];
    Process decoy = Process.GetProcessById(decoyPid);
    IntPtr inh;
    if (!DuplicateHandle(GetCurrentProcess(), decoy.Handle, GetCurrentProcess(), out inh, 0x00101000u, true, 0)) return 10;
    var psi = new ProcessStartInfo(wdExe, "--pid " + realPid + " --parent-handle " + inh.ToInt64() + " --ready-event " + readyName + " --stop-event " + stopName + " --work-area " + wa + " --telemetry-file \"" + tel + "\"");
    psi.UseShellExecute = false; psi.CreateNoWindow = true;
    Process wd = Process.Start(psi);
    File.WriteAllText(pidOut, wd.Id.ToString());
    return 0;
  }
}
"@
  Add-Type -OutputType WindowsApplication -OutputAssembly $launcherExe -TypeDefinition $launcherCs
  $decoy = Start-Process $stubSleep -WindowStyle Hidden -PassThru
  $realP = Start-Process $stubSleep -WindowStyle Hidden -PassThru
  Start-Sleep -Milliseconds 150
  $ready5 = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, "Local\Stage631ReadyCase5")
  $stop5  = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, "Local\Stage631StopCase5")
  [void](Start-Process $launcherExe -ArgumentList @($pkgWd, $decoy.Id, $realP.Id, $telFile, "Local\Stage631ReadyCase5", "Local\Stage631StopCase5", $origWorkArea, $wdPidFile) -WindowStyle Hidden -PassThru)
  $sw5 = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw5.ElapsedMilliseconds -lt 3000 -and (-not (Test-Path $wdPidFile))) { Start-Sleep -Milliseconds 30 }
  if (-not (Test-Path $wdPidFile)) { throw "mismatch_launcher did not write PID file" }
  $wdPid5 = [int](Get-Content $wdPidFile -Raw).Trim()
  $readySignaled5 = $ready5.WaitOne(2000)
  $wdProc5 = Get-Process -Id $wdPid5 -ErrorAction SilentlyContinue
  if (-not $wdProc5) { throw "Case 5 watchdog ($wdPid5) exited early! tel=$(Get-Content $telFile -Raw -ErrorAction SilentlyContinue)" }
  # Kill DECOY first -> watchdog MUST stay alive (proves it rejected decoy handle & opened realP!)
  [void][FailClosedQaWin]::TerminateProcess($decoy.Handle, 1)
  [void]$decoy.WaitForExit(2000)
  $stillAliveAfterDecoyKill = -not $wdProc5.WaitForExit(350)
  # Now kill REAL parent -> watchdog MUST wake and exit cleanly!
  [void][FailClosedQaWin]::TerminateProcess($realP.Handle, 1)
  [void]$realP.WaitForExit(2000)
  $exitedOnRealKill = $wdProc5.WaitForExit(2000)
  $tel5 = Get-Content $telFile -Raw | ConvertFrom-Json
  $ready5.Dispose(); $stop5.Dispose()
  Write-Output ("Case 5 Mismatched Inherited Handle Proof: ready=$readySignaled5 rejected=$($tel5.rejectedReason) mechanism=$($tel5.mechanism) validatedPid=$($tel5.validatedHandlePid) expectedPid=$($realP.Id) survivedDecoyKill=$stillAliveAfterDecoyKill exitedOnRealKill=$exitedOnRealKill wait=$($tel5.waitResult)")
  if (-not $readySignaled5 -or $tel5.rejectedReason -ne "inherited_handle_pid_mismatch" -or $tel5.mechanism -ne "open_process_fallback" -or $tel5.validatedHandlePid -ne $realP.Id -or (-not $stillAliveAfterDecoyKill) -or (-not $exitedOnRealKill)) {
    throw "Case 5 GetProcessId mismatch validation proof failed!"
  }

  # 6. Failed OpenProcess fallback (invalid inherited handle + dead/invalid PID + --ready-event) -> ready NOT signaled, exit non-zero
  $tel6Path = Join-Path $stageQaRoot "tel6.json"
  Remove-Item $tel6Path -ErrorAction SilentlyContinue
  $ready6 = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, "Local\Stage631ReadyCase6")
  $stop6  = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, "Local\Stage631StopCase6")
  $wd6 = Start-Process $pkgWd -ArgumentList @("--pid","999999","--parent-handle","999999","--ready-event","Local\Stage631ReadyCase6","--stop-event","Local\Stage631StopCase6","--telemetry-file",$tel6Path) -PassThru -WindowStyle Hidden
  $readySignaled6 = $ready6.WaitOne(400)
  [void]$wd6.WaitForExit(3000)
  $tel6 = Get-Content $tel6Path -Raw | ConvertFrom-Json
  $ready6.Dispose(); $stop6.Dispose()
  Write-Output ("Case 6 Failed OpenProcess Fallback: exitCode=$($wd6.ExitCode) readySignaled=$readySignaled6 mechanism=$($tel6.mechanism) rejected=$($tel6.rejectedReason) wait=$($tel6.waitResult)")
  if ($readySignaled6 -or $wd6.ExitCode -eq 0 -or $tel6.mechanism -ne "open_process_failed") {
    throw "Case 6 failed OpenProcess validation!"
  }

  # 7 & 10. Staged Portable Package Release Run -> Verify genuine inherited handle validation telemetry + TerminateProcess recovery
  Remove-Item $telFile -ErrorAction SilentlyContinue
  $env:LIQUID_TASKBAR_WATCHDOG_TELEMETRY = $telFile
  $p7 = Start-Process $pkgMain -PassThru
  $hwnd7 = [IntPtr]::Zero; $wd7 = $null
  $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 20000) {
    $hwnd7 = [FailClosedQaWin]::FindDock([uint32]$p7.Id)
    $wd7 = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hwnd7 -ne [IntPtr]::Zero -and $wd7 -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 150
  }
  Remove-Item Env:LIQUID_TASKBAR_WATCHDOG_TELEMETRY -ErrorAction SilentlyContinue
  if (-not $wd7 -or (Get-TrayVisible)) { throw "Case 7/10 staged package did not hide tray under confirmed watchdog!" }
  Start-Sleep -Milliseconds 120
  $tel7Pre = Get-Content $telFile -Raw | ConvertFrom-Json
  [void][FailClosedQaWin]::TerminateProcess($p7.Handle, 77)
  [void]$p7.WaitForExit(3000)
  $swRec = [System.Diagnostics.Stopwatch]::StartNew(); $rec7 = $false
  while ($swRec.ElapsedMilliseconds -lt 5000) {
    Start-Sleep -Milliseconds 100
    if ((Get-TrayVisible) -and (@(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count -eq 0)) { $rec7 = $true; break }
  }
  $tel7Post = Get-Content $telFile -Raw | ConvertFrom-Json
  Write-Output ("Case 7/10 Staged Release Inherited-Handle & TerminateProcess: mechanism=$($tel7Pre.mechanism) validatedPid=$($tel7Pre.validatedHandlePid) mainPid=$($p7.Id) recovered=$rec7 elapsedMs=$($swRec.ElapsedMilliseconds) finalWait=$($tel7Post.waitResult) workArea=$(Get-WorkArea) abm=$([FailClosedQaWin]::GetAbmState())")
  if (-not $rec7 -or $tel7Pre.mechanism -ne "inherited_handle_validated" -or $tel7Pre.validatedHandlePid -ne $p7.Id) {
    throw "Case 7/10 inherited handle validation or TerminateProcess recovery failed!"
  }

  # 8. Staged Release Watchdog Kill + Confirmed Respawn -> Main Kill Recovery
  $p8 = Start-Process $pkgMain -PassThru
  $wd8 = $null; $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 20000) {
    $wd8 = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wd8 -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 150
  }
  $oldWd8 = $wd8.Id
  Stop-Process -Id $oldWd8 -Force
  Start-Sleep -Milliseconds 950
  $wd8New = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $wd8New -or $wd8New.Id -eq $oldWd8) { throw "Case 8 watchdog failed to respawn in staged release!" }
  [void][FailClosedQaWin]::TerminateProcess($p8.Handle, 88)
  [void]$p8.WaitForExit(3000)
  Start-Sleep -Milliseconds 500
  $vis8 = Get-TrayVisible; $wa8 = Get-WorkArea; $orp8 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 8 Watchdog Kill & Respawn Recovery: oldPid=$oldWd8 newPid=$($wd8New.Id) trayVisible=$vis8 workArea=$wa8 orphans=$orp8")
  if (-not $vis8 -or $wa8 -ne $origWorkArea -or $orp8 -ne 0) { throw "Case 8 recovery failed!" }

  # 9. Staged Release Normal WM_CLOSE -> Clean Exit, Zero Orphans
  $p9 = Start-Process $pkgMain -PassThru
  $hwnd9 = [IntPtr]::Zero; $wd9 = $null; $sw.Restart()
  while ($sw.ElapsedMilliseconds -lt 20000) {
    $hwnd9 = [FailClosedQaWin]::FindDock([uint32]$p9.Id)
    $wd9 = Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hwnd9 -ne [IntPtr]::Zero -and $wd9 -and (-not (Get-TrayVisible))) { break }
    Start-Sleep -Milliseconds 150
  }
  [void][FailClosedQaWin]::PostMessage($hwnd9, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
  $clean9 = $p9.WaitForExit(6000)
  Start-Sleep -Milliseconds 400
  $vis9 = Get-TrayVisible; $wa9 = Get-WorkArea; $orp9 = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
  Write-Output ("Case 9 Staged Release WM_CLOSE: cleanExit=$clean9 exitCode=$(if ($clean9) { $p9.ExitCode } else { 'timeout' }) trayVisible=$vis9 workArea=$wa9 orphans=$orp9")
  if (-not $clean9 -or $p9.ExitCode -ne 0 -or (-not $vis9) -or $wa9 -ne $origWorkArea -or $orp9 -ne 0) {
    throw "Case 9 clean WM_CLOSE failed!"
  }

  Write-Output "ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED"
} finally {
  Cleanup-Procs
}
