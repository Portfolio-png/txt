@echo off
rem Puts the demo back to how it came: stops it and deletes its data on this
rem PC (the server's and the app's own copy). The next start fills it again.
set "HERE=%~dp0"
taskkill /IM paper.exe /F >nul 2>&1
call "%HERE%Stop Linesight demo.cmd"
rmdir /s /q "%LOCALAPPDATA%\LinesightDemo" 2>nul
rmdir /s /q "%APPDATA%\com.example\paper" 2>nul
echo The demo is reset. Start it again with "Start Linesight demo".
pause
