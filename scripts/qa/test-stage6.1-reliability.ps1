Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class Stage61RelWin {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);

  public static IntPtr FindLiquidDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var t = new StringBuilder(128);
        GetWindowText(h, t, 128);
        RECT r; GetWindowRect(h, out r);
        if (t.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 500 && (r.Bottom - r.Top) >= 40) {
          found = h;
          return false;
        }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage6.1\reliability"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$qaPhase   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaCmd     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$dockHwnd = [Stage61RelWin]::FindLiquidDock([uint32]$proc.Id)
$rect = New-Object Stage61RelWin+RECT
[void][Stage61RelWin]::GetWindowRect($dockHwnd, [ref]$rect)
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top

function Send-Cmd([string]$json, [int]$waitMs = 350) {
  $json | Set-Content -Path $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds $waitMs
  if (Test-Path $qaMetrics) { return (Get-Content $qaMetrics -Raw | ConvertFrom-Json) }
  return $null
}

function Wait-Ready([string]$expected) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 2000) {
    if (Test-Path $qaReady) {
      $val = (Get-Content $qaReady -ErrorAction SilentlyContinue | Out-String).Trim()
      if ($val -eq $expected) { return $true }
    }
    Start-Sleep -Milliseconds 12
  }
  return $false
}

function Capture-RelShot([string]$outFile) {
  try {
    "freeze" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "frozen")
    Start-Sleep -Milliseconds 160
    "reveal" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "revealed")
    Start-Sleep -Milliseconds 50
    $bmp = New-Object System.Drawing.Bitmap(($w + 16), ($h + 16))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen([Math]::Max(0, $rect.Left - 8), [Math]::Max(0, $rect.Top - 8), 0, 0, $bmp.Size)
    $g.Dispose(); $bmp.Save($outFile, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  } finally {
    Remove-Item $qaPhase -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 60
  }
}

try {
  Write-Output "=== Stage 6.1 Task 6: Live WebGL Reliability & Resource Lifecycle Audit ==="

  # 1. Baseline visible dock
  $m0 = Send-Cmd '{"mode":"webgl","width":512,"height":48,"forceShowDock":true}' 450
  $c0 = $m0.lifecycle.creations
  $d0 = $m0.lifecycle.disposals
  Write-Output ("1. Baseline WebGL: vis=$([Stage61RelWin]::IsWindowVisible($dockHwnd)) creations=$c0 disposals=$d0 lost=$($m0.lifecycle.contextLost) fbo=$($m0.lifecycle.fboW)x$($m0.lifecycle.fboH) pendingQueries=$($m0.lifecycle.pendingQueries) gpuTimer=$($m0.lifecycle.gpuTimerSupported)")
  Capture-RelShot (Join-Path $outDir "01-baseline-webgl.png")

  # 2. Simulate WebGL context loss -> verify automatic Canvas fallback without destroying context
  $mLoss = Send-Cmd '{"simulateContextLoss":"lose"}' 400
  Write-Output ("2. Context Lost: lost=$($mLoss.lifecycle.contextLost) contextLosses=$($mLoss.lifecycle.contextLosses) creations=$($mLoss.lifecycle.creations) disposals=$($mLoss.lifecycle.disposals)")
  Capture-RelShot (Join-Path $outDir "02-context-lost-canvas-fallback.png")

  # 3. Restore WebGL context -> verify recovery on SAME WebGL context (zero duplicate creation)
  $mRest = Send-Cmd '{"simulateContextLoss":"restore"}' 550
  Write-Output ("3. Context Restored: lost=$($mRest.lifecycle.contextLost) restorations=$($mRest.lifecycle.restorations) creations=$($mRest.lifecycle.creations) disposals=$($mRest.lifecycle.disposals)")
  if ($mRest.lifecycle.creations -ne $c0) { throw "Duplicate WebGL context created on restore! Expected $c0 got $($mRest.lifecycle.creations)" }
  Capture-RelShot (Join-Path $outDir "03-context-restored-webgl.png")

  # 4. Simulated initialization failure -> permanent Canvas fallback + recovery when cleared
  $mFail = Send-Cmd '{"simulateInitFail":true}' 450
  Capture-RelShot (Join-Path $outDir "04-init-fail-canvas-fallback.png")
  Write-Output ("4a. Init Failure Fallback: mode=$($mFail.mode) activeContexts=$($mFail.lifecycle.activeContexts) disposals=$($mFail.lifecycle.disposals)")
  if ($mFail.mode -ne "canvas" -or $mFail.lifecycle.activeContexts -ne 0) { throw "Expected activeContexts=0 and Canvas fallback on init fail!" }
  $mRec = Send-Cmd '{"simulateInitFail":false}' 650
  Write-Output ("4b. Recovery from Init Failure: mode=$($mRec.mode) activeContexts=$($mRec.lifecycle.activeContexts) creations=$($mRec.lifecycle.creations) disposals=$($mRec.lifecycle.disposals) lost=$($mRec.lifecycle.contextLost)")
  if ($mRec.lifecycle.activeContexts -ne 1 -or ($mRec.lifecycle.creations - $mRec.lifecycle.disposals) -ne 1) { throw "WebGL resource leak or context count mismatch after recovery!" }

  # 5. Dock Hide/Show cycle (verify zero duplicate WebGL contexts across hide/show)
  [void](Send-Cmd '{"forceShowDock":false}' 450)
  $visHidden = [Stage61RelWin]::IsWindowVisible($dockHwnd)
  $mShow = Send-Cmd '{"forceShowDock":true}' 500
  $visShown = [Stage61RelWin]::IsWindowVisible($dockHwnd)
  Write-Output ("5. Dock Hide/Show: visWhileHidden=$visHidden visAfterShow=$visShown creations=$($mShow.lifecycle.creations) disposals=$($mShow.lifecycle.disposals)")
  if ($mShow.lifecycle.creations -ne $mRec.lifecycle.creations) { throw "Hide/Show recreated WebGL context unexpectedly!" }

  # 6. Theme & Blur Mode changes + Dock Height resize (verify FBO resize without recreating context)
  [void](Send-Cmd '{"themePatch":{"dockHeight":68,"cornerRadius":34,"blurMode":"blur"}}' 450)
  $mTall = Send-Cmd '{"forceShowDock":true}' 350
  Write-Output ("6. Dock Height Resize (60->68): fbo=$($mTall.lifecycle.fboW)x$($mTall.lifecycle.fboH) creations=$($mTall.lifecycle.creations) pendingQueries=$($mTall.lifecycle.pendingQueries)")
  [void](Send-Cmd '{"themePatch":{"dockHeight":60,"cornerRadius":30,"blurMode":"none"}}' 400)
} finally {
  '{"mode":"webgl","width":512,"height":48,"forceShowDock":null,"blurModeOverride":null,"veilAlphaOverride":null,"simulateInitFail":false}' | Set-Content -Path $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 250
}
