@echo off
setlocal
cd /d "%~dp0"
set PYTHONUTF8=1
where py >nul 2>nul
if not errorlevel 1 (
    py -3 "%~dp0convert_openwrt.py" %*
) else (
    python "%~dp0convert_openwrt.py" %*
)
if errorlevel 1 (
    echo.
    echo Conversion failed. Python 3.11+ with Tkinter is required.
    pause
    exit /b 1
)
