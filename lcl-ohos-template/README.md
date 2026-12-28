# lcl-ohos-template — LCL Wayland OHOS HAP工程模板使用说明

本模板把 `LCL-Wayland-OHOS` 框架接入一个标准的 HarmonyOS Stage 模型工程：构建 HAP 时把你 Lazarus / LCL 应用（`library`）交叉编译的 `lib<PASCAL_NAME>.so`库，与预编译的 OHOS 宿主库 `libwlhost.so` 一起打包进 HAP。

> 配套文档：
> - [`../README.md`](../README.md)：框架总览、原理、能力清单与已知限制。
> - [`../lib_wlhost/README.md`](../lib_wlhost/README.md)：OHOS 宿主库 `libwlhost.so` 的源码结构、独立构建脚本（arm64-v8a / x86_64）、产物验证与替换模板预编译库。
> - [`OHOS_SystemState_And_LaunchArgs_DevGuide.md`](OHOS_SystemState_And_LaunchArgs_DevGuide.md)：系统状态通道、Want v2、启动参数、应用目录、权限与排查（ABI v6）。



>简单步骤：
>1.  在 DevEco 中新建一个空的 Ability 或是 Naive C++ 工程，并添加签名。
>2.  复制本 entry 到新建工程中覆盖 entry 目录。
>3.  在 Lazarus 中交叉编译出OHOS的鸿蒙.so库（pas工程要求见下面的文档 4.6 说明）；
>   3.1.  支持交叉编译OHOS的lazarus:  https://pan.baidu.com/s/1xi8Wp_CitAZc2VERIoEVTw?pwd=39q7 
>   3.2.  下载 ohos_lazarus48_fpc331.rar 解压到磁盘，执行目录下的 build.bat 进行环境构建安装Lazarus。
>   3.3.  复制本项目根目录的 wayland 文件夹到 lazarus/lcl/interfaces 目录下。
>   3.4.  打开 Lazarus , 安装 bgrabitmap ，TyControls 等组件。
>   3.5.  参考下面4.6说明修改 TyControls/examples 目录下示例工程的 .lpr 文件(主要是program要改为library; 添加WLBridgeConnect等)。
>   6.  Lazarus项目编译器“目标OS”设为 OHOS，目标CPU设为 x86_64 或 aarch64 。编译输出.so库。
>4.  复制编译出的.so库到工程的 entry/libs/<ABI> 目录，配置 AppConfig.ets 中的 APP_LIB_NAME 后， 即可构建生成HAP。 



## 目录

