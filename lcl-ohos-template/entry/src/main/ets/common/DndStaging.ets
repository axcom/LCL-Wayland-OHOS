// Drop-URI staging (files and folders) requested by Pascal's staging worker
// through the standalone wlhost_dnd_stage export.
//
// HostCommand type 7:
//   reqId   : Pascal staging request id
//   payload : source URI (file://docs/..., file://media/..., or sandbox path)
//   extra   : {"dest":"<absolute cache path>","isDir":true|false}
// Result: wlhost.notifyDndStageResult(reqId, '{"code":0|-2,"errCode":...}').

import fs from '@ohos.file.fs';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';
import { HostCommand } from './HostCommand';

const DOMAIN = 0x0000;
const TAG = 'LCLDndStage';

interface StageDest {
  dest?: string;
  isDir?: boolean;
}

function errorCodeOf(e: Object): number {
  const v: Object = (e as Record<string, Object>)['code'];
  return (typeof v === 'number') ? v as number : 0;
}

function reply(reqId: number, code: number, errCode: number): void {
  if (reqId <= 0) return;
  const json: string = '{"code":' + code.toString() +
    ',"errCode":' + errCode.toString() + '}';
  try {
    wlhost.notifyDndStageResult(reqId, json);
  } catch (e) {
    hilog.error(DOMAIN, TAG, 'reply failed req=%{public}d: %{public}s',
      reqId, JSON.stringify(e));
  }
}

async function ensureParentDir(dest: string): Promise<void> {
  const slash: number = dest.lastIndexOf('/');
  if (slash <= 0) return;
  const parent: string = dest.substring(0, slash);
  try {
    await fs.mkdir(parent, true);
  } catch (_e) {
    // Already exists (or created by a concurrent request); copyFile will
    // surface a real permission/path problem.
  }
}

// Copy through file descriptors: fs.open accepts picker / file:// URIs, while
// fs.copyFile(src, dest) only handles plain paths on current OHOS releases.
async function copyUriToPath(uri: string, dest: string): Promise<void> {
  const src: fs.File = await fs.open(uri, fs.OpenMode.READ_ONLY);
  let dst: fs.File | undefined = undefined;
  try {
    dst = await fs.open(dest, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE);
    let offset = 0;
    while (true) {
      const buf: ArrayBuffer = new ArrayBuffer(1024 * 1024);
      const n: number = await fs.read(src.fd, buf, { offset: offset, length: buf.byteLength });
      if (n <= 0) break;
      const chunk: ArrayBuffer = (n === buf.byteLength) ? buf : buf.slice(0, n);
      let written = 0;
      while (written < n) {
        const part: ArrayBuffer = (written === 0) ? chunk : chunk.slice(written, n);
        const w: number = await fs.write(dst.fd, part, { offset: offset + written, length: part.byteLength });
        if (w <= 0) throw new Error('short write');
        written += w;
      }
      offset += n;
    }
  } finally {
    if (dst !== undefined) {
      try { await fs.close(dst); } catch (_e) {}
    }
    try { await fs.close(src); } catch (_e) {}
  }
}

// fs.listFile/stat accept plain paths, not file:// URIs, on current releases.
// Opening the directory through its URI and addressing entries through
// /proc/self/fd/<fd> keeps the URI permission grant while giving the fs APIs
// a path they can traverse (Linux magic-link semantics).
async function stageDir(uri: string, dest: string): Promise<void> {
  const dir: fs.File = await fs.open(uri, fs.OpenMode.READ_ONLY);
  try {
    const fdPath: string = '/proc/self/fd/' + dir.fd.toString();
    await fs.mkdir(dest, true);
    const names: string[] = await fs.listFile(fdPath);
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (name.length === 0 || name === '.' || name === '..') continue;
      if (name.indexOf('/') >= 0) continue;
      const childSrc: string = fdPath + '/' + name;
      const childDest: string = dest + '/' + name;
      const st: fs.Stat = await fs.stat(childSrc);
      if (st.isDirectory()) {
        await stageDir(childSrc, childDest);
      } else {
        await copyUriToPath(childSrc, childDest);
      }
    }
  } finally {
    try { await fs.close(dir); } catch (_e) {}
  }
}

export class DndStaging {
  static handleCommand(cmd: HostCommand): void {
    DndStaging.stage(cmd.reqId, cmd.payload ?? '', cmd.extra ?? '').catch((e: Object) => {
      const ec: number = errorCodeOf(e);
      hilog.warn(DOMAIN, TAG, 'stage failed req=%{public}d code=%{public}d: %{public}s',
        cmd.reqId, ec, JSON.stringify(e));
      reply(cmd.reqId, -2, ec);
    });
  }

  private static async stage(reqId: number, uri: string, extra: string): Promise<void> {
    if (reqId <= 0 || uri.length === 0 || extra.length === 0) {
      reply(reqId, -2, 0);
      return;
    }
    let parsed: StageDest;
    try {
      parsed = JSON.parse(extra) as StageDest;
    } catch (_e) {
      reply(reqId, -2, 0);
      return;
    }
    const dest: string = parsed.dest ?? '';
    const isDir: boolean = parsed.isDir === true;
    if (dest.length === 0 || dest.charAt(0) !== '/') {
      reply(reqId, -2, 0);
      return;
    }
    try {
      await ensureParentDir(dest);
      if (isDir) {
        await stageDir(uri, dest);
      } else {
        await copyUriToPath(uri, dest);
      }
      hilog.info(DOMAIN, TAG, 'stage ok req=%{public}d dir=%{public}d dest=%{public}s',
        reqId, isDir ? 1 : 0, dest);
      reply(reqId, 0, 0);
    } catch (e) {
      const ec: number = errorCodeOf(e as Object);
      hilog.warn(DOMAIN, TAG, 'stage error req=%{public}d dir=%{public}d code=%{public}d: %{public}s',
        reqId, isDir ? 1 : 0, ec, JSON.stringify(e));
      reply(reqId, -2, ec);
    }
  }
}
