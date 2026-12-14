$env:RUSTUP_HOME = "D:\DevTools\rustup"
$env:CARGO_HOME = "D:\DevTools\cargo"
$env:PATH = "D:\DevTools\mingw64\bin;$env:USERPROFILE\.cargo\bin;$env:PATH"

Set-Location "D:\LiquidTaskbar"
npm run build
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Set-Location "D:\LiquidTaskbar\src-tauri"
cargo build --release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "Release binary ready at: D:\LiquidTaskbar\src-tauri\target\release\liquid-taskbar.exe"
