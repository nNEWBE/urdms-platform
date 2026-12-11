@echo off
rem One-time check on a lab PC. Run from an Administrator prompt. Registers the SYSTEM install task, applies a harmless
rem exam lock (hosts, browser policies, Windows policies), verifies it, restores everything and verifies the cleanup.
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"
cd /d "%~dp0"
set JAR=target\urdms-agent.jar
if exist dist\urdms-agent.jar set JAR=dist\urdms-agent.jar
set JAVA=java
if exist dist\jre\bin\java.exe set JAVA=dist\jre\bin\java.exe
"%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -cp "%JAR%" com.urdms.agent.ExamSelfTest