1. [模板做了什么](#1-模板做了什么)
2. [目录结构](#2-目录结构)
3. [环境要求](#3-环境要求)
4. [使用步骤](#4-使用步骤)
5. [窗口模型与包名配置（重要）](#5-窗口模型与包名配置重要)
6. [关键文件说明](#6-关键文件说明)
7. [wlhost NAPI 一览](#7-wlhost-napi-一览)
8. [常见问题排查](#8-常见问题排查)
9. [进阶：系统状态、Want 与主题](#9-进阶系统状态want-与主题)
10. [更新或重新构建 libwlhost.so](#10-更新或重新构建-libwlhostso)

---

## 1. 模板做了什么

- 提供 `entry/` 覆盖层：ArkTS 窗口管理（`WindowRegistry` / `WindowChromeController`）、XComponent 页面与输入 / IME、系统状态采集（`LclSystemState`）、Want 发布（`LclWant`）、**系统打印桥（`PrintBridge`：`print.print` / `PrintDocumentAdapter` / 打印结果回传）**、**系统文件选择器与文件流桥（`HostCommand` / `HostBridge` / `FilePicker` / `FileIo`）**、启动幕布 / 启动画面、`libwlhost.so` 的 NAPI 类型声明，以及两个 ABI 的预编译 `libwlhost.so`（`arm64-v8a`、`x86_64`，含 `printResult` / `setHostCommandCallback` / `notifyFilePickerResult` / `notifyFileIoResult` NAPI 与 `wlhost_print_submit` / `HostShowFilePicker` / `HostFileIo` C 导出）。
- `entry/hvigorfile.ts`：`startupConfigSync` 插件在每次构建开始时按 `AppConfig.ets` 同步原生启动窗类型（`start_window.json` 的 `startWindowType`）与背景色资源（`color.json` 的 `start_window_background`）。
- 模板本身**不包含** C++ 宿主源码（`napi_init.cpp`、`wayland/*.cpp`、`lclfontshim.cpp` 等）、`third_party/` 与 libffi：`libwlhost.so` 以预编译文件放在 `entry/libs/<abi>/`，构建 HAP 时不会重新编译 C++ 宿主。宿主源码与独立构建脚本位于发布包的 `../lib_wlhost/`（见 [`../lib_wlhost/README.md`](../lib_wlhost/README.md)）；需要修改宿主能力时在那里重新构建并成对替换预编译库（见 §10）。

---

## 2. 目录结构

```text
lcl-ohos-template/
├── README.md                                   本文件
├── OHOS_SystemState_And_LaunchArgs_DevGuide.md 系统状态 / Want / 启动参数开发指南（ABI v6）
└── entry/                                      合并到新建工程 entry/ 的内容
    ├── build-profile.json5                     外部原生构建：CMakeLists 路径与 abiFilters [arm64-v8a, x86_64]
    ├── hvigorfile.ts                           startupConfigSync 插件
    ├── oh-package.json5 / oh-package-lock.json5 本地依赖 libwlhost.so -> ./src/main/cpp/types/libwlhost
    ├── obfuscation-rules.txt
    ├── libs/
    │   ├── arm64-v8a/libwlhost.so              预编译 OHOS 宿主库（arm64）
    │   └── x86_64/libwlhost.so                 预编译 OHOS 宿主库（x86_64）
    └── src/main/
        ├── module.json5                        EntryAbility(singleton) + WindowAbility(multiton, exported:false) + 权限
        ├── cpp/
        │   ├── CMakeLists.txt                  ★ 开启“编译命令导出”配置
        │   └── types/libwlhost/                NAPI 类型声明 Index.d.ts 与 oh-package.json5
        ├── ets/
        │   ├── common/AppConfig.ets            ★ 应用配置：库名、启动参数、启动画面
        │   ├── common/WindowRegistry.ets       进程级窗口注册表（主窗 / 二级主窗 / 子窗、启动幕布）
        │   ├── common/WindowChromeController.ets  系统窗口装饰、最大化 / 恢复、几何监听
        │   ├── common/LclSystemState.ets       系统状态采集与发布
        │   ├── common/LclWant.ets              Want v2 载荷、冷 / 热 Want、parameters 清洗
        │   ├── common/PrintBridge.ets          系统打印桥（printSubmit → print.print / PrintDocumentAdapter / printResult）
        │   ├── common/HostCommand.ets          宿主命令结构、HC_FILE_PICKER / HC_FILE_IO 与 FileIoOp
        │   ├── common/HostBridge.ets           宿主命令分发（type 4 → FilePicker，type 5 → FileIo）
        │   ├── common/FilePicker.ets           系统文件选择器（Document / Photo / Audio / DocumentSave）
        │   ├── common/FileIo.ets               文件 I/O 桥（fs.*Sync 句柄表，TOHOSFileStream 后端）
        │   ├── common/ImeBridge.ets            系统输入法桥与按键去重
        │   ├── common/KeyboardDetector.ets     物理键盘 / 指针设备检测
        │   ├── common/KeyMap.ets               OHOS keycode → evdev / Unicode
        │   ├── common/ModifierState.ets        修饰键统一状态
        │   ├── components/StartupSplashOverlay.ets  品牌启动画面覆盖层
        │   ├── entryability/EntryAbility.ets   主入口（singleton）：启动信息 / 采集器 / 冷 Want / 生命周期
        │   ├── entryability/WindowAbility.ets  次级主窗口（multiton）：只承载 pages/Window
        │   └── pages/Index.ets, Window.ets     XComponent、输入、IME、启动幕布 / 启动画面
        └── resources/
            ├── base/element/{color,float,string}.json
            ├── base/media/{background,foreground,layered_image,startIcon,startup_logo}.png
            ├── base/profile/{main_pages,start_window}.json
            ├── dark/element/color.json
            └── resfile/README.txt              占位文件（确保 ctx.resourceDir 非空，勿删；见 §4.3）
```

> `AppScope/`、根 `build-profile.json5`、`hvigor/`、根 `hvigorfile.ts`、`oh-package.json5`、`local.properties` 由 DevEco 新建工程自带；宿主库源码与构建脚本在 `../lib_wlhost/`。

---

## 3. 环境要求

| 组件 | 要求 / 已验证版本 | 说明 |
|---|---|---|
| 操作系统 | Windows 10/11 x64 | 模板默认使用 `x86_64-win64` 的 `fpc.exe` 作为交叉编译驱动 |
| DevEco Studio / HarmonyOS SDK | HarmonyOS 6.1+（API 24+）；验证配置 `targetSdkVersion 26.0.0`、`compatibleSdkVersion 6.1.1(24)`、`runtimeOS: HarmonyOS` | 需要其中的 hvigor、CMake / Ninja、native sysroot、hdc |
| FPC | 3.3.1，含 OHOS 交叉目标（`ppcrossa64.exe` / `ppcrossx64.exe`） | `-Tohos -Paarch64` 与 `-Tohos -Px86_64` 都要可用 |
| Lazarus | 4.8 源码树 + 已安装的 OHOS 交叉单元 | 需要 `lcl/include`，以及两套架构目录：`lcl/units/aarch64-ohos`、`lcl/units/x86_64-ohos`、`components/lazutils/lib/aarch64-ohos`、`components/lazutils/lib/x86_64-ohos`、`components/freetype/lib/aarch64-ohos`、`components/freetype/lib/x86_64-ohos` |
| TyControls | 3.0.5 | 模板默认编译其 demo；可换成你自己的 LCL 工程 |
| BGRABitmap | 11.6.6 | 编译参数含 `-dBGRABITMAP_BGRAPIXEL` |

说明：

- 模板 `entry/build-profile.json5` 的 `abiFilters` 为 `["arm64-v8a", "x86_64"]`，因此两个 ABI 的 LCL 单元目录都必须存在。若只安装了其中一个架构，请同时把 `abiFilters` 改成只保留对应架构。
- Lazarus 源码、FPC、TyControls、BGRABitmap 及 OHOS 交叉单元均不在本发布包内。
- 如需重新构建 `libwlhost.so`，使用发布包的 `../lib_wlhost/build_all.bat`（需要 DevEco SDK 自带的 BiSheng 工具链 + MSYS2 或 Git bash，仅用于 libffi `configure`；不需要 hvigor / CMake），详见 [`../lib_wlhost/README.md`](../lib_wlhost/README.md)。

---

## 4. 使用步骤

### 4.1 新建工程

1. DevEco Studio → **File → New → Create Project → Application → Empty Ability**（Stage 模型，ArkTS），填写工程名与 **bundleName**（例如 `com.example.mywaylandapp`）。
2. 建议新工程根 `build-profile.json5` 的产品配置与模板验证环境保持一致（可按本机 SDK 调整）：

   ```json5
   "products": [
     {
       "name": "default",
       "signingConfig": "default",
       "targetSdkVersion": "26.0.0",
       "compatibleSdkVersion": "6.1.1(24)",
       "runtimeOS": "HarmonyOS",
       "buildOption": {
         "nativeCompiler": "BiSheng",
         "strictMode": { "caseSensitiveCheck": true, "useNormalizedOHMUrl": true }
       }
     }
   ]
   ```

3. 配置签名：**File → Project Structure → Signing Configs** 勾选 **Automatically generate signature**（或使用你自己的签名配置）。未配置签名时 hvigor 只会产出 `entry-default-unsigned.hap`，不能直接安装到设备。

### 4.2 合并模板 entry

把 `lcl-ohos-template\entry` 复制到新工程根目录，覆盖合并到新工程的 `entry\`（资源管理器提示时选“替换目标中的文件”）。

**保留新建工程自带、模板未包含的文件**，不要整个删除 `entry` 再替换：

- `entry/src/main/ets/entrybackupability/EntryBackupAbility.ets`
- `entry/src/main/resources/base/profile/backup_config.json`
- `entry/src/ohosTest/`、`entry/src/test/`、`entry/src/mock/`（如果有）

原因：模板的 `module.json5` 仍引用了 `EntryBackupAbility` 与 `$profile:backup_config`（DevEco 默认项目自带这两项）。如果采用“先删 `entry` 再整目录复制”的方式，需要自行从 `module.json5` 中删除对应的 `extensionAbilities` 条目或补齐文件，否则编译失败。

> 合并在 IDE 侧完成后，首次构建时 DevEco 会根据 `entry/oh-package.json5`（本地依赖 `libwlhost.so -> file:./src/main/cpp/types/libwlhost`）生成 / 刷新 `entry/oh_modules`，属正常现象。

### 4.3 确认 resfile 占位

模板已自带占位文件 `entry/src/main/resources/resfile/README.txt`，按 §4.2 覆盖合并后会随 `entry/` 一起进入新工程，**保留它即可，不要删除，也不要把 `resources/resfile/` 清空**。如果你的复制方式丢掉了该文件、或新建工程原本没有 `resfile` 目录，请手工创建 `entry/src/main/resources/resfile/README.txt`（内容随意）。

- OHOS 上 `ctx.resourceDir` 就是 `.../resources/resfile`；当 HAP 的 `resources/resfile/` 为空或不存在时，`ctx.resourceDir` 返回空串，宿主无法把当前工作目录切到 resfile（日志会出现 `cwd=` 为空 / 缺少 `app dirs:` 行）。
- 需要使用的相对路径资源（如 LCL 语言包 `languages/*.po`、配置模板等）也放在 `resources/resfile/` 下；`argv[0]` 为 `<resourceDir>/lib<APP_LIB_NAME>.so`。

### 4.4 配置 `entry/src/main/cpp/CMakeLists.txt`

**CMakeFile.txt**

```
# the minimum version of CMake.
cmake_minimum_required(VERSION 3.5.0)
project(entry)

# 开启编译命令导出
# 这会让 CMake 在构建目录下生成 compile_commands.json
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
```

### 4.5 配置 `entry/src/main/ets/common/AppConfig.ets`

`AppConfig.ets` 是应用级集中配置，修改后需**重新构建 HAP** 生效。

| 常量 | 模板默认 | 说明 |
|---|---|---|
| `APP_LIB_NAME` | `'demo'` | 要加载的 Pascal 应用库基名（**不带** `lib` 前缀和 `.so` 后缀），对应 `libdemo.so`。必须与 Pascal `library` 名一致。合法字符 `[A-Za-z0-9_]`，长度 1..64；非法值启动时会显示 `启动失败: bad app lib` |
| `APP_ARGS` | `''` | 传给 `RunMain` 的 `argv[1..N]` 模板（`argv[0]` 固定为 `<resourceDir>/lib<APP_LIB_NAME>.so`）；仅当库导出 2 参数 `RunMain` 时生效，无参 `MainProc` 回退路径不使用。详见下文 |
| `STARTUP_SPLASH_ENABLED` | `true` | 启动画面总开关：Logo、标题、副标题、进度指示 + 不透明幕布 |
| `STARTUP_USE_HAP_WINDOW_RECT` | `false` | 启动期是否让 Pascal 主窗口（Wayland id=1）保持 HAP 窗口的矩形并按其重排；`true` 时不论启动画面开关都不透明隐藏 HAP 主窗 |
| `STARTUP_SPLASH_SHOW_ON_SUBMAIN` | `false` | 次级主窗口（`WindowAbility`）是否也显示品牌启动画面（默认只显示纯色幕布） |
| `STARTUP_SPLASH_MIN_VISIBLE_MS` | `300` | 启动画面最短可见时间（毫秒） |
| `STARTUP_SPLASH_FADE_MS` | `160` | 启动画面淡出时长（毫秒） |

> **库名对齐**：模板 `AppConfig.ets` 的 `APP_LIB_NAME` 默认为 `'demo'`产出 `libdemo.so`。
> 
> -  两者不一致时，启动日志会报 `dlopen lib<name>.so failed` 或 `dlsym RunMain/MainProc ... failed`，界面停留在空白幕布。
>

**启动窗行为组合**（`hvigorfile.ts` 的 `startupConfigSync` 插件会据此同步 `start_window.json` 与 `start_window_background`）：

| `STARTUP_SPLASH_ENABLED` | `STARTUP_USE_HAP_WINDOW_RECT` | 原生启动窗 / HAP 主窗 | Pascal 主窗体几何 |
|---|---|---|---|
| `true` | `false`（默认） | `startWindowType = REQUIRED_SHOW`，不透明幕布 + 品牌启动画面 | 按 Pascal 窗口自身位置 / 大小显示，幕布随其几何变化 |
| `true` | `true` | `REQUIRED_SHOW`，不透明幕布 + 启动画面 | 保持 HAP 窗口矩形，通知 Pascal 按该矩形重排 |
| `false` | `true` | `REQUIRED_SHOW`，不透明纯色幕布（无 Logo / 文字 / 进度） | 保持 HAP 窗口矩形，通知 Pascal 按该矩形重排 |
| `false` | `false` | `REQUIRED_HIDE` + HAP 主窗全透明隐藏（不创建原生启动窗） | 按 Pascal 窗口自身几何显示 |

**`APP_ARGS` 规则**（先分词、后宏替换；无 shell 语义）：

- 仅 ASCII 空白（空格、`\t`、`\r`、`\n`）分隔；`'...'` / `"..."` 引号分组；双引号内 `\\` `\"` `\n` `\t` `\r` 转义，单引号内原样；`''` / `""` 产生空令牌；`--x="a b"` → `--x=a b`。
- 令牌内 `%%` → 字面 `%`；`%want.<field>%` 替换为冷启动 Want 字段（大小写敏感）：`deviceId`、`bundleName`、`moduleName`、`abilityName`、`uri`、`type`、`action`、`entities`（JSON 数组文本，默认 `[]`）、`flags`（十进制，默认 `0`）；未知宏 / 不闭合 `%` 原样保留并记录警告。替换结果不再分词、不再二次扫描。
- 限额：模板 > 4 KiB 按空串；令牌数 ≤ 64；单令牌 ≤ 8 KiB；累计 ≤ 32 KiB。示例：

  ```ts
  export const APP_ARGS: string =
    '--lang=zh -b debug --open=%want.uri% --label="中文 参数" --flags=%want.flags%';
  ```

- 热启动（`onNewWant`）不会重建 argv；修改 `APP_ARGS` 后需重新构建 HAP。

### 4.6 Pascal 应用库要求

模板编译的是 Pascal `library`，它必须满足以下约定：

1. **库名与输出**：`library <PASCAL_NAME>;`，FPC 在 OHOS 目标下输出 `lib<PASCAL_NAME>.so`；`APP_LIB_NAME`、`library` 名必须一致（模板 `AppConfig` 默认 `'demo'`，`CMakeLists.txt` 默认 `demo`，请按实际工程统一，见 §4.5）。
2. **导出入口**（`cdecl; export`）：
   - `RunMain(argc: Integer; argv: PPChar): Integer;`（推荐，宿主优先查找并调用它，`APP_ARGS` / argv 只在此路径生效）；
   - `MainProc;`（无参回退入口，仅当库未导出 `RunMain` 时由宿主调用）。
3. **OHOS 初始化序列**（`customdrawn_waylandproc`、`lcl_ohos_system` 仅在 `-dOHOS` 下 uses）：

```pascal
library myapp;

{$mode objfpc}{$H+}
{$codepage utf8}

uses
  {$IFDEF UNIX}{$IFDEF UseCThreads}cthreads,{$ENDIF}{$ENDIF}
  Interfaces, Forms, SysUtils, LCLProc,
  {$ifdef OHOS}customdrawn_waylandproc, lcl_ohos_system,{$endif}
  mymainform;   { 你的主窗体单元 }

{$ifdef OHOS}
procedure WLDiagLog(const S: string);
var
  F: Text;
  FN: string;
begin
  FN := GetEnvironmentVariable('HOME');     { HOME = filesDir }
  if FN = '' then Exit;
  FN := IncludeTrailingPathDelimiter(FN) + 'lcldiag.log';
  try
    AssignFile(F, FN);
    if FileExists(FN) then Append(F) else Rewrite(F);
    try WriteLn(F, S); finally CloseFile(F); end;
  except end;
end;

function RunMain(AArgc: Integer; AArgv: PPChar): Integer; cdecl; export;
begin
  Result := 0;
  DefaultSystemCodePage := CP_UTF8;         { 必须在拼接任何非 ASCII 字符串之前设置 }
  WLDiagLog('RunMain enter');
  WLSystemSetDiagHook(@WLDiagLog);
  WLSystemInitFromArgv(AArgc, AArgv);       { 保存 argv（MainProc 传 0, nil） }
  if WLBridgeConnect then                   { dlopen libwlhost.so + lcl_bridge_init(6, ...) }
    WLDiagLog('lcl_bridge_init connected')
  else
    WLDiagLog('lcl_bridge_init FAILED');
  Application.Title := 'My LCL App';
  Application.CaptureExceptions := True;
  Application.Scaled := True;               { LFM 按 96-DPI 设计尺寸缩放到真实 PPI }
  Application.Initialize;
  WLSystemMarkReady;                        { 必须在 Application.Initialize 之后 }
  WLSystemPump;                             { CreateForm 前应用初始 snapshot 与冷 Want }
  Application.CreateForm(TMainForm, MainForm);
  Application.OnException := @MainForm.AppException;   { 可选：你的异常处理方法 }
  Application.Run;
end;

procedure MainProc; cdecl; export;
begin
  RunMain(0, nil);
end;

exports
  RunMain name 'RunMain',
  MainProc name 'MainProc';
{$endif}
end.
```

要点：

- `DefaultSystemCodePage := CP_UTF8` 与 `{$codepage utf8}` 必须保留，否则 OHOS RTL 默认 ASCII 代码页会让 `+` 拼接出的中文变成 `?`。
- `WLSystemMarkReady` 必须在 `Application.Initialize` 之后调用，之后才能 `WLSystemPump`；在 `CreateForm` 之前先 `WLSystemPump` 一次，让主窗体创建时就能读到 `WLSystemState` 与冷启动 `LastWant`。
- 在 OHOS 上不要用 FPC RTL 的 `ParamStr` / `ParamCount` 读取启动参数（那是宿主进程的命令行，不是 `RunMain` 的 argv）；请用 `WLSystemArgv0`、`WLSystemArgCount`、`WLSystemArg(i)`、`WLSystemArgValue('--lang')`，或读 `WLSystemState`（例如 `WLSystemState.Config.Locale` / `Language` 决定界面语言）。
- 同时想保留桌面编译时，可像 TyControls 示例那样写成 `{$ifdef OHOS} library myapp; {$else} program myapp; {$endif}`，并在非 OHOS 分支用 `ParamStr` / `ParamCount`。
- 系统状态变化回调、Want 回调、TyControls 主题钩子等用法见 DevGuide §7 或本文 §9。
- 默认编译的 `demo.lpr` 同时演示了 `RunMain` 导出、按系统语言加载 `languages/*.po`、`hiLog` 输出等，可直接参考。

**打印支持（Printer4Lazarus 兼容）**

发布包 `wayland/` 自带 drop-in 的 `OSPrinters`（`osprinters.pas`）与 `PrintersDlgs`（`printersdlgs.pp`）。应用库在 OHOS 下 `uses` 加入 `Printers, OSPrinters, PrintersDlgs`**（`-Fu` 搜索路径中把发布包 `wayland/` 放在 LCL 路径之前，`OSPrinters` 初始化时会用 `TOHOSPrinter` 替换全局 `Printer`）**：

```pascal
uses ..., Printers, OSPrinters, PrintersDlgs;

procedure TMainForm.HandlePrintResult(AJobId: Integer; const AState, AError: string);
begin
  { AState: submitted | succeed | fail | cancel | block | closed | error }
  StatusBar1.SimpleText := Format('Print job %d: %s %s', [AJobId, AState, AError]);
end;

procedure TMainForm.PrintClick(Sender: TObject);
var
  Dlg: TPrintDialog;
begin
  Dlg := TPrintDialog.Create(nil);
  try
    Dlg.Copies := Printer.Copies;
    if not Dlg.Execute then Exit;
  finally
    Dlg.Free;
  end;
  TOHOSPrinter(Printer).OnPrintJobResult := @HandlePrintResult;
  Printer.Title := 'My Document';
  Printer.PaperSize.PaperName := 'A4';          { A4 / Letter / Legal }
  Printer.Orientation := poPortrait;
  Printer.BeginDoc;
  Printer.Canvas.Font.Size := 18;
  Printer.Canvas.TextOut(200, 200, 'Hello OHOS Print');
  Printer.Orientation := poLandscape;           { 可在 NewPage 前切换方向 }
  Printer.NewPage;
  Printer.Canvas.TextRect(Rect(200, 200, Printer.PageWidth - 200, 1200),
    200, 200, 'Wrapped text ...', MyTextStyle);
  Printer.EndDoc;                               { 保存 PDF 并弹出系统打印预览 }
end;
```

要点：

- `Printer.PageWidth` / `PageHeight` 为 300 DPI 像素（A4 纵向 2479×3508、横向 3508×2479）；`Printer.Printers` 来自 `WLSystemState.Printer`，无打印机时提供一个占位项。
- 页面内容在 `EndPage` 被编码为 JPEG（`OHOSPrintDefaultJPEGQuality=88`）并写入 FCL-PDF；`EndDoc` 后由 `PrintBridge` 调系统 `print.print(title, PrintDocumentAdapter, PrintAttributes, ctx)`，系统预览界面可再选打印机 / 份数 / 范围 / 方向 / 黑白 / 双面或"另存为 pdf"。`TPrinterSetupDialog` / `TPageSetupDialog` 可在应用内预设打印机、纸张、方向、份数、双面与彩色/黑白。
- 打印结果异步回到 `OnPrintJobResult(AJobId, AState, AError)`（UI 线程，由 `WLSystemPump` 驱动）；`TOHOSPrinter.LastJobId` / `JobState(jobId, state, error)` 可查询最近任务状态。终态时 `$HOME/print/wlprint_*.pdf` 临时文件被删除。
- 旧 `libwlhost.so` 缺少 `wlhost_print_submit` 时不会崩溃：`EndDoc` 以 `error` 结果通知 `OnPrintJobResult`。
- 协议与状态映射细节见 `OHOS_SystemState_And_LaunchArgs_DevGuide.md` §6.6。

**文件选择器与文件流（`TOHOSFileStream`）**

发布包 `wayland/` 自带 `ohosfileio.pas`（unit `ohosfileio`）与已实现的 `TCDWSFileDialog` / `TCDWSOpenDialog` / `TCDWSSaveDialog`（`customdrawnwsdialogs.pas`），`TOpenDialog` / `TSaveDialog` 直接调用系统 Picker（无需权限）。应用库 `uses` 加入 `ohosfileio` 即可：

```pascal
uses ..., ohosfileio;

procedure TMainForm.OpenClick(Sender: TObject);
var
  Dlg: TOpenDialog;
  I: Integer;
  Fs: TOHOSFileStream;
  Buf: array[0..255] of Byte;
  N: LongInt;
begin
  Dlg := TOpenDialog.Create(nil);
  try
    Dlg.Filter := 'Text files (*.txt)|*.txt|All files (*.*)|*.*';
    Dlg.Options := Dlg.Options + [ofAllowMultiSelect];   { 系统 Picker 中长按文件 → “多选”进入复选模式 }
    if not Dlg.Execute then Exit;                        { 取消/超时：UserChoice = mrCancel }
    for I := 0 to Dlg.Files.Count - 1 do
      { Dlg.Files[I] 为 file://docs/... 授权 URI } ;
    Fs := TOHOSFileStream.Create(Dlg.Files[0], fmOpenRead);  { fmOpenRead / fmOpenWrite / fmOpenReadWrite / fmCreate }
    try
      N := Fs.Read(Buf, SizeOf(Buf));                    { 自动按 1 MiB 分块 }
    finally
      Fs.Free;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.SaveClick(Sender: TObject);
var
  Dlg: TSaveDialog;
  Fs: TOHOSFileStream;
  Text: string;
begin
  Dlg := TSaveDialog.Create(nil);
  try
    Dlg.Filter := 'Text files (*.txt)|*.txt';
    Dlg.FileName := 'output.txt';
    if not Dlg.Execute then Exit;
    Text := 'Hello OHOS';
    Fs := TOHOSFileStream.Create(Dlg.Files[0], fmCreate); { CREATE | TRUNC | READ_WRITE }
    try
      Fs.Write(Text[1], Length(Text));
    finally
      Fs.Free;
    end;
  finally
    Dlg.Free;
  end;
end;

{ 只接受普通路径的第三方库：先复制到沙箱缓存 }
LocalPath := WLUriToLocalFile(Uri, IncludeTrailingPathDelimiter(GetEnvironmentVariable('HOME')) + 'cache');
```

要点：

- 系统 picker 无需申请权限；返回的 URI 形如 `file://docs/storage/Users/currentUser/Documents/xxx`，`TOHOSFileStream` 可直接随机读写（`Seek` / `Position` / `Size` / `Size := N` 截断）。
- `FilePicker.ets` 将取消（含 API 24 空数组）归一化为 `code=-1`；`ShowModal` 在 UI 线程等待（`Application.ProcessMessages`，默认 120 s 超时 `WLFilePickerTimeoutMs`），取消/超时/错误保持 `UserChoice=mrCancel`，超时后迟到的系统结果被丢弃。
- `ofAllowMultiSelect` 时请求 `max=100`；系统 Picker 的普通单击是单选，多选需长按文件行 → 菜单“多选”（或工具栏/空白处菜单“多选”）进入复选模式后逐个勾选。
- `TOHOSFileStream` 同步阻塞调用线程（单次 ≤1 MiB 自动分块，宿主 30 s 超时），大文件请放到后台线程；`WLUriToPath` 仅解码 URI，不保证路径可直接 `open()`。
- 协议、File I/O 操作码与完整 API 见 `OHOS_SystemState_And_LaunchArgs_DevGuide.md` §6.7；示例自检见 demo 的 `Stream Self-Test...`。

### 4.7 构建 HAP

**在 DevEco Studio 中（推荐）**

1. 打开工程，等待 Sync 完成。
2. **Build → Build Hap(s)/APP(s) → Build Hap(s)**；或直接点击 **Run** 安装到已连接的设备 / 模拟器。

构建时发生的事：

1. hvigor 对 `entry/build-profile.json5` 中 `abiFilters` 的每个 ABI 执行 CMake 配置（`ConfigureCmake`），然后执行 ninja 构建（`BuildNativeWithNinja`）。
2. hvigor 把 `entry/libs/<abi>/` 下的 `libwlhost.so` 与 `lib<PASCAL_NAME>.so` 一起打包进 HAP。
5. 打包结果：`entry/build/default/outputs/default/entry-default-signed.hap`（已配置签名）或 `entry-default-unsigned.hap`。

**命令行（可选）**：在工程根目录执行（把 `DEVECO` 改为本机 DevEco Studio 安装目录）：

```bat
set "DEVECO=C:\Program Files\Huawei\DevEco Studio"
set "NODE_HOME=%DEVECO%\tools\node"
set "DEVECO_SDK_HOME=%DEVECO%\sdk"
set "JAVA_HOME=%DEVECO%\jbr"
set "PATH=%JAVA_HOME%\bin;%NODE_HOME%;%DEVECO%\tools\hvigor\bin;%PATH%"
call "%DEVECO%\tools\hvigor\bin\hvigorw.bat" --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap --no-daemon
```

**构建产物与日志位置**

| 路径 | 内容 |
|---|---|
| `entry/libs/<abi>/lib<PASCAL_NAME>.so` | 供 hvigor 打包的库 |
| `entry/libs/<abi>/libwlhost.so` | 预编译 OHOS 宿主库（可重编替换，见 §10） |
| `entry/build/default/outputs/default/entry-default-signed.hap` / `entry-default-unsigned.hap` | 最终 HAP |

HAP 内 `libs/<abi>/` 应同时出现 `libwlhost.so`、`lib<PASCAL_NAME>.so`（以及 `libc++_shared.so`）；`resfile/` 下应有你的占位 / 资源文件。

### 4.8 安装与运行

```powershell
$hdc = "$env:DEVECO_SDK_HOME\default\openharmony\toolchains\hdc.exe"
$bundle = 'com.example.mywaylandapp'   # 改为 AppScope/app.json5 中的 bundleName

& $hdc list targets
& $hdc -t <target> install -r entry\build\default\outputs\default\entry-default-signed.hap
& $hdc -t <target> shell aa start -a EntryAbility -b $bundle
```

查看日志：

```powershell
# 宿主 / ArkTS 日志（标签 LCLAbility、LCLWayland、LCLWindowAbility）
& $hdc -t <target> shell "hilog -x | grep -E 'LCLAbility|LCLWayland|LCLWindowAbility|Pascal thread|app dirs|lcl_bridge_init|startup revealed' | tail -40"

# Pascal 诊断日志（示例 lpr 写 $HOME/lcldiag.log；单模块工程 filesDir 通常为 /data/storage/el2/base/haps/entry/files）
& $hdc -t <target> shell "cat /data/storage/el2/base/haps/entry/files/lcldiag.log"
```

启动成功的日志标志：

```text
app dirs: HOME=/data/storage/el2/base/haps/entry/files cwd=/data/storage/el1/bundle/entry/resources/resfile
Pascal thread: dlopen libdemo.so
Pascal thread: RunMain begin lib=libdemo.so argc=1 argv0=/data/storage/el1/bundle/entry/resources/resfile/libdemo.so
lcl_bridge_init OK (v6 flushed=2)
startup revealed id=1 kind=main reason=ready:frameReady elapsed=...ms
```

> 以上日志以库名 `demo`（`libdemo.so`）为例；你的库名为 `demo` 等时对应为 `lib<APP_LIB_NAME>.so`。

启动失败时：

- `start()` 本身失败（例如 `APP_LIB_NAME` 非法、参数错误）时，返回 `{"ok":false,"error":"..."}`，ArkTS 会在启动幕布上显示 `启动失败: <原因>`，并在 hilog 标签 `LCLWayland` / `LCLAbility` 中记录 `start failed: ...`。
- Pascal 库 `dlopen` 失败或未导出 `RunMain` / `MainProc` 时，宿主只记录 `Pascal thread: dlopen lib<name>.so failed: ...` / `dlsym RunMain/MainProc in libxxx.so failed`，进程继续运行但窗口没有内容，约 6 秒后安全揭示启动幕布（`startup safety reveal`），界面仍为空白。
- Pascal 侧未捕获异常可写入 `$HOME/lcldiag.log`（前提是你在 `RunMain` 中设置了 `WLSystemSetDiagHook` / `WLDiagLog`，或使用 `Application.CaptureExceptions` 与 `OnException`）。

---

## 5. 窗口模型与包名配置（重要）

模板已实现 OHOS 原生多窗口，窗口映射规则如下：

| Wayland 窗口 | OHOS 形态 | 说明 |
|---|---|---|
| 主 toplevel（id=1） | 应用主窗口 | `EntryAbility`（`launchType: "singleton"`）的默认 `WindowStage`，加载 `pages/Index` |
| 其他可调尺寸 toplevel（`bsSizeable` / `bsSizeToolWin`，含可调尺寸对话框） | 新的应用主窗口 | `WindowRegistry.createMain()` 通过 `startAbility()` 拉起 `WindowAbility`（`launchType: "multiton"`、`exported: false`），加载 `pages/Window` |
| 固定尺寸 toplevel（`bsNone` / `bsSingle` / `bsDialog` / `bsToolWindow`） | OHOS 子窗口 | `windowStage.createSubWindowWithOptions()`，无装饰、可模态 |
| `xdg_popup`（菜单 / 下拉框 / 提示） | OHOS 子窗口 | 无装饰、非模态、固定位置与大小 |

其它注意：

- 模块目录名保持 `entry`（`moduleName: 'entry'`）；若你的 HAP 模块不叫 `entry`，需要同步修改 `WindowRegistry.ets` 中的 `moduleName`。
- 不要修改 `entry/src/main/module.json5` 中 `EntryAbility` 的 `singleton` 与 `WindowAbility` 的 `multiton` / `exported: false`，否则主窗口 / 次级窗口路由与启动信息隔离会失效。
- 次级主窗口（`WindowAbility`）不加载 `pages/Index`、不启动系统状态采集、不发布 Want，只承载 `pages/Window`；主窗口的输入、输入法、系统状态由 `EntryAbility` + `pages/Index` 负责。

---

## 6. 关键文件说明

| 文件 | 作用 | 是否常改 |
|---|---|---|
| `entry/src/main/cpp/CMakeLists.txt` |  | 一般不改 |
| `entry/src/main/ets/common/AppConfig.ets` | `APP_LIB_NAME`、`APP_ARGS`、启动画面开关 | ★ 常改 |
| `entry/src/main/ets/common/WindowRegistry.ets` | 窗口注册表、主窗 / 子窗创建、启动幕布；`createMain()` 已按当前 ability 的 `bundleName` / `moduleName` 拉起 `WindowAbility` | 一般不改 |
| `entry/src/main/cpp/types/libwlhost/Index.d.ts` | `libwlhost.so` 的 NAPI 类型声明（TypeScript，24 个导出，含 `HostCommand` 与文件桥 3 个导出） | 不改 |
| `entry/oh-package.json5` | 本地依赖 `libwlhost.so -> file:./src/main/cpp/types/libwlhost` | 不改 |
| `entry/build-profile.json5` | `externalNativeOptions.path = ./src/main/cpp/CMakeLists.txt`，`abiFilters = [arm64-v8a, x86_64]` | 按需（如只构建单 ABI） |
| `entry/hvigorfile.ts` | `startupConfigSync` 插件：同步启动窗资源 | 不改 |
| `entry/src/main/module.json5` | 主入口 `EntryAbility`、次级窗口 `WindowAbility`、设备类型、权限 | 按需（权限） |
| `entry/src/main/ets/entryability/EntryAbility.ets` | 主入口：`setLaunchInfo`、`PrintBridge.setContext`、`HostBridge.setContext`、启动采集器、冷 Want、生命周期、启动权限请求 | 一般不改 |
| `entry/src/main/ets/entryability/WindowAbility.ets` | 次级主窗口入口（`multiton`、`exported: false`） | 不改 |
| `entry/src/main/ets/pages/Index.ets` | 主窗口 XComponent、输入 / 轮盘 / 键盘 / IME、`setWindowEventCallback`（先消费 `PrintBridge` 打印事件）、`HostBridge.register()`、`wlhost.start()`、启动画面 | 一般不改 |
| `entry/src/main/ets/pages/Window.ets` | 次级主窗口 / 子窗口页面 | 一般不改 |
| `entry/src/main/ets/common/WindowChromeController.ets` | 系统窗口装饰、最大化 / 恢复、`windowRectChange` 等监听 | 一般不改 |
| `entry/src/main/ets/common/LclSystemState.ets` | 系统状态采集与信封发布（`cfg.*` ~ `printer.*`，含 `printer.<n>.description/pageSizes/colorModes/duplexModes/orientations/preferences` 摘要） | 扩展字段时才改 |
| `entry/src/main/ets/common/LclWant.ets` | Want v2 载荷、冷 / 热 Want、`parameters` 清洗限额 | 一般不改 |
| `entry/src/main/ets/common/PrintBridge.ets` | 打印桥：`printSubmit` → `print.print` / `PrintDocumentAdapter`（PDF 分块写入 fd）/ `PrintAttributes`，`printResult` 回传状态；处理原生状态 0..6 | 一般不改 |
| `entry/src/main/ets/common/HostCommand.ets` / `HostBridge.ets` | 宿主命令（Picker / 文件 I/O）结构定义与分发；`register()` 在 `Index.aboutToAppear` 调用 | 一般不改 |
| `entry/src/main/ets/common/FilePicker.ets` / `FileIo.ets` | 系统文件选择器（Document / Photo / Audio / DocumentSave，空结果归一化为取消）与文件 I/O 句柄表（`fs.*Sync`） | 一般不改 |
| `entry/src/main/ets/common/ImeBridge.ets` 等 | 输入法 / 键盘 / 修饰键桥接 | 一般不改 |
| `entry/src/main/ets/components/StartupSplashOverlay.ets` | 启动画面 UI（Logo、标题、副标题、进度） | 按需（改品牌） |
| `entry/src/main/resources/resfile/` | 占位文件 `README.txt`（模板自带，保留勿删）与运行期相对路径资源（语言包等，见 §4.3） | 按需（放资源） |
| `entry/src/main/resources/base/element/string.json` | `EntryAbility_label`、`startup_splash_title`、`startup_splash_subtitle` 等 | 按需（改品牌） |
| `entry/src/main/resources/base/element/color.json` / `dark/element/color.json` | `startup_curtain_background`（幕布色，始终不透明）、`start_window_background`（由插件同步）等 | 按需（改主题色） |
| `entry/libs/<abi>/libwlhost.so` | 预编译 OHOS 宿主库（ABI v6）；可用 `../lib_wlhost/build_all.bat` 重编后成对替换（§10） | 一般不改（升级时成对替换） |

---

## 7. wlhost NAPI 一览

ArkTS 中通过 `import wlhost from 'libwlhost.so'` 使用，类型声明见 `entry/src/main/cpp/types/libwlhost/Index.d.ts`（共 24 个导出）。模板的 ArkTS 代码已封装大部分调用；只有扩展页面 / 功能时才需要直接调用。

| 分组 | 导出 |
|---|---|
| 生命周期 | `start(appLibName, surfaceId, width, height, density, filesDir, cacheDir, fontDir, appArgs?) => string`、`stop()`、`version() => string` |
| 窗口管理 | `attachWindow(waylandId, surfaceId, width, height, density)`、`detachWindow(waylandId)`、`resizeWindow(waylandId, width, height, density)`、`configurePrimaryWindow(width, height, density)`、`focusWindow(waylandId)`、`closeWindow(waylandId)`、`dismissPopups()`、`setWindowMetrics(waylandId, generation, contentLeft, contentTop, contentWidth, contentHeight, workLeft, workTop, workWidth, workHeight, windowLeft, windowTop, windowWidth, windowHeight, displayWidth, displayHeight, maximized)`、`setWindowEventCallback(cb: (json: string) => void)` |
| 输入 / IME | `pointer(waylandId, action, x, y, button, axis)`、`key(waylandId, evdev, pressed, mods)`、`clearModifiers()`、`imeCommit(waylandId, text)`、`imeDelete(waylandId, before, after)` |
| 沙箱目录 | `setSandboxPaths(filesDir, cacheDir, tempDir, resourceDir, databaseDir, preferencesDir, bundleCodeDir, distributedFilesDir, cloudFileDir)`（必须在 `start()` 之前调用） |
| 系统状态 / 启动 | `notifySystemState(json) => boolean`、`setLaunchInfo(deviceId, bundleName, moduleName, abilityName, uri, type, action, entitiesJson, flagsText)` |
| 打印 | `printResult(jobId: number, state: string, ok: boolean, error: string) => boolean`（打印结果 `kind:"print"` 信封入队，不占 `seq`/`rev`） |
| 文件桥 | `setHostCommandCallback(cb: (cmd: HostCommand) => void)`（type 4 = Picker 请求、type 5 = 文件 I/O）、`notifyFilePickerResult(reqId, resultJson) => boolean`（`{"uris":[...],"code":0|-1|-2}` → `kind:"picker"` 信封）、`notifyFileIoResult(reqId, resultJson, data?: ArrayBuffer) => boolean`（唤醒阻塞的 `HostFileIo`） |

说明：

- `start()` 兼容旧的 8 参数调用（第 9 个 `appArgs` 可省略）；返回 JSON 字符串 `{"ok":true,...}` 或 `{"ok":false,"error":"..."}`。
- 系统状态、Want、`APP_ARGS` 的完整协议与字段表见 `OHOS_SystemState_And_LaunchArgs_DevGuide.md`。
- `libwlhost.so` 另导出独立 C 符号 `wlhost_print_submit(const char* json)`（不在 NAPI 模块中；Pascal `OSPrinters` 通过 `dlsym` 调用），它把打印请求经窗口事件 TSFN 交给 `PrintBridge.ets`。模板的 `Index.ets` 必须把 `setWindowEventCallback` 的事件先交给 `PrintBridge.handleWindowEvent(json)`，并确保 `EntryAbility.onCreate` 调用 `PrintBridge.setContext(this.context)`。
- `libwlhost.so` 还导出 ABI v6 host 槽位实现 `HostShowFilePicker` / `HostFileIo`（C 导出，经 `lcl_bridge_init` 填入 `WlHostApi.show_file_picker` / `file_io`）。模板 `Index.ets` 的 `aboutToAppear` 调用 `HostBridge.register()` 注册命令回调，`EntryAbility.onCreate` 调用 `HostBridge.setContext(this.context)`；若使用旧版 `entry` 覆盖层未同步这 4 个新 ets 文件或上述两处调用，`TOpenDialog` / `TOHOSFileStream` 会立即返回取消/报错。

---

## 8. 常见问题排查

| 现象 / 报错 | 可能原因 | 处理 |
|---|---|---|
| 启动后长时间停在启动幕布、约 6 秒后幕布揭示但界面空白，或显示 `启动失败: ...` | 应用库加载或启动失败 | 查 hilog：`Pascal thread: dlopen lib<name>.so failed`（库缺失 / 名称不符）、`dlsym RunMain/MainProc in libxxx.so failed`（未导出入口）、`start: invalid appLibName ...`、`start failed: ...`；查看 `$HOME/lcldiag.log` |
| `启动失败: bad app lib` | `APP_LIB_NAME` 非法（为空、超过 64 字符或含 `[A-Za-z0-9_]` 以外字符） | 修正 `AppConfig.APP_LIB_NAME` 并重新构建 HAP |
| `dlsym RunMain/MainProc ... failed` | Pascal 库没有导出 `RunMain` / `MainProc`，或 `APP_LIB_NAME` 与 `PASCAL_NAME` 不一致导致加载了旧库 / 别的库 | 确认 `exports RunMain;`（或 `MainProc`）；确认 `APP_LIB_NAME == PASCAL_NAME == library 名`；重新构建 HAP |
| HAP 中缺少新的 `lib<name>.so` 或仍是旧库 | 复制步骤未执行 / `entry/libs` 未更新 / 打包了旧产物 | 检查 `entry/libs/<abi>/lib<name>.so` 时间戳；删除 `entry/.cxx` 与 `entry/build` 重新构建；用 §4.7 的校验命令查看 HAP 内容 |
| 日志没有 `app dirs: ...` 或 `cwd=` 为空、`chdir(...) failed` | `resources/resfile/` 不存在或为空（模板自带的 `resfile/README.txt` 被删 / 未合并进来），`ctx.resourceDir` 返回空串 | 按 §4.3 恢复占位文件后重新打包 |
| 中文显示为 `?` 或乱码 | 未设置 UTF-8 代码页 | 源文件加 `{$codepage utf8}`，`RunMain` 开头先执行 `DefaultSystemCodePage := CP_UTF8`；不要在此之前拼接中文 AnsiString |
| hvigor 报 `Unexpected end of JSON input` | 上次构建异常中断，`entry/build/.../build_info.json` 损坏 | 删除 `entry/build` 后重新构建 |
| 启动或操作后崩溃 / 无响应，日志出现 `lcl_bridge_init ... version mismatch` / 返回 `-1`（或表为空 / 缺槽位返回 `-2`） | `libwlhost.so` 与 `lib<app>.so` 的桥接 ABI 版本不一致（使用了不同版本的 `wayland/` 或宿主库），或宿主表缺少必需槽位 | 使用同版本的 `wayland/` 重建 Pascal 库，并保持 `entry/libs/<abi>/libwlhost.so` 为 ABI v6；如需自行重建宿主库见 §10 |
| 需要修改 / 升级 `libwlhost.so`（NAPI、合成器、字体桥、桥接 ABI 等） | 模板本身不重编 C++ 宿主 | 在发布包 `../lib_wlhost` 修改并运行 `build_all.bat`，把 `build\<abi>\libwlhost.so` 成对复制到 `entry/libs\<abi>\`，同时同步 `wayland/` 与 `types/libwlhost/Index.d.ts`，详见 §10 与 [`../lib_wlhost/README.md`](../lib_wlhost/README.md) |
| 剪贴板读取失败 | `ohos.permission.READ_PASTEBOARD` 是受限权限，模板在 `module.json5` 中默认注释掉，`EntryAbility` 启动时请求失败会被 catch（不阻塞启动） | 需要剪贴板读取时按 DevGuide §10 说明声明权限并配置签名 ACL；写入 / Wayland selection 路径不依赖该权限 |
| 收不到系统状态 / 主题不跟随系统 | 未通过 `WLSystemPump` 拉取；或 TyControls 未设置 `TySystemModeHook` | 确认按 §4.6 调用了 `WLSystemMarkReady` + `WLSystemPump`（80 ms 定时器由 widgetset 自动触发）；主题见 §9 |
| 点击打印无反应 / 无系统打印界面 | 应用库未 `uses OSPrinters`（`Printer` 仍是 LCL 默认的无打印实现）；或 `libwlhost.so` 过旧没有 `wlhost_print_submit`；或 `entry` 的 `PrintBridge.ets` / `Index.ets` / `EntryAbility.ets` 未同步 | 确认 OHOS 分支 `uses Printers, OSPrinters, PrintersDlgs` 且 `-Fu <发布包>/wayland` 在 LCL 路径前；用 `llvm-nm -D entry/libs/<abi>/libwlhost.so` 确认 `wlhost_print_submit`；查 hilog `LCLPrint` / `wlhost_print_submit: queued` 日志；详见 DevGuide §6.6 与 §12 |
| 打印页面内容被裁切 / `Printer.PageWidth=0` | 坐标超出 300 DPI 页面（A4 垂直 2479×3508 像素）；或旧版 `OSPrinters.DoResetPrintersList` 未调用 `inherited` 导致 `Refresh` 后 `Printers.Count=0` | 使用当前发布包 `wayland/osprinters.pas`；按 `Printer.PageWidth/PageHeight` 布局内容；`Printer.Refresh` 后可读取 `Printer.Printers.Count` 验证 ≥1 |
| 关闭系统打印预览后收到 `cancel` | 设备无打印机，仅"另存为 pdf"；系统保存后不关闭预览，关闭时上报原生 `subState:5`（`PREVIEW_ABILITY_DESTROY_FOR_CANCELED`），`PrintBridge` 映射为 `cancel` | 预期行为；接入真实打印机/添加系统打印机后由 `PRINT_TASK_SUCCEED(1)` / `PrintTask.on('succeed')` 上报 `succeed` |
| 点击 Open/Save 无系统界面或立即返回取消 | 发布包 `wayland/` 未包含 `ohosfileio.pas` / `customdrawnwsdialogs.pas`（旧版）；或 `libwlhost.so` 过旧无 `HostShowFilePicker` / `HostFileIo`；或模板 `Index.ets` / `EntryAbility.ets` 未同步 `HostBridge.register()` / `setContext` | 使用当前 `wayland/` 与 `entry/`；`llvm-nm -D entry/libs/<abi>/libwlhost.so` 应看到 `HostShowFilePicker` / `HostFileIo`；查 hilog `LCLBridge: host command callback registered`、`show_file_picker: req=…`、`LCLPicker: …` |
| 系统文件选择器取消后日志 `code=0 uris=0` / `picker: empty result` | 旧版 `FilePicker.ets` 未归一化 API 24 的空结果 | 使用当前 `FilePicker.ets`（`code===0 && uris.length===0 → -1`）；预期 `picker result req=N code=-1`、`UserChoice=mrCancel` |
| 多选只返回 1 个文件 | 系统 Picker 普通单击为单选，未进入复选模式 | 长按文件行 → 菜单“多选”（或工具栏/空白处菜单“多选”）进入复选模式后逐个勾选；确认 `TOpenDialog.Options` 含 `ofAllowMultiSelect`（日志 `max=100`） |
| `TOHOSFileStream` 抛 `EStreamError` / `file_io: timeout` | URI 不是 picker 授权返回 / 句柄失效 / JS 线程阻塞超过 30 s | 查看 hilog `LCLFileIo` / `file_io:` 与 lcldiag；确认 `Uses ohosfileio`；不要把慢速大文件读写放在 UI 线程；仅需普通路径时用 `WLUriToLocalFile` 复制到沙箱 |

---

## 9. 进阶：系统状态、Want 与主题

完整 API 与字段表见 `OHOS_SystemState_And_LaunchArgs_DevGuide.md`，这里只列最小接入方式。

**状态变化回调**（UI 线程执行）：

```pascal
uses ..., lcl_ohos_system;

procedure TMainForm.HandleSystemState(AFlags: LongWord; const AChangedKeys: array of string);
var
  S: TWLSystemState;
begin
  S := WLSystemGetState;
  if (AFlags and CFG_CHANGED_THEME) <> 0 then
  begin
    { 刷新自绘 chrome / TyControls 样式 }
  end;
  if (AFlags and CFG_CHANGED_POWER) <> 0 then
  begin
    if WLSystemHasKey('power.batteryLevel') then
      Caption := Format('Battery %d%%', [S.Power.BatteryLevel]);
  end;
end;

// 在主窗体创建前（或初始化段）注册
WLSystemSetOnStateChange(@HandleSystemState);
```

- 数值 / 布尔键在未知时不写入状态表，请先用 `WLSystemHasKey('power.batteryLevel')` 判断，不要直接把默认 `0` / `False` 当作真实值。
- 没有专用 `CFG_CHANGED_*` 位的字段（如 `storage.*`）通过 `AChangedKeys` 通知。

**冷 / 热启动 Want**：

```pascal
procedure TMainForm.HandleWant(const AWant: TWLWantInfo);
begin
  if AWant.Valid and (AWant.Uri <> '') then
  begin
    { 处理 AWant.Uri；AWant.ParametersJson 为清洗后的 JSON 对象文本 }
  end;
end;

WLSystemSetOnWant(@HandleWant);
if WLSystemHasLastWant then
  HandleWant(WLSystemGetLastWant);
```

**TyControls 跟随系统主题**（不修改 TyControls 源码）：

```pascal
uses ..., tyControls.StyleModel, lcl_ohos_system;

function LCLOHOSSystemModeHook: string;
begin
  if WLSystemHasKey('cfg.theme') and
     ((WLSystemState.Config.Theme = 'dark') or (WLSystemState.Config.Theme = 'light')) then
    Result := WLSystemState.Config.Theme
  else
    Result := '';
end;

initialization
  TySystemModeHook := @LCLOHOSSystemModeHook;
```

**打印任务结果回调**（与系统状态共用事件队列，独立 `kind:"print"`，UI 线程执行）：

```pascal
uses ..., Printers, OSPrinters, PrintersDlgs;

procedure TMainForm.HandlePrintResult(AJobId: Integer; const AState, AError: string);
begin
  // AState: submitted | succeed | fail | cancel | block | closed | error
  StatusBar1.SimpleText := Format('Print %d: %s %s', [AJobId, AState, AError]);
end;

// 注册（或用 TOHOSPrinter(Printer).OnPrintJobResult := @HandlePrintResult）
TOHOSPrinter(Printer).OnPrintJobResult := @HandlePrintResult;
```

- 也可直接调用 `WLSystemSetOnPrintResult(@Handler)`（`TWLPrintJobResult` 含 `JobId` / `Ok` / `State` / `Error`）；`OSPrinters` 初始化时已注册到 `TOHOSPrinter.HandlePrintResult`。
- `Printer.Printers` / `WLSystemGetPrinter` 返回的 `TWLPrinterEntry` 已含 `Description` / `PageSizes` / `ColorModes` / `DuplexModes` / `Orientations` / `Preferences` 摘要，可用于填充打印设置界面。

**文件选择器结果回调**（低层，`kind:"picker"`，UI 线程执行；通常直接用 `TOpenDialog` / `TSaveDialog` 即可）：

```pascal
uses ..., lcl_ohos_system, ohosfileio;

procedure TMainForm.HandlePickerResult(const AResult: TWLFilePickerResult);
begin
  // AResult.ReqId / AResult.Uris / AResult.Code（0 成功，-1 取消，-2 错误）
end;

WLSystemSetOnPickerResult(@HandlePickerResult);
// 注意：ohosfileio 初始化时已注册 WLPickerResultDispatch（供 WLFilePickerPoll 使用）；通常无需自行注册，
// 若覆盖它需自行把结果分发给 WLFilePickerPoll，否则 TOpenDialog / TSaveDialog 收不到结果。
```

- `TOHOSFileStream` 的完整示例（Open / Save / 复制到沙箱）见 §4.6；`WLFileIoStat(uri, size)`、`WLFileIoDelete(uri)` 等低层函数也在 `ohosfileio.pas` 中声明。

更多内容（`APP_ARGS` 宏展开细节、Want v2 字段、全部 `cfg.* / time.* / display.* / input.* / env.* / power.* / net.* / storage.* / device.* / printer.*` 字段及变化标志、应用目录约定、权限与隐私、ABI 同步检查清单、打印桥协议与状态映射、文件选择器与文件流协议）请直接查阅 `OHOS_SystemState_And_LaunchArgs_DevGuide.md`（打印见 §6.6，文件选择器 / 文件流见 §6.7）。

---

## 10. 更新或重新构建 libwlhost.so

模板中的 `entry/libs/arm64-v8a/libwlhost.so` 与 `entry/libs/x86_64/libwlhost.so` 是发布包提供的预编译宿主库（桥接 ABI v6，已静态并入 Wayland server 与 libffi，已 strip）。本模板的 hvigor / CMake 构建只交叉编译 Pascal 应用库，**不会**重编 C++ 宿主。

宿主库的完整源码与独立构建脚本位于发布包的 `../lib_wlhost/`（说明见 [`../lib_wlhost/README.md`](../lib_wlhost/README.md)）。如需修改或升级宿主侧能力（NAPI、合成器、渲染器、剪贴板、字体桥、系统状态通道、桥接 ABI 等）：

1. 在 `../lib_wlhost/` 中修改源码：`napi_init.cpp`、`wayland/*.cpp`、`lclfontshim.cpp/.h`、`lcl_bridge.h` 等。
2. 在该目录运行批处理（需要 DevEco SDK 自带的 BiSheng 工具链与 MSYS2 / Git bash，仅用于 libffi `configure`）：
   - `build_all.bat`（arm64-v8a + x86_64），或 `build_libwlhost_arm64.bat` / `build_libwlhost_x86_64.bat` 单独构建；
   - 产出 `build\arm64-v8a\libwlhost.so`（1,125,664 字节，已 strip）与 `build\x86_64\libwlhost.so`（1,086,216 字节，已 strip），同目录另有 `libwlhost.unstripped.so` 与 `build.log`。
3. 把两个 ABI 的输出**成对**复制到模板的 `entry/libs/`：

   ```text
   ../lib_wlhost/build/arm64-v8a/libwlhost.so  ->  entry/libs/arm64-v8a/libwlhost.so
   ../lib_wlhost/build/x86_64/libwlhost.so     ->  entry/libs/x86_64/libwlhost.so
   ```

4. 保持两端接口同步：
   - 若改动桥接 ABI（`lcl_bridge.h` 的 `WL_BRIDGE_VERSION`、`WlClientApi` / `WlHostApi` / `WlWindowMetrics` 字段或顺序），必须同步修改 `wayland/`（`lcl_ohos_bridge.pas` 的 `TWLClientApi` / `TWLHostApi` / `TWlWindowMetrics` 与 `SizeOf` 断言；`WL_BRIDGE_VERSION` 当前为 6，不一致时 `lcl_bridge_init` 返回 `-1` 并记录 version mismatch），并重新编译两个 ABI 的 Pascal 库。
   - 若 NAPI 导出有变化，同步 `entry/src/main/cpp/types/libwlhost/Index.d.ts`。
5. 重新构建并安装 HAP，确认日志 `lcl_bridge_init OK (v6 flushed=...)` 与 `renderer id=1 backend=egl`。
