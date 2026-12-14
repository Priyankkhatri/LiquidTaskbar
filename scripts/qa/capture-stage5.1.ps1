Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Stage51QA {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage5.1"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$hwnd = $proc.MainWindowHandle
$rect = New-Object Stage51QA+RECT
[Stage51QA]::GetWindowRect($hwnd, [ref]$rect) | Out-Null
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top
$cy = [int]($rect.Top + $h / 2)
$capX = [Math]::Max(0, $rect.Left - 14)
$capY = [Math]::Max(0, $rect.Top - 16)
$capW = $w + 28
$capH = $h + 26

function Snap([string]$name) {
  Start-Sleep -Milliseconds 260
  $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
  $g.Dispose()
  $bmp.Save((Join-Path $outDir "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
}

function Test-Bg([string]$label, [scriptblock]$paintFn) {
  $form = New-Object System.Windows.Forms.Form
  $form.FormBorderStyle = 'None'
  $form.TopMost = $true
  $form.StartPosition = 'Manual'
  $form.Location = New-Object System.Drawing.Point(($rect.Left - 60), ($rect.Top - 50))
  $form.Size = New-Object System.Drawing.Size(($w + 120), ($h + 90))
  $form.ShowInTaskbar = $false
  $form.add_Paint({ param($s, $e) & $paintFn $e.Graphics $s.ClientRectangle })
  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()
  [Stage51QA]::SetWindowPos($hwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0001 -bor 0x0002 -bor 0x0010) | Out-Null
  Start-Sleep -Milliseconds 350

  [Stage51QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 150) | Out-Null
  Snap "$label-idle"
  [Stage51QA]::SetCursorPos($rect.Left + 210, $cy) | Out-Null
  Snap "$label-hover"

  $form.Close()
  $form.Dispose()
}

# 1. Pure black
Test-Bg "01-pure-black" { param($g, $r) $g.Clear([System.Drawing.Color]::Black) }

# 2. Pure white
Test-Bg "02-pure-white" { param($g, $r) $g.Clear([System.Drawing.Color]::White) }

# 3. Red/cyan gradient
Test-Bg "03-red-cyan-gradient" { param($g, $r)
  $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
    $r,
    [System.Drawing.Color]::FromArgb(255, 65, 84),
    [System.Drawing.Color]::FromArgb(34, 211, 238),
    0.0
  )
  $g.FillRectangle($br, $r)
  $br.Dispose()
}

# 4. High-contrast colour blocks
Test-Bg "04-colour-blocks" { param($g, $r)
  $colors = @(
    [System.Drawing.Color]::FromArgb(20, 24, 36),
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

# 5. Dark application containing text
Test-Bg "05-dark-app-text" { param($g, $r)
  $g.Clear([System.Drawing.Color]::FromArgb(14, 17, 23))
  $font = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
  $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(220, 230, 245))
  $g.DrawString("const liquidGlass = true; // Background Text Suppression QA", $font, $br, 40, 38)
  $g.DrawString("Gemini 4 Hydrogen Medium  •  Ask anything, @ to mention, / for actions", $font, $br, 40, 62)
  $br.Dispose(); $font.Dispose()
}

# 6. Bright application containing text
Test-Bg "06-bright-app-text" { param($g, $r)
  $g.Clear([System.Drawing.Color]::FromArgb(243, 246, 250))
  $font = New-Object System.Drawing.Font("Segoe UI", 13, [System.Drawing.FontStyle]::Bold)
  $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(20, 28, 42))
  $g.DrawString("Light Theme Document • Background Text Suppression QA", $font, $br, 40, 38)
  $g.DrawString("Adaptive dark ink over bright application content", $font, $br, 40, 62)
  $br.Dispose(); $font.Dispose()
}

[Stage51QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 160) | Out-Null
Write-Output "Stage 5.1 QA complete: $((Get-ChildItem $outDir -Filter '*.png').Count) screenshots."
