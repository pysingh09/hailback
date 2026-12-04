@echo off
rem Windows: lets agents run `needs-mac "<reason>"` from cmd or PowerShell (see needs-mac.ps1)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0needs-mac.ps1" %*
