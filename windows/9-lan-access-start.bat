@echo off
rem Open the dev sites to phones / other PCs on the same Wi-Fi (docs/windows-dev.md)
set "D=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%D%lan-access.ps1" -Action start
