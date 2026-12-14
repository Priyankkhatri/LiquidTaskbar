$env:RUSTUP_HOME = "D:\DevTools\rustup"
$env:CARGO_HOME = "D:\DevTools\cargo"
$env:PATH = "D:\DevTools\mingw64\bin;$env:USERPROFILE\.cargo\bin;$env:PATH"
Set-Location "D:\LiquidTaskbar"
npx tauri dev
