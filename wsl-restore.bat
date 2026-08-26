@echo off
setlocal

where gsudo >nul 2>&1
if errorlevel 1 (
    echo.
    echo [X] gsudo was not found in PATH.
    echo     Install it from https://github.com/gerardog/gsudo or add it to PATH, then try again.
    echo.
    pause
    exit /b 1
)

gsudo powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wsl-restore.ps1"

endlocal
