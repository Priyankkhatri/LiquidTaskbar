Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;

public class Stage6Win {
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
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder lpString, int nMaxCount);

  public static IntPtr FindLiquidDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var t = new System.Text.StringBuilder(128);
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

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active; DWM desktop capture returns fallback wallpaper while locked. Unlock Windows and re-run capture-stage6.ps1."
}

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage6"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$qaPhase   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaRaw     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path"
$qaCmd     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"

$proc = $null
$dockHwnd = [IntPtr]::Zero
$rect = New-Object Stage6Win+RECT
$w = 0; $h = 0
for ($try = 0; $try -lt 40; $try++) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Stage6Win]::FindLiquidDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero) {
      [void][Stage6Win]::GetWindowRect($dockHwnd, [ref]$rect)
      $w = $rect.Right - $rect.Left
      $h = $rect.Bottom - $rect.Top
      if ($w -ge 500 -and $h -ge 40) { break }
    }
  }
  Start-Sleep -Milliseconds 250
}
if ($w -lt 500 -or $h -lt 40) {
  throw "Invalid dock window rect: ${w}x${h} (hwnd=$dockHwnd)"
}
Write-Output ("Detected live dock HWND={0} Rect=({1},{2} {3}x{4})" -f $dockHwnd, $rect.Left, $rect.Top, $w, $h)
$capX = [Math]::Max(0, $rect.Left - 14)
$capY = [Math]::Max(0, $rect.Top - 16)
$capW = $w + 28
$capH = $h + 26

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

function Capture-DockState([string]$outFile, [string]$rawOut, [int]$cursorX, [int]$cursorY, [bool]$sweep) {
  try {
    if ($sweep) {
      $x0 = $rect.Left + [int]($w * 0.22)
      $x1 = $rect.Left + [int]($w * 0.62)
      $cy = $rect.Top + [int]($h / 2)
      for ($s = 0; $s -lt 8; $s++) {
        $px = [int]($x0 + (($x1 - $x0) * ($s / 7.0)))
        [Stage6Win]::SetCursorPos($px, $cy) | Out-Null
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 18
      }
    } else {
      [Stage6Win]::SetCursorPos($cursorX, $cursorY) | Out-Null
      Start-Sleep -Milliseconds 220
    }

    if ($rawOut) { $rawOut | Set-Content -Path $qaRaw -Encoding Ascii }
    "freeze" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "frozen")
    Start-Sleep -Milliseconds 180

    if ($sweep) {
      # Active cursor swipe right before reveal frame
      $cxMid = $rect.Left + [int]($w * 0.45)
      [Stage6Win]::SetCursorPos($cxMid, ($rect.Top + [int]($h / 2))) | Out-Null
      Start-Sleep -Milliseconds 45
    }

    "reveal" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "revealed")
    Start-Sleep -Milliseconds 55

    $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
    $g.Dispose()
    $bmp.Save($outFile, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
  } finally {
    Remove-Item $qaPhase, $qaRaw -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 70
  }
}

$scenarios = @(
  @{ name = "01-pure-black"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::Black)
  }},
  @{ name = "02-pure-white"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::White)
  }},
  @{ name = "03-red-cyan-gradient"; paint = {
      param($g, $r)
      $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(0, 0)),
        (New-Object System.Drawing.Point($r.Width, 0)),
        [System.Drawing.Color]::FromArgb(255, 255, 36, 54),
        [System.Drawing.Color]::FromArgb(255, 0, 238, 255)
      )
      $g.FillRectangle($lgb, $r)
      $lgb.Dispose()
  }},
  @{ name = "04-vertical-lines"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::White)
      for ($x = 0; $x -lt $r.Width; $x += 24) {
        $g.FillRectangle([System.Drawing.Brushes]::Black, $x, 0, 12, $r.Height)
      }
  }},
  @{ name = "05-horizontal-lines"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::White)
      for ($y = 0; $y -lt $r.Height; $y += 12) {
        $g.FillRectangle([System.Drawing.Brushes]::Black, 0, $y, $r.Width, 6)
      }
  }},
  @{ name = "06-checkerboard"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::White)
      $sq = 14
      for ($y = 0; $y -lt $r.Height; $y += $sq) {
        for ($x = 0; $x -lt $r.Width; $x += $sq) {
          if ((($x / $sq -as [int]) + ($y / $sq -as [int])) % 2 -eq 0) {
            $g.FillRectangle([System.Drawing.Brushes]::Black, $x, $y, $sq, $sq)
          }
        }
      }
  }},
  @{ name = "07-colour-blocks"; paint = {
      param($g, $r)
      $colors = @(
        [System.Drawing.Color]::FromArgb(255, 235, 64, 52),
        [System.Drawing.Color]::FromArgb(255, 245, 194, 42),
        [System.Drawing.Color]::FromArgb(255, 42, 187, 155),
        [System.Drawing.Color]::FromArgb(255, 52, 120, 246),
        [System.Drawing.Color]::FromArgb(255, 255, 64, 180)
      )
      $bw = [int]([Math]::Ceiling($r.Width / [double]$colors.Count))
      for ($i = 0; $i -lt $colors.Count; $i++) {
        $br = New-Object System.Drawing.SolidBrush($colors[$i])
        $g.FillRectangle($br, $i * $bw, 0, $bw + 2, $r.Height)
        $br.Dispose()
      }
  }},
  @{ name = "08-dark-text-app"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::FromArgb(255, 20, 24, 30))
      $font = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
      $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 226, 232, 240))
      for ($y = 8; $y -lt $r.Height; $y += 18) {
        $g.DrawString("const glass = renderOpticalPass(gl, fboSet, uniforms); // High Contrast Text 0123456789", $font, $br, 10, $y)
      }
      $br.Dispose(); $font.Dispose()
  }},
  @{ name = "09-bright-text-app"; paint = {
      param($g, $r)
      $g.Clear([System.Drawing.Color]::FromArgb(255, 248, 250, 252))
      $font = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
      $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 15, 23, 42))
      for ($y = 8; $y -lt $r.Height; $y += 18) {
        $g.DrawString("Article: Liquid Glass UI Compositor Verification & Background Legibility Matrix", $font, $br, 10, $y)
      }
      $br.Dispose(); $font.Dispose()
  }},
  @{ name = "10-colourful-wallpaper"; paint = {
      param($g, $r)
      $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(0, 0)),
        (New-Object System.Drawing.Point($r.Width, $r.Height)),
        [System.Drawing.Color]::FromArgb(255, 255, 110, 64),
        [System.Drawing.Color]::FromArgb(255, 48, 182, 245)
      )
      $g.FillRectangle($lgb, $r)
      $lgb.Dispose()
      $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(185, 250, 204, 21))
      $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(175, 236, 72, 153))
      $b3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(165, 34, 197, 94))
      $g.FillEllipse($b1, 100, 10, 240, 140)
      $g.FillEllipse($b2, 380, -20, 280, 160)
      $g.FillEllipse($b3, 720, 15, 240, 140)
      $b1.Dispose(); $b2.Dispose(); $b3.Dispose()
  }}
)

