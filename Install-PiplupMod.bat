@echo off
setlocal EnableExtensions
title PiplupMod Installer for Slay the Spire 2

set "SCRIPT_DIR=%~dp0"
set "PS1=%SCRIPT_DIR%Install-PiplupMod.ps1"
set "REMOTE_PS1=https://raw.githubusercontent.com/KunalB2003/sts2-piplup-releases/main/Install-PiplupMod.ps1"

if exist "%PS1%" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; Invoke-RestMethod '%REMOTE_PS1%' | Invoke-Expression"
)

set "EXITCODE=%ERRORLEVEL%"
echo.
pause
exit /b %EXITCODE%
