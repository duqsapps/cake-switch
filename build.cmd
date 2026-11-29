@echo off
rem Builds installer\CakeSwitch-Setup-<version>.exe. Needs NSIS 3 (makensis on PATH or in Program Files).
setlocal
set MAKENSIS=makensis
where makensis >nul 2>&1 || set MAKENSIS="%ProgramFiles(x86)%\NSIS\makensis.exe"
%MAKENSIS% "%~dp0installer\CakeSwitch.nsi"
exit /b %ERRORLEVEL%
