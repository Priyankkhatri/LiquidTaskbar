$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient

if (Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue) { throw "BLOCKED: Lock screen active." }

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class P3Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr ins, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  public static void ClickAt(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(35);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(25);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
  }
  public static IntPtr FindWindowByTitle(uint pid, string exactTitle) {
    IntPtr f = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var s = new StringBuilder(128); GetWindowText(h, s, 128);
        RECT r; GetWindowRect(h, out r);
        if (s.ToString() == exactTitle && (r.Right - r.Left) >= 150 && (r.Bottom - r.Top) >= 90) { f = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return f;
  }
  public static IntPtr FindDock(uint pid) {
    IntPtr f = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var s = new StringBuilder(128); GetWindowText(h, s, 128);
        RECT r; GetWindowRect(h, out r);
        if (s.ToString() == "LiquidTaskbar" && (r.Right - r.Left) >= 240 && (r.Bottom - r.Top) >= 36) { f = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return f;
  }
}
"@

$qaCmd = "D:\LiquidTaskbar\artifacts\hover-tests\.qa_cmd"
$outDir = "D:\LiquidTaskbar\artifacts\phase3"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$dbgExe = "D:\LiquidTaskbar\src-tauri\target\debug\liquid-taskbar.exe"

function Send-Cmd([string]$j, [int]$ms = 180) {
  [System.IO.File]::WriteAllText($qaCmd, $j, [System.Text.Encoding]::ASCII)
  if ($ms -gt 0) { Start-Sleep -Milliseconds $ms }
}

function Capture-Region([int]$x, [int]$y, [int]$w, [int]$h, [string]$file) {
  $cw = [Math]::Max(20, $w); $ch = [Math]::Max(20, $h)
  $bmp = New-Object System.Drawing.Bitmap $cw, $ch
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function Invoke-CdpTab([int]$port, [string]$urlMatch, [string]$jsExpr) {
  $tabs = Invoke-RestMethod ("http://127.0.0.1:$port/json") -TimeoutSec 3
  $tab = $tabs | Where-Object { $_.type -eq "page" -and $_.url -like $urlMatch } | Select-Object -First 1
  if (-not $tab) { throw "No CDP tab matching '$urlMatch' on port $port" }
  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  [void]$ws.ConnectAsync([Uri]$tab.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait(3000)
  $payload = '{"id":1,"method":"Runtime.evaluate","params":{"expression":' + ($jsExpr | ConvertTo-Json) + ',"awaitPromise":true,"returnByValue":true}}'
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
  [void]$ws.SendAsync((New-Object System.ArraySegment[byte](,$bytes)), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None).Wait(3000)
  $buf = New-Object byte[] 65536
  $sb = New-Object System.Text.StringBuilder
  do {
    $res = $ws.ReceiveAsync((New-Object System.ArraySegment[byte](,$buf)), [Threading.CancellationToken]::None).Result
    [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buf, 0, $res.Count))
  } while (-not $res.EndOfMessage)
  $ws.Dispose()
  $parsed = $sb.ToString() | ConvertFrom-Json
  if ($parsed.result.exceptionDetails) {
    throw "CDP error on $urlMatch : $($parsed.result.exceptionDetails | ConvertTo-Json -Compress)"
  }
  return $parsed.result.result.value
}

function Create-PaintedWindow([string]$title, [System.Drawing.Color]$bg, [string]$tagText, [int]$x, [int]$y) {
  $f = New-Object System.Windows.Forms.Form
  $f.Text = $title
  $f.StartPosition = "Manual"
  $f.Bounds = New-Object System.Drawing.Rectangle $x, $y, 440, 300
  $f.ShowInTaskbar = $true
  $f.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.Clear($bg)
    $b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
    $font = New-Object System.Drawing.Font "Segoe UI", 26, ([System.Drawing.FontStyle]::Bold)
    $g.DrawString($tagText, $font, $b, 26, 90)
    $font.Dispose(); $b.Dispose()
  })
  $f.Show()
  [System.Windows.Forms.Application]::DoEvents()
  return $f
}

Get-Process -Name "liquid-taskbar","taskbar-watchdog" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$vite = Start-Process "cmd.exe" -ArgumentList "/c","npm run dev" -WorkingDirectory "D:\LiquidTaskbar" -WindowStyle Hidden -PassThru
$app = $null; $dockHwnd = [IntPtr]::Zero; $prevHwnd = [IntPtr]::Zero
$np1 = $null; $np2 = $null; $cmd1 = $null; $bgForm = $null

