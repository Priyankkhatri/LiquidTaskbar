Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;

public class Stage53Win {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  public const uint SWP_NOSIZE = 0x0001;
  public const uint SWP_NOMOVE = 0x0002;
  public const uint SWP_NOACTIVATE = 0x0010;
  public const uint SWP_SHOWWINDOW = 0x0040;
  public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
  public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);

  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage5.3"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$qaPhase = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaRaw   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path"

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$dockHwnd = $proc.MainWindowHandle
$rect = New-Object Stage53Win+RECT
[Stage53Win]::GetWindowRect($dockHwnd, [ref]$rect) | Out-Null
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top
$capX = [Math]::Max(0, $rect.Left - 14)
$capY = [Math]::Max(0, $rect.Top - 16)
$capW = $w + 28
$capH = $h + 26

function Wait-Ready([string]$expected) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 1500) {
    if (Test-Path $qaReady) {
      $val = (Get-Content $qaReady -ErrorAction SilentlyContinue | Out-String).Trim()
      if ($val -eq $expected) { return $true }
    }
    Start-Sleep -Milliseconds 12
  }
  return $false
}

function Run-ProdPathPattern([string]$label, [scriptblock]$paintFn) {
  $form = New-Object System.Windows.Forms.Form
  $form.Text = "Stage53Bg_$label"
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
  [Stage53Win]::SetWindowPos($bgHwnd, [Stage53Win]::HWND_NOTOPMOST, 0, 0, 0, 0, [Stage53Win]::SWP_NOMOVE -bor [Stage53Win]::SWP_NOSIZE -bor [Stage53Win]::SWP_NOACTIVATE) | Out-Null
  [Stage53Win]::SetWindowPos($dockHwnd, [Stage53Win]::HWND_TOPMOST, 0, 0, 0, 0, [Stage53Win]::SWP_NOMOVE -bor [Stage53Win]::SWP_NOSIZE -bor [Stage53Win]::SWP_NOACTIVATE -bor [Stage53Win]::SWP_SHOWWINDOW) | Out-Null
  [Stage53Win]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 150) | Out-Null
  Start-Sleep -Milliseconds 250

  # Save exact no-dock reference directly from form
  $fullBg = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
  $form.DrawToBitmap($fullBg, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
  $cropX = [Math]::Max(0, $capX - $form.Left)
  $cropY = [Math]::Max(0, $capY - $form.Top)
  $noDockBmp = New-Object System.Drawing.Bitmap($capW, $capH)
  $ng = [System.Drawing.Graphics]::FromImage($noDockBmp)
  $ng.DrawImage($fullBg, (New-Object System.Drawing.Rectangle(0, 0, $capW, $capH)), (New-Object System.Drawing.Rectangle($cropX, $cropY, $capW, $capH)), [System.Drawing.GraphicsUnit]::Pixel)
  $ng.Dispose(); $fullBg.Dispose()
  $noDockBmp.Save((Join-Path $outDir "$label-no-dock.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $noDockBmp.Dispose()

  $rawOut = Join-Path $outDir "$label-raw-256x24.png"
  try {
    # Phase A: WDA_EXCLUDEFROMCAPTURE enabled, capture genuine pixels behind dock, freeze texture
    $rawOut | Set-Content -Path $qaRaw -Encoding Ascii
    "freeze" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "frozen")

    # Wait ~180ms so frontend canvas draws the frozen production texture
    Start-Sleep -Milliseconds 180

    # Phase B: Reveal dock to screenshot while frozen texture remains intact
    "reveal" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "revealed")
    Start-Sleep -Milliseconds 60

    $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
    $g.Dispose()
    $bmp.Save((Join-Path $outDir "$label-with-dock.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
  } finally {
    Remove-Item $qaPhase, $qaRaw -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 60
  }

  $form.Close()
  $form.Dispose()
}

# 1. Vertical black/white lines (12px stripes)
Run-ProdPathPattern "01-vertical-lines" { param($g, $r)
  $g.Clear([System.Drawing.Color]::Black)
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  for ($x = 0; $x -lt $r.Width; $x += 24) {
    $g.FillRectangle($white, $x, 0, 12, $r.Height)
  }
  $white.Dispose()
}

# 2. Horizontal black/white lines (8px stripes)
Run-ProdPathPattern "02-horizontal-lines" { param($g, $r)
  $g.Clear([System.Drawing.Color]::Black)
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  for ($y = 0; $y -lt $r.Height; $y += 16) {
    $g.FillRectangle($white, 0, $y, $r.Width, 8)
  }
  $white.Dispose()
}

# 3. Checkerboard (14px squares)
Run-ProdPathPattern "03-checkerboard" { param($g, $r)
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $black = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(14, 16, 22))
  $sq = 14
  for ($y = 0; $y -lt $r.Height; $y += $sq) {
    for ($x = 0; $x -lt $r.Width; $x += $sq) {
      $isW = (([int]($x / $sq) + [int]($y / $sq)) % 2) -eq 0
      $g.FillRectangle($(if ($isW) { $white } else { $black }), $x, $y, $sq, $sq)
    }
  }
  $white.Dispose(); $black.Dispose()
}

# 4. High-contrast colour blocks
Run-ProdPathPattern "04-colour-blocks" { param($g, $r)
  $colors = @(
    [System.Drawing.Color]::FromArgb(16, 20, 32),
    [System.Drawing.Color]::FromArgb(234, 88, 12),
    [System.Drawing.Color]::FromArgb(16, 185, 129),
    [System.Drawing.Color]::FromArgb(59, 130, 246),
    [System.Drawing.Color]::FromArgb(245, 158, 11)
  )
  $bw = [int]($r.Width / $colors.Count)
  for ($i = 0; $i -lt $colors.Count; $i++) {
    $b = New-Object System.Drawing.SolidBrush($colors[$i])
    $g.FillRectangle($b, $i * $bw, 0, $bw + 2, $r.Height)
    $b.Dispose()
  }
}

Write-Output "Stage 5.3 production-path capture complete -> $outDir"
Get-ChildItem $outDir -Filter "*.png" | Select-Object Name, Length
