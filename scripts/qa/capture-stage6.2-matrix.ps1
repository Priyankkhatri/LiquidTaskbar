Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class Stage62Win {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)]
  public struct APPBARDATA {
    public int cbSize;
    public IntPtr hWnd;
    public uint uCallbackMessage;
    public uint uEdge;
    public RECT rc;
    public IntPtr lParam;
  }
  public const uint SWP_NOSIZE = 0x0001;
  public const uint SWP_NOMOVE = 0x0002;
  public const uint SWP_NOACTIVATE = 0x0010;
  public const uint SWP_SHOWWINDOW = 0x0040;
  public const uint ABM_GETSTATE = 0x00000004;
  public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
  public static readonly IntPtr HWND_TOP = new IntPtr(0);

  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  [DllImport("shell32.dll")] public static extern uint SHAppBarMessage(uint dwMessage, ref APPBARDATA pData);

  public static IntPtr FindLiquidDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var t = new StringBuilder(128);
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

  public static uint GetTrayAutoHideState() {
    var abd = new APPBARDATA { cbSize = Marshal.SizeOf(typeof(APPBARDATA)) };
    return SHAppBarMessage(ABM_GETSTATE, ref abd);
  }
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage6.2"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$qaPhase = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaCmd   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"

# Log Windows AppBar auto-hide state before QA
$trayStateBefore = [Stage62Win]::GetTrayAutoHideState()
Write-Output "Windows Shell_TrayWnd ABM_GETSTATE before QA = $trayStateBefore"

$proc = $null; $dockHwnd = [IntPtr]::Zero
for ($t = 0; $t -lt 30; $t++) {
  $proc = Get-Process -Name "liquid-taskbar" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($proc) {
    $dockHwnd = [Stage62Win]::FindLiquidDock([uint32]$proc.Id)
    if ($dockHwnd -ne [IntPtr]::Zero) { break }
  }
  Start-Sleep -Milliseconds 300
}
if ($dockHwnd -eq [IntPtr]::Zero) { throw "Could not find LiquidTaskbar HWND" }

'{"mode":"webgl","width":512,"height":48,"forceShowDock":true,"blurModeOverride":"acrylic","veilAlphaOverride":null}' | Set-Content -Path $qaCmd -Encoding Ascii
Start-Sleep -Milliseconds 450

$rect = New-Object Stage62Win+RECT
[void][Stage62Win]::GetWindowRect($dockHwnd, [ref]$rect)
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

function Capture-State([string]$outFile, [int]$cx, [int]$cy) {
  try {
    [void][Stage62Win]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 220
    Write-Retry $qaPhase "freeze"
    [void](Wait-Ready "frozen")
    Start-Sleep -Milliseconds 180
    Write-Retry $qaPhase "reveal"
    [void](Wait-Ready "revealed")
    Start-Sleep -Milliseconds 55
    $bmp = New-Object System.Drawing.Bitmap($capW, $capH)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($capX, $capY, 0, 0, (New-Object System.Drawing.Size($capW, $capH)))
    $g.Dispose(); $bmp.Save($outFile, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  } finally {
    Remove-Item $qaPhase -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 70
  }
}

$scenarios = @(
  @{ name = "01-pure-black"; paint = { param($g,$r) $g.Clear([System.Drawing.Color]::Black) }},
  @{ name = "02-pure-white"; paint = { param($g,$r) $g.Clear([System.Drawing.Color]::White) }},
  @{ name = "03-colourful-gradient"; paint = {
      param($g,$r)
      $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point(0,0)), (New-Object System.Drawing.Point($r.Width,0)), [System.Drawing.Color]::FromArgb(255,255,64,96), [System.Drawing.Color]::FromArgb(255,14,196,255))
      $g.FillRectangle($lgb, $r); $lgb.Dispose()
  }},
  @{ name = "04-checkerboard"; paint = {
      param($g,$r) $g.Clear([System.Drawing.Color]::White); $sq = 14
      for ($y = 0; $y -lt $r.Height; $y += $sq) {
        for ($x = 0; $x -lt $r.Width; $x += $sq) {
          if ((($x / $sq -as [int]) + ($y / $sq -as [int])) % 2 -eq 0) { $g.FillRectangle([System.Drawing.Brushes]::Black, $x, $y, $sq, $sq) }
        }
      }
  }},
  @{ name = "05-colour-blocks"; paint = {
      param($g,$r)
      $colors = @([System.Drawing.Color]::FromArgb(255,235,64,52),[System.Drawing.Color]::FromArgb(255,245,194,42),[System.Drawing.Color]::FromArgb(255,42,187,155),[System.Drawing.Color]::FromArgb(255,52,120,246),[System.Drawing.Color]::FromArgb(255,255,64,180))
      $bw = [int]([Math]::Ceiling($r.Width / [double]$colors.Count))
      for ($i = 0; $i -lt $colors.Count; $i++) { $br = New-Object System.Drawing.SolidBrush($colors[$i]); $g.FillRectangle($br, $i*$bw, 0, $bw+2, $r.Height); $br.Dispose() }
  }},
  @{ name = "06-dark-text-app"; paint = {
      param($g,$r) $g.Clear([System.Drawing.Color]::FromArgb(255, 18, 22, 28))
      $f = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
      $b = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 226, 232, 240))
      for ($y = 6; $y -lt $r.Height; $y += 18) { $g.DrawString("const glass = renderOpticalPass(gl, fboSet, uniforms); // High Contrast Text 0123456789", $f, $b, 10, $y) }
      $b.Dispose(); $f.Dispose()
  }},
  @{ name = "07-bright-text-app"; paint = {
      param($g,$r) $g.Clear([System.Drawing.Color]::FromArgb(255, 248, 250, 252))
      $f = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
      $b = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 15, 23, 42))
      for ($y = 6; $y -lt $r.Height; $y += 18) { $g.DrawString("Article: Liquid Glass UI Compositor Verification & Background Legibility Matrix", $f, $b, 10, $y) }
      $b.Dispose(); $f.Dispose()
  }},
  @{ name = "08-colourful-wallpaper"; paint = {
      param($g,$r)
      $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point(0,0)), (New-Object System.Drawing.Point($r.Width,$r.Height)), [System.Drawing.Color]::FromArgb(255,255,110,64), [System.Drawing.Color]::FromArgb(255,48,182,245))
      $g.FillRectangle($lgb, $r); $lgb.Dispose()
      $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(190,250,204,21))
      $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(180,236,72,153))
      $b3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(170,34,197,94))
      $g.FillEllipse($b1, 90, 10, 240, 140); $g.FillEllipse($b2, 360, -20, 280, 160); $g.FillEllipse($b3, 680, 15, 240, 140)
      $b1.Dispose(); $b2.Dispose(); $b3.Dispose()
  }},
  @{ name = "09-video-background"; paint = {
      param($g,$r)
      $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point(0,0)), (New-Object System.Drawing.Point($r.Width,0)), [System.Drawing.Color]::FromArgb(255,24,18,52), [System.Drawing.Color]::FromArgb(255,220,38,127))
      $g.FillRectangle($lgb, $r); $lgb.Dispose()
      $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(175,56,189,248))
      $g.FillEllipse($b1, 220, -10, 320, 160); $b1.Dispose()
  }}
)

