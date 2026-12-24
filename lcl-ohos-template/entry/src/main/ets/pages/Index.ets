import wlhost from 'libwlhost.so';
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OH2EVDEV, MOD_SHIFT, MOD_CTRL, MOD_ALT, MOD_SUPER, mapMouseButton, ohosKeyToUnicode } from '../common/KeyMap';
import { WindowRegistry } from '../common/WindowRegistry';
import { PrintBridge } from '../common/PrintBridge';
import { HostBridge } from '../common/HostBridge';
import { DragBridge } from '../common/DragBridge';
import { ImeBridge } from '../common/ImeBridge';
import { modsFromEvent, noteAltUse } from '../common/ModifierState';
import {
  APP_LIB_NAME,
  APP_ARGS,
  STARTUP_SPLASH_ENABLED,
  STARTUP_SPLASH_FADE_MS,
  STARTUP_SPLASH_MIN_VISIBLE_MS,
  STARTUP_USE_HAP_WINDOW_RECT
} from '../common/AppConfig';
import { StartupSplashOverlay } from '../components/StartupSplashOverlay';

const DOMAIN = 0x0000;
const TAG = 'LCLWayland';
// Main startup window stays visible/opaque when either the splash or the
// HAP-rect startup mode is enabled; hidden transparently only when both are off.
const KEEP_STARTUP_WINDOW_VISIBLE: boolean = STARTUP_SPLASH_ENABLED || STARTUP_USE_HAP_WINDOW_RECT;

interface StartResult {
  ok: boolean;
  error?: string;
}

@Entry
@Component
struct Index {
  private xcCtrl: XComponentController = new XComponentController();
  private density: number = 1.0;
  private started: boolean = false;
  private starting: boolean = false;
  private lastWheelAt: number = 0;
  private shiftDown: boolean = false;
  private ctrlDown: boolean = false;
  private altDown: boolean = false;
  private metaDown: boolean = false;
  @State status: string = '';
  @State startupHidden: boolean = true;
  @State startupFailed: boolean = false;
  @State splashShown: boolean = STARTUP_SPLASH_ENABLED;
  @State splashOpacity: number = 1;
  private splashTimer: number = -1;
  private splashShownAt: number = 0;

  private isInputReady(): boolean {
    return !this.startupHidden && !this.splashShown && !this.startupFailed;
  }

  private clearSplashTimer(): void {
    if (this.splashTimer >= 0) {
      clearTimeout(this.splashTimer);
      this.splashTimer = -1;
    }
  }

  private dismissSplash(): void {
    if (!this.splashShown || this.splashTimer >= 0) return;
    const elapsed = Date.now() - this.splashShownAt;
    const wait = Math.max(0, STARTUP_SPLASH_MIN_VISIBLE_MS - elapsed);
    this.splashTimer = setTimeout(() => {
      this.splashTimer = -1;
      animateTo({
        duration: STARTUP_SPLASH_FADE_MS,
        curve: Curve.EaseOut,
        onFinish: () => {
          this.splashShown = false;
          this.splashOpacity = 0;
          setTimeout(() => {
            if (this.startupHidden || this.startupFailed) return;
            try { focusControl.requestFocus('lcl_xc'); } catch (_e) {}
          }, 0);
        }
      }, () => {
        this.splashOpacity = 0;
      });
    }, wait);
  }

  private failStartup(message: string): void {
    this.clearSplashTimer();
    this.startupFailed = true;
    this.startupHidden = false;
    this.splashShown = false;
    this.splashOpacity = 0;
    this.status = message;
    WindowRegistry.revealStartupError(1, 'start-failed');
    hilog.error(DOMAIN, TAG, 'start failed: %{public}s', message);
  }

