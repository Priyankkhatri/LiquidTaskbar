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

public class Stage71DiagWin {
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

  public static IntPtr FindDock(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var sb = new StringBuilder(128);
        GetWindowText(h, sb, 128);
        if (sb.ToString() == "LiquidTaskbar") { found = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }

  public static List<string> FindTooltipWindows(uint pid) {
    var list = new List<string>();
    EnumWindows((h, lp) => {
      if (!IsWindowVisible(h)) return true;
      var cls = new StringBuilder(128); GetClassName(h, cls, 128);
      var cn = cls.ToString();
      if (cn.IndexOf("Tooltip", StringComparison.OrdinalIgnoreCase) >= 0 || cn.StartsWith("Chrome_WidgetWin")) {
        uint p; GetWindowThreadProcessId(h, out p);
        var txt = new StringBuilder(128); GetWindowText(h, txt, 128);
        RECT r; GetWindowRect(h, out r);
        if (txt.ToString() != "LiquidTaskbar" && (p == pid || cn.IndexOf("Tooltip", StringComparison.OrdinalIgnoreCase) >= 0)) {
          list.Add(cn + " pid=" + p + " rect=" + r.Left + "," + r.Top + "," + r.Right + "," + r.Bottom + " txt=" + txt);
        }
      }
      return true;
    }, IntPtr.Zero);
    return list;
  }
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\stage7.1"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaPhase = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaRaw = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path"
Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue

$proc = $null; $dockHwnd = [IntPtr]::Zero
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 25000) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Stage71DiagWin]::FindDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Stage71DiagWin]::IsWindowVisible($dockHwnd)) { break }
  }
  Start-Sleep -Milliseconds 250
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "LiquidTaskbar HWND not found" }

