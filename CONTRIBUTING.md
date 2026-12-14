# Contributing to LiquidTaskbar

## Local Setup
1. Ensure Node.js, Rust (`x86_64-pc-windows-gnu`), and MinGW-w64 (or MSVC) are installed.
2. Run `.\start-dev.ps1` to start Vite HMR and the Tauri v2 backend.

## Verification Before Committing
- Frontend: `npm run check` (`tsc --noEmit && vite build`)
- Rust unit tests: `cargo test` inside `src-tauri`
- Visual QA: Keep `DockItem` layout dimensions fixed (`baseSize × baseSize`) and use GPU transforms only.