  aboutToAppear(): void {
    this.splashShownAt = Date.now();
    ImeBridge.init();
    try {
      this.density = display.getDefaultDisplaySync().densityPixels;
    } catch (e) {
      this.density = 1.0;
    }
    try {
      wlhost.setWindowEventCallback((json: string) => {
        // Print submit requests from the Pascal print backend travel over
        // the same TSFN channel; consume them before window event routing.
        if (PrintBridge.handleWindowEvent(json)) {
          return;
        }
        WindowRegistry.onNativeEvent(json);
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'setWindowEventCallback failed: %{public}s', JSON.stringify(e));
    }
    try {
      HostBridge.register();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'HostBridge.register failed: %{public}s', JSON.stringify(e));
    }
    WindowRegistry.registerPageReveal(1, () => {
      this.startupHidden = false;
      this.dismissSplash();
    });
    try {
      DragBridge.registerWindow(1, this.getUIContext(), () => {
        this.DragPreviewBuilder();
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'DragBridge.registerWindow failed: %{public}s', JSON.stringify(e));
    }
    hilog.info(DOMAIN, TAG, 'density=%{public}s', String(this.density));
  }

  aboutToDisappear(): void {
    this.clearSplashTimer();
    WindowRegistry.unregisterPageReveal(1);
    DragBridge.unregisterWindow(1);
    ImeBridge.disable(1);
    this.stop();
  }

  private stop(): void {
    this.started = false;
    try { wlhost.stop(); } catch (_e) {}
  }

  private tryStart(): void {
    if (this.started || this.starting) return;
    this.starting = true;
    const retry = (): void => {
      this.starting = false;
      // Keep the page fully transparent while retrying; do not paint a
      // startup status overlay over the hidden native window.
      this.status = '';
      setTimeout(() => this.tryStart(), 120);
    };
    let sid: string = '';
    try {
      sid = this.xcCtrl.getXComponentSurfaceId();
    } catch (_e) {
      retry();
      return;
    }
    if (!sid || sid === '0') {
      retry();
      return;
    }
    let sw = 0;
    let sh = 0;
    try {
      const r = this.xcCtrl.getXComponentSurfaceRect();
      sw = r.surfaceWidth;
      sh = r.surfaceHeight;
    } catch (_e) {}
    if (sw <= 0 || sh <= 0) {
      retry();
      return;
    }
    try {
      this.xcCtrl.setXComponentSurfaceConfig({ isOpaque: false });
    } catch (_e) {}
    const ctx = getContext(this);
    const fontDir = ctx.filesDir + '/fonts';
    hilog.info(DOMAIN, TAG, 'start args: sid=%{public}s %{public}dx%{public}d density=%{public}s files=%{public}s cache=%{public}s font=%{public}s',
               sid, sw, sh, String(this.density), ctx.filesDir, ctx.cacheDir, fontDir);
    try {
      wlhost.setSandboxPaths(
        ctx.filesDir, ctx.cacheDir, ctx.tempDir, ctx.resourceDir,
        ctx.databaseDir, ctx.preferencesDir, ctx.bundleCodeDir,
        ctx.distributedFilesDir, ctx.cloudFileDir);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'setSandboxPaths failed: %{public}s', JSON.stringify(e));
    }
    hilog.info(DOMAIN, TAG, 'napi start type=%{public}s', typeof wlhost.start);
    let result = '';
    try {
      result = wlhost.start(APP_LIB_NAME, sid, sw, sh, this.density,
                              ctx.filesDir, ctx.cacheDir, fontDir, APP_ARGS);
    } catch (e) {
      this.starting = false;
      const msg = (e as Error).message ?? JSON.stringify(e);
      this.failStartup('启动失败: ' + msg);
      return;
    }
    this.starting = false;
    let ok = false;
    let errMsg = '';
    try {
      const parsed = JSON.parse(result) as StartResult;
      ok = parsed.ok === true;
      if (!ok) errMsg = parsed.error ?? 'start failed';
    } catch (_e) {
      errMsg = 'bad start result';
    }
    if (!ok) {
      this.failStartup('启动失败: ' + errMsg);
      return;
    }
    this.started = true;
    this.status = '';
    hilog.info(DOMAIN, TAG, 'start: sid=%{public}s %{public}dx%{public}d ret=%{public}s',
               sid, sw, sh, result);
  }

