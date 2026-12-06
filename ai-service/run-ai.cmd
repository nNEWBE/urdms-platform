@echo off
rem JARVIS AI service. Set GEMINI_API_KEY for Gemini (voice + smart answers); without it, offline rule-based mode is used.
cd /d "%~dp0"
if not exist .venv (python -m venv .venv && .venv\Scripts\python -m pip install -r requirements.txt)
if "%URDMS_SERVER%"=="" set URDMS_SERVER=http://localhost:8080
.venv\Scripts\python -m uvicorn app.main:app --host 0.0.0.0 --port 8090
