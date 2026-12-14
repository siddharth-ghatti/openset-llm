@echo off
rem install.cmd: starts install.ps1 with the arguments exactly as typed (and without asking for an execution policy change).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
exit /b %ERRORLEVEL%
