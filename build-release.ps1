$env:RUSTUP_HOME = "D:\DevTools\rustup"
$env:CARGO_HOME = "D:\DevTools\cargo"
$env:PATH = "D:\DevTools\mingw64\bin;$env:USERPROFILE\.cargo\bin;$env:PATH"

Set-Location "D:\LiquidTaskbar"
npm run build
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Set-Location "D:\LiquidTaskbar\src-tauri"
cargo build --release --bins --features custom-protocol
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Set-Location "D:\LiquidTaskbar"
powershell -NoProfile -ExecutionPolicy Bypass -File "D:\LiquidTaskbar\scripts\package-portable.ps1"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "Release binaries & portable package ready at: D:\LiquidTaskbar\dist-package\LiquidTaskbar-win64"
