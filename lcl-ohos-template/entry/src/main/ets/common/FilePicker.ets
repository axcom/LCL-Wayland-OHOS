// System file picker bridge (Pascal TCDWSFileDialog.ShowModal -> libwlhost -> ArkTS).
//
// Four system pickers (no permission needed; launched by FileManager / Gallery):
//   type 0 Document     -> picker.DocumentViewPicker.select
//   type 1 Photo/Video  -> photoAccessHelper.PhotoViewPicker
//   type 2 Audio        -> picker.AudioViewPicker
//   type 3 DocumentSave -> picker.DocumentViewPicker.save (returns writable URI)
//
// Pascal waits on the UI thread (WLSystemPump) for the queued event:
//   {"uris":[...],"code":0}   success
//   {"uris":[],"code":-1}     user canceled
//   {"uris":[],"code":-2}     error / busy / context missing
// Exactly one notifyFilePickerResult is sent for every accepted request.

import { picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';

const DOMAIN = 0x0000;
const TAG = 'LCLPicker';

let pickerBusy: boolean = false;

function notifyResult(reqId: number, uris: string[], code: number): boolean {
  const result: string = JSON.stringify({ uris: uris, code: code } as PickerResult);
  try {
    return wlhost.notifyFilePickerResult(reqId, result);
  } catch (e) {
    hilog.error(DOMAIN, TAG,
      'notifyResult failed req=%{public}d: %{public}s', reqId, JSON.stringify(e));
    return false;
  }
}

interface PickerResult {
  uris: string[];
  code: number;
}

function optNumber(opts: Record<string, Object>, key: string): number {
  const v: Object | undefined = opts[key];
  return (typeof v === 'number') ? v as number : 0;
}

function optString(opts: Record<string, Object>, key: string): string {
  const v: Object | undefined = opts[key];
  return (typeof v === 'string') ? v as string : '';
}

function optStringArray(opts: Record<string, Object>, key: string): string[] {
  const v: Object | undefined = opts[key];
  if (!Array.isArray(v)) {
    return [];
  }
  const out: string[] = [];
  const arr: Object[] = v as Object[];
  for (let i = 0; i < arr.length; i++) {
    const item: Object = arr[i];
    if (typeof item === 'string') {
      out.push(item as string);
    }
  }
  return out;
}

function parseOpts(json: string): Record<string, Object> {
  if (json.length === 0) {
    return {};
  }
  try {
    const parsed = JSON.parse(json) as Record<string, Object> | null;
    if (parsed === null || parsed === undefined) {
      return {};
    }
    return parsed;
  } catch (_e) {
    return {};
  }
}

function cancelOrError(e: Object): number {
  const rec = e as Record<string, Object>;
  const codeObj: Object | undefined = rec['code'];
  const msgObj: Object | undefined = rec['message'];
  const ec: number = (typeof codeObj === 'number') ? codeObj as number : 0;
  const msg: string = (typeof msgObj === 'string') ? msgObj as string : JSON.stringify(e);
  if (ec === 13900042 || ec === 13900015 ||
      msg.includes('cancel') || msg.includes('Cancel')) {
    hilog.info(DOMAIN, TAG, 'picker canceled code=%{public}d msg=%{public}s', ec, msg);
    return -1;
  }
  hilog.error(DOMAIN, TAG, 'picker failed code=%{public}d msg=%{public}s', ec, msg);
  return -2;
}

export async function showFilePicker(
  context: common.Context,
  reqId: number,
  pickerType: number,
  optsJson: string
): Promise<void> {
  if (pickerBusy) {
    hilog.warn(DOMAIN, TAG, 'picker busy req=%{public}d', reqId);
    notifyResult(reqId, [], -2);
    return;
  }
  pickerBusy = true;
  try {
    const opts: Record<string, Object> = parseOpts(optsJson);
    const max: number = optNumber(opts, 'max');
    const suffixes: string[] = optStringArray(opts, 'suffix');
    const mime: string = optString(opts, 'mime');
    const name: string = optString(opts, 'name');
    let uris: string[] = [];
    let code: number = 0;

    try {
      if (pickerType === 0) {
        const p: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
        const so: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
        if (suffixes.length > 0) {
          so.fileSuffixFilters = suffixes;
        }
        if (max > 0) {
          so.maxSelectNumber = max;
        }
        so.selectMode = picker.DocumentSelectMode.FILE;
        hilog.info(DOMAIN, TAG, 'document picker req=%{public}d max=%{public}d',
          reqId, max);
        const r: string[] = await p.select(so);
        uris = r ?? [];
      } else if (pickerType === 1) {
        const p: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
        const so: photoAccessHelper.PhotoSelectOptions =
          new photoAccessHelper.PhotoSelectOptions();
        if (mime === 'video') {
          so.MIMEType = photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE;
        } else if (mime === 'image') {
          so.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
        } else {
          so.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
        }
        if (max > 0) {
          so.maxSelectNumber = max;
        }
        hilog.info(DOMAIN, TAG, 'photo picker req=%{public}d mime=%{public}s',
          reqId, mime.length > 0 ? mime : 'image_video');
        const r: photoAccessHelper.PhotoSelectResult = await p.select(so);
        uris = r.photoUris ?? [];
      } else if (pickerType === 2) {
        const p: picker.AudioViewPicker = new picker.AudioViewPicker(context);
        const so: picker.AudioSelectOptions = new picker.AudioSelectOptions();
        if (max > 0) {
          so.maxSelectNumber = max;
        }
        hilog.info(DOMAIN, TAG, 'audio picker req=%{public}d max=%{public}d', reqId, max);
        const r: string[] = await p.select(so);
        uris = r ?? [];
      } else if (pickerType === 3) {
        const p: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
        const so: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
        if (suffixes.length > 0) {
          so.fileSuffixChoices = suffixes;
        }
        so.newFileNames = [name.length > 0 ? name : 'untitled'];
        hilog.info(DOMAIN, TAG, 'document save picker req=%{public}d name=%{public}s',
          reqId, name);
        const r: string[] = await p.save(so);
        uris = r ?? [];
      } else {
        hilog.error(DOMAIN, TAG, 'unknown picker type=%{public}d req=%{public}d',
          pickerType, reqId);
        code = -2;
      }
    } catch (e) {
      code = cancelOrError(e as Object);
      uris = [];
    }
    // Some picker APIs (API 24 DocumentViewPicker.select/save, AudioViewPicker)
    // resolve with an empty list instead of rejecting when the user cancels.
    // Normalize that to the cancel code -1 so Pascal reports mrCancel rather
    // than an empty success.
    if (code === 0 && uris.length === 0) {
      hilog.info(DOMAIN, TAG, 'picker empty result req=%{public}d -> canceled', reqId);
      code = -1;
    }
    notifyResult(reqId, uris, code);
  } catch (e) {
    hilog.error(DOMAIN, TAG, 'picker outer failure req=%{public}d: %{public}s',
      reqId, JSON.stringify(e));
    notifyResult(reqId, [], -2);
  } finally {
    pickerBusy = false;
  }
}
