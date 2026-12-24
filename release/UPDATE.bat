@echo off
rem OpenFive: get the latest version and rebuild only what changed.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0update.ps1" %*
if errorlevel 1 pause
