Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class Stage61GpuWin {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left, Top, Right, Bottom; }
  public const uint SWP_NOSIZE = 0x0001;
  public const uint SWP_NOMOVE = 0x0002;
  public const uint SWP_NOACTIVATE = 0x0010;
  public const uint SWP_SHOWWINDOW = 0x0040;
  public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
  public static readonly IntPtr HWND_TOP = new IntPtr(0);
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  public static IntPtr FindLiquidDock(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, lp) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == targetPid) {
        var t = new StringBuilder(128); GetWindowText(h, t, 128);
        RECT r; GetWindowRect(h, out r);
        if (t.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 500) { found = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@

$qaCmd     = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$qaMetrics = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_metrics.json"
$proc = Get-Process -Name "liquid-taskbar" -ErrorAction Stop | Select-Object -First 1
$dockHwnd = [Stage61GpuWin]::FindLiquidDock([uint32]$proc.Id)
$rect = New-Object Stage61GpuWin+RECT
[void][Stage61GpuWin]::GetWindowRect($dockHwnd, [ref]$rect)
$w = $rect.Right - $rect.Left; $h = $rect.Bottom - $rect.Top

$script:tick = 0
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'; $form.TopMost = $false; $form.ShowInTaskbar = $false
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point(($rect.Left - 40), ($rect.Top - 30))
$form.Size = New-Object System.Drawing.Size(($w + 80), ($h + 60))
$form.add_Paint({
  param($s, $e)
  $c1 = [System.Drawing.Color]::FromArgb(255, (($script:tick * 31) % 255), 80, 190)
  $c2 = [System.Drawing.Color]::FromArgb(255, 40, (($script:tick * 53) % 255), 140)
  $lgb = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point(0,0)), (New-Object System.Drawing.Point($s.Width,$s.Height)), $c1, $c2)
  $e.Graphics.FillRectangle($lgb, $s.ClientRectangle); $lgb.Dispose()
})
$form.Show(); [System.Windows.Forms.Application]::DoEvents()
[void][Stage61GpuWin]::SetWindowPos($form.Handle, [Stage61GpuWin]::HWND_TOP, 0, 0, 0, 0, [Stage61GpuWin]::SWP_NOMOVE -bor [Stage61GpuWin]::SWP_NOSIZE -bor [Stage61GpuWin]::SWP_NOACTIVATE -bor [Stage61GpuWin]::SWP_SHOWWINDOW)
[void][Stage61GpuWin]::SetWindowPos($dockHwnd, [Stage61GpuWin]::HWND_TOPMOST, 0, 0, 0, 0, [Stage61GpuWin]::SWP_NOMOVE -bor [Stage61GpuWin]::SWP_NOSIZE -bor [Stage61GpuWin]::SWP_NOACTIVATE -bor [Stage61GpuWin]::SWP_SHOWWINDOW)

function Stats($arr) {
  if (-not $arr -or $arr.Count -eq 0) { return "n/a" }
  $s = $arr | Sort-Object
  $avg = ($arr | Measure-Object -Average).Average
  $p95 = $s[[Math]::Min($s.Count - 1, [int][Math]::Ceiling($s.Count * 0.95) - 1)]
  return ("avg={0:N1}us p95={1:N1}us max={2:N1}us (n={3})" -f $avg, $p95, $s[$s.Count - 1], $arr.Count)
}

try {
  foreach ($bm in @("none", "acrylic", "blur")) {
    "{`"mode`":`"webgl`",`"width`":512,`"height`":48,`"forceShowDock`":true,`"blurModeOverride`":`"$bm`"}" | Set-Content -Path $qaCmd -Encoding Ascii
    Start-Sleep -Milliseconds 300
    $up = @(); $bl = @(); $sh = @(); $tot = @(); $gpu = @(); $cap = @(); $supported = $false
    for ($i = 0; $i -lt 10; $i++) {
      $script:tick++
      $form.Invalidate(); [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 500
      if (Test-Path $qaMetrics) {
        try {
          $m = Get-Content $qaMetrics -Raw | ConvertFrom-Json
          if ($m.gpuTimerSupported) { $supported = $true }
          if ($null -ne $m.submitUploadUs) {
            if (-not $m.skippedUpload) { $up += [double]$m.submitUploadUs }
            if (-not $m.skippedBlur)   { $bl += [double]$m.submitBlurUs }
            $sh  += [double]$m.submitShaderUs
            $tot += [double]$m.submitTotalUs
            $cap += [double]$m.captureUs
            if ($null -ne $m.gpuElapsedUs) { $gpu += [double]$m.gpuElapsedUs }
          }
        } catch {}
      }
    }
    Write-Output ("blurMode=$bm | gpuTimerSupported=$supported | nativeCapture: $(Stats $cap) | submitUpload: $(Stats $up) | submitBlur: $(Stats $bl) | submitShader: $(Stats $sh) | submitTotal: $(Stats $tot) | gpuElapsed: $(Stats $gpu)")
  }
} finally {
  '{"mode":"webgl","width":512,"height":48,"forceShowDock":null,"blurModeOverride":null}' | Set-Content -Path $qaCmd -Encoding Ascii
  $form.Close(); $form.Dispose()
}
