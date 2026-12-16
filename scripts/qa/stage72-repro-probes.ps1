$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) { throw "BLOCKED: Lock screen active." }

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class Repro72Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
  public static IntPtr FindDock(uint pid) {
    IntPtr f = IntPtr.Zero;
    EnumWindows((h,l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var s = new StringBuilder(128); GetWindowText(h,s,128);
        if (s.ToString() == "LiquidTaskbar") { f = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return f;
  }
  public static int CountTooltips(uint pid) {
    int n = 0;
    EnumWindows((h,l) => {
      if (!IsWindowVisible(h)) return true;
      var c = new StringBuilder(128); GetClassName(h,c,128);
      if (c.ToString() == "LiquidTaskbarTooltipClass") {
        uint p; GetWindowThreadProcessId(h, out p); if (p == pid) n++;
      }
      return true;
    }, IntPtr.Zero);
    return n;
  }
}
"@

$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$proc = $null; $dockHwnd = [IntPtr]::Zero
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 25000) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Repro72Win]::FindDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Repro72Win]::IsWindowVisible($dockHwnd)) { break }
  }
  Start-Sleep -Milliseconds 250
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "Dock not found" }

function Send-Cmd([string]$j, [int]$ms = 200) {
  [System.IO.File]::WriteAllText($qaCmd, $j, [System.Text.Encoding]::ASCII)
  Start-Sleep -Milliseconds $ms
}

try {
  # PROBE 1 (BUG-723): 20x Rapid WebGL <-> Canvas renderer toggle
  for ($i = 1; $i -le 20; $i++) {
    Send-Cmd '{"mode":"canvas"}' 110
    Send-Cmd '{"mode":"webgl"}' 150
  }
  Start-Sleep -Milliseconds 300
  $m = Get-Content $qaMetrics -Raw | ConvertFrom-Json
  Write-Output ("PROBE_723_20x_Switch: mode=$($m.mode) webglFallback=$($m.webglFallback) creations=$($m.lifecycle.creations) disposals=$($m.lifecycle.disposals) active=$($m.lifecycle.activeContexts) losses=$($m.lifecycle.contextLosses)")

  # PROBE 2 (BUG-721): Hover same button -> fullscreen hide while hovering -> return -> hover SAME button again!
  Send-Cmd '{"mode":"webgl","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating"}}' 350
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $all = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $batt = $all | Where-Object { $_.Current.Name -match "%" -and $_.Current.ControlType.ProgrammaticName -eq "ControlType.Button" } | Select-Object -First 1
  if ($batt) {
    $br = $batt.Current.BoundingRectangle
    $cx = [int]($br.Left + $br.Width / 2); $cy = [int]($br.Top + $br.Height / 2)
    [void][Repro72Win]::SetCursorPos($cx - 6, $cy); [Repro72Win]::mouse_event(0x0001, 2, 0, 0, [UIntPtr]::Zero)
    [void][Repro72Win]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 600
    $preTips = [Repro72Win]::CountTooltips([uint32]$proc.Id)
    # Hide dock via forceShowDock=false while cursor stays over button (simulates F11 fullscreen hide!)
    Send-Cmd '{"forceShowDock":false}' 400
    $duringHideTips = [Repro72Win]::CountTooltips([uint32]$proc.Id)
    # Unhide dock -> keep/re-jiggle cursor on SAME button
    Send-Cmd '{"forceShowDock":true}' 400
    [void][Repro72Win]::SetCursorPos($cx - 2, $cy); [Repro72Win]::mouse_event(0x0001, 2, 0, 0, [UIntPtr]::Zero)
    [void][Repro72Win]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 650
    $postReturnTips = [Repro72Win]::CountTooltips([uint32]$proc.Id)
    Write-Output ("PROBE_721_Tooltip_After_Hide: preTips=$preTips duringHideTips=$duringHideTips postReturnSameButtonTips=$postReturnTips")
  }
} finally {
  [void][Repro72Win]::SetCursorPos(200, 500)
  Send-Cmd '{"mode":"webgl","forceShowDock":null}' 200
}
