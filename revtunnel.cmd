@echo off
rem Double-click launcher for revtunnel.ps1.
rem Windows opens .ps1 files in Notepad by default, so this wrapper is the
rem entry point users are expected to double-click.

cd /d "%~dp0"
title revtunnel

if not exist "%~dp0revtunnel.ps1" (
    echo [ERROR] revtunnel.ps1 was not found next to this file.
    pause
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0revtunnel.ps1"

echo.
echo revtunnel exited.
pause
