@echo off
rem Starts the Linesight CNC demo on this PC: the server, then the app.
rem Everything stays on this computer, in %LOCALAPPDATA%\LinesightDemo.
setlocal
set "HERE=%~dp0"
set "DATA=%LOCALAPPDATA%\LinesightDemo"
if not exist "%DATA%" mkdir "%DATA%"
set "DB_PATH=%DATA%\paper.db"
set "PAPER_UPLOAD_DIR=%DATA%\uploads"
set "PAPER_STORAGE_KEY_DIR=%DATA%\storage-keys"
set "WORKSPACE_MODE=cnc"
set "PORT=18080"
set "PAPER_SUPER_ADMIN_EMAIL=super@paper.local"
set "PAPER_SUPER_ADMIN_PASSWORD=Paper@12345"

"%HERE%node\node.exe" -e "require('net').connect(18080,'127.0.0.1').on('connect',()=>process.exit(0)).on('error',()=>process.exit(1))"
if errorlevel 1 (
  start "Linesight demo server" /min /D "%HERE%server" "%HERE%node\node.exe" server.js
)

echo Starting the Linesight demo. The first start takes up to a minute...
"%HERE%node\node.exe" "%HERE%server\scripts\cnc-demo-seed.js" http://localhost:18080 %PAPER_SUPER_ADMIN_EMAIL% %PAPER_SUPER_ADMIN_PASSWORD%
if errorlevel 1 (
  echo.
  echo The demo server did not start. See the "Linesight demo server" window.
  pause
  exit /b 1
)
start "" "%HERE%app\paper.exe"
