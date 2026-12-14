@echo off
rem serve.cmd: starts serve.ps1 with the arguments exactly as typed (and without asking for an execution policy change).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0serve.ps1" %*
exit /b %ERRORLEVEL%
