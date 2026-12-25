@echo off
rem Opens the Linesight CNC demo. The app starts its own server on this PC
rem (server\ and node\ beside it) and fills in the demo the first time.
start "" "%~dp0app\paper.exe"
