@echo off
rem Close LAN access again
set "D=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%D%lan-access.ps1" -Action stop
