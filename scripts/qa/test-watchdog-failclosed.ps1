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
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder sb, int n);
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

  public static string FindLoaderModalDialogs() {
    var hits = new System.Collections.Generic.List<string>();
    EnumWindows((h, lp) => {
      if (!IsWindowVisible(h)) return true;
      var cls = new StringBuilder(64); GetClassName(h, cls, 64);
      var ttl = new StringBuilder(256); GetWindowText(h, ttl, 256);
      string t = ttl.ToString();
      string c = cls.ToString();
      if ((c == "#32770" && (t.Contains("16-Bit") || t.Contains("Unsupported") || t.Contains("Application Error") || t.Contains("Bad Image") || t.Contains("taskbar-watchdog"))) || t.Contains("Unsupported 16-Bit Application")) {
        hits.Add(c + ":" + t);
      }
      return true;
    }, IntPtr.Zero);
    return string.Join("; ", hits);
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
  Remove-Item Env:LIQUID_TASKBAR_SHELL_STATUS_PATH -ErrorAction SilentlyContinue
}

function Assert-NoLoaderModal([string]$stage) {
  $modals = [FailClosedQaWin]::FindLoaderModalDialogs()
  if (-not [string]::IsNullOrWhiteSpace($modals)) {
    throw "Detected OS modal dialog during $stage`: $modals"
  }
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

# Compile tiny genuine 64-bit AMD64 PE32+ helper stubs (/platform:x64) into artifacts\qa-staged-failclosed
$stubExit  = Join-Path $stageQaRoot "watchdog_stub_exit.exe"
$stubSleep = Join-Path $stageQaRoot "watchdog_stub_sleep.exe"
$cpX64Exit = New-Object System.CodeDom.Compiler.CompilerParameters
$cpX64Exit.GenerateExecutable = $true; $cpX64Exit.OutputAssembly = $stubExit; $cpX64Exit.CompilerOptions = "/target:exe /platform:x64"
Add-Type -CompilerParameters $cpX64Exit -TypeDefinition "using System; public class PStubExit { public static void Main() { Environment.Exit(0); } }"
$cpX64Sleep = New-Object System.CodeDom.Compiler.CompilerParameters
$cpX64Sleep.GenerateExecutable = $true; $cpX64Sleep.OutputAssembly = $stubSleep; $cpX64Sleep.CompilerOptions = "/target:exe /platform:x64"
Add-Type -CompilerParameters $cpX64Sleep -TypeDefinition "using System; using System.Threading; public class PStubSleep { public static void Main() { Thread.Sleep(30000); } }"

$origWorkArea = Get-WorkArea
$origState    = [FailClosedQaWin]::GetAbmState()
Write-Output ("Baseline OS State: trayVisible=$(Get-TrayVisible) workArea=$origWorkArea abmState=$origState")

$shellStatusFile = Join-Path $stageQaRoot "shell-status.json"
Assert-NoLoaderModal "baseline"

try {
  # Helper to run staged fail-closed launch & read recorded Safe Mode error
  function Test-StagedSafeModeCase([string]$caseDir, [string]$expectedPrefix) {
    Remove-Item $shellStatusFile -ErrorAction SilentlyContinue
    $env:LIQUID_TASKBAR_SHELL_STATUS_PATH = $shellStatusFile
    $proc = Start-Process (Join-Path $caseDir "liquid-taskbar.exe") -PassThru
    $cSw = [System.Diagnostics.Stopwatch]::StartNew(); $dockH = [IntPtr]::Zero
    while ($cSw.ElapsedMilliseconds -lt 15000) {
      $dockH = [FailClosedQaWin]::FindDock([uint32]$proc.Id)
      if ($dockH -ne [IntPtr]::Zero -and [FailClosedQaWin]::IsWindowVisible($dockH) -and (Test-Path $shellStatusFile)) { break }
      Start-Sleep -Milliseconds 120
    }
    Start-Sleep -Milliseconds 250
    Assert-NoLoaderModal $caseDir
    $vis = Get-TrayVisible; $wa = Get-WorkArea; $wdCnt = @(Get-Process -Name "taskbar-watchdog" -ErrorAction SilentlyContinue).Count
    $st = if (Test-Path $shellStatusFile) { Get-Content $shellStatusFile -Raw | ConvertFrom-Json } else { $null }
    [void][FailClosedQaWin]::PostMessage($dockH, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    [void]$proc.WaitForExit(5000)
    Remove-Item Env:LIQUID_TASKBAR_SHELL_STATUS_PATH -ErrorAction SilentlyContinue
    if ($dockH -eq [IntPtr]::Zero -or (-not $vis) -or $wa -ne $origWorkArea -or $wdCnt -ne 0 -or (-not $st) -or (-not $st.safeMode) -or ($st.lastError -notlike "$expectedPrefix*")) {
      throw "Fail-closed mismatch for ${caseDir}: tray=$vis wa=$wa wd=$wdCnt status=$(Get-Content $shellStatusFile -Raw -ErrorAction SilentlyContinue)"
    }
    return $st
  }

  # 1. Watchdog executable missing -> staged Release liquid-taskbar stays in Safe Mode (native tray visible, workArea untouched)
  $d1 = Stage-TempCopy "case1-missing" $false
  $st1 = Test-StagedSafeModeCase $d1 "watchdog_executable_missing"
  Write-Output ("Case 1 Missing Helper (Fail-Closed Safe Mode): trayVisible=$(Get-TrayVisible) workArea=$(Get-WorkArea) safeMode=$($st1.safeMode) lastError=$($st1.lastError) modals=0")

  # 2. Malformed PE binaries rejected BEFORE CreateProcess -> zero 16-Bit popup dialogs, Safe Mode error recorded
  # 2a: Non-MZ plaintext bytes (previously triggered Unsupported 16-Bit Application dialog)
  $d2a = Stage-TempCopy "case2a-non-mz" $false
  [System.IO.File]::WriteAllBytes((Join-Path $d2a "taskbar-watchdog.exe"), [System.Text.Encoding]::ASCII.GetBytes("CORRUPT_NON_PE_BINARY"))
  $st2a = Test-StagedSafeModeCase $d2a "watchdog_invalid_mz_signature"
  # 2b: Valid MZ + e_lfanew pointing to invalid PE signature
  $d2b = Stage-TempCopy "case2b-bad-pe" $false
  $badPe = New-Object byte[] 256
  $badPe[0] = 0x4D; $badPe[1] = 0x5A; $badPe[60] = 0x80
  [System.Text.Encoding]::ASCII.GetBytes("BAD!").CopyTo($badPe, 0x80)
  [System.IO.File]::WriteAllBytes((Join-Path $d2b "taskbar-watchdog.exe"), $badPe)
  $st2b = Test-StagedSafeModeCase $d2b "watchdog_invalid_pe_signature"
  # 2c: Valid MZ + PE + AMD64 + PE32 (0x010B instead of PE32+ 0x020B)
  $d2c = Stage-TempCopy "case2c-not-pe32plus" $false
  $pe32 = New-Object byte[] 512
  $pe32[0] = 0x4D; $pe32[1] = 0x5A; $pe32[60] = 0x80
  $pe32[0x80] = 0x50; $pe32[0x81] = 0x45; $pe32[0x82] = 0x00; $pe32[0x83] = 0x00 # PE\0\0
  $pe32[0x84] = 0x64; $pe32[0x85] = 0x86 # AMD64 (0x8664)
  $pe32[0x94] = 0xE0; $pe32[0x95] = 0x00 # SizeOfOptionalHeader = 224
  $pe32[0x96] = 0x02; $pe32[0x97] = 0x00 # IMAGE_FILE_EXECUTABLE_IMAGE
  $pe32[0x98] = 0x0B; $pe32[0x99] = 0x01 # PE32 magic 0x010B (NOT PE32+ 0x020B)
  [System.IO.File]::WriteAllBytes((Join-Path $d2c "taskbar-watchdog.exe"), $pe32)
  $st2c = Test-StagedSafeModeCase $d2c "watchdog_not_pe32_plus"
  # 2d: Valid MZ + PE + wrong machine architecture (x86 0x014C instead of AMD64 0x8664)
  $d2d = Stage-TempCopy "case2d-x86-arch" $false
  $peX86 = [byte[]]$pe32.Clone(); $peX86[0x84] = 0x4C; $peX86[0x85] = 0x01
  [System.IO.File]::WriteAllBytes((Join-Path $d2d "taskbar-watchdog.exe"), $peX86)
  $st2d = Test-StagedSafeModeCase $d2d "watchdog_unsupported_machine_arch"
  Write-Output ("Case 2 Malformed PE Pre-Validation (Zero Modals): nonMz=$($st2a.lastError) badPe=$($st2b.lastError) nonPe32Plus=$($st2c.lastError) x86Arch=$($st2d.lastError) trayVisible=$(Get-TrayVisible) modals=0")

  # 3. Watchdog exits immediately after launch without signaling ready -> fails closed
  $d3 = Stage-TempCopy "case3-exit-immediately" $false $stubExit
  $st3 = Test-StagedSafeModeCase $d3 "watchdog_exited_before_ready"
  Write-Output ("Case 3 Immediate-Exit Stub (No Ready Signal): trayVisible=$(Get-TrayVisible) workArea=$(Get-WorkArea) lastError=$($st3.lastError) watchdogs=0")

  # 4. Watchdog readiness handshake timeout (sleeps > 1800ms without signaling ready) -> fails closed & kills hung helper
  $d4 = Stage-TempCopy "case4-timeout" $false $stubSleep
  $st4 = Test-StagedSafeModeCase $d4 "watchdog_ready_timeout"
  Write-Output ("Case 4 Handshake Timeout (Hung Helper Killed): trayVisible=$(Get-TrayVisible) workArea=$(Get-WorkArea) lastError=$($st4.lastError) watchdogs=0")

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
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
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

  Assert-NoLoaderModal "post-run"
  Write-Output "ALL_10_FAILCLOSED_STAGE631_TESTS_PASSED"
} finally {
  Cleanup-Procs
}
