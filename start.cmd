@echo off
rem start.cmd: starts start.ps1 with the arguments exactly as typed (and without asking for an execution policy change).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1" %*
exit /b %ERRORLEVEL%
