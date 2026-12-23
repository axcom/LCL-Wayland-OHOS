// Secondary top-level main-window ability (multiton, exported:false).
// Started only by WindowRegistry.createMain() from the primary EntryAbility
// context.  Each instance owns an independent WindowStage + OHOS main window
// hosting pages/Window (lclIsSub=false); it never loads pages/Index, never
// publishes launch args and never touches the primary system-state collector.
// The window registry / chrome controller / native libwlhost are shared within
// the same process and ArkTS VM, as in libfp_bridge's FpWindowAbility.
import { UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, display } from '@kit.ArkUI';
import wlhost from 'libwlhost.so';
import { WindowRegistry } from '../common/WindowRegistry';
import { WindowChromeController } from '../common/WindowChromeController';

const DOMAIN = 0x0000;
const TAG = 'LCLWindowAbility';

export default class WindowAbility extends UIAbility {
  private waylandId: number = 0;
  private chrome: WindowChromeController | null = null;

  onCreate(want: Want): void {
    const p = want.parameters;
    let requestedId = 0;
    let reqTitle = '';
    let reqW = 0;
    let reqH = 0;
    let reqCsd = false;
    if (p !== undefined) {
      const id = p.lclWindowId;
      if (typeof id === 'number') requestedId = id;
      const t = p.lclTitle;
      if (typeof t === 'string') reqTitle = t;
      const w = p.lclWidth;
      if (typeof w === 'number') reqW = w;
      const h = p.lclHeight;
      if (typeof h === 'number') reqH = h;
      const csd = p.lclCsd;
      if (typeof csd === 'boolean') reqCsd = csd;
    }

    // Only an id registered by WindowRegistry.createMain() may open a
    // secondary main window.  Reject anything else instead of falling back
    // to primary behavior (this ability is exported:false).
    if (requestedId <= 1 || !WindowRegistry.consumePendingMain(requestedId)) {
      hilog.error(DOMAIN, TAG,
        'onCreate rejected id=%{public}d title=%{public}s', requestedId, reqTitle);
      try {
        this.context.terminateSelf().catch((err: Error) => {
          hilog.warn(DOMAIN, TAG, 'rejected terminateSelf failed: %{public}s', err.message);
        });
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'rejected terminateSelf threw: %{public}s', JSON.stringify(e));
      }
      return;
    }

    this.waylandId = requestedId;
    this.chrome = new WindowChromeController(requestedId, reqCsd, reqW, reqH);
    hilog.info(DOMAIN, TAG,
      'onCreate secondary waylandId=%{public}d title=%{public}s', requestedId, reqTitle);
  }

  onNewWant(want: Want): void {
    // multiton starts a fresh instance per window; a reused-instance Want is
    // not expected and must not create or reconfigure another window here.
    hilog.warn(DOMAIN, TAG,
      'onNewWant ignored waylandId=%{public}d', this.waylandId);
  }

  onForeground(): void {
    // This secondary window is in front: let New/ShowModal start the next
    // WindowAbility from this ability's foreground context.
    WindowRegistry.noteActiveMain(this.waylandId);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const chrome = this.chrome;
    if (this.waylandId <= 1 || chrome === null) {
      hilog.error(DOMAIN, TAG,
        'onWindowStageCreate without valid window id=%{public}d', this.waylandId);
      return;
    }
    const storage = new LocalStorage();
    storage.setOrCreate<number>('lclWindowId', this.waylandId);
    storage.setOrCreate<number>('lclDensity', display.getDefaultDisplaySync().densityPixels);
    storage.setOrCreate<boolean>('lclIsSub', false);
    let startupWin: window.Window | undefined = undefined;
    try {
      startupWin = windowStage.getMainWindowSync();
    } catch (_e) {}
    WindowRegistry.beginMainCurtain(this.waylandId, startupWin, windowStage, this.context);
    windowStage.loadContent('pages/Window', storage, (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'load Window failed: %{public}s', JSON.stringify(err));
        WindowRegistry.revealStartupError(this.waylandId, 'load-window-failed');
        return;
      }
      WindowRegistry.register(this.waylandId, windowStage, this.context);
      chrome.attach(windowStage, true);
      WindowRegistry.reassertStartupCurtain(this.waylandId);
    });
    WindowRegistry.reassertStartupCurtain(this.waylandId);
  }

  onWindowStageDestroy(): void {
    // A secondary main window can be closed by the OHOS system close button.
    // That destroys the OHOS window/ability without sending xdg_toplevel.close,
    // so an LCL ShowModal would stay blocked forever and keep the primary
    // window disabled.  Ask the client to run its close query before
    // unregistering the host.
    if (this.waylandId > 1) {
      hilog.info(DOMAIN, TAG, 'windowStageDestroy id=%{public}d: closing LCL form',
                 this.waylandId);
      try {
        wlhost.closeWindow(this.waylandId);
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'closeWindow id=%{public}d failed: %{public}s',
                    this.waylandId, JSON.stringify(e));
      }
    }
    if (this.waylandId > 0) {
      WindowRegistry.unregister(this.waylandId);
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy secondary waylandId=%{public}d', this.waylandId);
  }
}
