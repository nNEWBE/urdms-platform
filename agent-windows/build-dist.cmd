@echo off
rem Builds agent-windows\dist: the agent jar plus a private Java runtime.
rem The Flutter Windows build copies dist\ into the app folder as "agent", so the console .exe
rem and the agent ship together and Device mode works on a PC with no Java installed.
setlocal
cd /d "%~dp0"
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"
set JAVA_TOOL_OPTIONS=-Djdk.net.unixdomain.tmpdir=%URDMS_TMP%

if "%JAVA_HOME%"=="" for /f "delims=" %%J in ('where java') do set JAVA_HOME=%%~dpJ..
if not exist "%JAVA_HOME%\bin\jlink.exe" (
  echo Need a JDK with jlink. Set JAVA_HOME to a JDK 21+ install.
  exit /b 1
)

call "%~dp0..\.tools\apache-maven-3.9.16\bin\mvn" -q -B package || exit /b 1

rem The console app's built-in LAN server (Start a server on this PC). Same jar as the hosted server.
pushd "%~dp0..\server"
call "%~dp0..\.tools\apache-maven-3.9.16\bin\mvn" -q -B package -DskipTests || (popd & exit /b 1)
popd

if exist dist rmdir /s /q dist
mkdir dist
copy /y target\urdms-agent.jar dist\urdms-agent.jar >nul
copy /y perf-probe.cmd dist\perf-probe.cmd >nul
copy /y "%~dp0..\server\target\urdms-server.jar" dist\urdms-server.jar >nul

rem zip-0: the runtime is shipped inside an LZMA setup.exe, which compresses uncompressed modules far
rem better (18 MB vs 31 MB in the download) than modules jlink already zipped.
"%JAVA_HOME%\bin\jlink.exe" --no-header-files --no-man-pages --strip-debug --compress=zip-0 ^
  --add-modules java.base,java.desktop,java.logging,java.management,java.naming,java.net.http,java.sql,java.scripting,java.instrument,jdk.unsupported,jdk.crypto.ec,jdk.crypto.cryptoki,jdk.zipfs,java.xml,java.prefs,java.rmi,java.security.jgss,java.security.sasl,java.sql.rowset,java.transaction.xa,jdk.management,jdk.net,jdk.naming.dns,jdk.httpserver ^
  --output dist\jre || exit /b 1

echo Built dist\ (jar + jre).
