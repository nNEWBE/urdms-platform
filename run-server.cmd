@echo off
rem URDMS Core Server. Java NIO needs a temp path without spaces for its internal pipes (Windows usernames with spaces break it).
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"
cd /d "%~dp0server"
if not exist target\urdms-server.jar call mvn -q -B package -DskipTests
java -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar target\urdms-server.jar %*
