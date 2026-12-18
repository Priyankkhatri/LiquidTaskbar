param(
  [string]$OutputDir = "D:\LiquidTaskbar\dist-release"
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
Set-Location $RepoRoot

if (-not $env:RUSTUP_HOME -and (Test-Path "D:\DevTools\rustup")) { $env:RUSTUP_HOME = "D:\DevTools\rustup" }
if (-not $env:CARGO_HOME -and (Test-Path "D:\DevTools\cargo")) { $env:CARGO_HOME = "D:\DevTools\cargo" }
if (Test-Path "D:\DevTools\mingw64\bin") { $env:PATH = "D:\DevTools\mingw64\bin;$env:PATH" }
if (Test-Path "D:\DevTools\cargo\bin") { $env:PATH = "D:\DevTools\cargo\bin;$env:PATH" }

foreach ($cmd in @("node", "npm", "cargo", "rustc")) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    throw "Required toolchain command missing: $cmd"
  }
}

$requiredAssets = @(
  "src-tauri\tauri.conf.json",
  "src-tauri\Cargo.toml",
  "src-tauri\icons\icon.ico",
  "src-tauri\icons\icon.png",
  "src-tauri\nsis\hooks.nsh"
)
foreach ($rel in $requiredAssets) {
  if (-not (Test-Path (Join-Path $RepoRoot $rel))) {
    throw "Required release asset missing: $rel"
  }
}

Write-Host "[1/5] Running frontend checks..."
& cmd /c "npm run check"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[2/5] Running Rust unit tests..."
& cargo test --manifest-path "src-tauri\Cargo.toml"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[3/5] Building release taskbar-watchdog.exe..."
& cargo build --release --manifest-path "src-tauri\Cargo.toml" --bin taskbar-watchdog
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$wdExe = Join-Path $RepoRoot "src-tauri\target\release\taskbar-watchdog.exe"
if (-not (Test-Path $wdExe)) { throw "Missing release taskbar-watchdog.exe at $wdExe" }

Write-Host "[4/5] Building Tauri NSIS installer..."
& cmd /c "npx tauri build --bundles nsis --config src-tauri/tauri.release.conf.json"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$nsisDir = Join-Path $RepoRoot "src-tauri\target\release\bundle\nsis"
$setupExe = Get-ChildItem $nsisDir -Filter "*-setup.exe" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $setupExe) { throw "NSIS installer not found in $nsisDir" }

$appExe = Join-Path $RepoRoot "src-tauri\target\release\liquid-taskbar.exe"
if (-not (Test-Path $appExe)) { throw "Missing release liquid-taskbar.exe at $appExe" }

# Verify PE32+ x64 (AMD64 = 0x8664) for app, watchdog, and setup
function Assert-Pe64([string]$path) {
  $bytes = [System.IO.File]::ReadAllBytes($path)
  if ($bytes.Length -lt 256 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "Invalid MZ header: $path" }
  $peOff = [BitConverter]::ToInt32($bytes, 0x3C)
  $sig = [BitConverter]::ToUInt32($bytes, $peOff)
  $mach = [BitConverter]::ToUInt16($bytes, $peOff + 4)
  if ($sig -ne 0x00004550 -or $mach -ne 0x8664) { throw "Expected PE AMD64 (0x8664), got 0x$($mach.ToString('X4')) for $path" }
}
Assert-Pe64 $appExe
Assert-Pe64 $wdExe
# Note: NSIS 3.x installer bootstrapper stub is PE x86 (0x014C) delivering the x64 payload
$setupBytes = [System.IO.File]::ReadAllBytes($setupExe.FullName)
if ($setupBytes.Length -lt 1024 -or $setupBytes[0] -ne 0x4D -or $setupBytes[1] -ne 0x5A) {
  throw "Invalid NSIS installer PE header: $($setupExe.FullName)"
}

Write-Host "[5/5] Staging artifacts & generating SHA-256 manifest..."
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$stagedSetup = Join-Path $OutputDir $setupExe.Name
Copy-Item $setupExe.FullName $stagedSetup -Force

$setupHash = (Get-FileHash $stagedSetup -Algorithm SHA256).Hash.ToLowerInvariant()
$appHash = (Get-FileHash $appExe -Algorithm SHA256).Hash.ToLowerInvariant()
$wdHash = (Get-FileHash $wdExe -Algorithm SHA256).Hash.ToLowerInvariant()

$tauriConf = Get-Content (Join-Path $RepoRoot "src-tauri\tauri.conf.json") -Raw | ConvertFrom-Json
$sigApp = Get-AuthenticodeSignature $appExe
$sigSetup = Get-AuthenticodeSignature $stagedSetup

$manifest = [ordered]@{
  productName     = $tauriConf.productName
  version         = $tauriConf.version
  identifier      = $tauriConf.identifier
  architecture    = "x64"
  installerFormat = "nsis"
  installMode     = "currentUser"
  buildTimestamp  = (Get-Date).ToString("o")
  signingStatus   = if ($sigSetup.Status -eq "Valid") { "signed" } else { "unsigned ($($sigSetup.Status))" }
  artifacts       = [ordered]@{
    installer = [ordered]@{
      fileName = $setupExe.Name
      sizeBytes = (Get-Item $stagedSetup).Length
      sha256   = $setupHash
    }
    liquidTaskbarExe = [ordered]@{
      fileName = "liquid-taskbar.exe"
      sizeBytes = (Get-Item $appExe).Length
      sha256   = $appHash
    }
    taskbarWatchdogExe = [ordered]@{
      fileName = "taskbar-watchdog.exe"
      sizeBytes = (Get-Item $wdExe).Length
      sha256   = $wdHash
    }
  }
  knownLimitations = @(
    "Binaries and installer are currently unsigned (SmartScreen warning expected until Authenticode certificate is configured).",
    "Clean-machine validation on an isolated Windows 11 VM has not been executed in this local build environment."
  )
}

$manifestPath = Join-Path $OutputDir "release-manifest.json"
$manifest | ConvertTo-Json -Depth 6 | Set-Content $manifestPath -Encoding UTF8

Write-Host "RELEASE_BUILD_OK: installer=$stagedSetup sha256=$setupHash"
Write-Host "MANIFEST_OK: $manifestPath"
