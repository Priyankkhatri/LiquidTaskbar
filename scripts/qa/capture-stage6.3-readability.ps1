Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class Stage63ReadWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lp);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern IntPtr SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int h2, uint flags);
}
"@

$outDir  = "D:\LiquidTaskbar\artifacts\hover-tests\stage6.3"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$qaPhase = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaCmd   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"

$proc = $null; $dockHwnd = [IntPtr]::Zero
$sw = [System.Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 25000) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $cb = [Stage63ReadWin+EnumWindowsProc]{
      param($h, $lp)
      $pidOut = [uint32]0
      [void][Stage63ReadWin]::GetWindowThreadProcessId($h, [ref]$pidOut)
      if ($pidOut -eq [uint32]$proc.Id) {
        $sb = New-Object System.Text.StringBuilder 128
        [void][Stage63ReadWin]::GetWindowText($h, $sb, 128)
        $r = New-Object Stage63ReadWin+RECT
        [void][Stage63ReadWin]::GetWindowRect($h, [ref]$r)
        if ($sb.ToString() -eq "LiquidTaskbar" -and ($r.Right - $r.Left) -ge 500) {
          $script:dockHwnd = $h; return $false
        }
      }
      return $true
    }
    [void][Stage63ReadWin]::EnumWindows($cb, [IntPtr]::Zero)
    if ($dockHwnd -ne [IntPtr]::Zero) { break }
  }
  Start-Sleep -Milliseconds 300
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "LiquidTaskbar dock HWND not found" }

'{"mode":"webgl","width":512,"height":48,"forceShowDock":true,"blurModeOverride":"acrylic","veilAlphaOverride":null,"themePatch":{"autoHide":false,"hideOnFullscreen":true}}' | Set-Content $qaCmd -Encoding Ascii
Start-Sleep -Milliseconds 450

$rect = New-Object Stage63ReadWin+RECT
[void][Stage63ReadWin]::GetWindowRect($dockHwnd, [ref]$rect)
$w = $rect.Right - $rect.Left; $h = $rect.Bottom - $rect.Top
$capX = [Math]::Max(0, $rect.Left - 14); $capY = [Math]::Max(0, $rect.Top - 16)
$capW = $w + 28; $capH = $h + 26

function Write-Retry([string]$path, [string]$text) {
  for ($r = 0; $r -lt 8; $r++) {
    try { [System.IO.File]::WriteAllText($path, $text, [System.Text.Encoding]::ASCII); return }
    catch { Start-Sleep -Milliseconds 15 }
  }
  [System.IO.File]::WriteAllText($path, $text, [System.Text.Encoding]::ASCII)
}

function Wait-Ready([string]$expected) {
  $wSw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($wSw.ElapsedMilliseconds -lt 2000) {
    if (Test-Path $qaReady) {
      $val = (Get-Content $qaReady -ErrorAction SilentlyContinue | Out-String).Trim()
      if ($val -eq $expected) { return $true }
    }
    Start-Sleep -Milliseconds 12
  }
  return $false
}

function Capture-Dock([string]$outFile) {
  try {
    [void][Stage63ReadWin]::SetCursorPos($rect.Left + [int]($w / 2), $rect.Top - 120)
    Start-Sleep -Milliseconds 220
    Write-Retry $qaPhase "freeze"
    [void](Wait-Ready "frozen")
    Start-Sleep -Milliseconds 180
    Write-Retry $qaPhase "reveal"
    [void](Wait-Ready "revealed")
    Start-Sleep -Milliseconds 60
    $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
    $g.Dispose(); $bmp.Save($outFile, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  } finally {
    Remove-Item $qaPhase -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 70
  }
}

$bgForm = New-Object System.Windows.Forms.Form
$bgForm.FormBorderStyle = "None"
$bgForm.StartPosition = "Manual"
$bgForm.ShowInTaskbar = $false
$bgForm.TopMost = $false
$bgForm.Bounds = New-Object System.Drawing.Rectangle(($capX - 60), ($capY - 120), ($capW + 120), ($capH + 140))

$script:mode = "teal-text"
$bgForm.add_Paint({
  param($s, $e)
  $g = $e.Graphics
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
  $font = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
  if ($script:mode -eq "teal-text") {
    $g.Clear([System.Drawing.Color]::FromArgb(14, 110, 125))
    $b = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
    for ($y = 6; $y -lt $s.Height; $y += 18) {
      $g.DrawString(("LIQUID GLASS CLARITY 0123456789 ABCDEF " * 4), $font, $b, 4, $y)
    }
    $b.Dispose()
  } elseif ($script:mode -eq "coral-text") {
    $g.Clear([System.Drawing.Color]::FromArgb(184, 58, 94))
    $b = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 250, 242))
    for ($y = 6; $y -lt $s.Height; $y += 18) {
      $g.DrawString(("LIQUID GLASS CLARITY 0123456789 ABCDEF " * 4), $font, $b, 4, $y)
    }
    $b.Dispose()
  } else {
    $g.Clear([System.Drawing.Color]::FromArgb(14, 110, 125))
  }
  $font.Dispose()
})

try {
  $bgForm.Show()
  [void][Stage63ReadWin]::SetWindowPos($bgForm.Handle, $dockHwnd, 0, 0, 0, 0, 0x0013) # SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE directly below dock!
  [void][Stage63ReadWin]::SetWindowPos($dockHwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0013)   # Ensure dock stays TopMost above bgForm
  [System.Windows.Forms.Application]::DoEvents()

  foreach ($sc in @("teal-text", "coral-text", "teal-solid")) {
    $script:mode = $sc
    $bgForm.Invalidate(); $bgForm.Update(); [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 120

    # Ground-truth behind-the-dock capture (dock hidden)
    '{"forceShowDock":false}' | Set-Content $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 250
    $bmpBare = New-Object System.Drawing.Bitmap($capW, $capH)
    $gb = [System.Drawing.Graphics]::FromImage($bmpBare)
    $gb.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
    $gb.Dispose(); $bmpBare.Save("$outDir\$sc-bare.png", [System.Drawing.Imaging.ImageFormat]::Png); $bmpBare.Dispose()

    # Dock visible over controlled pattern
    '{"mode":"webgl","blurModeOverride":"none","forceShowDock":true}' | Set-Content $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 280
    Capture-Dock "$outDir\$sc-webgl-none.png"

    '{"mode":"webgl","blurModeOverride":"acrylic","forceShowDock":true}' | Set-Content $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 280
    Capture-Dock "$outDir\$sc-webgl-acrylic.png"

    '{"mode":"canvas","blurModeOverride":"acrylic","forceShowDock":true}' | Set-Content $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 280
    Capture-Dock "$outDir\$sc-canvas.png"
  }
  Write-Output "STAGE63_CONTROLLED_CAPTURES_DONE"
} finally {
  Remove-Item $qaPhase -ErrorAction SilentlyContinue
  '{"mode":"webgl","width":512,"height":48,"forceShowDock":null,"blurModeOverride":null,"veilAlphaOverride":null}' | Set-Content $qaCmd -Encoding Ascii
  $bgForm.Close(); $bgForm.Dispose()
}
