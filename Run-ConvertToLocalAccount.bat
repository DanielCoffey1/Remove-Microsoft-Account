@echo off
:: Run-ConvertToLocalAccount.bat
:: Launches Convert-ToLocalAccount.ps1 as Administrator with execution policy bypass.

:: Check if already elevated
net session >nul 2>&1
if %errorlevel% == 0 goto :run

:: Not elevated — relaunch self as admin via PowerShell UAC prompt
echo Requesting administrator privileges...
powershell -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b

:run
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Convert-ToLocalAccount.ps1"
pause
