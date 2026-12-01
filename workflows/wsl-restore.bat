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

rem Show the drag-and-drop window before elevation. Windows blocks Explorer drag-and-drop
rem into elevated windows; the picker starts gsudo itself after the folder is selected.
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0wsl-restore.ps1" -PickerOnly

endlocal
