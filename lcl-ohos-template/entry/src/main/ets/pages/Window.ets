import wlhost from 'libwlhost.so';
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { OH2EVDEV, MOD_SHIFT, MOD_CTRL, MOD_ALT, MOD_SUPER, mapMouseButton, ohosKeyToUnicode } from '../common/KeyMap';
import { WindowRegistry } from '../common/WindowRegistry';
import { DragBridge } from '../common/DragBridge';
import { ImeBridge } from '../common/ImeBridge';
import { modsFromEvent, noteAltUse } from '../common/ModifierState';
import {
  STARTUP_SPLASH_ENABLED,
  STARTUP_SPLASH_FADE_MS,
  STARTUP_SPLASH_MIN_VISIBLE_MS,
  STARTUP_SPLASH_SHOW_ON_SUBMAIN,
  STARTUP_USE_HAP_WINDOW_RECT
} from '../common/AppConfig';
import { StartupSplashOverlay } from '../components/StartupSplashOverlay';

const DOMAIN = 0x0000;
const TAG = 'LCLWindowPage';
// Secondary main windows stay opaque if either switch is on; hidden
// transparently only when both STARTUP_SPLASH_ENABLED and USE_HAP_RECT are off.
const KEEP_STARTUP_WINDOW_VISIBLE: boolean = STARTUP_SPLASH_ENABLED || STARTUP_USE_HAP_WINDOW_RECT;

@Entry
@Component
struct WindowPage {
  private xcCtrl: XComponentController = new XComponentController();
  private started: boolean = false;
  private lastWheelAt: number = 0;
  private shiftDown: boolean = false;
  private ctrlDown: boolean = false;
  private altDown: boolean = false;
  private metaDown: boolean = false;
  private keyFocusable: boolean = true;
  private isModal: boolean = false;
  @LocalStorageLink('lclWindowId') waylandId: number = 0;
  @LocalStorageLink('lclDensity') density: number = 1.9;
  @LocalStorageLink('lclIsSub') isSub: boolean = false;
  @State status: string = '';
  @State startupHidden: boolean = true;
  @State startupFailed: boolean = false;
  @State splashShown: boolean = false;
  @State splashOpacity: number = 1;
  private splashTimer: number = -1;
  private splashShownAt: number = 0;

  private isInputReady(): boolean {
    if (this.isSub) return true;  // subwindows keep their existing hide/show path
    return !this.startupHidden && !this.splashShown && !this.startupFailed;
  }

  private inputBlockedByCurtain(): boolean {
    return !this.isSub && !this.isInputReady();
  }

  private clearSplashTimer(): void {
    if (this.splashTimer >= 0) {
      clearTimeout(this.splashTimer);
      this.splashTimer = -1;
    }
  }