$idleX  = $rect.Left + [int]($w / 2); $idleY  = $rect.Top - 160
$hoverX = $rect.Left + [int]($w * 0.42); $hoverY = $rect.Top + [int]($h / 2)

$variants = @(
  @{ tag = "canvas";        cmd = '{"mode":"canvas","width":512,"height":48,"forceShowDock":true,"blurModeOverride":null}' },
  @{ tag = "webgl-acrylic"; cmd = '{"mode":"webgl","width":512,"height":48,"forceShowDock":true,"blurModeOverride":"acrylic"}' },
  @{ tag = "webgl-none";    cmd = '{"mode":"webgl","width":512,"height":48,"forceShowDock":true,"blurModeOverride":"none"}' }
)

try {
  foreach ($sc in $scenarios) {
    $name = $sc.name; $paintFn = $sc.paint
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Stage62Bg_$name"; $form.FormBorderStyle = 'None'; $form.TopMost = $false; $form.ShowInTaskbar = $false
    $form.StartPosition = 'Manual'
    $form.Location = New-Object System.Drawing.Point(($rect.Left - 80), ($rect.Top - 60))
    $form.Size = New-Object System.Drawing.Size(($w + 160), ($h + 110))
    $form.add_Paint({ param($s,$e) & $paintFn $e.Graphics $s.ClientRectangle })
    $form.Show(); [System.Windows.Forms.Application]::DoEvents()
    [void][Stage62Win]::SetWindowPos($form.Handle, [Stage62Win]::HWND_TOP, 0, 0, 0, 0, [Stage62Win]::SWP_NOMOVE -bor [Stage62Win]::SWP_NOSIZE -bor [Stage62Win]::SWP_NOACTIVATE -bor [Stage62Win]::SWP_SHOWWINDOW)
    [void][Stage62Win]::SetWindowPos($dockHwnd, [Stage62Win]::HWND_TOPMOST, 0, 0, 0, 0, [Stage62Win]::SWP_NOMOVE -bor [Stage62Win]::SWP_NOSIZE -bor [Stage62Win]::SWP_NOACTIVATE -bor [Stage62Win]::SWP_SHOWWINDOW)
    Start-Sleep -Milliseconds 140

    foreach ($v in $variants) {
      Write-Retry $qaCmd $v.cmd
      Start-Sleep -Milliseconds 340
      Capture-State (Join-Path $outDir "$name-$($v.tag)-idle.png")  $idleX  $idleY
      Capture-State (Join-Path $outDir "$name-$($v.tag)-hover.png") $hoverX $hoverY
    }
    $form.Close(); $form.Dispose()
    Write-Output "Captured ${name}: canvas + webgl-acrylic + webgl-none (idle/hover)"
  }

  # 10. Normal real Windows desktop with open applications
  foreach ($v in $variants) {
    Write-Retry $qaCmd $v.cmd
    Start-Sleep -Milliseconds 340
    Capture-State (Join-Path $outDir "10-normal-desktop-$($v.tag)-idle.png")  $idleX  $idleY
    Capture-State (Join-Path $outDir "10-normal-desktop-$($v.tag)-hover.png") $hoverX $hoverY
  }
  Write-Output "Captured 10-normal-desktop: canvas + webgl-acrylic + webgl-none (idle/hover)"
} finally {
  Write-Retry $qaCmd '{"mode":"webgl","width":512,"height":48,"forceShowDock":null,"blurModeOverride":null,"veilAlphaOverride":null}'
  [void][Stage62Win]::SetCursorPos($idleX, $idleY)
}

$trayStateAfter = [Stage62Win]::GetTrayAutoHideState()
Write-Output "Windows Shell_TrayWnd ABM_GETSTATE after QA = $trayStateAfter (preserved=$($trayStateBefore -eq $trayStateAfter))"
Write-Output "STAGE62_MATRIX_DONE"
