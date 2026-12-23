# OHOS LCL Wayland 系统状态通道与启动参数开发使用指南

> 版本：1.0（2026-12-18）  
> 适用工程：`F:\Huawei\lazQtOHOS_Demo\ohos_template_for_LCLWaylandApp`  
> 目标 ABI：`WL_BRIDGE_VERSION = 6`  
> 关联设计文档：[`OHOS_SystemState_And_LaunchArgs_Design.md`](./OHOS_SystemState_And_LaunchArgs_Design.md)  
> 参考实现：`libfp_bridge`（fpGUI OHOS 桥接，仅借鉴能力面与约定；不修改 fpGUI 与 TyControls 库源码）

本文档面向两类读者：

- **应用开发者**：希望在 LCL Wayland OHOS 应用中读取系统状态、响应配置/主题/电源/网络/打印机/生命周期变化、接收冷/热启动 Want、读取命令行参数。
- **框架维护者**：需要理解 ArkTS 采集器、C++ 宿主桥接、Pascal 状态单元、构建与验证流程，或需要扩展字段/NAPI/ABI。

---

## 目录

1. [功能总览](#1-功能总览)
2. [架构、线程模型与 ABI v6](#2-架构线程模型与-abi-v6)
3. [信封协议、序号与队列](#3-信封协议序号与队列)
4. [状态字段与变化标志参考](#4-状态字段与变化标志参考)
5. [ArkTS 侧配置与开发](#5-arkts-侧配置与开发)
6. [C++ 宿主与 NAPI 接口参考](#6-c-宿主与-napi-接口参考)
7. [Pascal 侧开发与使用（`lcl_ohos_system.pas`）](#7-pascal-侧开发与使用lcl_ohos_systempas)
8. [Want v2、冷/热启动与多实例](#8-want-v2冷热启动与多实例)
9. [应用目录约定](#9-应用目录约定)
10. [权限、隐私与平台限制](#10-权限隐私与平台限制)
11. [构建、安装与验证](#11-构建安装与验证)
12. [常见问题排查](#12-常见问题排查)
13. [实现文件清单与验证记录](#13-实现文件清单与验证记录)

---

## 1. 功能总览

| 能力 | 主要入口 | 说明 |
|---|---|---|
| 系统状态单向推送 + UI 线程拉取 | ArkTS `LclSystemState.ets` → `notifySystemState(json)` → C++ FIFO → Pascal `WLSystemPump` | 绝不由 JS 线程直接调用 Pascal；Pascal 回调只在 UI 线程执行 |
| 状态字段 | `WLSystemState` / `WLSystemGetState` / `WLSystemHasKey` | 覆盖 `cfg/time/display/input/env/power/net/storage/device/printer` |
| 变化标志回调 | `WLSystemSetOnStateChange` + `CFG_CHANGED_*` | 一次信封可置多个位；`ChangedKeys` 给出完整键名 |
| Want v2 冷/热/中继事件 | `LclWant.ets`、`EntryAbility.ets`、`publishWantEnvelope` | 载荷含启动/退出原因、基础 Want 字段、清洗后的 `parameters` |
| 命令行参数 | `AppConfig.APP_ARGS` + `%want.<field>%` 宏 | 宿主在 Pascal 线程启动时解析为 `argv[1..N]`；`argv[0]` 固定 |
| Pascal 入口 | `RunMain(argc, argv)`；回退无参 `MainProc()` | 宿主先 `dlsym("RunMain")`，缺失再试 `dlsym("MainProc")` |
| 应用目录 | `HOME=<filesDir>`；当前目录=`<resourceDir>` | `ctx.resourceDir` 在 OHOS 上即 `.../resources/resfile` |
| 多实例隔离 | 主实例 / 中继实例 / 次主窗口 | 次窗口不污染启动信息与采集器；中继只转发 Want 后退出 |
| 打印机摘要 | `printer.*` 字段 + `CFG_CHANGED_PRINTER` | 普通应用可得的三态与基础信息，以及 `description` / `capability` / `preferences` 的标量摘要（`pageSizes` / `colorModes` / `duplexModes` / `orientations` / `preferences`）；异步探针 + `printerChange` 防抖 |
| 打印任务结果（M3 扩展） | `wlhost.printResult(jobId, state, ok, error)` → C++ `PushEvent("print", …)` → Pascal `WLSystemPump` → `WLSystemSetOnPrintResult` / `TOHOSPrinter.OnPrintJobResult` | 独立 `kind:"print"` 信封，**不占 `seq`/`rev`**，不改变 ABI v6 函数表；与 `PrintBridge.ets` 的 `PrintDocumentAdapter` / `PrintTask` 回调配合，详见 §6.6 |
| 权限 | `GET_NETWORK_INFO`、`PRINT` | 均为 normal / `system_grant` 安装期权限，不运行时申请 |

**已明确移除的历史设计**：旧 KV 配置兼容信封（`notifyConfiguration`、`kind:"config"`、`kv` 字段、`seq=0/rev=0` 配置信封、旧 KV 映射表）**全部不存在**。新代码只使用 `notifySystemState`，配置/主题以 `cfg.*` 状态键随 `snapshot`/`delta` 下发。

---

## 2. 架构、线程模型与 ABI v6

### 2.1 组件与数据流

```
ArkTS 主线程（EntryAbility / Index / LclWant / LclSystemState / PrintBridge）
  ├─ EntryAbility.onCreate：认领主实例 / setLaunchInfo(9 串) / PrintBridge.setContext / 启动采集 / 冷 Want
  ├─ EntryAbility.onNewWant / onConfigurationUpdate / onForeground / onBackground / onDestroy
  ├─ LclSystemState.ets：采集全部状态、唯一 seq/rev 发布器、防抖、快照/增量、打印机探针
  ├─ LclWant.ets：Want v2 载荷、parameters 清洗、buildLaunchInfo、冷/热/中继 Want 发布
  └─ PrintBridge.ets：窗口事件 "printSubmit" → print.print(title, adapter, attrs, ctx)
        │  NAPI（同步、只入队/复制字符串）
        ▼
C++ 宿主 libwlhost.so（entry/src/main/cpp/napi_init.cpp；另导出 C 符号 wlhost_print_submit）
  ├─ notifySystemState(json) → 64 KiB/256 条/2 MiB 限额 FIFO
  ├─ setLaunchInfo(9 串) → g_launchInfo（APP_ARGS 宏源，8 KiB/16 KiB/32 限制）
  ├─ printResult(jobId, state, ok, error) → kind:"print" 信封（不占 seq/rev；淘汰时保护 want/print）
  ├─ Start(8 必填 [+ appArgs]) → g_pascalAppArgs → PascalThreadMain
  ├─ PascalThreadMain：dlopen("lib<app>.so") → RunMain(优先) / MainProc(回退)
  ├─ lcl_bridge_init(v6) → 填 host 表 → 锁外逐条 flush FIFO → 回调 Pascal
  └─ take_event() → strdup 队首 JSON（Pascal 用 libc free 释放）
        │  ABI v6 函数表
        ▼
Pascal liblclwayland.so（RunMain / MainProc → LCL UI 线程）
  ├─ lcl_ohos_system.pas：JSON 解析、快照/增量合并、seq/rev、标志、回调、argv、打印机查询/打印结果事件
  ├─ lcl_ohos_bridge.pas：dlsym("wlhost_print_submit") 可选打印提交导出
  ├─ osprinters.pas / printersdlgs.pp：Printer4Lazarus 兼容打印后端与对话框
  ├─ customdrawn_waylandproc.pas：v6 表镜像、握手、take_event 包装
  └─ customdrawnobject_wayland.inc：80 ms FWlHostStateTimer → WLSystemPump
```

### 2.2 线程与调用规则

| 线程/上下文 | 允许做 | 禁止做 |
|---|---|---|
| ArkTS 主线程 | 调系统 API 采集、比较、封装 JSON、调用 `notifySystemState`/`setLaunchInfo`、`start()` | 不等待 Pascal；不在采集回调里做重计算（存储轮询 60 s；打印机/输入查询异步） |
| JS/NAPI 调用线程 | `notifySystemState` 短临界区入队后立即返回；`setLaunchInfo` 加锁复制 | 不直接调用 Pascal 回调 |
| `PascalThreadMain` / `RunMain` / `MainProc` | `dlopen`、`dlsym`、`WLBridgeConnect`；`lcl_bridge_init` 期间回调只复制 JSON；`Application.Initialize` 后 `WLSystemPump` 应用状态 | 初始化前回调里不得调用 LCL API；非 UI 线程不得访问 `WLSystemState` |
| 宿主其他线程 | 窗口、输入事件 | 不触碰系统状态队列以外的 Pascal 状态 |

核心规则：

1. `lcl_bridge_init` 在 Pascal 线程执行；`clientApi->system_state_update` 回调只把 `PChar` 复制进 `lcl_ohos_system` 的待处理列表，不解析、不调用 LCL、不触发回调。
2. 运行期 `take_event` 只由 Pascal UI 线程调用（80 ms 定时器触发的 `WLSystemPump`）。
3. 所有 `OnSystemStateChange`、`OnWant` 回调都在 UI 线程 `WLSystemPump` 内同步执行，带重入保护与异常捕获。
4. `WLSystemState` 全局记录只在 UI 线程更新；应用侧按只读使用，或调用 `WLSystemGetState` 获取副本。
5. `WLSystemInitFromArgv` 在 `WLBridgeConnect` 之前调用，用于新会话复位待处理队列、`FReady := False`、清空旧状态并保持 `LastSeq/LastRev/LastWantSeq` 单调；之后 `Application.Initialize` → `WLSystemMarkReady` → `WLSystemPump`。

### 2.3 ABI v6 变更

`entry/src/main/cpp/lcl_bridge.h` 与 `pascal/wayland/customdrawn_waylandproc.pas` 必须同步：

| 结构 | v5 | v6 | 追加字段 |
|---|---:|---:|---|
| `WlClientApi` / `TWLClientApi` | 56 B | **64 B** | offset 56：`system_state_update`（`void (*)(const char*)`，Pascal `procedure(AJson: PChar); cdecl;`） |
| `WlHostApi` / `TWLHostApi` | 200 B | **208 B** | offset 200：`take_event`（`char* (*)(void)`，Pascal `function: PChar; cdecl;`） |
| `WlWindowMetrics` / `TWlWindowMetrics` | 68 B | 68 B（不变） | — |

握手约定：

- `WL_BRIDGE_VERSION = 6`；v5 与 v6 的 `.so` 不可混用。
- `lcl_bridge_init` 返回：`0` 成功；`-1` 版本不匹配或 client 表版本错误；`-2` host 表为空、`system_state_update` 为空或必需槽位缺失。
- Pascal `WLBridgeConnect` 校验 `version = 6`、既有必需槽位、`take_event <> nil`，然后保存 `WLHostTakeEventPtr` 并 `WLSystemSetHostTakeEvent(@WLHostTakeEvent)`。
- Pascal 单元初始化（`initialization`）执行 `SizeOf(TWLHostApi)=208`、`SizeOf(TWLClientApi)=64`、`SizeOf(TWlWindowMetrics)=68` 运行期断言，不满足会抛出异常，避免错位访问。
- 追加字段后 C++ 保留/新增 `static_assert`（尺寸与 offset）；修改表结构时必须两端同时改并同时重建 `libwlhost.so` 与 `liblclwayland.so`。

---

## 3. 信封协议、序号与队列

### 3.1 通用信封

所有事件为 UTF-8 JSON 对象，单条 ≤ 64 KiB（UTF-8 字节）：

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `v` | number | 是 | 协议版本，固定 `1`（不是 ABI 版本 6） |
| `seq` | number | 是 | 规范信封序号；唯一发布器从 `1` 递增；每种信封（包括 `want`）都占一个序号 |
| `rev` | number | 是 | 状态修订号；`snapshot`/`delta` ≥ 1；`want` 固定 `0` |
| `kind` | string | 是 | `snapshot` \| `delta` \| `want`（无其他合法值；未知 kind 入队后由 Pascal 忽略并记录） |
| `reason` | string | 是 | 诊断原因：`initial`、`initialAsync`、`battery`、`power`、`foreground`、`background`、`destroy`、`configuration`、`time`、`display`、`screen`、`input`、`network`、`storage`、`printer`、`resync`、`coldLaunch`、`newWant` 等（2026-12-18 起 `singleton` 主入口无 `relayInstance`） |
| `ts` | number | 是 | ArkTS `Date.now()`，Unix 毫秒；不用于排序 |
| `set` | object | 按 kind | 仅 `snapshot`/`delta`：扁平点分键 → JSON 标量（string/number/boolean）；不允许嵌套对象、数组、`null` |
| `del` | array<string> | 仅 `delta` | 要删除的键（变未知）；与 `set` 重叠时 `set` 胜出 |
| Want 字段 | 混合 | 仅 `want` | 与信封元字段同级放在顶层，见第 8 节 |

不同 `kind` 的载荷与回调：

| kind | `seq` | `rev` | 载荷 | 状态影响 | 回调 |
|---|---|---|---|---|---|
| `snapshot` | +1 | 当前修订号（≥1） | `set` 为全部已知键 | 先清空原始键值表再整体替换 | 有变化键时触发 `OnSystemStateChange`；首次快照所有写入键均视为变化 |
| `delta` | +1 | 实际变化 +1 | `set` 和/或 `del` | 先 `del` 后 `set` 合并 | 有变化键时触发 `OnSystemStateChange` |
| `want` | +1 | 0 | 顶层 Want v2 字段 | 不改状态 | 去重后触发 `OnWant` 一次 |

### 3.2 示例

初始快照（节选）：

```json
{
  "v": 1, "seq": 1, "rev": 1, "kind": "snapshot", "reason": "initial",
  "ts": 1790000000000,
  "set": {
    "cfg.language": "zh", "cfg.locale": "zh-CN", "cfg.direction": "unknown",
    "cfg.colorMode": "light", "cfg.theme": "light", "cfg.screenDensity": 320,
    "cfg.fontSizeScale": 1.0,
    "time.timeFormat": "24", "time.timeZone": "Asia/Shanghai",
    "display.width": 1280, "display.height": 800, "display.screenOn": true,
    "display.lockState": "unknown",
    "env.lifecycle": "created", "env.foreground": false, "env.memoryLevel": "unknown",
    "power.batteryLevel": 82, "power.chargingState": "discharging",
    "power.pluggedType": "none", "power.plugged": false, "power.mode": "normal",
    "power.saveMode": false, "power.standby": false,
    "net.connected": true, "net.netId": 100, "net.type": "wifi", "net.bearers": "wifi",
    "net.internet": true, "net.validated": true, "net.metered": false,
    "net.portal": false, "net.vpn": false,
    "storage.totalBytes": 128000000000, "storage.freeBytes": 64000000000,
    "storage.usedBytes": 64000000000,
    "device.pcMode": "tablet", "device.brand": "HUAWEI", "device.sdkApiVersion": 20
  }
}
```

电池增量：

```json
{
  "v": 1, "seq": 2, "rev": 2, "kind": "delta", "reason": "battery",
  "ts": 1790000001000,
  "set": {
    "power.batteryLevel": 81, "power.chargingState": "charging",
    "power.pluggedType": "usb", "power.plugged": true
  },
  "del": ["power.batteryCurrentMa"]
}
```

打印机异步探针增量（节选）：

```json
{
  "v": 1, "seq": 4, "rev": 3, "kind": "delta", "reason": "printer",
  "ts": 1790000003500,
  "set": {
    "printer.available": true, "printer.count": 1, "printer.truncated": false,
    "printer.0.id": "printer-id-1", "printer.0.name": "Office Printer",
    "printer.0.status": "idle", "printer.0.make": "HUAWEI",
    "printer.0.description": "Lobby MFP",
    "printer.0.pageSizes": "iso_a4_210x297mm,na_letter_8.5x11in",
    "printer.0.colorModes": "mono,color",
    "printer.0.duplexModes": "none,longEdge",
    "printer.0.orientations": "portrait,landscape",
    "printer.0.preferences": "duplex=none;quality=4;media=stationery;color=1"
  }
}
```

冷启动 Want（节选）：

```json
{
  "v": 1, "seq": 3, "rev": 0, "kind": "want", "reason": "coldLaunch",
  "ts": 1790000002000, "source": "cold",
  "launchReason": "START_ABILITY", "launchReasonCode": 1,
  "lastExitReason": "NORMAL", "lastExitReasonCode": 2,
  "receivedAt": 1790000002000,
  "deviceId": "device-id-example", "bundleName": "com.example.app",
  "moduleName": "entry", "abilityName": "EntryAbility",
  "uri": "file://com.example.app/data/storage/el2/base/files/demo.txt",
  "type": "text/plain", "action": "ohos.want.action.viewData",
  "entities": ["entity.system.browsable"], "flags": 268435456,
  "parameters": { "demoKey": "demoValue" }
}
```

### 3.3 `seq` / `rev` 语义

**`seq`**：由 `LclSystemState.ets` 的唯一发布器 `publishSystemEnvelope` 分配，`snapshot`/`delta`/`want` 共用，从 1 开始。Pascal 维护 `FLastSeq`（即 `WLSystemState.LastSeq`）：

- `seq <= LastSeq`：重复/回放。`want` 直接跳过；状态事件跳过（例外：`snapshot` 且 `rev > LastRev` 仍按自愈接受，`LastSeq` 不回退）。
- `seq > LastSeq + 1`：记录 `seq gap`，置 `ResyncNeeded := True`，仍按顺序处理当前事件。
- `seq = LastSeq + 1`：正常更新 `LastSeq`。

**`rev`**：

- 初始快照 `rev=1`；每次真正改变至少一个状态键的 `delta` 使 `rev+1`；前台/周期/自愈快照携带当前 `rev`（若刷新本身改变状态，则先 `rev+1` 再发布）。
- Pascal 的**快照**无论 `rev` 是否连续都接受（自愈基线），清除 `ResyncNeeded`；首次快照（`HasSnapshot=False`）所有写入键都算变化，后续快照只报告新旧值不同的键（含消失的旧键）。
- **增量**若 `rev <= LastRev` 视为重复/过期忽略，但 `LastSeq` 前进；`rev > LastRev + 1` 置 `ResyncNeeded` 后继续应用。
- `want` 的 `rev=0`，不触碰状态与 `LastRev`。

### 3.4 队列与限额

| 限额 | 值 | 执行位置 | 超限行为 |
|---|---:|---|---|
| 单条信封 | 64 KiB（UTF-8） | ArkTS 发布前 + C++ `notifySystemState` | 拒绝，返回 `false`；ArkTS 置 `resyncPending`，等待下次快照 |
| C++ 队列条数 | 256 条 | C++ `PushEvent` | 淘汰队首最旧的非 `want` 事件，为新事件腾位；仍无空间则拒绝 |
| C++ 队列字节数 | 2 MiB | C++ `PushEvent` | 同上，按最旧非 `want` 淘汰直到满足 |
| `want` 保护 | 淘汰时跳过 `kind:"want"` | C++ `PushEvent` | 启动事件不会被状态风暴挤掉 |
| 单次 pump 处理数 | 64 条 | Pascal `WLSystemPump` | 剩余留到下一次定时器（80 ms） |
| Pascal 待处理 raw JSON | 256 条 / 2 MiB | `WLSystemAcceptPushJson` | 超限拒绝追加并记录日志 |
| `APP_ARGS` 模板 | 4 KiB | C++ `Start()` | 超限按空串处理并警告（仅 `argv[0]`） |
| 展开后 argv 令牌 | 单令牌 8 KiB；最多 64 个；总字节 32 KiB | C++ `BuildPascalArgv` | 单令牌按 UTF-8 边界截断；超数量/总字节丢弃后续令牌 |

C++ `lcl_bridge_init` 的 flush 规则：持 `g_eventMutex` 保存 client 回调并把当前队列 **swap** 到局部 `flushing`，`g_eventBytes=0`，释放锁后按 FIFO 逐条调用回调；flush 期间新入队事件进入新的 `g_eventQueue`，稍后由 `take_event` 拉取，顺序不丢。重复调用 `lcl_bridge_init` 会重写 host 表并再次 flush 尚未交付的事件（Pascal 侧 `seq` 去重）。

`StopInternal()` 在等待 Pascal 线程结束后清空队列、清零字节、将 `g_clientSystemStateUpdate` 置空；`setLaunchInfo` 内容保留到下一次主实例覆盖，`g_pascalAppArgs` 在下一次 `Start()` 时覆盖。

---

## 4. 状态字段与变化标志参考

### 4.1 通用约定

- 键名：`命名空间.lowerCamelCase`；`set`/`del` 一律使用扁平点分键。
- 值类型：仅 JSON 标量（string/number/boolean）；**未知数值/布尔不写入 `set`**，增量用 `del` 删除；Pascal 用 `WLSystemHasKey(Key)` 判断是否存在，类型化记录默认 `0`/`False`/`''` 只作占位。
- 枚举字符串未知值通常为 `"unknown"`。
- 单位：电量 `%`、温度 `°C`、电压 `mV`、电流 `mA`、存储 `bytes`、带宽 `Kbps`、时间戳 Unix 毫秒。

### 4.2 `cfg.*`（配置与主题）

| 键 | 类型 | 取值 | 来源 | 标志 |
|---|---|---|---|---|
| `cfg.language` | string | BCP-47，如 `zh` | `Configuration.language`；缺失回退 `i18n.getSystemLanguage()` | `LANGUAGE` |
| `cfg.locale` | string | 如 `zh-CN` | `Configuration.locale.toString()`；回退 `i18n.getSystemLocale()` | `LOCALE` |
| `cfg.direction` | string | `unknown`/`vertical`/`horizontal` | `Configuration.direction`（-1/0/1） | `DIRECTION` |
| `cfg.colorMode` | string | `light`/`dark`/`not_set`/`unknown` | `Configuration.colorMode`（1/0/-1） | `COLORMODE` |
| `cfg.theme` | string | `light`/`dark`/`unknown` | 由 `cfg.colorMode` 派生 | `THEME` |
| `cfg.screenDensity` | number | DPI 枚举值 | `Configuration.screenDensity` | `DENSITY` |
| `cfg.fontSizeScale` | number | 缩放因子 | `Configuration.fontSizeScale` | `FONTSCALE` |
| `cfg.fontId`（可选） | string | 字体 ID | `Configuration.fontId` | `FONTSCALE` |
| `cfg.fontWeightScale`（可选） | number | 字重缩放因子 | `Configuration.fontWeightScale` | `FONTSCALE` |

主实例 `onCreate` 先尝试 `ApplicationContext.setColorMode(COLOR_MODE_NOT_SET)` 跟随系统；`cfg.theme` 供 TyControls 的 `TySystemModeHook` 直接消费。

### 4.3 `time.*`

| 键 | 类型 | 取值 | 来源 | 标志 |
|---|---|---|---|---|
| `time.timeFormat` | string | `"12"`/`"24"`/`"unknown"` | `settings.getValue(ctx, settings.date.TIME_FORMAT, USER_PROPERTY)` | `TIMEFORMAT` |
| `time.dateFormat` | string | 格式字符串或 `"unknown"` | `settings.getValue(ctx, 'dateFormat', USER_PROPERTY)`（`DATE_FORMAT` 自 API 21 标记废弃，使用字面量键） | `DATEFORMAT` |
| `time.timeZone` | string | IANA ID 或 `"unknown"` | `i18n.getTimeZone().getID()` | `TIMEZONE` |

OHOS 无时间/日期格式变化观察者：启动、前台、`TIMEZONE_CHANGED`/`DATE_CHANGED`/`TIME_CHANGED`/`LOCALE_CHANGED` 时重读。

### 4.4 `display.*`

| 键 | 类型 | 取值/说明 | 标志 |
|---|---|---|---|
| `display.width` / `height` | number | 像素 | `DISPLAYSZ` |
| `display.availableWidth` / `availableHeight` | number | 像素 | `DISPLAYSZ` |
| `display.density` | number | `densityPixels` | `DENSITY` |
| `display.densityDPI` | number | DPI | `DENSITY` |
| `display.scaledDensity` | number | 缩放密度 | `DENSITY` |
| `display.orientation` | string | `portrait`/`landscape`/`portrait_inverted`/`landscape_inverted`/`unknown` | `DISPLAYSZ` |
| `display.rotation` | number | 0..3 | `DISPLAYSZ` |
| `display.screenOn` | boolean | `power.isActive()` + `SCREEN_ON`/`SCREEN_OFF` | `LIFECYCLE` |
| `display.lockState` | string | 初始 `unknown`；`SCREEN_LOCKED`→`locked`；`SCREEN_UNLOCKED`→`unlocked` | `LIFECYCLE` |
| `display.foldStatus`（可选） | string | `expanded`/`folded`/`half_folded` 等；不支持/未知时省略 | `DISPLAYSZ` |
| `display.foldMode`（可选） | string | `full`/`main`/`sub`/`coordination`；未知时省略 | `DISPLAYSZ` |

### 4.5 `input.*`

| 键 | 类型 | 说明 | 标志 |
|---|---|---|---|
| `input.keyboardPresent` | boolean | 物理字母键盘存在性（排除 `isVirtual`） | `KEYBOARD` |
| `input.mousePresent` | boolean | 鼠标/轨迹球 | `POINTER` |
| `input.touchpadPresent` | boolean | 触控板 | `POINTER` |
| `input.touchPresent` | boolean | 触摸屏 | `POINTER` |
| `input.pointerPresent` | boolean | `Configuration.hasPointerDevice === true` 或 `mousePresent`/`touchpadPresent` | `POINTER` |

`input.*` 只表示输入能力，**不参与 `device.pcMode` 推导**。输入事件 150 ms 防抖，设备枚举由 `KeyboardDetector.ets` 共享缓存与单一 `inputDevice.on('change')` 订阅提供。

### 4.6 `env.*`

| 键 | 类型 | 取值 | 标志 |
|---|---|---|---|
| `env.lifecycle` | string | `created`/`foreground`/`background`/`destroyed`（destroyed 尽力而为） | `LIFECYCLE` |
| `env.foreground` | boolean | 是否前台 | `LIFECYCLE` |
| `env.memoryLevel` | string | `unknown`/`moderate`/`low`/`critical` | `MEMORY` |

`env.memoryLevel` 初始 `unknown`；OHOS 无同步查询 API、也无可靠“恢复正常”回调，应用不应假设其自动回落。

### 4.7 `power.*`

| 键 | 类型 | 取值/单位 | 来源 |
|---|---|---|---|
| `power.batteryLevel` | number | 0..100（%）；未知省略 | `batteryInfo.batterySOC` |
| `power.chargingState` | string | `unknown`/`charging`/`discharging`/`full` | `batteryInfo.chargingStatus`（`NONE`→`unknown`） |
| `power.pluggedType` | string | `unknown`/`none`/`ac`/`usb`/`wireless` | `batteryInfo.pluggedType` |
| `power.plugged` | boolean | 是否接外部电源；`pluggedType` 未知时省略 | 派生 |
| `power.batteryTemperature` | number | °C（原始值 /10） | `batteryInfo.batteryTemperature` |
| `power.batteryVoltageMv` | number | mV（原始值 /1000） | `batteryInfo.voltage` |
| `power.batteryHealth` | string | `unknown`/`good`/`overheat`/`overvoltage`/`cold`/`dead` | `batteryInfo.healthStatus` |
| `power.batteryPresent` | boolean | 是否检测到电池 | `batteryInfo.isBatteryPresent` |
| `power.batteryCurrentMa` | number | mA | `batteryInfo.nowCurrent` |
| `power.capacityLevel` | string | `unknown`/`full`/`high`/`normal`/`low`/`warning`/`critical`/`shutdown` | `batteryInfo.batteryCapacityLevel` |
| `power.mode` | string | `normal`/`power_save`/`performance`/`extreme_power_save`/`custom_power_save`/`unknown` | `power.getPowerMode()` |
| `power.saveMode` | boolean | 是否处于任一种省电模式 | 派生自 `power.mode` |
| `power.standby` | boolean | 是否待机 | `power.isStandby()` |

`BATTERY_CHANGED`、`POWER_CONNECTED/DISCONNECTED`、`CHARGING/DISCHARGING`、`POWER_SAVE_MODE_CHANGED` 共用一个 250 ms 合并窗口重读全部电源字段。

### 4.8 `net.*`

| 键 | 类型 | 取值/说明 |
|---|---|---|
| `net.connected` | boolean | 是否存在默认网络（`getDefaultNetSync().netId != 0`） |
| `net.netId` | number | 默认网络 ID；无网络为 0 |
| `net.type` | string | `none`/`wifi`/`cellular`/`ethernet`/`bluetooth`/`vpn`/`unknown`；优先级 `ethernet > wifi > cellular > bluetooth > vpn` |
| `net.bearers` | string | 固定顺序过滤后逗号拼接，如 `wifi,ethernet` |
| `net.internet` | boolean | 含 `NET_CAPABILITY_INTERNET(12)` |
| `net.validated` | boolean | 含 `NET_CAPABILITY_VALIDATED(16)` |
| `net.metered` | boolean | 已连接且不含 `NET_CAPABILITY_NOT_METERED(11)` |
| `net.portal` | boolean | 含 `NET_CAPABILITY_PORTAL(17)` |
| `net.vpn` | boolean | 承载类型含 `BEARER_VPN(4)` |
| `net.upBandwidthKbps` | number | `NetCapabilities.linkUpBandwidthKbps`，未知/无网络省略 |
| `net.downBandwidthKbps` | number | `NetCapabilities.linkDownBandwidthKbps`，未知/无网络省略 |

通过 `connection.createNetConnection()` 监听 `netAvailable`/`netLost`/`netCapabilitiesChange`/`netConnectionPropertiesChange`/`netUnavailable`，200 ms 防抖重读。权限被拒绝/异常时降级为 `connected=false`、`type="unknown"`、其余布尔 false、带宽省略，并只记录一次警告。

### 4.9 `storage.*`

| 键 | 类型 | 来源 |
|---|---|---|
| `storage.totalBytes` / `freeBytes` | number | `storageStatistics.getTotalSizeSync()`/`getFreeSizeSync()`；异常回退 `statfs.get*SizeSync(ctx.filesDir)` |
| `storage.usedBytes` | number | 派生 `total - free` |
| `storage.appBytes` / `dataBytes` / `cacheBytes` | number | `storageStatistics.getCurrentBundleStats()`（异步，仅前台发布） |

前台每 60 s 轮询；`onBackground` 停止轮询；`onForeground` 立即刷新并重启。存储变化没有专用 `CFG_CHANGED_*` 位（是否新增 bit 18 为设计评审点，当前不定义），通过 `ChangedKeys` 与通用回调通知。

### 4.10 `device.*`（仅初始快照采集）

| 键 | 类型 | 说明 |
|---|---|---|
| `device.pcMode` | **string** | **仅等于**原始 `deviceInfo.deviceType`（如 `phone`/`tablet`/`2in1`/`default`）；禁止用键盘/指针等推导，禁止改为 boolean |
| `device.brand` / `manufacture` / `marketName` | string | 设备静态信息 |
| `device.productModel` / `hardwareModel` | string | 设备静态信息 |
| `device.osFullName` / `distributionOSName` / `distributionOSVersion` | string | 系统版本名 |
| `device.sdkApiVersion` | number | SDK API 级别 |

不采集：`udid`、`ODID`、`AAID`、序列号、IMEI/MEID、MAC、IP、SSID、`buildUser`/`buildHost`/`buildRootHash` 等。

### 4.11 `printer.*`（打印机摘要）

权限：`ohos.permission.PRINT`（normal / `system_grant`，安装期授予）。API 来自 `@kit.BasicServicesKit` 的 `print`（`@ohos.print`，系统能力 `SystemCapability.Print.PrintFramework`）。

| 键 | 类型 | 取值/说明 |
|---|---|---|
| `printer.available` | boolean | PrintFramework 可用且最近一次列表查询成功；不支持/权限失败/异常为 `false`；初始探针完成前不存在 |
| `printer.count` | number | 本次写入的 `printer.<n>.*` 条目数（0..16） |
| `printer.truncated` | boolean | 系统已添加打印机数 > 16 |
| `printer.<n>.id` | string | `getAddedPrinters()` 返回的 id（去重、按字典序排序后编号，n 从 0 起） |
| `printer.<n>.name` | string | `PrinterInformation.printerName`；单条查询失败为空串 |
| `printer.<n>.status` | string | `idle`/`busy`/`unavailable`/`unknown`（`PRINTER_IDLE(0)`/`PRINTER_BUSY(1)`/`PRINTER_UNAVAILABLE(2)`） |
| `printer.<n>.make`（可选） | string | `printerMake`；空/缺失时省略键 |
| `printer.<n>.description`（可选） | string | `PrinterInformation.description` 去首尾空白、截断至 160 字符；空/缺失时省略键 |
| `printer.<n>.pageSizes`（可选） | string | `capability.supportedPageSizes` 的 `PrintPageSize.name`（无则 `id`）逗号拼接；去重、最多 32 项、每项 ≤32 字符、总长 ≤512；为空省略键 |
| `printer.<n>.colorModes`（可选） | string | `capability.supportedColorModes` 映射：`mono`（`COLOR_MODE_MONOCHROME(0)`）、`color`（`COLOR_MODE_COLOR(1)`），逗号拼接；为空省略键 |
| `printer.<n>.duplexModes`（可选） | string | `capability.supportedDuplexModes` 映射：`none`（`DUPLEX_MODE_NONE(0)`）、`longEdge`（`1`）、`shortEdge`（`2`），逗号拼接；为空省略键 |
| `printer.<n>.orientations`（可选） | string | `capability.supportedOrientations` 映射：`portrait`（`0`）、`landscape`（`1`）、`reverseLandscape`（`2`）、`reversePortrait`（`3`），逗号拼接；为空省略键 |
| `printer.<n>.preferences`（可选） | string | `preferences` 的标量摘要（`;` 分隔）：`duplex=none|longEdge|shortEdge`、`quality=<n>`、`media=<≤24 字符>`、`page=<≤24 字符>`、`orientation=<n>`、`borderless`、`color=<n>`、`collate`；总长 ≤256，为空省略键 |

刷新策略：

- 启动异步探针 `refreshPrinters()`（不阻塞初始快照）；`onPrimaryForeground` 重读一次。
- `print.on('printerChange', cb)` 任何事件（ADDED/DELETED/STATE_CHANGED/INFO_CHANGED/PREFERENCE_CHANGED/LAST_USED_PRINTER_CHANGED）→ 固定 300 ms 合并窗口后重读全量列表（1 次 `getAddedPrinters` + 最多 16 次 `getPrinterInformationById`）。
- 单条详情失败写占位条目（`name=""`、`status="unknown"`、无 `make`/能力字段）；列表调用失败整体降级为 `available=false/count=0/truncated=false` 并 `del` 旧条目；每次会话只警告一次。
- 所有 `printer.*` 变化映射到 `CFG_CHANGED_PRINTER`（bit 17，`$00020000`）。

普通应用**不可得/不采集**：

- 缺纸/缺墨/缺粉/卡纸/门开/低墨等告警及任务状态（`MANAGE_PRINT_JOB`/`ENTERPRISE_MANAGE_PRINT`/`PRINTER_DRIVER` 为 `system_basic`，不申请）；
- 默认/最近使用打印机查询（`LAST_USED_PRINTER_CHANGED` 事件不提供查询值）；
- `uri`（可能含主机/IP）、`options`、`alias`、`selectedDriver`/`selectedProtocol` 不进入状态通道；`capability` / `preferences` / `description` 仅以上述固定枚举摘要或截断标量进入，**不**透传厂商 JSON；
- **状态通道采集器**不调用 `print.print`/`startPrint`、`startDiscoverPrinter`/`connectPrinter`、`addPrinter*`/`updatePrintJobState` 等操作类 API；打印提交由独立 `PrintBridge.ets`（用户触发 `TPrinter.BeginDoc/EndDoc`）完成，见 §6.6。

### 4.12 `CFG_CHANGED_*` 变化标志

`LongWord` 位掩码（Pascal 常量），一次信封可置多个位；`ChangedKeys` 含全部实际变化的完整键名（无对应标志位的键也会出现在 `ChangedKeys` 中）。

| 位 | 常量 | 值 | 触发键 |
|---:|---|---|---|
| 0 | `CFG_CHANGED_COLORMODE` | `$00000001` | `cfg.colorMode` |
| 1 | `CFG_CHANGED_DIRECTION` | `$00000002` | `cfg.direction` |
| 2 | `CFG_CHANGED_LANGUAGE` | `$00000004` | `cfg.language` |
| 3 | `CFG_CHANGED_LOCALE` | `$00000008` | `cfg.locale` |
| 4 | `CFG_CHANGED_DENSITY` | `$00000010` | `cfg.screenDensity`、`display.density`、`display.densityDPI`、`display.scaledDensity` |
| 5 | `CFG_CHANGED_FONTSCALE` | `$00000020` | `cfg.fontSizeScale`、`cfg.fontId`、`cfg.fontWeightScale` |
| 6 | `CFG_CHANGED_DISPLAYSZ` | `$00000040` | `display.width/height/availableWidth/availableHeight/orientation/rotation/foldStatus/foldMode` |
| 7 | `CFG_CHANGED_KEYBOARD` | `$00000080` | `input.keyboardPresent` |
| 8 | `CFG_CHANGED_TIMEFORMAT` | `$00000100` | `time.timeFormat` |
| 9 | `CFG_CHANGED_DATEFORMAT` | `$00000200` | `time.dateFormat` |
| 10 | `CFG_CHANGED_TIMEZONE` | `$00000400` | `time.timeZone` |
| 11 | `CFG_CHANGED_POINTER` | `$00000800` | `input.pointerPresent/mousePresent/touchpadPresent/touchPresent` |
| 12 | `CFG_CHANGED_THEME` | `$00001000` | `cfg.theme` |
| 13 | `CFG_CHANGED_MEMORY` | `$00002000` | `env.memoryLevel` |
| 14 | `CFG_CHANGED_POWER` | `$00004000` | `power.*` 全部字段 |
| 15 | `CFG_CHANGED_NETWORK` | `$00008000` | `net.*` 全部字段 |
| 16 | `CFG_CHANGED_LIFECYCLE` | `$00010000` | `env.lifecycle`、`env.foreground`、`display.screenOn`、`display.lockState` |
| 17 | `CFG_CHANGED_PRINTER` | `$00020000` | `printer.*` 全部字段 |
| —（评审点，不定义） | （建议 `CFG_CHANGED_STORAGE`，bit 18 = `$00040000`） | — | `storage.*` 仅通过 `ChangedKeys` 与通用回调通知 |

`want` 事件不设置任何 `CFG_CHANGED_*` 位；`device.*` 不设标志。

---

## 5. ArkTS 侧配置与开发

### 5.1 `AppConfig.ets` 集中配置

文件：`entry/src/main/ets/common/AppConfig.ets`

```ts
export const APP_LIB_NAME: string = 'lclwayland';
export const APP_ARGS: string = '';
```

#### `APP_LIB_NAME`

- 传给 `start()` 的 Pascal 库基名（**不带** `lib` 前缀和 `.so` 后缀）。
- 宿主 `PascalThreadMain` 实际 `dlopen("lib<APP_LIB_NAME>.so")`（裸库名）；`argv[0]` 为 `<resourceDir>/lib<APP_LIB_NAME>.so`（`resourceDir` 为空时回退裸库名）。
- 对应 `.so` 必须位于 `entry/libs/<abi>/lib<APP_LIB_NAME>.so` 且导出 `RunMain` 或 `MainProc`。

#### `APP_ARGS`（`RunMain` 的 `argv[1..N]` 模板）

- 定义位置：`AppConfig.ets`；传递链路：`Index.ets` 作为 `start()` 可选第 9 实参 → C++ `Start()` 存入 `g_pascalAppArgs` → `PascalThreadMain` 在 `RunMain` 分支解析为 `argv[1..N]`。
- 修改后必须重新构建 HAP；`onNewWant` 热启动**不会**重建 argv。
- 仅 `RunMain(argc, argv)` 路径使用；无参 `MainProc()` 回退路径完全不使用 `APP_ARGS`/argv。
- 例：

```ts
export const APP_ARGS: string =
  '--lang=zh -b debug --open=%want.uri% --label="中文 参数" --flags=%want.flags%';
```

**分词规则（先分词、后宏替换）：**

| 规则 | 说明 |
|---|---|
| 空白分隔 | 仅 ASCII 空格、`\t`、`\r`、`\n`；连续空白不产生空令牌；空/全空白模板 → 0 个令牌（`argc=1`，仅 `argv[0]`） |
| 引号分组 | `'...'`、`"..."` 内空白和另一类引号作为普通字符保留；引号不进入令牌；相邻片段拼接为同一令牌（`--x="a b"` → `--x=a b`） |
| 空令牌 | 显式 `''` 或 `""` 产生一个空字符串参数 |
| 双引号转义 | `\\`→`\`、`\"`→`"`、`\n`→换行、`\t`→制表、`\r`→回车；其他 `\x` 保留 `\` 与 `x` |
| 单引号 | 不做转义，原样保留 |
| 引号外反斜杠 | 转义下一个字符（如 `\ `→空格、`\'`→`'`、`\"`→`"`、`\\`→`\`）；行尾孤立 `\` 原样保留 |
| 未闭合引号 | 取到模板末尾并按已打开引号处理，记录警告 |
| 无 shell 语义 | 不做变量展开、通配符、命令替换、管道、重定向、`~` 展开、注释（`#` 是普通字符） |
| `%` 规则 | 分词阶段 `%` 是普通字符；随后令牌内单遍扫描：`%%`→字面 `%`；未知宏/不闭合 `%` 原样保留并警告（同模板同类警告去重） |
| 替换结果 | 不再分词、不再扫描宏；值中的空格/引号/`=`/换行/中文仍是一个 argv |
| 限额 | 模板 >4 KiB 按空串；令牌数 >64 丢弃后续；单令牌 >8 KiB 按 UTF-8 边界截断；累计 >32 KiB 丢弃后续 |

**`%want.<field>%` 宏表（大小写敏感，来源为 `setLaunchInfo` 的 9 个冷启动基础字段）：**

| 宏 | 来源 | 缺失/空值 |
|---|---|---|
| `%want.deviceId%` | `deviceId` | 空串 |
| `%want.bundleName%` | `bundleName` | 空串 |
| `%want.moduleName%` | `moduleName` | 空串 |
| `%want.abilityName%` | `abilityName` | 空串 |
| `%want.uri%` | `uri` | 空串 |
| `%want.type%` | `type`（MIME） | 空串 |
| `%want.action%` | `action` | 空串 |
| `%want.entities%` | `entitiesJson`（紧凑 JSON 数组文本） | `[]` |
| `%want.flags%` | `flagsText`（十进制字符串） | `0` |

不支持 `%uri%` 短名，也不支持 `%want.parameters%`/`%param.*%`（`parameters` 属完整 Want，通过 `LastWant`/`OnWant` 获取）。

### 5.2 `Index.ets` 的启动调用

```ts
import { APP_LIB_NAME, APP_ARGS, ... } from '../common/AppConfig';

wlhost.setSandboxPaths(
  ctx.filesDir, ctx.cacheDir, ctx.tempDir, ctx.resourceDir,
  ctx.databaseDir, ctx.preferencesDir, ctx.bundleCodeDir,
  ctx.distributedFilesDir, ctx.cloudFileDir);

result = wlhost.start(APP_LIB_NAME, sid, sw, sh, this.density,
                        ctx.filesDir, ctx.cacheDir, fontDir, APP_ARGS);
```

`start()` 前必须已调用 `setSandboxPaths`（否则 `resourceDir` 为空，cwd 不切换且 `argv[0]` 回退裸库名）。`start()` 前 8 参数与旧调用兼容；第 9 参数可省略。

### 5.3 `LclSystemState.ets`（采集器与唯一发布器）

位置：`entry/src/main/ets/common/LclSystemState.ets`。主要导出：

```ts
export const LCL_SYSTEM_STORAGE_POLL_MS: number = 60000;
export const LCL_SYSTEM_PRINTER_MAX_ENTRIES: number = 16;
export const LCL_SYSTEM_PRINTER_DEBOUNCE_MS: number = 300;

export function startSystemCollector(ctx: common.UIAbilityContext,
                                     launchParam: AbilityConstant.LaunchParam): void;
export function onPrimaryForeground(): void;
export function onPrimaryBackground(): void;
export function onPrimaryDestroy(): void;
export function onPrimaryConfigurationUpdate(config: Configuration): void;
export function publishSystemEnvelope(kind: 'snapshot' | 'delta' | 'want',
                                      reason: string,
                                      body: Record<string, Object>): boolean;
export function publishWantEnvelope(reason: string,
                                    wantFields: Record<string, Object>): boolean;
```

内部机制（扩展字段时应遵守）：

- 所有当前已知状态保存在 `gState: Map<string, StateValue>`；`applyStateChanges(setFields, delCandidates, reason)` 比较差异后经 `publishSystemEnvelope('delta', ...)` 发布，无变化不发布。
- `publishSystemEnvelope` 统一分配 `seq = ++gSeq`：`snapshot` 使用当前 `gRev`，`delta` 先 `++gRev`，`want` 为 `rev=0` 并写入 `receivedAt=ts`；序列化后 >64 KiB 直接拒绝并置 `gResyncPending`。
- `want` 信封超过 64 KiB 时会先丢弃 `parameters` 并置 `parametersOmitted:true` 重试一次（设计 9.2），仍超限才放弃。
- 初始快照 `startSystemCollector`：设置 `env.lifecycle=created`、`env.foreground=false`、`display.lockState=unknown` 等，读取同步字段后 `gRev++` 并发布 `snapshot(reason="initial")`，随后注册订阅并发起异步探针（时间格式、输入设备、BundleStats、打印机）。
- 前台 `onPrimaryForeground`：复制并刷新同步字段（config/timeZone/display/power/network/storage totals/input presence），任一键变化则 `gRev++`，发布 `snapshot(reason="foreground")`；启动 60 s 存储轮询并再发起异步探针。
- 后台 `onPrimaryBackground`：停止存储轮询，发布 `delta(reason="background")`。
- 销毁 `onPrimaryDestroy`：发布 `delta(reason="destroy")`（`lifecycle=destroyed`，尽力而为），随后取消所有订阅/监听（含 `print.off`、`NetConnection.unregister`、公共事件退订、`ApplicationContext.off('environment')`、清除全部定时器）、递增代次丢弃未完成异步结果。
- 同一进程内主实例重建再次调用 `startSystemCollector` 时，清空 `gState`、`gSeq`/`gRev` **继续保持单调递增**（不清零）。
- 订阅清单：公共事件（`BATTERY_CHANGED`、`POWER_CONNECTED/DISCONNECTED`、`CHARGING/DISCHARGING`、`POWER_SAVE_MODE_CHANGED`、`SCREEN_ON/OFF`、`SCREEN_LOCKED/UNLOCKED`、`TIMEZONE_CHANGED`、`DATE_CHANGED`、`TIME_CHANGED`、`LOCALE_CHANGED`）、`display` 变化/折叠、`inputDevice` 变化（由 `KeyboardDetector` 共享）、`connection.createNetConnection()` 事件、`print.on('printerChange')`、`ApplicationContext.on('environment')` 内存等级。

**新增一个状态字段的步骤：**

1. 在 `LclSystemState.ets` 对应 `readXxxInto`/`fillXxxFields` 中写入新键（或新增读取函数并挂入初始/前台/事件刷新）。
2. 若需要独立标志位：在 `LclSystemState.ets`（如涉及 flags 逻辑）与 `lcl_ohos_system.pas` 的 `FlagForKey`、接口常量、`CFG_CHANGED_*` 表同步新增（注意 bit 18 保留评审）。
3. 在 Pascal `lcl_ohos_system.pas` 的 `ExpectedKind`（类型校验）、`RebuildTypedState`（类型化记录）以及类型记录中增加字段；原始键值表会自动保存键，但类型化访问需要显式映射。
4. 更新本文档字段表与测试矩阵；必要时在 `LclWant.ets` 的 `parameters` 白名单/限额规则中处理。

### 5.4 `LclWant.ets`（Want v2 与 `parameters` 清洗）

主要导出：

```ts
export interface LaunchInfoStrings {
  deviceId: string; bundleName: string; moduleName: string; abilityName: string;
  uri: string; type: string; action: string; entitiesJson: string; flagsText: string;
}
export function buildLaunchInfo(want: Want | null): LaunchInfoStrings;
export function buildWantFields(want: Want | null,
                                launchParam: AbilityConstant.LaunchParam | null,
                                source: string): Record<string, Object>;
export function publishColdWant(want: Want | null,
                                launchParam: AbilityConstant.LaunchParam | null): boolean;
export function publishHotWant(want: Want | null,
                               launchParam: AbilityConstant.LaunchParam | null,
                               reason: string): boolean;
```

> 2026-12-18：原 `publishRelayWant` 已随主入口 `singleton` 改造删除；热 Want 只由 `EntryAbility.onNewWant` 以 `reason="newWant"` 发布。

`parameters` 清洗规则（`sanitizeParameters`）：

| 规则 | 处理 |
|---|---|
| 键名过滤 | 移除所有以 `lcl` 开头的键（不区分大小写），含 `lclWindowId/lclTitle/lclWidth/lclHeight/lclCsd` 等内部键 |
| 类型 | `string`/有限 `number`/`boolean`/`null` 保留；`undefined`/function/symbol/bigint 丢弃（丢弃的字段不出现在结果中） |
| 循环引用 | `Set<Object>` 记录祖先，遇循环丢弃该分支 |
| 深度 | 从 `parameters` 根对象（深度 0）算起 ≤ 4；超过 4 的子树丢弃 |
| 键数 | 整个 `parameters` 总键数 ≤ 64（根 + 嵌套对象累计） |
| 数组 | 单数组 ≤ 64 项，超出截断 |
| 字符串 | 单字符串 UTF-8 ≤ 4096 字节，按码点边界截断（不截断半个多字节字符） |
| 特殊对象 | `Date` 转 ISO 字符串；`ArrayBuffer`/TypedArray 丢弃；其他对象按可枚举键处理并受深度/键数限制 |
| 总大小 | `JSON.stringify(parameters)` UTF-8 ≤ 16 KiB；超限整个 `parameters` 置 `{}` 并 `parametersOmitted=true` |

`buildLaunchInfo` 规则：`entities` 只保留非空字符串、最多 64 项；`flags` 非负有限数取整，缺失/非法为 0；缺失字段为空串。

### 5.5 `EntryAbility.ets` / `WindowAbility.ets` / `WindowChromeController.ets` 集成要点

> 2026-12-18 主入口 `singleton` 改造后的当前实现（详见设计文档 §19、记录 §58）：

- **`EntryAbility`（module.json5 `launchType:"singleton"`，只承载主窗口/primary）**：
  1. `onCreate`：`setColorMode` → `wlhost.setLaunchInfo(...)`（9 个冷启动基础字段，`APP_ARGS` 宏源，必须在 `start()` 前）→ `startSystemCollector(this.context, launchParam)`（初始快照）→ `publishColdWant(want, launchParam)`（完整冷 Want）。不再解析 `lcl*` 参数，不再有 relay/次级分支。
  2. `onNewWant`：直接 `publishHotWant(want, launchParam, 'newWant')`；不重新 `setLaunchInfo`、不重建 argv、不重启采集器。运行中点击图标/`aa start -a EntryAbility` 由系统把 Want 交给同一实例。
  3. 生命周期：`onForeground`→`onPrimaryForeground()`（并请求既有启动权限一次）；`onBackground`→`onPrimaryBackground()`；`onConfigurationUpdate`→`onPrimaryConfigurationUpdate(newConfig)`；`onDestroy`→`onPrimaryDestroy()`，随后 `WindowRegistry.clearPrimary(this.context)`。
  4. `onWindowStageCreate`：`beginMainCurtain(1)` → `loadContent('pages/Index')` → `setPrimary` → `WindowChromeController.attach(windowStage, false)` → `reassertStartupCurtain(1)`；`onWindowStageDestroy` → `unregister(1)`。
- **`WindowAbility`（新增，`launchType:"multiton"`、`exported:false`，只承载次级主窗口）**：
  - `onCreate(want)` 解析 `lclWindowId/lclTitle/lclWidth/lclHeight/lclCsd`；仅 `requestedId > 1 && WindowRegistry.consumePendingMain(requestedId)` 为真才接受，否则 `onCreate rejected` + `terminateSelf()`。
  - `onWindowStageCreate`：`LocalStorage(lclWindowId/lclDensity/lclIsSub=false)` → `beginMainCurtain(id)` → `loadContent('pages/Window', storage)` → `register(id, ...)` → `attach(windowStage, true)` → `reassertStartupCurtain(id)`。
  - `onWindowStageDestroy`：`wlhost.closeWindow(id)` → `WindowRegistry.unregister(id)`。
  - 不加载 `pages/Index`、不调用 `setLaunchInfo`/`LclSystemState` 任何 API、不请求权限、不发布 Want；`onNewWant` 仅记录忽略日志。
- **`WindowChromeController`（新组合式共享控制器）**：`EntryAbility` 与 `WindowAbility` 各自实例化；原 `EntryAbility.hideDecor` 的窗口装饰、最大化/恢复/floating rect、`windowSizeChange`/`windowStatusChange`/`windowRectChange` 监听、`resizeMainInitial` 与 `noteMainContentReady` 原样迁入，回调顺序与 `WindowRegistry` 交互不变。
- **`WindowRegistry.createMain`**：`abilityName` 改为 `WindowAbility`，其余 `bundleName/moduleName/lcl*` 参数与 `setPending(e.id,true)`/`pendingMainIds` 校验不变；静态 `WindowRegistry` 由主入口与 `WindowAbility` 在同进程同 VM 共享（arm64 已验证）。

### 5.6 `KeyboardDetector.ets`

- 保持既有导出 `hasPhysicalKeyboard()`、`initKeyboardDetector()` 语义与 2 秒缓存。
- 新增导出：
  - `InputPresence` 接口：`keyboardPresent`/`mousePresent`/`touchpadPresent`/`touchPresent`；
  - `getInputPresence()`：返回当前缓存副本；
  - `refreshInputPresence(force?: boolean): Promise<InputPresence>`：共享枚举并返回最新值；
  - `setInputPresenceListener(cb | null)`：`LclSystemState` 注册唯一监听。
- 枚举 `inputDevice.getDeviceList()` → `getDeviceInfoSync(id)`；忽略 `isVirtual === true`；`sources` 映射 mouse/trackball、touchpad、touchscreen；键盘仍按 `KeyboardType.ALPHABETIC_KEYBOARD` 判定。只维护一个 `inputDevice.on('change')` 订阅，刷新完成后通知采集器。

### 5.7 打印机采集降级与扩展

- `capability` / `preferences` / `description` 已按固定白名单摘要采集（见 §4.11）：页尺寸仅取名称、颜色/双面/方向只映射固定枚举、偏好只取固定标量；不要直接把 `options` 或厂商 JSON 放入 `set`（`set` 只允许标量，且厂商 JSON 体积/隐私不可控）。
- 若需再新增打印机字段：只从 `PrinterInformation` 中选取经过隐私评审的标量并做长度限制；同时更新 `LclSystemState.ets`、`lcl_ohos_system.pas` 的 `IsPrinterEntryKey` / `ExpectedKind` / `GetPrinterFields` / `TWLPrinterEntry` 及本文档。
- 打印权限失败、PrintFramework 不支持、无打印服务均按 `available=false/count=0/truncated=false` 降级，不影响其他状态。

---

## 6. C++ 宿主与 NAPI 接口参考

### 6.1 `napi_init.cpp` 导出（共 24 项）

既有 18 项：`start`、`stop`、`attachWindow`、`detachWindow`、`resizeWindow`、`configurePrimaryWindow`、`focusWindow`、`closeWindow`、`dismissPopups`、`setWindowMetrics`、`setSandboxPaths`、`setWindowEventCallback`、`pointer`、`key`、`clearModifiers`、`imeCommit`、`imeDelete`、`version`。

后续新增/扩展 7 项（`start` 为参数扩展，不增加导出数量）：

| NAPI | 签名（`entry/src/main/cpp/types/libwlhost/Index.d.ts`） | 说明 |
|---|---|---|
| `start`（扩展） | `(appLibName, surfaceId, width, height, density, filesDir, cacheDir, fontDir, appArgs?) => string` | 8 个必填参数不变；可选第 9 参数 `appArgs` 为 `APP_ARGS` 原模板，缺失/非字符串/空串按空；模板 >4 KiB 记录警告并按空串 |
| `notifySystemState` | `(json: string) => boolean` | UTF-8 JSON 信封；空串/非字符串/首非空白字符不是 `{`/超 64 KiB/队列无空间返回 `false`；只接受 `snapshot`/`delta`/`want`（其他 kind 记为 `unknown` 入队，由 Pascal 忽略） |
| `setLaunchInfo` | `(deviceId, bundleName, moduleName, abilityName, uri, type, action, entitiesJson, flagsText: string) => void` | 保存兼作 `%want.<field>%` 宏源；非字符串/缺失按空串；超长截断并警告 |
| `printResult`（M3 新增） | `(jobId: number, state: string, ok: boolean, error: string) => boolean` | 构造独立 `{"v":1,"kind":"print","seq":N,"id":jobId,"ok":…,"state":"…","error":"…"}` 信封并入队（不占系统状态 `seq`/`rev`）；`jobId` 须在 `1..0x7fffffff`；`state` 仅保留字母/下划线（≤32 字符，空则 `unknown`）；`error` 截断 512 字节；队列满返回 `false` |
| `setHostCommandCallback`（文件桥新增） | `(cb: (cmd: HostCommand) => void) => void` | 注册宿主命令回调；`HostCommand = {type, reqId, x, y, offset, length, payload, data?: ArrayBuffer}`，`type=4` 为 `HC_FILE_PICKER`（`x`=picker 类型、`payload`=选项 JSON），`type=5` 为 `HC_FILE_IO`（`x`=FileIoOp、`y`=句柄/OpenMode、`payload`=URI、`data`=写数据）。`wlhost.stop()` 会释放命令 TSFN，`Index.ets` 的 `aboutToAppear` 每次重建后重新注册 |
| `notifyFilePickerResult`（新增） | `(reqId: number, resultJson: string) => boolean` | 文件选择器结果 `{"uris":[...],"code":0|-1|-2}`，包装为 `{"v":1,"kind":"picker","reqId":N,"json":"…"}` 入队（`take_event` → Pascal `WLSystemPump` → `WLSystemSetOnPickerResult`）；超限/队列满返回 `false` |
| `notifyFileIoResult`（新增） | `(reqId: number, resultJson: string, data?: ArrayBuffer) => boolean` | 唤醒阻塞在 C++ `HostFileIo` 的调用线程：`resultJson` 为 `{"code":0,"errCode":0,"handle":1,"n":123,"size":456}`，READ 额外带 `data`（≤1 MiB，`n` 字节）；无等待项/已关闭返回 `false` |

**不存在** `notifyConfiguration` 导出。另有独立 C 导出 `wlhost_print_submit(const char* json)`（非 NAPI，见 §6.6）；host 表 v6 槽位 `show_file_picker` / `file_io` 由 C 导出 `HostShowFilePicker` / `HostFileIo` 实现（不在 NAPI 模块内，见 §6.7）。

`setLaunchInfo` 限额与截断：

- `deviceId`/`bundleName`/`moduleName`/`abilityName`/`uri`/`type`/`action`：各 ≤ 8 KiB（UTF-8 码点边界截断）；
- `entitiesJson`：≤ 16 KiB；超长按完整数组元素边界截断为合法 JSON 数组，最坏回退 `"[]"`；
- `flagsText`：≤ 32 字符；非十进制由使用方忽略/按 0；
- 任一字段截断会记录一条汇总警告。

### 6.2 `PascalThreadMain` 入口解析与 argv

执行顺序：

1. `dlopen("lib" + g_pascalLibName + ".so", RTLD_NOW | RTLD_LOCAL)`（裸库名；不因 cwd 改变加载路径）。
2. **入口解析**：先 `dlsym(lib, "RunMain")`：
   - 找到：按 `int RunMain(int argc, char** argv)` 调用；
   - 未找到：再 `dlsym(lib, "MainProc")`，找到则按 `void MainProc(void)` 无参调用（不构造 argv、不读 `APP_ARGS`/`g_launchInfo`）；
   - 两者都不存在：记录 `dlsym RunMain/MainProc ... failed`，置 `g_pascalDone`、通知等待者并返回。
3. **`RunMain` 分支 argv 构造**：
   - `argv[0] = resourceDir.empty() ? ("lib" + g_pascalLibName + ".so") : (resourceDir + "/" + "lib" + g_pascalLibName + ".so")`（`resourceDir` 末尾已有 `/` 时不重复加）；
   - 取 `g_launchInfo` 快照与 `g_pascalAppArgs` 模板；按 5.1/9.4 规则分词 + 单遍 `%want.<field>%` 宏替换 + 限额；
   - `argvStorage` 在 `runMain(...)` 返回前保持存活，`argvPtr` 末尾为 `nullptr`。
4. `RunMain` 返回后（或 `MainProc` 返回后）：置 `g_pascalDone`、`g_pascalRunning=false`、通知、`PostAppExit()` 通知 ArkTS 退出、`StopInternal()` 清理队列；**不 `dlclose`**（避免 FPC finalization 在窗口/合成器拆除期间运行）。

日志标记（排查入口与参数时非常有用）：

```text
Pascal thread: dlopen liblclwayland.so
Pascal thread: RunMain begin lib=liblclwayland.so argc=... argv0=...
Pascal thread: RunMain end rc=0
Pascal thread: MainProc begin lib=liblclwayland.so
Pascal thread: MainProc end
dlsym RunMain/MainProc in libxxx.so failed: ...
```

### 6.3 应用目录设置 `ApplyAppDirectories`

- 调用位置：`setSandboxPaths()` 末尾、`Start()` 解析完 `g_sandboxPaths` 后（幂等）。
- 行为：
  - `HOME = <filesDir>`（`ctx.filesDir`，通过 `setenv("HOME", filesDir, 1)`）；
  - 若 `resourceDir`（`ctx.resourceDir`）非空：`chdir(resourceDir)`；成功则 `setenv("PWD", resourceDir, 1)`，失败记录 `chdir(...) failed, keeping current dir` 并保持原 cwd；
  - `resourceDir` 为空：只设置 `HOME`，不切换目录。
- **注意**：OHOS 上 `ctx.resourceDir` 本身已经是 resfile 目录（模拟器实测 `/data/storage/el1/bundle/entry/resources/resfile`），**不能**再拼接 `/resfile` 或 `/rawfile`。
- **占位资源**：若 HAP 的 `resources/resfile/` 为空/不存在，`ctx.resourceDir` 会返回空串，导致 cwd 无法切换。工程保留 `entry/src/main/resources/resfile/README.txt` 占位，请勿删除（除非有其它 resfile 资源）。
- 日志：

```text
app dirs: HOME=/data/storage/el2/base/haps/entry/files cwd=/data/storage/el1/bundle/entry/resources/resfile
```

### 6.4 桥接函数 `lcl_bridge_init` 与 `HostTakeEvent`

- `lcl_bridge_init(version, clientApi, hostApi)`：C 导出，`version` 必须 6；校验 client 表版本、`system_state_update != nullptr`、`hostApi != nullptr`；填 `take_event = &HostTakeEvent` 与全部既有 host 槽位（含 `show_file_picker = &HostShowFilePicker`、`file_io = &HostFileIo`）；保存回调（`system_state_update`、`file_picker_result`、`file_io_result`）、锁内交换队列、锁外逐条 flush。返回 `0`/`-1`/`-2`。
- `HostTakeEvent`：C 导出，锁内弹出队首并扣减 `g_eventBytes`（在 `std::move` 之前记录原始长度），锁外 `strdup` 返回；空队列返回 `nullptr`；调用方用 libc `free` 释放。
- 队列实现细节：`PushEvent` 持 `g_eventMutex`，超限时从队首找第一个 `kind != "want" && kind != "print" && kind != "picker"` 删除直到满足（`want`、未取走的打印结果与 picker 结果都不会被淘汰）；`ExtractTopLevelKind` 只做顶层 `"kind"` 扫描（跳过字符串与嵌套对象，不误匹配 `parameters` 内的 `kind`）。

### 6.5 宿主日志速查

| 前缀/关键字 | 含义 |
|---|---|
| `setSandboxPaths: files=... resource=...` | 9 个沙箱目录；`resource` 应为 `.../resources/resfile` |
| `app dirs: HOME=... cwd=...` | 应用目录设置结果 |
| `chdir(...) failed, keeping current dir` | `resourceDir` 无法进入（检查 resfile 占位/路径） |
| `Pascal thread: RunMain begin ...` / `MainProc begin` | 实际命中入口 |
| `dlsym RunMain/MainProc ... failed` | Pascal 库未导出两个入口或未更新库 |
| `notifySystemState: oversize ...` / `queue full drop` | 信封超限或队列拒绝 |
| `lcl_bridge_init OK (v6 flushed=N)` | 握手成功及初始化前 flush 条数 |
| `setLaunchInfo: one or more fields truncated` | 基础信息超限截断 |
| `APP_ARGS: unknown macro ...` / `token count exceeds` | `APP_ARGS` 宏/限额警告 |
| `wlhost_print_submit: queued bytes=N` / `... callback not set` | Pascal 打印请求已通过窗口事件 TSFN 发往 ArkTS / 回调尚未注册（返回 `-2`） |
| `LCLPrint: submit id=…/report id=… state=…/adapter layoutWrite … ok=…/adapter jobState … raw=… state=…` | ArkTS `PrintBridge` 打印提交、PDF 写入系统 fd、任务状态回传与结果上报 |
| `show_file_picker: req=N type=T opts=…` / `notifyFilePickerResult: reqId=N bytes=B pushed=P` | 宿主收到 picker 请求并转发 ArkTS / ArkTS 回传 picker 结果入队 |
| `LCLBridge: host command callback registered` / `dispatch type=… failed` | `HostBridge` 已注册宿主命令回调 / 分发异常（回 `-2`） |
| `LCLPicker: document picker req=N max=M` / `document save picker req=N name=…` / `picker empty result req=N -> canceled` / `picker canceled code=…` / `picker failed code=…` | ArkTS `FilePicker` 打开对应系统 picker 及取消/错误分类；空结果归一化为取消 `-1` |
| `LCLFileIo: open h=H fd=F mode=M size=S` / `fileio opN failed code=C: …` | ArkTS `FileIo` 打开句柄（`M` 为 `fs.OpenMode` 位掩码：0 READ_ONLY、1 WRITE_ONLY、2 READ_WRITE、578=CREATE|TRUNC|READ_WRITE）与各操作失败 |
| `file_io: timeout req=N op=O` / `file_io: post failed …` / `notifyFileIoResult: no pending reqId=N` | 宿主 `HostFileIo` 30 s 超时 / 命令投递失败 / 迟到或无效的文件 I/O 结果 |
| `picker result req=N code=C uris=U`（lcldiag） | Pascal 收到 picker 结果信封（`code`: 0 成功 / -1 取消 / -2 错误）；迟到结果在此行后由 `WLPickerResultDispatch` 丢弃 |

### 6.6 打印桥（`wlhost_print_submit` / `printResult` / `PrintBridge.ets`）

打印链路把 Pascal 的 `Printer4Lazarus` 兼容后端（`wayland/osprinters.pas`）接到 OHOS 系统打印框架；**ABI v6 函数表不变**（`WlHostApi` 208 字节 / `WlClientApi` 64 字节 / `WlWindowMetrics` 68 字节），宿主仅新增一个独立 C 导出与一个 NAPI 导出。

**端到端流程：**

```text
Pascal TOHOSPrinter（BeginDoc/EndDoc，每页 300 DPI 位图 → JPEG → FCL-PDF 多页 PDF）
  -> $HOME/print/wlprint_<yyyymmdd-hhnnss>_<jobId>.pdf
  -> OHOSBridgePrintSubmit(json)  [lcl_ohos_bridge.pas: dlsym("wlhost_print_submit")]
  -> libwlhost.so wlhost_print_submit(json)  [独立 C 导出，不在 v6 函数表中]
       -> g_windowTsfn（与窗口事件同一 TSFN）-> Index.ets setWindowEventCallback
  -> PrintBridge.handleWindowEvent(json)：识别并消费 {"type":"printSubmit",...}
  -> print.print(title, PrintDocumentAdapter, PrintAttributes, ctx)
       onStartLayoutWrite(jobId, oldAttrs, newAttrs, fd, cb)
         -> PrintBridge.copyPdfToFd(path, fd)（64 KiB 分块 readSync/writeSync）
         -> cb(jobId, PRINT_FILE_CREATED) 或 PRINT_FILE_CREATION_FAILED
       onJobStateChanged(jobId, state) / PrintTask on('succeed'|'fail'|'cancel'|'block')
       （adapter 重载被拒时回退 print.print([fileUri], ctx) + PrintTask 事件）
  -> wlhost.printResult(jobId, state, ok, error)  [NAPI，见 §6.1]
       -> PushEvent("print", {"v":1,"kind":"print","seq":N,"id":jobId,"ok":…,"state":"…","error":"…"})
  -> Pascal WLSystemPump（80 ms）-> ProcessEnvelope 识别 kind=="print"（不占状态 seq/rev）
  -> WLSystemSetOnPrintResult 回调 -> TOHOSPrinter.HandlePrintResult
  -> OnPrintJobResult(jobId, state, error)（UI 线程；demo 更新界面标签 + 诊断日志）
```

**`wlhost_print_submit(const char* json)`（C 导出）：**

- 输入为 UTF-8 JSON，`1..64 KiB` 且首个非空白字符必须是 `{`；内容原样经 `g_windowTsfn` 送到 ArkTS，由 `PrintBridge` 解析。
- 返回 `0` 已入队；`-1` 参数/格式错误；`-2` ArkTS 窗口事件回调尚未注册（`g_windowTsfn == nullptr`）；`-3` 内存不足；`-4` TSFN 投递失败。
- 旧宿主库没有该导出时 `OHOSBridgePrintSubmit` 返回 `-100`，Pascal 侧在 `EndDoc` 后以 `state="error"` 通知 `OnPrintJobResult`（不抛异常、不锁死 `pfPrinting`）。

**`printSubmit` 请求字段（Pascal → ArkTS）：**

| 字段 | 类型 | 说明 |
|---|---|---|
| `type` | string | 固定 `"printSubmit"` |
| `id` | number | Pascal 生成的正 31 位任务号（`TOHOSPrinter.LastJobId` / `JobState(jobId, …)` 使用同一值） |
| `title` | string | `Printer.Title`，缺省 `Document` |
| `files` | string[] | 仅 1 个 PDF 沙箱绝对路径（`$HOME/print/wlprint_*.pdf`） |
| `copies` | number | 份数 1..9999 → `PrintAttributes.copyNumber` |
| `directionMode` | number | `1` 纵向 → `DIRECTION_MODE_PORTRAIT`；`2` 横向 → `DIRECTION_MODE_LANDSCAPE` |
| `colorMode` | number | `0` 黑白 → `COLOR_MODE_MONOCHROME`；`1` 彩色 → `COLOR_MODE_COLOR` |
| `duplexMode` | number | `0` 单面 / `1` 长边 / `2` 短边 → `DUPLEX_MODE_NONE/LONG_EDGE/SHORT_EDGE` |
| `pageFrom` / `pageTo` | number | `0` 表示全部页；`pageFrom ≥ 1` 时写入 `PrintAttributes.pageRange.{startPage,endPage}` |
| `paper` | string | `A4` / `Letter` / `Legal` → `PrintAttributes.pageSize`（`PAGE_ISO_A4` / `PAGE_LETTER` / `PAGE_LEGAL`）；自定义纸张为空串（PDF 页面已是最终尺寸） |

**打印状态映射（`onJobStateChanged` 的数值 `state`）：**

| 原始值 | 名称 | 回传 `state` | 说明 |
|---|---|---|---|
| 0 | `PREVIEW_DESTROY` | `closed` | 预览界面销毁（非终态上报；等待 PrintTask 结果） |
| 1 | `PRINT_TASK_SUCCEED` | `succeed` | 终态（`ok=true`） |
| 2 | `PRINT_TASK_FAIL` | `fail` | 终态（`error="print job failed"`） |
| 3 | `PRINT_TASK_CANCEL` | `cancel` | 终态（`error="print job cancelled"`） |
| 4 | `PRINT_TASK_BLOCK` | `block` | 阻塞（非终态） |
| 5 | `PREVIEW_ABILITY_DESTROY_FOR_CANCELED` | `cancel` | 终态（用户关闭预览/取消；SDK d.ts 未列出，取原生枚举 `Print_JobDocAdapterState` 值 5） |
| 6 | `PREVIEW_ABILITY_DESTROY_FOR_STARTED` | `closed` | 预览因任务开始而关闭（非终态；后续由 PrintTask 给出结果） |

`PrintBridge` 在看到首个终态（`succeed`/`fail`/`cancel`/`error`）后只上报一次；`submitted` 在 `print.print(...)` 返回 `PrintTask` 后立即上报。`error` 用于文件缺失/不可读、PDF 写入 fd 失败、PrintFramework 不可用、UIAbilityContext 未设置、两条 `print.print` 路径都抛错等本地错误。

**打印结果信封（`wlhost.printResult` → `PushEvent("print", …)`）：**

```json
{"v":1,"kind":"print","seq":7,"id":1029115905,"ok":false,"state":"cancel","error":"print job cancelled"}
```

- `kind:"print"` 与 `snapshot`/`delta`/`want` 并列，但**没有 `rev`**、不进入 `WLSystemState`，不消耗状态机的 `seq` 连续性判断；`ProcessEnvelope` 识别后直接分派 `ProcessPrintResult` → `FOnPrintResult`（`WLSystemSetOnPrintResult`，由 `OSPrinters` 初始化时注册到 `TOHOSPrinter.HandlePrintResult`）。
- 队列满淘汰保护 `kind == "want"` 与 `kind == "print"`；`printResult` 仅在确实无法入队时返回 `false` 并记 hilog 警告。
- Pascal 侧 `TWLPrintJobResult`：`JobId`、`Ok`、`State`、`Error`；`WLSystemDiag(const AText: string)` 可把诊断行送给 `WLSystemSetDiagHook` 注册的钩子。`HandlePrintResult` 对终态（`succeed`/`fail`/`cancel`/`closed`/`error`）删除对应临时 PDF。

**Pascal 打印后端要点（`wayland/osprinters.pas`）：**

- `TOHOSPrinter` 继承 LCL `TPrinter`，在 `OSPrinters` 初始化时赋给全局 `Printer`；`TPrinterCanvas` 由 `TOHOSPrinterCanvas` 实现，使用离屏 `TLazIntfImage` + `TLazCanvas`（默认 `OHOSPrintDefaultDPI=300`，按 `PaperSize` 像素尺寸分配页面），`Canvas.Handle := HDC(FPageCanvas)` 复用 CustomDrawn 的矢量/图片绘制；仅覆写 `TextOut` / `TextRect` / `TextExtent` / `GetTextMetrics`，用 `WlDrawText`（同屏字体回退链，支持中文/样式/复杂文本）在打印 DPI 下栅格化文字。
- 每页在 `EndPage` 用 `TFPWriterJPEG`（质量 `OHOSPrintDefaultJPEGQuality=88`）编码并写入 FCL-PDF `TPDFDocument`（`poUseRawJPEG, poUTF16info` + 自定义 `TPDFPaper` 物理尺寸匹配页位图）；`DoEndDoc` 保存 PDF 并调用 `OHOSBridgePrintSubmit`；错误通过 `OnPrintJobResult(jobId, 'error', msg)` 通知而不从 `EndDoc` 抛出。
- 纸张支持 `A4` / `Letter` / `Legal` 及 `PaperSize.PaperRect` 自定义尺寸；`Orientation` 改变后续页位图尺寸（页尺寸取自 `PaperSize`），因此可在 `NewPage` 前切换横向/纵向；`Copies` / `DuplexMode` / `ColorMode` / `PageFrom` / `PageTo` 随请求发送到 `PrintAttributes`。
- `Printer.Printers` 来自 `WLSystemState.Printer`（`WLSystemGetPrinter`）；无打印机时提供占位项 `'OHOS Print (system dialog)'`，使 `TPrinter.Copies` / `PageWidth` 等仍可用。`DoResetPrintersList` 调用 `inherited` 以清除 `pfPrintersValid`，保证 `Printer.Refresh` 后列表重新枚举。
- 启动时清理 `$HOME/print/wlprint_*.pdf` 残留；`RawMode` 不支持（抛出 `EPrinter`）。
- `wayland/printersdlgs.pp` 提供纯代码构建的 `TPrintDialog`（份数 / 页码范围 / 打印到文件提示，同步 `TOHOSPrinter.PageFrom/PageTo`）、`TPrinterSetupDialog`（打印机 / 纸张 / 方向 / 份数 / 双面 / 彩色黑白）与 `TPageSetupDialog`（纸张 / 方向）；最终打印机、份数、纸张等仍可在系统打印预览界面调整。

### 6.7 文件选择器与文件流桥（`show_file_picker` / `file_io` / `FilePicker.ets` / `FileIo.ets`）

文件选择器与 `TOHOSFileStream` 直接使用 **ABI v6 预留槽位**（`WlHostApi` 208B / `WlClientApi` 64B / `WlWindowMetrics` 68B 不变，`lcl_bridge.h` 未改）：host 表 `show_file_picker`（offset 80）、`file_io`（offset 88）；client 表 `file_picker_result`（offset 16）、`file_io_result`（offset 24）。**无需任何新增权限**（系统 Picker 由文件管理/图库以临时授权返回 `file://docs/...` URI）。

**端到端流程：**

```text
[Picker] Pascal TCDWSFileDialog.ShowModal -> ShowOHOSFileDialog
  -> WLShowFilePicker(reqId, type, opts) -> host show_file_picker -> HostShowFilePicker
  -> HostCommand{type=4 (HC_FILE_PICKER)} -> setHostCommandCallback -> HostBridge.dispatch
  -> FilePicker.showFilePicker(ctx, reqId, type, opts)
       type 0 DocumentViewPicker.select / 1 PhotoViewPicker / 2 AudioViewPicker / 3 DocumentViewPicker.save
  -> wlhost.notifyFilePickerResult(reqId, {"uris":[...],"code":0|-1|-2})
  -> PushEvent("picker", {"v":1,"kind":"picker","reqId":N,"json":"…"})
  -> Pascal WLSystemPump (80 ms 定时器 + ShowModal 等待循环) -> ProcessPickerResult -> WLSystemSetOnPickerResult
  -> WLPickerResultDispatch（只接收 FActivePickerReqId）-> WLFilePickerPoll
  -> Dlg.Files / Dlg.FileName / Dlg.UserChoice=mrOk（取消/超时/错误保持 mrCancel）

[File I/O] Pascal TOHOSFileStream -> WLFileIoCall(op, arg, offset, length, uri, data)
  -> host file_io -> HostFileIo(reqId, …)  [调用线程阻塞在 g_fileIoCv，30 s 超时]
  -> HostCommand{type=5 (HC_FILE_IO)} -> HostBridge.dispatch -> FileIo.handleFileIo(cmd)
  -> fs.openSync/readSync/writeSync/truncateSync/fsyncSync/closeSync/statSync/unlinkSync
  -> wlhost.notifyFileIoResult(reqId, {"code":0,"errCode":0,"handle":H,"n":N,"size":S}[, ArrayBuffer])
  -> 唤醒 HostFileIo -> client file_io_result 回调 -> Pascal WLFileIoResultDispatch -> 返回
```

**Picker 协议要点：**

- 请求选项：Document/Photo/Audio 为 `{"max":N,"suffix":[".txt",…],"mime":"image|video"}`（`ofAllowMultiSelect` → `max=100`，单选 `max=1`；`*.*` 过滤忽略；后缀来自 `Filter` 奇数段）；Save 为 `{"name":"文件名","suffix":[…]}`
- 结果 JSON：`{"uris":["file://docs/…"],"code":0}` 成功；`{"uris":[],"code":-1}` 用户取消；`{"uris":[],"code":-2}` 错误/忙/无 context。**API 24 模拟器实测 `DocumentViewPicker.select/save` 取消时 resolve 出 `[]` 而非 reject**，`FilePicker.ets` 统一把 `code===0 && uris.length===0` 归一化为 `code=-1`（真机取消错误码 `13900042` / `13900015` 同样映射 `-1`）。
- Pascal 等待上限 `WLFilePickerTimeoutMs`（默认 120000 ms，可调）；等待循环 `Application.ProcessMessages + WLSystemPump + WLFilePickerPoll`（10 ms 间隔）；超时/取消后清 `FActivePickerReqId`，之后系统 picker 迟到结果照常入队并由 `WLPickerResultDispatch` 丢弃；`pickerBusy` 释放前拒绝新请求（回 `-2`）。
- 系统 picker 同时只允许一个：`FilePicker.ets` 的 `pickerBusy` 串行化；`ShowModal` 要求主线程调用（非主线程记录诊断并直接返回）。
- 模拟器交互：系统 picker 普通单击为单选；`ofAllowMultiSelect` 需长按文件行 → 菜单“多选”（或工具栏/空白处菜单“多选”）进入复选模式后逐个勾选；进入文件夹会退出多选模式。

**File I/O 协议要点：**

- 操作码：0 OPEN（`arg`=OpenMode，`uri`）、1 READ（`arg`=句柄，`offset/length`，回 `n` + ArrayBuffer）、2 WRITE（`arg`=句柄，`offset/length`，`data`）、3 TRUNCATE（`arg`=句柄，`length`=新大小）、4 FSYNC、5 CLOSE、6 STAT（`uri`）、7 DELETE（`uri`）。单次数据 ≤1 MiB（`WLFileIoMaxChunk`），`TOHOSFileStream.Read/Write` 自动分块循环。
- 返回 JSON：`{"code":0,"errCode":0,"handle":1,"n":123,"size":456}`；`code=0` 成功、`-2` 错误（`errCode` 为 `BusinessError.code`）；宿主错误码 `-3` 超时、`-4` 投递失败（同样以 `code=-2` 回调，`errCode` 为 -3/-4）。
- 宿主 `HostFileIo` 同步阻塞：C++ 持有 `g_fileIoMap[reqId]` 待决项并等待 `g_fileIoCv`（30 s），JS 线程 `FileIo` 同步执行 `fs.*Sync` 后 `notifyFileIoResult` 唤醒；`StopInternal` 置 `g_fileIoShutdown` 并唤醒全部等待者。`WLSystemPump` 不参与文件 I/O。
- Pascal `TOHOSFileStream` OpenMode 映射：`fmOpenRead→0 (READ_ONLY)`、`fmOpenWrite→1 (WRITE_ONLY)`、`fmOpenReadWrite→2 (READ_WRITE)`、`fmCreate→64|512|2 (CREATE|TRUNC|READ_WRITE)`（实测 hilog `mode=578`）；`Read/Write/Seek/Position/Size/SetSize(TRUNCATE)` 可用，失败置 `FBroken` 后抛 `EStreamError`，`Destroy` 自动 CLOSE。
- `WLUriToPath(uri)` 要求 `file://` 前缀并 `%XX` 解码，但不保证路径可直接 `open()`；只接受普通路径的库请用 `WLUriToLocalFile(uri, cacheDir)` 复制到沙箱缓存（实测 `.../files/streamtest_cache/<文件名>` 可被普通 `TFileStream` 读取）。
- 注意：`TOHOSFileStream` 在调用线程（通常是 Pascal UI 线程）同步阻塞，慢速 URI 会阻塞界面；大文件读写请在后台线程或先复制到沙箱。picker 与文件 I/O 共用 Pascal `WLNextRequestId` 单调计数器（日志中请求号会跨两者跳号，属正常）。

**Pascal 侧公开接口（`wayland/ohosfileio.pas`，只依赖 FPC RTL + `lcl_ohos_system`）：**

```pascal
uses ohosfileio;

Dlg := TOpenDialog.Create(nil);
try
  Dlg.Filter := 'Text files (*.txt)|*.txt|All files (*.*)|*.*';
  Dlg.Options := Dlg.Options + [ofAllowMultiSelect];
  if Dlg.Execute then
    for I := 0 to Dlg.Files.Count - 1 do
      { Dlg.Files[I] 为 file://docs/... URI } ;
finally
  Dlg.Free;
end;

Fs := TOHOSFileStream.Create(Uri, fmOpenRead);  { 或 fmCreate / fmOpenReadWrite }
try
  N := Fs.Read(Buf, SizeOf(Buf));                { 自动按 1 MiB 分块 }
  Fs.Position := 0;
  Fs.Size := 4096;                               { TRUNCATE }
finally
  Fs.Free;
end;

LocalPath := WLUriToLocalFile(Uri, IncludeTrailingPathDelimiter(HomeDir) + 'cache');
```

- 低层 API：`WLFilePickerAvailable`、`WLShowFilePicker` / `WLFilePickerPoll` / `WLFilePickerCancel`、`WLFileIoAvailable` / `WLFileIoOpen` / `WLFileIoRead` / `WLFileIoWrite` / `WLFileIoTruncate` / `WLFileIoFsync` / `WLFileIoClose` / `WLFileIoStat` / `WLFileIoDelete`、`WLFilePickerTimeoutMs`、`WLNextRequestId`。
- 典型用法见外部 demo `F:\Lazarus48_fpc331\TyControls-3.0.5\examples\demo\mainform.pas` 的 `MnuFileOpenClick` / `MnuFileSaveAsClick` / `MnuFileStreamTestClick`（`Stream Self-Test...` 覆盖文本/二进制/Seek/1.3 MB 分块写读/Truncate/`WLFileIoStat`/`WLUriToLocalFile`/超时 11 步）。

---

## 7. Pascal 侧开发与使用（`lcl_ohos_system.pas`）

### 7.1 位置与依赖

- 文件：`pascal/wayland/lcl_ohos_system.pas`（LCL Wayland 框架单元）。
- 只依赖 FPC RTL `SysUtils`；**不依赖** TyControls、`customdrawn_waylandproc`、`fpjson`。
- `uses` 加入 `lcl_ohos_system` 即可；推荐应用库 `lclwayland.lpr` 结构见 7.4。

### 7.2 类型与常量

```pascal
const
  WLSystemEnvelopeVersion = 1;
  WLSystemMaxEnvelopeBytes = 64 * 1024;
  WLSystemMaxPendingEvents = 256;
  WLSystemMaxPendingBytes = 2 * 1024 * 1024;
  WLSystemMaxPumpEventsPerTick = 64;
  WLSystemMaxArgv = 65;

  CFG_CHANGED_COLORMODE  = LongWord($00000001);
  CFG_CHANGED_DIRECTION  = LongWord($00000002);
  CFG_CHANGED_LANGUAGE   = LongWord($00000004);
  CFG_CHANGED_LOCALE     = LongWord($00000008);
  CFG_CHANGED_DENSITY    = LongWord($00000010);
  CFG_CHANGED_FONTSCALE  = LongWord($00000020);
  CFG_CHANGED_DISPLAYSZ  = LongWord($00000040);
  CFG_CHANGED_KEYBOARD   = LongWord($00000080);
  CFG_CHANGED_TIMEFORMAT = LongWord($00000100);
  CFG_CHANGED_DATEFORMAT = LongWord($00000200);
  CFG_CHANGED_TIMEZONE   = LongWord($00000400);
  CFG_CHANGED_POINTER    = LongWord($00000800);
  CFG_CHANGED_THEME      = LongWord($00001000);
  CFG_CHANGED_MEMORY     = LongWord($00002000);
  CFG_CHANGED_POWER      = LongWord($00004000);
  CFG_CHANGED_NETWORK    = LongWord($00008000);
  CFG_CHANGED_LIFECYCLE  = LongWord($00010000);
  CFG_CHANGED_PRINTER    = LongWord($00020000);
```

主要记录类型（完整定义见单元 interface）：

- `TWLWantInfo`：`Valid`、`Seq`、`Source`（`cold`/`hot`）、`LaunchReason`/`LaunchReasonCode`、`LastExitReason`/`LastExitReasonCode`、`ReceivedAt`、`DeviceId`、`BundleName`、`ModuleName`、`AbilityName`、`Uri`、`MimeType`（JSON 字段 `type`）、`Action`、`Entities: array of string`、`Flags: QWord`、`ParametersJson`、`ParametersOmitted`。
- `TWLSystemState`：`HasSnapshot`、`LastSeq`、`LastRev`、`LastUpdateTs` 以及 `Config`/`Time`/`Display`/`Input`/`Env`/`Power`/`Net`/`Storage`/`Printer`/`Device` 子记录。
- `TWLPrinterState`：`Available`、`Count`、`Truncated`；`TWLPrinterEntry`：`Id`、`Name`、`Status`、`Make`、`Description`、`PageSizes`、`ColorModes`、`DuplexModes`、`Orientations`、`Preferences`。
- `TWLPrintJobResult`：`JobId`、`Ok`、`State`、`Error`（来自 `kind:"print"` 信封，见 §6.6）。
- `TWLFilePickerResult`：`ReqId`、`Uris: TStringArray`、`Code`（0 成功 / -1 用户取消 / -2 错误，来自 `kind:"picker"` 信封，见 §6.7）。
- 回调/函数指针：`TWLSystemStateChangeEvent = procedure(AFlags: LongWord; const AChangedKeys: array of string) of object;`、`TWLWantEvent = procedure(const AWant: TWLWantInfo) of object;`、`TWLPrintResultEvent = procedure(const AResult: TWLPrintJobResult) of object;`、`TWLFilePickerResultEvent = procedure(const AResult: TWLFilePickerResult);`、`TWLSystemDiagProc = procedure(const AText: string);`。

### 7.3 公共 API 参考

```pascal
var
  WLSystemState: TWLSystemState;   { 只读约定；由 UI 线程 WLSystemPump 更新 }

{ 生命周期/初始化 }
procedure WLSystemInitFromArgv(AArgc: Integer; AArgv: PPChar); // RunMain 保存 argv；MainProc 传 0,nil
procedure WLSystemMarkReady;                                  // Application.Initialize 之后调用
procedure WLSystemSetHostTakeEvent(AFn: TWLSystemTakeEventFn); // 由 WLBridgeConnect 调用，应用无需调用
procedure WLSystemAcceptPushJson(AJson: PChar);               // 桥接 flush 回调入口；只复制
procedure WLSystemPump;                                       // UI 线程处理待处理 + take_event 队列（每 tick ≤64）
procedure WLSystemSetDiagHook(AHook: TWLSystemDiagProc);
procedure WLSystemDiag(const AText: string);                 // 把诊断行交给已注册的 diag hook

{ 回调注册 }
procedure WLSystemSetOnStateChange(AEvent: TWLSystemStateChangeEvent);
procedure WLSystemSetOnWant(AEvent: TWLWantEvent);
procedure WLSystemSetOnPrintResult(AEvent: TWLPrintResultEvent); // 打印结果（kind:"print"，不占 seq/rev）
procedure WLSystemSetOnPickerResult(AEvent: TWLFilePickerResultEvent); // picker 结果（kind:"picker"，不占 seq/rev；ohosfileio 初始化时注册）

{ 状态查询 }
function WLSystemGetState: TWLSystemState;
function WLSystemHasKey(const AKey: string): Boolean;
function WLSystemGetLastWant: TWLWantInfo;
function WLSystemHasLastWant: Boolean;
function WLSystemNeedsResync: Boolean;
function WLSystemLastSeq: Int64;
function WLSystemLastRev: Int64;
function WLSystemGetPrinter(AIndex: Integer; out AEntry: TWLPrinterEntry): Boolean;

{ argv 只读查询 }
function WLSystemArgv0: string;
function WLSystemArgCount: Integer;      { 含 argv[0]；MainProc / 未初始化为 0 }
function WLSystemArg(AIndex: Integer): string; { 越界返回空串并只警告一次 }
```

### 7.4 应用库模板（`RunMain` + `MainProc`）

```pascal
library mylclapp;

{$mode objfpc}{$H+}
{$codepage utf8}

uses
  {$IFDEF UNIX}{$IFDEF UseCThreads}cthreads,{$ENDIF}{$ENDIF}
  Interfaces, Forms, SysUtils, LCLProc,
  customdrawn_waylandproc, lcl_ohos_system,
  mymainform;   { 你的主窗体单元 }

procedure WLDiagLog(const S: string);
var
  F: Text;
  FN: string;
begin
  FN := GetEnvironmentVariable('HOME');   { HOME = filesDir }
  if FN = '' then Exit;
  FN := IncludeTrailingPathDelimiter(FN) + 'lcldiag.log';
  try
    AssignFile(F, FN);
    if FileExists(FN) then Append(F) else Rewrite(F);
    try WriteLn(F, S); finally CloseFile(F); end;
  except end;
end;

procedure StartLCL(AArgc: Integer; AArgv: PPChar; const AEntry: string);
begin
  DefaultSystemCodePage := CP_UTF8;
  WLDiagLog(AEntry + ' enter');
  WLSystemSetDiagHook(@WLDiagLog);
  WLSystemInitFromArgv(AArgc, AArgv);       { RunMain: argv；MainProc: 0,nil }
  if WLBridgeConnect then
    WLDiagLog('lcl_bridge_init connected')
  else
    WLDiagLog('lcl_bridge_init FAILED');
  Application.Title := 'My LCL App';
  Application.CaptureExceptions := True;
  Application.Scaled := True;
  Application.Initialize;
  WLSystemMarkReady;                        { 必须在此之后才可 WLSystemPump }
  WLSystemPump;                             { CreateForm 前应用初始 snapshot 与冷 Want }
  Application.CreateForm(TMainForm, MainForm);
  Application.OnException := @MainForm.AppException;
  Application.Run;
end;

function RunMain(argc: Integer; argv: PPChar): Integer; cdecl; export;
begin
  Result := 0;
  StartLCL(argc, argv, 'RunMain');
end;

procedure MainProc; cdecl; export;
begin
  StartLCL(0, nil, 'MainProc');
end;

exports
  RunMain name 'RunMain',
  MainProc name 'MainProc';

end.
```

> 说明：宿主优先调用 `RunMain(argc, argv)`；只有库不导出 `RunMain` 时才调用无参 `MainProc()`。同时导出两者时 `MainProc` 仅作为兼容/回退入口，不会在正常启动中被调用。`MainProc` 路径下 `WLSystemArgCount=0`、`WLSystemArgv0=''`，`APP_ARGS` 不参与。

### 7.5 回调语义与使用示例

#### 7.5.1 注册状态回调

```pascal
uses mymainform_unit, lcl_ohos_system;

procedure TMainForm.HandleSystemState(AFlags: LongWord; const AChangedKeys: array of string);
var
  S: TWLSystemState;
  P: TWLPrinterEntry;
  I: Integer;
begin
  S := WLSystemGetState;   { 或直接读 WLSystemState；均在 UI 线程 }

  if (AFlags and CFG_CHANGED_THEME) <> 0 then
  begin
    { 自绘 chrome / TyControls 可调用 RefreshFromSystem }
  end;
  if (AFlags and CFG_CHANGED_POWER) <> 0 then
  begin
    if WLSystemHasKey('power.batteryLevel') then
      Caption := Format('Battery %d%%', [WLSystemState.Power.BatteryLevel]);
  end;
  if (AFlags and CFG_CHANGED_NETWORK) <> 0 then
  begin
    if not S.Net.Connected then
      { 显示离线提示 };
  end;
  if (AFlags and CFG_CHANGED_PRINTER) <> 0 then
  begin
    for I := 0 to WLSystemState.Printer.Count - 1 do
      if WLSystemGetPrinter(I, P) then
        { 使用 P.Id / P.Name / P.Status('idle'|'busy'|'unavailable'|'unknown') / P.Make };
  end;
end;

{ 在主窗体创建前或初始化段注册 }
WLSystemSetOnStateChange(@HandleSystemState);
```

要点：

- 回调在 UI 线程 `WLSystemPump` 内执行；回调内再次调用 `WLSystemPump` 会直接返回（重入保护）。
- 回调异常被捕获并记录，不影响后续事件；回调内避免长时间阻塞（重活可用 `Application.QueueAsyncCall`）。
- 没有专用标志位的键（如 `storage.*`）仍会出现在 `AChangedKeys` 中，可遍历该数组比较；也可用 `WLSystemHasKey('...')` 判断数值/布尔键是否存在。
- `WLSystemNeedsResync` 为 `True` 表示检测到 `seq`/`rev` 缺口（例如队列溢出淘汰），可提示等待下一次前台/快照自愈；框架不提供反向 NAPI 主动请求同步。

#### 7.5.2 冷/热 Want

```pascal
procedure TMainForm.HandleWant(const AWant: TWLWantInfo);
begin
  if AWant.Valid then
  begin
    if AWant.Uri <> '' then
      { 打开 AWant.Uri } ;
    { AWant.ParametersJson 为清洗后的 JSON 对象文本（'{}' 表示无参数） }
    { AWant.ParametersOmitted 为 True 表示因超过 16 KiB 被丢弃 }
  end;
end;

{ 注册后对已到达的冷 Want 可立即查询 LastWant }
WLSystemSetOnWant(@HandleWant);
if WLSystemHasLastWant then
  HandleWant(WLSystemGetLastWant);
```

- 主窗体 `OnCreate` 时首次 `WLSystemPump` 已在 `CreateForm` 之前执行，因此冷启动 `LastWant` 已可用（`WLSystemHasLastWant=True`，除非事件丢失）；热启动由 80 ms 定时器拉取触发 `OnWant`。
- `WLSystemArgv0`/`WLSystemArgCount`/`WLSystemArg(i)` 读取 `RunMain` 的 argv（`argv[0]` 为 `<resourceDir>/lib<appLib>.so`，`argv[1..]` 为 `APP_ARGS` 展开结果）；`MainProc` 路径下为 0 个参数。

#### 7.5.3 TyControls 系统主题钩子

不修改 TyControls 库源码，由应用设置公开钩子：

```pascal
uses ..., tyControls.StyleModel, lcl_ohos_system;

function LCLOHOSSystemModeHook: string;
begin
  if WLSystemHasKey('cfg.theme') and
     ((WLSystemState.Config.Theme = 'dark') or (WLSystemState.Config.Theme = 'light')) then
    Result := WLSystemState.Config.Theme   { 'dark' / 'light' }
  else
    Result := '';                           { 未知时让 TyControls 走默认回退 }
end;

initialization
  TySystemModeHook := @LCLOHOSSystemModeHook;
```

`cfg.theme` 由 `cfg.colorMode` 归一化派生；`not_set`/`unknown` 返回空串，不要返回 `'unknown'`。当前构建脚本编译的 TyControls 示例 `mainform.pas` 已按上述方式接入。

#### 7.5.4 诊断日志

```pascal
WLSystemSetDiagHook(@WLDiagLog);
```

诊断钩子只输出 `kind/seq/rev/reason` 与错误摘要，不输出 `parameters` 原文、完整 URI 查询串、设备标识或 argv 令牌值。`WLSystemPump` 对单条异常捕获后继续处理后续事件。

---

## 8. Want v2、冷/热启动与多实例

### 8.1 Want v2 顶层字段

`kind:"want"` 信封顶层字段：

| 字段 | 类型 | 说明 |
|---|---|---|
| `source` | string | `"cold"` 或 `"hot"` |
| `launchReason` / `launchReasonCode` | string / number | `AbilityConstant.LaunchReason` 枚举名与数值；未知值名 `"UNKNOWN"`、保留原 code |
| `lastExitReason` / `lastExitReasonCode` | string / number | `AbilityConstant.LastExitReason` 枚举名与数值 |
| `seq` | number | 与信封 `seq` 相同（发布器同步） |
| `receivedAt` | number | 发布器写入，与信封 `ts` 相同 |
| `deviceId` / `bundleName` / `moduleName` / `abilityName` | string | Want 对应字段；缺失空串；`lcl*` 内部参数不会出现在 `parameters` |
| `uri` / `type` / `action` | string | Want 对应字段；缺失空串 |
| `entities` | array<string> | 最多 64 项非空字符串 |
| `flags` | number | 非负整数，缺失/非法为 0 |
| `parameters` | object | 清洗后的参数对象；无则 `{}` |
| `parametersOmitted`（可选） | boolean | 因超过 16 KiB 限额丢弃 `parameters` 时为 `true` |

`reason` 区分 `coldLaunch` / `newWant`（2026-12-18 起主入口为 `singleton`，不再有 `relayInstance`；热启动 Want 由系统回调现有 `EntryAbility.onNewWant` 发布，`source="hot"`）。

### 8.2 冷启动与热启动时序

- **冷启动（主实例 `onCreate`）**：`setLaunchInfo(9 串)` → `startSystemCollector`（初始 `snapshot(seq=1,rev=1)`）→ `publishColdWant`（`want(seq=2,rev=0)`）。之后 `Index.ets` 调 `setSandboxPaths`/`start`，`PascalThreadMain` 在 `RunMain` 分支把 `argv[0]` + `APP_ARGS` 展开给 Pascal；`lcl_bridge_init` flush 上述事件；`RunMain` 内 `WLSystemInitFromArgv` → `WLBridgeConnect`（flush 回调只复制）→ `Application.Initialize` → `WLSystemMarkReady` → `WLSystemPump`（应用 snapshot + 冷 want，`LastWant` 可用）→ `CreateForm` → `Application.Run`。
- **无 `RunMain` 的库**：`PascalThreadMain` 调用无参 `MainProc()`；`MainProc` 内 `WLSystemInitFromArgv(0,nil)` 后执行相同 bridge/启动流程；argv 为空但 Want 事件/flush 照常工作。
- **热启动**：`onNewWant` 仅主实例调用 `publishHotWant(..., 'newWant')`；Pascal 下一个 80 ms pump 应用并触发 `OnWant`。
- **冷启动 argv 宏源**：`APP_ARGS` 的 `%want.*%` 来源是 `setLaunchInfo`（`onCreate` 期间写入）；`onNewWant` 不更新它，所以热启动不会改变已有 argv。
- **未调用 `setLaunchInfo`**：已知宏展开为空串 / `[]` / `0`，静态令牌与 `argv[0]` 仍生成，应用正常启动；冷 Want 事件仍可补齐 `LastWant`。

### 8.3 多实例场景

> 2026-12-18 起：主入口 `EntryAbility` 为 `singleton`、次级主窗 `WindowAbility` 为 `multiton`/`exported:false`；下表为当前行为（原中继实例/`relayInstance` 方案已废弃）。

| 场景 | 实例角色 | 行为 |
|---|---|---|
| 首次启动/无 `lclWindowId` | `EntryAbility`（singleton，唯一 primary） | `setLaunchInfo`；启动采集器；冷 Want；加载 `pages/Index`；运行期由系统直接回调该实例 `onNewWant` |
| 主实例运行中再次点击图标 / `aa start -a EntryAbility` | 同一 `EntryAbility` | 系统回调 `onNewWant` → `publishHotWant(..., 'newWant')`；不新建实例、不重启采集器、不重建 argv、无 relay 终止 |
| `lclWindowId > 1` 且由 `WindowRegistry.createMain` 登记 pending | `WindowAbility`（multiton，新实例） | `onCreate` 校验 `consumePendingMain` 通过后加载 `pages/Window`（`lclIsSub=false`）；不覆盖 `g_launchInfo`、不发 Want/生命周期、不启动采集器、不请求权限 |
| 外部伪造 `lclWindowId > 1` 或直接拉起 `WindowAbility` | 被拒绝 | `WindowAbility` `exported:false`（外部 `aa start` 被 AMS 拒绝）；即使进入 `onCreate`，`consumePendingMain` 返回 `false` → `onCreate rejected` + `terminateSelf()` |
| 次级主窗开启多个 | 多个 `WindowAbility` 实例并存 | 每个实例独立 WindowStage；子窗按 parent id 挂到对应 host；关闭时 `closeWindow` → `unregister` → `terminateSelf` |
| `EntryAbility.onDestroy` | primary 销毁 | `onPrimaryDestroy()`；`WindowRegistry.clearPrimary(this.context)` 清理仍指向该 context 的 primary 引用；之后新 `EntryAbility` 冷启动仍按 primary 流程 |

同一进程内主实例重建：`LclSystemState` 的 `gSeq`/`gRev` 与 Pascal 的 `LastSeq`/`LastRev`/`LastWantSeq` 保持单调递增；新基线快照使用递增后的 `seq/rev`；`WLSystemInitFromArgv` 清空旧状态/待处理队列并重置 `HasSnapshot`/`LastWant`，使新快照按全量变化处理。

---

## 9. 应用目录约定

| 项 | 值 | 说明 |
|---|---|---|
| `HOME` 环境变量 | `<filesDir>`（`ctx.filesDir`） | 应用可写文件目录；`$HOME/lcl_wayland.ini`、`$HOME/lcldiag.log`、字体缓存等相对 `$HOME` 的路径落在此处 |
| 当前工作目录（cwd） | `<resourceDir>`（`ctx.resourceDir`） | OHOS 运行期即 `/data/storage/el1/bundle/<bundle>/resources/resfile`（resfile 目录）；`PWD` 同步 |
| `resourceDir` 为空时 | 仅设置 `HOME`，不 `chdir` | 兼容旧调用；应用不应假设 cwd 已切换 |

实现细节（`ApplyAppDirectories`，在 `setSandboxPaths` 与 `Start` 中调用）：

```cpp
if (!filesDir.empty()) setenv("HOME", filesDir.c_str(), 1);
if (!resourceDir.empty()) {
    if (chdir(resourceDir.c_str()) == 0) setenv("PWD", resourceDir.c_str(), 1);
    else OH_LOG_WARN(LOG_APP, "chdir(%{public}s) failed, keeping current dir", ...);
}
OH_LOG_INFO(LOG_APP, "app dirs: HOME=%{public}s cwd=%{public}s", ...);
```

注意事项：

1. **不要拼接 `/resfile` 或 `/rawfile`**：`ctx.resourceDir` 本身已是 `.../resources/resfile`。早期实现曾拼接 `/resfile`，日志会出现 `chdir(.../resfile/resfile) failed`。
2. **保留 `entry/src/main/resources/resfile/README.txt`**：实测当 HAP 的 `resources/resfile/` 为空时，`ctx.resourceDir` 返回空串，导致 cwd 无法切换；该占位文件确保 `resfile` 目录打包、`resourceDir` 非空。若换成真实的 resfile 资源（字体、配置等），可保留或替换该文件，但不要清空目录。
3. `argv[0]` 在 `ctx.resourceDir` 非空时为 `<resourceDir>/lib<appLib>.so`（如 `/data/storage/el1/bundle/entry/resources/resfile/liblclwayland.so`）；为 `MainProc` 回退或 `resourceDir` 为空时，`argv[0]` 为裸库名或不被使用。
4. 实际 `dlopen` 始终使用裸库名 `lib<appLib>.so`（依赖 linker namespace，而非 cwd）。
5. 模拟器实测示例（`127.0.0.1:5555`）：

```text
setSandboxPaths: files=/data/storage/el2/base/haps/entry/files ... resource=/data/storage/el1/bundle/entry/resources/resfile ...
app dirs: HOME=/data/storage/el2/base/haps/entry/files cwd=/data/storage/el1/bundle/entry/resources/resfile
Pascal thread: RunMain begin lib=liblclwayland.so argc=1 argv0=/data/storage/el1/bundle/entry/resources/resfile/liblclwayland.so
```

---

## 10. 权限、隐私与平台限制

### 10.1 `module.json5` 权限

`entry/src/main/module.json5` 的 `requestPermissions` 包含：

```json5
{
  "name": "ohos.permission.GET_NETWORK_INFO"
},
{
  "name": "ohos.permission.PRINT"
}
```

（另有既有的 `ohos.permission.SET_WINDOW_TRANSPARENT`。）

| 能力 | 权限 | 级别/授权 | 未授权/失败降级 |
|---|---|---|---|
| 网络状态查询/事件 | `ohos.permission.GET_NETWORK_INFO` | normal / `system_grant`，安装期授予，无需运行时申请 | `net.connected=false`、`net.type="unknown"`、其余布尔 false、带宽省略；警告一次 |
| 打印机摘要/变化事件 | `ohos.permission.PRINT` | normal / `system_grant`，安装期授予，无需运行时申请；设备类型 `phone/2in1/tablet/tv`，API 10+ | `printer.available=false/count=0/truncated=false`，`del` 旧条目；警告一次 |
| 系统打印提交（用户触发） | `ohos.permission.PRINT`（已声明；`print.print` / `PrintDocumentAdapter` 在 `PrintFramework` 可用设备上调用） | 仅由 `PrintBridge.ets` 在 Pascal `EndDoc` 后调用系统打印界面，预览/PDF 输出由系统打印服务与用户选择决定 | PrintFramework 不可用/无 `print.print` 时回传 `state="error"`，不影响其他状态 |
| 系统文件选择器 / 文件流（用户触发） | **无需声明任何权限**（`DocumentViewPicker` / `PhotoViewPicker` / `AudioViewPicker` 由系统文件管理/图库以临时授权返回 `file://docs/...` URI） | 用户在系统 Picker 中选择文件/保存位置后，应用仅能通过 `file_io`（`fs.openSync(uri)` 等）访问所选 URI；不读取其他文件 | Picker 不可用/上下文缺失回 `code=-2`；宿主或系统异常时 `Execute` 返回 False、`UserChoice=mrCancel`；`TOHOSFileStream` 打开/读写失败抛 `EStreamError` |
| 打印任务/发现/连接/管理/水印 | `MANAGE_PRINT_JOB` / `ENTERPRISE_MANAGE_PRINT` / `PRINTER_DRIVER` | `system_basic`，**不声明、不申请** | 不调用相关 API（不主动发现/连接/管理打印机，打印目标由用户在系统打印界面选择） |
| 剪贴板读取（既有） | `ohos.permission.READ_PASTEBOARD` | 既有 `STARTUP_PERMISSIONS` 逻辑，不在本文改动范围 | 不影响系统状态通道 |

### 10.2 隐私排除

- 不采集：UDID、ODID、AAID、序列号、IMEI/MEID、MAC、IP、SSID/BSSID、SIM/ICCID/IMSI、位置、通讯录、短信、文件内容、剪贴板内容。
- 打印机不采集：`uri`、`options`、`alias`、`selectedDriver`、`selectedProtocol`；`description` 仅截断摘要（≤160 字符），`capability` / `preferences` 仅固定枚举/标量摘要，不透传厂商 JSON。
- Want `parameters` 清洗剥离所有 `lcl*` 键；日志不打印 `parameters` 全文、完整 URI 查询串、打印机名/id/make、argv 令牌值。
- 打印任务只发送应用自己生成的 PDF 路径/标题与打印选项；不读取其他应用文件、不扫描网络打印机（发现/连接由系统打印界面负责）。
- 构建/调试信息（`buildUser`/`buildHost`/`buildRootHash`）不采集。

### 10.3 平台限制与已知行为

| 主题 | 限制 |
|---|---|
| `display.lockState` | 无可靠非废弃同步查询 API，初始 `unknown`；仅 `SCREEN_LOCKED`/`SCREEN_UNLOCKED` 事件更新 |
| `env.memoryLevel` | 无同步查询、无可靠恢复回调；初始 `unknown`，收到低内存事件后保持直到新回调/重启 |
| 时间/日期格式 | 无常驻观察者；变更在 `TIMEZONE_CHANGED`/`DATE_CHANGED`/`TIME_CHANGED`/`LOCALE_CHANGED` 或前台重读时生效；`dateFormat` 用字面量 `'dateFormat'`（`DATE_FORMAT` 自 API 21 废弃） |
| 网络 | `GET_NETWORK_INFO` 正常，但模拟器/定制系统行为可能不同；事件 200 ms 防抖 |
| 存储 API | `storageStatistics.getTotalSizeSync/getFreeSizeSync` 为 API 15；异常回退 `statfs`；`getCurrentBundleStats` 仅前台发布 |
| 生命周期 `destroyed` | 进程被强杀时可能丢失，尽力而为 |
| 打印机 | 普通应用仅得 `PrinterStatus` 三态与基础字段、截断的 `description` 及固定枚举/标量形式的 `capability`/`preferences` 摘要；无缺纸/缺墨/卡纸/任务状态、无默认打印机查询；无打印服务/模拟器可能无列表；有系统打印服务但未添加打印机的设备（如实测的 AST-W30 真机）只能使用系统界面的"另存为 pdf"，无虚拟 PDF 打印机条目 |
| 打印适配 | `print.print` 的 `PrintAttributes` 为预览初始值，实际页面方向/份数/颜色等可由系统预览界面调整；`onJobStateChanged` 返回原生 `Print_JobDocAdapterState` 0..6（SDK d.ts 仅列 0..4，5/6 按原生枚举映射为 `cancel`/`closed`）；原生 `hdc` 壳无法读取应用沙箱文件（`Permission denied`），诊断/验证用 hilog + 界面截图；`RawMode` 打印不支持；打印内容为 300 DPI 光栅页（JPEG 质量 88），矢量输出尚未提供 |
| 文件选择器 | 系统同一时刻只允许一个 Picker（`pickerBusy` 串行化，忙时回 `code=-2`）；API 24 模拟器的 `DocumentViewPicker.select/save` 取消时 resolve 出空数组而非 reject，`FilePicker.ets` 已归一化为 `code=-1`（真机取消错误码 `13900042`/`13900015` 同样为 `-1`）；Pascal 侧 120 s 超时（`WLFilePickerTimeoutMs`）后系统 Picker 窗口可能仍停留，迟到结果入队后被丢弃；Photo/Audio picker 与保存覆盖同名文件行为未在模拟器实测；`ofAllowMultiSelect` 的系统 UI 需长按文件 → “多选”进入复选模式 |
| 文件流 `TOHOSFileStream` | 仅能访问 Picker 授权的 `file://` URI；`file_io` 单次 ≤1 MiB、宿主等待 30 s 超时（`errCode=-3`）；同步阻塞调用线程（UI 线程大文件读写会卡界面）；`WLUriToPath` 不保证路径可 `open()`，第三方库需先 `WLUriToLocalFile` 复制到沙箱；`file://` URI 为临时授权，应用重启后可能失效 |
| `device.pcMode` | 始终等于原始 `deviceInfo.deviceType` 字符串，绝不与 `input.keyboardPresent`/`input.pointerPresent` 混用；`deviceTypes` 是否加入 `"2in1"` 仍是部署评审点 |
| `env.memoryLevel` / `display.lockState` | 未知值不要当作“正常/未锁定” |
| 旧库兼容 | 旧 `WL_BRIDGE_VERSION=5` 或仅导出 `RunLazarus` 的库不能与当前宿主配对，必须同时重建 |

---

## 11. 构建、安装与验证

### 11.1 工具链与脚本

当前环境关键路径：

- FPC：`F:\Lazarus48_fpc331\fpc\bin\x86_64-win64\fpc.exe`
- 构建脚本实际编译的 Pascal 应用：`F:\Lazarus48_fpc331\TyControls-3.0.5\examples\demo\lclwayland.lpr`（包含 `mainform.pas`，并使用工作区 `pascal/wayland` 单元）
- DevEco Studio：`F:\Huawei\DevEcoStudio`（hvigor/node/JBR/SDK）
- hdc：`F:\Huawei\DevEcoStudio\sdk\default\openharmony\toolchains\hdc.exe`

脚本（在工程根目录执行）：

| 脚本 | 作用 |
|---|---|
| `scripts\build_lcl_x86_64.bat` | 编译 x86_64 `liblclwayland.so` 并复制到 `entry\libs\x86_64\` |
| `scripts\build_lcl_arm64.bat` | 编译 arm64 `liblclwayland.so` 并复制到 `entry\libs\arm64-v8a\` |
| `scripts\build_hap.bat` | 两遍 hvigor 构建原生 `libwlhost.so` 与 ArkTS 并打包签名 HAP（第一遍备份 `entry\libs` 的两份 Pascal 库，第二遍恢复后再打包） |
| `scripts\install_hap.bat [hdc-target]` | 安装并启动 `entry\build\default\outputs\default\entry-default-signed.hap`，默认目标 `127.0.0.1:5555` |

**推荐顺序（不要并行）**：

```bat
scripts\build_lcl_x86_64.bat
scripts\build_lcl_arm64.bat
scripts\build_hap.bat
scripts\install_hap.bat 127.0.0.1:5555
```

> 注意：`build_hap.bat` 会备份/恢复 `entry\libs\<abi>\liblclwayland.so`。如果与 `build_lcl_*.bat` 并行执行，恢复阶段可能把旧库写回 `entry\libs`，导致 HAP 内库不是最新版本；请顺序执行，并在需要时用 `llvm-readelf` 复核 `entry\libs` 与 `entry\build\default\intermediates\libs\default\<abi>\liblclwayland.so` 哈希/符号一致。

### 11.2 ABI / 接口同步检查清单

修改以下任意项时按清单同步：

- [ ] `WL_BRIDGE_VERSION`：`entry/src/main/cpp/lcl_bridge.h` 与 `pascal/wayland/customdrawn_waylandproc.pas` 同步；
- [ ] C++ `static_assert`（尺寸/offset）与 Pascal `initialization` 的 `SizeOf` 校验同步；
- [ ] 新增/修改 NAPI：`napi_init.cpp` 的 `Init()` 导出表与 `entry/src/main/cpp/types/libwlhost/Index.d.ts` 同步；
- [ ] `Start()` 参数个数/含义变化：`Index.d.ts`、`Index.ets` 与 C++ 解析同步；
- [ ] `APP_ARGS`/宏变更：`AppConfig.ets` 注释、`napi_init.cpp` 分词/宏实现、本文档同步；
- [ ] 修改 `rawfile/resfile` 目录约定：`napi_init.cpp` 的 `ApplyAppDirectories`、`resfile/README.txt` 占位与文档同步；
- [ ] 修改 Pascal 入口：`lclwayland.lpr` 导出 `RunMain`/`MainProc`，C++ `PascalThreadMain` 解析顺序同步；
- [ ] 同时重建 x86_64 + arm64 `liblclwayland.so` 与 `libwlhost.so`（HAP），不要混用 v5/v6 或旧入口库。

### 11.3 产物与符号验证命令

```powershell
# 1) 两个 ABI 的 Pascal 库都必须导出 RunMain / MainProc，且不再导出 RunLazarus
$rf = 'F:\Huawei\DevEcoStudio\sdk\default\openharmony\native\llvm\bin\llvm-readelf.exe'
& $rf -s entry\libs\x86_64\liblclwayland.so | Select-String ' (RunMain|MainProc|RunLazarus)$'
& $rf -s entry\libs\arm64-v8a\liblclwayland.so | Select-String ' (RunMain|MainProc|RunLazarus)$'

# 2) HAP 内的库/资源/权限
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead('entry\build\default\outputs\default\entry-default-signed.hap')
$zip.Entries | Where-Object { $_.FullName -match 'libwlhost\.so|liblclwayland\.so|resfile/README\.txt|module\.json' } |
  Select-Object FullName, Length
$zip.Dispose()
```

### 11.4 运行日志验证

```powershell
$hdc = 'F:\Huawei\DevEcoStudio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc -t 127.0.0.1:5555 shell "hilog -x | grep -E 'setSandboxPaths|app dirs:|Pascal thread: (RunMain|MainProc)|dlsym RunMain' | tail -20"
```

预期关键日志（路径随设备/包名变化）：

```text
setSandboxPaths: files=/data/storage/el2/base/haps/entry/files ... resource=/data/storage/el1/bundle/entry/resources/resfile ...
app dirs: HOME=/data/storage/el2/base/haps/entry/files cwd=/data/storage/el1/bundle/entry/resources/resfile
Pascal thread: RunMain begin lib=liblclwayland.so argc=1 argv0=/data/storage/el1/bundle/entry/resources/resfile/liblclwayland.so
```

### 11.5 已完成的自动/构建验证

- `scripts\build_lcl_x86_64.bat`、`scripts\build_lcl_arm64.bat`：编译、链接、复制成功。
- `scripts\build_hap.bat`：两遍 hvigor 均 `BUILD SUCCESSFUL`；HAP 内两 ABI 的 `libwlhost.so`/`liblclwayland.so` 与 `entry/libs` 一致；`module.json` 含 `SET_WINDOW_TRANSPARENT`、`GET_NETWORK_INFO`、`PRINT`。
- 模拟器 `127.0.0.1:5555` 安装启动：日志确认 `RunMain begin ... argc=1 argv0=<resourceDir>/liblclwayland.so`、`HOME=.../files`、`cwd=.../resources/resfile` 且无 `chdir ... failed`；应用进程存活。
- Pascal 原生单元测试（`lcl_ohos_system.pas`）：59 项通过（JSON 解析/转义/UTF-8、快照/增量、`seq`/`rev`/重同步、Want 解析与去重、打印机条目、argv、非法输入）。
- C++ 宿主逻辑抽取测试（实际从 `napi_init.cpp` 提取）：36 项通过（`APP_ARGS` 分词/引号/转义、9 个宏、`%%`、未知宏、不递归展开、限额与 UTF-8 截断、`entitiesJson` 数组截断、顶层 `kind` 扫描）。
- 打印 M1–M3 真机验证（AST-W30 `192.168.3.161:45001`，HarmonyOS 7.0.0.130 / API 26）：`build_lcl_x86_64.bat` / `build_lcl_arm64.bat` / `build_hap.bat` 通过并安装；demo File→Print... 打开 `TPrintDialog` → 两页（A4 纵向 + 横向）300 DPI 渲染 → `wlhost_print_submit: queued bytes=268` → `PrintBridge` `print.print(title, adapter, attrs, ctx)` → 系统打印预览显示 2 页（文字/矢量/位图/TextRect）→ adapter `layoutWrite … ok=true` 写入系统 fd → "另存为 pdf" 保存出 2 页 PDF（页面 MediaBox 595x842 / 842x595，内嵌 2479x3508 / 3508x2479 JPEG）→ 关闭预览时 `onJobStateChanged` 回报原生 `subState:5` → `PrintBridge` 映射 `cancel` → `wlhost.printResult` → Pascal `OnPrintJobResult` 更新界面为 `Print job …: cancel`。`lib_wlhost/build_all.bat` 双 ABI 重建通过（arm64-v8a 1,092,224 字节 / x86_64 1,044,584 字节，导出 `lcl_bridge_init`、`RegisterWlhostModule`、`wlhost_print_submit`）。
- 文件选择器 / 文件流（2026-12-23，模拟器 `127.0.0.1:5555`，API 24，`emulator 6.1.0.125`）：`scripts\build_lcl_x86_64.bat` / `scripts\build_lcl_arm64.bat` / `scripts\build_hap.bat` 通过（签名 HAP 30,709,576 字节，SHA256 `8D75CF9A3FE570E9…`）；demo File 菜单实测：取消（空结果归一化后 `code=-1`、`execute=False userChoice=mrCancel`）、`Save As...` 写 58 字节含中文回读一致（URI `file://docs/storage/Users/currentUser/Documents/lcl_ohos_picker_test.txt`）、`Open...` 单选读 64 字节、多选（长按文件 → “多选”复选 2 项）返回 2 个 URI 并读首 URI、`Stream Self-Test...` 11/11 通过（文本/二进制 1.3 MB 分块写读、Seek/偏移切片、Truncate 4096、重开校验、`WLFileIoStat`、`WLUriToLocalFile` + 普通 `TFileStream` 回读、1.5 s 超时）、真实 120 s 超时返回取消且迟到结果被丢弃不崩溃；发布包 `lib_wlhost/build_all.bat` 双 ABI 重建通过（arm64-v8a 1,125,664 字节 / x86_64 1,086,216 字节，导出 `HostShowFilePicker`、`HostFileIo`、`lcl_bridge_init`、`RegisterWlhostModule`）。证据目录 `build/picker_fileio/`。
- 真机未覆盖：实际打印机出纸（设备未添加任何打印机，系统"选择打印机"页为空，仅验证"另存为 pdf"）、`TPrinterSetupDialog`/`TPageSetupDialog` 的界面点击（已编译，未在真机点按）、裁切（Clipping）与等宽/下划线等全部文本样式边界；文件选择器 / 文件流真机复测（`192.168.3.161:45001` 本轮网络不可达）：真机取消错误码、Photo/Audio picker、保存覆盖同名文件行为。
- 尚未在真机执行的验收项：各设备形态（phone/tablet/2in1）上的电池/网络/显示/折叠/打印机真实事件、多实例中继前台切换、无打印服务降级等，请按设计文档第 16 节测试矩阵验收。

---

## 12. 常见问题排查

| 现象 | 可能原因 | 处理 |
|---|---|---|
| 启动后看不到 Pascal 窗口/日志出现 `dlsym RunMain/MainProc ... failed` | 库未重新编译（仍是旧 `RunLazarus` 导出）、只更新了一端、库名/路径不对 | 重新执行 `build_lcl_x86_64.bat`/`build_lcl_arm64.bat` 与 `build_hap.bat`；用 `llvm-readelf -s` 确认 `RunMain`/`MainProc`；确认 `liblclwayland.so` 已放入 `entry/libs/<abi>/` |
| 日志出现 `dlsym RunMain/MainProc in libxxx.so failed` 且 `libxxx.so` 是新库 | 库名不是 `lclwayland` 或对应 ABI 缺失 | 检查 `AppConfig.APP_LIB_NAME` 与 `entry/libs/<abi>/lib<name>.so`；重新打包 HAP |
| `chdir(.../resfile/resfile) failed`（旧版错误拼接）或 `cwd=` 为空 | 旧实现把 `ctx.resourceDir` 当父目录；或 `resources/resfile/` 为空导致 `ctx.resourceDir` 为空串 | 使用当前 `ApplyAppDirectories`（直接 `chdir(resourceDir)`）；保留 `entry/src/main/resources/resfile/README.txt` 或其它 resfile 资源；不要删除该占位文件 |
| `HOME` 不是 `filesDir` | 使用了旧库或旧 HAP | 检查日志 `app dirs: HOME=...`；当前代码固定 `HOME=ctx.filesDir` |
| `APP_ARGS` 没有生效/宏未替换 | 库只导出 `MainProc`（无参回退不处理 argv）；或模板 >4 KiB 被按空串；或 `APP_ARGS` 宏名拼写不符合 `%want.<field>%`；或未重建 HAP | 确认日志 `RunMain begin ... argc=N`；检查 `APP_ARGS` 模板与大小；未知宏在日志中会有 `APP_ARGS: unknown macro ...` 且原样保留；重新 `build_hap.bat` |
| 宏展开为空/默认值 | `setLaunchInfo` 未调用（旧版 ArkTS 或异常）或冷启动 Want 对应字段为空 | 已知宏缺失按空串/`[]`/`0`；冷启动 `LastWant` 仍由 `want` 事件补齐；检查 `EntryAbility.onCreate` 是否调用 `setLaunchInfo` |
| `notifySystemState` 返回 `false` / 状态不更新 | 信封超过 64 KiB、队列已满、非字符串/空串/非 JSON 对象；或 Pascal 未 `WLSystemMarkReady`/未定期 `WLSystemPump`；或 `WLBridgeConnect` 失败 | 检查 hilog 中 `notifySystemState`/`lcl_bridge_init` 日志；确认 `RunMain`/`MainProc` 中 `Application.Initialize` 后调用 `WLSystemMarkReady` 与首次 `WLSystemPump`；确认 80 ms 定时器已由 LCL 后端创建 |
| `WLSystemHasKey('power.batteryLevel')` 返回 False 但 `WLSystemState.Power.BatteryLevel=0` | 数值/布尔未知时不写入 `set`，类型化字段只是默认占位 | 始终用 `WLSystemHasKey` 判断是否存在；未知时不要将默认 0/False 当作真实值 |
| `WLSystemNeedsResync=True` | 高压力下 C++ 队列淘汰了最旧非 `want` 事件，`seq`/`rev` 出现缺口 | 下一次前台/自愈 `snapshot` 会自动清除；应用可提示等待快照；`want` 事件受保护不会被淘汰 |
| 打印机字段一直是 `printer.available=false` | 未声明 `PRINT` 权限、设备无 PrintFramework/打印服务、模拟器无打印扩展 | 检查 `module.json5` 的 `ohos.permission.PRINT`；查看 hilog 警告；这是预期降级，不影响其他字段；真机验证需有打印服务 |
| 点击打印后没有任何系统界面/`LCLPrint` 无日志 | `libwlhost.so` 过旧（无 `wlhost_print_submit` 导出，`EndDoc` 后报 `host print submit failed (-100)`）；或 `Index.ets` 未把窗口事件先交给 `PrintBridge.handleWindowEvent`；或 `EntryAbility.onCreate` 未 `PrintBridge.setContext` | 用 `llvm-nm -D libwlhost.so` 确认 `wlhost_print_submit`；同步 `lcl-ohos-template/entry` 的 `PrintBridge.ets`/`Index.ets`/`EntryAbility.ets`；确认 `AppConfig.APP_LIB_NAME` 指向的 Pascal 库包含 `OSPrinters` |
| 系统打印预览空白/缺页/只显示一半内容 | Pascal 端绘制坐标超出 `Printer.PageWidth/PageHeight`（300 DPI A4 为 2479x3508 像素）；或 PDF 页位图按 `Printers.Count=0` 回退 | 检查 `Printer.Refresh` 后 `Printers.Count≥1`（`DoResetPrintersList` 需 `inherited`）；用 `TOHOSPrinter` 属性/诊断打印 `PageWidth`/`PageHeight`；确保内容在页面范围内 |
| 关闭系统打印预览后应用收到 `cancel` 而非 `succeed` | 设备无打印机，仅用"另存为 pdf"；系统保存 PDF 后不会结束预览，关闭预览时上报原生 `subState:5`（`PREVIEW_ABILITY_DESTROY_FOR_CANCELED`） | 属于预期行为；连接真实打印机/添加系统打印机后由 `PRINT_TASK_SUCCEED(1)` / `PrintTask.on('succeed')` 上报 `succeed` |
| `printResult` 已调用但界面标签无变化 | 标签宽度不足导致文本被裁切（如 demo `LblHello` 仅 120 px）；或 `WLSystemPump` 未运行 | 加宽标签或查看 `WLSystemDiag` 输出；确认 80 ms `FWlHostStateTimer` → `WLSystemPump` 正常；`print` 信封不占 `seq/rev`，无需等待状态快照 |
| 调用 `notifyConfiguration` 报错/不存在 | 旧 KV 配置兼容已彻底移除 | 改用 `notifySystemState` 发送 `cfg.*` 状态键，或依赖 `onConfigurationUpdate` 自动采集 |
| 界面主题不跟随系统 | TyControls 应用未设置 `TySystemModeHook`，或 `cfg.theme` 仍 `unknown` | 按 7.5.3 设置钩子；检查日志/状态中的 `cfg.colorMode`、`cfg.theme`；`onConfigurationUpdate` 到达后下一次 750 ms 轮询或应用调用 `RefreshFromSystem` 生效 |
| 主实例关闭后再次启动状态序号不连续/被当重复 | 同进程重建时 `seq/rev` 被错误清零 | 当前实现保持 `gSeq/gRev`/`LastSeq/LastRev/LastWantSeq` 单调；新基线快照带递增 `seq/rev`，Pascal 快照自愈并重置 `HasSnapshot` |
| 启动时出现多个主窗口/次窗口被误判 | `lclWindowId` 未由 `WindowRegistry` pending 登记，或使用了旧版 ArkTS | 当前仅 `WindowRegistry.consumePendingMain(id)` 确认的 id 才走次窗口；外部伪造 `lclWindowId>1` 按主/中继处理；检查 `EntryAbility.ets` 与 `WindowRegistry.ets` 是否同步更新 |
| 点击 File→Open/Save 无系统界面 | `libwlhost.so` 过旧（无 `HostShowFilePicker` / `HostFileIo` 导出）；`Index.ets` 未调用 `HostBridge.register()`；`EntryAbility.onCreate` 未 `HostBridge.setContext` | 用 `llvm-nm -D libwlhost.so` 确认 `HostShowFilePicker` / `HostFileIo`；同步 `lcl-ohos-template/entry` 的 `HostCommand.ets` / `HostBridge.ets` / `FilePicker.ets` / `FileIo.ets` / `Index.ets` / `EntryAbility.ets`；查看 hilog `LCLBridge` / `LCLPicker` |
| Picker 取消后 lcldiag 出现 `code=0 uris=0` / `picker: empty result` | 旧版 `FilePicker.ets` 未归一化 API 24 的空结果 | 使用当前 `FilePicker.ets`（`code===0 && uris.length===0 → -1`）并重打 HAP；预期 `picker result req=N code=-1`、`picker: no selection`、`UserChoice=mrCancel` |
| 打开 picker 后等到 120 s 自动返回取消，系统界面仍在屏幕上 | Pascal 侧超时（`WLFilePickerTimeoutMs`）后不主动关闭系统 Picker（系统无取消 API） | 属预期行为；点系统界面“取消”即可，迟到结果入队后被丢弃、不崩溃；测试时不要让 picker 闲置超过 2 分钟 |
| 多选只返回 1 个 URI | 系统 picker 普通单击会替换单选，未进入复选模式 | 长按目标文件 → 菜单“多选”（或工具栏/空白处菜单“多选”）进入复选模式后逐个勾选；确认 `TOpenDialog.Options` 含 `ofAllowMultiSelect`（诊断 `max=100`） |
| `TOHOSFileStream` 打开/读写抛 `EStreamError` 或 hilog `file_io: timeout` | 句柄无效 / URI 未授权 / 单次超 1 MiB；或 JS 线程阻塞超过 30 s | 查看 hilog `LCLFileIo` / `LCLNapi: file_io` 与 `errCode`；确认 URI 来自 picker 且在同一进程；大文件分块由 `TOHOSFileStream` 自动处理；不要把慢速读写放在 UI 线程 |
| 普通 `TFileStream` 打不开 Picker URI | URI 是 `file://docs/...` 授权地址，不是普通文件路径 | 改用 `TOHOSFileStream`，或 `WLUriToLocalFile(uri, cacheDir)` 复制到沙箱后再用 `TFileStream` |
| 旧版 `libwlhost.so` 与新版 `liblclwayland.so` 混配 | ABI v6 与 v5 或入口旧名不兼容 | 同时重建两个库并重打 HAP；`lcl_bridge_init` 会返回版本错误并记录日志 |

---

## 13. 实现文件清单与验证记录

### 13.1 主要改动/新增文件

| 文件 | 状态 | 职责 |
|---|---|---|
| `entry/src/main/cpp/lcl_bridge.h` | 修改 | ABI v6：`WL_BRIDGE_VERSION=6`、`system_state_update`（offset 56/64B）、`take_event`（offset 200/208B）、`static_assert` |
| `entry/src/main/cpp/napi_init.cpp` | 修改 | 状态 FIFO/限额/淘汰、`notifySystemState`、`setLaunchInfo`、`Start` 可选第 9 参数、`APP_ARGS` 分词/宏替换、`RunMain`/`MainProc` 入口解析、`ApplyAppDirectories`（`HOME=filesDir`、`chdir(resourceDir)`）、`lcl_bridge_init` flush、`HostTakeEvent`、`StopInternal` 清理；无 `notifyConfiguration`。打印 M3：`JsonEscape`、`PushEvent` 保护 `print`、C 导出 `wlhost_print_submit`、NAPI `printResult`。文件桥：v6 槽位 `HostShowFilePicker` / `HostFileIo`、`HostCommand` TSFN 命令通道、`setHostCommandCallback` / `notifyFilePickerResult` / `notifyFileIoResult`、`PushEvent` 保护 `picker`、`StopInternal` 唤醒阻塞的文件 I/O |
| `entry/src/main/cpp/types/libwlhost/Index.d.ts` | 修改 | `start` 可选第 9 参数 `appArgs`；声明 `notifySystemState`、`setLaunchInfo`、`printResult`、`HostCommand`、`setHostCommandCallback`、`notifyFilePickerResult`、`notifyFileIoResult`（共 24 个导出） |
| `entry/src/main/ets/common/HostCommand.ets` | 新增 | `HostCommand` 接口、`HC_FILE_PICKER=4` / `HC_FILE_IO=5`、`FileIoOp` 枚举 |
| `entry/src/main/ets/common/HostBridge.ets` | 新增 | `setHostCommandCallback` 注册与宿主命令分发（picker / file I/O），context 缺失与异常回退 `-2` |
| `entry/src/main/ets/common/FilePicker.ets` | 新增 | 系统文件选择器（Document / Photo / Audio / DocumentSave）、`pickerBusy` 串行化、取消/错误分类、空结果归一化为 `-1` |
| `entry/src/main/ets/common/FileIo.ets` | 新增 | 文件 I/O 句柄表与 `fs.*Sync` 执行（OPEN/READ/WRITE/TRUNCATE/FSYNC/CLOSE/STAT/DELETE），≤1 MiB 分块，结果经 `notifyFileIoResult` 回传 |
| `entry/src/main/ets/common/PrintBridge.ets` | 新增 | 窗口事件 `printSubmit` 解析、`print.print(title, adapter, attrs, ctx)` + `PrintDocumentAdapter`（PDF 分块写入 fd、状态映射 0..6）/ `print.print(uris, ctx)` 回退、`wlhost.printResult` 回传 |
| `entry/src/main/ets/common/AppConfig.ets` | 修改 | 新增 `APP_ARGS` 常量及注释 |
| `entry/src/main/ets/pages/Index.ets` | 修改 | 导入 `APP_ARGS` 并作为 `start()` 第 9 实参；`setWindowEventCallback` 先交由 `PrintBridge.handleWindowEvent(json)` 消费打印事件；`aboutToAppear` 调用 `HostBridge.register()` 注册宿主命令回调 |
| `entry/src/main/ets/common/LclSystemState.ets` | 新增 | 状态采集器（配置/时间/显示/输入/环境/电源/网络/存储/设备/打印机）、唯一信封发布器、防抖/轮询、打印机探针与降级；M3 新增 `printer.<n>.description/pageSizes/colorModes/duplexModes/orientations/preferences` 摘要 |
| `entry/src/main/ets/common/LclWant.ets` | 新增 | Want v2 载荷、`parameters` 清洗限额、`buildLaunchInfo`、冷/热/中继 Want 发布 |
| `entry/src/main/ets/entryability/EntryAbility.ets` | 修改 | 主实例/中继/次窗口判定、冷/热/中继 Want、生命周期与配置转发、释放认领；`onCreate` 调用 `PrintBridge.setContext` 与 `HostBridge.setContext` |
| `entry/src/main/ets/common/KeyboardDetector.ets` | 修改 | 共享输入设备摘要与单一 `inputDevice.on('change')` 监听 |
| `entry/src/main/ets/common/WindowRegistry.ets` | 修改 | `pendingMainIds`、`consumePendingMain(id)`；`createMain` 标记 pending 主窗口，失败清理 |
| `entry/src/main/module.json5` | 修改 | 增加 `ohos.permission.GET_NETWORK_INFO`、`ohos.permission.PRINT`（文件选择器/文件流无需新增权限） |
| `entry/src/main/resources/resfile/README.txt` | 新增 | 占位确保 `resfile` 目录随 HAP 打包且 `ctx.resourceDir` 非空（请勿删除，除非有其它 resfile 资源） |
| `pascal/wayland/lcl_ohos_system.pas` | 新增/修改 | 最小 JSON 解析器、状态机、`seq/rev`、`CFG_CHANGED_*`、Want/argv、打印机查询、`WLSystemPump`；M3：`TWLPrintJobResult`/`TWLPrintResultEvent`/`WLSystemSetOnPrintResult`/`WLSystemDiag`、`kind:"print"` 分派、`TWLPrinterEntry` 扩展能力字段；文件桥：`TWLFilePickerResult`/`TWLFilePickerResultEvent`/`WLSystemSetOnPickerResult`、`kind:"picker"` 分派 |
| `pascal/wayland/ohosfileio.pas` | 新增 | Picker 辅助（`WLShowFilePicker`/`WLFilePickerPoll`/`WLFilePickerCancel`/`WLFilePickerTimeoutMs`/`WLNextRequestId`）、文件 I/O 低层（`WLFileIoOpen/Read/Write/Truncate/Fsync/Close/Stat/Delete`）、`TOHOSFileStream`、`WLUriToPath`/`WLUriToLocalFile`；非 OHOS 桩 |
| `pascal/wayland/customdrawnwsdialogs.pas` | 修改 | `TCDWSFileDialog`/`TCDWSOpenDialog`/`TCDWSSaveDialog.ShowModal` → `ShowOHOSFileDialog`（类型/选项映射、120 s 超时等待、`Application.ProcessMessages + WLSystemPump`） |
| `pascal/wayland/customdrawnwsfactory.pas` | 修改 | 注册 `TFileDialog`/`TOpenDialog`/`TSaveDialog` |
| `pascal/wayland/osprinters.pas` | 新增 | Printer4Lazarus OHOS 打印后端：`TOHOSPrinter`/`TOHOSPrinterCanvas`、300 DPI 位图 → JPEG → FCL-PDF、`wlhost_print_submit` 提交、结果回调、临时文件清理 |
| `pascal/wayland/printersdlgs.pp` | 新增 | `TPrintDialog` / `TPrinterSetupDialog` / `TPageSetupDialog`（纯代码构建的 LCL 表单） |
| `pascal/wayland/lcl_ohos_bridge.pas` | 修改 | 打印：`TWLHostPrintSubmitProc`、`OHOSBridgePrintSubmit`、`OHOSBridgePrintAvailable`，`dlsym("wlhost_print_submit")`（可选导出，不改 ABI v6）；文件桥：v6 槽位 `show_file_picker`/`file_io` 与 client 回调 `file_picker_result`/`file_io_result` 绑定、`OHOSBridgeShowFilePicker`/`OHOSBridgeFileIo` 及可用性查询、结果处理器注册 |
| `pascal/wayland/customdrawn_waylandproc.pas` | 修改 | v6 表镜像、`SizeOf` 校验、`WLSystemStateCallback`、`WLHostTakeEvent`、握手注册 |
| `pascal/wayland/customdrawnint.pas` | 修改 | implementation uses 增加 `lcl_ohos_system` |
| `pascal/wayland/customdrawnobject_wayland.inc` | 修改 | `WLHostStateTimerProc` 开头调用 `WLSystemPump` |
| `pascal/lclwayland.lpr` | 修改 | 共用 `StartLCL`；导出 2 入参 `RunMain` 与无参 `MainProc`；接入 `WLSystemInitFromArgv`/`WLSystemMarkReady`/`WLSystemPump`；OHOS 下 uses 增加 `ohosfileio, Printers, OSPrinters, PrintersDlgs` |
| `pascal/drmkms_demo/lclwayland.lpr`、`pascal/wl_demo.lpr` | 修改 | 同步改为 `RunMain` + `MainProc` 导出 |
| `F:\Lazarus48_fpc331\TyControls-3.0.5\examples\demo\lclwayland.lpr` | 修改（外部，构建脚本实际编译） | 与工作区 lpr 相同的 `StartLCL`/`RunMain`/`MainProc` 与系统状态接入；OHOS 下 uses 增加 `ohosfileio, Printers, OSPrinters, PrintersDlgs` |
| `F:\Lazarus48_fpc331\TyControls-3.0.5\examples\demo\mainform.pas` | 修改（外部示例应用） | 通过公开 `TySystemModeHook` 接入 `cfg.theme`；`MnuFilePrintClick` 打印测试（`TPrintDialog` → 两页 A4 纵向/横向 → `EndDoc`）、`PrintJobResult` 显示任务状态；文件桥测试：`MnuFileOpenClick`（多选 + 读首 URI 64 字节）、`MnuFileSaveAsClick`（中文 UTF-8 写入回读比对）、`MnuFileStreamTestClick`（11 步 `Stream Self-Test...`） |
| `F:\Lazarus48_fpc331\TyControls-3.0.5\examples\demo\mainform.lfm` | 修改（外部示例应用） | File 菜单新增 `MnuFileOpen`（`Open...`，Ctrl+O）、`MnuFileSaveAs`（`Save As...`）、`MnuFileStreamTest`（`Stream Self-Test...`）、`MnuFilePrint`（`Print...`，Ctrl+P） |
| `docs/OHOS_SystemState_And_LaunchArgs_Design.md` | 更新 | 详细设计文档（与本指南对应） |
| `docs/OHOS_Sandbox_Clipboard_Tray_Picker_DnD_Plan.md` | 更新 | 沙箱目录/入口符号等与当前实现对齐 |
| `docs/OHOS_SystemState_And_LaunchArgs_DevGuide.md` | 新增 | 本文档（开发使用指南） |

### 13.2 文档与代码一致性说明

- NAPI 导出总数以代码 `Init()` 为准：**24 项**（既有 18 项 + `notifySystemState` + `setLaunchInfo` + `printResult` + `setHostCommandCallback` + `notifyFilePickerResult` + `notifyFileIoResult`）；`start` 为参数扩展，不增加导出数量。另有独立 C 导出 `wlhost_print_submit`（不在 NAPI 模块内，也不在 v6 函数表中）与 host 表 v6 槽位实现 `HostShowFilePicker` / `HostFileIo`（C 导出，经 `lcl_bridge_init` 填入函数表）。
- 文件选择器与 `TOHOSFileStream` 无需任何新增权限；系统 Picker 取消在 API 24 模拟器上表现为空数组，`FilePicker.ets` 统一归一化为 `code=-1`；详见 §6.7 与 `docs/Wayland_LCL_OHOS_Adaptation_Record.md` §66。
- `net.*BandwidthKbps` 实际取自 `NetCapabilities`（SDK 中该字段位于 `NetCapabilities` 而非 `ConnectionProperties`）。
- `APP_ARGS` 宏展开、令牌切分与限额以 `napi_init.cpp` 的 `TokenizeAppArgs`/`ExpandWantMacros`/`BuildPascalArgv` 为准；限额常量见 `kAppArgs*` / `kAppArgv*`。
- 应用目录以实现与模拟器实测为准：`HOME=<filesDir>`、当前目录=`<resourceDir>`（`.../resources/resfile`），由 `resfile/README.txt` 保证 `resourceDir` 非空。
- 若后续修改协议/字段/ABI/入口/目录约定，请同步更新本指南、设计文档与对应测试。

---

> 文档结束。实现与验证基线：ABI v6、x86_64/arm64 Pascal 库构建通过、签名 HAP 构建通过、模拟器 `127.0.0.1:5555` 启动日志验证通过；Pascal 原生单测 59 项通过、C++ 宿主逻辑抽取测试 36 项通过；打印 M1–M3 在 AST-W30 真机（API 26）完成系统打印预览 + 另存为 PDF + `OnPrintJobResult` 回调验证（未接真实打印机，详见 §11.5）；系统文件选择器与 `TOHOSFileStream` 在模拟器（API 24）完成取消/单选/多选/保存回读/11 步流自检/120 s 与 1.5 s 超时验证（真机离线，待复测，详见 §6.7、§11.5 与 Record §66）。真机上的多形态/真实事件验收请按设计文档第 16 节测试矩阵执行。
