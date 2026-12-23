# LCL-Wayland-OHOS — Lazarus LCL Wayland OHOS 适配框架

`LCL-Wayland-OHOS` 把 Lazarus / Free Pascal 的 LCL 应用（CustomDrawn Wayland widgetset + TyControls）以原生 `.so` 的形式嵌入 HarmonyOS HAP：应用进程内运行一个嵌入式 Wayland compositor，由 OHOS 宿主库 `libwlhost.so` 把 LCL 窗体映射为 OHOS 原生主窗口 / 子窗口，并提供原生输入法、系统状态、Want 启动参数、启动画面、Printer4Lazarus 兼容打印等系统集成能力。应用界面仍然是 Pascal（Lazarus 工程），不需要为每个控件编写 ArkTS。

- Wayland Widgetset 使用 秋风 移植的 lazarus-Wayland-Widgetset（https://github.com/szlbz/lazarus-Wayland-Widgetset），并在本框架中完成了 OHOS 适配与增强。
- 使用 ATCom 的 TyControls（https://github.com/TyControls/TyControls）在 OHOS 下体验极佳。
- 其它依赖：Lazarus 4.8 / FPC 3.3.1、BGRABitmap、libwayland-server（静态并入宿主库）、libffi，以及 OHOS NDK（NativeWindow / EGL / GLES3 / NAPI / Drawing / Pasteboard / UDMF 等）。

## 目录

