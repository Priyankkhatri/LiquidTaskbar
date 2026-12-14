param(
  [string]$OutRoot = "D:\LiquidTaskbar\dist-package",
  [string]$PackageName = "LiquidTaskbar-win64"
)

$releaseDir = "D:\LiquidTaskbar\src-tauri\target\release"
$mainExe    = Join-Path $releaseDir "liquid-taskbar.exe"
$watchdogExe = Join-Path $releaseDir "taskbar-watchdog.exe"
$webviewDll = Join-Path $releaseDir "WebView2Loader.dll"

if (-not (Test-Path $mainExe)) {
  throw "Packaging failed: missing release binary $mainExe"
}
if (-not (Test-Path $watchdogExe)) {
  throw "Packaging failed: missing mandatory recovery helper $watchdogExe"
}

$stageDir = Join-Path $OutRoot $PackageName
$resDir   = Join-Path $stageDir "resources"
$zipPath  = Join-Path $OutRoot "$PackageName.zip"

if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force }
if (Test-Path $zipPath)  { Remove-Item $zipPath -Force }
New-Item -ItemType Directory -Path $resDir -Force | Out-Null

Copy-Item $mainExe -Destination (Join-Path $stageDir "liquid-taskbar.exe") -Force
Copy-Item $watchdogExe -Destination (Join-Path $stageDir "taskbar-watchdog.exe") -Force
if (Test-Path $webviewDll) {
  Copy-Item $webviewDll -Destination (Join-Path $stageDir "WebView2Loader.dll") -Force
}

Copy-Item "D:\LiquidTaskbar\src-tauri\icons\icon.ico" -Destination (Join-Path $resDir "icon.ico") -Force
Copy-Item "D:\LiquidTaskbar\src-tauri\icons\icon.png" -Destination (Join-Path $resDir "icon.png") -Force
Copy-Item "D:\LiquidTaskbar\src-tauri\tauri.conf.json" -Destination (Join-Path $resDir "tauri.conf.json") -Force

Copy-Item "D:\LiquidTaskbar\README.md" -Destination (Join-Path $stageDir "README.md") -Force
Copy-Item "D:\LiquidTaskbar\THIRD_PARTY_LICENSES.md" -Destination (Join-Path $stageDir "THIRD_PARTY_LICENSES.md") -Force
Copy-Item "D:\LiquidTaskbar\docs\WATCHDOG_ARCHITECTURE.md" -Destination (Join-Path $stageDir "WATCHDOG_ARCHITECTURE.md") -Force

$pkgJson = Get-Content "D:\LiquidTaskbar\package.json" -Raw | ConvertFrom-Json
$files = Get-ChildItem $stageDir -Recurse -File | Sort-Object FullName | ForEach-Object {
  $rel = $_.FullName.Substring($stageDir.Length + 1).Replace("\", "/")
  $hash = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
  [ordered]@{
    path = $rel
    bytes = $_.Length
    sha256 = $hash
  }
}

$manifest = [ordered]@{
  productName = "LiquidTaskbar"
  version = $pkgJson.version
  architecture = "win64"
  builtUtc = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
  failClosedWatchdog = $true
  files = $files
}
($manifest | ConvertTo-Json -Depth 5) | Set-Content (Join-Path $stageDir "manifest.json") -Encoding UTF8

Compress-Archive -Path "$stageDir\*" -DestinationPath $zipPath -Force

$zipSize = (Get-Item $zipPath).Length
Write-Output ("Portable package staged: $stageDir")
Write-Output ("Portable archive created: $zipPath ($zipSize bytes)")
$files | ForEach-Object { Write-Output ("  {0,-32} {1,10} bytes  sha256={2}..." -f $_.path, $_.bytes, $_.sha256.Substring(0,12)) }