# Non-TopMost background test window containing high-contrast color blocks + crisp horizontal/vertical lines + text
$bg = New-Object System.Windows.Forms.Form
$bg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$bg.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$bg.Bounds = New-Object System.Drawing.Rectangle(0, 0, 1920, 1080)
$bg.ShowInTaskbar = $false
$bg.BackColor = [System.Drawing.Color]::FromArgb(14, 18, 26)
$bg.Add_Paint({
  param($s, $e)
  $g = $e.Graphics
  $bands = @(
    [System.Drawing.Color]::FromArgb(15, 23, 42),
    [System.Drawing.Color]::FromArgb(220, 38, 38),
    [System.Drawing.Color]::FromArgb(14, 165, 233),
    [System.Drawing.Color]::FromArgb(234, 179, 8),
    [System.Drawing.Color]::FromArgb(248, 250, 252)
  )
  for ($i = 0; $i -lt 5; $i++) {
    $b = New-Object System.Drawing.SolidBrush($bands[$i])
    $g.FillRectangle($b, 480 + $i * 192, 0, 192, 1080)
    $b.Dispose()
  }
  $penB = New-Object System.Drawing.Pen([System.Drawing.Color]::Black, 2)
  $penW = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 2)
  $fnt = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
  $tbW = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $tbK = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::Black)
  foreach ($yy in @(14, 38, 66, 995, 1020, 1044)) {
    $g.DrawString("STAGE 7.1 OPTICAL TEST: Sharp Text & High-Contrast Stripes (1234567890)", $fnt, $tbW, 560, $yy)
    $g.DrawString("DARK TEXT LINE ON BRIGHT", $fnt, $tbK, 1180, $yy)
    $g.DrawLine($penW, 480, $yy + 22, 1440, $yy + 22)
  }
  $penB.Dispose(); $penW.Dispose(); $fnt.Dispose(); $tbW.Dispose(); $tbK.Dispose()
})
$bg.Show()
# Place $bg directly beneath $dockHwnd (NOT HWND_TOPMOST and NOT buried under IDE windows)
[void][Stage71DiagWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
[System.Windows.Forms.Application]::DoEvents()
Start-Sleep -Milliseconds 300

function Write-Phase([string]$val) {
  for ($r = 0; $r -lt 8; $r++) {
    try {
      [System.IO.File]::WriteAllText($qaPhase, $val, [System.Text.Encoding]::ASCII)
      return
    } catch {
      Start-Sleep -Milliseconds 25
    }
  }
}

function Capture-Screen([int]$x, [int]$y, [int]$w, [int]$h, [string]$file) {
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function Capture-ProductionMode([string]$name, [string]$cmdJson, [int]$cropX, [int]$cropY, [int]$cropH = 110) {
  $rawPath = "$outDir\${name}_raw_512x48.png"
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  [void][Stage71DiagWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
  $cmdJson | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 550
  [System.IO.File]::WriteAllText($qaRaw, $rawPath, [System.Text.Encoding]::ASCII)
  Write-Phase "freeze"
  $t = [System.Diagnostics.Stopwatch]::StartNew()
  while ($t.ElapsedMilliseconds -lt 2500) {
    if ((Test-Path $qaReady) -and ((Get-Content $qaReady -Raw).Trim() -eq "frozen")) { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 160
  Write-Phase "reveal"
  $t.Restart()
  while ($t.ElapsedMilliseconds -lt 2500) {
    if ((Test-Path $qaReady) -and ((Get-Content $qaReady -Raw).Trim() -eq "revealed")) { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 160
  Capture-Screen $cropX $cropY 920 $cropH "$outDir\${name}.png"
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 120
}

try {
  # Production-path 5 comparisons (Bottom edge, exact same background)
  Capture-ProductionMode "diag_bottom_webgl_acrylic" '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 500 970
  Capture-ProductionMode "diag_bottom_webgl_none"    '{"mode":"webgl","blurModeOverride":"none","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}'    500 970
  Capture-ProductionMode "diag_bottom_webgl_blur"    '{"mode":"webgl","blurModeOverride":"blur","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}'    500 970
  Capture-ProductionMode "diag_bottom_canvas_lut"    '{"mode":"canvas","blurModeOverride":null,"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}'     500 970

  # Production-path Top edge vs OBS WDA_NONE Top edge (streaking repro)
  Capture-ProductionMode "diag_top_prod_acrylic"     '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"top","dockMode":"floating","excludeFromCapture":true}}'    500 0

  # WDA_NONE OBS-visible Top Edge + Bottom Edge (tests strip sampling path!)
  [void][Stage71DiagWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
  '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"top","dockMode":"floating","excludeFromCapture":false}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 650
  Capture-Screen 500 0 920 110 "$outDir\diag_top_wda_none_acrylic.png"

  '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":false}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 650
  Capture-Screen 500 970 920 110 "$outDir\diag_bottom_wda_none_acrylic.png"

  # Tooltip QA: hover Battery on bottom edge and top edge with MOUSEEVENTF_MOVE
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $all = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $batt = $all | Where-Object { $_.Current.Name -match "%" -and $_.Current.ControlType.ProgrammaticName -eq "ControlType.Button" } | Select-Object -First 1
  if ($batt) {
    $br = $batt.Current.BoundingRectangle
    $cx = [int]($br.Left + $br.Width / 2); $cy = [int]($br.Top + $br.Height / 2)
    [void][Stage71DiagWin]::SetCursorPos($cx - 8, $cy)
    [Stage71DiagWin]::mouse_event(0x0001, 8, 0, 0, [UIntPtr]::Zero)
    [void][Stage71DiagWin]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 1300
    $tips = [Stage71DiagWin]::FindTooltipWindows([uint32]$proc.Id)
    Write-Output ("Bottom Battery Tooltip HWNDs: " + ($tips -join " | "))
    Capture-Screen 500 940 920 140 "$outDir\diag_tooltip_bottom_battery.png"
  }
  [void][Stage71DiagWin]::SetCursorPos(200, 500)
  Start-Sleep -Milliseconds 300

  # Open Customizer via UIA click and capture production backdrop under drawer!
  $custBtn = $all | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
  if ($custBtn) {
    $cbr = $custBtn.Current.BoundingRectangle
    [void][Stage71DiagWin]::SetCursorPos([int]($cbr.Left + $cbr.Width / 2), [int]($cbr.Top + $cbr.Height / 2))
    [Stage71DiagWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    [Stage71DiagWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 400
    Capture-ProductionMode "diag_bottom_customizer_open" '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 500 560 520
    # Close customizer cleanly via toggle click
    $all2 = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    $cb2 = $all2 | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
    if ($cb2) {
      $cbr2 = $cb2.Current.BoundingRectangle
      [void][Stage71DiagWin]::SetCursorPos([int]($cbr2.Left + $cbr2.Width / 2), [int]($cbr2.Top + $cbr2.Height / 2))
      [Stage71DiagWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
      [Stage71DiagWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    }
  }

  Write-Output "STAGE71_DIAG_CAPTURED"
} finally {
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  '{"mode":"webgl","blurModeOverride":null,"forceShowDock":null,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 250
  $bg.Close(); $bg.Dispose()
}
