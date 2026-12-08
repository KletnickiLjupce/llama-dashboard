@echo off
rem Terminal version of the dashboard. Edit the key below if yours is different.
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0terminal-monitor.ps1" -ApiKey mysecret123
pause
