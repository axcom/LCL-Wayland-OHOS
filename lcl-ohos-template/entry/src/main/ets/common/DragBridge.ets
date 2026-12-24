// System drag-and-drop bridge (liblclwayland <-> ArkTS).
//
// Source: Pascal WLStartSystemDrag -> HostDragStart -> HostCommand type 6 ->
//         DragBridge.startDrag -> dragController.executeDrag.
// Target: XComponent allowDrop/onDrag* -> DragBridge.onEnter/Move/Leave/Drop ->
//         wlhost.notifyDragEvent/notifyDragDrop -> Pascal (queued, handled later
//         on the Pascal UI thread; onDrop never blocks the JS thread).

import { dragController } from '@kit.ArkUI';
import { unifiedDataChannel } from '@kit.ArkData';
import { fileUri } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';

const DOMAIN = 0x0000;
const TAG = 'LCLDrag';

// allowDrop 用字符串常量，避免不同 SDK 版本 UniformDataType 枚举成员名差异。
const ALLOW_DROP_TYPES: string[] = [
  'general.plain-text',
  'general.html',
  'general.hyperlink',
  'general.file',
  'general.folder',
  'general.image'
];

interface DragPoint {
  x: number;
  y: number;
}

interface DragStartPayload {
  text?: string;
  html?: string;
  files?: string[];
  uris?: string[];
  imagePaths?: string[];
  imageUris?: string[];
  folderPaths?: string[];
  folderUris?: string[];
  links?: DragStartLink[];
  actions?: number;
  default?: number;
  previewText?: string;
}

interface DragStartLink {
  url?: string;
  title?: string;
}

interface DragExtra {
  surfaceId?: number;
  actions?: number;
  default?: number;
  pointerId?: number;
}

interface DragWindowEntry {
  uiContext: UIContext;
  preview: () => void;
  lastPointerId: number;
}

interface DropRecord {
  type: string;
  textContent?: string;
  abstract?: string;
  htmlContent?: string;
  url?: string;
  description?: string;
  uri?: string;
}

interface SummaryTypeEntry {
  utd: string;
  size: number;
}

interface SummaryPayload {
  types: SummaryTypeEntry[];
  totalSize: number;
}

export class DragBridge {
  private static windows: Map<number, DragWindowEntry> = new Map();
  private static lastMoveSentAt: Map<number, number> = new Map();
  private static previewTexts: Map<number, string> = new Map();

  static registerWindow(windowId: number, uiContext: UIContext,
                        preview: () => void): void {
    if (windowId <= 0) return;
    const old = DragBridge.windows.get(windowId);
    const pointerId = old !== undefined ? old.lastPointerId : 0;
    DragBridge.windows.set(windowId, {
      uiContext: uiContext,
      preview: preview,
      lastPointerId: pointerId
    });
  }

  static unregisterWindow(windowId: number): void {
    DragBridge.windows.delete(windowId);
    DragBridge.lastMoveSentAt.delete(windowId);
    DragBridge.previewTexts.delete(windowId);
  }

  // Text shown in the system drag preview pill for DRAG_PREVIEW_BUILDER.
  static getPreviewText(windowId: number): string {
    const s = DragBridge.previewTexts.get(windowId);
    return (s !== undefined && s.length > 0) ? s : '...';
  }

  static notePointerId(windowId: number, pointerId: number): void {
    const e = DragBridge.windows.get(windowId);
    if (e !== undefined && pointerId >= 0 && pointerId <= 9) {
      e.lastPointerId = pointerId;
    }
  }

  static allowDropTypes(): string[] {
    return ALLOW_DROP_TYPES;
  }

  // ── Target side ───────────────────────────────────────────────────────

  static onEnter(windowId: number, ev: DragEvent, density: number,
                 blocked: boolean = false): void {
    if (blocked || !DragBridge.isEnabled(windowId)) {
      ev.setResult(DragResult.DROP_DISABLED);
      return;
    }
    ev.setResult(DragResult.DROP_ENABLED);
    DragBridge.forward(windowId, ev, density, 0);
  }

  static onMove(windowId: number, ev: DragEvent, density: number,
                blocked: boolean = false): void {
    if (blocked || !DragBridge.isEnabled(windowId)) {
      ev.setResult(DragResult.DROP_DISABLED);
      return;
    }
    ev.setResult(DragResult.DROP_ENABLED);
    const now = Date.now();
    const last = DragBridge.lastMoveSentAt.get(windowId) ?? 0;
    if (now - last >= 16) {
      DragBridge.lastMoveSentAt.set(windowId, now);
      DragBridge.forward(windowId, ev, density, 1);
    }
  }

