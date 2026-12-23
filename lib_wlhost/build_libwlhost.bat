@echo off
setlocal EnableExtensions
rem ============================================================
rem Build libwlhost.so (OHOS host library) from the sources in this directory.
rem
rem Usage:
rem   build_libwlhost.bat arm64    -> build\arm64-v8a\libwlhost.so
rem   build_libwlhost.bat x86_64   -> build\x86_64\libwlhost.so
rem   build_libwlhost.bat all      -> both ABIs
rem
rem Wrappers: build_libwlhost_arm64.bat, build_libwlhost_x86_64.bat, build_all.bat
rem
rem Outputs (per ABI):
rem   build\<abi>\libwlhost.so             stripped shared library
rem   build\<abi>\libwlhost.unstripped.so  same library with symbols / debug info
rem   build\<abi>\build.log                full compiler / linker log
rem   build\<abi>\obj\...                  object files and static archives
rem   build\libffi-<tag>\                  libffi headers + lib\libffi.a (built once)
rem
rem Optional environment overrides:
rem   DEVECO_HOME  DevEco Studio install dir (default F:\Huawei\DevEcoStudio)
rem   SDK_NATIVE   OHOS native SDK dir       (default %DEVECO_HOME%\sdk\default\openharmony\native)
rem   BISHENG_DIR  BiSheng toolchain dir     (default <sdk default>\hms\native\BiSheng)
rem   MSYS_BASH    bash.exe used for libffi configure
rem                (default D:\msys64\usr\bin\bash.exe, then C:\msys64, then Git bash)
rem   FORCE_FFI=1  rebuild libffi.a even if build\libffi-<tag>\lib\libffi.a exists
rem ============================================================

set "ABI_ARG=%~1"
if "%ABI_ARG%"=="" goto :usage
if /i "%ABI_ARG%"=="arm64" goto :set_arm64
if /i "%ABI_ARG%"=="arm64-v8a" goto :set_arm64
if /i "%ABI_ARG%"=="x86" goto :set_x86_64
if /i "%ABI_ARG%"=="x86_64" goto :set_x86_64
if /i "%ABI_ARG%"=="all" goto :all
goto :usage

:usage
echo Usage: %~nx0 arm64 ^| x86_64 ^| all
exit /b 2

:all
call "%~f0" arm64
if errorlevel 1 exit /b 1
call "%~f0" x86_64
if errorlevel 1 exit /b 1
echo [libwlhost] ALL DONE
exit /b 0

:set_arm64
set "ABI=arm64-v8a"
set "FFI_TAG=aarch64"
set "TRIPLE=aarch64-linux-ohos"
set "FFI_SH=configure_libffi_aarch64.sh"
set "FFI_ARCH=aarch64"
goto :build

:set_x86_64
set "ABI=x86_64"
set "FFI_TAG=x86_64"
set "TRIPLE=x86_64-linux-ohos"
set "FFI_SH=configure_libffi_x86_64.sh"
set "FFI_ARCH=x86"
goto :build

:build
set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"

if not defined DEVECO_HOME set "DEVECO_HOME=F:\Huawei\DevEcoStudio"
if not defined SDK_NATIVE set "SDK_NATIVE=%DEVECO_HOME%\sdk\default\openharmony\native"
for %%I in ("%SDK_NATIVE%\..\..") do set "SDK_DEFAULT=%%~fI"
if not defined BISHENG_DIR set "BISHENG_DIR=%SDK_DEFAULT%\hms\native\BiSheng"
set "SDK_NATIVE_F=%SDK_NATIVE:\=/%"

set "CLANG=%BISHENG_DIR%\bin\clang.exe"
set "CLANGXX=%BISHENG_DIR%\bin\clang++.exe"
set "AR_BIN=%BISHENG_DIR%\bin\llvm-ar.exe"
set "RANLIB_BIN=%BISHENG_DIR%\bin\llvm-ranlib.exe"
set "FFI_CLANG=%SDK_NATIVE%\llvm\bin\clang.exe"
set "FFI_AR=%SDK_NATIVE%\llvm\bin\llvm-ar.exe"
set "READELF=%SDK_NATIVE%\llvm\bin\llvm-readelf.exe"
set "NM=%SDK_NATIVE%\llvm\bin\llvm-nm.exe"
set "STRIP=%SDK_NATIVE%\llvm\bin\llvm-strip.exe"

