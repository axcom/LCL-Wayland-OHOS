// Want v2 payload construction, parameters sanitization and launch info
// strings for setLaunchInfo / APP_ARGS macro substitution.
import { AbilityConstant, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { publishWantEnvelope } from './LclSystemState';

const DOMAIN = 0x0000;
const TAG = 'LCLWant';

const MAX_PARAM_DEPTH: number = 4;
const MAX_PARAM_KEYS: number = 64;
const MAX_PARAM_ARRAY: number = 64;
const MAX_PARAM_STRING_BYTES: number = 4096;
const MAX_PARAM_TOTAL_BYTES: number = 16 * 1024;
const MAX_ENTITIES: number = 64;

export interface LaunchInfoStrings {
  deviceId: string;
  bundleName: string;
  moduleName: string;
  abilityName: string;
  uri: string;
  type: string;
  action: string;
  entitiesJson: string;
  flagsText: string;
}

interface SanitizeState {
  totalKeys: number;
  seen: Set<Object>;
}

interface SanitizeResult {
  keep: boolean;
  value: Object | null;
}

interface SanitizeParamsResult {
  value: Record<string, Object | null>;
  omitted: boolean;
}

function dropValue(): SanitizeResult {
  return { keep: false, value: null };
}

function keepValue(value: Object | null): SanitizeResult {
  return { keep: true, value: value };
}

function utf8ByteLength(s: string): number {
  let bytes = 0;
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < s.length) {
      const low = s.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        bytes += 4;
        i++;
        continue;
      }
    }
    if (code <= 0x7F) {
      bytes += 1;
    } else if (code <= 0x7FF) {
      bytes += 2;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

function truncateUtf8String(s: string, maxBytes: number): string {
  if (utf8ByteLength(s) <= maxBytes) return s;
  let bytes = 0;
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    let codeUnits = 1;
    let charBytes = 0;
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < s.length) {
      const low = s.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        codeUnits = 2;
        charBytes = 4;
      }
    }
    if (charBytes === 0) {
      if (code <= 0x7F) {
        charBytes = 1;
      } else if (code <= 0x7FF) {
        charBytes = 2;
      } else {
        charBytes = 3;
      }
    }
    if (bytes + charBytes > maxBytes) break;
    out += s.substr(i, codeUnits);
    bytes += charBytes;
    if (codeUnits === 2) i++;
  }
  return out;
}

function sanitizeValue(value: Object | null | undefined, depth: number,
                       state: SanitizeState): SanitizeResult {
  if (depth > MAX_PARAM_DEPTH) return dropValue();
  if (value === null) return keepValue(null);
  if (value === undefined) return dropValue();

  const t = typeof value;
  if (t === 'string') {
    return keepValue(truncateUtf8String(value as string, MAX_PARAM_STRING_BYTES));
  }
  if (t === 'number') {
    const n = value as number;
    if (!Number.isFinite(n)) return dropValue();
    return keepValue(n);
  }
  if (t === 'boolean') {
    return keepValue(value as boolean);
  }
  if (t !== 'object') {
    // function / symbol / bigint / undefined
    return dropValue();
  }
  if (value instanceof Date) {
    try {
      return keepValue((value as Date).toISOString());
    } catch (_e) {
      return dropValue();
    }
  }
  if (value instanceof ArrayBuffer) return dropValue();
  if (ArrayBuffer.isView(value)) return dropValue();

  const obj: Object = value as Object;
  if (state.seen.has(obj)) return dropValue();
  state.seen.add(obj);
  try {
    if (Array.isArray(obj)) {
      const src = obj as Array<Object | null | undefined>;
      const out: Array<Object | null> = [];
      const limit = Math.min(src.length, MAX_PARAM_ARRAY);
      for (let i = 0; i < limit; i++) {
        const r = sanitizeValue(src[i], depth + 1, state);
        if (r.keep) out.push(r.value);
      }
      return keepValue(out);
    }
    const src = obj as Record<string, Object | null | undefined>;
    const out: Record<string, Object | null> = {};
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      const key = keys[i];
      if (key.toLowerCase().startsWith('lcl')) continue;
      if (state.totalKeys >= MAX_PARAM_KEYS) break;
      const r = sanitizeValue(src[key], depth + 1, state);
      if (r.keep) {
        out[key] = r.value;
        state.totalKeys++;
      }
    }
    return keepValue(out);
  } finally {
    state.seen.delete(obj);
  }
}

