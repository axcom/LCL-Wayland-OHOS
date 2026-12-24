// Host command received from Pascal (liblclwayland) through
// wlhost.setHostCommandCallback().  Mirrors HostCommand in napi_init.cpp.
export interface HostCommand {
  type: number;
  reqId: number;
  x: number;
  y: number;
  offset: number;
  length: number;
  payload: string;
  data?: ArrayBuffer;
  // DnD / staging (bridge v6 extensions; internal HostCommand only).
  windowId?: number;
  sessionId?: number;
  extra?: string;
}

// Command type ids (keep in sync with kHostCmd* in napi_init.cpp).
export const HC_FILE_PICKER: number = 4;
export const HC_FILE_IO: number = 5;
export const HC_DRAG_START: number = 6;
export const HC_DND_STAGE: number = 7;

// File I/O sub-operations (keep in sync with C++ and Pascal TFileIoOp).
export enum FileIoOp {
  OPEN = 0,
  READ = 1,
  WRITE = 2,
  TRUNCATE = 3,
  FSYNC = 4,
  CLOSE = 5,
  STAT = 6,
  DELETE = 7
}
