Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class Stage52Win {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }

  public const int GWL_EXSTYLE = -20;
  public const int WS_EX_TOPMOST = 0x00000008;
  public const uint GW_HWNDNEXT = 2;
  public const uint SWP_NOSIZE = 0x0001;
  public const uint SWP_NOMOVE = 0x0002;
  public const uint SWP_NOACTIVATE = 0x0010;
  public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
  public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);

  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

  public static bool IsTopMost(IntPtr hWnd) {
    return (GetWindowLong(hWnd, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0;
  }

  public static string InspectZOrder(IntPtr dockHwnd, IntPtr bgHwnd) {
    var sb = new StringBuilder();
    IntPtr cur = GetTopWindow(IntPtr.Zero);
    int idx = 0;
    int dockIdx = -1;
    int bgIdx = -1;
    while (cur != IntPtr.Zero && idx < 400) {
      if (IsWindowVisible(cur)) {
        if (cur == dockHwnd) dockIdx = idx;
        if (cur == bgHwnd) bgIdx = idx;
        if (idx < 15 || cur == dockHwnd || cur == bgHwnd) {
          var t = new StringBuilder(128);
          GetWindowText(cur, t, 128);
          string tag = cur == dockHwnd ? " [DOCK]" : (cur == bgHwnd ? " [BG_FORM]" : "");
          sb.AppendLine(string.Format("  z={0}: hwnd=0x{1:X} topmost={2}{3} title='{4}'", idx, cur.ToInt64(), IsTopMost(cur), tag, t));
        }
      }
      cur = GetWindow(cur, GW_HWNDNEXT);
      idx++;
    }
    sb.AppendLine(string.Format("SUMMARY: dockZ={0}, bgZ={1}, dockAboveBg={2}", dockIdx, bgIdx, (dockIdx >= 0 && bgIdx > dockIdx)));
    return sb.ToString();
  }
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage5.2"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$logPath = Join-Path $outDir "zorder_and_perf.log"

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$dockHwnd = $proc.MainWindowHandle
$rect = New-Object Stage52Win+RECT
[Stage52Win]::GetWindowRect($dockHwnd, [ref]$rect) | Out-Null
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top
$cy = [int]($rect.Top + $h / 2)
$capX = [Math]::Max(0, $rect.Left - 14)
$capY = [Math]::Max(0, $rect.Top - 16)
$capW = $w + 28
$capH = $h + 26

function Snap([string]$name) {
  Start-Sleep -Milliseconds 300
  $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
  $g.Dispose()
  $bmp.Save((Join-Path $outDir "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
}

$logLines = New-Object System.Collections.Generic.List[string]
$logLines.Add("Dock HWND: 0x$($dockHwnd.ToInt64().ToString('X')) ($dockHwnd), TopMost=$([Stage52Win]::IsTopMost($dockHwnd)), Rect=$($rect.Left),$($rect.Top) ${w}x${h}")
$logLines.Add("Foreground HWND before test: 0x$([Stage52Win]::GetForegroundWindow().ToInt64().ToString('X'))")

function Run-Pattern([string]$label, [scriptblock]$paintFn) {
  $form = New-Object System.Windows.Forms.Form
  $form.Text = "Stage52Bg_$label"
  $form.FormBorderStyle = 'None'
  $form.TopMost = $false
  $form.StartPosition = 'Manual'
  $form.Location = New-Object System.Drawing.Point(($rect.Left - 60), ($rect.Top - 50))
  $form.Size = New-Object System.Drawing.Size(($w + 120), ($h + 90))
  $form.ShowInTaskbar = $false
  $form.add_Paint({ param($s, $e) & $paintFn $e.Graphics $s.ClientRectangle })
  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()

  $bgHwnd = $form.Handle
  # Explicitly keep bgHwnd non-TopMost and ensure dockHwnd is TopMost above it
  [Stage52Win]::SetWindowPos($bgHwnd, [Stage52Win]::HWND_NOTOPMOST, 0, 0, 0, 0, [Stage52Win]::SWP_NOMOVE -bor [Stage52Win]::SWP_NOSIZE -bor [Stage52Win]::SWP_NOACTIVATE) | Out-Null
  [Stage52Win]::SetWindowPos($dockHwnd, [Stage52Win]::HWND_TOPMOST, 0, 0, 0, 0, [Stage52Win]::SWP_NOMOVE -bor [Stage52Win]::SWP_NOSIZE -bor [Stage52Win]::SWP_NOACTIVATE) | Out-Null
  [System.Windows.Forms.Application]::DoEvents()

  $logLines.Add("--- Pattern: $label ---")
  $logLines.Add("BG HWND: 0x$($bgHwnd.ToInt64().ToString('X')), TopMost=$([Stage52Win]::IsTopMost($bgHwnd)), Foreground=0x$([Stage52Win]::GetForegroundWindow().ToInt64().ToString('X'))")

  # 1. Capture WITHOUT dock directly from background Form (no SW_HIDE on dock)
  $fullBg = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
  $form.DrawToBitmap($fullBg, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
  $cropX = [Math]::Max(0, $capX - $form.Left)
  $cropY = [Math]::Max(0, $capY - $form.Top)
  $noDockBmp = New-Object System.Drawing.Bitmap($capW, $capH)
  $ng = [System.Drawing.Graphics]::FromImage($noDockBmp)
  $ng.DrawImage($fullBg, (New-Object System.Drawing.Rectangle(0, 0, $capW, $capH)), (New-Object System.Drawing.Rectangle($cropX, $cropY, $capW, $capH)), [System.Drawing.GraphicsUnit]::Pixel)
  $ng.Dispose()
  $fullBg.Dispose()
  $noDockBmp.Save((Join-Path $outDir "$label-no-dock.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $noDockBmp.Dispose()

  # 2. Ensure dock is TopMost above bgHwnd and verify Z-order immediately before capture
  [Stage52Win]::SetWindowPos($dockHwnd, [Stage52Win]::HWND_TOPMOST, 0, 0, 0, 0, [Stage52Win]::SWP_NOMOVE -bor [Stage52Win]::SWP_NOSIZE -bor [Stage52Win]::SWP_NOACTIVATE -bor 0x0040) | Out-Null
  Start-Sleep -Milliseconds 420
  $logLines.Add([Stage52Win]::InspectZOrder($dockHwnd, $bgHwnd))

  [Stage52Win]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 150) | Out-Null
  Snap "$label-with-dock-idle"
  [Stage52Win]::SetCursorPos($rect.Left + 210, $cy) | Out-Null
  Snap "$label-with-dock-hover"

  $form.Close()
  $form.Dispose()
}

# 1. Dark app containing text
Run-Pattern "01-dark-app-text" { param($g, $r)
  $g.Clear([System.Drawing.Color]::FromArgb(14, 17, 23))
  $font = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
  $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(225, 235, 248))
  $g.DrawString("const liquidGlass = true; // Z-Order Verified Dark App Text", $font, $br, 40, 36)
  $g.DrawString("Underlying text directly behind dock center & edges", $font, $br, 40, 66)
  $g.DrawString("Bottom line near lower meniscus edge 1234567890", $font, $br, 40, 96)
  $br.Dispose(); $font.Dispose()
}

# 2. Bright app containing text
Run-Pattern "02-bright-app-text" { param($g, $r)
  $g.Clear([System.Drawing.Color]::FromArgb(244, 247, 251))
  $font = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
  $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(18, 26, 40))
  $g.DrawString("Light Document • Z-Order Verified Bright App Text", $font, $br, 40, 36)
  $g.DrawString("Underlying dark text directly behind dock center & edges", $font, $br, 40, 66)
  $g.DrawString("Bottom line near lower meniscus edge 1234567890", $font, $br, 40, 96)
  $br.Dispose(); $font.Dispose()
}

# 3. Black & white vertical lines + horizontal reference lines
Run-Pattern "03-vertical-lines" { param($g, $r)
  $g.Clear([System.Drawing.Color]::Black)
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  for ($x = 0; $x -lt $r.Width; $x += 24) {
    $g.FillRectangle($white, $x, 0, 12, $r.Height)
  }
  $penRed = New-Object System.Drawing.Pen([System.Drawing.Color]::Red, 2)
  $g.DrawLine($penRed, 0, 52, $r.Width, 52)
  $g.DrawLine($penRed, 0, 80, $r.Width, 80)
  $g.DrawLine($penRed, 0, 108, $r.Width, 108)
  $white.Dispose(); $penRed.Dispose()
}

# 4. Checkerboard + high-contrast colour blocks
Run-Pattern "04-checker-blocks" { param($g, $r)
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $black = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(16, 18, 24))
  $sq = 14
  for ($y = 0; $y -lt $r.Height; $y += $sq) {
    for ($x = 0; $x -lt $r.Width; $x += $sq) {
      $isW = (([int]($x / $sq) + [int]($y / $sq)) % 2) -eq 0
      $g.FillRectangle($(if ($isW) { $white } else { $black }), $x, $y, $sq, $sq)
    }
  }
  $c1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(234, 88, 12))
  $c2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(16, 185, 129))
  $c3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(59, 130, 246))
  $g.FillRectangle($c1, 200, 0, 180, $r.Height)
  $g.FillRectangle($c2, 380, 0, 180, $r.Height)
  $g.FillRectangle($c3, 560, 0, 180, $r.Height)
  $white.Dispose(); $black.Dispose(); $c1.Dispose(); $c2.Dispose(); $c3.Dispose()
}

[Stage52Win]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 160) | Out-Null

# Measure CPU & memory footprint of liquid-taskbar process
$pAfter = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue
if ($pAfter) {
  $logLines.Add("--- Process Telemetry ---")
  $logLines.Add("CPU(s): $($pAfter.CPU), WorkingSetMB: $([math]::Round($pAfter.WorkingSet64/1MB, 2)), PrivateMB: $([math]::Round($pAfter.PrivateMemorySize64/1MB, 2)), Threads: $($pAfter.Threads.Count)")
}

$logLines | Set-Content -Path $logPath -Encoding UTF8
Write-Output "Stage 5.2 capture complete -> $outDir"
Get-Content $logPath