  private sendKey(event: KeyEvent): boolean {
    const kc = event.keyCode as number;
    const down = (event.type as number) === 0;
    if (kc === 2047 || kc === 2048) this.shiftDown = down;
    else if (kc === 2072 || kc === 2073) this.ctrlDown = down;
    else if (kc === 2045 || kc === 2046) this.altDown = down;
    else if (kc === 2076 || kc === 2077) this.metaDown = down;
    let mods = modsFromEvent(event, this.shiftDown, this.ctrlDown, this.altDown);
    if (this.metaDown) mods |= MOD_SUPER;
    // The IME may have already delivered this key through insertText /
    // deleteLeft / sendFunctionKey.  Suppress the duplicate physical event.
    if (kc === 2054 && ImeBridge.consumedEnter()) return true;
    if ((kc === 2055 || kc === 2071) && ImeBridge.consumedDelete(kc)) return true;
    const uniChar = ohosKeyToUnicode(kc, this.shiftDown);
    if (ImeBridge.consumedChar(uniChar)) return true;
    const evdev = OH2EVDEV[kc];
    if (evdev !== undefined) {
      noteAltUse(kc, mods, down);
      // Modal dialogs are OHOS non-focusable subwindows (so the IME panel
      // stays up), hence their XComponent never sees physical keys.  Send
      // host keys to the innermost modal Wayland window instead.
      const target = kc === 2070 ? WindowRegistry.escapeTarget() : WindowRegistry.keyTarget();
      try { wlhost.key(target, evdev, down, mods); } catch (_e) {}
    }
    return true;
  }

