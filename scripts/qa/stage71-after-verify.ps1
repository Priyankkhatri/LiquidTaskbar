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

public class Stage71AfterWin {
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
        var sb = new StringBuilder(128); GetWindowText(h, sb, 128);
        if (sb.ToString() == "LiquidTaskbar") { found = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }

  public static List<string> FindLiquidTooltips(uint pid) {
    var list = new List<string>();
    EnumWindows((h, lp) => {
      if (!IsWindowVisible(h)) return true;
      var cls = new StringBuilder(128); GetClassName(h, cls, 128);
      if (cls.ToString() == "LiquidTaskbarTooltipClass") {
        uint p; GetWindowThreadProcessId(h, out p);
        if (p == pid) {
          RECT r; GetWindowRect(h, out r);
          list.Add(cls + " rect=" + r.Left + "," + r.Top + "," + r.Right + "," + r.Bottom);
        }
      }
      return true;
    }, IntPtr.Zero);
    return list;
  }
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\stage7.1\after"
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
    $dockHwnd = [Stage71AfterWin]::FindDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero -and [Stage71AfterWin]::IsWindowVisible($dockHwnd)) { break }
  }
  Start-Sleep -Milliseconds 250
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "LiquidTaskbar HWND not found" }

$script:bgMode = "stripes"
$bg = New-Object System.Windows.Forms.Form
$bg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$bg.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$bg.Bounds = New-Object System.Drawing.Rectangle(0, 0, 1920, 1080)
$bg.ShowInTaskbar = $false
$bg.Add_Paint({
  param($s, $e)
  $g = $e.Graphics
  switch ($script:bgMode) {
    "black" { $g.Clear([System.Drawing.Color]::Black) }
    "white" { $g.Clear([System.Drawing.Color]::White) }
    "gradient" {
      $lb = New-Object System.Drawing.Drawing2D.LinearGradientBrush([System.Drawing.Point]::new(480,0), [System.Drawing.Point]::new(1440,0), [System.Drawing.Color]::FromArgb(225,29,72), [System.Drawing.Color]::FromArgb(6,182,212))
      $g.FillRectangle($lb, 0, 0, 1920, 1080); $lb.Dispose()
    }
    "checker" {
      $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::Black)
      $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
      for ($y = 0; $y -lt 1080; $y += 16) {
        if ($y -lt 120 -or $y -gt 940) {
          for ($x = 464; $x -lt 1456; $x += 16) {
            $isOdd = ((($x -shr 4) + ($y -shr 4)) % 2) -eq 1
            $g.FillRectangle($(if ($isOdd) { $b2 } else { $b1 }), $x, $y, 16, 16)
          }
        }
      }
      $b1.Dispose(); $b2.Dispose()
    }
    default {
      $g.Clear([System.Drawing.Color]::FromArgb(14, 18, 26))
      $bands = @(
        [System.Drawing.Color]::FromArgb(15, 23, 42),
        [System.Drawing.Color]::FromArgb(220, 38, 38),
        [System.Drawing.Color]::FromArgb(14, 165, 233),
        [System.Drawing.Color]::FromArgb(234, 179, 8),
        [System.Drawing.Color]::FromArgb(248, 250, 252)
      )
      for ($i = 0; $i -lt 5; $i++) {
        $b = New-Object System.Drawing.SolidBrush($bands[$i])
        $g.FillRectangle($b, 480 + $i * 192, 0, 192, 1080); $b.Dispose()
      }
      $penW = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 2)
      $fnt = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
      $tbW = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
      $tbK = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::Black)
      foreach ($yy in @(14, 38, 66, 995, 1020, 1044)) {
        $g.DrawString("STAGE 7.1 OPTICAL TEST: Sharp Text & High-Contrast Stripes (1234567890)", $fnt, $tbW, 560, $yy)
        $g.DrawString("DARK TEXT LINE ON BRIGHT", $fnt, $tbK, 1180, $yy)
        $g.DrawLine($penW, 480, $yy + 22, 1440, $yy + 22)
      }
      $penW.Dispose(); $fnt.Dispose(); $tbW.Dispose(); $tbK.Dispose()
    }
  }
})
$bg.Show()
[void][Stage71AfterWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
[System.Windows.Forms.Application]::DoEvents()
Start-Sleep -Milliseconds 300

function Write-Phase([string]$val) {
  for ($r = 0; $r -lt 8; $r++) {
    try { [System.IO.File]::WriteAllText($qaPhase, $val, [System.Text.Encoding]::ASCII); return } catch { Start-Sleep -Milliseconds 25 }
  }
}

function Capture-Screen([int]$x, [int]$y, [int]$w, [int]$h, [string]$file) {
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function Capture-Prod([string]$name, [string]$cmdJson, [int]$cropX, [int]$cropY, [int]$cropH = 110) {
  $rawPath = "$outDir\${name}_raw_512x48.png"
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  [void][Stage71AfterWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
  $cmdJson | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 550
  [System.IO.File]::WriteAllText($qaRaw, $rawPath, [System.Text.Encoding]::ASCII)
  Write-Phase "freeze"
  $t = [System.Diagnostics.Stopwatch]::StartNew()
  while ($t.ElapsedMilliseconds -lt 2500) {
    $rd = if (Test-Path $qaReady) { Get-Content $qaReady -Raw -ErrorAction SilentlyContinue } else { $null }
    if ($rd -and ($rd.Trim() -eq "frozen")) { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 160
  Write-Phase "reveal"
  $t.Restart()
  while ($t.ElapsedMilliseconds -lt 2500) {
    $rd = if (Test-Path $qaReady) { Get-Content $qaReady -Raw -ErrorAction SilentlyContinue } else { $null }
    if ($rd -and ($rd.Trim() -eq "revealed")) { break }
    Start-Sleep -Milliseconds 15
  }
  Start-Sleep -Milliseconds 160
  Capture-Screen $cropX $cropY 920 $cropH "$outDir\${name}.png"
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 120
}

try {
  # 5 Optical modes (AFTER fix)
  Capture-Prod "after_bottom_webgl_acrylic" '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 500 970
  Capture-Prod "after_bottom_webgl_none"    '{"mode":"webgl","blurModeOverride":"none","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}'    500 970
  Capture-Prod "after_bottom_webgl_blur"    '{"mode":"webgl","blurModeOverride":"blur","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}'    500 970
  Capture-Prod "after_bottom_canvas_lut"    '{"mode":"canvas","blurModeOverride":null,"forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}'     500 970

  # Top edge Production & WDA_NONE (OBS) streaking elimination verification
  Capture-Prod "after_top_prod_acrylic" '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"top","dockMode":"floating","excludeFromCapture":true}}' 500 0
  [void][Stage71AfterWin]::SetWindowPos($bg.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
  '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"top","dockMode":"floating","excludeFromCapture":false}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 650
  Capture-Screen 500 0 920 110 "$outDir\after_top_wda_none_acrylic.png"

  # Material consistency across black / white / gradient / checker
  foreach ($m in @("black", "white", "gradient", "checker")) {
    $script:bgMode = $m
    $bg.Invalidate(); $bg.Update(); [System.Windows.Forms.Application]::DoEvents()
    Capture-Prod "after_mat_${m}" '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 500 970
  }
  $script:bgMode = "stripes"; $bg.Invalidate(); $bg.Update(); [System.Windows.Forms.Application]::DoEvents()

  # Tooltip QA: Battery tooltip on bottom edge (WDA_NONE so tooltip is visible in screen shot)
  '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":false}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 450
  $uia = [System.Windows.Automation.AutomationElement]::FromHandle($dockHwnd)
  $all = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $batt = $all | Where-Object { $_.Current.Name -match "%" -and $_.Current.ControlType.ProgrammaticName -eq "ControlType.Button" } | Select-Object -First 1
  $dockRc = New-Object Stage71AfterWin+RECT
  [void][Stage71AfterWin]::GetWindowRect($dockHwnd, [ref]$dockRc)
  if ($batt) {
    $br = $batt.Current.BoundingRectangle
    $cx = [int]($br.Left + $br.Width / 2); $cy = [int]($br.Top + $br.Height / 2)
    [void][Stage71AfterWin]::SetCursorPos($cx - 8, $cy)
    [Stage71AfterWin]::mouse_event(0x0001, 2, 0, 0, [UIntPtr]::Zero)
    [void][Stage71AfterWin]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 700
    $tipsBot = [Stage71AfterWin]::FindLiquidTooltips([uint32]$proc.Id)
    Write-Output ("Bottom Battery Tooltip (dockTop=$($dockRc.Top)): " + ($tipsBot -join " | "))
    Capture-Screen 500 940 920 140 "$outDir\after_tooltip_bottom_battery.png"
  }
  # Exit dock -> confirm tooltip closes
  [void][Stage71AfterWin]::SetCursorPos(200, 500)
  [Stage71AfterWin]::mouse_event(0x0001, 2, 2, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 250
  $tipsAfterExit = [Stage71AfterWin]::FindLiquidTooltips([uint32]$proc.Id)
  Write-Output ("Tooltip after exit count=" + $tipsAfterExit.Count)

  # Top-edge Customize Tooltip check
  '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"top","dockMode":"floating","excludeFromCapture":false}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 500
  [void][Stage71AfterWin]::GetWindowRect($dockHwnd, [ref]$dockRc)
  $allTop = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $custTop = $allTop | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
  if ($custTop) {
    $brt = $custTop.Current.BoundingRectangle
    $cx = [int]($brt.Left + $brt.Width / 2); $cy = [int]($brt.Top + $brt.Height / 2)
    [void][Stage71AfterWin]::SetCursorPos($cx - 8, $cy)
    [Stage71AfterWin]::mouse_event(0x0001, 2, 0, 0, [UIntPtr]::Zero)
    [void][Stage71AfterWin]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 700
    $tipsTop = [Stage71AfterWin]::FindLiquidTooltips([uint32]$proc.Id)
    Write-Output ("Top Customize Tooltip (dockBottom=$($dockRc.Bottom)): " + ($tipsTop -join " | "))
    Capture-Screen 500 0 920 140 "$outDir\after_tooltip_top_customize.png"
  }
  [void][Stage71AfterWin]::SetCursorPos(200, 500)
  Start-Sleep -Milliseconds 250

  # Open Customizer bottom edge production backdrop alignment check
  '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 450
  $all3 = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $cb = $all3 | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
  if ($cb) {
    $cbr = $cb.Current.BoundingRectangle
    [void][Stage71AfterWin]::SetCursorPos([int]($cbr.Left + $cbr.Width / 2), [int]($cbr.Top + $cbr.Height / 2))
    [Stage71AfterWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); [Stage71AfterWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 450
    Capture-Prod "after_bottom_customizer_open" '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' 500 560 520
    $all4 = $uia.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    $cb2 = $all4 | Where-Object { $_.Current.Name -match "Customize Liquid Glass" } | Select-Object -First 1
    if ($cb2) {
      $cbr2 = $cb2.Current.BoundingRectangle
      [void][Stage71AfterWin]::SetCursorPos([int]($cbr2.Left + $cbr2.Width / 2), [int]($cbr2.Top + $cbr2.Height / 2))
      [Stage71AfterWin]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); [Stage71AfterWin]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    }
  }
  Write-Output "STAGE71_AFTER_COMPLETE"
} finally {
  Remove-Item $qaPhase, $qaReady, $qaRaw -ErrorAction SilentlyContinue
  '{"mode":"webgl","blurModeOverride":null,"forceShowDock":null,"themePatch":{"dockEdge":"bottom","dockMode":"floating","excludeFromCapture":true}}' | Set-Content $qaCmd -Encoding Ascii
  Start-Sleep -Milliseconds 250
  $bg.Close(); $bg.Dispose()
}