1. [框架原理](#1-框架原理)
2. [已适配的 OHOS 能力](#2-已适配的-ohos-能力)
3. [发布包内容与目录结构](#3-发布包内容与目录结构)
4. [环境要求](#4-环境要求)
5. [快速开始](#5-快速开始)
6. [运行时流程](#6-运行时流程)
7. [应用配置速查](#7-应用配置速查)
8. [文档索引](#8-文档索引)
9. [已知限制与后续计划](#9-已知限制与后续计划)

---

## 1. 框架原理

LCL 负责控件树、布局、消息和业务语义；CustomDrawn 负责把每个控件画成软件位图；Wayland 后端负责把这些位图合成成一张窗体表面，再通过 wl_shm/EGL 上屏。

**LCL-Wayland-OHOS 框架核心链路（Pascal 侧渲染）：**

```text
LCL 控件
  -> TCDWS...（WS 层）创建 TCDWinControl / 注入 TCDControl
  -> Invalidate -> TCDWidgetSet.InvalidateRect -> PendingDraw
  -> WLPaintAllPending
     -> WLPaintForm
        -> RenderForm
           -> DrawFormBackground
           -> LCLSendPaintMsg（TGraphicControl / 窗体自身）
           -> RenderChildWinControls
              -> RenderWinControl
                 -> 控件自己的 TLazIntfImage / TLazCanvas
                 -> LCLSendPaintMsg（控件 / 注入的 TCDControl）
                 -> CanvasCopyRect 到窗体图像
        -> FullImage = 客户区 + CSD + 菜单 + 边框 + 阴影
        -> damage 比较
        -> wl_shm pool -> wl_surface.attach/damage/commit
        -> wl_surface.frame 节流
```

**OHOS 侧上屏：**

```text
wl_surface.commit（wl_shm buffer）
  -> 嵌入式 compositor（libwlhost.so，libwayland-server 静态并入）
  -> 该 Wayland 窗口的 OH_NativeWindow（XComponent surface）
  -> EglPresenter：wl_shm 帧上传 GL 纹理后经 EGL 呈现（默认）
     或 ShmRenderer：CPU 拷贝 + FlushBuffer（LCL_WL_RENDERER=shm 或 EGL 初始化失败时回退）
  -> 呈现后发 wl_surface.frame 回调，节流下一帧
```

### 1.1 运行时分层

```text
┌──────────────────────────────────────────────────────────────────────────┐
│ ArkTS（HAP 侧，entry/src/main/ets）                                       │
│  EntryAbility（主窗口，singleton）   WindowAbility（次级主窗口，multiton）  │
│  pages/Index、pages/Window（XComponent + 输入 / IME）                     │
│  WindowRegistry（waylandId → WindowStage / 子窗口）                       │
│  LclSystemState（系统状态采集）   LclWant（Want v2）                       │
│  PrintBridge（print.print / PrintDocumentAdapter / 打印结果回传）          │
│  HostBridge / FilePicker / FileIo（系统文件选择器 / 文件流）               │
└───────────────────────────────────┬──────────────────────────────────────┘
                                    │ NAPI（模块名 wlhost，24 个导出）
┌───────────────────────────────────▼──────────────────────────────────────┐
│ libwlhost.so（OHOS 宿主库，entry/libs/<abi>/libwlhost.so）                 │
│  napi_init.cpp：start/stop、输入、窗口、系统状态队列、printResult、APP_ARGS │
│  setHostCommandCallback / notifyFilePickerResult / notifyFileIoResult     │
│  独立 C 导出 wlhost_print_submit（Pascal → 窗口事件 TSFN → PrintBridge）    │
│  v6 槽位 HostShowFilePicker / HostFileIo（文件选择器 / 文件 I/O 桥）        │
│  PascalThreadMain：dlopen("lib<APP_LIB_NAME>.so") → RunMain / MainProc     │
│  WaylandServer：嵌入式 compositor（libwayland-server 静态并入）             │
│  WindowHost：每个 Wayland 窗口一个 OH_NativeWindow + 渲染器                │
│  lclfontshim：基于 native_drawing 的文本测量 / 排版 / 渲染桥                │
│  wl_compositor / wl_shm / wl_output / wl_seat / xdg-shell /              │
│  zwp_text_input_manager_v3 / wl_data_device_manager / EGL / GLES3        │
└───────────────────────────────────┬──────────────────────────────────────┘
                                    │ AF_UNIX + SCM_RIGHTS（Wayland 协议）
                                    │ 反向桥 lcl_bridge_init（ABI v6）
┌───────────────────────────────────▼──────────────────────────────────────┐
│ lib<PASCAL_NAME>.so（FPC/LCL 应用库，如 libdemo.so / liblclwayland.so）     │
│  CustomDrawn Wayland widgetset（wayland/ 源码）+ LCL + TyControls          │
│  customdrawn_waylandproc / lcl_ohos_bridge / lcl_ohos_system / …           │
│  ohosfileio（TOHOSFileStream / picker 辅助）/ customdrawnwsdialogs（文件框）│
│  OSPrinters（TOHOSPrinter）/ PrintersDlgs（TPrintDialog 等）               │
│  TForm / TDialog / 菜单 / 下拉框 / 控件树 / 业务逻辑                       │
└──────────────────────────────────────────────────────────────────────────┘
```

宿主与 Pascal 库之间是**双向桥**：

- HAP → Pascal：`libwlhost.so` 在 Pascal 线程中 `dlopen("lib<APP_LIB_NAME>.so")` 后调用 `RunMain(argc, argv)`（优先），找不到时回退调用无参 `MainProc()`。
- Pascal → 宿主：Pascal 侧 `WLBridgeConnect` 打开 `libwlhost.so` 并调用 `lcl_bridge_init(6, clientApi, hostApi)`，交换两张 C-ABI 函数表（`WlClientApi` 64 字节 / `WlHostApi` 208 字节 / `WlWindowMetrics` 68 字节）。宿主表提供窗口 resize / decor / move、窗口度量、用户目录、剪贴板、字体测量与段落排版、`take_event`、`show_file_picker` / `file_io` 等；客户端表向宿主提供系统状态推送 `system_state_update`、文件选择器结果 `file_picker_result`、文件 IO 结果 `file_io_result` 以及为托盘 / 拖放预留的槽位。两端通过 `WL_BRIDGE_VERSION` 严格配对，**`libwlhost.so` 与 `lib<APP>.so` 必须使用同一版本的 `wayland/` 源码成对构建**。
- 打印扩展：宿主独立 C 导出 `wlhost_print_submit(json)`（Pascal `lcl_ohos_bridge.pas` 通过 `dlsym` 可选解析，旧宿主库缺失时打印后端以错误结果降级而不是崩溃）与 NAPI `printResult(jobId, state, ok, error)`；打印结果以独立 `{"v":1,"kind":"print",…}` 信封进入同一事件队列，由 Pascal `WLSystemPump` 分派给 `WLSystemSetOnPrintResult` / `TOHOSPrinter.OnPrintJobResult`，不占系统状态的 `seq`/`rev`。
- 文件选择器与文件流：`TCDWSFileDialog.ShowModal`（`TOpenDialog` / `TSaveDialog`）经 v6 槽位 `show_file_picker` → NAPI 回调 `setHostCommandCallback` → `FilePicker.ets`（Document / Photo / Audio / DocumentSave，无需权限）→ `notifyFilePickerResult` 入队（`kind:"picker"`）→ Pascal `WLSystemPump` → `ohosfileio.pas`（120 s 超时，取消/迟到结果安全丢弃）；`TOHOSFileStream` 经 v6 槽位 `file_io` → `HostFileIo` 同步等待 → `FileIo.ets`（`fs.*Sync`，单次 ≤1 MiB，30 s 超时）→ `notifyFileIoResult` 唤醒；`WLUriToLocalFile` 把 `file://` URI 复制到沙箱缓存供普通 `TFileStream` 使用。

### 1.2 窗口映射规则

| Wayland 窗口 | LCL 形态 | OHOS 形态 | 创建方式 |
|---|---|---|---|
| 主 toplevel（id=1） | `Application.MainForm`，可调尺寸 | 应用主窗口 | 主 `EntryAbility`（`launchType: "singleton"`）的默认 `WindowStage` |
| 其他可调尺寸 toplevel | `bsSizeable` / `bsSizeToolWin`（含可调尺寸对话框） | 新的应用主窗口 | `WindowAbility`（`launchType: "multiton"`、`exported: false`）+ `startAbility()` |
| 固定尺寸 toplevel | `bsNone` / `bsSingle` / `bsDialog` / `bsToolWindow`（widgetset 上报 `min == max` 且非零） | 子窗口（无装饰、可模态、尺寸固定） | `windowStage.createSubWindowWithOptions()` |
| `xdg_popup` | 菜单、下拉框、提示 | 子窗口（无装饰、非模态、固定位置与大小） | `windowStage.createSubWindowWithOptions()` |

每个 Wayland 窗口对应独立的 OHOS 窗口（主窗口或子窗口）、独立的 `OH_NativeWindow` 与渲染器，输入按 `waylandId` 路由。`bsNone`（客户端自绘标题栏 CSD）会让宿主隐藏系统窗口按钮；标题栏拖动、双击最大化 / 还原、系统最大化 / 恢复、固定对话框与弹窗挂到父窗口均已接通。

---

## 2. 已适配的 OHOS 能力

| 领域 | 能力说明 |
|---|---|
| 多窗口 | 主窗口（`EntryAbility`，singleton）；可调尺寸窗体各自成为 OHOS 主窗口（`WindowAbility`，multiton）；菜单 / 下拉框 / 固定对话框为 OHOS 子窗口；模态 / 非模态；主窗口与次级主窗口的输入焦点和 IME 独立路由；关闭次级主窗口时触发 LCL 关闭查询。 |
| 窗口几何与装饰 | 窗口度量桥（内容区原点、工作区、窗口矩形、屏幕尺寸、最大化状态，`WlWindowMetrics`）；窗口模式（非最大化）下对话框 / 消息框正确居中于父窗口并跟随窗口位置；系统最大化 / 恢复；标题栏拖动移动窗口（`xdg_toplevel.move` → `moveWindowToGlobal`）；TyControls 自绘标题栏拖动与双击最大化 / 还原。 |
| 渲染与 HiDPI | 按物理像素渲染，widgetset 声明真实显示 PPI 并启用 hinting；`Application.Scaled := True` 按 96-DPI 设计尺寸缩放 LFM；每窗口 `EglPresenter`（默认）或 `ShmRenderer`（`LCL_WL_RENDERER=shm` 强制 / EGL 失败回退）；damage 局部刷新；wl_shm 帧直接上传 GL 纹理（帧租约防缓冲提前释放）；`wl_surface.frame` 节流；首帧就绪协议（`frameReady`）。 |
| 输入 | 鼠标、触摸、滚轮（`wl_pointer`）；物理键盘（OHOS keycode → evdev，`KeyMap.ets`）；统一修饰键状态 Alt / Ctrl / Shift / Super（`ModifierState.ets`）；Alt+字母菜单快捷键；软键盘按需弹出；主窗口 / 次级窗口 / 子窗口的指针与键盘焦点跟随 OHOS 窗口焦点。 |
| 输入法（IME） | 服务端实现 `zwp_text_input_manager_v3`（`text_input.cpp`），ArkTS `ImeBridge.ets` 接入 OHOS 系统输入法（attach、commit、delete、Enter / Backspace 与物理按键去重）；支持主窗口、次级主窗口与可编辑控件（含 TyControls 自绘编辑框）；当前无内联预编辑（见 §9）。 |
| 文本与字体 | `customdrawnwaylandfont.pas`（EasyLazFreeType）处理常规字体；OHOS 侧由 `lclfontshim.cpp`（`native_drawing`）+ `customdrawnwaylandfont_ohos.pas` 补齐 TTC / OTF / CFF / 非 BMP 字形；系统字体扫描、缺字回退与字体对话框修复；段落排版（Phase 3：换行、省略号、双向 / RTL、簇命中、光标边界、整段测量与绘制，`wlohostextlayout.pas`）供 TyControls 使用。 |
| 系统状态通道（ABI v6） | ArkTS `LclSystemState.ets` 采集 `cfg.* / time.* / display.* / input.* / env.* / power.* / net.* / storage.* / device.* / printer.*` → `wlhost.notifySystemState(json)` → C++ FIFO（单条 ≤ 64 KiB、≤ 256 条 / 2 MiB）→ `lcl_bridge_init` 初始化 flush + 运行期 `take_event` 拉取（UI 线程 80 ms `WLSystemPump`）→ Pascal `WLSystemState` / `WLSystemGetState` / `WLSystemHasKey`，变化回调 `WLSystemSetOnStateChange` 携带 `CFG_CHANGED_*` 位掩码与 `ChangedKeys`。 |
| 启动与 Want | `LclWant.ets` 发布冷 / 热启动 Want v2（`source`、启动 / 退出原因、9 个基础字段、清洗后的 `parameters`）；`APP_ARGS` + `%want.<field>%` 宏由宿主在 `RunMain` 分支展开为 `argv[1..N]`；Pascal 侧 `WLSystemGetLastWant` / `WLSystemHasLastWant` / `WLSystemSetOnWant`、`WLSystemArgv0` / `WLSystemArgCount` / `WLSystemArg` / `WLSystemArgValue`。 |
| 应用目录与沙箱 | `wlhost.setSandboxPaths(...)` 传入 9 个应用目录；宿主设 `HOME = filesDir`、`chdir(resourceDir)`（OHOS 上即 `.../resources/resfile`）并同步 `PWD`、`TMPDIR = tempDir`；`argv[0] = <resourceDir>/lib<app>.so`；Pascal `WLGetUserDir` 取下载 / 文档目录。 |
| 剪贴板 | Wayland `wl_data_device_manager`（`data_device.cpp`）+ OHOS 系统 pasteboard 回退（`libpasteboard.so` / `libudmf.so`）；Pascal 侧 `WLClipboardGetText` / `WLClipboardSetText`。 |
| 启动画面与防闪烁 | 不透明主题色启动幕布 + 可选品牌启动画面（Logo / 标题 / 副标题 / LoadingProgress，最短显示 300 ms、160 ms 淡出）；`STARTUP_SPLASH_ENABLED`、`STARTUP_USE_HAP_WINDOW_RECT` 两个开关；`hvigorfile.ts` 的 `startupConfigSync` 插件在每次构建时同步 `start_window.json`（`REQUIRED_SHOW` / `REQUIRED_HIDE`）与 `start_window_background` 颜色；`start()` 失败（如库名非法）时在幕布上显示错误文本，不再出现空黑 XComponent。 |
| 打印（Printer4Lazarus 兼容） | `wayland/osprinters.pas`（`TOHOSPrinter` / `TOHOSPrinterCanvas`）在 `Printer4Lazarus` 的 `TPrinter` 接口下实现 OHOS 打印后端：`Printer.Printers` 取自 `WLSystemState.Printer`，`Printer.Title / Copies / Orientation / PaperSize（A4/Letter/Legal/自定义）/ BeginDoc / NewPage / EndDoc / Abort` 等按 LCL 约定工作；每页在离屏 `TLazIntfImage + TLazCanvas` 上按 300 DPI 绘制（矩形 / 圆角 / 椭圆 / 折线 / `StretchDraw` 位图 / `TextOut` / `TextRect` 自动换行与省略、`TextExtent` / `GetTextMetrics`，中文与复杂文本复用 `WlDrawText` 字体链），`EndPage` 编码 JPEG（质量 88）写入 FCL-PDF 多页文档，`EndDoc` 保存 `$HOME/print/wlprint_<yyyymmdd-hhnnss>_<jobId>.pdf` 后经 `wlhost_print_submit` → ArkTS `PrintBridge.ets` 调 `print.print(title, PrintDocumentAdapter, PrintAttributes, ctx)`（份数 / 页范围 / 方向 / 颜色 / 双面 / 纸张 → `PrintAttributes`；失败回退 `print.print(files, ctx)`），`PrintDocumentAdapter.onStartLayoutWrite` 把 PDF 分块写入系统 fd，`onJobStateChanged` / `PrintTask` 状态经 `printResult` 回传 Pascal `OnPrintJobResult(jobId, state, error)`；终态清理临时 PDF、启动时清理残留；`wayland/printersdlgs.pp` 提供纯代码构建的 `TPrintDialog` / `TPrinterSetupDialog` / `TPageSetupDialog`；`printer.<n>.description/pageSizes/colorModes/duplexModes/orientations/preferences` 状态摘要同步补齐。 |
| 系统文件选择器 | `wayland/customdrawnwsdialogs.pas` + `ohosfileio.pas` 实现 `TOpenDialog` / `TSaveDialog`（`TCDWSFileDialog.ShowModal`）：按过滤器后缀/对话框类型映射 Document / Photo / Audio / DocumentSave 四类系统 picker（无需权限），`ofAllowMultiSelect` → `max=100`；`FilePicker.ets` 调用 `DocumentViewPicker` / `PhotoViewPicker` / `AudioViewPicker`，取消（含 API 24 空数组）归一化为 `code=-1`；结果经 `notifyFilePickerResult` → `kind:"picker"` 信封 → Pascal `WLSystemPump`，`ShowModal` 在 UI 线程等待（`Application.ProcessMessages`，默认 120 s 超时 `WLFilePickerTimeoutMs`），取消/超时/错误保持 `UserChoice=mrCancel`、迟到结果丢弃。 |
| 文件流 `TOHOSFileStream` | `wayland/ohosfileio.pas` 的 `TOHOSFileStream`（`TStream`）直接对 picker 返回的 `file://` URI 随机读写：OPEN/READ/WRITE/TRUNCATE/FSYNC/CLOSE/STAT/DELETE 经 v6 槽位 `file_io` → `HostFileIo` 同步等待 → `FileIo.ets`（`fs.*Sync`，句柄表，单次 ≤1 MiB 自动分块，30 s 超时）→ `notifyFileIoResult` 唤醒；`fmCreate→CREATE|TRUNC|READ_WRITE`；`WLUriToLocalFile` 可把 URI 复制到沙箱缓存供普通 `TFileStream`/第三方库使用（`WLUriToPath` 仅解码 URI，不保证路径可直接打开）。 |
| 宿主桥隔离 / 非 OHOS 目标 | OHOS 专属逻辑集中在 `lcl_ohos_bridge.pas`（反向宿主桥与 ABI 断言，仅 `-dOHOS` 编译）、`lcl_ohos_system.pas`（只依赖 FPC RTL）、`ohosfileio.pas`（只依赖 FPC RTL，非 OHOS 编译为桩）、`customdrawnwaylandfont_ohos.pas`、`wlohostextlayout.pas`、`lclfontshimtypes.pas`；`customdrawn_waylandproc.pas` 只保留平台中立门面，非 OHOS 编译为 no-op / 回退，非 OHOS 目标不引入 `libwlhost.so` 与 `libnative_drawing.so`。 |

---

## 3. 发布包内容与目录结构

```text
LCL-Wayland-OHOS/
├── README.md                  本文件：框架总览、原理、能力清单、文档索引
├── wayland/                   OHOS 适配后的 LCL Wayland widgetset 源码
│                              
├── lcl-ohos-template/         HAP 工程模板
│   ├── README.md              模板使用说明：从新建工程到构建、安装、排障
│   ├── OHOS_SystemState_And_LaunchArgs_DevGuide.md
│   │                          系统状态通道、Want、启动参数、应用目录、权限、排查（ABI v6）
│   └── entry/                 覆盖合并到 DevEco 新建工程的 entry 目录
│                              （含已预编译的 libwlhost.so 与 PrintBridge.ets 等适配层源码）
├── demo/                      TyControls v3.0.5 中的 demo 例子
└── lib_wlhost/                OHOS 宿主库 libwlhost.so 的源码与独立构建脚本
    ├── README.md              宿主库结构、构建方法、ABI / 产物验证与替换说明
    ├── build_all.bat / build_libwlhost_arm64.bat / build_libwlhost_x86_64.bat / build_libwlhost.bat
    ├── configure_libffi_aarch64.sh / configure_libffi_x86_64.sh
    ├── napi_init.cpp / lcl_bridge.h / lclfontshim.cpp / lclfontshim.h
    ├── wayland/               宿主侧 C++ compositor 源码（含生成的协议源码 / 头文件）
    ├── third_party/           wayland 与 libffi 3.4.6 源码
    └── build/                 执行 build_*.bat 后生成（arm64-v8a / x86_64 的 libwlhost.so 等）
```

- `wayland/`：编译 Pascal 应用库时的 `LCL_WAYLAND_PASCAL_DIR`。内容即源工程的 `pascal/wayland`（OHOS 适配后的 widgetset，含 `lcl_ohos_bridge.pas`、`lcl_ohos_system.pas`、`ohosfileio.pas`（unit `ohosfileio`，`TOHOSFileStream` / picker 辅助 / URI 工具）、`customdrawnwsdialogs.pas`（文件对话框 `ShowModal`）、`osprinters.pas`（unit `OSPrinters`，Printer4Lazarus 的 OHOS 打印后端）、`printersdlgs.pp`（unit `PrintersDlgs`，打印对话框）、`customdrawnwaylandfont_ohos.pas`、`wlohostextlayout.pas`、`lclfontshimtypes.pas`、Wayland 协议与 WS 映射单元等）。应用 `uses ohosfileio`、`uses Printers, OSPrinters, PrintersDlgs` 即可（`-Fu wayland` 顺序放在 LCL 路径之前），详见模板 README 与 DevGuide §6.6 / §6.7。源文件头部的作者署名（秋风 / Qiufeng，Wayland Widgetset Maintainer）与上游版权声明请保留。
- `lcl-ohos-template/entry/libs/<abi>/libwlhost.so`：预编译的 OHOS 宿主库（`arm64-v8a` 1,125,664 字节、`x86_64` 1,086,216 字节，含 `printResult` / `wlhost_print_submit` 以及文件选择器 / 文件流桥 `HostShowFilePicker` / `HostFileIo` 与 `setHostCommandCallback` / `notifyFilePickerResult` / `notifyFileIoResult`）。它已静态包含 Wayland server、`wl_compositor` / `wl_shm` / `wl_output` / `wl_seat`、xdg-shell、`zwp_text_input_manager_v3`、`wl_data_device_manager`、shm / EGL 呈现器、字体桥与 NAPI，无需 `libwayland-server.so.0`。
- `lib_wlhost/`：宿主库的完整源码与独立构建脚本。`build_libwlhost_arm64.bat` / `build_libwlhost_x86_64.bat` / `build_all.bat` 会自动构建 libffi、Wayland server、`lclfontshim` 并链接出 `build\arm64-v8a\libwlhost.so` 与 `build\x86_64\libwlhost.so`；详见 [`lib_wlhost/README.md`](lib_wlhost/README.md)。
- `lcl-ohos-template/entry/` 另含 `src/main/ets/common/` 的 `PrintBridge.ets`（打印桥）、`HostCommand.ets` / `HostBridge.ets`（宿主命令分发）、`FilePicker.ets` / `FileIo.ets`（系统文件选择器 / 文件流）与 `src/main/cpp/types/libwlhost/Index.d.ts`（24 个 NAPI 导出的 TypeScript 声明）；模板中的 `entry/` 只包含适配层与配置，`AppScope/`、根目录 `build-profile.json5`（签名与 SDK 版本）、`hvigor/`、根 `hvigorfile.ts`、`oh-package.json5`、`local.properties` 由 DevEco 新建工程自带，不随模板提供。

**各部分的关系**

- 日常应用开发只需 `wayland/`（Pascal widgetset 源码）+ `lcl-ohos-template/`（HAP 工程模板，内含预编译 `libwlhost.so`）：模板每次构建只交叉编译你的 Pascal 应用库，并把它与预编译的 `libwlhost.so` 一起打包进 HAP，不需要重新编译 C++ 宿主。
- 需要修改或调试宿主侧（NAPI、嵌入式 compositor、渲染器、字体桥、系统状态通道、桥接 ABI）时：在 `lib_wlhost/` 中修改源码并运行 `build_all.bat`，把产出的 `build\arm64-v8a\libwlhost.so` 与 `build\x86_64\libwlhost.so` 成对复制到 `lcl-ohos-template/entry/libs/<abi>/`，同时保持 `wayland/` 与 `lcl-ohos-template/entry/src/main/cpp/types/libwlhost/Index.d.ts` 同步（详见 `lib_wlhost/README.md` §5）。
- 仍不随发布包分发的内容：Lazarus 4.8 / FPC 3.3.1 及 OHOS 交叉单元、TyControls、BGRABitmap，以及开发仓库中的 `scripts/` 构建脚本和 `docs/` 设计 / 适配文档。

---

## 4. 环境要求

| 组件 | 要求 / 已验证版本 | 说明 |
|---|---|---|
| 操作系统 | Windows 10/11 x64 | FPC 交叉编译器使用 `x86_64-win64` 版本 |
| DevEco Studio / HarmonyOS SDK | HarmonyOS 6.1+（API 24+）；验证配置 `targetSdkVersion 26.0.0`、`compatibleSdkVersion 6.1.1(24)`、`runtimeOS: HarmonyOS` | 提供 hvigor、CMake / Ninja、native sysroot、hdc |
| FPC | 3.3.1，含 OHOS 交叉目标（`-Tohos -Paarch64` / `-Tohos -Px86_64`）；Wayland（ -dLCLwayland -dCD_Wayland  -dBGRABITMAP_BGRAPIXEL ） | 需要能生成 arm64 与 x86_64 的 OHOS 动态库 |
| Lazarus | 4.8 源码树，已安装 OHOS 版 LCL 交叉单元 | 需要 `lcl/include` 以及两个 ABI 的 `lcl/units/<arch>-ohos`、`components/lazutils/lib/<arch>-ohos`、`components/freetype/lib/<arch>-ohos` |
| TyControls | 3.0.5 | 模板默认编译其 demo，可替换为你自己的 LCL 工程 |
| BGRABitmap | 11.6.6 | 模板编译参数包含 `-dBGRABITMAP_BGRAPIXEL` |

> Lazarus / FPC 的 OHOS 交叉单元（`aarch64-ohos`、`x86_64-ohos`）以及 TyControls、BGRABitmap、Lazarus 源码均**不在本发布包内**，需要你本机已具备（或从各自上游获取并自行交叉编译安装）。缺少单元时的典型报错见 `lcl-ohos-template/README.md` 的常见问题排查。
>
> 重新构建 `libwlhost.so`（`lib_wlhost/build_all.bat`）额外需要 DevEco Studio SDK 自带的 BiSheng 工具链（`sdk\default\hms\native\BiSheng`）和 MSYS2 或 Git bash（仅用于运行 libffi `configure`），不需要 hvigor / CMake；详见 `lib_wlhost/README.md`。

---

## 5. 快速开始

1. 用 DevEco Studio 新建一个 Empty Ability 工程（Stage 模型，ArkTS）。
2. 将 `lcl-ohos-template/entry/` 覆盖合并到新工程的 `entry/`（保留新建工程自带的 `entrybackupability`、`resources/base/profile/backup_config.json`、`ohosTest` 等模板未包含的文件，不要整个删除 `entry` 再替换）。
3. 确认 `entry/src/main/resources/resfile/` 非空（模板自带占位文件 `resfile/README.txt`，合并后保留即可），确保 `ctx.resourceDir` 非空。
4. 修改 `entry/src/main/cpp/CMakeLists.txt` 中的 `FPC_EXECUTABLE`、`LCL_WAYLAND_PASCAL_DIR`、`OHOS_SDK_NATIVE`、`LAZ`、`BGRA`、`TY`、`PASCAL_PROJ`、`PASCAL_NAME`（及 `PASCAL_SOURCES`），指向本机环境、本包的 `wayland/` 目录和你的 Pascal 工程。
5. 统一库名：`entry/src/main/ets/common/AppConfig.ets` 的 `APP_LIB_NAME`、 与 Pascal `library` 名三者必须一致（模板 AppConfig 默认 `'demo'`）。
6. 在 DevEco 中构建 HAP 并安装运行。

每一步的详细说明、配置项含义、日志位置与排障见 **[`lcl-ohos-template/README.md`](lcl-ohos-template/README.md)**；修改或重新构建宿主库见 **[`lib_wlhost/README.md`](lib_wlhost/README.md)**。

---

## 6. 运行时流程

1. **ArkTS 启动**：`EntryAbility`（singleton）`onCreate` 写入冷启动基础信息 `wlhost.setLaunchInfo(9 字段)`（`APP_ARGS` 的 `%want.*%` 宏源），启动系统状态采集器 `startSystemCollector(...)`（发布初始 `snapshot`），发布冷启动 Want `publishColdWant(...)`。
2. **启动 Pascal**：`pages/Index` 创建 `XComponent` 并取得 surfaceId 与像素尺寸，调用 `wlhost.setSandboxPaths(...)` 与 `wlhost.start(APP_LIB_NAME, sid, w, h, density, filesDir, cacheDir, fontDir, APP_ARGS)`。
3. **加载应用库**：`libwlhost.so` 的 `PascalThreadMain` 线程 `dlopen("lib<APP_LIB_NAME>.so")`，优先查找并调用 `RunMain(argc, argv)`，否则回退无参 `MainProc()`。
4. **Pascal 初始化**：`WLSystemInitFromArgv` → `WLBridgeConnect`（`dlopen("libwlhost.so")` + `lcl_bridge_init(6, clientApi, hostApi)` 握手，取得宿主函数表并 flush 队列中的状态 / Want 事件）→ `Application.Initialize` → `WLSystemMarkReady` / `WLSystemPump`（应用初始 snapshot 与冷 Want）→ `Application.CreateForm` → `Application.Run`。
5. **窗口创建**：LCL 创建窗体 / 对话框 / 菜单时，widgetset 通过嵌入式 Wayland 协议（AF_UNIX + SCM_RIGHTS）连接 `libwlhost.so` 内的 compositor；compositor 向 ArkTS 发出 `windowCreate` 事件，`WindowRegistry` 按窗口映射规则创建 OHOS 主窗口或子窗口，并把对应的 XComponent surface attach 给该 Wayland 窗口（`wlhost.attachWindow`）。
6. **渲染与揭示**：LCL / CustomDrawn 软件渲染到 wl_shm 缓冲并 commit → compositor 经该窗口的 `EglPresenter`（或 `ShmRenderer`）上屏 → 首帧呈现后发送 `frameReady` → ArkTS 揭示启动幕布 / 淡出启动画面，开始转发输入。
7. **退出**：关闭主窗体 → `Application.Run` 返回 → `RunMain` 返回 → 宿主停止 Pascal 线程、清理队列并通知 ArkTS 退出；`EntryAbility.onDestroy` 清理采集器与窗口注册表。
8. **打印（按需）**：Pascal `TOHOSPrinter.BeginDoc/EndDoc` 在 `$HOME/print/` 生成多页 PDF → `wlhost_print_submit` 经窗口事件 TSFN 发到 ArkTS `PrintBridge` → `print.print(title, PrintDocumentAdapter, PrintAttributes, ctx)` 打开系统打印预览（用户可选择打印机 / 份数 / 范围 / 方向 / 黑白 / 双面，或"另存为 pdf"）→ adapter 把 PDF 写入系统 fd → 预览/任务状态经 `wlhost.printResult` 入队 → Pascal `WLSystemPump` → `TOHOSPrinter.OnPrintJobResult`。
9. **文件选择器 / 文件流（按需）**：Pascal `TOpenDialog` / `TSaveDialog.Execute` → `ShowOHOSFileDialog` → host `show_file_picker` → `HostCommand` TSFN → ArkTS `FilePicker.ets` 拉起系统 Picker（无需权限）→ `notifyFilePickerResult` → `kind:"picker"` 信封 → Pascal `WLSystemPump` → `Dlg.Files` 得到 `file://docs/...` URI（默认 120 s 超时、取消/迟到结果安全丢弃）；`TOHOSFileStream` 对该 URI 的每次 OPEN/READ/WRITE/TRUNCATE/FSYNC/CLOSE/STAT/DELETE 经 host `file_io` → `HostFileIo` 同步阻塞 → ArkTS `FileIo.ets` `fs.*Sync`（单次 ≤1 MiB 自动分块、30 s 超时）→ `notifyFileIoResult` 唤醒；`WLUriToLocalFile` 复制到沙箱供普通 `TFileStream` 使用。

**关键日志标记**（hilog）：

| 日志 | 含义 |
|---|---|
| `setSandboxPaths: files=... resource=...` | 9 个沙箱目录已传入，`resource` 应为 `.../resources/resfile` |
| `app dirs: HOME=... cwd=...` | `HOME = filesDir`、cwd = `resourceDir` 已设置成功 |
| `Pascal thread: dlopen lib<name>.so` / `RunMain begin lib=... argc=... argv0=...` | 已加载 Pascal 应用库并进入 `RunMain` |
| `lcl_bridge_init OK (v6 flushed=N)` | 反向桥握手成功（ABI v6），并 flush 了 N 条早期事件 |
| `renderer id=N backend=egl`（或 `shm`） | 窗口 N 的呈现后端 |
| `startup revealed id=1 ... reason=ready:frameReady` | 首帧就绪，启动幕布 / 启动画面揭示 |
| `dlsym RunMain/MainProc in libxxx.so failed` | 应用库未导出入口，或库名 / 路径不对 |
| `wlhost_print_submit: queued bytes=N` / `... callback not set` | 打印请求已经窗口事件 TSFN 发往 ArkTS / 窗口事件回调尚未注册（返回 `-2`） |
| `LCLPrint: submit id=…` / `adapter layoutWrite … ok=…` / `adapter jobState … raw=… state=…` / `report id=… state=…` | ArkTS `PrintBridge` 提交打印、系统回调写入 PDF fd、任务状态（原生 0..6 映射）与结果回传 |
| `show_file_picker: req=N type=T opts=…` / `notifyFilePickerResult: reqId=N bytes=B pushed=P` / `LCLPicker: …` | 宿主转发文件选择器请求、ArkTS 打开系统 Picker 并回传结果（`picker empty result req=N -> canceled` 表示空结果归一化为取消 `-1`） |
| `LCLBridge: host command callback registered` / `LCLFileIo: open h=… fd=… mode=… size=…` / `file_io: timeout req=N op=O` | 宿主命令回调已注册 / ArkTS 文件 I/O 打开句柄（`mode` 为 `fs.OpenMode` 位掩码，`fmCreate` 为 578）/ 文件 I/O 30 s 超时 |
| `picker result req=N code=C uris=U`（lcldiag） | Pascal 收到 picker 结果（0 成功 / -1 取消 / -2 错误） |

---

## 7. 应用配置速查

`entry/src/main/ets/common/AppConfig.ets` 是应用级集中配置，修改后需重新构建 HAP。完整说明见模板 README §4.5，摘要如下：

| 常量 | 模板默认 | 说明 |
|---|---|---|
| `APP_LIB_NAME` | `'demo'` | Pascal 应用库基名（不带 `lib` 前缀与 `.so` 后缀），必须与 Pascal `library` 名一致（模板 CMakeLists 默认 `demo`，开箱前请统一）；只允许 `[A-Za-z0-9_]`，长度 1..64 |
| `APP_ARGS` | `''` | `RunMain` 的 `argv[1..N]` 模板；支持引号 / 反斜杠转义与 `%want.<field>%` 宏（9 个冷启动字段）；仅 `RunMain` 路径生效，热启动不重建 argv |
| `STARTUP_SPLASH_ENABLED` | `true` | 启动画面总开关（Logo / 文字 / 进度）+ 不透明幕布 |
| `STARTUP_USE_HAP_WINDOW_RECT` | `false` | `true` 时 Pascal 主窗体按 HAP 窗口矩形显示并强制重排 |
| `STARTUP_SPLASH_SHOW_ON_SUBMAIN` | `false` | 次级主窗口是否也显示品牌启动画面（默认仅纯色幕布） |
| `STARTUP_SPLASH_MIN_VISIBLE_MS` | `300` | 启动画面最短可见时间（毫秒） |
| `STARTUP_SPLASH_FADE_MS` | `160` | 启动画面淡出时长（毫秒） |

`STARTUP_SPLASH_ENABLED` / `STARTUP_USE_HAP_WINDOW_RECT` 同时控制原生启动窗：`hvigorfile.ts` 的 `startupConfigSync` 插件在每次构建开始时读取这两个值，同步 `start_window.json` 的 `startWindowType`（`REQUIRED_SHOW` / `REQUIRED_HIDE`）与 `base/dark element/color.json` 的 `start_window_background`。仅当两者都为 `false` 时 HAP 主窗才全透明隐藏且不创建原生启动窗。

---

## 8. 文档索引

**随发布包提供：**

| 文档 | 内容 |
|---|---|
| [`lcl-ohos-template/README.md`](lcl-ohos-template/README.md) | 模板使用说明：环境、合并步骤、`CMakeLists.txt` / `AppConfig.ets` 配置、Pascal 入口、构建与安装、NAPI 一览、排障 |
| [`lcl-ohos-template/OHOS_SystemState_And_LaunchArgs_DevGuide.md`](lcl-ohos-template/OHOS_SystemState_And_LaunchArgs_DevGuide.md) | 系统状态通道与启动参数开发指南（ABI v6）：信封协议与序号、全部状态字段表（含打印机能力/偏好摘要）、`CFG_CHANGED_*`、打印桥（`wlhost_print_submit` / `printResult` / `PrintBridge.ets`，§6.6）、文件选择器与文件流桥（`show_file_picker` / `file_io` / `FilePicker.ets` / `FileIo.ets`，§6.7）、ArkTS / C++ / Pascal API、冷热 Want、应用目录、权限与隐私、验证与排障 |
| [`lib_wlhost/README.md`](lib_wlhost/README.md) | OHOS 宿主库 `libwlhost.so` 源码说明、目录结构、批处理构建（arm64-v8a / x86_64）、产物验证、替换模板预编译库、NAPI / 反向桥 ABI 速查 |

---

## 9. 已知限制与后续计划

| 项目 | 当前状态 |
|---|---|
| 托盘（Tray）、拖放（DnD） | **尚未实现**。`WlHostApi` / `WlClientApi` 已预留对应槽位（见 `lcl_ohos_bridge.pas` / `lcl_bridge.h`），详见源工程 `OHOS_Sandbox_Clipboard_Tray_Picker_DnD_Plan.md`。系统文件选择器与 `TOHOSFileStream` 已在本版实现（见 §2 能力表）。 |
| IME | 中文上屏、退格、删除、Enter/Backspace 去重、主窗口 / 次级主窗口 / 自绘编辑框可用；**无内联预编辑**（候选词预编辑阶段不上屏到编辑框，`setPreviewText` 尚未接入）。 |
| 运行中 DPI 变化 | 冷启动按真实 PPI 渲染并按 `Application.Scaled` 缩放；运行中屏幕密度 / 缩放变化尚未同步给 LCL（跨屏 / 分数缩放后续支持）。 |
| 多客户端 / 多应用共享 compositor | compositor 支持多 client 的基本结构，但目前只验证了单应用（单 client）；多应用共享时的 seat / focus / data_device 隔离未完善。 |
| 宿主库自定义 | 发布包已包含 `lib_wlhost/` 宿主源码与独立构建脚本：修改 NAPI、合成器、字体桥或桥接 ABI 后，运行 `lib_wlhost\build_all.bat` 并把 `build\<abi>\libwlhost.so` 成对复制到 `lcl-ohos-template\entry\libs\<abi>\`；涉及桥接 ABI 变更时须同步 `wayland/` 与 `Index.d.ts` 并重建 `lib<APP>.so`，详见 `lib_wlhost/README.md`。 |
| 平台限制（系统状态） | `display.lockState` 初始 `unknown`、仅锁屏 / 解锁事件更新；`env.memoryLevel` 初始 `unknown`；时间 / 日期格式变更在特定公共事件或前台重读时生效；打印机为普通应用可得的三态 + 基础信息 + 截断的 `description` 与固定枚举/标量形式的 `capability`/`preferences` 摘要（`pageSizes`/`colorModes`/`duplexModes`/`orientations`/`preferences`），无 `uri`/`options`/厂商 JSON；无打印服务 / 部分模拟器上降级为 `printer.available=false`；`storage.*` 无独立 `CFG_CHANGED_*` 位，通过 `ChangedKeys` 通知。详见 DevGuide §4.11 / §10.3。 |
| 打印 | 输出为 300 DPI 光栅页（JPEG 质量 88）封装的多页 PDF（FCL-PDF）；不支持 `RawMode`；`TPrintDialog` / `TPrinterSetupDialog` / `TPageSetupDialog` 为简洁中文界面，最终打印参数以系统打印预览界面为准；`print.print` 的 `PrintAttributes` 为预览初始值（方向/彩色等可被系统界面覆盖）；`onJobStateChanged` 在设备上会返回 SDK d.ts 未列出的原生值 5/6（按 `Print_JobDocAdapterState` 映射为 `cancel`/`closed`）；设备未添加打印机时系统界面只提供"另存为 pdf"，保存后关闭预览会回报 `cancel`（已实测，未接真实打印机出纸）；`printersdlgs` 的对话框已编译但仅 `TPrintDialog` 在真机点按验证。 |
| 文件选择器 / 文件流 | 系统 Picker 无需权限，同一时刻只允许一个（`pickerBusy`，忙时 `code=-2`）；API 24 模拟器 `DocumentViewPicker` 取消时返回空数组，`FilePicker.ets` 归一化为 `code=-1`（真机取消错误码 13900042/13900015 同样为 `-1`）；`ofAllowMultiSelect` 的系统 UI 需长按文件 → “多选”进入复选模式；Pascal 侧默认 120 s 超时（`WLFilePickerTimeoutMs`），超时后系统 Picker 可能仍停留、迟到结果被丢弃；`TOHOSFileStream` 在调用线程同步阻塞（慢速 URI 会卡界面），单次 ≤1 MiB 自动分块、宿主 30 s 超时；`WLUriToPath` 不保证路径可 `open()`，第三方库请先 `WLUriToLocalFile` 复制到沙箱；Photo / Audio picker、保存覆盖同名文件与真机行为待真机复测（本轮在 API 24 模拟器完成取消 / 单选 / 多选 / 保存回读 / 11 步流自检 / 超时验证）。 |
| 非 OHOS（Linux）目标 | `wayland/` 对 OHOS 宿主桥做了隔离，保留 Linux 编译入口；但 CSD 阴影按 OHOS 不透明表面假设处理，宿主门面在非 OHOS 下为 no-op / 回退，Linux 桌面运行未纳入本发布包验证范围。 |
| 真机 / 模拟器覆盖 | x86_64 模拟器与 arm64 真机均完成过主要路径验证；不同设备形态（phone / tablet / 2in1）的系统事件（电池 / 网络 / 折叠 / 打印机等）请按 DevGuide 测试矩阵自行验收。 |

---

## 10. 署名

- Wayland Widgetset：秋风（Qiufeng，Wayland Widgetset Maintainer）— https://github.com/szlbz/lazarus-Wayland-Widgetset
- TyControls：ATCom — https://github.com/TyControls/TyControls
- 以及 Lazarus / Free Pascal、BGRABitmap、Wayland、libffi 等上游项目的作者与贡献者。

使用与再分发时请保留 `wayland/` 源文件头部的版权与署名声明。
