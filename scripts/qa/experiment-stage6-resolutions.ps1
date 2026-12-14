Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Stage6ResWin {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  public const uint SWP_NOSIZE = 0x0001;
  public const uint SWP_NOMOVE = 0x0002;
  public const uint SWP_NOACTIVATE = 0x0010;
  public const uint SWP_SHOWWINDOW = 0x0040;
  public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
  public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
}
"@

$outDir = "D:\LiquidTaskbar\artifacts\hover-tests\stage6\resolutions"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$qaCmd     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$qaPhase   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_phase"
$qaReady   = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_ready"
$qaRaw     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_raw_path"

$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$dockHwnd = $proc.MainWindowHandle
$rect = New-Object Stage6ResWin+RECT
[Stage6ResWin]::GetWindowRect($dockHwnd, [ref]$rect) | Out-Null
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top

function Wait-Ready([string]$expected) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 1800) {
    if (Test-Path $qaReady) {
      $val = (Get-Content $qaReady -ErrorAction SilentlyContinue | Out-String).Trim()
      if ($val -eq $expected) { return $true }
    }
    Start-Sleep -Milliseconds 12
  }
  return $false
}

$script:phaseOffset = 0
$form = New-Object System.Windows.Forms.Form
$form.Text = "Stage6ResBench"
$form.FormBorderStyle = 'None'
$form.TopMost = $false
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point(($rect.Left - 40), ($rect.Top - 30))
$form.Size = New-Object System.Drawing.Size(($w + 80), ($h + 60))
$form.ShowInTaskbar = $false
$form.add_Paint({
  param($s, $e)
  $g = $e.Graphics
  $off = ($script:phaseOffset * 13) % 32
  $sq = 12
  for ($y = 0; $y -lt $s.ClientRectangle.Height; $y += $sq) {
    for ($x = -$sq; $x -lt $s.ClientRectangle.Width + $sq; $x += $sq) {
      $c = ((($x + $off) / $sq -as [int]) + ($y / $sq -as [int])) % 2 -eq 0
      $brush = if ($c) { [System.Drawing.Brushes]::Black } else { [System.Drawing.Brushes]::White }
      $g.FillRectangle($brush, $x + ($off % $sq), $y, $sq, $sq)
    }
  }
})
$form.Show()
[System.Windows.Forms.Application]::DoEvents()
[Stage6ResWin]::SetWindowPos($form.Handle, [Stage6ResWin]::HWND_NOTOPMOST, 0, 0, 0, 0, [Stage6ResWin]::SWP_NOMOVE -bor [Stage6ResWin]::SWP_NOSIZE -bor [Stage6ResWin]::SWP_NOACTIVATE) | Out-Null
[Stage6ResWin]::SetWindowPos($dockHwnd, [Stage6ResWin]::HWND_TOPMOST, 0, 0, 0, 0, [Stage6ResWin]::SWP_NOMOVE -bor [Stage6ResWin]::SWP_NOSIZE -bor [Stage6ResWin]::SWP_NOACTIVATE -bor [Stage6ResWin]::SWP_SHOWWINDOW) | Out-Null

# Collect process tree
$cimProcs = Get-CimInstance Win32_Process -Filter "Name = 'msedgewebview2.exe' OR Name = 'liquid-taskbar.exe'"
$targetPids = New-Object System.Collections.Generic.HashSet[int]
[void]$targetPids.Add([int]$proc.Id)
$added = $true
while ($added) {
  $added = $false
  foreach ($cp in $cimProcs) {
    if ($targetPids.Contains([int]$cp.ParentProcessId) -and -not $targetPids.Contains([int]$cp.ProcessId)) {
      [void]$targetPids.Add([int]$cp.ProcessId)
      $added = $true
    }
  }
}
$cpuCount = [Environment]::ProcessorCount

