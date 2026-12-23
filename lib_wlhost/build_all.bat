@echo off
rem Build libwlhost.so for both OHOS arm64-v8a and x86_64.
call "%~dp0build_libwlhost.bat" all
exit /b %ERRORLEVEL%
