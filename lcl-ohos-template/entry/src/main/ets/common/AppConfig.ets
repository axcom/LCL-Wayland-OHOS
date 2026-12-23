// 应用级集中配置（对应 libfp_bridge 的 FpAppConfig.ets）。
// 更换 Pascal 应用库、启用/关闭启动画面时只改这里；修改后重新构建 HAP 生效。

/**
 * 要加载的 Pascal 应用库基名：不带 lib 前缀，也不带 .so 后缀。
 * 'demo' -> libwlhost 的 Pascal 线程拼接为 libdemo.so 后 dlopen。
 * 库文件需存在于 HAP 的 entry/libs/<abi>/ 下；换库名不会自动编译/复制 .so。
 */
export const APP_LIB_NAME: string = 'demo';

/**
 * 启动参数模板（传给 RunMain 的 argv[1..N]；argv[0] 固定为
 * <resourceDir>/lib<APP_LIB_NAME>.so，resourceDir 为空时为 lib<APP_LIB_NAME>.so）。
 * 仅当库导出 2 参数入口 RunMain 时生效；回退的无参 MainProc 入口不使用 argv。
 * - 按 ASCII 空白分隔为独立参数；支持单/双引号分组与反斜杠转义（无 shell 语义）；
 * - 令牌内 %want.<field>% 替换为冷启动 Want 字段（field 可为 deviceId、bundleName、
 *   moduleName、abilityName、uri、type、action、entities、flags）；%% 表示字面 %；
 * - 未知宏/不闭合 % 原样保留；替换结果不再分词、不再二次扫描；
 * - 修改后需重新构建 HAP；热启动 onNewWant 不会重建 argv。
 * 例：'--lang=zh -b debug --open=%want.uri% --label="中文 参数"'
 */
export const APP_ARGS: string = '';

/**
 * 启动画面总开关：改这一个常量即可启用/关闭 Logo、文字、进度指示。
 * - true：HAP 主窗保持可见（不透明幕布）并显示品牌启动画面，直到主窗内容可显示后淡出；
 * - false：不挂载 StartupSplashOverlay（无 Logo/文字/进度）；HAP 主窗是否可见由
 *   STARTUP_USE_HAP_WINDOW_RECT 决定：true 时为不透明纯色幕布，false 时全透明隐藏。
 */
export const STARTUP_SPLASH_ENABLED: boolean = true;

/**
 * 启动期是否按当前 HAP 窗口的矩形（位置+大小）显示 Pascal 主窗口（仅主启动窗 id=1）。
 * - true：HAP 主窗保持可见（纯色幕布/启动画面），Pascal 窗口显示前忽略其启动几何请求，
 *   保持 HAP 窗口当前位置/大小并通知 Pascal 客户端按该矩形重排（不论启动画面开关状态，
 *   都不透明隐藏 HAP 主窗）。
 * - false：按 Pascal 窗口自己的位置/大小显示（启动画面开启时幕布随 Pascal 几何变化）。
 * 仅当 STARTUP_USE_HAP_WINDOW_RECT=false 且 STARTUP_SPLASH_ENABLED=false 时，HAP 主窗
 * 才全透明隐藏（且构建时设 startWindowType=REQUIRED_HIDE，不创建原生启动窗）。
 */
export const STARTUP_USE_HAP_WINDOW_RECT: boolean = false;
// 以下是启动画面可选调节项，一般使用默认值即可，无需为开关功能改动。
/** 二级主窗（New 等）是否也显示品牌启动画面；默认只显示纯色幕布 */
export const STARTUP_SPLASH_SHOW_ON_SUBMAIN: boolean = false;
/** 启动画面最短可见时间，避免很快就绪时一闪而过 */
export const STARTUP_SPLASH_MIN_VISIBLE_MS: number = 300;
/** 淡出时长（毫秒） */
export const STARTUP_SPLASH_FADE_MS: number = 160;

/**
 * 允许最大化按钮的可调整次级窗口（New / 可调整 ShowModal 等）是否创建独立主窗口（multiton WindowAbility）。
 * - 窗体不允许最大化按钮时（LCL BorderIcons 无 biMaximize、TyControls Resizable=False
 *   或 TitleBar.ShowMaximize=False 等）：无论此开关为何值，都作为主窗口的子窗口
 *   创建，显示后 enableDrag(true) + setWindowLimits，支持拖边缩放且不启动 WindowAbility；
 * - 允许最大化按钮时，才由此开关决定：
 *   - false（默认）：作为子窗口创建 + enableDrag（不启动 WindowAbility，无双击最大化）；
 *   - true：保持原行为，createMain() → WindowAbility 创建第 2 主窗口。
 * 仅对非 popup、非固定尺寸的次级 xdg_toplevel 生效；菜单/下拉框/固定对话框仍走
 * 原有普通子窗口路径，不受此开关影响。
 */
export const SECONDARY_WINDOW_USE_MAIN_ABILITY: boolean = false;