$swV = [System.Diagnostics.Stopwatch]::StartNew()
$vOk = $false
while ($swV.ElapsedMilliseconds -lt 20000) {
  try {
    $r = Invoke-WebRequest "http://localhost:1420/" -UseBasicParsing -TimeoutSec 2
    if ($r.StatusCode -eq 200) {
      try { Invoke-WebRequest "http://localhost:1420/src/main.tsx" -UseBasicParsing -TimeoutSec 5 | Out-Null } catch {}
      $vOk = $true; break
    }
  } catch {}
  Start-Sleep -Milliseconds 250
}
if (-not $vOk) { throw "Vite failed" }

try {
  # 2 real Notepad windows (multi-window same app) + 1 cmd window (single-window second app)
  $np1 = Start-Process "notepad.exe" -PassThru
  $np2 = Start-Process "notepad.exe" -PassThru
  $cmd1 = Start-Process "cmd.exe" -ArgumentList "/k","title Phase3Cmd" -PassThru
  Start-Sleep -Milliseconds 900

  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=9248"
  $app = Start-Process $dbgExe -WorkingDirectory "D:\LiquidTaskbar" -PassThru

  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 25000) {
    if ($dockHwnd -eq [IntPtr]::Zero) { $dockHwnd = [P3Win]::FindDock([uint32]$app.Id) }
    if ($dockHwnd -ne [IntPtr]::Zero -and [P3Win]::IsWindowVisible($dockHwnd)) {
      try {
        $mOk = Invoke-CdpTab 9248 "http://localhost:1420/" '!!window.__LIQUID_PREVIEW_MAIN_QA__ && document.querySelectorAll(".dock-icon-btn").length >= 3'
        if ($mOk) { break }
      } catch {}
    }
    Start-Sleep -Milliseconds 250
  }
  Start-Sleep -Milliseconds 350

  # Visible capture mode (excludeFromCapture: false) so CopyFromScreen captures real DWM thumbnails + Liquid Frost cards
  [void][P3Win]::SetCursorPos(960, 300)
  Send-Cmd '{"mode":"webgl","forceShowDock":true,"forceReducedMotion":null,"themePatch":{"dockEdge":"bottom","dockMode":"floating","dockHeight":60,"cornerRadius":30,"blurMode":"acrylic","motionProfile":"expressive","magnification":1.20,"excludeFromCapture":false}}' 450

  # Build & launch deterministic Red + Blue native test windows for live DWM + WM_CLOSE verification
  $dummyExe = "$outDir\qa_dummy_app.exe"
  $dummySrc = @'
