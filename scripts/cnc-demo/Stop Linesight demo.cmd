@echo off
rem Stops the demo server this folder started.
set "HERE=%~dp0"
powershell -NoProfile -Command "Get-Process node -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '%HERE%*' } | Stop-Process -Force"
echo The Linesight demo server is stopped.
timeout /t 2 >nul