function sanitizeParameters(want: Want | null): SanitizeParamsResult {
  const result: SanitizeParamsResult = { value: {}, omitted: false };
  if (want === null || want.parameters === undefined || want.parameters === null) {
    return result;
  }
  let src: Record<string, Object>;
  try {
    src = want.parameters as Record<string, Object>;
  } catch (_e) {
    return result;
  }
  const state: SanitizeState = { totalKeys: 0, seen: new Set<Object>() };
  const root: Record<string, Object | null> = {};
  const keys = Object.keys(src);
  for (let i = 0; i < keys.length; i++) {
    const key = keys[i];
    if (key.toLowerCase().startsWith('lcl')) continue;
    if (state.totalKeys >= MAX_PARAM_KEYS) break;
    const r = sanitizeValue(src[key], 1, state);
    if (r.keep) {
      root[key] = r.value;
      state.totalKeys++;
    }
  }
  let json = '';
  try {
    json = JSON.stringify(root);
  } catch (_e) {
    result.value = {};
    result.omitted = true;
    return result;
  }
  if (utf8ByteLength(json) > MAX_PARAM_TOTAL_BYTES) {
    result.value = {};
    result.omitted = true;
    return result;
  }
  result.value = root;
  return result;
}

function collectEntities(want: Want | null): Array<string> {
  const out: Array<string> = [];
  if (want === null || want.entities === undefined || want.entities === null) {
    return out;
  }
  const src: Array<string> = want.entities;
  for (let i = 0; i < src.length && out.length < MAX_ENTITIES; i++) {
    if (typeof src[i] === 'string' && src[i].length > 0) {
      out.push(src[i]);
    }
  }
  return out;
}

function safeFlags(want: Want | null): number {
  if (want === null || want.flags === undefined || typeof want.flags !== 'number') {
    return 0;
  }
  const n = want.flags;
  if (!Number.isFinite(n) || n < 0) return 0;
  return Math.floor(n);
}

function wantString(v: string | undefined): string {
  return (v !== undefined && v !== null) ? v : '';
}

export function buildLaunchInfo(want: Want | null): LaunchInfoStrings {
  const entities = collectEntities(want);
  return {
    deviceId: want !== null ? wantString(want.deviceId) : '',
    bundleName: want !== null ? wantString(want.bundleName) : '',
    moduleName: want !== null ? wantString(want.moduleName) : '',
    abilityName: want !== null ? wantString(want.abilityName) : '',
    uri: want !== null ? wantString(want.uri) : '',
    type: want !== null ? wantString(want.type) : '',
    action: want !== null ? wantString(want.action) : '',
    entitiesJson: JSON.stringify(entities),
    flagsText: String(safeFlags(want))
  };
}

function launchReasonName(code: number): string {
  switch (code) {
    case AbilityConstant.LaunchReason.UNKNOWN: return 'UNKNOWN';
    case AbilityConstant.LaunchReason.START_ABILITY: return 'START_ABILITY';
    case AbilityConstant.LaunchReason.CALL: return 'CALL';
    case AbilityConstant.LaunchReason.CONTINUATION: return 'CONTINUATION';
    case AbilityConstant.LaunchReason.APP_RECOVERY: return 'APP_RECOVERY';
    case AbilityConstant.LaunchReason.SHARE: return 'SHARE';
    case AbilityConstant.LaunchReason.AUTO_STARTUP: return 'AUTO_STARTUP';
    case AbilityConstant.LaunchReason.INSIGHT_INTENT: return 'INSIGHT_INTENT';
    case AbilityConstant.LaunchReason.PREPARE_CONTINUATION: return 'PREPARE_CONTINUATION';
    case AbilityConstant.LaunchReason.PRELOAD: return 'PRELOAD';
    default: return 'UNKNOWN';
  }
}

