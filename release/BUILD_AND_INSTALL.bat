@echo off
rem OpenFive: build the app from your own GTA V and install it on your Quest 3. See README.md.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wizard.ps1" %*
if errorlevel 1 pause
