import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want,
         abilityAccessCtrl } from '@kit.AbilityKit';
import type { Context, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import type { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import wlhost from 'libwlhost.so';
import { WindowRegistry } from '../common/WindowRegistry';
import { PrintBridge } from '../common/PrintBridge';
import { HostBridge } from '../common/HostBridge';
import { WindowChromeController } from '../common/WindowChromeController';
import {
  buildLaunchInfo,
  publishColdWant,
  publishHotWant
} from '../common/LclWant';
import {
  onPrimaryBackground,
  onPrimaryConfigurationUpdate,
  onPrimaryDestroy,
  onPrimaryForeground,
  startSystemCollector
} from '../common/LclSystemState';

const DOMAIN = 0x0000;
const TAG = 'LCLAbility';

// ── Startup user_grant permissions ───────────────────────────────────
// The reference bridge requests only READ_PASTEBOARD at startup.  It is a
// restricted system permission: on a debug-signed package the request may
// be rejected and must not be declared in module.json5 without an ACL in
// the signing profile.  The promise is always caught so startup continues.
// PC/2in1 usually grants it without a dialog; phone/tablet may prompt once.
const STARTUP_PERMISSIONS: Array<Permissions> = [
  'ohos.permission.READ_PASTEBOARD',
  // Enable these only together with the matching module.json5 declaration:
  // 'ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY',
  // 'ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY',
  // 'ohos.permission.READ_WRITE_DCIM_DIRECTORY',
  // 'ohos.permission.READ_WRITE_PICTURES_DIRECTORY',
  // 'ohos.permission.READ_WRITE_VIDEOS_DIRECTORY',
  // 'ohos.permission.READ_WRITE_MUSIC_DIRECTORY',
  // 'ohos.permission.READ_WRITE_AUDIOS_DIRECTORY',
  // 'ohos.permission.CAMERA',
  // 'ohos.permission.MICROPHONE',
  // 'ohos.permission.CUSTOM_SCREEN_CAPTURE',
  // 'ohos.permission.APPROXIMATELY_LOCATION',
  // 'ohos.permission.LOCATION',
  // 'ohos.permission.ACCESS_BLUETOOTH'
];

let gStartupPermissionsRequested = false;

function requestStartupPermissions(ctx: Context): void {
  if (gStartupPermissionsRequested) return;
  gStartupPermissionsRequested = true;
  if (STARTUP_PERMISSIONS.length === 0) return;

  try {
    const atManager = abilityAccessCtrl.createAtManager();
    atManager.requestPermissionsFromUser(ctx, STARTUP_PERMISSIONS)
      .then((result: PermissionRequestResult) => {
        hilog.info(DOMAIN, TAG,
          'startup permissions=%{public}s authResults=%{public}s',
          JSON.stringify(result.permissions),
          JSON.stringify(result.authResults));
      })
      .catch((err: Error) => {
        hilog.error(DOMAIN, TAG,
          'startup permission request failed: %{public}s',
          JSON.stringify(err));
      });
  } catch (err) {
    hilog.error(DOMAIN, TAG,
      'startup permission request error: %{public}s',
      JSON.stringify(err));
  }
}

// Primary application entry.  launchType is "singleton" (module.json5):
// tapping the icon or `aa start -a EntryAbility` while running delivers
// onNewWant to this instance, and there is never a relay instance.  Secondary
// top-level main windows are separate multiton WindowAbility instances
// started by WindowRegistry.createMain().
export default class EntryAbility extends UIAbility {
  private waylandId: number = 1;
  private chrome: WindowChromeController = new WindowChromeController(1, false, 0, 0);

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onCreate primary(singleton)');

    // PrintBridge needs a UIAbilityContext to start the system print UI.
    try {
      PrintBridge.setContext(this.context as common.UIAbilityContext);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'PrintBridge.setContext failed: %{public}s', JSON.stringify(e));
    }
    // HostBridge uses the context to launch system file pickers.
    try {
      HostBridge.setContext(this.context as common.UIAbilityContext);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'HostBridge.setContext failed: %{public}s', JSON.stringify(e));
    }

    try {
      this.context.getApplicationContext()
        .setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setColorMode failed: %{public}s', JSON.stringify(e));
    }

    // Cold launch basic fields: macro source for APP_ARGS (%want.<field>%)
    // and stored in C++ g_launchInfo before start() creates the Pascal thread.
    const li = buildLaunchInfo(want);
    try {
      wlhost.setLaunchInfo(li.deviceId, li.bundleName, li.moduleName,
                             li.abilityName, li.uri, li.type, li.action,
                             li.entitiesJson, li.flagsText);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'setLaunchInfo failed: %{public}s', JSON.stringify(e));
    }

    // Initial snapshot, first, then the complete cold want event.
    startSystemCollector(this.context, launchParam);
    publishColdWant(want, launchParam);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onNewWant hot primary');
    publishHotWant(want, launchParam, 'newWant');
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    onPrimaryConfigurationUpdate(newConfig);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy primary waylandId=%{public}d', this.waylandId);
    onPrimaryDestroy();
    WindowRegistry.clearPrimary(this.context);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.waylandId = 1;
    let startupWin: window.Window | undefined = undefined;
    try {
      startupWin = windowStage.getMainWindowSync();
    } catch (_e) {}
    WindowRegistry.beginMainCurtain(1, startupWin, windowStage, this.context);
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'load Index failed: %{public}s', JSON.stringify(err));
        WindowRegistry.revealStartupError(1, 'load-index-failed');
        return;
      }
      WindowRegistry.setPrimary(windowStage, this.context);
      this.chrome.attach(windowStage, false);
      WindowRegistry.reassertStartupCurtain(1);
    });
    WindowRegistry.reassertStartupCurtain(1);
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageDestroy primary waylandId=%{public}d', this.waylandId);
    WindowRegistry.unregister(this.waylandId);
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground waylandId=%{public}d', this.waylandId);
    WindowRegistry.noteActiveMain(this.waylandId);
    onPrimaryForeground();
    requestStartupPermissions(this.context);
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground waylandId=%{public}d', this.waylandId);
    onPrimaryBackground();
  }
}
