// Physical input presence detection: used to decide whether focusing an edit
// box should pop the soft keyboard, and shared with LclSystemState for the
// input.* state keys.  deviceInfo.deviceType is unreliable on the OHOS
// emulator (reports tablet), so query the input device list directly.
import { inputDevice } from '@kit.InputKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const TAG = 'LCLKeyboard';

export interface InputPresence {
  keyboardPresent: boolean;
  mousePresent: boolean;
  touchpadPresent: boolean;
  touchPresent: boolean;
}

let gHasPhysicalKeyboard: boolean = false;
let gPresence: InputPresence = {
  keyboardPresent: false,
  mousePresent: false,
  touchpadPresent: false,
  touchPresent: false
};
let gMonitorStarted: boolean = false;
let gRefreshing: boolean = false;
let gLastRefreshAt: number = 0;
let gPresenceListener: (() => void) | null = null;

export function hasPhysicalKeyboard(): boolean {
  return gHasPhysicalKeyboard;
}

export function getInputPresence(): InputPresence {
  return {
    keyboardPresent: gPresence.keyboardPresent,
    mousePresent: gPresence.mousePresent,
    touchpadPresent: gPresence.touchpadPresent,
    touchPresent: gPresence.touchPresent
  };
}

/** LclSystemState registers one listener; KeyboardDetector keeps the single
  inputDevice.on('change') subscription shared by IME and collector. */
export function setInputPresenceListener(cb: (() => void) | null): void {
  gPresenceListener = cb;
}

async function refresh(force: boolean = false): Promise<void> {
  // ImeBridge.init() is called on every focused edit.  The device list is
  // a binder call per device, so do not re-query it for every focus.
  const now: number = Date.now();
  if (!force && (gRefreshing || now - gLastRefreshAt < 2000)) return;
  if (gRefreshing) return;
  gRefreshing = true;
  gLastRefreshAt = now;
  try {
    let hasKeyboard = false;
    let hasMouse = false;
    let hasTouchpad = false;
    let hasTouch = false;
    const list = await inputDevice.getDeviceList();
    for (let i = 0; i < list.length; ++i) {
      const id = list[i];
      try {
        const info = inputDevice.getDeviceInfoSync(id);
        if (info.isVirtual === true) continue;
        const sources = info.sources;
        if (sources !== undefined && sources !== null) {
          for (let s = 0; s < sources.length; ++s) {
            const src = sources[s];
            if (src === 'mouse' || src === 'trackball') {
              hasMouse = true;
            } else if (src === 'touchpad') {
              hasTouchpad = true;
            } else if (src === 'touchscreen') {
              hasTouch = true;
            }
          }
        }
        // Alphabetic physical keyboard check aligned with the previous
        // KeyboardDetector behaviour.
        try {
          if (inputDevice.getKeyboardTypeSync(id) ===
              inputDevice.KeyboardType.ALPHABETIC_KEYBOARD) {
            hasKeyboard = true;
          }
        } catch (_e) {
        }
      } catch (_e) {
        // Fallback when device info cannot be read: keep the old keyboard check.
        try {
          if (inputDevice.getKeyboardTypeSync(id) ===
              inputDevice.KeyboardType.ALPHABETIC_KEYBOARD) {
            hasKeyboard = true;
          }
        } catch (_e2) {
        }
      }
    }
    gHasPhysicalKeyboard = hasKeyboard;
    gPresence.keyboardPresent = hasKeyboard;
    gPresence.mousePresent = hasMouse;
    gPresence.touchpadPresent = hasTouchpad;
    gPresence.touchPresent = hasTouch;
    hilog.info(DOMAIN, TAG,
      'physical=%{public}d mouse=%{public}d touchpad=%{public}d touch=%{public}d devices=%{public}d',
      hasKeyboard ? 1 : 0, hasMouse ? 1 : 0, hasTouchpad ? 1 : 0,
      hasTouch ? 1 : 0, list.length);
  } catch (_e) {
    gHasPhysicalKeyboard = false;
    gPresence.keyboardPresent = false;
    gPresence.mousePresent = false;
    gPresence.touchpadPresent = false;
    gPresence.touchPresent = false;
    hilog.warn(DOMAIN, TAG, 'refresh failed, assuming no physical input devices');
  } finally {
    gRefreshing = false;
  }
  if (gPresenceListener !== null) {
    try {
      gPresenceListener();
    } catch (_e) {
    }
  }
}

/** Shared presence refresh for the system state collector. */
export async function refreshInputPresence(force: boolean = true): Promise<InputPresence> {
  await refresh(force);
  return getInputPresence();
}

export function initKeyboardDetector(): void {
  if (gMonitorStarted) return;
  gMonitorStarted = true;
  refresh(true).catch(() => {});
  try {
    inputDevice.on('change', () => {
      refresh(true).catch(() => {});
    });
  } catch (_e) {
    hilog.warn(DOMAIN, TAG, 'inputDevice.on(change) unavailable');
  }
}
