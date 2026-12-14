param(
  [Parameter(Mandatory=$true)][string]$Label,
  [switch]$IncludeSecondary
)

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Stage3QA {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
}
"@

$baseDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage3\$Label"
New-Item -ItemType Directory -Path $baseDir -Force | Out-Null
$reqFile = "D:\LiquidTaskbar\artifacts\hover-tests\.capture_req"
$readyFile = "D:\LiquidTaskbar\artifacts\hover-tests\.capture_ready"

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$hwnd = $proc.MainWindowHandle
$rect = New-Object Stage3QA+RECT
[Stage3QA]::GetWindowRect($hwnd, [ref]$rect) | Out-Null
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top
$cy = [int]($rect.Top + $h / 2)

$capX = [Math]::Max(0, $rect.Left - 10)
$capY = [Math]::Max(0, $rect.Top - 16)
$capW = $w + 20
$capH = $h + 24

function Run-Burst60([string]$name, [scriptblock]$moveFn, [int]$steps) {
  $dir = Join-Path $baseDir $name
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  Get-ChildItem $dir -Filter "*.png" -ErrorAction SilentlyContinue | Remove-Item -Force

  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  try {
    "1" | Set-Content -Path $reqFile -Encoding Ascii
    $wsw = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path $readyFile) -and $wsw.ElapsedMilliseconds -lt 500) {
      Start-Sleep -Milliseconds 10
    }
    for ($i = 0; $i -lt $steps; $i++) {
      & $moveFn $i $steps
      Start-Sleep -Milliseconds 16
      $t = [int]$sw.ElapsedMilliseconds
      $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
      $g = [System.Drawing.Graphics]::FromImage($bmp)
      $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
      $g.Dispose()
      $bmp.Save((Join-Path $dir ("frame_{0:D2}_t{1:D4}ms.png" -f $i, $t)), [System.Drawing.Imaging.ImageFormat]::Png)
      $bmp.Dispose()
    }
  } finally {
    Remove-Item $reqFile -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 60
  }
}

$xStart = $rect.Left + 64
$xEnd   = $rect.Left + 340

# 1. Peak middle comparison snap
[Stage3QA]::SetCursorPos($rect.Left + 165, $cy) | Out-Null
Start-Sleep -Milliseconds 220
Run-Burst60 "peak-middle" { param($i, $n) } 2

# 2. Slow sweep (30 frames @ ~16ms step)
[Stage3QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 140) | Out-Null
Start-Sleep -Milliseconds 180
Run-Burst60 "slow-sweep" { param($i, $n)
  $x = [int]($xStart + ($xEnd - $xStart) * ($i / [double]($n - 1)))
  [Stage3QA]::SetCursorPos($x, $cy) | Out-Null
} 30

# 3. Rapid sweep (14 frames)
[Stage3QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 140) | Out-Null
Start-Sleep -Milliseconds 160
Run-Burst60 "rapid-sweep" { param($i, $n)
  $x = [int]($xStart + ($xEnd - $xStart) * ($i / [double]($n - 1)))
  [Stage3QA]::SetCursorPos($x, $cy) | Out-Null
} 14

# 4. Direction reversal
Run-Burst60 "direction-reversal" { param($i, $n)
  if ($i -lt 8) { $x = [int]($xStart + ($xEnd - $xStart) * ($i / 7.0)) }
  elseif ($i -lt 16) { $x = [int]($xEnd - ($xEnd - $xStart) * (($i - 8) / 7.0)) }
  else { $x = [int]($xStart + ($xEnd - $xStart) * (($i - 16) / 7.0)) }
  [Stage3QA]::SetCursorPos($x, $cy) | Out-Null
} 24

# 5. Leave mid-animation
Run-Burst60 "leave-mid-animation" { param($i, $n)
  if ($i -lt 6) {
    $x = [int]($xStart + 130 * ($i / 5.0))
    [Stage3QA]::SetCursorPos($x, $cy) | Out-Null
  } else {
    [Stage3QA]::SetCursorPos($rect.Left + 180, $rect.Top - 140) | Out-Null
  }
} 18

if ($IncludeSecondary) {
  $secHwnd = [Stage3QA]::FindWindow("Shell_SecondaryTrayWnd", $null)
  $secVis = [Stage3QA]::IsWindowVisible($secHwnd)
  $secRect = New-Object Stage3QA+RECT
  [Stage3QA]::GetWindowRect($secHwnd, [ref]$secRect) | Out-Null
  Write-Output "Secondary Shell_SecondaryTrayWnd hwnd=$secHwnd visible=$secVis rect=$($secRect.Left),$($secRect.Top) $($secRect.Right - $secRect.Left)x$($secRect.Bottom - $secRect.Top)"

  # Capture DISPLAY6 bottom taskbar region
  $d6 = [System.Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary } | Select-Object -First 1
  if ($d6) {
    $sb = $d6.Bounds
    $capH6 = 80
    $bmp6 = New-Object System.Drawing.Bitmap($sb.Width, $capH6)
    $g6 = [System.Drawing.Graphics]::FromImage($bmp6)
    $g6.CopyFromScreen($sb.Left, ($sb.Bottom - $capH6), 0, 0, (New-Object System.Drawing.Size($sb.Width, $capH6)))
    $g6.Dispose()
    $bmp6.Save("D:\LiquidTaskbar\artifacts\hover-tests\stage3\display6-secondary-taskbar.png", [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp6.Dispose()
    Write-Output "Saved DISPLAY6 screenshot: $($sb.Width)x$capH6 at ($($sb.Left), $($sb.Bottom - $capH6))"
  }
}

[Stage3QA]::SetCursorPos($rect.Left + [int]($w/2), $rect.Top - 160) | Out-Null
Write-Output "Stage3QA [$Label] complete."
