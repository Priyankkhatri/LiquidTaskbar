Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) {
  throw "BLOCKED: Windows Lock Screen (LogonUI.exe) is active."
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class Stage61Win {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  public const uint SWP_NOSIZE = 0x0001;
  public const uint SWP_NOMOVE = 0x0002;
  public const uint SWP_NOACTIVATE = 0x0010;
  public const uint SWP_SHOWWINDOW = 0x0040;
  public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
  public static readonly IntPtr HWND_TOP = new IntPtr(0);
  public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);
  public const uint GW_HWNDNEXT = 2;

  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);

  public static int GetZOrder(IntPtr target) {
    int idx = 0;
    IntPtr h = GetTopWindow(IntPtr.Zero);
    while (h != IntPtr.Zero) {
      if (h == target) return idx;
      idx++;
      h = GetWindow(h, GW_HWNDNEXT);
    }
    return -1;
  }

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
}
"@

$veilDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage6.1\veil"
$blurDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage6.1\blur"
New-Item -ItemType Directory -Path $veilDir, $blurDir -Force | Out-Null

$qaPhase   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaCmd     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$dockHwnd = [Stage61Win]::FindLiquidDock([uint32]$proc.Id)
if ($dockHwnd -eq [IntPtr]::Zero) { throw "Could not find LiquidTaskbar HWND" }
$rect = New-Object Stage61Win+RECT
[void][Stage61Win]::GetWindowRect($dockHwnd, [ref]$rect)
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top
$capX = [Math]::Max(0, $rect.Left - 12)
$capY = [Math]::Max(0, $rect.Top - 12)
$capW = $w + 24
$capH = $h + 24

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

function Capture-FrozenDock([string]$outFile) {
  try {
    "freeze" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "frozen")
    Start-Sleep -Milliseconds 180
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
    Remove-Item $qaPhase -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 70
  }
}

function Stack-Strips([string[]]$paths, [string[]]$labels, [string]$outPath) {
  $bmps = @()
  foreach ($p in $paths) { $bmps += [System.Drawing.Image]::FromFile($p) }
  $pw = $bmps[0].Width; $ph = $bmps[0].Height; $pad = 6
  $totalH = [int](($ph + $pad) * $bmps.Count - $pad)
  $out = New-Object System.Drawing.Bitmap([int]$pw, $totalH)
  $g = [System.Drawing.Graphics]::FromImage($out)
  $g.Clear([System.Drawing.Color]::FromArgb(255, 22, 24, 28))
  $font = New-Object System.Drawing.Font("Consolas", 9, [System.Drawing.FontStyle]::Bold)
  for ($i = 0; $i -lt $bmps.Count; $i++) {
    $y = $i * ($ph + $pad)
    $g.DrawImage($bmps[$i], 0, $y, $pw, $ph)
    $g.FillRectangle([System.Drawing.Brushes]::Black, 4, $y + 4, 150, 16)
    $g.DrawString($labels[$i], $font, [System.Drawing.Brushes]::Yellow, 6, $y + 5)
    $bmps[$i].Dispose()
  }
  $font.Dispose(); $g.Dispose()
  $out.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
  $out.Dispose()
}

$backgrounds = @(
  @{ name = "pure-black"; paint = { param($g,$r) $g.Clear([System.Drawing.Color]::Black) } },
  @{ name = "pure-white"; paint = { param($g,$r) $g.Clear([System.Drawing.Color]::White) } },
  @{ name = "dark-text";  paint = { param($g,$r)
      $g.Clear([System.Drawing.Color]::FromArgb(255, 18, 22, 28))
      $f = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
      $b = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 232, 238, 245))
      for ($y = 6; $y -lt $r.Height; $y += 18) { $g.DrawString("fn render_glass(gl, fbo, veil) -> optical_output; // Dark Text Legibility Test 12345", $f, $b, 10, $y) }
      $b.Dispose(); $f.Dispose()
  }},
  @{ name = "bright-text"; paint = { param($g,$r)
      $g.Clear([System.Drawing.Color]::FromArgb(255, 248, 250, 252))
      $f = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
      $b = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 15, 23, 42))
      for ($y = 6; $y -lt $r.Height; $y += 18) { $g.DrawString("Optical Calibration: Bright Text Window Behind Floating Liquid Glass Dock", $f, $b, 10, $y) }
      $b.Dispose(); $f.Dispose()
  }},
  @{ name = "wallpaper"; paint = { param($g,$r)
      $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point(0,0)), (New-Object System.Drawing.Point($r.Width,$r.Height)), [System.Drawing.Color]::FromArgb(255,255,105,60), [System.Drawing.Color]::FromArgb(255,36,165,245))
      $g.FillRectangle($lgb, $r); $lgb.Dispose()
      $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(200,250,204,21))
      $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(190,236,72,153))
      $b3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(180,34,197,94))
      $g.FillEllipse($b1, 80, 10, 240, 120); $g.FillEllipse($b2, 340, -15, 260, 140); $g.FillEllipse($b3, 620, 10, 240, 120)
      $b1.Dispose(); $b2.Dispose(); $b3.Dispose()
  }}
)