set "BUILD_ROOT=%ROOT%\build"
set "OUT_DIR=%BUILD_ROOT%\%ABI%"
set "OBJ_DIR=%OUT_DIR%\obj"
set "WAYLAND_OBJ=%OBJ_DIR%\wayland_server"
set "WLHOST_OBJ=%OBJ_DIR%\wlhost"
set "FONT_OBJ=%OBJ_DIR%\lclfont_shim"
set "FFI_BUILD=%BUILD_ROOT%\libffi-%FFI_TAG%"
set "FFI_OBJ=%FFI_BUILD%\obj"
set "FFI_SRC=%ROOT%\third_party\libffi"
set "WAYLAND_SRC=%ROOT%\third_party\wayland"
set "LOG=%OUT_DIR%\build.log"

rem ---- sanity checks -------------------------------------------------------
if not exist "%CLANG%" goto :err_clang
if not exist "%CLANGXX%" goto :err_clang
if not exist "%AR_BIN%" goto :err_clang
if not exist "%FFI_CLANG%" goto :err_clang
if not exist "%FFI_AR%" goto :err_clang
if not exist "%READELF%" goto :err_clang

if not exist "%ROOT%\napi_init.cpp" goto :err_sources
if not exist "%ROOT%\lclfontshim.cpp" goto :err_sources
if not exist "%ROOT%\wayland\wayland_server.cpp" goto :err_sources
if not exist "%ROOT%\wayland\include\wayland-protocol.c" goto :err_sources
if not exist "%WAYLAND_SRC%\src\connection.c" goto :err_sources
if not exist "%FFI_SRC%\configure" goto :err_sources
if not exist "%ROOT%\%FFI_SH%" goto :err_sources

if not exist "%OUT_DIR%" mkdir "%OUT_DIR%"
if not exist "%OBJ_DIR%" mkdir "%OBJ_DIR%"

echo ==== libwlhost build %ABI% ==== > "%LOG%"
echo [libwlhost][%ABI%] building libwlhost.so for %TRIPLE%
echo [libwlhost][%ABI%] log: %LOG%

rem ---- 1. libffi.a (static, per architecture) ------------------------------
if /i "%FORCE_FFI%"=="1" goto :ffi_do
if not exist "%FFI_BUILD%\lib\libffi.a" goto :ffi_do
if not exist "%FFI_BUILD%\include\ffi.h" goto :ffi_do
if not exist "%FFI_BUILD%\include\ffitarget.h" goto :ffi_do
echo [libwlhost][%ABI%] libffi.a already built: %FFI_BUILD%\lib\libffi.a
goto :ffi_done

:ffi_do
echo [libwlhost][%ABI%] building libffi.a ...
echo.>>"%LOG%"
echo ==== libffi (%FFI_TAG%) ====>>"%LOG%"
set "BASH_EXE="
if defined MSYS_BASH if exist "%MSYS_BASH%" set "BASH_EXE=%MSYS_BASH%"
if not defined BASH_EXE if exist "D:\msys64\usr\bin\bash.exe" set "BASH_EXE=D:\msys64\usr\bin\bash.exe"
if not defined BASH_EXE if exist "C:\msys64\usr\bin\bash.exe" set "BASH_EXE=C:\msys64\usr\bin\bash.exe"
if not defined BASH_EXE if exist "C:\Program Files\Git\bin\bash.exe" set "BASH_EXE=C:\Program Files\Git\bin\bash.exe"
if not defined BASH_EXE if exist "C:\Program Files\Git\usr\bin\bash.exe" set "BASH_EXE=C:\Program Files\Git\usr\bin\bash.exe"
if not defined BASH_EXE goto :err_bash

"%BASH_EXE%" "%ROOT%\%FFI_SH%" "%SDK_NATIVE_F%" >> "%LOG%" 2>&1
if errorlevel 1 goto :err_ffi_configure

if not exist "%FFI_BUILD%\fficonfig.h" (
  for /d %%D in ("%FFI_BUILD%\conf*") do (
    if exist "%%~fD\config.h" copy /y "%%~fD\config.h" "%FFI_BUILD%\fficonfig.h" >nul
  )
)
if not exist "%FFI_BUILD%\fficonfig.h" goto :err_ffi_configure
if not exist "%FFI_BUILD%\include\ffi.h" goto :err_ffi_configure
if not exist "%FFI_BUILD%\include\ffitarget.h" goto :err_ffi_configure
if not exist "%FFI_OBJ%" mkdir "%FFI_OBJ%"
if not exist "%FFI_BUILD%\lib" mkdir "%FFI_BUILD%\lib"

