@echo off
setlocal
if "%~1"=="" (powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0gpu-ul-gui.ps1") else (powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0gpu-ul.ps1" %*)