  private dismissSplash(): void {
    if (this.isSub || !this.splashShown || this.splashTimer >= 0) return;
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
            if (this.isSub || !this.isInputReady() || this.startupFailed) return;
            try { focusControl.requestFocus('lcl_win'); } catch (_e) {}
          }, 0);
        }
      }, () => {
        this.splashOpacity = 0;
      });
    }, wait);
  }

  aboutToAppear(): void {
    this.splashShownAt = Date.now();
    ImeBridge.init();
    // A secondary main window is loaded by its own UIAbility.  Relying on
    // LocalStorage here left the default 1.9 while the OHOS window was sized
    // with the real display density (2.0125 on the 2-in-1 device), so the
    // surface was smaller than the window and the surplus showed as a black
    // band.  Read the display density directly, like Index.ets does.
    try {
      const d = display.getDefaultDisplaySync().densityPixels;
      if (d > 0) this.density = d;
    } catch (_e) {}
    // The id must come from the registry: setUIContent cannot pass a
    // LocalStorage, and the global AppStorage fallback can hold a stale id
    // from an earlier window.
    const pending = WindowRegistry.consumePending();
    if (pending > 0) {
      this.waylandId = pending;
      this.isSub = true;
    } else if (this.waylandId <= 0) {
      const legacy = AppStorage.get<number>('lclPendingWindowId');
      if (legacy !== undefined) this.waylandId = legacy;
      this.isSub = true;
    }
    if (this.waylandId <= 0) {
      const pd = AppStorage.get<number>('lclPendingDensity');
      if (pd !== undefined) this.density = pd;
    }
    this.keyFocusable = WindowRegistry.isSubKeyFocusable(this.waylandId);
    this.isModal = WindowRegistry.isSubModal(this.waylandId);
    // Only a secondary main window (!isSub) may show the branded overlay;
    // default is plain theme-colored curtain (AppConfig switch).
    if (!this.isSub) {
      this.splashShown = STARTUP_SPLASH_ENABLED && STARTUP_SPLASH_SHOW_ON_SUBMAIN;
    }
    if (this.waylandId > 0) {
      WindowRegistry.registerPageReveal(this.waylandId, () => {
        this.startupHidden = false;
        if (!this.isSub) this.dismissSplash();
      });
      try {
        const wid = this.waylandId;
        DragBridge.registerWindow(wid, this.getUIContext(), () => {
          this.DragPreviewBuilder();
        });
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'DragBridge.registerWindow failed: %{public}s', JSON.stringify(e));
      }
    }
    hilog.info(DOMAIN, TAG, 'page appear id=%{public}d density=%{public}s sub=%{public}d',
               this.waylandId, String(this.density), this.isSub ? 1 : 0);
  }

  private attach(): void {
    if (this.started || this.waylandId <= 0) return;
    let sid = '';
    try {
      sid = this.xcCtrl.getXComponentSurfaceId();
    } catch (_e) {
      return;
    }
    if (!sid || sid === '0') {
      setTimeout(() => this.attach(), 80);
      return;
    }
    const r = this.xcCtrl.getXComponentSurfaceRect();
    if (r.surfaceWidth <= 0 || r.surfaceHeight <= 0) {
      setTimeout(() => this.attach(), 80);
      return;
    }
    try {
      this.xcCtrl.setXComponentSurfaceConfig({ isOpaque: false });
    } catch (_e) {}
    try {
      wlhost.attachWindow(this.waylandId, sid, r.surfaceWidth, r.surfaceHeight, this.density);
      this.started = true;
      this.status = '';
      hilog.info(DOMAIN, TAG, 'attached id=%{public}d sid=%{public}s %{public}dx%{public}d',
                 this.waylandId, sid, r.surfaceWidth, r.surfaceHeight);
    } catch (e) {
      this.clearSplashTimer();
      this.startupFailed = true;
      this.status = 'attach 失败';
      this.startupHidden = false;
      this.splashShown = false;
      this.splashOpacity = 0;
      WindowRegistry.revealStartupError(this.waylandId, 'attach-failed');
      hilog.error(DOMAIN, TAG, 'attach failed: %{public}s', JSON.stringify(e));
    }
  }

  private sendKey(event: KeyEvent): boolean {
    if (this.inputBlockedByCurtain()) return false;
    const kc = event.keyCode as number;
    const down = (event.type as number) === 0;
    if (kc === 2047 || kc === 2048) this.shiftDown = down;
    else if (kc === 2072 || kc === 2073) this.ctrlDown = down;
    else if (kc === 2045 || kc === 2046) this.altDown = down;
    else if (kc === 2076 || kc === 2077) this.metaDown = down;
    let mods = modsFromEvent(event, this.shiftDown, this.ctrlDown, this.altDown);
    if (this.metaDown) mods |= MOD_SUPER;
    if (kc === 2054 && ImeBridge.consumedEnter()) return true;
    if ((kc === 2055 || kc === 2071) && ImeBridge.consumedDelete(kc)) return true;
    const uniChar = ohosKeyToUnicode(kc, this.shiftDown);
    if (ImeBridge.consumedChar(uniChar)) return true;
    const evdev = OH2EVDEV[kc];
    if (evdev !== undefined) {
      noteAltUse(kc, mods, down);
      try { wlhost.key(this.waylandId, evdev, down, mods); } catch (_e) {}
    }
    return true;
  }

  private pointer(action: number, x: number, y: number, button: number, axis: number): void {
    if (!this.started || this.inputBlockedByCurtain()) return;
    try { wlhost.pointer(this.waylandId, action, x, y, button, axis); } catch (_e) {}
  }

  aboutToDisappear(): void {
    this.clearSplashTimer();
    WindowRegistry.unregisterPageReveal(this.waylandId);
    DragBridge.unregisterWindow(this.waylandId);
    ImeBridge.disable(this.waylandId);
    if (this.started) {
      try { wlhost.detachWindow(this.waylandId); } catch (_e) {}
      this.started = false;
    }
  }

  @Builder
  DragPreviewBuilder() {
    Column() {
      Text(DragBridge.getPreviewText(this.waylandId))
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
        id: 'lcl_win',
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
          this.attach();
          if (this.keyFocusable) {
            // A new subwindow makes its WMS window focused, but ArkUI does
            // not automatically focus the XComponent inside it.  Focus the
            // page root (which owns onKeyEvent too); otherwise Esc/arrows
            // on a menu popup reach no component and the menu cannot close.
            setTimeout(() => {
              try {
                const ok = focusControl.requestFocus('lcl_win_root');
                if (!ok) focusControl.requestFocus('lcl_win');
              } catch (_e) {}
            }, 50);
          }
        })
        .onFocus(() => {
          if (this.inputBlockedByCurtain()) return;
          // Menu/popup creation must not steal Wayland keyboard focus:
          // switching File -> Edit/View destroys one popup and creates the
          // next, and a focus request in that window kills the connection.
          // Menus still route their keys to waylandId explicitly.
          if (this.started && this.isModal) {
            try { wlhost.focusWindow(this.waylandId); } catch (_e) {}
          }
        })
        .onAreaChange((_old: Area, nv: Area) => {
          // Metrics are reported by the stationary root Stack below; the
          // XComponent itself is translated offscreen during startup.
          if (!this.started) return;
          const w = Math.round(Number(nv.width) * this.density);
          const h = Math.round(Number(nv.height) * this.density);
          if (w > 0 && h > 0) {
            // During hidden startup the XComponent initially lays out at the
            // OHOS default window size before the resizeMainInitial size
            // arrives; do not resize the surface or configure the Wayland
            // client to that transient size.
            if (!WindowRegistry.allowStartupHostResize(this.waylandId, w, h)) return;
            try {
              this.xcCtrl.setXComponentSurfaceRect({
                offsetX: 0, offsetY: 0,
                surfaceWidth: w, surfaceHeight: h
              });
            } catch (_e) {}
            try { wlhost.resizeWindow(this.waylandId, w, h, this.density); } catch (_e) {}
          }
        })
        .onMouse((event: MouseEvent) => {
          if (!this.started || this.inputBlockedByCurtain()) return;
          const x = event.x as number;
          const y = event.y as number;
          const act = event.action as number;
          const btn = mapMouseButton(event.button as number);
          if (act === 1) {
            WindowRegistry.noteMousePress(this.waylandId, event.displayX as number,
                                          event.displayY as number, this.density);
            this.pointer(0, x, y, btn, 0);
          } else if (act === 2) {
            WindowRegistry.endWindowDrag(this.waylandId);
            this.pointer(2, x, y, btn, 0);
          } else {
            WindowRegistry.updateWindowDrag(this.waylandId, event.displayX as number,
                                            event.displayY as number);
            this.pointer(1, x, y, btn, 0);
          }
        })
        .onTouch((event: TouchEvent) => {
          if (!this.started || this.inputBlockedByCurtain()) return;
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
          if (event.type === TouchType.Down) {
            DragBridge.notePointerId(this.waylandId, t.id as number);
            WindowRegistry.noteMousePress(this.waylandId, t.displayX as number,
                                          t.displayY as number, this.density);
            this.pointer(0, x, y, 0x110, 0);
          } else if (event.type === TouchType.Move) {
            WindowRegistry.updateWindowDrag(this.waylandId, t.displayX as number,
                                            t.displayY as number);
            this.pointer(1, x, y, 0x110, 0);
          } else if (event.type === TouchType.Up) {
            WindowRegistry.endWindowDrag(this.waylandId);
            this.pointer(2, x, y, 0x110, 0);
          }
        })
        .onAxisEvent((event: AxisEvent) => {
          if (!this.started || this.inputBlockedByCurtain()) return;
          const now = Date.now();
          if (now - this.lastWheelAt < 30) return;
          this.lastWheelAt = now;
          const v = event.axisVertical ?? 0;
          if (Math.abs(v) < 0.001) return;
          this.pointer(5, event.x as number, event.y as number, 0, v > 0 ? 1 : -1);
        })
        .onKeyEvent((event: KeyEvent): boolean => {
          if (!this.started || this.inputBlockedByCurtain()) return false;
          return this.sendKey(event);
        })
        .allowDrop(DragBridge.allowDropTypes())
        .onDragEnter((ev: DragEvent) => {
          DragBridge.onEnter(this.waylandId, ev, this.density,
                             this.inputBlockedByCurtain());
        })
        .onDragMove((ev: DragEvent) => {
          DragBridge.onMove(this.waylandId, ev, this.density,
                            this.inputBlockedByCurtain());
        })
        .onDragLeave(() => {
          DragBridge.onLeave(this.waylandId);
        })
        .onDrop((ev: DragEvent) => {
          DragBridge.onDrop(this.waylandId, ev, this.density,
                            this.inputBlockedByCurtain(), this.isInputReady());
        })

      if (this.status.length > 0) {
        Text(this.status)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .backgroundColor('#99000000')
          .padding(12)
          .borderRadius(8)
      }
      if (!this.isSub && this.splashShown) {
        StartupSplashOverlay({ overlayOpacity: this.splashOpacity })
      }
    }
    .id('lcl_win_root')
    .focusable(true)
    .width('100%')
    .height('100%')
    .backgroundColor(this.isSub
      ? '#00000000'
      : (KEEP_STARTUP_WINDOW_VISIBLE ? $r('app.color.startup_curtain_background') : '#00000000'))
    .opacity(this.isSub
      ? (this.startupHidden ? 0 : 1)
      : (KEEP_STARTUP_WINDOW_VISIBLE ? 1 : (this.startupHidden ? 0 : 1)))
    .onAreaChange((_old: Area, nv: Area) => {
      WindowRegistry.reportXComponentArea(this.waylandId,
        Number(nv.globalPosition.x), Number(nv.globalPosition.y),
        Number(nv.width), Number(nv.height), this.density);
    })
    .onKeyEvent((event: KeyEvent): boolean => {
      if (!this.started || this.inputBlockedByCurtain()) return false;
      return this.sendKey(event);
    })
  }
}
