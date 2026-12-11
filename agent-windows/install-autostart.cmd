@echo off
rem Makes the agent start at every user's logon (in that user's desktop, with their highest rights,
rem which winget installs need). Run from an elevated (Administrator) prompt on each lab PC after
rem pairing. The agent keeps this up to date itself; pass "off" to remove it.
rem Agents updated from the console register this on their own; without admin rights they fall back
rem to the current user's Run key.
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"
cd /d "%~dp0"
set JAR=target\urdms-agent.jar
if exist dist\urdms-agent.jar set JAR=dist\urdms-agent.jar
set JAVA=java
if exist dist\jre\bin\java.exe set JAVA=dist\jre\bin\java.exe
set MODE=on
if /i "%~1"=="off" set MODE=off
"%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar "%JAR%" --autostart %MODE%
rem Unattended installs and exam mode: register the SYSTEM-level helper task (needs this Administrator prompt, once per PC).
if /i "%MODE%"=="on" "%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar "%JAR%" --elevation on
if /i "%MODE%"=="on" "%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar "%JAR%" --watchdog on
if /i "%MODE%"=="off" "%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar "%JAR%" --watchdog off
if /i "%MODE%"=="off" "%JAVA%" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%URDMS_TMP%" -jar "%JAR%" --elevation off
rem Windows Firewall: allow this Java inbound (all profiles), so remote sessions never show the "Allow access"
rem pop-up. Removes a saved Block rule (from a cancelled prompt) for the same program first. The agent also does this
rem itself whenever it starts elevated.
if /i "%MODE%"=="on" (
  for %%F in (java.exe javaw.exe) do if exist "%~dp0dist\jre\bin\%%F" (
    netsh advfirewall firewall delete rule name=all program="%~dp0dist\jre\bin\%%F" >nul
    netsh advfirewall firewall add rule name="URDMS Agent" dir=in action=allow program="%~dp0dist\jre\bin\%%F" enable=yes profile=any >nul
  )
)
