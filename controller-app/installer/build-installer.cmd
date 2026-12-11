@echo off
rem Builds build\installer\URDMS-Setup.exe from the Windows release folder.
rem Run after: agent-windows\build-dist.cmd  and  flutter build windows --release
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
"%ISCC%" /Q /DAppVersion=%V% urdms.iss || exit /b 1
echo Built ..\build\installer\URDMS-Setup.exe (version %V%)