using System;
using System.Drawing;
using System.Windows.Forms;
public class QaDummyForm : Form {
  private string labelText;
  private Color fillColor;
  public QaDummyForm(string title, Color bg) {
    Text = title;
    labelText = title;
    fillColor = bg;
    Width = 480;
    Height = 320;
    StartPosition = FormStartPosition.Manual;
    Location = title.Contains("Red") ? new Point(120, 140) : new Point(640, 140);
    BackColor = bg;
  }
  protected override void OnPaint(PaintEventArgs e) {
    base.OnPaint(e);
    using (var br = new SolidBrush(Color.White))
    using (var f = new Font("Segoe UI", 22f, FontStyle.Bold)) {
      e.Graphics.DrawString(labelText, f, br, 28f, 32f);
    }
  }
  [STAThread]
  public static void Main(string[] args) {
    string t = args.Length > 0 ? args[0] : "QA Window";
    string hx = args.Length > 1 ? args[1] : "#B91C1C";
    Color c = ColorTranslator.FromHtml(hx);
    Application.EnableVisualStyles();
    Application.Run(new QaDummyForm(t, c));
  }
}
'@
  if (-not (Test-Path $dummyExe)) {
    Add-Type -TypeDefinition $dummySrc -ReferencedAssemblies "System.Windows.Forms","System.Drawing" -OutputAssembly $dummyExe -OutputType WindowsApplication
  }
  $qaRed = Start-Process $dummyExe -ArgumentList '"QA Window Red" "#B91C1C"' -PassThru
  $qaBlue = Start-Process $dummyExe -ArgumentList '"QA Window Blue" "#1D4ED8"' -PassThru
  foreach ($qp in @($qaRed, $qaBlue)) {
    try { [void]$qp.WaitForInputIdle(3000) } catch {}
  }
  $swDummy = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swDummy.ElapsedMilliseconds -lt 5000) {
    $qaRed.Refresh(); $qaBlue.Refresh()
    if ($qaRed.MainWindowHandle -ne [IntPtr]::Zero -and $qaBlue.MainWindowHandle -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 100
  }
  if ($qaRed.MainWindowHandle -eq [IntPtr]::Zero -or $qaBlue.MainWindowHandle -eq [IntPtr]::Zero) {
    throw "QA Dummy windows failed to create MainWindowHandle (red=$($qaRed.MainWindowHandle), blue=$($qaBlue.MainWindowHandle))"
  }
  # Keep focus neutral so Z-order doesn't hide dock
  [void][P3Win]::SetCursorPos(960, 400)

  function Get-LiveIcon($pattern) {
    $dr = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($dockHwnd, [ref]$dr)
    $snap = Invoke-CdpTab 9248 "http://localhost:1420/" '(() => { const strip = document.querySelector(".dock-apps"); const sr = strip ? strip.getBoundingClientRect() : { left: 20, right: window.innerWidth - 20 }; const btns = Array.from(document.querySelectorAll(".dock-icon-btn")); const out = btns.map(b => { let r = b.getBoundingClientRect(); return { aria: b.getAttribute("aria-label") || "", id: b.getAttribute("data-item-id"), x: Math.round(r.left + r.width/2), y: Math.round(r.top + r.height/2) }; }); return JSON.stringify({ srLeft: Math.round(sr.left), srRight: Math.round(sr.right), out }); })()' | ConvertFrom-Json
    $list = $snap.out
    $hit = $list | Where-Object { $_.aria -like $pattern } | Select-Object -First 1
    if ($hit -and ($hit.x -lt ($snap.srLeft + 16) -or $hit.x -gt ($snap.srRight - 16))) {
      $null = Invoke-CdpTab 9248 "http://localhost:1420/" ("(() => { const b = Array.from(document.querySelectorAll('.dock-icon-btn')).find(el => (el.getAttribute('data-item-id')||'') === " + ($hit.id | ConvertTo-Json) + "); if (b) b.scrollIntoView({ inline: 'center', block: 'nearest' }); })()")
      Start-Sleep -Milliseconds 80
      $list = Invoke-CdpTab 9248 "http://localhost:1420/" 'JSON.stringify(Array.from(document.querySelectorAll(".dock-icon-btn")).map(b => { const r = b.getBoundingClientRect(); return { aria: b.getAttribute("aria-label") || "", id: b.getAttribute("data-item-id"), x: Math.round(r.left + r.width/2), y: Math.round(r.top + r.height/2) }; }))' | ConvertFrom-Json
      $hit = $list | Where-Object { $_.aria -like $pattern } | Select-Object -First 1
    }
    return @{ dock = $dr; icon = $hit; list = $list }
  }

  # Wait up to 8000ms for QA Dummy & Notepad icons to be enumerated on the primary dock
  $qaInfo = $null; $dockRect = $null; $qaTarget = $null; $npCheck = $null
  $swWaitIcons = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swWaitIcons.ElapsedMilliseconds -lt 8000) {
    $qaInfo = Get-LiveIcon "*QA Window*"
    if (-not $qaInfo.icon) { $qaInfo = Get-LiveIcon "*qa_dummy_app*" }
    $dockRect = $qaInfo.dock
    $qaTarget = $qaInfo.icon
    $npCheck = Get-LiveIcon "*Notepad*"
    if ($qaTarget -and $npCheck.icon) { break }
    Start-Sleep -Milliseconds 200
  }
  if (-not $qaTarget) {
    $arias = ($qaInfo.list | ForEach-Object { $_.aria }) -join "; "
    throw "Expected QA Dummy window on dock (redHwnd=$($qaRed.MainWindowHandle), blueHwnd=$($qaBlue.MainWindowHandle), icons=[$arias])"
  }
  if (-not $npCheck.icon) { throw "Expected Notepad window enumerated on dock" }

  $wglBefore = Invoke-CdpTab 9248 "http://localhost:1420/" 'JSON.stringify(window.__LIQUID_WEBGL_QA__?.getState())' | ConvertFrom-Json
  $dockBeforeRect = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($dockHwnd, [ref]$dockBeforeRect)
  $dockHBefore = $dockBeforeRect.Bottom - $dockBeforeRect.Top

  # 1. Hover QA Dummy app FIRST hover -> verify immediate visibility + 2 distinct live Red/Blue DWM thumbnails
  [void][P3Win]::SetCursorPos($dockRect.Left + $qaTarget.x - 8, $dockRect.Top + $qaTarget.y)
  Start-Sleep -Milliseconds 35
  [void][P3Win]::SetCursorPos($dockRect.Left + $qaTarget.x, $dockRect.Top + $qaTarget.y)
  $swOpen = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swOpen.ElapsedMilliseconds -lt 3000) {
    if ($prevHwnd -eq [IntPtr]::Zero) { $prevHwnd = [P3Win]::FindWindowByTitle([uint32]$app.Id, "LiquidTaskbarPreview") }
    $dNow = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json
    if ($prevHwnd -ne [IntPtr]::Zero -and [P3Win]::IsWindowVisible($prevHwnd) -and $dNow.activeThumbnails -ge 2) { break }
    Start-Sleep -Milliseconds 40
  }
  Start-Sleep -Milliseconds 140
  $mainState1 = Invoke-CdpTab 9248 "http://localhost:1420/" 'JSON.stringify(window.__LIQUID_PREVIEW_MAIN_QA__?.getState())'
  $prevState2 = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  $diagOpen2 = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json
  $pr = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$pr)
  $prevVis = [P3Win]::IsWindowVisible($prevHwnd)
  $wglDuring = Invoke-CdpTab 9248 "http://localhost:1420/" 'JSON.stringify(window.__LIQUID_WEBGL_QA__?.getState())' | ConvertFrom-Json
  $dockDuringRect = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($dockHwnd, [ref]$dockDuringRect)
  $dockHDuring = $dockDuringRect.Bottom - $dockDuringRect.Top
  Capture-Region ($pr.Left - 8) ($pr.Top - 8) ($pr.Right - $pr.Left + 16) (($dockRect.Bottom - $pr.Top) + 8) "$outDir\preview_live_colors.png"

  # Verify live DWM thumbnail pixel fidelity + dynamic title/paint live update
  $bmpLive = New-Object System.Drawing.Bitmap "$outDir\preview_live_colors.png"
  $px0 = $bmpLive.GetPixel([int](($prevState2.slots[0].left + $prevState2.slots[0].width * 0.5) + 8), [int](($prevState2.slots[0].top + $prevState2.slots[0].height * 0.65) + 8))
  $px1 = $bmpLive.GetPixel([int](($prevState2.slots[1].left + $prevState2.slots[1].width * 0.5) + 8), [int](($prevState2.slots[1].top + $prevState2.slots[1].height * 0.65) + 8))
  $bmpLive.Dispose()
  $colorsDistinct = (($px0.B -gt 140 -and $px1.R -gt 140) -or ($px0.R -gt 140 -and $px1.B -gt 140))

  # 1b. Update live window title ("QA Window Red" -> "QA Window Red LIVE") & confirm ~420ms live sync updates card title
  $redEntry = $prevState2.windows | Where-Object { $_.title -like "*Red*" } | Select-Object -First 1
  $redLiveUpdated = $false
  if ($redEntry) {
    $redHwnd = [IntPtr]::new([long]$redEntry.hwnd)
    $sigTxt = '[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, string l);'
    $stTxt = Add-Type -MemberDefinition $sigTxt -Name "P3SetText" -Namespace "P3T" -PassThru
    [void]$stTxt::SendMessage($redHwnd, 0x000C, [IntPtr]::Zero, "QA Window Red LIVE")
    $swLive = [System.Diagnostics.Stopwatch]::StartNew()
    while ($swLive.ElapsedMilliseconds -lt 1200) {
      Start-Sleep -Milliseconds 120
      $postRename = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
      if (($postRename.windows | Where-Object { $_.title -eq "QA Window Red LIVE" }).Count -eq 1) {
        $redLiveUpdated = $true; break
      }
    }
  }

  # 2. Move pointer smoothly from dock icon up into preview panel -> card 1 -> card 2 (verify no dismiss, no duplicate registrations)
  [void][P3Win]::SetCursorPos($dockRect.Left + $qaTarget.x, $dockRect.Top - 5)
  Start-Sleep -Milliseconds 25
  [void][P3Win]::SetCursorPos($pr.Left + [int](($pr.Right - $pr.Left) * 0.25), $pr.Top + 75)
  Start-Sleep -Milliseconds 35
  [void][P3Win]::SetCursorPos($pr.Left + [int](($pr.Right - $pr.Left) * 0.28), $pr.Top + 82)
  Start-Sleep -Milliseconds 260
  $afterMoveCard1 = Invoke-CdpTab 9248 "*window=preview*" 'window.__LIQUID_PREVIEW_QA__?.getState()?.open'
  [void][P3Win]::SetCursorPos($pr.Left + [int](($pr.Right - $pr.Left) * 0.75), $pr.Top + 82)
  Start-Sleep -Milliseconds 180
  $diagAfterCardSweep = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json

  # 3. Switch directly to Notepad multi-window grid & capture + switch to cmd/terminal
  $npLive = Get-LiveIcon "*Notepad*"
  [void][P3Win]::SetCursorPos($npLive.dock.Left + $npLive.icon.x, $npLive.dock.Top + $npLive.icon.y)
  $swNp = [System.Diagnostics.Stopwatch]::StartNew()
  while ($swNp.ElapsedMilliseconds -lt 1500) {
    $cp = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
    $dc = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json
    if ($cp.processName -like "*Notepad*" -and $dc.activeThumbnails -ge 2) { break }
    Start-Sleep -Milliseconds 50
  }
  Start-Sleep -Milliseconds 140
  $npPrev = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  $prNp = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$prNp)
  Capture-Region ($prNp.Left - 8) ($prNp.Top - 8) ($prNp.Right - $prNp.Left + 16) (($npLive.dock.Bottom - $prNp.Top) + 8) "$outDir\preview_2_notepads.png"

  $cmdLive = Get-LiveIcon "*Phase3Cmd*"
  if (-not $cmdLive.icon) { $cmdLive = Get-LiveIcon "*Command*" }
  if (-not $cmdLive.icon) { $cmdLive = Get-LiveIcon "*Terminal*" }
  if ($cmdLive.icon) {
    [void][P3Win]::SetCursorPos($cmdLive.dock.Left + $cmdLive.icon.x, $cmdLive.dock.Top + $cmdLive.icon.y)
    Start-Sleep -Milliseconds 420
  }
  $cmdPrev = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  if ($cmdPrev.open) {
    $prCmd = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$prCmd)
    Capture-Region ($prCmd.Left - 8) ($prCmd.Top - 8) ($prCmd.Right - $prCmd.Left + 16) (($cmdLive.dock.Bottom - $prCmd.Top) + 8) "$outDir\preview_single_cmd.png"
  }

  # 4. Minimize QA Blue -> re-hover QA icon -> confirm minimized badge + click preview card to restore & activate QA Blue!
  $blueEntry = $prevState2.windows | Where-Object { $_.title -like "*Blue*" } | Select-Object -First 1
  if (-not $blueEntry) { $blueEntry = $prevState2.windows[1] }
  $qaBlueHwnd = [IntPtr]::new([long]$blueEntry.hwnd)
  [void][P3Win]::ShowWindow($qaBlueHwnd, 6) # SW_MINIMIZE
  Start-Sleep -Milliseconds 350
  $qa4 = Get-LiveIcon "*QA Window*"
  [void][P3Win]::SetCursorPos($qa4.dock.Left + $qa4.icon.x, $qa4.dock.Top + $qa4.icon.y)
  Start-Sleep -Milliseconds 520
  $minState = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  $blueMinIdx = 0
  for ($mi = 0; $mi -lt $minState.windows.Count; $mi++) {
    if ([long]$minState.windows[$mi].hwnd -eq [long]$qaBlueHwnd) { $blueMinIdx = $mi; break }
  }
  $prMin = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$prMin)
  Capture-Region ($prMin.Left - 8) ($prMin.Top - 8) ($prMin.Right - $prMin.Left + 16) (($qa4.dock.Bottom - $prMin.Top) + 8) "$outDir\preview_minimized.png"

  # Click Blue card slot -> must restore qaBlueHwnd & bring to foreground!
  $slotBlue = $minState.slots[$blueMinIdx]
  [void][P3Win]::SetCursorPos($prMin.Left + [int]($slotBlue.left + $slotBlue.width * 0.5), $prMin.Top + [int]($slotBlue.top + $slotBlue.height * 0.5))
  Start-Sleep -Milliseconds 60
  [P3Win]::ClickAt($prMin.Left + [int]($slotBlue.left + $slotBlue.width * 0.5), $prMin.Top + [int]($slotBlue.top + $slotBlue.height * 0.5))
  Start-Sleep -Milliseconds 450
  $fgAfterActivate = [P3Win]::GetForegroundWindow()
  $blueRestored = -not [P3Win]::IsIconic($qaBlueHwnd)
  $diagAfterAct = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json

  # 5a. Escape dismissal check
  $qa5a = Get-LiveIcon "*QA Window*"
  [void][P3Win]::SetCursorPos($qa5a.dock.Left + $qa5a.icon.x, $qa5a.dock.Top + $qa5a.icon.y)
  Start-Sleep -Milliseconds 480
  $openBeforeEsc = Invoke-CdpTab 9248 "*window=preview*" 'window.__LIQUID_PREVIEW_QA__?.getState()?.open'
  [void](Invoke-CdpTab 9248 "*window=preview*" 'window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true })); true')
  Start-Sleep -Milliseconds 220
  $openAfterEsc = Invoke-CdpTab 9248 "*window=preview*" 'window.__LIQUID_PREVIEW_QA__?.getState()?.open'
  $diagAfterEsc = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json

  # 5b. Outside-click dismissal check (move away first so onMouseEnter re-triggers cleanly after Escape)
  [void][P3Win]::SetCursorPos(960, 400)
  Start-Sleep -Milliseconds 90
  $qa5b = Get-LiveIcon "*QA Window*"
  [void][P3Win]::SetCursorPos($qa5b.dock.Left + $qa5b.icon.x - 4, $qa5b.dock.Top + $qa5b.icon.y)
  Start-Sleep -Milliseconds 35
  [void][P3Win]::SetCursorPos($qa5b.dock.Left + $qa5b.icon.x, $qa5b.dock.Top + $qa5b.icon.y)
  Start-Sleep -Milliseconds 500
  $openBeforeOutside = Invoke-CdpTab 9248 "*window=preview*" 'window.__LIQUID_PREVIEW_QA__?.getState()?.open'
  [P3Win]::ClickAt(60, 60)
  Start-Sleep -Milliseconds 320
  $openAfterOutside = Invoke-CdpTab 9248 "*window=preview*" 'window.__LIQUID_PREVIEW_QA__?.getState()?.open'

  # 6. Top-edge & Bright-background preview checks (balanced motion profile)
  [void][P3Win]::SetCursorPos(960, 300)
  $bgForm = New-Object System.Windows.Forms.Form
  $bgForm.FormBorderStyle = "None"; $bgForm.StartPosition = "Manual"; $bgForm.ShowInTaskbar = $false
  $bgForm.Bounds = New-Object System.Drawing.Rectangle 0, 0, 1920, 1080
  $bgForm.BackColor = [System.Drawing.Color]::FromArgb(245, 247, 250)
  $bgForm.Show()
  [void][P3Win]::SetWindowPos($bgForm.Handle, $dockHwnd, 0, 0, 1920, 1080, 0x0010)
  Send-Cmd '{"themePatch":{"dockEdge":"top","motionProfile":"balanced","magnification":1.14,"reducedMotion":false}}' 450
  $qa6 = Get-LiveIcon "*QA Window*"
  $dockTopRect = $qa6.dock
  [void][P3Win]::SetCursorPos($dockTopRect.Left + $qa6.icon.x - 8, $dockTopRect.Top + $qa6.icon.y)
  Start-Sleep -Milliseconds 35
  [void][P3Win]::SetCursorPos($dockTopRect.Left + $qa6.icon.x, $dockTopRect.Top + $qa6.icon.y)
  Start-Sleep -Milliseconds 540
  [void][P3Win]::SetWindowPos($bgForm.Handle, $prevHwnd, 0, 0, 1920, 1080, 0x0010)
  Start-Sleep -Milliseconds 140
  $prTop = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$prTop)
  $topState = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  Capture-Region ($prTop.Left - 8) ($dockTopRect.Top) ($prTop.Right - $prTop.Left + 16) (($prTop.Bottom - $dockTopRect.Top) + 8) "$outDir\preview_top_bright.png"
  $bgForm.Close(); $bgForm.Dispose(); $bgForm = $null

  # 7. Subtle + Reduced Motion check (plus rapid icon-switch stale-IPC cancellation check)
  [void][P3Win]::SetCursorPos(960, 400)
  Send-Cmd '{"forceReducedMotion":true,"themePatch":{"dockEdge":"bottom","motionProfile":"subtle","magnification":1.08}}' 450
  $qa7 = Get-LiveIcon "*QA Window*"
  $np7 = Get-LiveIcon "*Notepad*"
  # Trigger QA hover then rapidly switch to Notepad before QA finishes opening
  [void][P3Win]::SetCursorPos($qa7.dock.Left + $qa7.icon.x, $qa7.dock.Top + $qa7.icon.y)
  Start-Sleep -Milliseconds 120
  [void][P3Win]::SetCursorPos($np7.dock.Left + $np7.icon.x, $np7.dock.Top + $np7.icon.y)
  Start-Sleep -Milliseconds 480
  $switchCheck = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  # Now switch back cleanly to QA Window under subtle + reducedMotion
  [void][P3Win]::SetCursorPos($qa7.dock.Left + $qa7.icon.x - 6, $qa7.dock.Top + $qa7.icon.y)
  Start-Sleep -Milliseconds 35
  [void][P3Win]::SetCursorPos($qa7.dock.Left + $qa7.icon.x, $qa7.dock.Top + $qa7.icon.y)
  Start-Sleep -Milliseconds 520
  $subtleState = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  $subtleDiag = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json

  # 8. Restore expressive bottom edge & test Close button (x) on QA Window Card 0 -> verify live removal (2->1) & sibling survival
  [void][P3Win]::SetCursorPos(960, 400)
  Send-Cmd '{"forceReducedMotion":null,"themePatch":{"dockEdge":"bottom","motionProfile":"expressive","magnification":1.20}}' 450
  $qa8 = Get-LiveIcon "*QA Window*"
  if (-not $qa8.icon) { $qa8 = Get-LiveIcon "*qa_dummy_app*" }
  $dockRect2 = $qa8.dock
  [void][P3Win]::SetCursorPos($dockRect2.Left + $qa8.icon.x - 6, $dockRect2.Top + $qa8.icon.y)
  Start-Sleep -Milliseconds 35
  [void][P3Win]::SetCursorPos($dockRect2.Left + $qa8.icon.x, $dockRect2.Top + $qa8.icon.y)
  $swOpen8 = [System.Diagnostics.Stopwatch]::StartNew()
  $qaBeforeClose = $null
  while ($swOpen8.ElapsedMilliseconds -lt 2500) {
    $qaBeforeClose = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify((() => { const st = window.__LIQUID_PREVIEW_QA__?.getState(); const btns = document.querySelectorAll(".preview-close-btn"); return st ? { ...st, btnCount: btns.length, btnEnabled: btns.length >= 2 && !btns[0].disabled } : null; })())' | ConvertFrom-Json
    if ($qaBeforeClose -and $qaBeforeClose.open -and $qaBeforeClose.windowCount -ge 2 -and $qaBeforeClose.btnEnabled) { break }
    Start-Sleep -Milliseconds 60
  }
  $targetCloseIdx = 0
  $qaTargetHwnd = [IntPtr]::new([long]$qaBeforeClose.windows[$targetCloseIdx].hwnd)
  $qaSiblingHwnd = [IntPtr]::new([long]$qaBeforeClose.windows[1].hwnd)
  $closeBtnPos = Invoke-CdpTab 9248 "*window=preview*" "JSON.stringify((() => { const btns = document.querySelectorAll('.preview-close-btn'); const r = btns[$targetCloseIdx].getBoundingClientRect(); return { x: Math.round(r.left + r.width/2), y: Math.round(r.top + r.height/2), dis: btns[$targetCloseIdx].disabled }; })())" | ConvertFrom-Json
  $prClose = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$prClose)
  [void][P3Win]::SetCursorPos($prClose.Left + [int]$closeBtnPos.x, $prClose.Top + [int]$closeBtnPos.y)
  Start-Sleep -Milliseconds 60
  [P3Win]::ClickAt($prClose.Left + [int]$closeBtnPos.x, $prClose.Top + [int]$closeBtnPos.y)
  Start-Sleep -Milliseconds 480
  $postCloseState = Invoke-CdpTab 9248 "*window=preview*" 'JSON.stringify(window.__LIQUID_PREVIEW_QA__?.getState())' | ConvertFrom-Json
  $diagAfterClose = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json
  if ($postCloseState.open) {
    $prAfterClose = New-Object P3Win+RECT; [void][P3Win]::GetWindowRect($prevHwnd, [ref]$prAfterClose)
    Capture-Region ($prAfterClose.Left - 8) ($prAfterClose.Top - 8) ($prAfterClose.Right - $prAfterClose.Left + 16) (($dockRect2.Bottom - $prAfterClose.Top) + 8) "$outDir\preview_after_close_1left.png"
  }

  # Dismiss & assert 0 active thumbnails before shutdown
  Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__LIQUID_PREVIEW_MAIN_QA__?.dismiss()' | Out-Null
  Start-Sleep -Milliseconds 220
  $diagFinal = Invoke-CdpTab 9248 "http://localhost:1420/" 'window.__TAURI_INTERNALS__.invoke("get_preview_diagnostics").then(d => JSON.stringify(d))' | ConvertFrom-Json

  # Restore default excludeFromCapture & clean state
  Send-Cmd '{"forceShowDock":null}' 120

  Write-Output ("P3_MULTI_ENUM: prevVis=$prevVis winCount=$($prevState2.windowCount) slots=$($prevState2.slots.Count) activeThumbs=$($diagOpen2.activeThumbnails) hostCreations=$($diagOpen2.hostCreations) reg=$($diagOpen2.registrationsTotal) unreg=$($diagOpen2.unregistrationsTotal) colorsDistinct=$colorsDistinct redLiveUpdated=$redLiveUpdated dockH=${dockHBefore}->${dockHDuring} wglCreations=$($wglBefore.creations)->$($wglDuring.creations) wglFbo=$($wglBefore.fboW)x$($wglBefore.fboH)->$($wglDuring.fboW)x$($wglDuring.fboH)")
  Write-Output ("P3_BRIDGE_SWEEP: insideStayedOpen=$afterMoveCard1 regAfterSweep=$($diagAfterCardSweep.registrationsTotal) npCount=$($npPrev.windowCount) cmdCount=$($cmdPrev.windowCount)")
  Write-Output ("P3_MIN_ACTIVATE: minFlag=$($minState.windows[$blueMinIdx].isMinimized) restored=$blueRestored fgMatched=$($fgAfterActivate -eq $qaBlueHwnd) activeAfterAct=$($diagAfterAct.activeThumbnails)")
  Write-Output ("P3_DISMISS_MODES: escBefore=$openBeforeEsc escAfter=$openAfterEsc escThumbs=$($diagAfterEsc.activeThumbnails) outBefore=$openBeforeOutside outAfter=$openAfterOutside")
  Write-Output ("P3_EDGE_PROFILES: topBelow=$($prTop.Top -gt $dockTopRect.Bottom) topLight=$($topState.isLightBackdrop) topProfile=$($topState.motionProfile) rapidSwitchApp=$($switchCheck.processName) subtleOk=$($subtleState.motionProfile -eq 'subtle' -and $subtleState.reducedMotion -and $subtleDiag.activeThumbnails -ge 2)")
  Write-Output ("P3_CLOSE_CARD: btnDisabled=$($closeBtnPos.dis) preCnt=$($qaBeforeClose.windowCount) postWinCount=$($postCloseState.windowCount) closedWinGone=$(-not [P3Win]::IsWindow($qaTargetHwnd)) siblingAlive=$([P3Win]::IsWindow($qaSiblingHwnd)) activeAfterClose=$($diagAfterClose.activeThumbnails) finalActive=$($diagFinal.activeThumbnails) finalReg=$($diagFinal.registrationsTotal) finalUnreg=$($diagFinal.unregistrationsTotal)")

  if ($dockHwnd -ne [IntPtr]::Zero) {
    [void][P3Win]::PostMessage($dockHwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    [void]$app.WaitForExit(5000)
  }
} finally {
  Remove-Item Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  if ($bgForm) { try { $bgForm.Close(); $bgForm.Dispose() } catch {} }
  [void][P3Win]::SetCursorPos(960, 400)
  if ($app -and -not $app.HasExited) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
  foreach ($p in @($qaRed, $qaBlue, $np1, $np2)) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
  if ($cmd1 -and -not $cmd1.HasExited) { cmd /c "taskkill /PID $($cmd1.Id) /T /F" 2>$null | Out-Null }
  if ($vite -and -not $vite.HasExited) { cmd /c "taskkill /PID $($vite.Id) /T /F" 2>$null | Out-Null }
  Start-Sleep -Milliseconds 350
}
