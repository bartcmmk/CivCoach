@echo off
setlocal
title Civ Coach
cd /d "%~dp0"
set "PYTHON="
for %%P in ("py -3" "python") do if not defined PYTHON (
  %%~P -c "import sys, sqlite3; sys.exit(sys.version_info < (3, 9))" >nul 2>nul && set "PYTHON=%%~P"
)
if not defined PYTHON (
  echo Civ Coach needs Python 3.9 or newer, and it was not found on this PC.
  echo Get it from https://www.python.org/downloads/ and then run this again.
  echo.
  pause
  exit /b 1
)
%PYTHON% install.py --remove
set "RESULT=%ERRORLEVEL%"
echo.
pause
exit /b %RESULT%