set "FFI_CFLAGS=--target=%TRIPLE% --sysroot=%SDK_NATIVE%\sysroot -fPIC -O2 -fexceptions -DHAVE_CONFIG_H -I%FFI_BUILD% -I%FFI_BUILD%\include -I%FFI_SRC%\include -I%FFI_SRC%\src -I%FFI_SRC%\src\%FFI_ARCH%"
for %%S in (prep_cif.c types.c raw_api.c java_raw_api.c closures.c tramp.c) do (
  "%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\%%S" -o "%FFI_OBJ%\%%~nS.o" >> "%LOG%" 2>&1
  if errorlevel 1 (
    echo [libwlhost][ERROR] libffi compile failed: %%S
    goto :err_show_log
  )
)
if /i "%ABI%"=="arm64-v8a" goto :ffi_arm64
"%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\x86\ffi64.c" -o "%FFI_OBJ%\ffi64.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] libffi compile failed: x86\ffi64.c
  goto :err_show_log
)
"%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\x86\unix64.S" -o "%FFI_OBJ%\unix64.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] libffi compile failed: x86\unix64.S
  goto :err_show_log
)
"%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\x86\ffiw64.c" -o "%FFI_OBJ%\ffiw64.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] libffi compile failed: x86\ffiw64.c
  goto :err_show_log
)
"%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\x86\win64.S" -o "%FFI_OBJ%\win64.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] libffi compile failed: x86\win64.S
  goto :err_show_log
)
set "FFI_OBJS=prep_cif.o types.o raw_api.o java_raw_api.o closures.o tramp.o ffi64.o unix64.o ffiw64.o win64.o"
goto :ffi_archive

:ffi_arm64
"%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\aarch64\ffi.c" -o "%FFI_OBJ%\ffi.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] libffi compile failed: aarch64\ffi.c
  goto :err_show_log
)
"%FFI_CLANG%" %FFI_CFLAGS% -c "%FFI_SRC%\src\aarch64\sysv.S" -o "%FFI_OBJ%\sysv.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] libffi compile failed: aarch64\sysv.S
  goto :err_show_log
)
set "FFI_OBJS=prep_cif.o types.o raw_api.o java_raw_api.o closures.o tramp.o ffi.o sysv.o"

:ffi_archive
if exist "%FFI_BUILD%\lib\libffi.a" del /q "%FFI_BUILD%\lib\libffi.a"
pushd "%FFI_OBJ%"
"%FFI_AR%" rcs "%FFI_BUILD%\lib\libffi.a" %FFI_OBJS% >> "%LOG%" 2>&1
set "FFI_RC=%ERRORLEVEL%"
popd
if not "%FFI_RC%"=="0" (
  echo [libwlhost][ERROR] libffi archive failed
  goto :err_show_log
)
echo [libwlhost][%ABI%] libffi.a done
:ffi_done

rem ---- 2. wayland_server static archive ------------------------------------
echo [libwlhost][%ABI%] compiling wayland_server ...
echo.>>"%LOG%"
echo ==== wayland_server (%ABI%) ====>>"%LOG%"
if not exist "%WAYLAND_OBJ%" mkdir "%WAYLAND_OBJ%"

set "TARGET_FLAGS=--target=%TRIPLE% --gcc-toolchain=%BISHENG_DIR% --sysroot=%SDK_NATIVE%\sysroot"
set "LANG_FLAGS=-fdata-sections -ffunction-sections -funwind-tables -fstack-protector-strong -no-canonical-prefixes -fno-addrsig -Wa,--noexecstack -Wformat -Werror=format-security -D__MUSL__ -O0 -g -fno-limit-debug-info"
set "INCLUDES=-I%SDK_DEFAULT%\hms\native\sysroot\usr\include -I%ROOT% -I%ROOT%\wayland -I%ROOT%\wayland\include -I%WAYLAND_SRC% -I%WAYLAND_SRC%\src -I%FFI_BUILD%\include"
set "C_FLAGS=%TARGET_FLAGS% %INCLUDES% %LANG_FLAGS% -std=gnu99 -fPIC -Wall -Wextra -Wno-unused-parameter"

"%CLANG%" %C_FLAGS% -c "%ROOT%\wayland\include\wayland-protocol.c" -o "%WAYLAND_OBJ%\wayland-protocol.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] compile failed: wayland\include\wayland-protocol.c
  goto :err_show_log
)
for %%S in (connection.c event-loop.c wayland-os.c wayland-server.c wayland-shm.c wayland-util.c) do (
  "%CLANG%" %C_FLAGS% -c "%WAYLAND_SRC%\src\%%S" -o "%WAYLAND_OBJ%\%%~nS.o" >> "%LOG%" 2>&1
  if errorlevel 1 (
    echo [libwlhost][ERROR] compile failed: third_party\wayland\src\%%S
    goto :err_show_log
  )
)

