// Per-main-window OHOS chrome and WMS lifecycle controller shared by
// EntryAbility (primary, singleton) and WindowAbility (secondary main
// windows, multiton).  Composition keeps both abilities thin while all
// maximize/restore, floating-rect and startup geometry state stays per
// window.  The listener order and callbacks match the former inline
// EntryAbility.hideDecor implementation.
import { window, display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { WindowRegistry } from './WindowRegistry';

const DOMAIN = 0x0000;
const TAG = 'LCLAbility';

export class WindowChromeController {
  private waylandId: number;
  private lclCsd: boolean;
  private wantWidth: number;
  private wantHeight: number;
  private maximizedState: boolean = false;
  private haveFloatingRect: boolean = false;
  private floatingLeft: number = 0;
  private floatingTop: number = 0;
  private floatingWidth: number = 0;
  private floatingHeight: number = 0;
  // While the WMS animates maximize/recover it emits intermediate rects
  // (often 0,0).  Do not let those overwrite the saved floating rect.
  private restoringUntil: number = 0;

  constructor(waylandId: number, lclCsd: boolean,
              wantWidth: number, wantHeight: number) {
    this.waylandId = waylandId;
    this.lclCsd = lclCsd;
    this.wantWidth = wantWidth;
    this.wantHeight = wantHeight;
  }

  /** Attach WMS listeners and the startup geometry handshake to a main
    window.  resizeTo applies the LCL-requested initial size (secondary
    main windows); the primary keeps its own restore geometry. */
  attach(stage: window.WindowStage, resizeTo: boolean): void {
    // One policy for every window: the OHOS title bar stays hidden, and the
    // system buttons are hidden only when the LCL form paints its own title
    // bar (BorderStyle = bsNone).  A decor report that arrived before the
    // WindowStage registered wins over the launch default.  The primary
    // window starts hidden until Pascal reports its BorderStyle, so a
    // self-drawn title bar never flashes the system buttons underneath.
    const fallback = this.waylandId === 1 ? true : this.lclCsd;
    WindowRegistry.applyDecor(this.waylandId,
      WindowRegistry.decorFor(this.waylandId, fallback));
    stage.getMainWindow().then((win: window.Window) => {
      // Keep the main window in its transparent startup-hidden state until
      // the geometry/first-frame startup gate opens.  Do not set the final
      // white background / shadow here: doing so before the Wayland frame
      // exists is what exposed a large white/gray/black rectangle.
      WindowRegistry.attachStartupWindow(this.waylandId, win);
      WindowRegistry.reassertStartupCurtain(this.waylandId);
      // OHOS's own maximize button changes the window through WMS and never
      // reaches xdg_toplevel.set_maximized.  Follow the real window size here
      // so the Wayland surface/renderer and the client configure use the
      // maximized/restored rectangle instead of the old XComponent size.
      const wid = this.waylandId;
      WindowRegistry.noteActiveMain(wid);
      try {
        win.on('windowEvent', (event: window.WindowEventType) => {
          if ((event as number) === 2) {
            WindowRegistry.noteActiveMain(wid);
          }
        });
      } catch (_e) {}
      try {
        const st = win.getWindowStatus();
        WindowRegistry.noteWindowStatus(wid, st as number);
        this.maximizedState = st === window.WindowStatusType.MAXIMIZE ||
                              st === window.WindowStatusType.FULL_SCREEN;
      } catch (_e) {}
      this.captureFloatingRect(win);
      WindowRegistry.captureWindowRect(wid, win, 'stageCreate');
      try {
        win.on('windowSizeChange', (size: window.Size) => {
          const w = Math.max(1, Math.round(size.width));
          const h = Math.max(1, Math.round(size.height));
          hilog.info(DOMAIN, TAG, 'windowSizeChange id=%{public}d %{public}dx%{public}d',
                     wid, w, h);
          WindowRegistry.captureWindowRect(wid, win, 'sizeChange');
          try {
            const r = win.getWindowProperties().windowRect;
            if (this.windowFillsWorkArea(win, r)) {
              this.maximizedState = true;
              this.moveToMaximizedOrigin(win, r.left, r.top);
            }
          } catch (_e) {}
          this.captureFloatingRect(win);
          // Do NOT resize the native surface from the OHOS window size:
          // in full-screen non-window mode windowSizeChange reports the
          // full window rect (e.g. 2800x1840 including status bar and
          // bottom indicator), while the XComponent content area is only
          // 2800x1691.  The page's XComponent onAreaChange sends the real
          // content size to wlhost.resizeWindow when it actually changes;
          // pushing the window size here resized EGL/Pascal past the
          // visible viewport and shifted the self-drawn title bar/pointer
          // hit tests after returning from background.
        });
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'windowSizeChange subscribe failed: %{public}s',
                    JSON.stringify(e));
      }
      try {
        win.on('windowStatusChange', (status: window.WindowStatusType) => {
          hilog.info(DOMAIN, TAG, 'windowStatusChange id=%{public}d status=%{public}d',
                     wid, status as number);
          // Update the maximized flag before capturing the rect so the
          // metrics pushed to Pascal carry the new state atomically.
          WindowRegistry.noteWindowStatus(wid, status as number);
          WindowRegistry.captureWindowRect(wid, win, 'statusChange');
          // A state switch moves the window under any open menu/dropdown;
          // xdg_popup cannot be repositioned, so dismiss it.
          WindowRegistry.dismissPopups();
          if (status === window.WindowStatusType.MAXIMIZE ||
              status === window.WindowStatusType.FULL_SCREEN) {
            this.maximizedState = true;
            this.restoringUntil = 0;
            // Do not move a true-maximized window here: on OHOS a move
            // request makes WMS leave the maximize state (standard TForm
            // maximize).  Freeform "maximize-like" rects are handled by
            // the fills branch in windowRectChange/windowSizeChange.
          } else if (status === window.WindowStatusType.FLOATING) {
            this.maximizedState = false;
            // The restore animation emits intermediate rects; block the
            // floating-rect capture until it settles.
            this.restoringUntil = Date.now() + 400;
            this.scheduleFloatingCapture(win);
            hilog.info(DOMAIN, TAG,
              'restore id=%{public}d floating=%{public}d,%{public}d have=%{public}d',
              wid, this.floatingLeft, this.floatingTop,
              this.haveFloatingRect ? 1 : 0);
            if (this.haveFloatingRect) {
              try {
                win.moveWindowToGlobal(this.floatingLeft, this.floatingTop).catch(() => {
                  win.moveWindowTo(this.floatingLeft, this.floatingTop).catch(() => {});
                });
              } catch (_e) {}
            }
          }
          // Do not call wlhost.resizeWindow with the WMS windowRect:
          // in full-screen non-window mode it includes the safe-area
          // insets (2800x1840) while the XComponent content area is
          // 2800x1691.  A status change (e.g. returning from background)
          // must not resize the native surface; real content-size changes
          // are sent by the page's XComponent onAreaChange.
        });
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'windowStatusChange subscribe failed: %{public}s',
                    JSON.stringify(e));
      }
      try {
        win.on('windowRectChange', (change: window.RectChangeOptions) => {
          const r = change.rect;
          hilog.info(DOMAIN, TAG,
                     'windowRectChange id=%{public}d reason=%{public}d rect=%{public}d,%{public}d,%{public}dx%{public}d',
                     wid, change.reason as number, r.left, r.top, r.width, r.height);
          WindowRegistry.noteStartupHapRect(wid, win, 'rectChange');
          WindowRegistry.updateWindowRect(wid, r.left, r.top, r.width, r.height);
          // OHOS reports a title-bar drag as a sequence of UNDEFINED rect
          // changes and only the final event as MOVE.  Dismiss on every
          // rect change: an open popup must not be dragged off its anchor,
          // and modal dialogs are moved by followModalDialogs instead.
          WindowRegistry.dismissPopups();
          // A freeform "maximize" (LCL/system button on a 2-in-1) can fill
          // the work area while the status stays FLOATING.  Treat it as
          // maximized so the saved floating rect is not overwritten, and
          // restore to that rect when the window shrinks again.
          if (change.reason !== window.RectChangeReason.MAXIMIZE &&
              change.reason !== window.RectChangeReason.RECOVER) {
            const fills = this.windowFillsWorkArea(win, r);
            if (fills) {
              this.maximizedState = true;
              this.restoringUntil = 0;
              this.moveToMaximizedOrigin(win, r.left, r.top);
            } else if (this.maximizedState) {
              this.maximizedState = false;
              this.restoringUntil = Date.now() + 400;
              this.scheduleFloatingCapture(win);
              if (this.haveFloatingRect) {
                try {
                  win.moveWindowToGlobal(this.floatingLeft, this.floatingTop).catch(() => {
                    win.moveWindowTo(this.floatingLeft, this.floatingTop).catch(() => {});
                  });
                } catch (_e) {}
              }
            }
          }
          if (change.reason === window.RectChangeReason.MAXIMIZE) {
            this.maximizedState = true;
            this.restoringUntil = 0;
            if (r.left !== 0 || r.top !== 0) {
              try {
                win.moveWindowToGlobal(0, 0).catch(() => {
                  win.moveWindowTo(0, 0).catch(() => {});
                });
              } catch (_e) {}
            }
          } else if (change.reason === window.RectChangeReason.RECOVER) {
            this.maximizedState = false;
            this.restoringUntil = Date.now() + 400;
            this.scheduleFloatingCapture(win);
            if (this.haveFloatingRect &&
                (r.left !== this.floatingLeft || r.top !== this.floatingTop)) {
              try {
                win.moveWindowToGlobal(this.floatingLeft, this.floatingTop).catch(() => {
                  win.moveWindowTo(this.floatingLeft, this.floatingTop).catch(() => {});
                });
              } catch (_e) {}
            }
          } else {
            // User move/resize (MOVE, DRAG or UNDEFINED while dragging):
            // remember the stable floating rect.  captureFloatingRect
            // ignores the maximize/recover animation window.
            this.captureFloatingRect(win);
          }
        });
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'windowRectChange subscribe failed: %{public}s',
                    JSON.stringify(e));
      }
      if (resizeTo && this.wantWidth > 0 && this.wantHeight > 0) {
        let fullscreenAtCreate = this.maximizedState;
        if (!fullscreenAtCreate) {
          try {
            const r0 = win.getWindowProperties().windowRect;
            if (this.windowFillsWorkArea(win, r0)) fullscreenAtCreate = true;
          } catch (_e) {}
        }
        if (fullscreenAtCreate) {
          hilog.info(DOMAIN, TAG,
            'skip initial resize id=%{public}d (fullscreen/maximized) want=%{public}dx%{public}d',
            wid, this.wantWidth, this.wantHeight);
          WindowRegistry.skipInitialResize(wid, 'skip-initial-resize-fullscreen');
        } else {
          const d = display.getDefaultDisplaySync().densityPixels;
          const w = Math.max(1, Math.round(this.wantWidth * d));
          const h = Math.max(1, Math.round(this.wantHeight * d));
          WindowRegistry.resizeMainInitial(wid, win, w, h);
        }
      }
      // Listeners + initial geometry op are armed; the startup gate may now
      // reveal once geometry is applied and a matching frame was presented.
      WindowRegistry.noteMainContentReady(wid);
    }).catch((e: Error) => {
      hilog.error(DOMAIN, TAG, 'getMainWindow failed: %{public}s', e.message);
    });
  }

  /** True when a rect covers the usable screen area.  On 2-in-1 devices
    the LCL/system maximize button can fill the work area while the window
    status still reports FLOATING; such a rect must not be stored as the
    floating position to restore to.  Require both the full width and the
    status-bar-to-bottom height so a large floating window (x86:
    2688x1792 under a 2880-wide screen) is not mistaken for maximized. */
  private windowFillsWorkArea(win: window.Window, r: window.Rect): boolean {
    try {
      const d = display.getDefaultDisplaySync();
      let top = 0;
      try {
        const a = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        if (a.visible) top = a.topRect.height;
      } catch (_e) {
      }
      // Work area: display.available* excludes the system bars/dock.  The
      // status-bar inset is only a fallback; a WMS "maximize" can leave the
      // window at its old floating origin, so do not require r.left/top to
      // be at the origin here.
      let w = d.availableWidth;
      let h = d.availableHeight;
      if (w <= 0) w = d.width;
      else if (w > d.width) w = d.width;
      const belowStatus = d.height - top;
      if (h <= 0) h = belowStatus;
      else if (h > belowStatus) h = belowStatus;
      return r.width >= w - 8 && r.height >= h - 8;
    } catch (_e) {
      return false;
    }
  }

  /** A maximize-like rect can be produced by the WMS at the old floating
    origin (standard TForm maximize on a 2-in-1).  Move it to the screen
    origin, matching the WindowStatusType.MAXIMIZE path. */
  private moveToMaximizedOrigin(win: window.Window, left: number, top: number): void {
    if (left === 0 && top === 0) return;
    try {
      win.moveWindowToGlobal(0, 0).catch(() => {
        win.moveWindowTo(0, 0).catch(() => {});
      });
    } catch (_e) {
    }
  }

  /** Save the last stable windowed rect.  Maximize/recover animations
    report intermediate rects (often 0,0); those must not replace the
    position the user expects after restoring. */
  private captureFloatingRect(win: window.Window): void {
    if (this.maximizedState || Date.now() < this.restoringUntil) return;
    try {
      const status = win.getWindowStatus();
      if (status === window.WindowStatusType.MAXIMIZE ||
          status === window.WindowStatusType.FULL_SCREEN) {
        return;
      }
      const r = win.getWindowProperties().windowRect;
      if (r.width <= 0 || r.height <= 0) return;
      if (this.windowFillsWorkArea(win, r)) return;
      this.floatingLeft = r.left;
      this.floatingTop = r.top;
      this.floatingWidth = r.width;
      this.floatingHeight = r.height;
      this.haveFloatingRect = true;
    } catch (_e) {
      // The window may be between states during a WMS animation.
    }
  }

  /** Capture the settled floating rect after a WMS transition.  Without
    this, a size event that arrives during the 400ms guard would be
    ignored and the saved rect would stay at the pre-resize position. */
  private scheduleFloatingCapture(win: window.Window): void {
    setTimeout(() => this.captureFloatingRect(win), 450);
  }
}
