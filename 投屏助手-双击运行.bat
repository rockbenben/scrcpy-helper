@echo off
start "" conhost.exe --headless powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0scrcpy-helper.ps1"