if exist "%WAYLAND_OBJ%\libwayland_server.a" del /q "%WAYLAND_OBJ%\libwayland_server.a"
"%AR_BIN%" rcs "%WAYLAND_OBJ%\libwayland_server.a" "%WAYLAND_OBJ%\wayland-protocol.o" "%WAYLAND_OBJ%\connection.o" "%WAYLAND_OBJ%\event-loop.o" "%WAYLAND_OBJ%\wayland-os.o" "%WAYLAND_OBJ%\wayland-server.o" "%WAYLAND_OBJ%\wayland-shm.o" "%WAYLAND_OBJ%\wayland-util.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] archive failed: libwayland_server.a
  goto :err_show_log
)
"%RANLIB_BIN%" "%WAYLAND_OBJ%\libwayland_server.a" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] ranlib failed: libwayland_server.a
  goto :err_show_log
)

rem ---- 3. wlhost objects + lclfont_shim static archive ---------------------
echo [libwlhost][%ABI%] compiling wlhost ...
echo.>>"%LOG%"
echo ==== wlhost (%ABI%) ====>>"%LOG%"
if not exist "%WLHOST_OBJ%" mkdir "%WLHOST_OBJ%"
if not exist "%FONT_OBJ%" mkdir "%FONT_OBJ%"

set "WLHOST_DEFINES=-Dwlhost_EXPORTS"
set "CXX_FLAGS=%TARGET_FLAGS% %INCLUDES% %LANG_FLAGS% -std=gnu++17 -fPIC -Wall -Wextra -Wno-unused-parameter %WLHOST_DEFINES%"
set "WC_FLAGS=%TARGET_FLAGS% %INCLUDES% %LANG_FLAGS% -std=gnu99 -fPIC -Wall -Wextra -Wno-unused-parameter %WLHOST_DEFINES%"

"%CLANGXX%" %CXX_FLAGS% -c "%ROOT%\napi_init.cpp" -o "%WLHOST_OBJ%\napi_init.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] compile failed: napi_init.cpp
  goto :err_show_log
)
for %%S in (wayland_server.cpp xdg_shell.cpp data_device.cpp shm_renderer.cpp egl_presenter.cpp text_input.cpp) do (
  "%CLANGXX%" %CXX_FLAGS% -c "%ROOT%\wayland\%%S" -o "%WLHOST_OBJ%\%%~nS.o" >> "%LOG%" 2>&1
  if errorlevel 1 (
    echo [libwlhost][ERROR] compile failed: wayland\%%S
    goto :err_show_log
  )
)
"%CLANG%" %WC_FLAGS% -c "%ROOT%\wayland\include\xdg-shell-protocol.c" -o "%WLHOST_OBJ%\xdg-shell-protocol.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] compile failed: wayland\include\xdg-shell-protocol.c
  goto :err_show_log
)
"%CLANG%" %WC_FLAGS% -c "%ROOT%\wayland\include\text-input-unstable-v3-protocol.c" -o "%WLHOST_OBJ%\text-input-unstable-v3-protocol.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] compile failed: wayland\include\text-input-unstable-v3-protocol.c
  goto :err_show_log
)

set "FONT_FLAGS=%TARGET_FLAGS% %INCLUDES% %LANG_FLAGS% -std=gnu++17 -fPIC"
"%CLANGXX%" %FONT_FLAGS% -c "%ROOT%\lclfontshim.cpp" -o "%FONT_OBJ%\lclfontshim.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] compile failed: lclfontshim.cpp
  goto :err_show_log
)
if exist "%FONT_OBJ%\liblclfont_shim.a" del /q "%FONT_OBJ%\liblclfont_shim.a"
"%AR_BIN%" rcs "%FONT_OBJ%\liblclfont_shim.a" "%FONT_OBJ%\lclfontshim.o" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] archive failed: liblclfont_shim.a
  goto :err_show_log
)
"%RANLIB_BIN%" "%FONT_OBJ%\liblclfont_shim.a" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] ranlib failed: liblclfont_shim.a
  goto :err_show_log
)

rem ---- 4. link libwlhost.so ------------------------------------------------
echo [libwlhost][%ABI%] linking libwlhost.so ...
echo.>>"%LOG%"
echo ==== link libwlhost.so (%ABI%) ====>>"%LOG%"
set "LINK_XFLAGS=--rtlib=compiler-rt -fuse-ld=lld -Wl,--build-id=sha1 -Wl,--warn-shared-textrel -Wl,--fatal-warnings -lunwind -Wl,--no-undefined -Qunused-arguments -Wl,-z,noexecstack -Wl,--exclude-libs,ALL"