function Stats($arr) {
  if (-not $arr -or $arr.Count -eq 0) { return "n/a" }
  $s = $arr | Sort-Object
  $avg = ($arr | Measure-Object -Average).Average
  $p95 = $s[[Math]::Min($s.Count - 1, [int][Math]::Ceiling($s.Count * 0.95) - 1)]
  return ("avg={0:N1} p95={1:N1} max={2:N1}" -f $avg, $p95, $s[$s.Count - 1])
}

try {
  foreach ($res in @(@(256, 24), @(512, 48), @(768, 60))) {
    $rw = $res[0]; $rh = $res[1]
    Remove-Item $qaMetrics -ErrorAction SilentlyContinue
    "{`"mode`":`"webgl`",`"width`":$rw,`"height`":$rh}" | Set-Content -Path $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 400

    $capArr = @(); $upArr = @(); $blArr = @(); $shArr = @(); $totArr = @()
    $prevCpu = @{}
    foreach ($id in $targetPids) {
      $p = Get-Process -Id $id -EA SilentlyContinue
      if ($p) { $prevCpu[$id] = $p.TotalProcessorTime.TotalMilliseconds }
    }
    $prevWall = [DateTime]::UtcNow

    for ($i = 0; $i -lt 10; $i++) {
      $script:phaseOffset++
      $form.Invalidate()
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 500
      if (Test-Path $qaMetrics) {
        try {
          $m = Get-Content $qaMetrics -Raw | ConvertFrom-Json
          if ($m.sampleWidth -eq $rw -and $m.sampleHeight -eq $rh) {
            $capArr += [double]$m.captureUs
            if (-not $m.skippedUpload) { $upArr += [double]$m.uploadUs }
            if (-not $m.skippedBlur)   { $blArr += [double]$m.blurUs }
            $shArr  += [double]$m.shaderUs
            $totArr += [double]$m.totalUs
          }
        } catch {}
      }
    }

    $wallMs = ([DateTime]::UtcNow - $prevWall).TotalMilliseconds
    $cpuMs = 0.0; $wsBytes = 0L; $privBytes = 0L
    foreach ($id in $targetPids) {
      $p = Get-Process -Id $id -EA SilentlyContinue
      if ($p) {
        $cpuMs += ($p.TotalProcessorTime.TotalMilliseconds - $prevCpu[$id])
        $wsBytes += $p.WorkingSet64
        $privBytes += $p.PrivateMemorySize64
      }
    }
    $cpuPct = ($cpuMs / ($wallMs * $cpuCount)) * 100.0

    # Capture static screenshot via two-phase bridge
    $script:phaseOffset = 0; $form.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 250
    (Join-Path $outDir "res-${rw}x${rh}-raw.png") | Set-Content -Path $qaRaw -Encoding Ascii
    "freeze" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "frozen")
    Start-Sleep -Milliseconds 180
    "reveal" | Set-Content -Path $qaPhase -Encoding Ascii
    [void](Wait-Ready "revealed")
    Start-Sleep -Milliseconds 60

    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($rect.Left, $rect.Top, 0, 0, (New-Object System.Drawing.Size($w, $h)))
    $g.Dispose()
    $bmp.Save((Join-Path $outDir "res-${rw}x${rh}.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Remove-Item $qaPhase, $qaRaw -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 100

    Write-Output ("RES=${rw}x${rh} | rawBytes=$($rw*$rh*4) | captureUs: $(Stats $capArr) | uploadUs: $(Stats $upArr) | blurUs: $(Stats $blArr) | shaderUs: $(Stats $shArr) | totalUs: $(Stats $totArr) | cpuPct=$([Math]::Round($cpuPct,2))% wsMB=$([Math]::Round($wsBytes/1MB,1)) privMB=$([Math]::Round($privBytes/1MB,1))")
  }
} finally {
  Remove-Item $qaPhase, $qaRaw, $qaCmd -ErrorAction SilentlyContinue
  $form.Close(); $form.Dispose()
}
