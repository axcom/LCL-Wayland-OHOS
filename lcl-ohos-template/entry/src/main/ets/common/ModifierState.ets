// Unified modifier-key handling for the Wayland XComponent pages.
//
// OHOS/ArkUI does not reliably deliver standalone modifier releases to a
// page once a popup/IME has focus.  Keep the props that do arrive, but take
// the modifier mask from the KeyEvent itself for every key: that is the
// authoritative state at that instant and prevents a stale Shift/Ctrl/Alt
// from contaminating subsequent keys.
import wlhost from 'libwlhost.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { MOD_SHIFT, MOD_CTRL, MOD_ALT } from './KeyMap';

const DOMAIN = 0x0000;
const TAG = 'LCLModifier';

// Alt is the only modifier with a persistent visual cue (TyControls paints
// mnemonic underlines from GetKeyState(VK_MENU)).  If its release is lost,
// arm a short lease and ask the compositor bridge to clear the state.
let gAltTimer: number = -1;

export function modsFromEvent(event: KeyEvent, shiftFallback: boolean,
                              ctrlFallback: boolean, altFallback: boolean): number {
  let mods = 0;
  try {
    if (event.getModifierKeyState !== undefined) {
      if (event.getModifierKeyState(['Shift'])) mods |= MOD_SHIFT;
      if (event.getModifierKeyState(['Ctrl'])) mods |= MOD_CTRL;
      if (event.getModifierKeyState(['Alt'])) mods |= MOD_ALT;
      return mods;
    }
  } catch (_e) {
    // API unavailable or the key names differ: fall back to the page's
    // tracked state below.
  }
  if (shiftFallback) mods |= MOD_SHIFT;
  if (ctrlFallback) mods |= MOD_CTRL;
  if (altFallback) mods |= MOD_ALT;
  return mods;
}

function armAltClear(): void {
  if (gAltTimer >= 0) clearTimeout(gAltTimer);
  gAltTimer = setTimeout(() => {
    gAltTimer = -1;
    try {
      wlhost.clearModifiers();
      hilog.info(DOMAIN, TAG, 'clear modifiers (alt lease)');
    } catch (_e) {}
  }, 400);
}

function cancelAltClear(): void {
  if (gAltTimer >= 0) {
    clearTimeout(gAltTimer);
    gAltTimer = -1;
  }
}

/** Call for every non-modifier key-down that is actually sent to the
  native side.  Alt-modified keys refresh the lease; a non-Alt key cancels
  it because napi.key already sends mods=0. */
export function noteAltUse(kc: number, mods: number, down: boolean): void {
  if (!down) return;
  if (kc === 2045 || kc === 2046) return;
  if ((mods & MOD_ALT) !== 0) armAltClear();
  else cancelAltClear();
}

/** Immediately drop all modifier state.  Used when a menu/popup closes or
  the app is shutting down, where no next key may ever arrive. */
export function clearModifiersNow(reason: string): void {
  cancelAltClear();
  try {
    wlhost.clearModifiers();
    hilog.info(DOMAIN, TAG, 'clear modifiers (%{public}s)', reason);
  } catch (_e) {}
}
