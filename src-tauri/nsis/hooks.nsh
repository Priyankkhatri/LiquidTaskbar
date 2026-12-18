; LiquidTaskbar NSIS Lifecycle Hooks
; Ensures graceful shutdown and native Windows taskbar restoration before upgrade or uninstall,
; and cleans up application-owned startup registration on uninstall while preserving user config.

!macro NSIS_HOOK_PREINSTALL
  ; Gracefully ask any running LiquidTaskbar instance to exit so native taskbars restore cleanly
  nsExec::ExecToLog 'powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -Command "$$procs = Get-Process -Name liquid-taskbar -ErrorAction SilentlyContinue; if ($$procs) { foreach ($$p in $$procs) { $$null = $$p.CloseMainWindow() }; $$sw = [Diagnostics.Stopwatch]::StartNew(); while ($$sw.ElapsedMilliseconds -lt 5000 -and (Get-Process -Name liquid-taskbar,taskbar-watchdog -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 100 } }"'
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  ; 1. Request normal shutdown and wait for watchdog + taskbar restoration to finish
  nsExec::ExecToLog 'powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -Command "$$procs = Get-Process -Name liquid-taskbar -ErrorAction SilentlyContinue; if ($$procs) { foreach ($$p in $$procs) { $$null = $$p.CloseMainWindow() }; $$sw = [Diagnostics.Stopwatch]::StartNew(); while ($$sw.ElapsedMilliseconds -lt 5000 -and (Get-Process -Name liquid-taskbar,taskbar-watchdog -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 100 } }"'
  ; 2. Clean up application-owned Windows startup registration (preserves %LOCALAPPDATA%\com.liquidtaskbar.app user data)
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "LiquidTaskbar"
!macroend