  static onLeave(windowId: number): void {
    DragBridge.lastMoveSentAt.delete(windowId);
    if (!DragBridge.isEnabled(windowId)) return;
    try {
      wlhost.notifyDragEvent(windowId, 2, 0, 0, '');
    } catch (_e) {
    }
  }

  static onDrop(windowId: number, ev: DragEvent, density: number,
                blocked: boolean = false, inputReady: boolean = true): void {
    if (blocked || !inputReady || !DragBridge.isEnabled(windowId)) {
      ev.setResult(DragResult.DRAG_FAILED);
      return;
    }
    try {
      const pt = DragBridge.surfacePoint(windowId, ev, density);
      const records = ev.getData().getRecords();
      const json = DragBridge.serializeRecords(records);
      const ret: number = wlhost.notifyDragDrop(windowId, pt.x, pt.y, json);
      const accept = ((ret >> 8) & 0xFF) === 1;
      hilog.info(DOMAIN, TAG,
        'drop id=%{public}d pt=(%{public}d,%{public}d) bytes=%{public}d ret=%{public}d accept=%{public}d',
        windowId, pt.x, pt.y, json.length, ret, accept ? 1 : 0);
      ev.setResult(accept ? DragResult.DRAG_SUCCESSFUL : DragResult.DRAG_FAILED);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'onDrop failed id=%{public}d: %{public}s',
        windowId, JSON.stringify(e));
      ev.setResult(DragResult.DRAG_FAILED);
    }
  }

  private static isEnabled(windowId: number): boolean {
    if (windowId <= 0) return false;
    try {
      return wlhost.isDndEnabled(windowId);
    } catch (_e) {
      return false;
    }
  }

  private static forward(windowId: number, ev: DragEvent, density: number,
                         kind: number): void {
    try {
      const pt = DragBridge.surfacePoint(windowId, ev, density);
      const summary = DragBridge.serializeSummary(ev.getSummary());
      wlhost.notifyDragEvent(windowId, kind, pt.x, pt.y, summary);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'drag forward failed id=%{public}d kind=%{public}d: %{public}s',
        windowId, kind, JSON.stringify(e));
    }
  }

  // Surface-local physical pixels, matching the mouse/pointer pipeline.
  private static surfacePoint(windowId: number, ev: DragEvent,
                              density: number): DragPoint {
    // On OHOS 6.x (2in1 windowed mode) getDisplayX/Y and getWindowX/Y both
    // report window-local vp for drag events; multiplying the window-local
    // point by density gives the same surface-local physical pixels as the
    // mouse/touch path.  Do NOT subtract WindowRegistry.contentOriginFor:
    // that double-subtracts the window origin (verified on device).
    return {
      x: Math.round(ev.getWindowX() * density),
      y: Math.round(ev.getWindowY() * density)
    };
  }

  private static serializeSummary(s?: Summary): string {
    const types: SummaryTypeEntry[] = [];
    let total = 0;
    if (s !== undefined && s !== null) {
      const map: Record<string, number> = s.summary ?? {};
      const keys: string[] = Object.keys(map);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const n = Number(map[k]);
        types.push({ utd: k, size: Number.isFinite(n) ? n : 0 });
      }
      total = Number(s.totalSize ?? 0);
    }
    const payload: SummaryPayload = { types: types, totalSize: total };
    return JSON.stringify(payload);
  }

  private static serializeRecords(records: Array<unifiedDataChannel.UnifiedRecord>): string {
    const out: DropRecord[] = [];
    for (let i = 0; i < records.length; i++) {
      const r: unifiedDataChannel.UnifiedRecord = records[i];
      const rec: DropRecord = { type: r.getType() };
      if (r instanceof unifiedDataChannel.PlainText) {
        const x = r as unifiedDataChannel.PlainText;
        rec.textContent = x.textContent ?? '';
        rec.abstract = x.abstract ?? '';
      } else if (r instanceof unifiedDataChannel.HTML) {
        const x = r as unifiedDataChannel.HTML;
        rec.htmlContent = x.htmlContent ?? '';
        if (x.plainContent !== undefined && x.plainContent.length > 0 && x.plainContent.length <= 1048576) {
          rec.textContent = x.plainContent;
        }
      } else if (r instanceof unifiedDataChannel.Hyperlink) {
        const x = r as unifiedDataChannel.Hyperlink;
        rec.url = x.url ?? '';
        rec.description = x.description ?? '';
      } else if (r instanceof unifiedDataChannel.Image) {
        const x = r as unifiedDataChannel.Image;
        rec.uri = x.imageUri && x.imageUri.length > 0 ? x.imageUri : (x.uri ?? '');
      } else if (r instanceof unifiedDataChannel.Folder) {
        const x = r as unifiedDataChannel.Folder;
        rec.uri = x.uri ?? '';
      } else if (r instanceof unifiedDataChannel.Video) {
        const x = r as unifiedDataChannel.Video;
        rec.uri = x.uri ?? '';
      } else if (r instanceof unifiedDataChannel.Audio) {
        const x = r as unifiedDataChannel.Audio;
        rec.uri = x.uri ?? '';
      } else if (r instanceof unifiedDataChannel.File) {
        const x = r as unifiedDataChannel.File;
        rec.uri = x.uri ?? '';
      }
      // Unknown records keep only their UTD for application-defined handling.
      out.push(rec);
    }
    return JSON.stringify(out);
  }

  // ── Source side ───────────────────────────────────────────────────────

  static startDrag(windowId: number, sessionId: number,
                   dataJson: string, extraJson: string): void {
    const win = DragBridge.windows.get(windowId);
    if (win === undefined || sessionId <= 0) {
      DragBridge.endSession(sessionId, 2);
      return;
    }
    let ended = false;
    const finish = (code: number): void => {
      if (ended) return;
      ended = true;
      DragBridge.endSession(sessionId, code);
    };
    // Watchdog: if executeDrag's callback never fires, still end the Pascal
    // session so its staging state does not stay pending forever.
    const watchdog = setTimeout(() => finish(2), 180000);
    try {
      const data = JSON.parse(dataJson) as DragStartPayload;
      const extra = JSON.parse(extraJson) as DragExtra;
      DragBridge.previewTexts.set(windowId, DragBridge.buildPreviewText(data));
      const unified = new unifiedDataChannel.UnifiedData();

      if (data.text !== undefined && data.text.length > 0) {
        const rec = new unifiedDataChannel.PlainText();
        rec.textContent = data.text;
        rec.abstract = data.text.slice(0, 32);
        unified.addRecord(rec);
      }
      if (data.html !== undefined && data.html.length > 0) {
        const rec = new unifiedDataChannel.HTML();
        rec.htmlContent = data.html;
        unified.addRecord(rec);
      }
      if (data.links !== undefined) {
        for (let i = 0; i < data.links.length; i++) {
          const l = data.links[i];
          if (l.url === undefined || l.url.length === 0) continue;
          const rec = new unifiedDataChannel.Hyperlink();
          rec.url = l.url;
          rec.description = l.title ?? '';
          unified.addRecord(rec);
        }
      }
      if (data.files !== undefined) {
        for (let i = 0; i < data.files.length; i++) {
          const p = data.files[i];
          if (p.length === 0) continue;
          const rec = new unifiedDataChannel.File();
          rec.uri = DragBridge.pathToUri(p);
          unified.addRecord(rec);
        }
      }
      if (data.uris !== undefined) {
        for (let i = 0; i < data.uris.length; i++) {
          const u = data.uris[i];
          if (u.length === 0) continue;
          const rec = new unifiedDataChannel.File();
          rec.uri = u;
          unified.addRecord(rec);
        }
      }
      if (data.folderPaths !== undefined) {
        for (let i = 0; i < data.folderPaths.length; i++) {
          const p = data.folderPaths[i];
          if (p.length === 0) continue;
          const rec = new unifiedDataChannel.Folder();
          rec.uri = DragBridge.pathToUri(p);
          unified.addRecord(rec);
        }
      }
      if (data.folderUris !== undefined) {
        for (let i = 0; i < data.folderUris.length; i++) {
          const u = data.folderUris[i];
          if (u.length === 0) continue;
          const rec = new unifiedDataChannel.Folder();
          rec.uri = u;
          unified.addRecord(rec);
        }
      }
      if (data.imagePaths !== undefined) {
        for (let i = 0; i < data.imagePaths.length; i++) {
          const p = data.imagePaths[i];
          if (p.length === 0) continue;
          const rec = new unifiedDataChannel.Image();
          rec.imageUri = DragBridge.pathToUri(p);
          rec.uri = rec.imageUri;
          unified.addRecord(rec);
        }
      }
      if (data.imageUris !== undefined) {
        for (let i = 0; i < data.imageUris.length; i++) {
          const u = data.imageUris[i];
          if (u.length === 0) continue;
          const rec = new unifiedDataChannel.Image();
          rec.imageUri = u;
          rec.uri = u;
          unified.addRecord(rec);
        }
      }

      if (unified.getRecords().length === 0) {
        clearTimeout(watchdog);
        finish(2);
        return;
      }

      let pointerId = win.lastPointerId;
      if (extra.pointerId !== undefined && extra.pointerId >= 0 && extra.pointerId <= 9) {
        pointerId = extra.pointerId;
      }
      const info: dragController.DragInfo = {
        pointerId: pointerId,
        data: unified,
        extraParams: JSON.stringify({
          session: sessionId,
          actions: data.actions ?? extra.actions ?? 1,
          default: data.default ?? extra.default ?? 1
        })
      };
      hilog.info(DOMAIN, TAG,
        'executeDrag sid=%{public}d window=%{public}d records=%{public}d pointer=%{public}d preview=%{public}s',
        sessionId, windowId, unified.getRecords().length, pointerId,
        DragBridge.getPreviewText(windowId));
      win.uiContext.getDragController().executeDrag(win.preview, info, (err, res) => {
        clearTimeout(watchdog);
        if (err) {
          const be = err as BusinessError;
          hilog.warn(DOMAIN, TAG,
            'executeDrag err sid=%{public}d code=%{public}d msg=%{public}s',
            sessionId, be.code ? be.code : -1, be.message ? be.message : '');
          finish(2);
          return;
        }
        const r = res !== undefined && res !== null && res.event !== undefined
          ? res.event.getResult() : DragResult.DRAG_CANCELED;
        const code = (r === DragResult.DRAG_SUCCESSFUL) ? 1
          : (r === DragResult.DRAG_FAILED) ? 0 : 2;
        finish(code);
      });
    } catch (e) {
      clearTimeout(watchdog);
      hilog.error(DOMAIN, TAG, 'startDrag failed sid=%{public}d: %{public}s',
        sessionId, JSON.stringify(e));
      finish(2);
    }
  }

  private static firstLine(s: string): string {
    let t = s.trim();
    const p = t.indexOf('\n');
    if (p >= 0) t = t.substring(0, p).trim();
    const r = t.indexOf('\r');
    if (r >= 0) t = t.substring(0, r).trim();
    return t;
  }

  private static baseName(p: string): string {
    let s = p;
    const q = s.lastIndexOf('/');
    if (q >= 0) s = s.substring(q + 1);
    try {
      return decodeURIComponent(s);
    } catch (_e) {
      return s;
    }
  }

  private static buildPreviewText(data: DragStartPayload): string {
    let s = '';
    if (data.previewText !== undefined && data.previewText.trim().length > 0) {
      s = DragBridge.firstLine(data.previewText);
    }
    if (s.length === 0 && data.text !== undefined && data.text.trim().length > 0) {
      s = DragBridge.firstLine(data.text);
    }
    const files: string[] = [];
    if (data.files !== undefined) {
      for (let i = 0; i < data.files.length; i++) files.push(data.files[i]);
    }
    if (data.folderPaths !== undefined) {
      for (let i = 0; i < data.folderPaths.length; i++) files.push(data.folderPaths[i]);
    }
    if (s.length === 0 && files.length > 0) {
      s = DragBridge.baseName(files[0]);
      if (files.length > 1) s = s + ' +' + (files.length - 1).toString();
    }
    if (s.length === 0 && data.links !== undefined && data.links.length > 0) {
      const l = data.links[0];
      s = (l.title !== undefined && l.title.length > 0) ? l.title : (l.url ?? '');
    }
    if (s.length === 0 && data.uris !== undefined && data.uris.length > 0) {
      s = DragBridge.baseName(data.uris[0]);
      if (data.uris.length > 1) s = s + ' +' + (data.uris.length - 1).toString();
    }
    if (s.length === 0 && data.imagePaths !== undefined && data.imagePaths.length > 0) {
      s = DragBridge.baseName(data.imagePaths[0]);
    }
    if (s.length === 0 && data.imageUris !== undefined && data.imageUris.length > 0) {
      s = DragBridge.baseName(data.imageUris[0]);
    }
    if (s.length === 0 && data.folderUris !== undefined && data.folderUris.length > 0) {
      s = DragBridge.baseName(data.folderUris[0]);
    }
    if (s.length === 0 && data.html !== undefined) {
      s = DragBridge.firstLine(data.html.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' '));
    }
    if (s.length === 0) s = '...';
    if (s.length > 40) s = s.substring(0, 40) + '...';
    return s;
  }

  private static pathToUri(p: string): string {
    if (p.startsWith('file://')) return p;
    try {
      return new fileUri.FileUri(p).toString();
    } catch (_e) {
      return p;
    }
  }

  private static endSession(sessionId: number, code: number): void {
    if (sessionId <= 0) return;
    try {
      wlhost.notifyDragEnd(sessionId, code);
    } catch (_e) {
    }
  }
}
