@echo off
rem Measures remote-screen speed on this PC - capture rate, encoder, encode time, viewer delay -
rem without a server or a viewer. A test window animates for ~15 s; keep it visible.
rem
rem   perf-probe.cmd                 current settings
rem   perf-probe.cmd --legacy        settings before the speed work, for comparison
rem   perf-probe.cmd --hw=false      force software encoding (compare with the default)
rem   perf-probe.cmd --max=1280x720  cap the streamed resolution
rem   perf-probe.cmd --trace         print the numbers every second
rem   perf-probe.cmd --capturer      which Windows capture method libwebrtc uses
rem   perf-probe.cmd --capture-only  capture rate alone, no encoding
rem
rem See docs\remote-performance.md for how to read the result.
setlocal
cd /d "%~dp0"
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"

rem Works from the source folder (after mvn package) and from a shipped agent folder (jar + jre).
set JAR=dist\urdms-agent.jar
if exist urdms-agent.jar set JAR=urdms-agent.jar
if exist target\urdms-agent.jar set JAR=target\urdms-agent.jar
set JAVA=java
if exist dist\jre\bin\java.exe set JAVA=dist\jre\bin\java.exe
if exist jre\bin\java.exe set JAVA=jre\bin\java.exe

"%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=%URDMS_TMP% -cp "%JAR%" com.urdms.agent.PerfProbe %*
