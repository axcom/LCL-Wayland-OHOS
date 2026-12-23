// Bridge between the embedded Wayland text-input-v3 protocol and the OHOS
// input method framework.  The Pascal LCL widgetset already handles
// preedit/commit/delete; this file only attaches a system IME client and
// forwards committed text/backspace to libwlhost.
import { inputMethod } from '@kit.IMEKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';
import { hasPhysicalKeyboard, initKeyboardDetector } from './KeyboardDetector';

const DOMAIN = 0x0000;
const TAG = 'LCLIme';

// InputMethodController command-mode callbacks.  Registered once per process,
// after the first successful attach (before attach they are not delivered).
let gCtl: inputMethod.InputMethodController | null = null;
let gAttached: boolean = false;
let gAttaching: boolean = false;
let gAttachId: number = 0;
let gAttachType: number = -1;
let gListeners: boolean = false;
let gActiveId: number = 0;
let gActiveType: number = -1;
let gDesiredId: number = 0;
let gGeneration: number = 0;
let gQueue: Promise<void> = Promise.resolve();
let gControllerInitStarted: boolean = false;
let gLastInsertAt: number = 0;
let gLastInsertText: string = '';
let gLastDeleteAt: number = 0;
let gLastDeleteKind: number = 0;   // 1=deleteLeft, 2=deleteRight
let gLastEnterAt: number = 0;

function controller(): inputMethod.InputMethodController {
  if (gCtl === null) {
    const t0 = Date.now();
    gCtl = inputMethod.getController();
    hilog.info(DOMAIN, TAG, 'controller ready %{public}dms', Date.now() - t0);
  }
  return gCtl;
}

// IME Kit promises can stay pending while the input-method service is
// starting or wedged.  Never let that block the serialized queue forever;
// log which step timed out so a device-side repro identifies it.
function withTimeout<T>(task: Promise<T>, ms: number, what: string): Promise<T> {
  return new Promise<T>((resolve: (v: T) => void, reject: (e: Error) => void) => {
    let settled: boolean = false;
    const timer: number = setTimeout(() => {
      if (settled) return;
      settled = true;
      hilog.warn(DOMAIN, TAG, '%{public}s timeout after %{public}dms', what, ms);
      reject(new Error(what + ' timeout'));
    }, ms);
    task.then((v: T) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(v);
    }).catch((e: Error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(e);
    });
  });
}

function mapTextInputType(purpose: number): inputMethod.TextInputType {
  switch (purpose) {
    case 2:  // digits
    case 3:  // number
      return inputMethod.TextInputType.NUMBER;
    case 4:  // phone
      return inputMethod.TextInputType.PHONE;
    case 5:  // url
      return inputMethod.TextInputType.URL;
    case 6:  // email
      return inputMethod.TextInputType.EMAIL_ADDRESS;
    case 8:  // password
      return inputMethod.TextInputType.VISIBLE_PASSWORD;
    case 9:  // pin
      return inputMethod.TextInputType.NUMBER_PASSWORD;
    case 12: // datetime
      return inputMethod.TextInputType.DATETIME;
    default:
      return inputMethod.TextInputType.TEXT;
  }
}

function registerListeners(ctl: inputMethod.InputMethodController): void {
  if (gListeners) return;
  gListeners = true;

  ctl.on('insertText', (text: string) => {
    if (gActiveId <= 0 || text.length === 0) return;
    try { wlhost.imeCommit(gActiveId, text); } catch (_e) {}
    gLastInsertAt = Date.now();
    gLastInsertText = text;
    hilog.info(DOMAIN, TAG, 'insertText id=%{public}d text=%{public}s',
               gActiveId, text);
  });

  ctl.on('deleteLeft', (n: number) => {
    if (gActiveId <= 0) return;
    // Use a real Backspace key instead of delete_surrounding_text: the
    // protocol delete needs a byte offset, and the surrounding-text snapshot
    // can be stale after the user clicks/moves the caret.  LCL already knows
    // its real caret and selection.
    const count: number = n > 0 ? n : 1;
    for (let i = 0; i < count; ++i) {
      try {
        wlhost.key(gActiveId, 14, true, 0);
        wlhost.key(gActiveId, 14, false, 0);
      } catch (_e) {}
    }
    gLastDeleteAt = Date.now();
    gLastDeleteKind = 1;
    hilog.info(DOMAIN, TAG, 'deleteLeft id=%{public}d n=%{public}d', gActiveId, count);
  });

  ctl.on('deleteRight', (n: number) => {
    if (gActiveId <= 0) return;
    // Delete key: evdev 111.
    const count: number = n > 0 ? n : 1;
    for (let i = 0; i < count; ++i) {
      try {
        wlhost.key(gActiveId, 111, true, 0);
        wlhost.key(gActiveId, 111, false, 0);
      } catch (_e) {}
    }
    gLastDeleteAt = Date.now();
    gLastDeleteKind = 2;
    hilog.info(DOMAIN, TAG, 'deleteRight id=%{public}d n=%{public}d', gActiveId, count);
  });

  ctl.on('sendFunctionKey', (_fk: inputMethod.FunctionKey) => {
    if (gActiveId <= 0) return;
    gLastEnterAt = Date.now();
    // Enter: evdev 28.  Send down/up so LCL sees a complete key event.
    try {
      wlhost.key(gActiveId, 28, true, 0);
      wlhost.key(gActiveId, 28, false, 0);
    } catch (_e) {}
    hilog.info(DOMAIN, TAG, 'sendFunctionKey id=%{public}d', gActiveId);
  });
}