  @Builder
  DragPreviewBuilder() {
    Column() {
      Text(DragBridge.getPreviewText(1))
        .fontSize(12)
        .fontColor(Color.White)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    .width(132)
    .height(38)
    .padding({ left: 10, right: 10 })
    .borderRadius(10)
    .backgroundColor('#CC2F6FED')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack() {
      XComponent({
        id: 'lcl_xc',
        type: XComponentType.SURFACE,
        controller: this.xcCtrl
      })
        .width('100%')
        .height('100%')
        .translate({ x: (this.startupHidden || this.startupFailed) ? -100000 : 0, y: 0 })
        .opacity((this.startupHidden || this.startupFailed) ? 0 : 1)
        .focusable(true)
        .focusOnTouch(true)
        .onLoad(() => {
          try {
            this.xcCtrl.setXComponentSurfaceConfig({ isOpaque: false });
          } catch (_e) {}
          hilog.info(DOMAIN, TAG, 'XComponent onLoad');
          this.tryStart();
          setTimeout(() => {
            try { focusControl.requestFocus('lcl_xc'); } catch (_e) {}
          }, 50);
        })
        .onDestroy(() => {
          hilog.info(DOMAIN, TAG, 'XComponent onDestroy');
          this.stop();
        })
        .onFocus(() => {
          if (!this.isInputReady()) return;
          try { wlhost.focusWindow(1); } catch (_e) {}
        })
        .onAreaChange((_old: Area, nv: Area) => {
          // Metrics are reported by the stationary root Stack below; the
          // XComponent itself is translated offscreen during startup.
          if (!this.started) return;
          const w = Math.round(Number(nv.width) * this.density);
          const h = Math.round(Number(nv.height) * this.density);
          if (w > 0 && h > 0) {
            try {
              this.xcCtrl.setXComponentSurfaceRect({
                offsetX: 0, offsetY: 0,
                surfaceWidth: w, surfaceHeight: h
              });
            } catch (_e) {}
            try { wlhost.resizeWindow(1, w, h, this.density); } catch (_e) {}
          }
        })
        .onMouse((event: MouseEvent) => {
          if (!this.started || !this.isInputReady()) return;
          const x = event.x as number;
          const y = event.y as number;
          const act = event.action as number;
          const btn = mapMouseButton(event.button as number);
          if (act === 1) {
            WindowRegistry.noteMousePress(1, event.displayX as number,
                                          event.displayY as number, this.density);
            try { wlhost.pointer(1, 0, x, y, btn, 0); } catch (_e) {}
          } else if (act === 2) {
            WindowRegistry.endWindowDrag(1);
            try { wlhost.pointer(1, 2, x, y, btn, 0); } catch (_e) {}
          } else {
            WindowRegistry.updateWindowDrag(1, event.displayX as number,
                                            event.displayY as number);
            try { wlhost.pointer(1, 1, x, y, btn, 0); } catch (_e) {}
          }
        })
        .onTouch((event: TouchEvent) => {
          if (!this.started || !this.isInputReady()) return;
          if (event.source === SourceType.Mouse) return;
          let t: TouchObject | undefined = undefined;
          if (event.touches.length > 0) {
            t = event.touches[0];
          } else if (event.changedTouches.length > 0) {
            t = event.changedTouches[0];
          }
          if (t === undefined) return;
          const x = t.x as number;
          const y = t.y as number;
          try {
            if (event.type === TouchType.Down) {
              DragBridge.notePointerId(1, t.id as number);
              WindowRegistry.noteMousePress(1, t.displayX as number,
                                            t.displayY as number, this.density);
              wlhost.pointer(1, 0, x, y, 0x110, 0);
            } else if (event.type === TouchType.Move) {
              WindowRegistry.updateWindowDrag(1, t.displayX as number,
                                              t.displayY as number);
              wlhost.pointer(1, 1, x, y, 0x110, 0);
            } else if (event.type === TouchType.Up) {
              WindowRegistry.endWindowDrag(1);
              wlhost.pointer(1, 2, x, y, 0x110, 0);
            }
          } catch (_e) {}
        })
        .onAxisEvent((event: AxisEvent) => {
          if (!this.started || !this.isInputReady()) return;
          const now = Date.now();
          if (now - this.lastWheelAt < 30) return;
          this.lastWheelAt = now;
          const v = event.axisVertical ?? 0;
          if (Math.abs(v) < 0.001) return;
          try {
            wlhost.pointer(1, 5, event.x as number, event.y as number, 0, v > 0 ? 1 : -1);
          } catch (_e) {}
        })
        .onKeyEvent((event: KeyEvent): boolean => {
          if (!this.started || !this.isInputReady()) return false;
          return this.sendKey(event);
        })
        .allowDrop(DragBridge.allowDropTypes())
        .onDragEnter((ev: DragEvent) => {
          DragBridge.onEnter(1, ev, this.density, !this.isInputReady());
        })
        .onDragMove((ev: DragEvent) => {
          DragBridge.onMove(1, ev, this.density, !this.isInputReady());
        })
        .onDragLeave(() => {
          DragBridge.onLeave(1);
        })
        .onDrop((ev: DragEvent) => {
          DragBridge.onDrop(1, ev, this.density, !this.isInputReady(), this.isInputReady());
        })

      if (this.status.length > 0) {
        Text(this.status)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .backgroundColor('#99000000')
          .padding(12)
          .borderRadius(8)
      }
      if (this.splashShown) {
        StartupSplashOverlay({ overlayOpacity: this.splashOpacity })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(KEEP_STARTUP_WINDOW_VISIBLE ? $r('app.color.startup_curtain_background') : '#00000000')
    .opacity(KEEP_STARTUP_WINDOW_VISIBLE ? 1 : (this.startupHidden ? 0 : 1))
    .onAreaChange((_old: Area, nv: Area) => {
      WindowRegistry.reportXComponentArea(1,
        Number(nv.globalPosition.x), Number(nv.globalPosition.y),
        Number(nv.width), Number(nv.height), this.density);
    })
  }
}
