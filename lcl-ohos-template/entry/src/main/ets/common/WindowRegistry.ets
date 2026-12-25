import { window } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { Want } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import wlhost from 'libwlhost.so';
import { ImeBridge } from './ImeBridge';
import { hasPhysicalKeyboard } from './KeyboardDetector';
import { clearModifiersNow } from './ModifierState';
import {
  SECONDARY_WINDOW_USE_MAIN_ABILITY,
  STARTUP_SPLASH_ENABLED,
  STARTUP_USE_HAP_WINDOW_RECT
} from './AppConfig';

const DOMAIN = 0x0000;
const TAG = 'LCLWindow';

interface NativeWindowEvent {
  type: string;
  id: number;
  kind?: string;
  parent?: number;
  title?: string;
  x?: number;
  y?: number;
  absx?: number;
  absy?: number;
  w?: number;
  h?: number;
  px?: number;   // 1 on resize events: w/h are physical pixels, not vp
  modal?: boolean;
  on?: boolean;
  csd?: boolean;
  // False when the LCL/TyControls form offers no maximize button.  Missing is
  // treated as true for compatibility with older native libraries.
  maximize?: boolean;
  popup?: boolean;
  action?: string;
  purpose?: number;
  hint?: number;
}

/** Screen geometry reported to the Pascal widgetset through the v2
  bridge.  windowRect and the XComponent rect are px; the content origin
  is windowRect + Area.globalPosition, which is what adds the status-bar
  inset on a maximized window. */
interface WindowMetricsState {
  gen: number;
  winLeft: number;
  winTop: number;
  winWidth: number;
  winHeight: number;
  workLeft: number;
  workTop: number;
  workWidth: number;
  workHeight: number;
  areaLeft: number;
  areaTop: number;
  areaWidth: number;
  areaHeight: number;
  displayWidth: number;
  displayHeight: number;
  maximized: boolean;
  hasWin: boolean;
  hasArea: boolean;
  lastFollowLeft: number;
  lastFollowTop: number;
}

interface ContentOrigin {
  left: number;
  top: number;
}

/** SubWindowOptions plus zLevelAboveParentLoosened, which API 23 type
  * definitions do not declare (added in API 26).  Declaring it on a local
  * extension lets the same source compile against API 23; older runtimes
  * ignore the unknown field, newer ones honor it for system title buttons. */
interface SubWindowOptionsCompat extends window.SubWindowOptions {
  zLevelAboveParentLoosened?: boolean;
}

/** Position of a subwindow relative to its parent's content origin. */
interface SubRelativeRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

interface LclLaunchParams {
  lclWindowId: number;
  lclTitle: string;
  lclWidth: number;
  lclHeight: number;
  lclCsd: boolean;
}

interface HostInfo {
  stage: window.WindowStage;
  context: common.UIAbilityContext;
}

interface PendingResize {
  w: number;
  h: number;
}

/** Last mouse press, used when xdg_toplevel.move arrives asynchronously. */
interface MousePressInfo {
  displayX: number;
  displayY: number;
  density: number;
  down: boolean;
}

/** Interactive CSD title-bar drag tracked with moveWindowToGlobal(). */
interface WindowDragState {
  id: number;
  win: window.Window;
  startLeft: number;
  startTop: number;
  startX: number;
  startY: number;
  density: number;
  moving: boolean;
  hasPending: boolean;
  pendingX: number;
  pendingY: number;
}

/** Per-window startup gate: keep every OHOS outer window invisible
  (transparent main or hidden subwindow) until both its final geometry is
  applied and a matching real first frame has been presented. */
interface StartupGate {
  id: number;
  kind: string;              // 'main' | 'sub' | 'popup'
  windowRef: window.Window | undefined;
  stageRef: window.WindowStage | undefined;
  curtainBg: string;         // opaque theme color used by the startup curtain
  hapRectCaptured: boolean;  // initial HAP window rect recorded for keep-HAP-rect mode
  hapLocked: boolean;        // true once Pascal startup geometry is ignored
  hapLeft: number;
  hapTop: number;
  hapW: number;
  hapH: number;
  hapConfigured: boolean;    // Pascal client already asked to fit the HAP rect
  autoShown: boolean;        // main window auto-shown by OHOS
  hidden: boolean;
  revealing: boolean;
  revealed: boolean;
  pageReady: boolean;
  contentReady: boolean;     // setUIContent callback completed (subwindows)
  geometryApplied: boolean;
  geometryRequired: boolean;
  geometryReceived: boolean;
  geomGen: number;
  pendingOps: number;
  frameReady: boolean;
  frameW: number;
  frameH: number;
  expectedW: number;
  expectedH: number;
  initW: number;
  initH: number;
  geomFallbackTimer: number;
  revealTimer: number;
  safetyTimer: number;
  showDelayTimer: number;
  subShown: boolean;
  createdTime: number;
}

const STARTUP_GEOM_FALLBACK_MAIN_MS = 3000;
const STARTUP_GEOM_FALLBACK_SUB_MS = 800;
const STARTUP_REVEAL_QUIET_MS = 60;
const STARTUP_SAFETY_MS = 6000;
const STARTUP_REVEAL_PAGE_DELAY_MS = 32;
const STARTUP_STEP_DELAY_MS = 16;

/** Process-wide registry shared by the primary singleton EntryAbility and
  * the multiton WindowAbility instances in the same process / ArkTS VM. */
export class WindowRegistry {
  private static hosts: Map<number, HostInfo> = new Map<number, HostInfo>();
  private static subWindows: Map<number, window.Window> = new Map<number, window.Window>();
  // Resizable secondary windows hosted as OHOS subwindows (default when
  // SECONDARY_WINDOW_USE_MAIN_ABILITY is false).  They use decorEnabled:false
  // + enableDrag(true) + setWindowLimits instead of a multiton WindowAbility.
  private static subFloating: Set<number> = new Set<number>();
  // Floating subwindows whose enableDrag(true) call has already been issued.
  private static subDragArmed: Set<number> = new Set<number>();
  // Whether a floating subwindow offers a maximize button (computed by the
  // Pascal form's BorderIcons/Resizable/TitleBar.ShowMaximize policy).
  private static subAllowMaximize: Map<number, boolean> = new Map<number, boolean>();
  // Wayland window id -> host/main window id that owns the subwindow.
  // IME sessions always attach to the host window; the subwindow only
  // supplies the screen origin for the caret rectangle.
  private static subHosts: Map<number, number> = new Map<number, number>();
  // Position of each subwindow relative to its parent content origin.
  // Modal dialogs are moved by the same delta when the parent window
  // moves (the client only knows the parent surface coordinates).
  private static subRels: Map<number, SubRelativeRect> = new Map<number, SubRelativeRect>();
  // Menus, dropdowns and tooltips: real xdg_popups.  They are dismissed
  // when the owning window moves or changes state instead of following.
  private static popupWindows: Set<number> = new Set<number>();
  // Latest screen geometry per Wayland window.  windowRect comes from the
  // OHOS window, the area from the page's XComponent onAreaChange.
  private static winMetrics: Map<number, WindowMetricsState> = new Map<number, WindowMetricsState>();
  // A moving/restoring window keeps changing its windowRect for a few
  // frames.  Subwindow creation waits for this quiet period so it does not
  // anchor to an intermediate origin.
  private static settleUntil: Map<number, number> = new Map<number, number>();
  // Modal dialogs only: menu/popup transitions must not run destroy-time
  // focus/modifier protocol calls (they race the next popup's creation).
  private static subModal: Set<number> = new Set<number>();
  // Whether the subwindow's XComponent should take ArkUI key focus.
  // Menus/popups/ordinary dialogs yes; a soft-keyboard-only modal dialog
  // is deliberately non-focusable so the IME panel stays up.
  private static subKeyFocusable: Map<number, boolean> = new Map<number, boolean>();
  // Intended screen rect of a subwindow at creation time.  The first
  // text-input.enable can arrive before WMS has laid the window out, when
  // getWindowProperties() still reports 0,0; this keeps the candidate
  // window at the dialog instead of the top-left corner.
  private static subOrigins: Map<number, window.Rect> = new Map<number, window.Rect>();
  // Window-scale and move requests from the LCL client arrive before/around
  // the OHOS subwindow content; the startup gate keeps each subwindow
  // unshowable until its LCL move and matching first frame have landed.
  // text-input.enter/enable can reach ArkTS before createSubWindow/
  // register finishes; hold the event and replay it once the OHOS window
  // exists, otherwise the first focus of a dialog silently loses its IME.
  private static pendingIme: Map<number, NativeWindowEvent> = new Map<number, NativeWindowEvent>();
  // Modal subwindows are non-focusable so the IME panel stays up, which
  // means their XComponent never sees physical keys.  The host
  // XComponent's key handler forwards to the innermost modal window.
  private static modalKeyStack: number[] = [];
  /** Subwindows we are destroying ourselves; the WINDOW_DESTROYED listener
    must not echo that back as a user close. */
  private static closingSubWindows: Set<number> = new Set<number>();
  // A secondary main window can request its LCL size before its UIAbility
  // has registered the WindowStage; keep the request and apply it on register.
  private static pendingResize: Map<number, PendingResize> = new Map<number, PendingResize>();
  // windowStatusChange is delivered to each main window ability through
  // WindowChromeController, not to this registry; mirror the maximize state
  // here so an LCL SetBounds cannot pull a maximized window back to floating
  // geometry.
  private static maximizedWindows: Set<number> = new Set<number>();
  private static primaryContext: common.UIAbilityContext | undefined = undefined;
  private static primaryStage: window.WindowStage | undefined = undefined;
  // Most recently active main-window Wayland id (1 = primary EntryAbility,
  // >1 = WindowAbility instance).  createMain() must start the next
  // WindowAbility from a foreground ability context: with multiple top-level
  // windows the primary EntryAbility can be in the background while a
  // secondary window's New button requests another window.
  private static activeMainId: number = 1;
  // The Wayland id a page about to be loaded must attach to.  A plain
  // module-static works because core NAPI and ArkTS pages share the process,
  // and page creation happens on the UI thread right after window creation.
  private static pendingWindowId: number = 0;
  // Secondary main-window ids started by createMain().  WindowAbility.onCreate
  // only trusts lclWindowId > 1 when the id is present here, so an external
  // Want cannot spoof a secondary window and bypass the primary collector.
  private static pendingMainIds: Set<number> = new Set<number>();
  // Mirrors [ui] window_shadow / popup_shadow from lcl_wayland.ini. The
  // borders are drawn by the Pascal widgetset; the soft halos come from
  // OHOS, so the ArkTS side has to read the same file once.
  private static windowShadow: boolean = true;
  private static popupShadow: boolean = true;
  private static chromeConfigLoaded: boolean = false;
  private static lastPress: Map<number, MousePressInfo> = new Map<number, MousePressInfo>();
  private static dragStates: Map<number, WindowDragState> = new Map<number, WindowDragState>();
  private static modalWindows: Set<number> = new Set<number>();
  private static pendingModal: Set<number> = new Set<number>();
  // LCL BorderStyle = bsNone -> the client draws its own title bar and the
  // OHOS system window buttons are hidden.  False keeps the current scheme
  // (system title bar hidden, system buttons visible).
  private static decorStates: Map<number, boolean> = new Map<number, boolean>();
  private static pendingDecor: Map<number, boolean> = new Map<number, boolean>();
  // Startup black-flash gate state.  Pages register a callback via
  // registerPageReveal() so the gate can tell ArkUI to bring its offscreen
  // XComponent back into the window before the host window is revealed.
  private static startupGates: Map<number, StartupGate> = new Map<number, StartupGate>();
  private static pageRevealCallbacks: Map<number, () => void> = new Map<number, () => void>();

  // ── Startup black-flash elimination ────────────────────────────────────
  // Keep every OHOS outer window invisible until geometry is settled and a
  // real client frame matching the host size has been presented.  Main
  // windows are made transparent + shadowless + undecorated with their
  // XComponent translated offscreen; subwindows stay unshown until reveal.

  private static beginStartupGate(id: number, kind: string,
                                  win: window.Window | undefined,
                                  stage: window.WindowStage | undefined,
                                  autoShown: boolean,
                                  geometryApplied: boolean): StartupGate {
    let g = WindowRegistry.startupGates.get(id);
    if (g !== undefined) {
      if (win !== undefined) g.windowRef = win;
      if (stage !== undefined) g.stageRef = stage;
      return g;
    }
    g = {
      id: id,
      kind: kind,
      windowRef: win,
      stageRef: stage,
      curtainBg: '',
      hapRectCaptured: false,
      hapLocked: false,
      hapLeft: 0,
      hapTop: 0,
      hapW: 0,
      hapH: 0,
      hapConfigured: false,
      autoShown: autoShown,
      hidden: true,
      revealing: false,
      revealed: false,
      pageReady: WindowRegistry.pageRevealCallbacks.has(id),
      contentReady: false,
      geometryApplied: geometryApplied,
      geometryRequired: !geometryApplied,
      geometryReceived: geometryApplied,
      geomGen: 0,
      pendingOps: 0,
      frameReady: false,
      frameW: 0,
      frameH: 0,
      expectedW: 0,
      expectedH: 0,
      initW: 0,
      initH: 0,
      geomFallbackTimer: -1,
      revealTimer: -1,
      safetyTimer: -1,
      showDelayTimer: -1,
      subShown: false,
      createdTime: Date.now()
    };
    WindowRegistry.startupGates.set(id, g);
    const fallbackMs = kind === 'main' ? STARTUP_GEOM_FALLBACK_MAIN_MS
                                       : STARTUP_GEOM_FALLBACK_SUB_MS;
    if (!geometryApplied) {
      g.geomFallbackTimer = setTimeout(() => {
        const cur = WindowRegistry.startupGates.get(id);
        if (cur === undefined || !cur.hidden) return;
        cur.geomFallbackTimer = -1;
        if (cur.pendingOps <= 0 && !cur.geometryApplied) {
          cur.geometryApplied = true;
          cur.geometryReceived = true;
          hilog.info(DOMAIN, TAG,
                     'startup geom fallback id=%{public}d kind=%{public}s', id, cur.kind);
          WindowRegistry.tryScheduleReveal(id, 'geom-fallback');
        }
      }, fallbackMs);
    }
    g.safetyTimer = setTimeout(() => {
      const cur = WindowRegistry.startupGates.get(id);
      if (cur === undefined || !cur.hidden || cur.revealing || cur.revealed) return;
      cur.safetyTimer = -1;
      hilog.warn(DOMAIN, TAG,
                 'startup safety reveal id=%{public}d kind=%{public}s geometry=%{public}s frame=%{public}s page=%{public}s content=%{public}s',
                 id, cur.kind, cur.geometryApplied ? '1' : '0',
                 cur.frameReady ? '1' : '0', cur.pageReady ? '1' : '0',
                 cur.contentReady ? '1' : '0');
      WindowRegistry.revealWindow(id, 'safety-timeout');
    }, STARTUP_SAFETY_MS);
    hilog.info(DOMAIN, TAG, 'startup gate id=%{public}d kind=%{public}s geom=%{public}s',
               id, kind, geometryApplied ? 'applied' : 'pending');
    return g;
  }