if exist "%OUT_DIR%\libwlhost.so" del /q "%OUT_DIR%\libwlhost.so"
if exist "%OUT_DIR%\libwlhost.unstripped.so" del /q "%OUT_DIR%\libwlhost.unstripped.so"

"%CLANGXX%" %TARGET_FLAGS% -fPIC %LANG_FLAGS% %LINK_XFLAGS% -shared -Wl,-soname,libwlhost.so -o "%OUT_DIR%\libwlhost.so" ^
 "%WLHOST_OBJ%\napi_init.o" "%WLHOST_OBJ%\wayland_server.o" "%WLHOST_OBJ%\xdg_shell.o" "%WLHOST_OBJ%\data_device.o" "%WLHOST_OBJ%\shm_renderer.o" "%WLHOST_OBJ%\egl_presenter.o" "%WLHOST_OBJ%\text_input.o" "%WLHOST_OBJ%\xdg-shell-protocol.o" "%WLHOST_OBJ%\text-input-unstable-v3-protocol.o" ^
 -lace_napi.z -lnative_window -lhilog_ndk.z -lEGL -lGLESv3 -lpasteboard -ludmf -lohenvironment -ldl -lpthread -lm ^
 "%WAYLAND_OBJ%\libwayland_server.a" "%FFI_BUILD%\lib\libffi.a" "%FONT_OBJ%\liblclfont_shim.a" ^
 -lnative_drawing -lm >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [libwlhost][ERROR] link failed: libwlhost.so
  goto :err_show_log
)
if not exist "%OUT_DIR%\libwlhost.so" (
  echo [libwlhost][ERROR] libwlhost.so was not produced
  exit /b 1
)

copy /y "%OUT_DIR%\libwlhost.so" "%OUT_DIR%\libwlhost.unstripped.so" >nul
if errorlevel 1 (
  echo [libwlhost][ERROR] failed to copy libwlhost.unstripped.so
  exit /b 1
)
if exist "%STRIP%" (
  "%STRIP%" --strip-all "%OUT_DIR%\libwlhost.so" >> "%LOG%" 2>&1
  if errorlevel 1 (
    echo [libwlhost][ERROR] llvm-strip failed: libwlhost.so
    goto :err_show_log
  )
) else (
  echo [libwlhost][WARN] llvm-strip not found, libwlhost.so stays unstripped: %STRIP%
)

rem ---- 5. report -----------------------------------------------------------
echo.
echo [libwlhost][%ABI%] output:
echo   %OUT_DIR%\libwlhost.so              [stripped]
echo   %OUT_DIR%\libwlhost.unstripped.so   [with symbols / debug info]
echo [libwlhost][%ABI%] ELF check:
"%READELF%" -h "%OUT_DIR%\libwlhost.so" | findstr "Class: Machine: Type:"
echo [libwlhost][%ABI%] dynamic dependencies:
"%READELF%" -d "%OUT_DIR%\libwlhost.so" | findstr "SONAME NEEDED"
echo [libwlhost][%ABI%] exported bridge / NAPI symbols:
"%NM%" -D --defined-only "%OUT_DIR%\libwlhost.so" | findstr "lcl_bridge_init RegisterWlhostModule"
echo [libwlhost][%ABI%] build log: %LOG%
echo [libwlhost][%ABI%] done.
exit /b 0

rem ---- error labels --------------------------------------------------------
:err_clang
echo [libwlhost][ERROR] BiSheng / llvm toolchain not found under:
echo   %BISHENG_DIR%
echo   %SDK_NATIVE%\llvm
echo Set DEVECO_HOME, SDK_NATIVE or BISHENG_DIR to your DevEco Studio paths.
exit /b 1

:err_sources
echo [libwlhost][ERROR] missing source files under %ROOT%
echo Expected napi_init.cpp, lclfontshim.cpp, wayland\, third_party\wayland\, third_party\libffi\,
echo and %FFI_SH% in this directory.
exit /b 1

:err_bash
echo [libwlhost][ERROR] bash not found to run libffi configure.
echo Install MSYS2 (default D:\msys64\usr\bin\bash.exe) or Git bash, or set MSYS_BASH=path\to\bash.exe.
exit /b 1

:err_ffi_configure
echo [libwlhost][ERROR] libffi configure failed. Log: %LOG%
type "%LOG%"
exit /b 1

:err_show_log
echo [libwlhost][ERROR] build failed. Log: %LOG%
type "%LOG%"
exit /b 1
