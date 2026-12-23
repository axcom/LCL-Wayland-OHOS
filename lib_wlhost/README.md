# lib_wlhost — OHOS 宿主库 `libwlhost.so` 源码与构建说明

`libwlhost.so` 是 `LCL-Wayland-OHOS` 框架的 OHOS 宿主原生库：对 HAP 侧提供 NAPI 模块 `wlhost`（24 个导出），对 Pascal 侧提供反向桥 `lcl_bridge_init`（ABI v6）与独立 C 导出 `wlhost_print_submit`（打印提交转发），以及 ABI v6 槽位实现 `HostShowFilePicker` / `HostFileIo`（系统文件选择器 / 文件 I/O 桥）。它内部包含：

- 嵌入式 Wayland compositor（`libwayland-server` 源码 + `libffi` 静态并入）：`wl_compositor`、`wl_shm`、`wl_output`、`wl_seat`、`xdg_wm_base`、`zwp_text_input_manager_v3`、`wl_data_device_manager`；
- 每个 Wayland 窗口一个 `OH_NativeWindow` + 渲染器（默认 `EglPresenter`，失败或 `LCL_WL_RENDERER=shm` 时回退 CPU `ShmRenderer`）；
- Pascal 应用库加载线程 `PascalThreadMain`：`dlopen("lib<APP_LIB_NAME>.so")` → 优先 `RunMain(argc, argv)`，回退无参 `MainProc()`；
- 窗口、输入、IME 路由，系统状态 / Want 事件 FIFO，`APP_ARGS` 分词与 `%want.<field>%` 宏展开，沙箱目录（`HOME` / `cwd`），剪贴板（系统 pasteboard 回退）；
- 打印桥：`wlhost_print_submit(json)` 经窗口事件 TSFN 把 Pascal 打印请求发给 ArkTS `PrintBridge`；NAPI `printResult(jobId, state, ok, error)` 把打印结果做成 `kind:"print"` 信封推回系统事件队列（不占 `seq`/`rev`，队列淘汰时保护 `want` 与 `print`）；
- 文件选择器 / 文件流桥：host 表 `show_file_picker` → `HostShowFilePicker`（`HostCommand{type=4}` 经宿主命令 TSFN → ArkTS `FilePicker.ets`）→ NAPI `notifyFilePickerResult` 把 `{"uris":[...],"code":N}` 做成 `kind:"picker"` 信封入队（队列淘汰时保护 `picker`）；host 表 `file_io` → `HostFileIo`（`HostCommand{type=5}` → ArkTS `FileIo.ets`，调用线程阻塞等待 `notifyFileIoResult`，单次 ≤1 MiB、30 s 超时）；
- 字体 / 排版桥 `lclfontshim`（`native_drawing`），经宿主函数表交给 Pascal 侧。

本目录是**独立可构建副本**：C++ 宿主源码、`third_party/wayland`、`third_party/libffi` 源码和批处理构建脚本都在这里，不依赖 hvigor / CMake；按后文命令即可产出两个 ABI 的 `libwlhost.so`。

---

## 1. 目录结构

