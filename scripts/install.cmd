@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-rdd.ps1" -Offline "%~dp0." -Profile web
set "result=%errorlevel%"
if not "%result%"=="0" echo Installation failed. See the messages above and dsh-install-llm.md.
pause
exit /b %result%

