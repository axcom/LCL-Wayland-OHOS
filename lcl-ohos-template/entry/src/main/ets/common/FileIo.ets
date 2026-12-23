// File I/O bridge for Pascal TOHOSFileStream (liblclwayland -> libwlhost -> ArkTS).
//
// Runs on the JS thread: each command is executed synchronously with fs.*Sync
// and the result is sent back immediately with wlhost.notifyFileIoResult; the
// Pascal thread blocks in HostFileIo() until that result arrives.
//
// Command fields (HostCommand, type = HC_FILE_IO):
//   x = FileIoOp (OPEN/READ/WRITE/TRUNCATE/FSYNC/CLOSE/STAT/DELETE)
//   y = argument (OPEN: OpenMode bitmask; READ/WRITE/TRUNCATE/FSYNC/CLOSE: handle id)
//   offset / length = file offset / length  payload = URI (OPEN/STAT/DELETE)
//   data = write payload ArrayBuffer
// Reply JSON: {"code":0,"errCode":0,"handle":1,"n":123,"size":456}
//   code = 0 ok, -2 error; READ adds data (ArrayBuffer with n bytes).

import fs from '@ohos.file.fs';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';
import { HostCommand, FileIoOp } from './HostCommand';

const DOMAIN = 0x0000;
const TAG = 'LCLFileIo';
const MAX_CHUNK_BYTES = 1024 * 1024;

// Open handles: handle id -> fs.File (one Pascal TOHOSFileStream each).
const openHandles: Map<number, fs.File> = new Map();
let nextHandleId: number = 1;

function reply(reqId: number, code: number, errCode: number,
  handle: number, n: number, size: number, data?: ArrayBuffer): void {
  const json: string =
    '{"code":' + code.toString() +
    ',"errCode":' + errCode.toString() +
    ',"handle":' + handle.toString() +
    ',"n":' + n.toString() +
    ',"size":' + size.toString() + '}';
  try {
    if (data !== undefined) {
      wlhost.notifyFileIoResult(reqId, json, data);
    } else {
      wlhost.notifyFileIoResult(reqId, json);
    }
  } catch (e) {
    hilog.error(DOMAIN, TAG,
      'reply failed req=%{public}d: %{public}s', reqId, JSON.stringify(e));
  }
}

function errorCodeOf(e: Object): number {
  const v: Object = (e as Record<string, Object>)['code'];
  return (typeof v === 'number') ? v as number : 0;
}

function fail(reqId: number, e: Object, where: string): void {
  const ec: number = errorCodeOf(e);
  hilog.error(DOMAIN, TAG, '%{public}s failed code=%{public}d: %{public}s',
    where, ec, JSON.stringify(e));
  reply(reqId, -2, ec, 0, 0, -1);
}

function fsizeFd(fd: number): number {
  try {
    return fs.statSync(fd).size;
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'statSync(fd) failed: %{public}s', JSON.stringify(e));
    return -1;
  }
}

function doOpen(cmd: HostCommand): void {
  const file: fs.File = fs.openSync(cmd.payload, cmd.y);
  const handle: number = nextHandleId++;
  openHandles.set(handle, file);
  const size: number = fsizeFd(file.fd);
  hilog.info(DOMAIN, TAG, 'open h=%{public}d fd=%{public}d mode=%{public}d size=%{public}d',
    handle, file.fd, cmd.y, size);
  reply(cmd.reqId, 0, 0, handle, 0, size);
}

