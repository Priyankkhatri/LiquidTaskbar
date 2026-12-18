# LiquidTaskbar 2.0 — Release Hardening Phase 03 Report
## Windows Installer, Application Packaging & Distribution Readiness

**Date:** 2026-12-18  
**Platform:** Windows 11 26H2, x64  
**Scope:** Windows NSIS installer packaging (`tauri.conf.json`, `nsis/hooks.nsh`), reproducible release build automation (`build-windows-release.ps1`), startup path synchronization (`win32_system.rs`), upgrade/uninstall safety validation, and SHA-256 release manifest generation.

---

## 1. Installer Format Selection & Reasoning

| Format | Elevation | Lifecycle Hooks | Alignment with LiquidTaskbar | Decision |
|---|---|---|---|---|
| **NSIS (`currentUser`)** | **None (per-user)** | `NSIS_HOOK_PREINSTALL` / `PREUNINSTALL` | Matches `HKCU\...\Run` & `%LOCALAPPDATA%\com.liquidtaskbar.app` | **Selected** |
| **WiX / MSI** | Usually per-machine UAC | Custom actions heavier to maintain | Overkill without enterprise GPO deployment | Rejected |
| **Portable ZIP** | None | None (no Start Menu, no Add/Remove entry, no uninstall cleanup) | Already exists (`dist-package/`), lacks standard Windows UX | Secondary only |

---

## 2. Packaging Architecture & Build Configuration