function lastExitReasonName(code: number): string {
  switch (code) {
    case AbilityConstant.LastExitReason.UNKNOWN: return 'UNKNOWN';
    case AbilityConstant.LastExitReason.ABILITY_NOT_RESPONDING: return 'ABILITY_NOT_RESPONDING';
    case AbilityConstant.LastExitReason.NORMAL: return 'NORMAL';
    case AbilityConstant.LastExitReason.CPP_CRASH: return 'CPP_CRASH';
    case AbilityConstant.LastExitReason.JS_ERROR: return 'JS_ERROR';
    case AbilityConstant.LastExitReason.APP_FREEZE: return 'APP_FREEZE';
    case AbilityConstant.LastExitReason.PERFORMANCE_CONTROL: return 'PERFORMANCE_CONTROL';
    case AbilityConstant.LastExitReason.RESOURCE_CONTROL: return 'RESOURCE_CONTROL';
    case AbilityConstant.LastExitReason.UPGRADE: return 'UPGRADE';
    case AbilityConstant.LastExitReason.USER_REQUEST: return 'USER_REQUEST';
    case AbilityConstant.LastExitReason.SIGNAL: return 'SIGNAL';
    default: return 'UNKNOWN';
  }
}

export function buildWantFields(want: Want | null,
                                launchParam: AbilityConstant.LaunchParam | null,
                                source: string): Record<string, Object> {
  const w: Want | null = want;
  const entities = collectEntities(w);
  const flags = safeFlags(w);
  const params = sanitizeParameters(w);

  let launchCode = 0;
  let exitCode = 0;
  if (launchParam !== null && launchParam !== undefined) {
    if (launchParam.launchReason !== undefined && launchParam.launchReason !== null) {
      launchCode = Number(launchParam.launchReason);
    }
    if (launchParam.lastExitReason !== undefined && launchParam.lastExitReason !== null) {
      exitCode = Number(launchParam.lastExitReason);
    }
  }
  if (!Number.isFinite(launchCode)) launchCode = 0;
  if (!Number.isFinite(exitCode)) exitCode = 0;

  const fields: Record<string, Object> = {};
  fields['source'] = source;
  fields['launchReason'] = launchReasonName(launchCode);
  fields['launchReasonCode'] = launchCode;
  fields['lastExitReason'] = lastExitReasonName(exitCode);
  fields['lastExitReasonCode'] = exitCode;
  fields['deviceId'] = w !== null ? wantString(w.deviceId) : '';
  fields['bundleName'] = w !== null ? wantString(w.bundleName) : '';
  fields['moduleName'] = w !== null ? wantString(w.moduleName) : '';
  fields['abilityName'] = w !== null ? wantString(w.abilityName) : '';
  fields['uri'] = w !== null ? wantString(w.uri) : '';
  fields['type'] = w !== null ? wantString(w.type) : '';
  fields['action'] = w !== null ? wantString(w.action) : '';
  fields['entities'] = entities;
  fields['flags'] = flags;
  fields['parameters'] = params.value;
  if (params.omitted) {
    fields['parametersOmitted'] = true;
  }
  return fields;
}

export function publishColdWant(want: Want | null,
                                launchParam: AbilityConstant.LaunchParam | null): boolean {
  const fields = buildWantFields(want, launchParam, 'cold');
  return publishWantEnvelope('coldLaunch', fields);
}

export function publishHotWant(want: Want | null,
                               launchParam: AbilityConstant.LaunchParam | null,
                               reason: string): boolean {
  const fields = buildWantFields(want, launchParam, 'hot');
  return publishWantEnvelope(reason, fields);
}

export function logWantError(msg: string): void {
  hilog.warn(DOMAIN, TAG, '%{public}s', msg);
}
