@echo off
rem Starts the GPU helper and opens the dashboard in your browser.
cd /d "%~dp0"
start "" "http://127.0.0.1:8081"
where py >nul 2>nul
if %errorlevel%==0 (
  py gpu_helper.py
) else (
  python gpu_helper.py
)
pause
