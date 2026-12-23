@echo off
rem Build libwlhost.so for OHOS arm64-v8a -> build\arm64-v8a\libwlhost.so
call "%~dp0build_libwlhost.bat" arm64
exit /b %ERRORLEVEL%
