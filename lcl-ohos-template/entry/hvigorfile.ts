import { hapTasks } from '@ohos/hvigor-ohos-plugin';
import * as fs from 'fs';
import * as path from 'path';

// Keep manifest-visible native start-window resources in sync with
// AppConfig.STARTUP_SPLASH_ENABLED || AppConfig.STARTUP_USE_HAP_WINDOW_RECT
// for every build (IDE or scripts\build_hap.bat):
// - keepHapVisible=true  -> startWindowType REQUIRED_SHOW + opaque start_window_background
// - keepHapVisible=false -> startWindowType REQUIRED_HIDE + transparent fallback color
// The system renders the native starting window before ArkUI runs, so it cannot
// read ArkTS constants at runtime.  REQUIRED_HIDE prevents the system starting
// window (and its frame/shadow outline) from being created at all when both
// switches are off.
function syncStartupNativeConfig(): void {
  const entryDir = [path.resolve(__dirname), path.resolve(process.cwd(), 'entry'), path.resolve(process.cwd())]
    .find((dir) => fs.existsSync(path.join(dir, 'src/main/ets/common/AppConfig.ets')));
  if (!entryDir) return;
  try {
    const configPath = path.join(entryDir, 'src/main/ets/common/AppConfig.ets');
    const configText = fs.readFileSync(configPath, 'utf8');
    const splashMatch = /export\s+const\s+STARTUP_SPLASH_ENABLED\s*:\s*boolean\s*=\s*(true|false)\s*;/.exec(configText);
    const rectMatch = /export\s+const\s+STARTUP_USE_HAP_WINDOW_RECT\s*:\s*boolean\s*=\s*(true|false)\s*;/.exec(configText);
    if (!splashMatch || !rectMatch) return;
    const splash = splashMatch[1] === 'true';
    const useHapRect = rectMatch[1] === 'true';
    const keepVisible = splash || useHapRect;
    const startWindowType = keepVisible ? 'REQUIRED_SHOW' : 'REQUIRED_HIDE';
    const colorFiles = [
      path.join(entryDir, 'src/main/resources/base/element/color.json'),
      path.join(entryDir, 'src/main/resources/dark/element/color.json')
    ];
    const curtainPattern = /"name"\s*:\s*"startup_curtain_background"\s*,\s*"value"\s*:\s*"([^"]*)"/;
    const nativePattern = /("name"\s*:\s*"start_window_background"\s*,\s*"value"\s*:\s*")[^"]*(")/;
    for (const colorFile of colorFiles) {
      const text = fs.readFileSync(colorFile, 'utf8');
      const curtain = curtainPattern.exec(text);
      if (!curtain) continue;
      const nativeBg = keepVisible ? curtain[1] : '#00000000';
      const next = text.replace(nativePattern, `$1${nativeBg}$2`);
      if (next !== text) {
        fs.writeFileSync(colorFile, next, 'utf8');
        console.log(`[startupConfigSync] ${path.basename(path.dirname(path.dirname(colorFile)))} start_window_background -> ${nativeBg}`);
      }
    }
    const profileFile = path.join(entryDir, 'src/main/resources/base/profile/start_window.json');
    if (fs.existsSync(profileFile)) {
      const profileText = fs.readFileSync(profileFile, 'utf8');
      const typePattern = /("startWindowType"\s*:\s*")[^"]*(")/;
      const nextProfile = profileText.replace(typePattern, `$1${startWindowType}$2`);
      if (nextProfile !== profileText) {
        fs.writeFileSync(profileFile, nextProfile, 'utf8');
        console.log(`[startupConfigSync] start_window.json startWindowType -> ${startWindowType}`);
      }
    }
    console.log(`[startupConfigSync] splash=${splash} useHapRect=${useHapRect} keepHapVisible=${keepVisible} type=${startWindowType}`);
  } catch (e) {
    console.warn('[startupConfigSync] sync failed:', e);
  }
}

const startupConfigSyncPlugin = {
  pluginId: 'startupConfigSync',
  apply: (): void => {
    syncStartupNativeConfig();
  }
};

export default {
  system: hapTasks, /* Built-in plugin of Hvigor. It cannot be modified. */
  plugins: [startupConfigSyncPlugin] /* Custom plugin to extend the functionality of Hvigor. */
}
