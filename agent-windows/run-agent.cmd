@echo off
rem URDMS Windows agent. First run asks for the server address and a pairing code.
rem Silent lab deployment:  run-agent.cmd --pair http://SERVER:8080 123456 --run
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"
cd /d "%~dp0"
if not exist target\urdms-agent.jar call mvn -q -B package
start "" javaw --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar target\urdms-agent.jar %*