$idleX  = $rect.Left + [int]($w / 2)
$idleY  = $rect.Top - 160
$hoverX = $rect.Left + [int]($w * 0.42)
$hoverY = $rect.Top + [int]($h / 2)

foreach ($sc in $scenarios) {
  $name = $sc.name
  $paintFn = $sc.paint
  $form = New-Object System.Windows.Forms.Form
  $form.Text = "Stage6Bg_$name"
  $form.FormBorderStyle = 'None'
  $form.TopMost = $false
  $form.StartPosition = 'Manual'
  $form.Location = New-Object System.Drawing.Point(($rect.Left - 60), ($rect.Top - 50))
  $form.Size = New-Object System.Drawing.Size(($w + 120), ($h + 90))
  $form.ShowInTaskbar = $false
  $form.add_Paint({ param($s, $e) & $paintFn $e.Graphics $s.ClientRectangle })
  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()

  [Stage6Win]::SetWindowPos($form.Handle, [Stage6Win]::HWND_NOTOPMOST, 0, 0, 0, 0, [Stage6Win]::SWP_NOMOVE -bor [Stage6Win]::SWP_NOSIZE -bor [Stage6Win]::SWP_NOACTIVATE) | Out-Null
  [Stage6Win]::SetWindowPos($dockHwnd, [Stage6Win]::HWND_TOPMOST, 0, 0, 0, 0, [Stage6Win]::SWP_NOMOVE -bor [Stage6Win]::SWP_NOSIZE -bor [Stage6Win]::SWP_NOACTIVATE -bor [Stage6Win]::SWP_SHOWWINDOW) | Out-Null
  Start-Sleep -Milliseconds 160

  # Save exact no-dock reference crop
  $fullBg = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
  $form.DrawToBitmap($fullBg, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
  $cropX = [Math]::Max(0, $capX - $form.Left)
  $cropY = [Math]::Max(0, $capY - $form.Top)
  $noDockBmp = New-Object System.Drawing.Bitmap($capW, $capH)
  $ng = [System.Drawing.Graphics]::FromImage($noDockBmp)
  $ng.DrawImage($fullBg, (New-Object System.Drawing.Rectangle(0, 0, $capW, $capH)), (New-Object System.Drawing.Rectangle($cropX, $cropY, $capW, $capH)), [System.Drawing.GraphicsUnit]::Pixel)
  $ng.Dispose(); $fullBg.Dispose()
  $noDockBmp.Save((Join-Path $outDir "$name-no-dock.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $noDockBmp.Dispose()

  foreach ($mode in @("canvas", "webgl")) {
    "{`"mode`":`"$mode`",`"width`":512,`"height`":48}" | Set-Content -Path $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 260

    $rawPath = Join-Path $outDir "$name-$mode-raw-512x48.png"
    Capture-DockState -outFile (Join-Path $outDir "$name-$mode-idle.png")   -rawOut $rawPath -cursorX $idleX  -cursorY $idleY  -sweep $false
    Capture-DockState -outFile (Join-Path $outDir "$name-$mode-hover.png")  -rawOut ""       -cursorX $hoverX -cursorY $hoverY -sweep $false
    Capture-DockState -outFile (Join-Path $outDir "$name-$mode-moving.png") -rawOut ""       -cursorX $hoverX -cursorY $hoverY -sweep $true
  }

  $form.Close()
  $form.Dispose()
  Write-Output "Captured scenario: $name (no-dock + canvas idle/hover/moving + webgl idle/hover/moving)"
}

# Leave app in production webgl mode at 512x48
'{"mode":"webgl","width":512,"height":48}' | Set-Content -Path $qaCmd -Encoding Ascii
[Stage6Win]::SetCursorPos($idleX, $idleY) | Out-Null
Write-Output "STAGE6_CAPTURE_DONE"