- **[tauri.conf.json](file:///D:/LiquidTaskbar/src-tauri/tauri.conf.json):**
  - Enabled `"bundle": { "active": true, "targets": ["nsis"], "icon": ["icons/icon.ico", "icons/icon.png"] }`.
  - Bundled `"resources": { "target/release/taskbar-watchdog.exe": "taskbar-watchdog.exe" }` so `taskbar-watchdog.exe` installs colocated with `liquid-taskbar.exe` in `$INSTDIR` (`%LOCALAPPDATA%\LiquidTaskbar`), matching `win32_shell.rs`.
  - Configured `"windows": { "nsis": { "installMode": "currentUser", "installerHooks": "nsis/hooks.nsh" } }`.
- **[build-windows-release.ps1](file:///D:/LiquidTaskbar/scripts/release/build-windows-release.ps1):**
  - Validates toolchains (`node`, `npm`, `cargo`, `rustc`) and required assets on `D:`.
  - Runs `npm run check`, `cargo test --manifest-path src-tauri\Cargo.toml`, builds `taskbar-watchdog` in Release, and runs `npx tauri build --bundles nsis`.
  - Verifies PE32+ AMD64 (`0x8664`) architecture on `liquid-taskbar.exe` and `taskbar-watchdog.exe` (and PE header on NSIS setup).
  - Stages the installer and generates `release-manifest.json` with SHA-256 hashes under `D:\LiquidTaskbar\dist-release\`.
- **Production Hygiene:** Dev-only QA hooks (`__LIQUID_TRIAD_QA__`, `__LIQUID_WEBGL_QA__`, `__LIQUID_BACKDROP_PERF__`, `__LIQUID_PREVIEW_QA__`, `qa-control`) are gated behind `import.meta.env.DEV` and stripped by Vite in production builds.

---

## 3. Startup Integration (`win32_system.rs`, `lib.rs`)

- **Disabled by Default:** Neither the installer nor initial launch creates a `Run` entry without user consent. The user toggles `"Launch at Windows startup"` in `CustomizerPanel.tsx`, which writes the quoted executable path to `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\LiquidTaskbar`.
- **Upgrade Path Sync:** Added `sync_run_at_startup_path_if_enabled()` in [win32_system.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_system.rs) and invoked it in [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs) `setup` so if the user opted in, moving or upgrading the install directory automatically refreshes `HKCU\...\Run\LiquidTaskbar` to the current quoted `current_exe()`.

---

## 4. Upgrade, Uninstaller & User-Data Preservation (`src-tauri/nsis/hooks.nsh`)

- **`NSIS_HOOK_PREINSTALL`:** Gracefully sends `CloseMainWindow()` to any running `liquid-taskbar.exe` and waits up to `5000ms` for `liquid-taskbar` and `taskbar-watchdog` to exit before replacing binaries.
- **`NSIS_HOOK_PREUNINSTALL`:**
  1. Gracefully shuts down any running `liquid-taskbar.exe` and waits up to `5000ms` for `taskbar-watchdog.exe` to restore `Shell_TrayWnd`, `Shell_SecondaryTrayWnd`, and `SPI_SETWORKAREA`.
  2. Deletes `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\LiquidTaskbar`.
  3. Leaves user configuration in `%LOCALAPPDATA%\com.liquidtaskbar.app` intact by default.

---

## 5. Windows Security & Signing Readiness

- **Signing Status:** `unsigned (NotSigned)` — no fake publisher identity or certificate metadata was embedded.
- **SmartScreen Implications:** Unsigned NSIS installers and binaries will trigger Windows SmartScreen warnings until signed with an Authenticode certificate.
- **Steps Required for a Future Signed Release:**
  1. Obtain an EV or Organization Validation (OV) Authenticode code-signing certificate (or Azure Trusted Signing profile).
  2. Sign `liquid-taskbar.exe` and `taskbar-watchdog.exe` **before** NSIS bundling (or configure `bundle.windows.signCommand` / `certificateThumbprint` in `tauri.conf.json`), then sign `LiquidTaskbar_0.1.0_x64-setup.exe` with `signtool.exe sign /fd SHA256 /tr <timestamp_url> /td SHA256`.
  3. Re-run `Get-AuthenticodeSignature` and update `release-manifest.json` SHA-256 hashes.

---

## 6. Release Artifact Details & SHA-256 Hashes (`D:\LiquidTaskbar\dist-release\`)

| Artifact | Size | Architecture | SHA-256 |
|---|---:|---|---|
| `LiquidTaskbar_0.1.0_x64-setup.exe` | `4,697,620` bytes (`4.48 MiB`) | NSIS x86 stub delivering x64 payload | `4e030a1d85fa6f05b14d10cad574a993fd28843160bc7e962d0e24dbb6b21b44` |
| `liquid-taskbar.exe` | `23,655,378` bytes | PE32+ x64 (`0x8664`) | `a21b5f3d361ccbd020c2988b1263c5e6faa7f9b7c1d0d3b753e89cec4a26e562` |
| `taskbar-watchdog.exe` | `1,291,375` bytes | PE32+ x64 (`0x8664`) | `b447a95e8b9922ee5b30cff250cd7fa40a1132a4ea4ee13c4ad5073806967132` |

Manifest: [release-manifest.json](file:///D:/LiquidTaskbar/dist-release/release-manifest.json) (`productName: "LiquidTaskbar"`, `version: "0.1.0"`, `installerFormat: "nsis"`, `installMode: "currentUser"`, `signingStatus: "unsigned (NotSigned)"`).

---

## 7. Validation & Regression Test Results

| Suite | Result | Notes |
|---|---|---|
| `scripts/release/build-windows-release.ps1` | **Passed** | Ran `npm run check`, `cargo test`, `taskbar-watchdog` release, `tauri build --bundles nsis`, PE64 checks, SHA-256 manifest (`task-6666`) |
| `rh03_installer_qa.ps1` (in-place host validation) | **Passed** | Fresh install (`exit=0`, `startMenuLnk=True`, `unsolicitedRun=False`), first launch (`docks=2`, `wdCount=1`), upgrade while running (`oldStopped=True`, `t1Restored=True`, `t2Restored=True`), startup path sync, uninstall while running (`t1After=True`, `t2After=True`, `waRestored=True`, `runCleaned=True`, `instDirGone=True`, `userDataPreserved=True`, `orphans=0`) (`task-6684`) |
| `scripts/qa/rh02_lifecycle_qa.ps1` | **Passed** | `4/4` lifecycle tests (`task-6692`) |
| `scripts/qa/test-watchdog-failclosed.ps1` | **Passed** | `10/10` fail-closed tests (`task-6692`) |
| `scripts/qa/test-watchdog-recovery.ps1` | **Passed** | `7/7` recovery tests (`task-6692`) |
| `npm run check` & `cargo test` | **Passed** | `55` lib tests + `1` watchdog test (`task-6666`) |

---

## 8. Files Changed

- **Modified:** [tauri.conf.json](file:///D:/LiquidTaskbar/src-tauri/tauri.conf.json) — Enabled NSIS `currentUser` bundle, resources (`taskbar-watchdog.exe`), and `nsis/hooks.nsh`.
- **Modified:** [win32_system.rs](file:///D:/LiquidTaskbar/src-tauri/src/win32_system.rs) & [lib.rs](file:///D:/LiquidTaskbar/src-tauri/src/lib.rs) — Added `sync_run_at_startup_path_if_enabled()` on startup.
- **Created:** [hooks.nsh](file:///D:/LiquidTaskbar/src-tauri/nsis/hooks.nsh) — Pre-install and pre-uninstall graceful shutdown + `Run` key cleanup hooks.
- **Created:** [build-windows-release.ps1](file:///D:/LiquidTaskbar/scripts/release/build-windows-release.ps1) — Reproducible Windows release build & manifest script.
- **Created:** [RELEASE_HARDENING_PHASE03_REPORT.md](file:///D:/LiquidTaskbar/docs/RELEASE_HARDENING_PHASE03_REPORT.md) — This report.

---

## 9. Known Limitations & Remaining Release Blockers

- **Code Signing:** Installer and binaries are unsigned (`NotSigned`); an Authenticode certificate is required before public distribution to avoid Windows SmartScreen warnings.
- **Clean-Machine VM Validation:** Installer/upgrade/uninstall validation (`rh03_installer_qa.ps1`) was executed in-place on the development host (`Windows 11 26H2`), not on an isolated clean Windows 11 VM snapshot.
- **Desktop Icon Placeholder:** `src-tauri/icons/icon.png` is `32×32`; providing a `256×256` RGBA icon set is recommended before public release.