  private static clearGateTimers(g: StartupGate): void {
    if (g.geomFallbackTimer >= 0) {
      clearTimeout(g.geomFallbackTimer);
      g.geomFallbackTimer = -1;
    }
    if (g.revealTimer >= 0) {
      clearTimeout(g.revealTimer);
      g.revealTimer = -1;
    }
    if (g.safetyTimer >= 0) {
      clearTimeout(g.safetyTimer);
      g.safetyTimer = -1;
    }
    if (g.showDelayTimer >= 0) {
      clearTimeout(g.showDelayTimer);
      g.showDelayTimer = -1;
    }
  }

  private static cleanupStartupGate(id: number): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g !== undefined) {
      WindowRegistry.clearGateTimers(g);
      WindowRegistry.startupGates.delete(id);
    }
    WindowRegistry.pageRevealCallbacks.delete(id);
  }

  /** Resolve the opaque startup curtain color from the shared color resource
    * so the native starting window, main window background/container and the
    * ArkUI curtain/overlay all use the same base color for light/dark. */
  static resolveCurtainColor(ctx: common.UIAbilityContext): string {
    try {
      const resId: number = $r('app.color.startup_curtain_background').id;
      const argb: number = ctx.resourceManager.getColorSync(resId) >>> 0;
      const hex = argb.toString(16).toUpperCase();
      return '#' + '00000000'.substring(0, 8 - hex.length) + hex;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'resolve curtain color failed: %{public}s', JSON.stringify(e));
    }
    let dark = false;
    try {
      dark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (_e) {}
    return dark ? '#FF17181C' : '#FFF0F2F5';
  }

  /** Main windows stay opaque from their first frame.  Keep the theme-colored
    * curtain and normal window shadow/touchable state; only hide the OHOS
    * title bar/buttons during startup as before.  Removing the transparent
    * window/container state is what stops WMS from exposing a bare frame. */
  private static applyStartupCurtain(win: window.Window, curtainBg: string): void {
    const bg = curtainBg.length > 0 ? curtainBg : '#FFF0F2F5';
    try {
      win.setWindowBackgroundColor(bg);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup curtain bg failed: %{public}s', JSON.stringify(e));
    }
    try {
      // The main-window container is painted independently of the content
      // background.  Keep it the same opaque theme color (never transparent;
      // some devices reject transparent container colors and leave the
      // default container visible at the edges).
      win.setWindowContainerColor(bg, bg);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup curtain container failed: %{public}s', JSON.stringify(e));
    }
    try {
      win.setWindowDecorVisible(false);
    } catch (_e) {}
    try {
      win.setWindowTitleButtonVisible(false, false, false);
    } catch (_e) {}
  }

  /** HAP main window stays visible/opaque when either the branded splash or the
    * HAP-rect startup mode is active. It is hidden (legacy transparent window)
    * only when both STARTUP_SPLASH_ENABLED and STARTUP_USE_HAP_WINDOW_RECT are false. */
  private static keepMainWindowVisible(): boolean {
    return STARTUP_SPLASH_ENABLED || STARTUP_USE_HAP_WINDOW_RECT;
  }

  /** Main-window startup presentation: opaque theme curtain when the HAP window
    * must stay visible; legacy fully transparent hidden window only when both
    * startup switches are off. */
  private static applyMainStartupWindow(win: window.Window, g: StartupGate): void {
    if (WindowRegistry.keepMainWindowVisible()) {
      WindowRegistry.applyStartupCurtain(win, g.curtainBg);
    } else {
      WindowRegistry.applyStartupHiddenWindow(win);
    }
  }

  /** Legacy transparent/shadowless/non-touchable startup window restored when
    * STARTUP_SPLASH_ENABLED=false, matching the pre-splash behaviour. */
  private static applyStartupHiddenWindow(win: window.Window): void {
    try {
      win.setWindowBackgroundColor('#00000000');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup transparent bg failed: %{public}s', JSON.stringify(e));
    }
    try {
      win.setWindowContainerColor('#00000000', '#FF000000');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup transparent container failed: %{public}s', JSON.stringify(e));
    }
    try {
      win.setWindowDecorVisible(false);
    } catch (_e) {}
    try {
      win.setWindowTitleButtonVisible(false, false, false);
    } catch (_e) {}
    try {
      win.setWindowShadowEnabled(false).catch((err: Error) => {
        hilog.warn(DOMAIN, TAG, 'startup shadow off failed: %{public}s', err.message);
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup shadow off threw: %{public}s', JSON.stringify(e));
    }
    try {
      win.setWindowTouchable(false).catch((err: Error) => {
        hilog.warn(DOMAIN, TAG, 'startup touchable off failed: %{public}s', err.message);
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'startup touchable off threw: %{public}s', JSON.stringify(e));
    }
  }

  /** Record the HAP window's current rect while it is still the untouched
    * startup window.  Only the primary main window in keep-HAP-rect mode. */
  static noteStartupHapRect(id: number, win: window.Window, why: string): void {
    if (id !== 1 || !STARTUP_USE_HAP_WINDOW_RECT) return;
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.hapLocked) return;
    try {
      const r = win.getWindowProperties().windowRect;
      if (r.width <= 0 || r.height <= 0) return;
      if (g.hapRectCaptured && g.hapLeft === r.left && g.hapTop === r.top &&
          g.hapW === r.width && g.hapH === r.height) return;
      g.hapLeft = r.left;
      g.hapTop = r.top;
      g.hapW = r.width;
      g.hapH = r.height;
      g.hapRectCaptured = true;
      hilog.info(DOMAIN, TAG,
                 'startup hap rect id=%{public}d %{public}d,%{public}d %{public}dx%{public}d why=%{public}s',
                 id, r.left, r.top, r.width, r.height, why);
    } catch (_e) {}
  }

  /** Whether startup geometry from Pascal must be ignored in favour of the
    * HAP window's current rect (primary main window only). */
  private static keepHapRectFor(id: number, g: StartupGate): boolean {
    return id === 1 && g.kind === 'main' && STARTUP_USE_HAP_WINDOW_RECT;
  }

  private static lockHapRect(id: number, g: StartupGate, why: string): void {
    if (g.hapLocked) return;
    if (!g.hapRectCaptured && g.windowRef !== undefined) {
      WindowRegistry.noteStartupHapRect(id, g.windowRef, 'lock:' + why);
    }
    if (!g.hapRectCaptured) {
      const w = g.expectedW > 0 ? g.expectedW : 0;
      const h = g.expectedH > 0 ? g.expectedH : 0;
      if (w > 0 && h > 0) {
        g.hapLeft = 0;
        g.hapTop = 0;
        g.hapW = w;
        g.hapH = h;
        g.hapRectCaptured = true;
        hilog.warn(DOMAIN, TAG,
                   'startup hap rect fallback id=%{public}d area=%{public}dx%{public}d',
                   id, w, h);
      }
    }
    g.hapLocked = true;
    hilog.info(DOMAIN, TAG,
               'startup keep hap rect id=%{public}d why=%{public}s rect=%{public}d,%{public}d %{public}dx%{public}d',
               id, why, g.hapLeft, g.hapTop, g.hapW, g.hapH);
  }

  /** Ask the Pascal/Wayland primary client to repaint at the HAP content size
    * after its own startup resize was ignored.  The OHOS host window geometry
    * is left untouched, so the HAP window keeps its position and size. */
  private static fitPrimaryToHapRect(id: number, g: StartupGate): void {
    if (g.hapConfigured) return;
    let targetW = g.hapW;
    let targetH = g.hapH;
    if (g.expectedW > 0 && g.expectedH > 0) {
      targetW = g.expectedW;
      targetH = g.expectedH;
    }
    if (targetW <= 0 || targetH <= 0) return;
    let density = 1.0;
    try {
      density = display.getDefaultDisplaySync().densityPixels;
    } catch (_e) {}
    g.hapConfigured = true;
    hilog.info(DOMAIN, TAG,
               'startup fit pascal to hap rect id=%{public}d target=%{public}dx%{public}d hap=%{public}d,%{public}d %{public}dx%{public}d',
               id, targetW, targetH, g.hapLeft, g.hapTop, g.hapW, g.hapH);
    try {
      wlhost.configurePrimaryWindow(targetW, targetH, density);
    } catch (e) {
      g.hapConfigured = false;
      hilog.error(DOMAIN, TAG, 'startup fit pascal failed: %{public}s', JSON.stringify(e));
    }
  }

  /** EntryAbility / WindowAbility call this before loadContent for their
    * main windows.  Splash enabled -> opaque curtain; splash
    * disabled -> legacy transparent hidden window. */
  static beginMainCurtain(id: number, win: window.Window | undefined,
                          stage: window.WindowStage | undefined,
                          ctx: common.UIAbilityContext): void {
    if (id <= 0) return;
    const g = WindowRegistry.beginStartupGate(id, 'main', win, stage, true, false);
    g.contentReady = false;
    g.curtainBg = WindowRegistry.resolveCurtainColor(ctx);
    hilog.info(DOMAIN, TAG,
               'startup mode id=%{public}d mode=%{public}s bg=%{public}s splash=%{public}s useHapRect=%{public}s',
               id, WindowRegistry.keepMainWindowVisible() ? 'curtain' : 'hidden-transparent',
               g.curtainBg, STARTUP_SPLASH_ENABLED ? '1' : '0',
               STARTUP_USE_HAP_WINDOW_RECT ? '1' : '0');
    if (win !== undefined) {
      WindowRegistry.noteStartupHapRect(id, win, 'begin');
      WindowRegistry.applyMainStartupWindow(win, g);
    } else if (stage !== undefined) {
      stage.getMainWindow().then((w: window.Window) => {
        g.windowRef = w;
        WindowRegistry.noteStartupHapRect(id, w, 'begin-async');
        if (g.hidden) WindowRegistry.applyMainStartupWindow(w, g);
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'startup getMainWindow id=%{public}d failed: %{public}s',
                    id, err.message);
      });
    }
  }

  /** Re-assert the startup presentation after loadContent (some Window APIs
    * only take effect once content has been loaded). */
  static reassertStartupCurtain(id: number): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden) return;
    if (g.windowRef !== undefined) {
      WindowRegistry.applyMainStartupWindow(g.windowRef, g);
    } else if (g.stageRef !== undefined) {
      g.stageRef.getMainWindow().then((w: window.Window) => {
        g.windowRef = w;
        WindowRegistry.noteStartupHapRect(id, w, 'reassert-async');
        if (g.hidden) WindowRegistry.applyMainStartupWindow(w, g);
      }).catch((_err: Error) => {});
    }
  }

  static attachStartupWindow(id: number, win: window.Window): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g !== undefined) {
      g.windowRef = win;
      if (g.hidden) WindowRegistry.noteStartupHapRect(id, win, 'attach');
    }
  }

  /** A subwindow is created hidden; geometryApplied is true for popups and
    for dialogs whose final LCL position was folded into the create event. */
  static beginSubStartupHidden(id: number, win: window.Window,
                               geometryApplied: boolean): void {
    if (id <= 0) return;
    const g = WindowRegistry.beginStartupGate(id, 'sub', win, undefined, false,
                                              geometryApplied);
    g.contentReady = false;
    try {
      win.setWindowBackgroundColor('#00000000');
    } catch (_e) {}
  }

  static noteMainContentReady(id: number): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined) return;
    g.contentReady = true;
    WindowRegistry.tryScheduleReveal(id, 'main-content-ready');
  }

  static noteSubContentReady(id: number): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined) return;
    g.contentReady = true;
    WindowRegistry.tryScheduleReveal(id, 'sub-content-ready');
  }

  /** Child windows do not create an XComponent SURFACE until shown.  Show
    the subwindow early while its page is fully transparent/offscreen and
    its background is transparent, so the Wayland client can commit its
    first real frame before the startup gate reveals it. */
  static prewarmSubWindow(id: number, win: window.Window): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden) return;
    // setWindowBackgroundColor only takes effect after setUIContent; apply
    // transparent again here so the pre-warmed empty window is invisible.
    try {
      win.setWindowBackgroundColor('#00000000');
    } catch (_e) {}
    try {
      win.showWindow().then(() => {
        const cur = WindowRegistry.startupGates.get(id);
        if (cur !== undefined) {
          cur.subShown = true;
          WindowRegistry.armFloatingSubWindow(id, win);
          WindowRegistry.tryScheduleReveal(id, 'sub-prewarmed');
        }
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'prewarm showWindow sub %{public}d failed %{public}s',
                    id, err.message);
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'prewarm showWindow sub %{public}d threw %{public}s',
                  id, JSON.stringify(e));
    }
  }

  /** Enable edge/corner drag resizing and size limits on a floating subwindow.
    * enableDrag() must be called after the child window has been created and
    * shown; prewarmSubWindow() / finishReveal() call this after showWindow(). */
  private static armFloatingSubWindow(id: number, win: window.Window): void {
    if (!WindowRegistry.subFloating.has(id)) return;
    if (WindowRegistry.subDragArmed.has(id)) return;
    WindowRegistry.subDragArmed.add(id);
    if (typeof win.enableDrag === 'function') {
      try {
        win.enableDrag(true).then(() => {
          hilog.info(DOMAIN, TAG, 'float sub enableDrag id=%{public}d ok', id);
        }).catch((err: Error) => {
          WindowRegistry.subDragArmed.delete(id);
          hilog.warn(DOMAIN, TAG, 'float sub enableDrag id=%{public}d failed: %{public}s',
                     id, err.message);
        });
      } catch (e) {
        WindowRegistry.subDragArmed.delete(id);
        hilog.warn(DOMAIN, TAG, 'float sub enableDrag id=%{public}d threw: %{public}s',
                   id, JSON.stringify(e));
      }
    } else {
      WindowRegistry.subDragArmed.delete(id);
      hilog.warn(DOMAIN, TAG, 'float sub enableDrag id=%{public}d unavailable', id);
    }
    if (typeof win.setWindowLimits === 'function') {
      try {
        let density = 1.0;
        try {
          density = display.getDefaultDisplaySync().densityPixels;
        } catch (_e) {}
        const wa = WindowRegistry.workArea();
        const minW = Math.min(wa.width, Math.max(1, Math.round(320 * density)));
        const minH = Math.min(wa.height, Math.max(1, Math.round(240 * density)));
        const limits: window.WindowLimits = {
          minWidth: minW,
          minHeight: minH,
          maxWidth: Math.max(minW, wa.width),
          maxHeight: Math.max(minH, wa.height)
        };
        win.setWindowLimits(limits).then((applied: window.WindowLimits) => {
          hilog.info(DOMAIN, TAG, 'float sub limits id=%{public}d applied=%{public}s',
                     id, JSON.stringify(applied));
        }).catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'float sub limits id=%{public}d failed: %{public}s',
                     id, err.message);
        });
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'float sub limits id=%{public}d threw: %{public}s',
                   id, JSON.stringify(e));
      }
    } else {
      hilog.warn(DOMAIN, TAG, 'float sub setWindowLimits id=%{public}d unavailable', id);
    }
  }

  /** Pages register the callback that brings their offscreen XComponent back
    into the window; called before the host window becomes visible. */
  static registerPageReveal(id: number, cb: () => void): void {
    if (id <= 0) return;
    WindowRegistry.pageRevealCallbacks.set(id, cb);
    const g = WindowRegistry.startupGates.get(id);
    if (g !== undefined) {
      g.pageReady = true;
      WindowRegistry.tryScheduleReveal(id, 'page-registered');
    }
  }

  static unregisterPageReveal(id: number): void {
    WindowRegistry.pageRevealCallbacks.delete(id);
    const g = WindowRegistry.startupGates.get(id);
    if (g !== undefined && g.hidden) g.pageReady = false;
  }

  private static beginGeometryOp(id: number, sizeMayChange: boolean): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined) return;
    g.pendingOps++;
    g.geomGen++;
    g.geometryApplied = false;
    if (sizeMayChange) g.frameReady = false;
    if (g.revealTimer >= 0) {
      clearTimeout(g.revealTimer);
      g.revealTimer = -1;
    }
  }

  private static finishGeometryOp(id: number, why: string): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined) return;
    if (g.pendingOps > 0) g.pendingOps--;
    if (g.pendingOps === 0) {
      g.geometryApplied = true;
      g.geometryReceived = true;
      if (g.geomFallbackTimer >= 0) {
        clearTimeout(g.geomFallbackTimer);
        g.geomFallbackTimer = -1;
      }
      if (g.revealTimer >= 0) {
        clearTimeout(g.revealTimer);
        g.revealTimer = -1;
      }
      hilog.info(DOMAIN, TAG, 'startup geometry ready id=%{public}d why=%{public}s gen=%{public}d',
                 id, why, g.geomGen);
      WindowRegistry.tryScheduleReveal(id, why);
    }
  }

  private static markGeometryApplied(id: number, why: string): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined) return;
    if (g.pendingOps === 0) {
      g.geometryApplied = true;
      g.geometryReceived = true;
      WindowRegistry.tryScheduleReveal(id, why);
    }
  }

  private static tryScheduleReveal(id: number, why: string): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.revealing || g.revealed) return;
    if (!g.pageReady || !g.contentReady || !g.geometryApplied ||
        g.pendingOps > 0 || !g.frameReady) return;
    if (g.revealTimer >= 0) return;
    g.revealTimer = setTimeout(() => {
      const cur = WindowRegistry.startupGates.get(id);
      if (cur === undefined) return;
      cur.revealTimer = -1;
      if (!cur.hidden || cur.revealing || cur.revealed) return;
      if (!cur.pageReady || !cur.contentReady || !cur.geometryApplied ||
          cur.pendingOps > 0 || !cur.frameReady) return;
      WindowRegistry.revealWindow(id, 'ready:' + why);
    }, STARTUP_REVEAL_QUIET_MS);
    hilog.info(DOMAIN, TAG,
               'startup all ready id=%{public}d why=%{public}s frame=%{public}dx%{public}d',
               id, why, g.frameW, g.frameH);
  }

  /** C++ renderer -> host event: a real frame matching the current host size
    was presented.  Must match our expected XComponent size (1px tolerance). */
  static onFrameReady(id: number, w: number, h: number): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.revealed) return;
    if (g.expectedW > 0 && g.expectedH > 0) {
      if (Math.abs(w - g.expectedW) > 2 || Math.abs(h - g.expectedH) > 2) {
        hilog.info(DOMAIN, TAG,
                   'startup frameReady ignored id=%{public}d got=%{public}dx%{public}d expect=%{public}dx%{public}d',
                   id, w, h, g.expectedW, g.expectedH);
        return;
      }
    } else {
      g.expectedW = w;
      g.expectedH = h;
    }
    g.frameReady = true;
    g.frameW = w;
    g.frameH = h;
    hilog.info(DOMAIN, TAG, 'startup frameReady id=%{public}d %{public}dx%{public}d',
               id, w, h);
    WindowRegistry.tryScheduleReveal(id, 'frameReady');
  }

  private static revealWindow(id: number, reason: string): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.revealing || g.revealed) return;
    g.revealing = true;
    WindowRegistry.clearGateTimers(g);
    const elapsed = Date.now() - g.createdTime;
    hilog.info(DOMAIN, TAG,
               'startup reveal begin id=%{public}d kind=%{public}s reason=%{public}s elapsed=%{public}dms',
               id, g.kind, reason, elapsed);
    const cb = WindowRegistry.pageRevealCallbacks.get(id);
    if (cb !== undefined) {
      try {
        cb();
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'startup page reveal callback failed id=%{public}d %{public}s',
                    id, JSON.stringify(e));
      }
    } else {
      hilog.warn(DOMAIN, TAG, 'startup reveal without page callback id=%{public}d', id);
    }
    // Let ArkUI commit the state change that moves the offscreen XComponent
    // back before the host window becomes opaque/shown.
    g.showDelayTimer = setTimeout(() => {
      g.showDelayTimer = -1;
      WindowRegistry.finishReveal(id, reason, elapsed);
    }, STARTUP_REVEAL_PAGE_DELAY_MS);
  }

  private static finishReveal(id: number, reason: string, elapsed: number): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.revealed) return;
    const win = g.windowRef;
    if (win === undefined) {
      if (g.stageRef !== undefined) {
        g.stageRef.getMainWindow().then((w: window.Window) => {
          g.windowRef = w;
          WindowRegistry.finishReveal(id, reason, elapsed);
        }).catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'startup reveal getMainWindow id=%{public}d failed %{public}s',
                      id, err.message);
        });
        return;
      }
      hilog.error(DOMAIN, TAG, 'startup reveal missing window id=%{public}d', id);
    } else if (g.autoShown) {
      if (WindowRegistry.keepMainWindowVisible()) {
        // Keep the window/container on the opaque curtain color instead of
        // swapping to white: the ArkUI overlay fades out over this same base,
        // so there is no white/black transition and later edge exposures during
        // resize/maximize stay theme-colored.
        const bg = g.curtainBg.length > 0 ? g.curtainBg : '#FFF0F2F5';
        try {
          win.setWindowBackgroundColor(bg);
        } catch (_e) {}
        try {
          win.setWindowContainerColor(bg, bg);
        } catch (_e) {}
      } else {
        // Legacy reveal with splash disabled: restore the opaque white window
        // now that the transparent hidden startup window is being shown with
        // Pascal's first frame already available.
        try {
          win.setWindowBackgroundColor('#FFFFFFFF');
        } catch (_e) {}
        try {
          win.setWindowContainerColor('#FFFFFFFF', '#FFFFFFFF');
        } catch (_e) {}
      }
      try {
        win.setWindowShadowEnabled(WindowRegistry.mainShadowEnabled()).catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'startup shadow restore id=%{public}d failed %{public}s',
                     id, err.message);
        });
      } catch (_e) {}
      try {
        win.setWindowTouchable(true).catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'startup touchable restore id=%{public}d failed %{public}s',
                     id, err.message);
        });
      } catch (_e) {}
    } else {
      try {
        win.setWindowBackgroundColor('#FFFFFFFF');
      } catch (_e) {}
      if (!g.subShown) {
        g.subShown = true;
        try {
          win.showWindow().then(() => {
            WindowRegistry.armFloatingSubWindow(id, win);
          }).catch((showErr: Error) => {
            hilog.error(DOMAIN, TAG, 'startup showWindow sub %{public}d failed %{public}s',
                        id, showErr.message);
          });
        } catch (e) {
          g.subShown = false;
          hilog.error(DOMAIN, TAG, 'startup showWindow sub %{public}d threw %{public}s',
                      id, JSON.stringify(e));
        }
      } else {
        WindowRegistry.armFloatingSubWindow(id, win);
      }
    }
    g.hidden = false;
    g.revealing = false;
    g.revealed = true;
    g.frameReady = false;
    if (g.autoShown) {
      const fallbackCsd = id === 1 ? true : (WindowRegistry.decorStates.get(id) ?? true);
      WindowRegistry.applyDecor(id, WindowRegistry.decorFor(id, fallbackCsd));
    } else if (WindowRegistry.subFloating.has(id)) {
      // Decor events that arrived before the subwindow existed were stored;
      // apply the system-button/title-bar policy once the gate opens.
      const fallbackCsd = WindowRegistry.decorStates.get(id) ?? true;
      WindowRegistry.applyDecor(id, WindowRegistry.decorFor(id, fallbackCsd));
      if (win !== undefined) WindowRegistry.armFloatingSubWindow(id, win);
    }
    hilog.info(DOMAIN, TAG,
               'startup revealed id=%{public}d kind=%{public}s reason=%{public}s elapsed=%{public}dms',
               id, g.kind, reason, elapsed);
  }

  /** Called from page error handlers (start/attach failure) to make the
    window visible instead of leaving it hidden forever. */
  static revealStartupError(id: number, reason: string): void {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.revealing || g.revealed) return;
    hilog.error(DOMAIN, TAG, 'startup error reveal id=%{public}d reason=%{public}s', id, reason);
    WindowRegistry.revealWindow(id, 'error:' + reason);
  }

  /** True when a window-size report during hidden startup should be forwarded
    to the Wayland client and the XComponent surface.  Secondary main windows
    get an initial default-size report (e.g. 2090x1394) around the same time
    as our resizeMainInitial(); forwarding it configures the client to paint
    an old-size frame after reveal.  Accept only the target initial size (or
    any size once the gate is open / for subwindows). */
  static allowStartupHostResize(id: number, w: number, h: number): boolean {
    const g = WindowRegistry.startupGates.get(id);
    if (g === undefined || !g.hidden || g.kind !== 'main' || id <= 1) return true;
    if (g.initW <= 0 || g.initH <= 0) return true;
    if (Math.abs(w - g.initW) <= 2 && Math.abs(h - g.initH) <= 2) return true;
    hilog.info(DOMAIN, TAG,
               'startup skip stale resize id=%{public}d got=%{public}dx%{public}d target=%{public}dx%{public}d',
               id, w, h, g.initW, g.initH);
    return false;
  }

  /** WindowChromeController calls this for the secondary main window's
    * initial LCL size. */
  static resizeMainInitial(id: number, win: window.Window, pxW: number, pxH: number): void {
    if (id <= 0 || pxW <= 0 || pxH <= 0) return;
    // Apply the same work-area clamp as applyHostResize so the target size we
    // filter transient resize events against is the size WMS will settle on.
    let fitW = pxW;
    let fitH = pxH;
    try {
      const wa = WindowRegistry.workArea();
      fitW = Math.max(1, Math.min(pxW, wa.width));
      fitH = Math.max(1, Math.min(pxH, wa.height));
    } catch (_e) {}
    const g = WindowRegistry.startupGates.get(id);
    if (g !== undefined && g.hidden) {
      g.initW = fitW;
      g.initH = fitH;
    }
    WindowRegistry.beginGeometryOp(id, true);
    try {
      win.resize(fitW, fitH).then(() => {
        WindowRegistry.finishGeometryOp(id, 'initial-main-resize');
        WindowRegistry.syncHiddenMainTarget(id, win);
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'resize secondary id=%{public}d failed: %{public}s',
                    id, err.message);
        // A full-screen / platform-maximized secondary window rejects resize.
        // Clear the desired windowed target so the real XComponent content
        // area reported by the page can configure the Wayland client instead
        // of being skipped as stale until the 6s safety timeout.
        if (g !== undefined && g.hidden) {
          g.initW = 0;
          g.initH = 0;
        }
        WindowRegistry.finishGeometryOp(id, 'initial-main-resize-failed');
      });
    } catch (_e) {
      if (g !== undefined && g.hidden) {
        g.initW = 0;
        g.initH = 0;
      }
      WindowRegistry.finishGeometryOp(id, 'initial-main-resize-threw');
    }
  }

  /** Skip resizing an already full-screen / platform-maximized secondary main
    * window.  The page's XComponent onAreaChange will configure the Wayland
    * client to the actual content area (windowRect minus safe-area insets). */
  static skipInitialResize(id: number, why: string): void {
    WindowRegistry.finishGeometryOp(id, why);
  }

  /** WMS may clamp a hidden startup main window to a device minimum size
    * (e.g. 798x820 requested -> 808x873 on OpenHarmony 6.1 PC).  Re-read the
    * settled window rect shortly after resize; if it differs from the initial
    * target, accept that size for the stale-resize filter and forward it to
    * the Wayland host so the client can draw a matching first frame. */
  private static syncHiddenMainTarget(id: number, win: window.Window): void {
    const apply = (): void => {
      const g = WindowRegistry.startupGates.get(id);
      if (g === undefined || !g.hidden || g.kind !== 'main') return;
      try {
        const r = win.getWindowProperties().windowRect;
        if (r.width <= 0 || r.height <= 0) return;
        if (Math.abs(r.width - g.initW) <= 2 && Math.abs(r.height - g.initH) <= 2) return;
        g.initW = r.width;
        g.initH = r.height;
        hilog.info(DOMAIN, TAG,
                   'startup main size clamped id=%{public}d actual=%{public}dx%{public}d',
                   id, r.width, r.height);
        try {
          const d = display.getDefaultDisplaySync().densityPixels;
          wlhost.resizeWindow(id, r.width, r.height, d);
        } catch (_e) {}
      } catch (_e) {}
    };
    setTimeout(apply, 60);
    setTimeout(apply, 180);
  }

  private static parseBool(value: string, fallback: boolean): boolean {
    const v = value.trim().toLowerCase();
    if (v === '1' || v === 'true' || v === 'yes' || v === 'on') return true;
    if (v === '0' || v === 'false' || v === 'no' || v === 'off') return false;
    return fallback;
  }

  private static loadChromeConfig(context: common.UIAbilityContext): void {
    if (WindowRegistry.chromeConfigLoaded) return;
    WindowRegistry.chromeConfigLoaded = true;
    let text = '';
    const cfgPath = context.filesDir + '/lcl_wayland.ini';
    try {
      text = fs.readTextSync(cfgPath);
    } catch (_e) {
      // No file (or unreadable): built-in defaults stay in effect.
      return;
    }
    let section = '';
    const lines = text.split('\n');
    for (let i = 0; i < lines.length; ++i) {
      const line = lines[i].trim();
      if (line.length === 0) continue;
      if (line.charAt(0) === ';' || line.charAt(0) === '#') continue;
      if (line.charAt(0) === '[' && line.charAt(line.length - 1) === ']') {
        section = line.substring(1, line.length - 1).trim().toLowerCase();
        continue;
      }
      if (section !== 'ui') continue;
      const eq = line.indexOf('=');
      if (eq <= 0) continue;
      const key = line.substring(0, eq).trim().toLowerCase();
      const value = line.substring(eq + 1);
      if (key === 'window_shadow') {
        WindowRegistry.windowShadow = WindowRegistry.parseBool(value, WindowRegistry.windowShadow);
      } else if (key === 'popup_shadow') {
        WindowRegistry.popupShadow = WindowRegistry.parseBool(value, WindowRegistry.popupShadow);
      }
    }
    hilog.info(DOMAIN, TAG, 'chrome config window_shadow=%{public}s popup_shadow=%{public}s',
               WindowRegistry.windowShadow ? '1' : '0', WindowRegistry.popupShadow ? '1' : '0');
  }

  static mainShadowEnabled(): boolean {
    return WindowRegistry.windowShadow;
  }

  static popupShadowEnabled(): boolean {
    return WindowRegistry.popupShadow;
  }

  /** Record the last mouse press so an asynchronous xdg_toplevel.move
    event can start at the same screen point. */
  static noteMousePress(id: number, displayX: number, displayY: number,
                        density: number): void {
    if (id <= 0) return;
    // A new press supersedes any drag whose release was lost (for example
    // when the pointer left the window mid-drag).
    WindowRegistry.dragStates.delete(id);
    WindowRegistry.lastPress.set(id, {
      displayX: displayX,
      displayY: displayY,
      density: density > 0 ? density : 1,
      down: true
    });
  }

  /** Finish a CSD title-bar drag and clear the pressed state. */
  static endWindowDrag(id: number): void {
    const st = WindowRegistry.dragStates.get(id);
    if (st !== undefined) {
      // Apply the last pending target even if an earlier moveWindowToGlobal
      // call is still in flight; otherwise the window can stop at an
      // intermediate position when the pointer path overshoots.
      const x = st.pendingX;
      const y = st.pendingY;
      try {
        st.win.moveWindowToGlobal(x, y).catch(() => st.win.moveWindowTo(x, y));
      } catch (_e) {
        st.win.moveWindowTo(x, y).catch(() => {});
      }
      hilog.info(DOMAIN, TAG,
                 'title drag end id=%{public}d rect=%{public}d,%{public}d target=%{public}d,%{public}d',
                 id, st.startLeft, st.startTop, x, y);
    }
    WindowRegistry.dragStates.delete(id);
    const press = WindowRegistry.lastPress.get(id);
    if (press !== undefined) press.down = false;
  }

  /** Track the pointer while a title-bar drag is active. */
  static updateWindowDrag(id: number, displayX: number, displayY: number): void {
    const st = WindowRegistry.dragStates.get(id);
    if (st === undefined) return;
    const dx = Math.round((displayX - st.startX) * st.density);
    const dy = Math.round((displayY - st.startY) * st.density);
    st.pendingX = st.startLeft + dx;
    st.pendingY = st.startTop + dy;
    st.hasPending = true;
    if (!st.moving) {
      WindowRegistry.flushWindowDrag(st);
    }
  }

  private static flushWindowDrag(st: WindowDragState): void {
    if (!st.hasPending) {
      st.moving = false;
      return;
    }
    const x = st.pendingX;
    const y = st.pendingY;
    st.hasPending = false;
    st.moving = true;
    let moveTask: Promise<void>;
    try {
      moveTask = st.win.moveWindowToGlobal(x, y);
    } catch (_e) {
      moveTask = Promise.reject(_e);
    }
    moveTask.catch(() => {
      // Non-floating / older devices: moveWindowTo is relative to the
      // parent there, but it is still better than dropping the drag.
      return st.win.moveWindowTo(x, y);
    }).then(() => {
      if (WindowRegistry.dragStates.get(st.id) !== st) return;
      if (st.hasPending) {
        WindowRegistry.flushWindowDrag(st);
      } else {
        st.moving = false;
      }
    }).catch((err: Error) => {
      st.moving = false;
      hilog.error(DOMAIN, TAG, 'move window %{public}d failed: %{public}s',
                  st.id, err.message);
    });
  }

  private static getWindowById(id: number): Promise<window.Window | undefined> {
    const sub = WindowRegistry.subWindows.get(id);
    if (sub !== undefined) return Promise.resolve(sub);
    const host = WindowRegistry.hosts.get(id);
    if (host === undefined) return Promise.resolve(undefined);
    return host.stage.getMainWindow().then((w: window.Window) => w)
      .catch(() => undefined);
  }

  private static startWindowDrag(id: number): void {
    if (WindowRegistry.dragStates.has(id)) return;
    const press = WindowRegistry.lastPress.get(id);
    if (press === undefined || !press.down) {
      hilog.warn(DOMAIN, TAG, 'move event without active press id=%{public}d', id);
      return;
    }
    WindowRegistry.getWindowById(id).then((w: window.Window | undefined) => {
      if (w === undefined) return;
      const p = WindowRegistry.lastPress.get(id);
      if (p === undefined || !p.down) return;
      if (WindowRegistry.dragStates.has(id)) return;
      let rect: window.Rect;
      try {
        rect = w.getWindowProperties().windowRect;
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'get window rect %{public}d failed', id);
        return;
      }
      WindowRegistry.dragStates.set(id, {
        id: id,
        win: w,
        startLeft: rect.left,
        startTop: rect.top,
        startX: p.displayX,
        startY: p.displayY,
        density: p.density,
        moving: false,
        hasPending: false,
        pendingX: rect.left,
        pendingY: rect.top
      });
      hilog.info(DOMAIN, TAG, 'title drag start id=%{public}d rect=%{public}d,%{public}d press=%{public}s,%{public}s',
                 id, rect.left, rect.top, String(p.displayX), String(p.displayY));
    }).catch((e: Error) => {
      hilog.error(DOMAIN, TAG, 'title drag lookup %{public}d failed: %{public}s',
                  id, e.message);
    });
  }

  /** Apply/release OHOS application modality for a resizable ShowModal
    window. WindowStage.setWindowModal is the WMS-level modal mechanism;
    it blocks focus/stacking and absorbs input over the owner. Do NOT fall
    back to setWindowTouchable(false): a non-touchable window lets clicks
    pass through to whatever is behind it (e.g. the desktop file manager)
    instead of acting like a modal owner. */
  private static applyWindowModal(id: number, on: boolean): void {
    if (on) {
      WindowRegistry.modalWindows.add(id);
      WindowRegistry.pendingModal.add(id);
    } else {
      WindowRegistry.modalWindows.delete(id);
      WindowRegistry.pendingModal.delete(id);
    }
    const host = WindowRegistry.hosts.get(id);
    if (host !== undefined) {
      try {
        host.stage.setWindowModal(on).then(() => {
          WindowRegistry.pendingModal.delete(id);
          hilog.info(DOMAIN, TAG, 'window modal id=%{public}d on=%{public}s',
                     id, on ? '1' : '0');
        }).catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'setWindowModal id=%{public}d on=%{public}s failed: %{public}s',
                      id, on ? '1' : '0', err.message);
        });
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'setWindowModal threw id=%{public}d', id);
      }
    } else {
      // Floating resizable subwindows carry modality through the child-window
      // API instead of WindowStage.setWindowModal().
      const sub = WindowRegistry.subWindows.get(id);
      if (sub !== undefined && WindowRegistry.subFloating.has(id)) {
        try {
          const task: Promise<void> = on
            ? sub.setSubWindowModal(true, window.ModalityType.APPLICATION_MODALITY)
            : sub.setSubWindowModal(false);
          task.then(() => {
            WindowRegistry.pendingModal.delete(id);
            hilog.info(DOMAIN, TAG, 'sub window modal id=%{public}d on=%{public}s',
                       id, on ? '1' : '0');
          }).catch((err: Error) => {
            hilog.warn(DOMAIN, TAG,
                       'setSubWindowModal id=%{public}d on=%{public}s failed: %{public}s',
                       id, on ? '1' : '0', err.message);
          });
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'setSubWindowModal threw id=%{public}d on=%{public}s: %{public}s',
                     id, on ? '1' : '0', JSON.stringify(e));
        }
      }
    }
    hilog.info(DOMAIN, TAG, 'modal state id=%{public}d on=%{public}s active=%{public}d',
               id, on ? '1' : '0', WindowRegistry.modalWindows.size);
  }

  /** Set by WindowRegistry right before a page hosting this window loads.
    isMain marks a secondary main window started by createMain(). */
  static setPending(id: number, isMain: boolean = false): void {
    WindowRegistry.pendingWindowId = id;
    if (isMain) {
      WindowRegistry.pendingMainIds.add(id);
    }
  }

  /** WindowAbility.onCreate consumes this marker for a secondary main window.
    Returns false for externally supplied lclWindowId values. */
  static consumePendingMain(id: number): boolean {
    const known = WindowRegistry.pendingMainIds.has(id);
    WindowRegistry.pendingMainIds.delete(id);
    return known;
  }

  /** Taken once by pages/Window in aboutToAppear. */
  static consumePending(): number {
    const id = WindowRegistry.pendingWindowId;
    WindowRegistry.pendingWindowId = 0;
    return id;
  }

  /** Wayland window that should receive physical key events from the
    host XComponent.  Normally the main window (1); the innermost modal
    subwindow while a dialog is open. */
  static keyTarget(): number {
    const n = WindowRegistry.modalKeyStack.length;
    return n > 0 ? WindowRegistry.modalKeyStack[n - 1] : 1;
  }

  /** Topmost live subwindow (menu popup, dropdown, dialog) for Escape.
    Its ArkUI XComponent often does not own focus even though WMS focuses
    the window, so the host handler forwards Escape to its Wayland id. */
  static escapeTarget(): number {
    let last = 0;
    WindowRegistry.subWindows.forEach((_w: window.Window, id: number) => {
      last = id;
    });
    return last > 0 ? last : 1;
  }

  /** True when a subwindow's XComponent should request ArkUI key focus.
    Modal dialogs on soft-keyboard-only devices return false so the host
    keeps focus and the IME panel stays visible. */
  static isSubKeyFocusable(id: number): boolean {
    return WindowRegistry.subKeyFocusable.get(id) === true;
  }

  static isSubModal(id: number): boolean {
    return WindowRegistry.subModal.has(id);
  }

  static setPrimary(stage: window.WindowStage, context: common.UIAbilityContext): void {
    WindowRegistry.primaryStage = stage;
    WindowRegistry.primaryContext = context;
    WindowRegistry.hosts.set(1, { stage: stage, context: context });
    const gate = WindowRegistry.startupGates.get(1);
    if (gate !== undefined) {
      gate.stageRef = stage;
    }
    WindowRegistry.loadChromeConfig(context);
    const pendingPrimary = WindowRegistry.pendingResize.get(1);
    if (pendingPrimary !== undefined) {
      WindowRegistry.pendingResize.delete(1);
      WindowRegistry.applyHostResize(1, pendingPrimary.w, pendingPrimary.h);
    }
    hilog.info(DOMAIN, TAG, 'primary registered');
  }

  /** Device work area in screen px: the display available area.  Falls
    back to the full display when the device does not report one. */
  private static workArea(): window.Rect {
    const d = display.getDefaultDisplaySync();
    let w = d.availableWidth;
    let h = d.availableHeight;
    if (w <= 0) w = d.width;
    if (h <= 0) h = d.height;
    return { left: 0, top: 0, width: w, height: h };
  }

  private static ensureMetrics(id: number): WindowMetricsState {
    let m = WindowRegistry.winMetrics.get(id);
    if (m === undefined) {
      m = {
        gen: 0,
        winLeft: 0, winTop: 0, winWidth: 0, winHeight: 0,
        workLeft: 0, workTop: 0, workWidth: 0, workHeight: 0,
        areaLeft: 0, areaTop: 0, areaWidth: 0, areaHeight: 0,
        displayWidth: 0, displayHeight: 0, maximized: false,
        hasWin: false, hasArea: false,
        lastFollowLeft: 0, lastFollowTop: 0
      };
      WindowRegistry.winMetrics.set(id, m);
    }
    return m;
  }

  /** Store a new OHOS windowRect (px, screen-relative) and push the
    combined metrics when the XComponent rect is already known. */
  static updateWindowRect(id: number, left: number, top: number,
                          width: number, height: number): void {
    if (id <= 0 || width <= 0 || height <= 0) return;
    const m = WindowRegistry.ensureMetrics(id);
    m.winLeft = Math.round(left);
    m.winTop = Math.round(top);
    m.winWidth = Math.round(width);
    m.winHeight = Math.round(height);
    m.hasWin = true;
    const wa = WindowRegistry.workArea();
    m.workLeft = wa.left;
    m.workTop = wa.top;
    m.workWidth = wa.width;
    m.workHeight = wa.height;
    try {
      const d = display.getDefaultDisplaySync();
      m.displayWidth = Math.round(d.width);
      m.displayHeight = Math.round(d.height);
    } catch (_e) {
      m.displayWidth = wa.left + wa.width;
      m.displayHeight = wa.top + wa.height;
    }
    WindowRegistry.settleUntil.set(id, Date.now() + 180);
    WindowRegistry.pushWindowMetrics(id);
  }

  /** Resolve once the window has stopped changing its rect for a short
    quiet period (or immediately when it is already stable). */
  private static whenSettled(id: number, parent: window.Window): Promise<window.Window> {
    const until = WindowRegistry.settleUntil.get(id);
    const now = Date.now();
    if (until === undefined || until <= now) return Promise.resolve(parent);
    return new Promise<window.Window>((resolve) => {
      setTimeout(() => resolve(parent), until - now + 20);
    });
  }

  static captureWindowRect(id: number, win: window.Window, why: string): void {
    try {
      const r = win.getWindowProperties().windowRect;
      WindowRegistry.noteStartupHapRect(id, win, why);
      WindowRegistry.updateWindowRect(id, r.left, r.top, r.width, r.height);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'metrics id=%{public}d why=%{public}s failed: %{public}s',
        id, why, JSON.stringify(e));
    }
  }

  /** XComponent area in vp relative to its window; convert to px and
    combine with the latest windowRect.  Area.globalPosition is the
    authoritative content origin (drawableRect does not include the
    status-bar inset on a maximized window). */
  static reportXComponentArea(id: number, left: number, top: number,
                              width: number, height: number,
                              density: number): void {
    if (id <= 0 || width <= 0 || height <= 0) return;
    const m = WindowRegistry.ensureMetrics(id);
    m.areaLeft = Math.round(left * density);
    m.areaTop = Math.round(top * density);
    m.areaWidth = Math.round(width * density);
    m.areaHeight = Math.round(height * density);
    m.hasArea = true;
    const g = WindowRegistry.startupGates.get(id);
    if (g !== undefined && g.hidden) {
      if (g.expectedW !== m.areaWidth || g.expectedH !== m.areaHeight) {
        g.expectedW = m.areaWidth;
        g.expectedH = m.areaHeight;
        if (g.frameReady &&
            (Math.abs(g.frameW - g.expectedW) > 2 || Math.abs(g.frameH - g.expectedH) > 2)) {
          g.frameReady = false;
        }
      }
    }
    WindowRegistry.pushWindowMetrics(id);
  }

  private static pushWindowMetrics(id: number): void {
    const m = WindowRegistry.winMetrics.get(id);
    if (m === undefined || !m.hasWin || !m.hasArea) return;
    if (m.areaWidth <= 0 || m.areaHeight <= 0) return;
    m.gen++;
    try {
      wlhost.setWindowMetrics(id, m.gen,
        m.winLeft + m.areaLeft, m.winTop + m.areaTop, m.areaWidth, m.areaHeight,
        m.workLeft, m.workTop, m.workWidth, m.workHeight,
        m.winLeft, m.winTop, m.winWidth, m.winHeight,
        m.displayWidth, m.displayHeight, m.maximized ? 1 : 0);
    } catch (_e) {
      // Older host without the v2 entry: Pascal keeps the form-local path.
    }
    WindowRegistry.followModalDialogs(id);
  }

  /** Screen origin of a window's content area, or undefined while the
    host has not reported both halves yet. */
  static contentOriginFor(id: number): ContentOrigin | undefined {
    const m = WindowRegistry.winMetrics.get(id);
    if (m === undefined || !m.hasWin || !m.hasArea) return undefined;
    return { left: m.winLeft + m.areaLeft, top: m.winTop + m.areaTop };
  }

  /** Some OHOS builds place createSubWindowWithOptions relative to the
    parent even though the documented windowRect is screen pixels.  Once
    the child is laid out, compare and move it to the absolute target. */
  private static verifySubWindowPlacement(id: number, w: window.Window,
                                          left: number, top: number,
                                          retries: number): void {
    if (retries < 0) return;
    let r: window.Rect;
    try {
      r = w.getWindowProperties().windowRect;
    } catch (_e) {
      setTimeout(() => WindowRegistry.verifySubWindowPlacement(id, w, left, top, retries - 1), 60);
      return;
    }
    if (r.width <= 0 || r.height <= 0) {
      setTimeout(() => WindowRegistry.verifySubWindowPlacement(id, w, left, top, retries - 1), 60);
      return;
    }
    if (Math.abs(r.left - left) <= 2 && Math.abs(r.top - top) <= 2) return;
    hilog.info(DOMAIN, TAG,
      'subWindow place id=%{public}d got=%{public}d,%{public}d want=%{public}d,%{public}d',
      id, r.left, r.top, left, top);
    const density = display.getDefaultDisplaySync().densityPixels;
    try {
      w.moveWindowToGlobal(left, top).catch(() => {
        w.moveWindowTo(Math.round(left / density), Math.round(top / density))
          .catch(() => {});
      });
    } catch (_e) {
    }
  }

  /** Modal dialogs are separate OHOS windows.  Their client position is
    relative to the parent surface, so when the parent content origin
    moves they must move by the same delta. */
  private static followModalDialogs(hostId: number): void {
    const m = WindowRegistry.winMetrics.get(hostId);
    if (m === undefined || !m.hasWin || !m.hasArea) return;
    const originLeft = m.winLeft + m.areaLeft;
    const originTop = m.winTop + m.areaTop;
    if (m.lastFollowLeft === originLeft && m.lastFollowTop === originTop) return;
    m.lastFollowLeft = originLeft;
    m.lastFollowTop = originTop;
    const density = display.getDefaultDisplaySync().densityPixels;
    WindowRegistry.subWindows.forEach((w: window.Window, id: number) => {
      if (WindowRegistry.subHosts.get(id) !== hostId) return;
      if (!WindowRegistry.subModal.has(id)) return;
      const rel = WindowRegistry.subRels.get(id);
      if (rel === undefined) return;
      const left = originLeft + rel.x;
      const top = originTop + rel.y;
      try {
        const cur = w.getWindowProperties().windowRect;
        if (cur.left === left && cur.top === top) return;
      } catch (_e) {
      }
      try {
        w.moveWindowToGlobal(left, top).catch(() => {
          w.moveWindowTo(Math.round(left / density), Math.round(top / density))
            .catch(() => {});
        });
      } catch (_e) {
      }
    });
  }

  /** Close open menus / dropdowns / tooltips.  Called when their owner
    window moves, is restored or changes state: an xdg_popup cannot be
    moved after mapping, and its OHOS subwindow would be detached. */
  static dismissPopups(): void {
    if (WindowRegistry.popupWindows.size === 0) return;
    try {
      wlhost.dismissPopups();
    } catch (_e) {
    }
  }

  private static removeMetrics(id: number): void {
    WindowRegistry.winMetrics.delete(id);
    WindowRegistry.subRels.delete(id);
    WindowRegistry.popupWindows.delete(id);
  }

  private static flushPendingIme(id: number): void {
    const event = WindowRegistry.pendingIme.get(id);
    if (event === undefined) return;
    WindowRegistry.pendingIme.delete(id);
    hilog.info(DOMAIN, TAG, 'replay pending ime id=%{public}d', id);
    WindowRegistry.enableIme(event);
  }

  static register(id: number, stage: window.WindowStage, context: common.UIAbilityContext): void {
    WindowRegistry.hosts.set(id, { stage: stage, context: context });
    WindowRegistry.flushPendingIme(id);
    // The primary instance normally reads the ini first; this covers a
    // secondary main window launched without the primary (e.g. restore).
    WindowRegistry.loadChromeConfig(context);
    if (WindowRegistry.modalWindows.has(id) || WindowRegistry.pendingModal.has(id)) {
      WindowRegistry.applyWindowModal(id, true);
    }
    const pending = WindowRegistry.pendingResize.get(id);
    if (pending !== undefined) {
      WindowRegistry.pendingResize.delete(id);
      WindowRegistry.applyHostResize(id, pending.w, pending.h);
    }
    const gate = WindowRegistry.startupGates.get(id);
    if (gate !== undefined) {
      gate.stageRef = stage;
      if (gate.windowRef === undefined) {
        try {
          gate.windowRef = stage.getMainWindowSync();
        } catch (_e) {}
      }
    }
    hilog.info(DOMAIN, TAG, 'host registered id=%{public}d', id);
  }

  static unregister(id: number): void {
    WindowRegistry.hosts.delete(id);
    WindowRegistry.cleanupStartupGate(id);
    if (WindowRegistry.activeMainId === id) {
      WindowRegistry.activeMainId = 1;
    }
  }

  /** Track which main window most recently became active. */
  static noteActiveMain(id: number): void {
    if (id > 0) WindowRegistry.activeMainId = id;
  }

  /** Foreground ability context that should start the next secondary main
    * window.  Falls back to the primary context when the active host is gone. */
  private static activeMainContext(): common.UIAbilityContext | undefined {
    const active = WindowRegistry.hosts.get(WindowRegistry.activeMainId);
    if (active !== undefined) return active.context;
    const primaryHost = WindowRegistry.hosts.get(1);
    if (primaryHost !== undefined) return primaryHost.context;
    let fallback: common.UIAbilityContext | undefined = undefined;
    WindowRegistry.hosts.forEach((host: HostInfo, _id: number) => {
      if (fallback === undefined) fallback = host.context;
    });
    return fallback !== undefined ? fallback : WindowRegistry.primaryContext;
  }

  /** The primary EntryAbility was destroyed: forget its context/stage if it
    * is still current so a later shutdown()/createMain() cannot call into a
    * dead ability.  A newer primary that already called setPrimary() keeps
    * its own registration. */
  static clearPrimary(context: common.UIAbilityContext): void {
    if (WindowRegistry.primaryContext === context) {
      WindowRegistry.primaryContext = undefined;
      WindowRegistry.primaryStage = undefined;
    }
    const host = WindowRegistry.hosts.get(1);
    if (host !== undefined && host.context === context) {
      WindowRegistry.hosts.delete(1);
    }
    hilog.info(DOMAIN, TAG, 'primary cleared');
  }

  static onNativeEvent(json: string): void {
    let e: NativeWindowEvent;
    try {
      e = JSON.parse(json) as NativeWindowEvent;
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'bad window event %{public}s', json);
      return;
    }
    if (e.type === 'create') {
      hilog.info(DOMAIN, TAG, 'native create id=%{public}d kind=%{public}s', e.id, e.kind ?? '');
      if (e.kind === 'main') {
        // Only windows that offer a maximize button may become a separate
        // main window (and only when SECONDARY_WINDOW_USE_MAIN_ABILITY is on).
        // Windows without a maximize button always become floating subwindows
        // with enableDrag(true), regardless of the switch.
        const allowMaximize = e.maximize !== false;
        if (allowMaximize && SECONDARY_WINDOW_USE_MAIN_ABILITY) {
          WindowRegistry.createMain(e);
        } else {
          hilog.info(DOMAIN, TAG,
                     'secondary id=%{public}d as float sub maximize=%{public}s flag=%{public}s',
                     e.id, allowMaximize ? '1' : '0',
                     SECONDARY_WINDOW_USE_MAIN_ABILITY ? '1' : '0');
          WindowRegistry.createSub(e, true);
        }
      } else {
        WindowRegistry.createSub(e, false);
      }
    } else if (e.type === 'destroy') {
      hilog.info(DOMAIN, TAG, 'native destroy id=%{public}d', e.id);
      WindowRegistry.destroyWindow(e.id);
    } else if (e.type === 'exit') {
      hilog.info(DOMAIN, TAG, 'native exit: closing all windows');
      WindowRegistry.shutdown();
    } else if (e.type === 'maximize') {
      hilog.info(DOMAIN, TAG, 'native maximize id=%{public}d on=%{public}s',
                 e.id, e.on === true ? 'true' : 'false');
      WindowRegistry.setMaximized(e.id, e.on === true);
    } else if (e.type === 'decor') {
      hilog.info(DOMAIN, TAG, 'native decor id=%{public}d csd=%{public}s',
                 e.id, e.csd === true ? 'true' : 'false');
      WindowRegistry.applyDecor(e.id, e.csd === true);
    } else if (e.type === 'minimize') {
      hilog.info(DOMAIN, TAG, 'native minimize id=%{public}d', e.id);
      WindowRegistry.minimizeWindow(e.id);
    } else if (e.type === 'ime') {
      if (e.action === 'enable') {
        WindowRegistry.enableIme(e);
      } else if (e.action === 'disable') {
        ImeBridge.disable(e.id);
      }
    } else if (e.type === 'move') {
      WindowRegistry.startWindowDrag(e.id);
    } else if (e.type === 'move_abs') {
      const left = Math.round(e.x ?? 0);
      const top = Math.round(e.y ?? 0);
      WindowRegistry.moveAbsolute(e.id, left, top);
    } else if (e.type === 'modal') {
      hilog.info(DOMAIN, TAG, 'native modal id=%{public}d on=%{public}s',
                 e.id, e.on === true ? 'true' : 'false');
      WindowRegistry.applyWindowModal(e.id, e.on === true);
    } else if (e.type === 'resize') {
      WindowRegistry.applyHostResize(e.id, e.w ?? 0, e.h ?? 0);
    } else if (e.type === 'frameReady') {
      WindowRegistry.onFrameReady(e.id, e.w ?? 0, e.h ?? 0);
    } else if (e.type === 'configure') {
      // Reserved for layout/position sync.
    }
  }

  /** WindowChromeController forwards the WMS window state so host resize
    * requests can be ignored while a window is maximized or full-screen. */
  static noteWindowStatus(id: number, status: number): void {
    const on = status === window.WindowStatusType.MAXIMIZE ||
               status === window.WindowStatusType.FULL_SCREEN;
    if (on) {
      WindowRegistry.maximizedWindows.add(id);
    } else {
      WindowRegistry.maximizedWindows.delete(id);
    }
    const m = WindowRegistry.winMetrics.get(id);
    if (m !== undefined && m.maximized !== on) {
      m.maximized = on;
      WindowRegistry.pushWindowMetrics(id);
    }
  }

  /** Move a window to an absolute screen position using the SessionManager
    * API when present and falling back to the legacy Core API on devices
    * where moveWindowToGlobal is unsupported (e.g. OpenHarmony 6.1 PC). */
  private static moveWindowCompat(w: window.Window, left: number, top: number): Promise<void> {
    return new Promise<void>((resolve) => {
      let done = false;
      const finish = (): void => {
        if (!done) {
          done = true;
          resolve();
        }
      };
      const fallback = (): void => {
        WindowRegistry.moveWindowLegacy(w, left, top).then(() => finish());
      };
      try {
        w.moveWindowToGlobal(left, top).then(() => finish()).catch(() => fallback());
      } catch (_e) {
        fallback();
      }
    });
  }

  private static moveWindowLegacy(w: window.Window, left: number, top: number): Promise<void> {
    return new Promise<void>((resolve) => {
      try {
        w.moveWindowTo(left, top).then(() => resolve()).catch(() => resolve());
      } catch (_e) {
        resolve();
      }
    });
  }

  /** Legacy subwindow creation fallback for devices that do not support
    * createSubWindowWithOptions / SystemCapability.Window.SessionManager.
    * Applies size, position, decor and modality through Core-compatible
    * try-wrapped calls after creation. */
  private static configureLegacySubWindow(w: window.Window, modal: boolean,
                                          width: number, height: number,
                                          absLeft: number, absTop: number,
                                          initLeft: number, initTop: number): Promise<void> {
    try {
      w.setWindowDecorVisible(false);
    } catch (_e) {}
    try {
      w.setWindowTitleButtonVisible(false, false, false);
    } catch (_e) {}
    if (modal) {
      try {
        w.setSubWindowModal(true).then(() => {
          hilog.info(DOMAIN, TAG, 'legacy subwindow modal enabled');
        }).catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'legacy setSubWindowModal failed: %{public}s',
                     err.message);
        });
      } catch (_e) {
        hilog.warn(DOMAIN, TAG, 'legacy setSubWindowModal unavailable');
      }
    }
    const resizeTask: Promise<void> = new Promise<void>((resolve) => {
      try {
        w.resize(width, height).then(() => resolve()).catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'legacy subwindow resize failed: %{public}s', err.message);
          resolve();
        });
      } catch (_e) {
        resolve();
      }
    });
    const moveTask: Promise<void> = new Promise<void>((resolve) => {
      WindowRegistry.moveWindowCompat(w, absLeft, absTop).then(() => {
        let needRelative = false;
        try {
          const r = w.getWindowProperties().windowRect;
          if (Math.abs(r.left - absLeft) > 2 || Math.abs(r.top - absTop) > 2) {
            needRelative = true;
          }
        } catch (_e) {}
        if (!needRelative || (initLeft === absLeft && initTop === absTop)) {
          resolve();
          return;
        }
        WindowRegistry.moveWindowLegacy(w, initLeft, initTop).then(() => resolve());
      });
    });
    return Promise.all([resizeTask, moveTask]).then(() => {});
  }

  private static createLegacySubWindow(stage: window.WindowStage, name: string,
                                       modal: boolean, width: number, height: number,
                                       absLeft: number, absTop: number,
                                       initLeft: number, initTop: number): Promise<window.Window> {
    return new Promise<window.Window>((resolve, reject) => {
      try {
        stage.createSubWindow(name).then((w: window.Window) => {
          WindowRegistry.configureLegacySubWindow(
            w, modal, width, height, absLeft, absTop, initLeft, initTop)
            .then(() => resolve(w));
        }).catch((err: Error) => {
          reject(err);
        });
      } catch (e) {
        reject(new Error('createSubWindow threw'));
      }
    });
  }

  private static createSubWindowCompat(stage: window.WindowStage, name: string,
                                       options: window.SubWindowOptions,
                                       modal: boolean, width: number, height: number,
                                       absLeft: number, absTop: number,
                                       initLeft: number, initTop: number): Promise<window.Window> {
    const legacy = (): Promise<window.Window> => {
      return WindowRegistry.createLegacySubWindow(
        stage, name, modal, width, height, absLeft, absTop, initLeft, initTop);
    };
    let optsTask: Promise<window.Window> | undefined = undefined;
    try {
      optsTask = stage.createSubWindowWithOptions(name, options);
    } catch (e) {
      hilog.warn(DOMAIN, TAG,
                 'createSubWindowWithOptions %{public}s threw, using legacy createSubWindow',
                 name);
      optsTask = undefined;
    }
    if (optsTask === undefined) return legacy();
    return optsTask.catch((err: Error) => {
      hilog.warn(DOMAIN, TAG,
                 'createSubWindowWithOptions %{public}s failed (%{public}s), using legacy createSubWindow',
                 name, err.message);
      return legacy();
    });
  }

  /** Explicit LCL SetBounds position request from the Pascal widgetset.
    * Coordinates are physical screen pixels in the content-origin space
    * used by ClientToScreen. */
  private static moveAbsolute(id: number, left: number, top: number): Promise<void> {
    if (id <= 0) return Promise.resolve();
    const keepGate = WindowRegistry.startupGates.get(id);
    if (keepGate !== undefined && keepGate.kind === 'main' && keepGate.hidden &&
        WindowRegistry.keepHapRectFor(id, keepGate)) {
      WindowRegistry.lockHapRect(id, keepGate, 'pascal-move');
      hilog.info(DOMAIN, TAG,
                 'startup keep hap rect ignore move id=%{public}d want=%{public}d,%{public}d hap=%{public}d,%{public}d',
                 id, left, top, keepGate.hapLeft, keepGate.hapTop);
      WindowRegistry.markGeometryApplied(id, 'keep-hap-move');
      WindowRegistry.fitPrimaryToHapRect(id, keepGate);
      return Promise.resolve();
    }
    if (WindowRegistry.maximizedWindows.has(id)) {
      hilog.info(DOMAIN, TAG, 'skip host move id=%{public}d while maximized', id);
      WindowRegistry.markGeometryApplied(id, 'move-skipped-maximized');
      return Promise.resolve();
    }
    const sub = WindowRegistry.subWindows.get(id);
    if (sub !== undefined) {
      const ownerId = WindowRegistry.subHosts.get(id);
      const om = ownerId !== undefined
        ? WindowRegistry.winMetrics.get(ownerId) : undefined;
      if (om !== undefined && om.hasWin && om.hasArea) {
        const oldRel = WindowRegistry.subRels.get(id);
        WindowRegistry.subRels.set(id, {
          x: left - (om.winLeft + om.areaLeft),
          y: top - (om.winTop + om.areaTop),
          width: oldRel !== undefined ? oldRel.width : 0,
          height: oldRel !== undefined ? oldRel.height : 0
        });
      }
      const old = WindowRegistry.subOrigins.get(id);
      if (old !== undefined) {
        WindowRegistry.subOrigins.set(id, {
          left: left, top: top, width: old.width, height: old.height
        });
      }
      WindowRegistry.beginGeometryOp(id, false);
      return WindowRegistry.moveWindowCompat(sub, left, top).then(() => {
        WindowRegistry.finishGeometryOp(id, 'sub-move');
      });
    }
    const host = WindowRegistry.hosts.get(id);
    if (host === undefined) return Promise.resolve();
    WindowRegistry.beginGeometryOp(id, false);
    return host.stage.getMainWindow().then((w: window.Window) => {
      return WindowRegistry.moveWindowCompat(w, left, top);
    }).then(() => {
      WindowRegistry.finishGeometryOp(id, 'main-move');
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'move abs main %{public}d failed %{public}s',
                  id, err.message);
      WindowRegistry.finishGeometryOp(id, 'main-move-failed');
    });
  }

  private static applyHostResize(id: number, pxW: number, pxH: number): void {
    if (id <= 0 || pxW <= 0 || pxH <= 0) return;
    const keepGate = WindowRegistry.startupGates.get(id);
    if (keepGate !== undefined && keepGate.kind === 'main' && keepGate.hidden &&
        WindowRegistry.keepHapRectFor(id, keepGate)) {
      WindowRegistry.lockHapRect(id, keepGate, 'pascal-resize');
      hilog.info(DOMAIN, TAG,
                 'startup keep hap rect ignore resize id=%{public}d want=%{public}dx%{public}d hap=%{public}dx%{public}d',
                 id, pxW, pxH, keepGate.hapW, keepGate.hapH);
      WindowRegistry.markGeometryApplied(id, 'keep-hap-resize');
      WindowRegistry.fitPrimaryToHapRect(id, keepGate);
      return;
    }
    const sub = WindowRegistry.subWindows.get(id);
    if (sub !== undefined) {
      const subGate = WindowRegistry.startupGates.get(id);
      if (subGate !== undefined && subGate.hidden && subGate.frameReady &&
          Math.abs(pxW - subGate.frameW) <= 2 && Math.abs(pxH - subGate.frameH) <= 2) {
        // Pascal's SetBounds can differ from the just-presented frame by 1-2px
        // due to rounding.  The frame is already accepted by the gate, so do not
        // resize/clear frameReady and force a second frame that never comes.
        hilog.info(DOMAIN, TAG,
                   'startup skip sub resize jitter id=%{public}d req=%{public}dx%{public}d frame=%{public}dx%{public}d',
                   id, pxW, pxH, subGate.frameW, subGate.frameH);
        WindowRegistry.markGeometryApplied(id, 'sub-resize-jitter');
        return;
      }
      hilog.info(DOMAIN, TAG, 'host resize sub id=%{public}d %{public}dx%{public}d px',
                 id, pxW, pxH);
      WindowRegistry.beginGeometryOp(id, true);
      sub.resize(pxW, pxH).then(() => {
        WindowRegistry.finishGeometryOp(id, 'sub-resize');
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'sub resize %{public}d failed: %{public}s', id, err.message);
        WindowRegistry.finishGeometryOp(id, 'sub-resize-failed');
      });
      return;
    }
    const host = WindowRegistry.hosts.get(id);
    if (host === undefined) {
      WindowRegistry.pendingResize.set(id, { w: pxW, h: pxH });
      hilog.info(DOMAIN, TAG, 'pending host resize id=%{public}d %{public}dx%{public}d px',
                 id, pxW, pxH);
      return;
    }
    if (WindowRegistry.maximizedWindows.has(id)) {
      hilog.info(DOMAIN, TAG, 'skip host resize id=%{public}d while maximized', id);
      WindowRegistry.markGeometryApplied(id, 'resize-skipped-maximized');
      return;
    }
    WindowRegistry.beginGeometryOp(id, true);
    host.stage.getMainWindow().then((win: window.Window) => {
      hilog.info(DOMAIN, TAG, 'host resize id=%{public}d %{public}dx%{public}d px',
                 id, pxW, pxH);
      return win.resize(pxW, pxH).then(() => {
        // The LFM logical size can be taller than the arm64 work area at
        // its old freeform position.  Fit the window into the *work area*
        // (status bar and dock excluded), then clamp the top-left; do not
        // recenter a window that already fits.  Chain the optional second
        // resize and final move so the startup gate knows when geometry is
        // truly settled.
        let chain: Promise<void> = Promise.resolve();
        try {
          const wa = WindowRegistry.workArea();
          const fitW = Math.min(pxW, wa.width);
          const fitH = Math.min(pxH, wa.height);
          if (fitW !== pxW || fitH !== pxH) {
            chain = chain.then(() => win.resize(fitW, fitH)).catch((err: Error) => {
              hilog.error(DOMAIN, TAG, 'work-area resize %{public}d failed: %{public}s',
                          id, err.message);
            });
          }
          chain = chain.then(() => {
            try {
              const r = win.getWindowProperties().windowRect;
              let left = r.left;
              let top = r.top;
              if (left < wa.left) left = wa.left;
              if (top < wa.top) top = wa.top;
              if (left + fitW > wa.left + wa.width) {
                left = Math.max(wa.left, wa.left + wa.width - fitW);
              }
              if (top + fitH > wa.top + wa.height) {
                top = Math.max(wa.top, wa.top + wa.height - fitH);
              }
              if (left !== r.left || top !== r.top) {
                return WindowRegistry.moveWindowCompat(win, left, top);
              }
            } catch (_e) {}
            return Promise.resolve();
          });
        } catch (_e) {}
        return chain;
      }).then(() => {
        WindowRegistry.syncHiddenMainTarget(id, win);
      });
    }).then(() => {
      WindowRegistry.finishGeometryOp(id, 'host-resize');
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'host resize %{public}d failed %{public}s', id, err.message);
      WindowRegistry.finishGeometryOp(id, 'host-resize-failed');
    });
  }

  private static createMain(e: NativeWindowEvent): void {
    const ctx = WindowRegistry.activeMainContext();
    if (!ctx) {
      hilog.error(DOMAIN, TAG, 'no active ability context for main window %{public}d', e.id);
      return;
    }
    // Start WindowAbility in *this* application.  The bundle name must come
    // from the live ability context, not a hard-coded template id: the host
    // code is shared by several projects (template, LCLWaylandApp, ...), and
    // a cross-bundle start of the non-exported WindowAbility is rejected by
    // the system ("Cannot start an invisible component"), leaving modal LCL
    // dialogs waiting forever for a secondary window that never attaches.
    const bundleName = ctx.abilityInfo.bundleName;
    const moduleName = ctx.abilityInfo.moduleName;
    const want: Want = {
      bundleName: bundleName.length > 0 ? bundleName : 'com.axcom.fpgui.LCLWaylandTemplate',
      moduleName: moduleName.length > 0 ? moduleName : 'entry',
      abilityName: 'WindowAbility',
      parameters: {
        lclWindowId: e.id,
        lclTitle: e.title ?? '',
        lclWidth: e.w ?? 800,
        lclHeight: e.h ?? 600,
        lclCsd: e.csd === true
      }
    };
    WindowRegistry.setPending(e.id, true);
    ctx.startAbility(want).then(() => {
      hilog.info(DOMAIN, TAG, 'started main window %{public}d in %{public}s/%{public}s', e.id, want.bundleName, want.moduleName);
    }).catch((err: Error) => {
      WindowRegistry.pendingMainIds.delete(e.id);
      hilog.error(DOMAIN, TAG, 'startAbility for %{public}d (%{public}s) failed: %{public}s', e.id, want.bundleName, err.message);
    });
  }

  /** Walk up subwindow owners until a registered WindowStage (a main
    window) is found; falls back to the id itself. */
  private static mainHostId(id: number): number {
    let cur = id;
    let guard = 0;
    while (!WindowRegistry.hosts.has(cur) && guard++ < 16) {
      const up = WindowRegistry.subHosts.get(cur);
      if (up === undefined || up === cur) break;
      cur = up;
    }
    return cur;
  }

  private static createSub(e: NativeWindowEvent, floating: boolean = false): void {
    const ownerId = e.parent !== undefined && e.parent > 0 ? e.parent : 1;
    const hostId = WindowRegistry.mainHostId(ownerId);
    const host = WindowRegistry.hosts.get(hostId) ?? WindowRegistry.hosts.get(1);
    if (!host) {
      hilog.error(DOMAIN, TAG, 'no host for sub window %{public}d parent=%{public}d', e.id, ownerId);
      return;
    }
    const density = display.getDefaultDisplaySync().densityPixels;
    const relLeft = Math.max(0, Math.round((e.x ?? 0) * density));
    const relTop = Math.max(0, Math.round((e.y ?? 0) * density));
    const width = Math.max(1, Math.round((e.w ?? 200) * density));
    const height = Math.max(1, Math.round((e.h ?? 100) * density));
    const ownerSub = WindowRegistry.subWindows.get(ownerId);
    const parentPromise: Promise<window.Window> = ownerSub !== undefined
      ? Promise.resolve(ownerSub)
      : host.stage.getMainWindow();
    parentPromise.then((parent: window.Window) => WindowRegistry.whenSettled(ownerId, parent))
      .then((parent: window.Window) => {
      // e.x/e.y are relative to the parent's *content* surface.  The
      // XComponent inset (Area.globalPosition) converts them to the
      // parent window rect; their sum is the target screen position of
      // the child's content box.
      const prect = parent.getWindowProperties().windowRect;
      let insetLeft = 0;
      let insetTop = 0;
      const parentMetrics = WindowRegistry.winMetrics.get(ownerId);
      if (parentMetrics !== undefined && parentMetrics.hasArea) {
        insetLeft = parentMetrics.areaLeft;
        insetTop = parentMetrics.areaTop;
      }
      // Desired screen position of the new content box.  Windowed arm64
      // (CSD, no system decor inset) treats SubWindowOptions.windowRect as
      // a global rect; a decorated parent (x86 floating, areaTop > 0)
      // treats it relative to the parent window.  Pass the matching value
      // so the first visible frame is already at the target; the
      // pre-show move and post-show check remain as safety nets.
      let absLeft = prect.left + insetLeft + relLeft;
      let absTop = prect.top + insetTop + relTop;
      // A pre-map SetBounds target from the compositor is already in
      // physical screen pixels; use it directly so the dialog is created
      // at its LCL position instead of the owner-centered guess.
      const hasAbs = e.absx !== undefined && e.absy !== undefined;
      if (hasAbs) {
        absLeft = Math.round(e.absx as number);
        absTop = Math.round(e.absy as number);
      }
      const childRelLeft = absLeft - (prect.left + insetLeft);
      const childRelTop = absTop - (prect.top + insetTop);
      const useGlobalRect = insetLeft === 0 && insetTop === 0;
      let hostLeft = prect.left;
      let hostTop = prect.top;
      if (ownerId !== hostId) {
        const hostMetrics = WindowRegistry.winMetrics.get(hostId);
        if (hostMetrics !== undefined && hostMetrics.hasWin) {
          hostLeft = hostMetrics.winLeft;
          hostTop = hostMetrics.winTop;
        }
      }
      const initLeft = useGlobalRect ? absLeft : absLeft - hostLeft;
      const initTop = useGlobalRect ? absTop : absTop - hostTop;
      WindowRegistry.subOrigins.set(e.id, {
        left: absLeft,
        top: absTop,
        width: width,
        height: height
      });
      WindowRegistry.subRels.set(e.id, {
        x: childRelLeft, y: childRelTop, width: width, height: height
      });
      WindowRegistry.updateWindowRect(e.id, absLeft, absTop, width, height);
      if (e.popup === true) WindowRegistry.popupWindows.add(e.id);
      hilog.info(DOMAIN, TAG,
        'createSub id=%{public}d parent=%{public}d popup=%{public}s floating=%{public}s rel=%{public}d,%{public}d init=%{public}d,%{public}d abs=%{public}d,%{public}d %{public}dx%{public}d',
        e.id, ownerId, e.popup === true ? '1' : '0', floating ? '1' : '0',
        relLeft, relTop, initLeft, initTop, absLeft, absTop, width, height);
      const options: SubWindowOptionsCompat = {
        title: floating ? (e.title ?? '') : '',
        decorEnabled: false,
        isModal: e.modal === true,
        outlineEnabled: false,
        windowRect: {
          left: initLeft,
          top: initTop,
          width: width,
          height: height
        }
      };
      const allowMaximize = e.maximize !== false;
      if (floating) {
        // Resizable secondary windows are hosted as plain undecorated child
        // windows: edge drag scaling comes from enableDrag(true) (called
        // after showWindow) rather than the system title bar.  Maximize is
        // opt-in per SubWindowOptions and only when the Pascal form offers a
        // maximize button; system title buttons require
        // zLevelAboveParentLoosened on API 26+ (guarded by try/catch in
        // applyDecor).  Keep ShowModal application-wide like the former
        // multiton main window.
        options.maximizeSupported = allowMaximize;
        options.zLevelAboveParentLoosened = true;
        if (e.modal === true) {
          options.modalityType = window.ModalityType.APPLICATION_MODALITY;
        }
      }
      WindowRegistry.createSubWindowCompat(
        host.stage, `lcl_sub_${e.id}`, options, e.modal === true,
        width, height, absLeft, absTop, initLeft, initTop).then((w: window.Window) => {
        WindowRegistry.subWindows.set(e.id, w);
        WindowRegistry.subHosts.set(e.id, ownerId);
        if (floating) {
          WindowRegistry.subFloating.add(e.id);
          WindowRegistry.subAllowMaximize.set(e.id, allowMaximize);
        }
        // The subwindow is created hidden; keep it hidden until both its
        // geometry is settled and a matching real first frame was presented.
        WindowRegistry.beginSubStartupHidden(e.id, w, e.popup === true || hasAbs);
        WindowRegistry.captureWindowRect(e.id, w, 'subCreated');
        if (floating) {
          // Decor events are stored while the gate is hidden; finishReveal()
          // applies the policy once the window is shown.
          WindowRegistry.applyDecor(e.id, WindowRegistry.decorFor(e.id, e.csd === true));
        }
        try {
          w.on('windowRectChange', (change: window.RectChangeOptions) => {
            const r = change.rect;
            WindowRegistry.updateWindowRect(e.id, r.left, r.top, r.width, r.height);
            if (floating) WindowRegistry.dismissPopups();
          });
        } catch (_e) {
        }
        try {
          w.on('windowSizeChange', () => {
            WindowRegistry.captureWindowRect(e.id, w, 'subSize');
          });
        } catch (_e) {
        }
        if (floating) {
          try {
            const st = w.getWindowStatus();
            WindowRegistry.noteWindowStatus(e.id, st as number);
          } catch (_e) {}
          try {
            w.on('windowStatusChange', (status: window.WindowStatusType) => {
              WindowRegistry.noteWindowStatus(e.id, status as number);
              WindowRegistry.captureWindowRect(e.id, w, 'subStatusChange');
              WindowRegistry.dismissPopups();
            });
          } catch (_e) {}
        }
        if (e.modal === true) {
          WindowRegistry.subModal.add(e.id);
          WindowRegistry.pendingModal.delete(e.id);
        } else if (WindowRegistry.pendingModal.has(e.id)) {
          WindowRegistry.applyWindowModal(e.id, true);
        }
        // On a soft-keyboard-only device every child (menus, dropdowns and
        // dialogs) stays non-focusable so the host keeps WMS focus.  Menu
        // switching then never races a focus transfer between two child
        // windows; Escape is routed to the topmost child explicitly.
        const keyFocusable = hasPhysicalKeyboard();
        WindowRegistry.subKeyFocusable.set(e.id, keyFocusable);
        if (!keyFocusable) {
          try {
            w.setWindowFocusable(false);
          } catch (_e) {
            // API unavailable on older devices.
          }
          if (e.modal === true) WindowRegistry.modalKeyStack.push(e.id);
        }
        WindowRegistry.flushPendingIme(e.id);
        WindowRegistry.setPending(e.id);
        const pendingSub = WindowRegistry.pendingResize.get(e.id);
        if (pendingSub !== undefined) {
          WindowRegistry.pendingResize.delete(e.id);
          WindowRegistry.applyHostResize(e.id, pendingSub.w, pendingSub.h);
        }
        AppStorage.setOrCreate<number>('lclPendingWindowId', e.id);
        AppStorage.setOrCreate<number>('lclPendingDensity', density);
        // Popup content reaches the surface edge; the OHOS subwindow shadow
        // provides the soft halo. popup_shadow=0 removes it.
        if (!WindowRegistry.popupShadowEnabled()) {
          try {
            w.setWindowShadowRadius(0);
          } catch (_e) {
            // API unavailable on older devices.
          }
        }
        try {
          w.setWindowBackgroundColor('#00000000');
        } catch (_e) {
          // Older devices may not support setting the background color.
        }
        // A subwindow (Find/Replace/Progress dialogs) has its own system X.
        // Unlike a secondary main window it has no WindowStage, so
        // WindowAbility.onWindowStageDestroy never fires for it.  Bridge the
        // OHOS destroy back to the LCL toplevel so the Pascal form can run
        // its normal Close (and our hide path can drop the stale window).
        // Older devices may not support the 'windowEvent' subscription or
        // WindowEventType enum: guard both with try/catch and a numeric id.
        const destroyedEvent = 7;
        try {
          w.on('windowEvent', (event: window.WindowEventType) => {
            if ((event as number) !== destroyedEvent) return;
            const parentId = WindowRegistry.subHosts.get(e.id) ?? 1;
          const wasModal = WindowRegistry.subModal.has(e.id);
          const wasFloating = WindowRegistry.subFloating.has(e.id);
          const stillManaged = WindowRegistry.subWindows.get(e.id) === w;
          WindowRegistry.subWindows.delete(e.id);
          WindowRegistry.subHosts.delete(e.id);
          WindowRegistry.subOrigins.delete(e.id);
          WindowRegistry.subKeyFocusable.delete(e.id);
          WindowRegistry.subModal.delete(e.id);
          WindowRegistry.subFloating.delete(e.id);
          WindowRegistry.subDragArmed.delete(e.id);
          WindowRegistry.subAllowMaximize.delete(e.id);
          WindowRegistry.pendingIme.delete(e.id);
          WindowRegistry.removeMetrics(e.id);
          WindowRegistry.cleanupStartupGate(e.id);
          WindowRegistry.modalKeyStack =
            WindowRegistry.modalKeyStack.filter((v: number) => v !== e.id);
          // Only a modal dialog needs its host focus restored.  Doing this
          // for menu popups races the next popup's creation and can kill
          // the Wayland connection (File -> Edit/View).
          if (wasModal) {
            clearModifiersNow('dialog-destroy');
            try {
              wlhost.focusWindow(parentId);
            } catch (_e) {}
          }
          if (!stillManaged || WindowRegistry.closingSubWindows.has(e.id)) return;
          if (!wasModal && !wasFloating) return;  // menu/popup: the client already got popup_done
          hilog.info(DOMAIN, TAG, 'dialog/floating sub destroyed by system id=%{public}d', e.id);
          try {
            wlhost.closeWindow(e.id);
          } catch (err) {
            hilog.error(DOMAIN, TAG, 'closeWindow dialog %{public}d failed %{public}s',
                        e.id, JSON.stringify(err));
          }
          });
        } catch (_e) {
          hilog.warn(DOMAIN, TAG, 'subwindow windowEvent subscribe unavailable id=%{public}d', e.id);
        }
        const cornerRadiusTask: Promise<void> = (async () => {
          try {
            if (typeof w.setWindowCornerRadius === 'function') {
              await w.setWindowCornerRadius(0); // 弹窗wayland下为直角
            }
          } catch (_e) {
          }
        })();
        try {
          w.setUIContent('pages/Window', (err: BusinessError) => {
            if (err.code) {
              hilog.error(DOMAIN, TAG, 'setUIContent sub %{public}d failed %{public}s',
                          e.id, JSON.stringify(err));
              WindowRegistry.revealStartupError(e.id, 'sub-content-failed');
              return;
            }
            // The page has loaded.  Show the subwindow immediately (while
            // page root is transparent/offscreen) so its XComponent SURFACE
            // is created; the gate does the real reveal only after a
            // matching real first frame is presented.
            WindowRegistry.prewarmSubWindow(e.id, w);
            WindowRegistry.noteSubContentReady(e.id);
            // Safety net only; on the matching mode this is a no-op.  Resolve
            // the target at fire time because move_abs may have arrived since.
            setTimeout(() => {
              const o = WindowRegistry.subOrigins.get(e.id);
              WindowRegistry.verifySubWindowPlacement(e.id, w,
                o !== undefined ? o.left : absLeft,
                o !== undefined ? o.top : absTop, 10);
            }, 40);
          });
        } catch (_e) {
          hilog.error(DOMAIN, TAG, 'setUIContent sub %{public}d threw', e.id);
          WindowRegistry.revealStartupError(e.id, 'sub-content-threw');
        }
      }).catch((err: Error) => {
        WindowRegistry.subFloating.delete(e.id);
        WindowRegistry.subDragArmed.delete(e.id);
        WindowRegistry.subAllowMaximize.delete(e.id);
        hilog.error(DOMAIN, TAG, 'createSubWindow %{public}d failed %{public}s', e.id, err.message);
      });
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'getMainWindow parent %{public}d failed %{public}s', ownerId, err.message);
    });
  }

  private static enableIme(e: NativeWindowEvent): void {
    const density = display.getDefaultDisplaySync().densityPixels;
    const sub = WindowRegistry.subWindows.get(e.id);
    if (sub !== undefined) {
      // A subwindow is not a valid IME host on OHOS; attaching to its
      // window id can leave the input-method service waiting and freeze
      // the first key for tens of seconds.  Attach to the owning main
      // window and use the subwindow rect only as the caret origin.
      const parentId = WindowRegistry.subHosts.get(e.id) ?? 1;
      const hostId = WindowRegistry.mainHostId(parentId);
      const host = WindowRegistry.hosts.get(hostId) ?? WindowRegistry.hosts.get(1);
      if (host === undefined) {
        WindowRegistry.pendingIme.set(e.id, e);
        hilog.info(DOMAIN, TAG, 'pending sub ime id=%{public}d parent=%{public}d',
                   e.id, parentId);
        return;
      }
      let rect: window.Rect = { left: 0, top: 0, width: 0, height: 0 };
      try {
        rect = sub.getWindowProperties().windowRect;
      } catch (err) {
        hilog.error(DOMAIN, TAG, 'sub ime rect id=%{public}d failed: %{public}s',
                    e.id, JSON.stringify(err));
        return;
      }
      if (rect.left === 0 && rect.top === 0) {
        const saved = WindowRegistry.subOrigins.get(e.id);
        if (saved !== undefined) rect = saved;
      }
      host.stage.getMainWindow().then((main: window.Window) => {
        ImeBridge.enable(e.id, main, density, e.purpose ?? 0, e.hint ?? 0,
                         e.x ?? 0, e.y ?? 0, e.w ?? 0, e.h ?? 0,
                         rect.left, rect.top);
        hilog.info(DOMAIN, TAG,
                   'sub ime id=%{public}d host=%{public}d origin=%{public}d,%{public}d',
                   e.id, hostId, rect.left, rect.top);
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'ime getMainWindow for sub %{public}d failed: %{public}s',
                    e.id, err.message);
      });
      return;
    }
    const host = WindowRegistry.hosts.get(e.id);
    if (host === undefined) {
      WindowRegistry.pendingIme.set(e.id, e);
      hilog.info(DOMAIN, TAG, 'pending ime id=%{public}d', e.id);
      return;
    }
    host.stage.getMainWindow().then((win: window.Window) => {
      ImeBridge.enable(e.id, win, density, e.purpose ?? 0, e.hint ?? 0,
                       e.x ?? 0, e.y ?? 0, e.w ?? 0, e.h ?? 0);
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'ime getMainWindow %{public}d failed: %{public}s',
                  e.id, err.message);
    });
  }

  private static setMaximized(id: number, on: boolean): void {
    const sub = WindowRegistry.subWindows.get(id);
    if (sub !== undefined) {
      if (!WindowRegistry.subFloating.has(id) ||
          WindowRegistry.subAllowMaximize.get(id) === false) {
        hilog.info(DOMAIN, TAG,
                   'maximize ignored for fixed/popup/no-max sub id=%{public}d', id);
        return;
      }
      if (on) {
        sub.maximize().catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'maximize sub %{public}d failed: %{public}s', id, err.message);
        });
      } else {
        if (!WindowRegistry.maximizedWindows.has(id)) {
          hilog.info(DOMAIN, TAG, 'recover sub %{public}d skipped: not maximized', id);
          return;
        }
        sub.recover().catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'recover sub %{public}d failed: %{public}s', id, err.message);
        });
      }
      return;
    }
    const host = WindowRegistry.hosts.get(id);
    if (!host) {
      hilog.error(DOMAIN, TAG, 'no host for maximize id=%{public}d', id);
      return;
    }
    // A self-drawn (bsNone) window must not let the system title bar / dock
    // slide in over it after maximize; a normal window keeps the default
    // presentation so its system buttons behave as before.
    const csd = WindowRegistry.decorStates.get(id) === true;
    host.stage.getMainWindow().then((w: window.Window) => {
      if (on) {
        const task: Promise<void> = csd
          ? w.maximize(window.MaximizePresentation.ENTER_IMMERSIVE_DISABLE_TITLE_AND_DOCK_HOVER)
          : w.maximize();
        task.catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'maximize %{public}d failed: %{public}s', id, err.message);
        });
      } else {
        // LCL reports unset_maximized once at startup even for a floating
        // window; OHOS rejects recover() in that state ("Repeated operation"),
        // so skip it unless the WMS actually reported a maximized window.
        if (!WindowRegistry.maximizedWindows.has(id)) {
          hilog.info(DOMAIN, TAG, 'recover %{public}d skipped: not maximized', id);
          return;
        }
        w.recover().catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'recover %{public}d failed: %{public}s', id, err.message);
        });
      }
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'getMainWindow for maximize %{public}d failed: %{public}s',
                  id, err.message);
    });
  }

  /** Decor policy last reported for this window, preferring a native report
    * that arrived before the WindowStage registered over the launch default. */
  static decorFor(id: number, fallback: boolean): boolean {
    const pending = WindowRegistry.pendingDecor.get(id);
    if (pending !== undefined) return pending;
    const known = WindowRegistry.decorStates.get(id);
    if (known !== undefined) return known;
    return fallback;
  }

  /** Applies the per-window decoration policy.  The OHOS title bar is always
    * hidden; the system buttons (maximize/minimize/close) are hidden only for
    * BorderStyle = bsNone, where the application paints its own title bar. */
  static applyDecor(id: number, csd: boolean): void {
    const wasCsd = WindowRegistry.decorStates.get(id) === true;
    WindowRegistry.decorStates.set(id, csd);
    WindowRegistry.pendingDecor.delete(id);
    const host = WindowRegistry.hosts.get(id);
    const sub = WindowRegistry.subWindows.get(id);
    if (host === undefined && !(sub !== undefined && WindowRegistry.subFloating.has(id))) {
      WindowRegistry.pendingDecor.set(id, csd);
      hilog.info(DOMAIN, TAG, 'pending decor id=%{public}d csd=%{public}s',
                 id, csd ? 'true' : 'false');
      return;
    }
    const gate = WindowRegistry.startupGates.get(id);
    if (gate !== undefined && gate.hidden) {
      // Stored above; finishReveal() calls applyDecor() again after the
      // startup gate opens, so the title bar never flashes while hidden.
      hilog.info(DOMAIN, TAG, 'defer decor id=%{public}d csd=%{public}s',
                 id, csd ? 'true' : 'false');
      return;
    }
    if (host === undefined) {
      if (sub !== undefined) WindowRegistry.applyDecorToWindow(id, sub, csd, wasCsd);
      return;
    }
    host.stage.getMainWindow().then((w: window.Window) => {
      WindowRegistry.applyDecorToWindow(id, w, csd, wasCsd);
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'applyDecor %{public}d getMainWindow failed: %{public}s',
                  id, err.message);
    });
  }

  private static applyDecorToWindow(id: number, w: window.Window,
                                    csd: boolean, wasCsd: boolean): void {
    try {
      w.setWindowDecorVisible(false);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'setWindowDecorVisible id=%{public}d failed: %{public}s',
                  id, JSON.stringify(e));
    }
    const isSubFloating = WindowRegistry.subFloating.has(id) &&
                          WindowRegistry.subWindows.get(id) === w;
    if (isSubFloating) {
      // Child windows only accept system title buttons on newer OHOS builds
      // (zLevelAboveParentLoosened, API 26+) and never the main-window hover
      // / title-move switches.  Self-drawn title bars (csd=true) draw their
      // own buttons, so no system buttons are requested for them.
      if (!csd) {
        const allowMax = WindowRegistry.subAllowMaximize.get(id) ?? true;
        try {
          // Order: maximize, minimize, close.
          w.setWindowTitleButtonVisible(allowMax, true, true);
          hilog.info(DOMAIN, TAG,
                     'float sub title buttons id=%{public}d max=%{public}s ok',
                     id, allowMax ? '1' : '0');
        } catch (e) {
          hilog.warn(DOMAIN, TAG,
                     'float sub title buttons id=%{public}d max=%{public}s unavailable: %{public}s',
                     id, allowMax ? '1' : '0', JSON.stringify(e));
        }
      }
      return;
    }
    try {
      // Order: maximize, minimize, close.
      w.setWindowTitleButtonVisible(!csd, !csd, !csd);
      hilog.info(DOMAIN, TAG, 'window title buttons id=%{public}d visible=%{public}s',
                 id, csd ? '0' : '1');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'setWindowTitleButtonVisible id=%{public}d failed: %{public}s',
                  id, JSON.stringify(e));
    }
    if (csd) {
      // Keep the system title bar and dock from hovering in over a
      // maximized self-drawn window, and disable the system title-bar drag.
      try {
        w.setTitleAndDockHoverShown(false, false);
      } catch (_e) {
        // API 14+ / freeform devices only; phones return 801.
      }
      try {
        w.setWindowTitleMoveEnabled(false);
      } catch (_e) {
        // API 14+ / freeform devices only.
      }
    } else if (wasCsd) {
      try {
        w.setTitleAndDockHoverShown(true, true);
      } catch (_e) {
        // API 14+ / freeform devices only.
      }
      try {
        w.setWindowTitleMoveEnabled(true);
      } catch (_e) {
        // API 14+ / freeform devices only.
      }
    }
  }

  private static minimizeWindow(id: number): void {
    const host = WindowRegistry.hosts.get(id);
    if (host !== undefined) {
      host.stage.getMainWindow().then((w: window.Window) => {
        w.minimize().catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'minimize %{public}d failed: %{public}s', id, err.message);
        });
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'minimize getMainWindow %{public}d failed: %{public}s',
                    id, err.message);
      });
      return;
    }
    const sub = WindowRegistry.subWindows.get(id);
    if (sub !== undefined) {
      sub.minimize().catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'minimize sub %{public}d failed: %{public}s', id, err.message);
      });
    }
  }

  private static shutdown(): void {
    clearModifiersNow('shutdown');
    ImeBridge.shutdown();
    WindowRegistry.startupGates.forEach((g: StartupGate) => {
      WindowRegistry.clearGateTimers(g);
    });
    WindowRegistry.startupGates.clear();
    WindowRegistry.pageRevealCallbacks.clear();
    WindowRegistry.dragStates.clear();
    WindowRegistry.lastPress.clear();
    WindowRegistry.modalWindows.clear();
    WindowRegistry.pendingModal.clear();
    WindowRegistry.subWindows.forEach((w: window.Window) => {
      w.destroyWindow().catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'shutdown destroy sub failed: %{public}s', err.message);
      });
    });
    WindowRegistry.subWindows.clear();
    WindowRegistry.subHosts.clear();
    WindowRegistry.subOrigins.clear();
    WindowRegistry.subRels.clear();
    WindowRegistry.popupWindows.clear();
    WindowRegistry.winMetrics.clear();
    WindowRegistry.subKeyFocusable.clear();
    WindowRegistry.subModal.clear();
    WindowRegistry.subFloating.clear();
    WindowRegistry.subDragArmed.clear();
    WindowRegistry.subAllowMaximize.clear();
    WindowRegistry.pendingIme.clear();
    WindowRegistry.modalKeyStack = [];
    WindowRegistry.hosts.forEach((host: HostInfo, id: number) => {
      if (id !== 1) {
        host.context.terminateSelf().catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'shutdown terminate host %{public}d failed: %{public}s',
                      id, err.message);
        });
      }
    });
    const ctx = WindowRegistry.primaryContext;
    if (ctx !== undefined) {
      ctx.terminateSelf().catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'shutdown terminate primary failed: %{public}s', err.message);
      });
    }
  }

  private static destroyWindow(id: number): void {
    WindowRegistry.cleanupStartupGate(id);
    WindowRegistry.dragStates.delete(id);
    WindowRegistry.lastPress.delete(id);
    WindowRegistry.pendingResize.delete(id);
    WindowRegistry.maximizedWindows.delete(id);
    WindowRegistry.modalWindows.delete(id);
    WindowRegistry.pendingModal.delete(id);
    WindowRegistry.decorStates.delete(id);
    WindowRegistry.pendingDecor.delete(id);
    WindowRegistry.modalKeyStack =
      WindowRegistry.modalKeyStack.filter((v: number) => v !== id);
    const wasModal = WindowRegistry.subModal.has(id);
    const subParent = WindowRegistry.subHosts.get(id) ?? 1;
    WindowRegistry.subHosts.delete(id);
    WindowRegistry.subOrigins.delete(id);
    WindowRegistry.subKeyFocusable.delete(id);
    WindowRegistry.subModal.delete(id);
    WindowRegistry.subFloating.delete(id);
    WindowRegistry.subDragArmed.delete(id);
    WindowRegistry.subAllowMaximize.delete(id);
    WindowRegistry.pendingIme.delete(id);
    WindowRegistry.removeMetrics(id);
    const sub = WindowRegistry.subWindows.get(id);
    hilog.info(DOMAIN, TAG, 'destroyWindow id=%{public}d sub=%{public}s host=%{public}s',
               id, sub !== undefined ? 'yes' : 'no',
               WindowRegistry.hosts.has(id) ? 'yes' : 'no');
    if (sub) {
      if (wasModal) clearModifiersNow('dialog-close');
      WindowRegistry.closingSubWindows.add(id);
      sub.destroyWindow().then(() => {
        WindowRegistry.closingSubWindows.delete(id);
        WindowRegistry.subWindows.delete(id);
        if (wasModal) {
          try {
            wlhost.focusWindow(subParent);
          } catch (_e) {}
        }
      }).catch((err: Error) => {
        WindowRegistry.closingSubWindows.delete(id);
        WindowRegistry.subWindows.delete(id);
        if (wasModal) {
          try {
            wlhost.focusWindow(subParent);
          } catch (_e) {}
        }
        hilog.error(DOMAIN, TAG, 'destroy sub %{public}d failed %{public}s', id, err.message);
      });
      return;
    }
    const host = WindowRegistry.hosts.get(id);
    if (host) {
      host.context.terminateSelf().catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'terminate host %{public}d failed %{public}s', id, err.message);
      });
    }
  }
}

