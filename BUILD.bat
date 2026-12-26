@echo off
setlocal
cd /d "%~dp0"
title Steam Workshop Downloader - Build

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0BUILD_EXE.ps1"
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (
    echo Build failed. See the error above.
    pause
    exit /b %RC%
)

if not exist "%~dp0Steam Workshop Downloader.exe" (
    echo The EXE was not created.
    pause
    exit /b 1
)

echo Build completed successfully.
echo Output: "%~dp0Steam Workshop Downloader.exe"
echo Source files were not moved. Your Git repository remains unchanged.
pause
exit /b 0