```text
lib_wlhost/
├── README.md                        本文件
├── build_all.bat                    一键编译 arm64-v8a + x86_64
├── build_libwlhost_arm64.bat        只编译 arm64-v8a
├── build_libwlhost_x86_64.bat       只编译 x86_64
├── build_libwlhost.bat              核心脚本（参数：arm64 | x86_64 | all）
├── configure_libffi_aarch64.sh      libffi configure 辅助脚本（MSYS2 / Git bash 下运行）
├── configure_libffi_x86_64.sh       libffi configure 辅助脚本（MSYS2 / Git bash 下运行）
├── napi_init.cpp                    NAPI 导出 + PascalThreadMain + 系统状态 FIFO + APP_ARGS + 剪贴板 + 打印桥（wlhost_print_submit / printResult）+ 文件选择器 / 文件 I/O 桥（HostShowFilePicker / HostFileIo / setHostCommandCallback / notifyFilePickerResult / notifyFileIoResult）+ lcl_bridge_init 实现
├── lcl_bridge.h                     反向桥 C-ABI v6 结构定义（WlClientApi / WlHostApi / WlWindowMetrics）与 static_assert
├── lclfontshim.cpp / lclfontshim.h  基于 OHOS native_drawing 的文本测量 / 段落排版 / 渲染桥（编译为 liblclfont_shim.a）
├── wayland/                         宿主侧 C++ compositor 源码（静态并入 libwlhost.so）
│   ├── wayland_server.cpp / .h      嵌入式 Wayland compositor：display、窗口表、输入、事件、bridge 服务
│   ├── xdg_shell.cpp                xdg_wm_base / xdg_surface / xdg_toplevel / xdg_popup / positioner
│   ├── data_device.cpp              wl_data_device_manager（Wayland 剪贴板 / selection）
│   ├── text_input.cpp               zwp_text_input_manager_v3 服务端（IME）
│   ├── shm_renderer.cpp / .h        CPU 呈现器（OH_NativeWindow 请求缓冲 + 拷贝 + FlushBuffer）
│   ├── egl_presenter.cpp / .h       EGL/GLES3 呈现器（wl_shm 帧上传 GL 纹理后经 EGLSurface 上屏）
│   ├── window_renderer.h            呈现器公共接口
│   ├── profile_util.h               计时工具
│   └── include/                     生成的协议源码与头文件
│       ├── wayland-protocol.c、wayland-server-protocol*.h、wayland-server-core.h、wayland-util.h、wayland-version.h …
│       ├── xdg-shell-protocol.c、xdg-shell-server-protocol.h
│       └── text-input-unstable-v3-protocol.c、text-input-unstable-v3-server-protocol.h
├── third_party/
│   ├── wayland/                     上游 wayland 源码树（使用 src/ 与 config.h）
│   └── libffi/                      libffi 3.4.6 源码（Wayland connection.c 的 closure 分发需要）
└── build/                           执行构建脚本后生成（见 §3）
```

---

## 2. 环境要求

| 组件 | 要求 / 已验证版本 | 说明 |
|---|---|---|
| 操作系统 | Windows 10/11 x64 | 批处理基于 cmd.exe |
| DevEco Studio / HarmonyOS SDK | HarmonyOS 6.1+（API 24+）；验证环境 DevEco Studio，`sdk\default\openharmony\native`（sysroot + llvm）+ `sdk\default\hms\native\BiSheng` | 默认 `DEVECO_HOME=F:\Huawei\DevEcoStudio`；文中的 `SDK_NATIVE` 指 `<DEVECO_HOME>\sdk\default\openharmony\native` |
| BiSheng 工具链 | `hms\native\BiSheng\bin\clang.exe` / `clang++.exe` / `llvm-ar.exe` / `llvm-ranlib.exe`（clang 15.0.4） | 编译 / 链接 wlhost、wayland_server、lclfontshim；与源工程 hvigor/CMake（`nativeCompiler: BiSheng`）一致 |
| SDK LLVM 工具 | `openharmony\native\llvm\bin\{clang.exe, llvm-ar.exe, llvm-readelf.exe, llvm-nm.exe, llvm-strip.exe}` | 编译 libffi，以及产物检查 / strip |
| MSYS2 或 Git bash | 默认依次查找 `D:\msys64\usr\bin\bash.exe`、`C:\msys64\usr\bin\bash.exe`、`C:\Program Files\Git\bin\bash.exe`、`C:\Program Files\Git\usr\bin\bash.exe` | **仅用于运行 libffi 的 `configure`**（生成 `fficonfig.h` / `include/ffi.h` / `include/ffitarget.h`）；不需要 make |

可通过环境变量覆盖路径：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `DEVECO_HOME` | `F:\Huawei\DevEcoStudio` | DevEco Studio 安装目录 |
| `SDK_NATIVE` | `%DEVECO_HOME%\sdk\default\openharmony\native` | OpenHarmony native SDK（sysroot、llvm） |
| `BISHENG_DIR` | `<SDK_NATIVE>\..\..\hms\native\BiSheng` | BiSheng 工具链目录 |
| `MSYS_BASH` | 自动查找（见上表） | libffi configure 使用的 `bash.exe` |
| `FORCE_FFI=1` | 未设置 | 即使 `build\libffi-<tag>\lib\libffi.a` 已存在也重新运行 libffi configure 并重编 libffi |