function doRead(cmd: HostCommand): void {
  const file: fs.File | undefined = openHandles.get(cmd.y);
  if (file === undefined) {
    reply(cmd.reqId, -2, 0, cmd.y, 0, -1);
    return;
  }
  const want: number = cmd.length;
  if (want <= 0 || want > MAX_CHUNK_BYTES) {
    hilog.error(DOMAIN, TAG, 'read bad length=%{public}d', want);
    reply(cmd.reqId, -2, 0, cmd.y, 0, -1);
    return;
  }
  const buf: ArrayBuffer = new ArrayBuffer(want);
  const n: number = fs.readSync(file.fd, buf, { offset: cmd.offset, length: want });
  const out: ArrayBuffer = (n === want) ? buf : buf.slice(0, n);
  reply(cmd.reqId, 0, 0, cmd.y, n, fsizeFd(file.fd), out);
}

function doWrite(cmd: HostCommand): void {
  const file: fs.File | undefined = openHandles.get(cmd.y);
  if (file === undefined) {
    reply(cmd.reqId, -2, 0, cmd.y, 0, -1);
    return;
  }
  const data: ArrayBuffer = cmd.data ?? new ArrayBuffer(0);
  if (data.byteLength > MAX_CHUNK_BYTES) {
    hilog.error(DOMAIN, TAG, 'write bad length=%{public}d', data.byteLength);
    reply(cmd.reqId, -2, 0, cmd.y, 0, -1);
    return;
  }
  const n: number = fs.writeSync(file.fd, data,
    { offset: cmd.offset, length: data.byteLength });
  reply(cmd.reqId, 0, 0, cmd.y, n, fsizeFd(file.fd));
}

function doTruncate(cmd: HostCommand): void {
  const file: fs.File | undefined = openHandles.get(cmd.y);
  if (file === undefined) {
    reply(cmd.reqId, -2, 0, cmd.y, 0, -1);
    return;
  }
  fs.truncateSync(file.fd, cmd.length);
  reply(cmd.reqId, 0, 0, cmd.y, 0, fsizeFd(file.fd));
}

function doFsync(cmd: HostCommand): void {
  const file: fs.File | undefined = openHandles.get(cmd.y);
  if (file === undefined) {
    reply(cmd.reqId, -2, 0, cmd.y, 0, -1);
    return;
  }
  fs.fsyncSync(file.fd);
  reply(cmd.reqId, 0, 0, cmd.y, 0, fsizeFd(file.fd));
}

function doClose(cmd: HostCommand): void {
  const file: fs.File | undefined = openHandles.get(cmd.y);
  if (file === undefined) {
    reply(cmd.reqId, 0, 0, cmd.y, 0, -1);
    return;
  }
  fs.closeSync(file);
  openHandles.delete(cmd.y);
  reply(cmd.reqId, 0, 0, cmd.y, 0, -1);
}

function doStat(cmd: HostCommand): void {
  const st: fs.Stat = fs.statSync(cmd.payload);
  reply(cmd.reqId, 0, 0, 0, 0, st.size);
}

function doDelete(cmd: HostCommand): void {
  fs.unlinkSync(cmd.payload);
  reply(cmd.reqId, 0, 0, 0, 0, -1);
}

export class FileIo {
  static handleFileIo(cmd: HostCommand): void {
    try {
      switch (cmd.x) {
        case FileIoOp.OPEN:
          doOpen(cmd);
          break;
        case FileIoOp.READ:
          doRead(cmd);
          break;
        case FileIoOp.WRITE:
          doWrite(cmd);
          break;
        case FileIoOp.TRUNCATE:
          doTruncate(cmd);
          break;
        case FileIoOp.FSYNC:
          doFsync(cmd);
          break;
        case FileIoOp.CLOSE:
          doClose(cmd);
          break;
        case FileIoOp.STAT:
          doStat(cmd);
          break;
        case FileIoOp.DELETE:
          doDelete(cmd);
          break;
        default:
          hilog.error(DOMAIN, TAG, 'unknown fileio op=%{public}d req=%{public}d',
            cmd.x, cmd.reqId);
          reply(cmd.reqId, -2, 0, 0, 0, -1);
      }
    } catch (e) {
      fail(cmd.reqId, e as Object, 'fileio op' + cmd.x.toString());
    }
  }
}
