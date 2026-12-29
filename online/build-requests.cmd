@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0build-requests.ps1" %*
if errorlevel 1 echo Build failed. Check the error above.
pause
