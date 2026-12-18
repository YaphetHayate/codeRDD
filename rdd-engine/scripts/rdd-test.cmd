@echo off
chcp 65001 >nul
node "%~dp0rdd-test.mjs" %*
exit /b %errorlevel%
