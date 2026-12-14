Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Stage5QA {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage5"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$hwnd = $proc.MainWindowHandle
$rect = New-Object Stage5QA+RECT
[Stage5QA]::GetWindowRect($hwnd, [ref]$rect) | Out-Null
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

function Test-Background([string]$label, [scriptblock]$paintFn) {
  $form = New-Object System.Windows.Forms.Form
  $form.FormBorderStyle = 'None'
  $form.StartPosition = 'Manual'
  $form.Location = New-Object System.Drawing.Point(($rect.Left - 60), ($rect.Top - 50))
  $form.Size = New-Object System.Drawing.Size(($w + 120), ($h + 90))
  $form.ShowInTaskbar = $false
  $form.add_Paint({
    param($s, $e)
    & $paintFn $e.Graphics $s.ClientRectangle
  })
  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()
  [Stage5QA]::SetWindowPos($hwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0001 -bor 0x0002 -bor 0x0010) | Out-Null
  Start-Sleep -Milliseconds 350

  # Idle
  [Stage5QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 150) | Out-Null
  Snap "$label-idle"

  # Hovered on middle icon
  [Stage5QA]::SetCursorPos($rect.Left + 185, $cy) | Out-Null
  Snap "$label-hover"

  $form.Close()
  $form.Dispose()
}

# 1. Dark application window (actual live window behind dock)
[Stage5QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 150) | Out-Null
Snap "04-dark-app-idle"
[Stage5QA]::SetCursorPos($rect.Left + 185, $cy) | Out-Null
Snap "04-dark-app-hover"

# 2. Pure black background
Test-Background "01-pure-black" { param($g, $r)
  $g.Clear([System.Drawing.Color]::Black)
}

# 3. Pure white background
Test-Background "02-pure-white" { param($g, $r)
  $g.Clear([System.Drawing.Color]::White)
}

# 4. Bright application window (#F1F5F9)
Test-Background "05-bright-app" { param($g, $r)
  $g.Clear([System.Drawing.Color]::FromArgb(241, 245, 249))
}

# 5. Colourful wallpaper
Test-Background "03-colourful-wallpaper" { param($g, $r)
  $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
    $r,
    [System.Drawing.Color]::FromArgb(255, 95, 109),
    [System.Drawing.Color]::FromArgb(36, 198, 220),
    0.0
  )
  $g.FillRectangle($br, $r)
  $br.Dispose()
}

# 6. Media / video high-contrast frame
Test-Background "06-media-frame" { param($g, $r)
  $colors = @(
    [System.Drawing.Color]::FromArgb(18, 24, 38),
    [System.Drawing.Color]::FromArgb(234, 88, 12),
    [System.Drawing.Color]::FromArgb(16, 185, 129),
    [System.Drawing.Color]::FromArgb(59, 130, 246),
    [System.Drawing.Color]::FromArgb(15, 23, 42)
  )
  $bandW = [int]($r.Width / $colors.Count)
  for ($i = 0; $i -lt $colors.Count; $i++) {
    $b = New-Object System.Drawing.SolidBrush($colors[$i])
    $g.FillRectangle($b, $i * $bandW, 0, $bandW + 2, $r.Height)
    $b.Dispose()
  }
}

[Stage5QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 160) | Out-Null
Write-Output "Stage 5 QA complete: $((Get-ChildItem $outDir -Filter '*.png').Count) screenshots."