function attachFor(id: number, win: window.Window, density: number,
                   inputType: inputMethod.TextInputType,
                   cursorX: number, cursorY: number,
                   cursorW: number, cursorH: number,
                   originX?: number, originY?: number): void {
  if (gDesiredId !== id) return;
  const gen: number = ++gGeneration;
  gQueue = gQueue.then(() => performAttach(
    gen, id, win, density, inputType,
    cursorX, cursorY, cursorW, cursorH, originX, originY,
  )).catch((_e: Error) => {
    // performAttach already logged; keep the queue alive.
  });
}

// Serialized so stopInputSession/attach pairs can never overlap.  A newer
// focus request bumps gGeneration and the older queued step exits before
// touching the controller.
async function performAttach(idGen: number, id: number, win: window.Window,
                             density: number,
                             inputType: inputMethod.TextInputType,
                             cursorX: number, cursorY: number,
                             cursorW: number, cursorH: number,
                             originX?: number, originY?: number): Promise<void> {
  if (idGen !== gGeneration || gDesiredId !== id) return;
  gAttaching = true;
  gAttachId = id;
  gAttachType = inputType;
  const showKeyboard: boolean = !hasPhysicalKeyboard();
  const t0: number = Date.now();
  hilog.info(DOMAIN, TAG, 'attach begin id=%{public}d soft=%{public}d',
             id, showKeyboard ? 1 : 0);
  try {
    const ctl = controller();
    if (gAttached) {
      try {
        await withTimeout(ctl.stopInputSession(), 2000, 'stopInputSession');
        hilog.info(DOMAIN, TAG, 'stop ok id=%{public}d elapsed=%{public}dms',
                   id, Date.now() - t0);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'stop failed id=%{public}d: %{public}s',
                   id, JSON.stringify(e));
      }
      gAttached = false;
      gActiveId = 0;
      gActiveType = -1;
    }
    if (idGen !== gGeneration || gDesiredId !== id) return;

    const props = win.getWindowProperties();
    // originX/originY identify the Wayland window that owns the control
    // (a subwindow); windowId still names the host window used for the IME
    // session.  Attaching IME to a subwindow ID is what can stall on device.
    const baseLeft: number = originX !== undefined ? originX : props.windowRect.left;
    const baseTop: number = originY !== undefined ? originY : props.windowRect.top;
    const cfg: inputMethod.TextConfig = {
      inputAttribute: {
        textInputType: inputType,
        enterKeyType: inputMethod.EnterKeyType.NEWLINE
      },
      windowId: props.id,
      cursorInfo: {
        left: baseLeft + Math.round(cursorX * density),
        top: baseTop + Math.round(cursorY * density),
        width: Math.max(1, Math.round(cursorW * density)),
        height: Math.max(1, Math.round(cursorH * density))
      }
    };

    await withTimeout(ctl.attach(showKeyboard, cfg), 8000, 'attach');
    if (idGen !== gGeneration || gDesiredId !== id) {
      // Focus moved while the system was attaching; do not keep a session
      // for the previous field.
      try { await ctl.stopInputSession(); } catch (_e) {}
      return;
    }
    gAttached = true;
    gActiveId = id;
    gActiveType = inputType;
    registerListeners(ctl);
    hilog.info(DOMAIN, TAG,
               'attach OK id=%{public}d type=%{public}d soft=%{public}d elapsed=%{public}dms',
               id, inputType, showKeyboard ? 1 : 0, Date.now() - t0);
    if (showKeyboard) {
      // attach(true) alone does not re-show the panel when focus moved to a
      // subwindow (the previous session's hide won the race).  Ask once
      // explicitly; harmless when the panel is already visible.
      try {
        await withTimeout(ctl.showTextInput(), 2000, 'showTextInput');
        hilog.info(DOMAIN, TAG, 'showTextInput OK id=%{public}d', id);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'showTextInput failed id=%{public}d: %{public}s',
                   id, JSON.stringify(e));
      }
    }
  } catch (e) {
    gAttached = false;
    gActiveId = 0;
    gActiveType = -1;
    hilog.error(DOMAIN, TAG, 'attach failed id=%{public}d elapsed=%{public}dms: %{public}s',
                id, Date.now() - t0, JSON.stringify(e));
  } finally {
    if (idGen === gGeneration) gAttaching = false;
  }
}

