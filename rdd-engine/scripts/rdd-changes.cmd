@echo off
chcp 65001 >nul
node "%~dp0rdd-changes.mjs" %*
exit /b %errorlevel%