---

## 3. 构建

在任意目录执行（脚本按自身位置定位源码，不依赖当前目录）：

```bat
rem 两个 ABI 一起构建
F:\LCL-Wayland-OHOS\lib_wlhost\build_all.bat

rem 只构建其中一个
F:\LCL-Wayland-OHOS\lib_wlhost\build_libwlhost_arm64.bat
F:\LCL-Wayland-OHOS\lib_wlhost\build_libwlhost_x86_64.bat

rem 或直接调用核心脚本
F:\LCL-Wayland-OHOS\lib_wlhost\build_libwlhost.bat arm64
F:\LCL-Wayland-OHOS\lib_wlhost\build_libwlhost.bat x86_64
F:\LCL-Wayland-OHOS\lib_wlhost\build_libwlhost.bat all
```

强制重建 libffi：

```bat
set FORCE_FFI=1
F:\LCL-Wayland-OHOS\lib_wlhost\build_all.bat
```

成功时退出码为 0，末尾会打印产物路径、ELF 类型、`SONAME` / `NEEDED` 与导出符号检查结果；失败时退出码非 0，并自动 `type` 出 `build\<abi>\build.log` 方便定位。

### 3.1 输出（`build` 子目录）

| 路径 | 说明 | 实测大小 |
|---|---|---|
| `build\arm64-v8a\libwlhost.so` | arm64 最终库（`llvm-strip --strip-all`，与发布包预编译库同形态） | 1,125,664 字节 |
| `build\arm64-v8a\libwlhost.unstripped.so` | arm64 未 strip 版本（带符号 / 调试信息，便于排查） | 5,159,080 字节 |
| `build\arm64-v8a\build.log` | arm64 编译 / 链接完整日志 | — |
| `build\x86_64\libwlhost.so` | x86_64 最终库（已 strip） | 1,086,216 字节 |
| `build\x86_64\libwlhost.unstripped.so` | x86_64 未 strip 版本 | 4,915,704 字节 |
| `build\x86_64\build.log` | x86_64 编译 / 链接完整日志 | — |
| `build\libffi-aarch64\lib\libffi.a` | arm64 静态 libffi（`include\` 下为生成的 `ffi.h` / `ffitarget.h`，根目录有 `fficonfig.h`） | 107,080 字节 |
| `build\libffi-x86_64\lib\libffi.a` | x86_64 静态 libffi | 78,238 字节 |
| `build\<abi>\obj\wayland_server\` | `libwayland_server.a` 与目标文件 | — |
| `build\<abi>\obj\wlhost\` | `napi_init.o`、`wayland\*.o`、协议 `.o` | — |
| `build\<abi>\obj\lclfont_shim\` | `liblclfont_shim.a` 与 `lclfontshim.o` | — |

`libffi.a` 每个 ABI 只构建一次，后续重跑脚本会自动复用；`wlhost` 相关目标每次都会重新编译。

### 3.2 构建流程（脚本做了什么）

1. **libffi.a**
   - 通过 MSYS2 / Git bash 运行 `configure_libffi_<arch>.sh <SDK_NATIVE>`：在 `build\libffi-<tag>\` 下以 `--host=aarch64-linux-gnu`（x86_64 为 `--host=x86_64-linux-gnu`）、`--build=x86_64-pc-msys`、`--disable-shared --enable-static --disable-docs --disable-dependency-tracking` 运行 libffi `configure`，编译器为 `SDK_NATIVE\llvm\bin\clang.exe --target=<triple> --sysroot=<SDK_NATIVE>\sysroot`。
   - 生成 `fficonfig.h`、`include\ffi.h`、`include\ffitarget.h` 后，直接用 SDK LLVM clang 编译 libffi 源文件（`-fPIC -O2 -fexceptions -DHAVE_CONFIG_H`），再用 `llvm-ar rcs` 打包：
     - 公共：`src\{prep_cif,types,raw_api,java_raw_api,closures,tramp}.c`
     - arm64：`src\aarch64\ffi.c`、`src\aarch64\sysv.S`
     - x86_64：`src\x86\{ffi64.c,unix64.S,ffiw64.c,win64.S}`
2. **`libwayland_server.a`**（BiSheng `clang.exe`，C99，`-O0 -g -fno-limit-debug-info`，`-D__MUSL__ -fPIC -Wall -Wextra -Wno-unused-parameter`，其余 `-fdata-sections -ffunction-sections -funwind-tables -fstack-protector-strong -fno-addrsig -Wa,--noexecstack -Wformat -Werror=format-security` 与 hvigor/CMake 构建一致）：
   - `wayland\include\wayland-protocol.c`
   - `third_party\wayland\src\{connection,event-loop,wayland-os,wayland-server,wayland-shm,wayland-util}.c`
3. **wlhost 目标文件**（`-Dwlhost_EXPORTS`，`-std=gnu++17` / `-std=gnu99`，`-Wall -Wextra -Wno-unused-parameter`）：
   - C++：`napi_init.cpp`、`wayland\{wayland_server,xdg_shell,data_device,shm_renderer,egl_presenter,text_input}.cpp`
   - C：`wayland\include\xdg-shell-protocol.c`、`wayland\include\text-input-unstable-v3-protocol.c`
   - **`liblclfont_shim.a`**：`lclfontshim.cpp`（`-std=gnu++17 -fPIC`）
4. **链接 `libwlhost.so`**（BiSheng `clang++.exe`，`--target=<triple> --gcc-toolchain=<BISHENG_DIR> --sysroot=<SDK_NATIVE>\sysroot -fPIC`）：
   - `--rtlib=compiler-rt -fuse-ld=lld -Wl,--build-id=sha1 -Wl,--warn-shared-textrel -Wl,--fatal-warnings -lunwind -Wl,--no-undefined -Qunused-arguments -Wl,-z,noexecstack -Wl,--exclude-libs,ALL -shared -Wl,-soname,libwlhost.so`
   - 库顺序：`-lace_napi.z -lnative_window -lhilog_ndk.z -lEGL -lGLESv3 -lpasteboard -ludmf -lohenvironment -ldl -lpthread -lm`、`libwayland_server.a`、`libffi.a`、`liblclfont_shim.a`、`-lnative_drawing -lm`
5. **后处理与报告**：把链接结果另存为 `libwlhost.unstripped.so`，对 `libwlhost.so` 执行 `llvm-strip --strip-all`，再用 `llvm-readelf` / `llvm-nm` 打印 ELF 类型、`SONAME` / `NEEDED` 及 `lcl_bridge_init` / `RegisterWlhostModule` 导出。

> 当前脚本与源工程 hvigor/CMake 的 **Debug** 构建参数一致（`-O0 -g -fno-limit-debug-info`）。如果确实需要优化版，可自行把 `build_libwlhost.bat` 中 `LANG_FLAGS` 的 `-O0 -g -fno-limit-debug-info` 改为 `-O2` 并重新验证（strip 后代码段会不同，请自行确认运行表现）。

---

## 4. 验证产物

```powershell
$sdk = "$env:DEVECO_HOME\sdk\default\openharmony\native\llvm\bin"   # 或直接写 F:\Huawei\DevEcoStudio\...
& "$sdk\llvm-readelf.exe" -h build\arm64-v8a\libwlhost.so | Select-String 'Class:|Machine:|Type:'
& "$sdk\llvm-nm.exe" -D --defined-only build\arm64-v8a\libwlhost.so | Select-String 'lcl_bridge_init|RegisterWlhostModule|wlhost_print_submit|HostShowFilePicker|HostFileIo'
```

正常结果（两个 ABI 都适用）：

- ELF 类型：`ELF64` / `DYN (Shared object file)` / `AArch64`（arm64）或 `Advanced Micro Devices X86-64`（x86_64）；
- `SONAME`：`libwlhost.so`；
- `NEEDED`：`libace_napi.z.so`、`libnative_window.so`、`libhilog_ndk.z.so`、`libEGL.so`、`libGLESv3.so`、`libpasteboard.so`、`libudmf.so`、`libohenvironment.so`、`libnative_drawing.so`、`libc++_shared.so`、`libc.so`（**没有** `libwayland-server.so.0`，Wayland server 与 libffi 已静态并入）；
- 导出符号：`lcl_bridge_init`、`RegisterWlhostModule`、`wlhost_print_submit`（独立 C 导出，不在 ABI v6 函数表中）、`HostShowFilePicker`、`HostFileIo`（ABI v6 host 槽位实现，C 导出）；`wl_*` / `ffi_*` / `LclFont*` 动态导出数量为 0（`-Wl,--exclude-libs,ALL` 生效）；
- 文件大小：arm64 1,125,664 字节、x86_64 1,086,216 字节（与发布包预编译库一致；因构建路径 / 调试信息 / build-id 不同，SHA256 不必相同，`.text` 等节大小一致）。

---

## 5. 替换模板中的预编译库

`lcl-ohos-template\entry\libs\<abi>\libwlhost.so` 只是本目录的预编译产物。修改宿主代码并重新构建后：

1. 把 `build\arm64-v8a\libwlhost.so` 与 `build\x86_64\libwlhost.so` **成对**复制到：

   ```text
   ..\lcl-ohos-template\entry\libs\arm64-v8a\libwlhost.so
   ..\lcl-ohos-template\entry\libs\x86_64\libwlhost.so
   ```

2. 若修改了桥接 ABI（`lcl_bridge.h` 的 `WL_BRIDGE_VERSION`、`WlClientApi` / `WlHostApi` / `WlWindowMetrics` 的字段或顺序），必须同步修改发布包 `..\wayland\lcl_ohos_bridge.pas` 中对应的 `TWLClientApi` / `TWLHostApi` / `TWlWindowMetrics` 与 `SizeOf` 断言，并重新编译两个 ABI 的 Pascal 应用库；两端版本不一致时 `lcl_bridge_init` 会返回 `-1` 并记录 version mismatch。
3. 若修改 / 新增 / 删除了 NAPI 导出，同步更新 `..\lcl-ohos-template\entry\src\main\cpp\types\libwlhost\Index.d.ts`（以及 `napi_init.cpp` 的 `Init()` 导出表）。
4. 重新构建并安装 HAP，hilog 中确认 `lcl_bridge_init OK (v6 flushed=...)`，`renderer id=1 backend=egl`，`Pascal thread: RunMain begin lib=...`。

模板工程的 hvigor / CMake 构建**不会**重编 C++ 宿主，只交叉编译 Pascal 应用库；两者的分工见 `..\lcl-ohos-template\README.md` §10。

---

## 6. 宿主导出与反向桥速查

### 6.1 NAPI 模块 `wlhost`（`napi_init.cpp`，24 个导出）

| 分组 | 导出 |
|---|---|
| 生命周期 | `start(appLibName, surfaceId, width, height, density, filesDir, cacheDir, fontDir, appArgs?) => string`、`stop()`、`version() => string`（当前返回 `"2"`） |
| 窗口管理 | `attachWindow(waylandId, surfaceId, width, height, density)`、`detachWindow(waylandId)`、`resizeWindow(waylandId, width, height, density)`、`configurePrimaryWindow(width, height, density)`、`focusWindow(waylandId)`、`closeWindow(waylandId)`、`dismissPopups()`、`setWindowMetrics(...)`、`setWindowEventCallback(cb)` |
| 输入 / IME | `pointer(waylandId, action, x, y, button, axis)`、`key(waylandId, evdev, pressed, mods)`、`clearModifiers()`、`imeCommit(waylandId, text)`、`imeDelete(waylandId, before, after)` |
| 沙箱目录 | `setSandboxPaths(filesDir, cacheDir, tempDir, resourceDir, databaseDir, preferencesDir, bundleCodeDir, distributedFilesDir, cloudFileDir)` |
| 系统状态 / 启动 | `notifySystemState(json) => boolean`、`setLaunchInfo(deviceId, bundleName, moduleName, abilityName, uri, type, action, entitiesJson, flagsText)` |
| 打印 | `printResult(jobId: number, state: string, ok: boolean, error: string) => boolean` — 构造 `{"v":1,"kind":"print","seq":N,"id":…,"ok":…,"state":"…","error":"…"}` 信封入队，不占系统状态 `seq`/`rev`；`jobId` 须为 `1..0x7fffffff`，`state` 仅保留字母/下划线（≤32 字符），`error` ≤512 字节，队列满返回 `false` |
| 文件选择器 / 文件流 | `setHostCommandCallback(cb: (cmd: HostCommand) => void) => void`（type 4 = picker、type 5 = file I/O）、`notifyFilePickerResult(reqId, resultJson) => boolean`（`{"uris":[...],"code":0|-1|-2}` 包装为 `kind:"picker"` 信封入队）、`notifyFileIoResult(reqId, resultJson, data?: ArrayBuffer) => boolean`（唤醒阻塞在 `HostFileIo` 的调用线程；READ 带 `data`） |

完整 TypeScript 签名见 `..\lcl-ohos-template\entry\src\main\cpp\types\libwlhost\Index.d.ts`；系统状态 / Want / `APP_ARGS` / 打印桥协议见 `..\lcl-ohos-template\OHOS_SystemState_And_LaunchArgs_DevGuide.md`（打印桥见 §6.6，文件选择器 / 文件流桥见 §6.7）。

独立 C 导出（不在 NAPI 模块中）：

- `int32_t wlhost_print_submit(const char* json)`：Pascal 打印后端在 `EndDoc` 保存 PDF 后调用；`json` 为 `{"type":"printSubmit","id":N,"title":"…","files":["/sandbox/…pdf"],"copies":N,"directionMode":1|2,"colorMode":0|1,"duplexMode":0|1|2,"pageFrom":0,"pageTo":0,"paper":"A4|Letter|Legal|"}`，`1..64 KiB` 且首非空白字符为 `{`。通过窗口事件 TSFN（`g_windowTsfn`）原样送到 ArkTS `PrintBridge.handleWindowEvent` → `print.print(title, PrintDocumentAdapter, PrintAttributes, ctx)`（失败回退 `print.print(files, ctx)`）。返回 `0` 已入队、`-1` 参数错误、`-2` 窗口事件回调尚未注册、`-3` 内存不足、`-4` TSFN 投递失败。Pascal 侧通过 `dlsym("wlhost_print_submit")` 可选解析，旧宿主库无此导出时以 `state="error"` 结果通知 `OnPrintJobResult`（不破坏 ABI v6）。
- `void HostShowFilePicker(int32_t reqId, int32_t pickerType, const char* optsJson)`：ABI v6 host 表 `show_file_picker` 槽位实现（非阻塞，经宿主命令 TSFN 发 `HostCommand{type=4}` 给 ArkTS `FilePicker.ets`）。
- `void HostFileIo(int32_t reqId, int32_t op, int32_t arg, int64_t offset, int64_t length, const char* uri, const void* data, int32_t dataLen)`：ABI v6 host 表 `file_io` 槽位实现（同步等待 `notifyFileIoResult`，单次数据 ≤1 MiB、30 s 超时；`op` 0 OPEN / 1 READ / 2 WRITE / 3 TRUNCATE / 4 FSYNC / 5 CLOSE / 6 STAT / 7 DELETE）。

### 6.2 反向桥（`lcl_bridge.h`，`WL_BRIDGE_VERSION = 6`）

- 导出 C 符号：`lcl_bridge_init(int32_t version, const WlClientApi* client_api, WlHostApi* host_api)`；返回 `0` 成功、`-1` 版本不匹配、`-2` 参数 / 必需槽位缺失。
- `WlClientApi`（64 字节）：`version`、`tray_event`、`file_picker_result`、`file_io_result`、`drag_event`、`drag_process_drop`、`drag_end`、`system_state_update`。除 `system_state_update`、`file_picker_result`、`file_io_result` 外的服务槽位目前为 `nil`（预留：托盘 / 拖放）。
- `WlHostApi`（208 字节）：`version`、`request_window_resize`、`request_window_decor`、`get_window_metrics`、`get_user_dir`、`clipboard_set_text`、`clipboard_get_text`、`tray_add` / `tray_set_menu` / `tray_remove`（未实现）、`show_file_picker`（已实现 → `HostShowFilePicker`）、`file_io`（已实现 → `HostFileIo`）、`drag_start` / `set_dnd_enabled`（未实现）、`request_window_move`、`lclfont_measure` / `lclfont_render` / `lclfont_free`、`lclfont_layout_*`（段落排版 API）、`take_event`。
- `WlWindowMetrics`（68 字节）：`valid`、`generation`、`content_*`、`work_*`、`window_*`、`display_*`、`maximized`。
- `PascalThreadMain` 加载顺序：`dlopen("lib<APP_LIB_NAME>.so")` → `dlsym("RunMain")`（二参）→ 无则 `dlsym("MainProc")`（无参）。
- `lcl_bridge_init` 首次握手时会把队列里已有的状态 / Want 信封（`system_state_update`）flush 给 Pascal；运行期由 Pascal UI 线程通过 host 表 `take_event` 拉取。
- 队列淘汰保护 `kind == "want"`、`kind == "print"` 与 `kind == "picker"`；`print` / `picker` 信封（无 `rev`）由 Pascal `ProcessEnvelope` 单独分派，不占 `seq`/`rev`。

### 6.3 可用的调试环境变量

| 变量 | 作用 |
|---|---|
| `LCL_WL_RENDERER=shm` | 跳过 `EglPresenter`，强制使用 CPU `ShmRenderer` |
| `LCL_WL_TRACE` | 设置 `WAYLAND_DEBUG=1`（Wayland 客户端协议调试输出） |

---

## 7. 注意事项

- **批处理文件必须保持 CRLF 换行**：`build_*.bat` 当前为 CRLF；若用编辑器改成 LF，cmd 的 `goto` 可能报 `The system cannot find the batch label specified`。
- `configure_libffi_*.sh` 为 LF 换行，由 MSYS2 / Git bash 执行，不要改为 CRLF。
- 首次构建每个 ABI 需要先跑一遍 libffi `configure`（数秒），之后复用 `build\libffi-<tag>`；`build.log` 中若出现 libffi configure 阶段的 `clang: error: unsupported option '-print-multi-os-directory'` 等字样，是 configure 的探测输出，不是构建失败（以脚本最终退出码与 `libwlhost.so` 是否产出为准）。
- 本目录与源工程 `ohos_template_for_LCLWaylandApp\entry\src\main\cpp` 的宿主源码内容一致；如后续修改宿主，请两边保持同步或明确以其中一边为准。
- `third_party\wayland`、`third_party\libffi` 为上游源码（`third_party\libffi` 为带 `configure` 的 libffi 3.4.6 发布包源码，已含生成的 `configure` / `Makefile.in`），仅用于构建，请遵守其各自许可证。
- `wlhost_print_submit` 是独立 C 导出而不是 `Init()` 中的 NAPI 成员；`Index.d.ts` 声明 `printResult` 等全部 24 个 NAPI 导出，Pascal 侧 `lcl_ohos_bridge.pas` 用 `dlsym` 解析 `wlhost_print_submit`。修改打印协议时同步更新 `..\wayland\osprinters.pas`、`..\lcl-ohos-template\entry\src\main\ets\common\PrintBridge.ets` 与 DevGuide §6.6。文件选择器 / 文件流同理：修改协议时同步更新 `..\wayland\ohosfileio.pas` / `customdrawnwsdialogs.pas` / `lcl_ohos_bridge.pas` / `lcl_ohos_system.pas` 与 `..\lcl-ohos-template\entry\src\main\ets\common\{HostCommand,HostBridge,FilePicker,FileIo}.ets` 及 DevGuide §6.7；`HostShowFilePicker` / `HostFileIo` 是 v6 host 槽位实现（`lcl_bridge_init` 负责绑定），不是 NAPI 成员。
