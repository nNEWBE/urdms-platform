@echo off
rem Run once as Administrator on each managed lab PC (alongside URDMS-Lab-CA.cer).
rem Trusts your lab's self-signed URDMS certificate so signed URDMS-Setup.exe builds
rem show your lab publisher name and install without SmartScreen warnings.
setlocal
cd /d "%~dp0"
set CER=%~dp0URDMS-Lab-CA.cer
if not exist "%CER%" (
  echo Missing URDMS-Lab-CA.cer in "%~dp0".
  echo Generate it first on your build PC using: powershell -ExecutionPolicy Bypass -File tools\create-lab-cert.ps1
  pause
  exit /b 1
)
net session >nul 2>&1
if errorlevel 1 (
  echo Requesting Administrator permission to trust URDMS-Lab-CA.cer...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b 0
)
certutil -addstore -f Root "%CER%" || goto :err
certutil -addstore -f TrustedPublisher "%CER%" || goto :err
echo.
echo Done. This PC now trusts signed URDMS lab installers.
pause
exit /b 0
:err
echo Failed to install certificate.
pause
exit /b 1