$idleX = $rect.Left + [int]($w / 2)
$idleY = $rect.Top - 160

foreach ($bg in $backgrounds) {
  $bname = $bg.name; $paint = $bg.paint
  $form = New-Object System.Windows.Forms.Form
  $form.Text = "Stage61Bg_$bname"
  $form.FormBorderStyle = 'None'
  $form.TopMost = $false
  $form.StartPosition = 'Manual'
  $form.Location = New-Object System.Drawing.Point(($rect.Left - 80), ($rect.Top - 60))
  $form.Size = New-Object System.Drawing.Size(($w + 160), ($h + 110))
  $form.ShowInTaskbar = $false
  $form.add_Paint({ param($s, $e) & $paint $e.Graphics $s.ClientRectangle })
  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()
  # Raise non-topmost QA background to top of normal window band (above Chrome/VSCode), strictly behind TopMost dock
  [void][Stage61Win]::SetWindowPos($form.Handle, [Stage61Win]::HWND_TOP, 0, 0, 0, 0, [Stage61Win]::SWP_NOMOVE -bor [Stage61Win]::SWP_NOSIZE -bor [Stage61Win]::SWP_NOACTIVATE -bor [Stage61Win]::SWP_SHOWWINDOW)
  [void][Stage61Win]::SetWindowPos($dockHwnd, [Stage61Win]::HWND_TOPMOST, 0, 0, 0, 0, [Stage61Win]::SWP_NOMOVE -bor [Stage61Win]::SWP_NOSIZE -bor [Stage61Win]::SWP_NOACTIVATE -bor [Stage61Win]::SWP_SHOWWINDOW)
  [void][Stage61Win]::SetCursorPos($idleX, $idleY)
  Start-Sleep -Milliseconds 350
  $dz = [Stage61Win]::GetZOrder($dockHwnd); $bz = [Stage61Win]::GetZOrder($form.Handle)
  if ($dz -lt 0 -or $bz -lt 0 -or $dz -ge $bz) { throw "Z-order mismatch for ${bname}: dockZ=$dz bgZ=$bz" }
  Write-Output "QA_ZORDER $bname dockZ=$dz bgZ=$bz dockAboveBg=True"

  # Task 1: Veil calibration across 0.10, 0.16, 0.22, 0.28 (acrylic blur so clarity/suppression stays comparable)
  $vPaths = @(); $vLabels = @()
  foreach ($v in @(0.10, 0.16, 0.22, 0.28)) {
    $vStr = $v.ToString("0.00", [System.Globalization.CultureInfo]::InvariantCulture)
    "{`"mode`":`"webgl`",`"width`":512,`"height`":48,`"forceShowDock`":true,`"blurModeOverride`":`"acrylic`",`"veilAlphaOverride`":$vStr}" | Set-Content -Path $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 340
    $p = Join-Path $veilDir "${bname}-veil-${vStr}.png"
    Capture-FrozenDock $p
    $vPaths += $p; $vLabels += "veil=$vStr (acrylic)"
  }
  Stack-Strips $vPaths $vLabels (Join-Path $veilDir "${bname}-veil-stack.png")

  # Task 3: Blur mode comparison (none, acrylic, blur) for dark-text, bright-text, wallpaper
  if ($bname -in @("dark-text", "bright-text", "wallpaper")) {
    $bPaths = @(); $bLabels = @()
    foreach ($bm in @("none", "acrylic", "blur")) {
      "{`"mode`":`"webgl`",`"width`":512,`"height`":48,`"forceShowDock`":true,`"blurModeOverride`":`"$bm`",`"veilAlphaOverride`":0.16}" | Set-Content -Path $qaCmd -Encoding Ascii
      Start-Sleep -Milliseconds 340
      $p = Join-Path $blurDir "${bname}-blur-${bm}.png"
      Capture-FrozenDock $p
      $bPaths += $p; $bLabels += "blurMode=$bm (veil=0.16)"
    }
    Stack-Strips $bPaths $bLabels (Join-Path $blurDir "${bname}-blur-stack.png")
  }

  $form.Close(); $form.Dispose()
}

# Reset overrides and print latest telemetry
'{"mode":"webgl","width":512,"height":48,"forceShowDock":null,"blurModeOverride":null,"veilAlphaOverride":null}' | Set-Content -Path $qaCmd -Encoding Ascii
Start-Sleep -Milliseconds 400
Write-Output "VEIL_AND_BLUR_QA_DONE"
Get-Content $qaMetrics -ErrorAction SilentlyContinue