export class ImeBridge {
  static init(): void {
    initKeyboardDetector();
    if (!gControllerInitStarted) {
      gControllerInitStarted = true;
      // Warm the controller before the first edit focus.  Deferred so page
      // construction can finish; the log tells us if getController() itself
      // is the call that stalls on a device.
      setTimeout(() => {
        try {
          controller();
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'controller init failed: %{public}s',
                     JSON.stringify(e));
        }
      }, 0);
    }
  }

  static enable(id: number, win: window.Window, density: number,
                purpose: number, hint: number,
                cursorX: number, cursorY: number,
                cursorW: number, cursorH: number,
                originX?: number, originY?: number): void {
    ImeBridge.init();
    const inputType = mapTextInputType(purpose);
    gDesiredId = id;
    if (gAttached && gActiveId === id && gActiveType === inputType) {
      // Same field: keep the current session.  Cursor movement is handled by
      // the system IME's own composition UI in command mode.
      return;
    }
    if (gAttaching && gAttachId === id && gAttachType === inputType) {
      // Focus notifications for the same field can arrive twice (mouse
      // press + text-input enter); one attach is enough.
      return;
    }
    if (hint === 512) {
      hilog.info(DOMAIN, TAG, 'multiline hint (LCL edit is single-line)');
    }
    const pxDensity = density > 0.1 ? density : 1.0;
    attachFor(id, win, pxDensity, inputType,
              cursorX, cursorY, cursorW, cursorH, originX, originY);
  }

  static disable(id: number): void {
    if (id !== gDesiredId && id !== gActiveId) return;
    gDesiredId = 0;
    // A pending attach may complete after this disable; let a later focus
    // request queue a fresh attach instead of being suppressed by the
    // stale gAttaching flag.
    gAttaching = false;
    const wasActive = gActiveId;
    gActiveId = 0;
    gActiveType = -1;
    const gen: number = ++gGeneration;
    gQueue = gQueue.then(async () => {
      if (gen !== gGeneration) return;
      try {
        const ctl = controller();
        // stopInputSession ends the client session; hideTextInput asks the
        // system to put the soft keyboard away (no-op if it was never shown).
        ctl.hideTextInput().catch(() => {});
        if (gAttached) {
          await withTimeout(ctl.stopInputSession(), 2000, 'stopInputSession');
          hilog.info(DOMAIN, TAG, 'stop session id=%{public}d', wasActive);
        }
        gAttached = false;
      } catch (e) {
        gAttached = false;
        hilog.warn(DOMAIN, TAG, 'disable id=%{public}d failed: %{public}s',
                   id, JSON.stringify(e));
      }
    }).catch((_e: Error) => {
      // disable never blocks a later focus request.
    });
  }

  static shutdown(): void {
    ImeBridge.disable(gDesiredId > 0 ? gDesiredId : gActiveId);
  }

  // Physical-key dedup: the IME may deliver insertText/deleteLeft and the
  // XComponent may also see the corresponding key event.  The key handlers
  // consult these helpers before forwarding to Wayland.
  static consumedChar(uni: number): boolean {
    return uni > 0 && Date.now() - gLastInsertAt < 150 &&
      gLastInsertText.indexOf(String.fromCharCode(uni)) >= 0;
  }

  static consumedDelete(kc: number): boolean {
    if (kc !== 2055 && kc !== 2071) return false;
    if (Date.now() - gLastDeleteAt >= 250) return false;
    return (kc === 2055 && gLastDeleteKind === 1) ||
      (kc === 2071 && gLastDeleteKind === 2);
  }

  static consumedEnter(): boolean {
    return Date.now() - gLastEnterAt < 150;
  }
}
