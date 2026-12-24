@echo off
rem OpenFive: copy saves between the headset and this PC.  TRANSFER_SAVES.bat -Status ^| -ToPc ^| -ToHeadset [backup.tar]
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0transfer_saves.ps1" %*
if errorlevel 1 pause
