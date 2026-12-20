@echo off
rem Builds build\installer\URDMS-Setup.exe from the Windows release folder.
rem Run after: agent-windows\build-dist.cmd  and  flutter build windows --release
rem Optional free lab or CA code-signing (no paid cert required unless set):
rem   set URDMS_SIGN_SHA1=<cert-thumbprint>      (from tools\create-lab-cert.ps1 or installed cert)
rem   OR
rem   set URDMS_SIGN_PFX=C:\path\to\cert.pfx
rem   set URDMS_SIGN_PASSWORD=your-password
setlocal
cd /d "%~dp0"
set ISCC=%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe
if not exist "%ISCC%" set ISCC=%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe
if not exist "%ISCC%" (
  echo Inno Setup 6 not found. Install it with:  winget install JRSoftware.InnoSetup
  exit /b 1
)
for /f "tokens=2 delims=: " %%V in ('findstr /b "version:" ..\pubspec.yaml') do set V=%%V
for /f "tokens=1 delims=+" %%V in ("%V%") do set V=%%V

set SIGNTOOL=
if defined URDMS_SIGN_SHA1 call :find_signtool
if defined URDMS_SIGN_PFX call :find_signtool

if defined SIGNTOOL (
  if defined URDMS_SIGN_SHA1 (
    echo Signing urdms_controller.exe with cert thumbprint %URDMS_SIGN_SHA1%...
    "%SIGNTOOL%" sign /sha1 "%URDMS_SIGN_SHA1%" /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 "..\build\windows\x64\runner\Release\urdms_controller.exe" || "%SIGNTOOL%" sign /sha1 "%URDMS_SIGN_SHA1%" /fd SHA256 "..\build\windows\x64\runner\Release\urdms_controller.exe" || exit /b 1
    "%ISCC%" /Q /DAppVersion=%V% /DSignInstaller "/Surdms=\"%SIGNTOOL%\" sign /sha1 \"%URDMS_SIGN_SHA1%\" /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 $f" urdms.iss || exit /b 1
    echo Built signed ..\build\installer\URDMS-Setup.exe (version %V%)
    exit /b 0
  )
  if defined URDMS_SIGN_PFX (
    echo Signing urdms_controller.exe with PFX %URDMS_SIGN_PFX%...
    "%SIGNTOOL%" sign /f "%URDMS_SIGN_PFX%" /p "%URDMS_SIGN_PASSWORD%" /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 "..\build\windows\x64\runner\Release\urdms_controller.exe" || exit /b 1
    "%ISCC%" /Q /DAppVersion=%V% /DSignInstaller "/Surdms=\"%SIGNTOOL%\" sign /f \"%URDMS_SIGN_PFX%\" /p \"%URDMS_SIGN_PASSWORD%\" /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 $f" urdms.iss || exit /b 1
    echo Built signed ..\build\installer\URDMS-Setup.exe (version %V%)
    exit /b 0
  )
)

"%ISCC%" /Q /DAppVersion=%V% urdms.iss || exit /b 1
echo Built ..\build\installer\URDMS-Setup.exe (version %V%)
exit /b 0

:find_signtool
where signtool.exe >nul 2>nul && (
  for /f "delims=" %%S in ('where signtool.exe') do set "SIGNTOOL=%%S" & goto :eof
)
for /f "delims=" %%S in ('dir /b /s /o-n "%ProgramFiles(x86)%\Windows Kits\10\bin\*\x64\signtool.exe" 2^>nul') do (
  set "SIGNTOOL=%%S"
  goto :eof
)
echo Warning: URDMS_SIGN_* is set, but signtool.exe was not found (install Windows 10/11 SDK). Building unsigned.
goto :eof
