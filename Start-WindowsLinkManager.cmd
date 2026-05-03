@echo off
setlocal

powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\WindowsLinkManager.ps1" %*
