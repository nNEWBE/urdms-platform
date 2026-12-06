@echo off
rem Registers the agent to start at every user logon with highest privileges (needed for winget installs).
rem Run this from an elevated (Administrator) prompt on each lab PC after pairing.
set URDMS_TMP=%ProgramData%\URDMS\tmp
if not exist "%URDMS_TMP%" mkdir "%URDMS_TMP%"
schtasks /Create /F /TN "URDMS Agent" /SC ONLOGON /RL HIGHEST /TR "javaw --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=%URDMS_TMP% -jar \"%~dp0target\urdms-agent.jar\""
echo Done. The agent will start at the next logon (or run run-agent.cmd now).
