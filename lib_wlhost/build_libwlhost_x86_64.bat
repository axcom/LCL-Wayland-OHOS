@echo off
rem Build libwlhost.so for OHOS x86_64 -> build\x86_64\libwlhost.so
call "%~dp0build_libwlhost.bat" x86_64
exit /b %ERRORLEVEL%
