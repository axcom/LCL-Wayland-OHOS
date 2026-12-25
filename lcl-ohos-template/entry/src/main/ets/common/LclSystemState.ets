// LCL OHOS system state collector and unique envelope publisher.
// Collects cfg/time/display/input/env/power/net/storage/device/printer state
// and queues snapshot/delta/want envelopes through notifySystemState(json).
// See docs/OHOS_SystemState_And_LaunchArgs_Design.md.
import {
  AbilityConstant,
  Configuration,
  ConfigurationConstant,
  EnvironmentCallback,
  common
} from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import {
  BusinessError,
  batteryInfo,
  commonEventManager,
  deviceInfo,
  power,
  print,
  settings
} from '@kit.BasicServicesKit';
import { statfs, storageStatistics } from '@kit.CoreFileKit';
import { connection } from '@kit.NetworkKit';
import { i18n } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';
import {
  InputPresence,
  getInputPresence,
  initKeyboardDetector,
  refreshInputPresence,
  setInputPresenceListener
} from './KeyboardDetector';

const DOMAIN = 0x0000;
const TAG = 'LCLSystem';

const ENVELOPE_VERSION: number = 1;
const MAX_ENVELOPE_BYTES: number = 64 * 1024;

export const LCL_SYSTEM_STORAGE_POLL_MS: number = 60000;
export const LCL_SYSTEM_PRINTER_MAX_ENTRIES: number = 16;
export const LCL_SYSTEM_PRINTER_DEBOUNCE_MS: number = 300;

type StateValue = string | number | boolean;
type EnvelopeKind = 'snapshot' | 'delta' | 'want';

export type LclWantSource = 'cold' | 'hot';

export interface LclWantPublishInput {
  source: LclWantSource;
  payload: Record<string, Object>;
}

const CONFIG_KEYS: string[] = [
  'cfg.language', 'cfg.locale', 'cfg.direction', 'cfg.colorMode', 'cfg.theme',
  'cfg.screenDensity', 'cfg.fontSizeScale', 'cfg.fontId', 'cfg.fontWeightScale'
];

const TIME_KEYS: string[] = [
  'time.timeFormat', 'time.dateFormat', 'time.timeZone'
];

const DISPLAY_KEYS: string[] = [
  'display.width', 'display.height', 'display.availableWidth',
  'display.availableHeight', 'display.density', 'display.densityDPI',
  'display.scaledDensity', 'display.orientation', 'display.rotation',
  'display.screenOn', 'display.lockState', 'display.foldStatus',
  'display.foldMode'
];

const INPUT_KEYS: string[] = [
  'input.keyboardPresent', 'input.pointerPresent', 'input.mousePresent',
  'input.touchpadPresent', 'input.touchPresent'
];

const POWER_KEYS: string[] = [
  'power.batteryLevel', 'power.chargingState', 'power.pluggedType',
  'power.plugged', 'power.batteryTemperature', 'power.batteryVoltageMv',
  'power.batteryHealth', 'power.batteryPresent', 'power.batteryCurrentMa',
  'power.capacityLevel', 'power.saveMode', 'power.mode', 'power.standby'
];

const NET_KEYS: string[] = [
  'net.connected', 'net.netId', 'net.type', 'net.bearers', 'net.internet',
  'net.validated', 'net.metered', 'net.portal', 'net.vpn',
  'net.upBandwidthKbps', 'net.downBandwidthKbps'
];

const STORAGE_SYNC_KEYS: string[] = [
  'storage.totalBytes', 'storage.freeBytes', 'storage.usedBytes'
];

const STORAGE_BUNDLE_KEYS: string[] = [
  'storage.appBytes', 'storage.dataBytes', 'storage.cacheBytes'
];

const COMMON_EVENTS: string[] = [
  'usual.event.BATTERY_CHANGED',
  'usual.event.POWER_CONNECTED',
  'usual.event.POWER_DISCONNECTED',
  'usual.event.CHARGING',
  'usual.event.DISCHARGING',
  'usual.event.POWER_SAVE_MODE_CHANGED',
  'usual.event.SCREEN_ON',
  'usual.event.SCREEN_OFF',
  'usual.event.SCREEN_LOCKED',
  'usual.event.SCREEN_UNLOCKED',
  'usual.event.TIMEZONE_CHANGED',
  'usual.event.DATE_CHANGED',
  'usual.event.TIME_CHANGED',
  'usual.event.LOCALE_CHANGED'
];

// ── Module state (shared by primary EntryAbility + WindowAbility instances) ──
let gCtx: common.UIAbilityContext | null = null;
let gStarted: boolean = false;
let gForeground: boolean = false;
let gDestroyed: boolean = false;
let gResyncPending: boolean = false;
let gSeq: number = 0;
let gRev: number = 0;
let gSessionGen: number = 0;
let gState: Map<string, StateValue> = new Map<string, StateValue>();

let gLastConfig: Configuration | null = null;
let gHasPointerDevice: boolean = false;
let gInputPresence: InputPresence = {
  keyboardPresent: false,
  mousePresent: false,
  touchpadPresent: false,
  touchPresent: false
};

let gPowerTimer: number = -1;
let gNetworkTimer: number = -1;
let gInputTimer: number = -1;
let gDisplayTimer: number = -1;
let gPrinterTimer: number = -1;
let gStorageTimer: number = -1;

let gCommonEventSubscriber: commonEventManager.CommonEventSubscriber | null = null;
let gNetConn: connection.NetConnection | null = null;
let gDisplaySubscribed: boolean = false;
let gFoldSubscribed: boolean = false;
let gEnvCallback: EnvironmentCallback | null = null;
let gEnvCallbackId: number = -1;
let gPrinterChangeRegistered: boolean = false;
let gPrinterChangeCb: ((event: print.PrinterEvent, info: print.PrinterInformation) => void) | null = null;
let gPrinterKeys: Set<string> = new Set<string>();
let gPrinterRefreshGen: number = 0;
let gPrinterWarned: boolean = false;
let gNetworkWarned: boolean = false;
let gPrinterInfoWarned: boolean = false;

class LclEnvCallback extends EnvironmentCallback {
  onConfigurationUpdated(_config: Configuration): void {
    // Configuration changes are delivered by EntryAbility.onConfigurationUpdate
    // to avoid two competing sources; nothing to do here.
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    onMemoryLevelChanged(level);
  }
}

// ── Small helpers ────────────────────────────────────────────────────
function logInfo(msg: string): void {
  hilog.info(DOMAIN, TAG, '%{public}s', msg);
}

function logWarn(msg: string): void {
  hilog.warn(DOMAIN, TAG, '%{public}s', msg);
}

function logError(msg: string): void {
  hilog.error(DOMAIN, TAG, '%{public}s', msg);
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

function valueEqual(a: StateValue, b: StateValue): boolean {
  return typeof a === typeof b && a === b;
}

function copyStateMap(src: Map<string, StateValue>): Map<string, StateValue> {
  const out: Map<string, StateValue> = new Map<string, StateValue>();
  src.forEach((v: StateValue, k: string) => {
    out.set(k, v);
  });
  return out;
}

function mapToRecord(src: Map<string, StateValue>): Record<string, StateValue> {
  const rec: Record<string, StateValue> = {};
  src.forEach((v: StateValue, k: string) => {
    rec[k] = v;
  });
  return rec;
}

function mapsEqual(a: Map<string, StateValue>, b: Map<string, StateValue>): boolean {
  if (a.size !== b.size) return false;
  let equal = true;
  a.forEach((v: StateValue, k: string) => {
    if (!equal) return;
    if (!b.has(k)) {
      equal = false;
      return;
    }
    const other = b.get(k);
    if (other === undefined || !valueEqual(v, other)) {
      equal = false;
    }
  });
  return equal;
}

// ── Envelope publishing ──────────────────────────────────────────────
function sendEnvelope(envelope: Record<string, Object>): boolean {
  let json = '';
  try {
    json = JSON.stringify(envelope);
  } catch (_e) {
    logError('envelope stringify failed');
    gResyncPending = true;
    return false;
  }
  if (utf8ByteLength(json) > MAX_ENVELOPE_BYTES) {
    logError('envelope exceeds 64 KiB, dropped');
    gResyncPending = true;
    return false;
  }
  let ok = false;
  try {
    ok = wlhost.notifySystemState(json);
  } catch (e) {
    logError('notifySystemState threw');
    ok = false;
  }
  if (!ok) {
    gResyncPending = true;
    logWarn('notifySystemState rejected envelope');
  }
  return ok;
}

function buildEnvelope(kind: EnvelopeKind, reason: string,
                       body: Record<string, Object>, seq: number, rev: number,
                       ts: number): Record<string, Object> {
  const env: Record<string, Object> = {};
  const keys = Object.keys(body);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'v' || k === 'seq' || k === 'rev' || k === 'kind' ||
        k === 'reason' || k === 'ts') {
      continue;
    }
    env[k] = body[k];
  }
  env['v'] = ENVELOPE_VERSION;
  env['seq'] = seq;
  env['rev'] = rev;
  env['kind'] = kind;
  env['reason'] = reason;
  env['ts'] = ts;
  if (kind === 'want') {
    env['seq'] = seq;
    env['receivedAt'] = ts;
  }
  return env;
}

function envelopeIsOversize(env: Record<string, Object>): boolean {
  try {
    return utf8ByteLength(JSON.stringify(env)) > MAX_ENVELOPE_BYTES;
  } catch (_e) {
    return false;
  }
}

/** Unique canonical envelope publisher: allocates seq (and rev for delta/
  snapshot as applicable), then calls notifySystemState(json). */
export function publishSystemEnvelope(kind: EnvelopeKind, reason: string,
                                      body: Record<string, Object>): boolean {
  const seq = ++gSeq;
  const ts = Date.now();
  let rev = 0;
  if (kind === 'snapshot') {
    rev = gRev;
  } else if (kind === 'delta') {
    rev = ++gRev;
  }

  let env = buildEnvelope(kind, reason, body, seq, rev, ts);
  // Design 9.2: for an oversized want envelope, first drop parameters and
  // mark parametersOmitted; only give up if it still exceeds 64 KiB.
  if (kind === 'want' && body['parameters'] !== undefined &&
      envelopeIsOversize(env)) {
    const slim: Record<string, Object> = {};
    const keys = Object.keys(body);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (k === 'parameters' || k === 'parametersOmitted') continue;
      slim[k] = body[k];
    }
    const emptyParams: Record<string, Object> = {};
    slim['parameters'] = emptyParams;
    slim['parametersOmitted'] = true;
    env = buildEnvelope('want', reason, slim, seq, rev, ts);
  }
  const ok = sendEnvelope(env);
  if (ok && kind === 'snapshot') {
    gResyncPending = false;
  }
  return ok;
}

/** Used by LclWant: enqueue a want envelope with seq/receivedAt synced to the
  publisher-assigned envelope seq/ts. */
export function publishWantEnvelope(reason: string,
                                   wantFields: Record<string, Object>): boolean {
  const body: Record<string, Object> = {};
  const keys = Object.keys(wantFields);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    body[k] = wantFields[k];
  }
  body['seq'] = gSeq + 1;
  return publishSystemEnvelope('want', reason, body);
}

function publishSnapshot(reason: string): boolean {
  const body: Record<string, Object> = {};
  body['set'] = mapToRecord(gState);
  return publishSystemEnvelope('snapshot', reason, body);
}

function publishDelta(setFields: Record<string, StateValue>,
                      delKeys: string[], reason: string): boolean {
  const body: Record<string, Object> = {};
  body['set'] = setFields;
  if (delKeys.length > 0) {
    body['del'] = delKeys;
  }
  return publishSystemEnvelope('delta', reason, body);
}

/** Compare setFields / delCandidates against gState and publish one delta
  only when something actually changed. */
function applyStateChanges(setFields: Record<string, StateValue>,
                           delCandidates: string[], reason: string): boolean {
  const deltaSet: Record<string, StateValue> = {};
  const deltaDel: string[] = [];
  let changed = false;

  const keys = Object.keys(setFields);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const nv = setFields[k];
    const has = gState.has(k);
    if (!has || !valueEqual(gState.get(k) as StateValue, nv)) {
      gState.set(k, nv);
      deltaSet[k] = nv;
      changed = true;
    }
  }
  for (let i = 0; i < delCandidates.length; i++) {
    const dk = delCandidates[i];
    if (setFields[dk] !== undefined) {
      continue;   // set wins over del
    }
    if (gState.has(dk)) {
      gState.delete(dk);
      deltaDel.push(dk);
      changed = true;
    }
  }
  if (!changed) return false;
  return publishDelta(deltaSet, deltaDel, reason);
}

/** Apply a subsystem's complete field map: fields present are set, known keys
  missing from newFields are deleted (become unknown). */
function applySubsystemFields(newFields: Map<string, StateValue>,
                              allKeys: string[], reason: string): boolean {
  const rec: Record<string, StateValue> = {};
  const del: string[] = [];
  newFields.forEach((v: StateValue, k: string) => {
    rec[k] = v;
  });
  for (let i = 0; i < allKeys.length; i++) {
    const k = allKeys[i];
    if (!newFields.has(k) && gState.has(k)) {
      del.push(k);
    }
  }
  return applyStateChanges(rec, del, reason);
}

// ── Subsystem readers ────────────────────────────────────────────────
function fillDeviceFields(target: Map<string, StateValue>): void {
  try {
    const dt = deviceInfo.deviceType;
    target.set('device.pcMode', (typeof dt === 'string' && dt.length > 0) ? dt : 'unknown');
  } catch (_e) {
    target.set('device.pcMode', 'unknown');
  }
  try {
    target.set('device.brand', deviceInfo.brand ?? '');
    target.set('device.manufacture', deviceInfo.manufacture ?? '');
    target.set('device.marketName', deviceInfo.marketName ?? '');
    target.set('device.productModel', deviceInfo.productModel ?? '');
    target.set('device.hardwareModel', deviceInfo.hardwareModel ?? '');
    target.set('device.osFullName', deviceInfo.osFullName ?? '');
    target.set('device.sdkApiVersion', deviceInfo.sdkApiVersion ?? 0);
    target.set('device.distributionOSName', deviceInfo.distributionOSName ?? '');
    target.set('device.distributionOSVersion', deviceInfo.distributionOSVersion ?? '');
  } catch (_e) {
    logWarn('deviceInfo read failed');
  }
}

function fillConfigFields(target: Map<string, StateValue>,
                          cfg: Configuration | null): void {
  let language = '';
  let locale = '';
  let direction = 'unknown';
  let colorMode = 'unknown';
  let theme = 'unknown';
  let hasPointer = false;

  if (cfg !== null && cfg !== undefined) {
    if (cfg.language !== undefined && cfg.language !== null && cfg.language.length > 0) {
      language = cfg.language;
    }
    try {
      if (cfg.locale !== undefined && cfg.locale !== null) {
        const ls = cfg.locale.toString();
        if (ls.length > 0) locale = ls;
      }
    } catch (_e) {
    }
    if (cfg.direction !== undefined && cfg.direction !== null) {
      const d = Number(cfg.direction);
      if (d === Number(ConfigurationConstant.Direction.DIRECTION_VERTICAL)) {
        direction = 'vertical';
      } else if (d === Number(ConfigurationConstant.Direction.DIRECTION_HORIZONTAL)) {
        direction = 'horizontal';
      }
    }
    if (cfg.colorMode !== undefined && cfg.colorMode !== null) {
      const cm = Number(cfg.colorMode);
      if (cm === Number(ConfigurationConstant.ColorMode.COLOR_MODE_DARK)) {
        colorMode = 'dark';
        theme = 'dark';
      } else if (cm === Number(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT)) {
        colorMode = 'light';
        theme = 'light';
      } else if (cm === Number(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET)) {
        colorMode = 'not_set';
        theme = 'unknown';
      }
    }
    hasPointer = cfg.hasPointerDevice === true;
  }
  if (language === '') {
    try {
      language = i18n.getSystemLanguage();
    } catch (_e) {
    }
  }
  if (locale === '') {
    try {
      locale = i18n.getSystemLocale();
    } catch (_e) {
    }
  }
  if (language !== '') target.set('cfg.language', language);
  if (locale !== '') target.set('cfg.locale', locale);
  target.set('cfg.direction', direction);
  target.set('cfg.colorMode', colorMode);
  target.set('cfg.theme', theme);

  if (cfg !== null && cfg !== undefined) {
    if (typeof cfg.screenDensity === 'number' && cfg.screenDensity > 0) {
      target.set('cfg.screenDensity', Number(cfg.screenDensity));
    } else {
      target.delete('cfg.screenDensity');
    }
    if (typeof cfg.fontSizeScale === 'number' && cfg.fontSizeScale > 0) {
      target.set('cfg.fontSizeScale', cfg.fontSizeScale);
    } else {
      target.delete('cfg.fontSizeScale');
    }
    if (typeof cfg.fontId === 'string' && cfg.fontId.length > 0) {
      target.set('cfg.fontId', cfg.fontId);
    } else {
      target.delete('cfg.fontId');
    }
    if (typeof cfg.fontWeightScale === 'number' && cfg.fontWeightScale > 0) {
      target.set('cfg.fontWeightScale', cfg.fontWeightScale);
    } else {
      target.delete('cfg.fontWeightScale');
    }
  } else {
    target.delete('cfg.screenDensity');
    target.delete('cfg.fontSizeScale');
    target.delete('cfg.fontId');
    target.delete('cfg.fontWeightScale');
  }
  gHasPointerDevice = hasPointer;
}

function readTimeZoneInto(target: Map<string, StateValue>): void {
  let tz = 'unknown';
  try {
    const t = i18n.getTimeZone().getID();
    if (typeof t === 'string' && t.length > 0) tz = t;
  } catch (_e) {
  }
  target.set('time.timeZone', tz);
}

function fillInputFields(target: Map<string, StateValue>, p: InputPresence): void {
  target.set('input.keyboardPresent', p.keyboardPresent);
  target.set('input.mousePresent', p.mousePresent);
  target.set('input.touchpadPresent', p.touchpadPresent);
  target.set('input.touchPresent', p.touchPresent);
  target.set('input.pointerPresent',
    gHasPointerDevice || p.mousePresent || p.touchpadPresent);
}

function orientationName(value: number): string {
  switch (value) {
    case 0: return 'portrait';
    case 1: return 'landscape';
    case 2: return 'portrait_inverted';
    case 3: return 'landscape_inverted';
    default: return 'unknown';
  }
}

function foldStatusName(value: number): string {
  switch (value) {
    case 1: return 'expanded';
    case 2: return 'folded';
    case 3: return 'half_folded';
    case 11: return 'expanded_with_second_expanded';
    case 12: return 'folded_with_second_expanded';
    case 13: return 'half_folded_with_second_expanded';
    case 21: return 'expanded_with_second_half_folded';
    case 22: return 'folded_with_second_half_folded';
    case 23: return 'half_folded_with_second_half_folded';
    default: return 'unknown';
  }
}

function foldModeName(value: number): string {
  switch (value) {
    case 1: return 'full';
    case 2: return 'main';
    case 3: return 'sub';
    case 4: return 'coordination';
    default: return 'unknown';
  }
}

function readDisplayInto(target: Map<string, StateValue>): void {
  try {
    const d = display.getDefaultDisplaySync();
    target.set('display.width', d.width);
    target.set('display.height', d.height);
    target.set('display.availableWidth', d.availableWidth);
    target.set('display.availableHeight', d.availableHeight);
    target.set('display.density', d.densityPixels);
    target.set('display.densityDPI', d.densityDPI);
    target.set('display.scaledDensity', d.scaledDensity);
    target.set('display.orientation', orientationName(Number(d.orientation)));
    target.set('display.rotation', d.rotation);
  } catch (_e) {
    logWarn('display read failed');
  }
  try {
    const fs = foldStatusName(Number(display.getFoldStatus()));
    if (fs !== 'unknown') {
      target.set('display.foldStatus', fs);
    } else {
      target.delete('display.foldStatus');
    }
  } catch (_e) {
    target.delete('display.foldStatus');
  }
  try {
    const fm = foldModeName(Number(display.getFoldDisplayMode()));
    if (fm !== 'unknown') {
      target.set('display.foldMode', fm);
    } else {
      target.delete('display.foldMode');
    }
  } catch (_e) {
    target.delete('display.foldMode');
  }
}

function chargingStateName(value: number): string {
  switch (value) {
    case batteryInfo.BatteryChargeState.ENABLE: return 'charging';
    case batteryInfo.BatteryChargeState.DISABLE: return 'discharging';
    case batteryInfo.BatteryChargeState.FULL: return 'full';
    default: return 'unknown';
  }
}

function pluggedTypeName(value: number): string {
  switch (value) {
    case batteryInfo.BatteryPluggedType.NONE: return 'none';
    case batteryInfo.BatteryPluggedType.AC: return 'ac';
    case batteryInfo.BatteryPluggedType.USB: return 'usb';
    case batteryInfo.BatteryPluggedType.WIRELESS: return 'wireless';
    default: return 'unknown';
  }
}

function batteryHealthName(value: number): string {
  switch (value) {
    case batteryInfo.BatteryHealthState.GOOD: return 'good';
    case batteryInfo.BatteryHealthState.OVERHEAT: return 'overheat';
    case batteryInfo.BatteryHealthState.OVERVOLTAGE: return 'overvoltage';
    case batteryInfo.BatteryHealthState.COLD: return 'cold';
    case batteryInfo.BatteryHealthState.DEAD: return 'dead';
    default: return 'unknown';
  }
}

function capacityLevelName(value: number): string {
  switch (value) {
    case batteryInfo.BatteryCapacityLevel.LEVEL_FULL: return 'full';
    case batteryInfo.BatteryCapacityLevel.LEVEL_HIGH: return 'high';
    case batteryInfo.BatteryCapacityLevel.LEVEL_NORMAL: return 'normal';
    case batteryInfo.BatteryCapacityLevel.LEVEL_LOW: return 'low';
    case batteryInfo.BatteryCapacityLevel.LEVEL_WARNING: return 'warning';
    case batteryInfo.BatteryCapacityLevel.LEVEL_CRITICAL: return 'critical';
    case batteryInfo.BatteryCapacityLevel.LEVEL_SHUTDOWN: return 'shutdown';
    default: return 'unknown';
  }
}

function powerModeName(value: number): string {
  switch (value) {
    case power.DevicePowerMode.MODE_NORMAL: return 'normal';
    case power.DevicePowerMode.MODE_POWER_SAVE: return 'power_save';
    case power.DevicePowerMode.MODE_PERFORMANCE: return 'performance';
    case power.DevicePowerMode.MODE_EXTREME_POWER_SAVE: return 'extreme_power_save';
    case power.DevicePowerMode.MODE_CUSTOM_POWER_SAVE: return 'custom_power_save';
    default: return 'unknown';
  }
}

function readPowerInto(target: Map<string, StateValue>): void {
  try {
    const soc = batteryInfo.batterySOC;
    if (typeof soc === 'number' && Number.isFinite(soc) && soc >= 0 && soc <= 100) {
      target.set('power.batteryLevel', soc);
    } else {
      target.delete('power.batteryLevel');
    }
    target.set('power.chargingState', chargingStateName(Number(batteryInfo.chargingStatus)));
    const pt = pluggedTypeName(Number(batteryInfo.pluggedType));
    target.set('power.pluggedType', pt);
    if (pt === 'ac' || pt === 'usb' || pt === 'wireless') {
      target.set('power.plugged', true);
    } else if (pt === 'none') {
      target.set('power.plugged', false);
    } else {
      target.delete('power.plugged');
    }
    const temp = batteryInfo.batteryTemperature;
    if (typeof temp === 'number' && Number.isFinite(temp)) {
      target.set('power.batteryTemperature', temp / 10);
    } else {
      target.delete('power.batteryTemperature');
    }
    const volt = batteryInfo.voltage;
    if (typeof volt === 'number' && Number.isFinite(volt)) {
      target.set('power.batteryVoltageMv', volt / 1000);
    } else {
      target.delete('power.batteryVoltageMv');
    }
    target.set('power.batteryHealth', batteryHealthName(Number(batteryInfo.healthStatus)));
    target.set('power.batteryPresent', batteryInfo.isBatteryPresent === true);
    const cur = batteryInfo.nowCurrent;
    if (typeof cur === 'number' && Number.isFinite(cur)) {
      target.set('power.batteryCurrentMa', cur);
    } else {
      target.delete('power.batteryCurrentMa');
    }
    target.set('power.capacityLevel', capacityLevelName(Number(batteryInfo.batteryCapacityLevel)));
  } catch (_e) {
    logWarn('batteryInfo read failed');
  }
  try {
    const modeNum = Number(power.getPowerMode());
    const modeName = powerModeName(modeNum);
    target.set('power.mode', modeName);
    target.set('power.saveMode',
      modeNum === power.DevicePowerMode.MODE_POWER_SAVE ||
      modeNum === power.DevicePowerMode.MODE_EXTREME_POWER_SAVE ||
      modeNum === power.DevicePowerMode.MODE_CUSTOM_POWER_SAVE);
  } catch (_e) {
    target.delete('power.mode');
    target.delete('power.saveMode');
  }
  try {
    target.set('power.standby', power.isStandby());
  } catch (_e) {
    target.delete('power.standby');
  }
}

function hasNetCap(caps: Array<connection.NetCap> | undefined,
                   cap: connection.NetCap): boolean {
  if (caps === undefined || caps === null) return false;
  for (let i = 0; i < caps.length; i++) {
    if (Number(caps[i]) === Number(cap)) return true;
  }
  return false;
}

function setNoNetworkFields(target: Map<string, StateValue>, netType: string): void {
  target.set('net.connected', false);
  target.set('net.netId', 0);
  target.set('net.type', netType);
  target.set('net.bearers', '');
  target.set('net.internet', false);
  target.set('net.validated', false);
  target.set('net.metered', false);
  target.set('net.portal', false);
  target.set('net.vpn', false);
  target.delete('net.upBandwidthKbps');
  target.delete('net.downBandwidthKbps');
}

function readNetworkInto(target: Map<string, StateValue>): void {
  try {
    const handle = connection.getDefaultNetSync();
    if (handle === null || handle === undefined || handle.netId === 0) {
      setNoNetworkFields(target, 'none');
      return;
    }
    const caps = connection.getNetCapabilitiesSync(handle);

    let hasCellular = false;
    let hasWifi = false;
    let hasBluetooth = false;
    let hasEthernet = false;
    let hasVpn = false;
    const bearerTypes = caps.bearerTypes;
    if (bearerTypes !== undefined && bearerTypes !== null) {
      for (let i = 0; i < bearerTypes.length; i++) {
        const b = Number(bearerTypes[i]);
        if (b === Number(connection.NetBearType.BEARER_CELLULAR)) hasCellular = true;
        else if (b === Number(connection.NetBearType.BEARER_WIFI)) hasWifi = true;
        else if (b === Number(connection.NetBearType.BEARER_BLUETOOTH)) hasBluetooth = true;
        else if (b === Number(connection.NetBearType.BEARER_ETHERNET)) hasEthernet = true;
        else if (b === Number(connection.NetBearType.BEARER_VPN)) hasVpn = true;
      }
    }
    const bearerList: string[] = [];
    if (hasEthernet) bearerList.push('ethernet');
    if (hasWifi) bearerList.push('wifi');
    if (hasCellular) bearerList.push('cellular');
    if (hasBluetooth) bearerList.push('bluetooth');
    if (hasVpn) bearerList.push('vpn');
    const netType = bearerList.length > 0 ? bearerList[0] : 'none';

    const netCap = caps.networkCap;
    target.set('net.connected', true);
    target.set('net.netId', handle.netId);
    target.set('net.type', netType);
    target.set('net.bearers', bearerList.join(','));
    target.set('net.internet', hasNetCap(netCap, connection.NetCap.NET_CAPABILITY_INTERNET));
    target.set('net.validated', hasNetCap(netCap, connection.NetCap.NET_CAPABILITY_VALIDATED));
    target.set('net.metered', !hasNetCap(netCap, connection.NetCap.NET_CAPABILITY_NOT_METERED));
    target.set('net.portal', hasNetCap(netCap, connection.NetCap.NET_CAPABILITY_PORTAL));
    target.set('net.vpn', hasVpn);

    const up = caps.linkUpBandwidthKbps;
    if (typeof up === 'number' && Number.isFinite(up) && up > 0) {
      target.set('net.upBandwidthKbps', up);
    } else {
      target.delete('net.upBandwidthKbps');
    }
    const down = caps.linkDownBandwidthKbps;
    if (typeof down === 'number' && Number.isFinite(down) && down > 0) {
      target.set('net.downBandwidthKbps', down);
    } else {
      target.delete('net.downBandwidthKbps');
    }
  } catch (_e) {
    if (!gNetworkWarned) {
      gNetworkWarned = true;
      logWarn('network query failed or GET_NETWORK_INFO denied, degrading');
    }
    setNoNetworkFields(target, 'unknown');
  }
}

function readStorageTotalsInto(target: Map<string, StateValue>): void {
  let total = -1;
  let free = -1;
  try {
    total = storageStatistics.getTotalSizeSync();
    free = storageStatistics.getFreeSizeSync();
  } catch (_e) {
    total = -1;
    free = -1;
  }
  if (total < 0 || free < 0) {
    try {
      const path = gCtx !== null ? gCtx.filesDir : '';
      if (path.length > 0) {
        total = statfs.getTotalSizeSync(path);
        free = statfs.getFreeSizeSync(path);
      }
    } catch (_e) {
      total = -1;
      free = -1;
    }
  }
  if (total >= 0) {
    target.set('storage.totalBytes', total);
  } else {
    target.delete('storage.totalBytes');
  }
  if (free >= 0) {
    target.set('storage.freeBytes', free);
  } else {
    target.delete('storage.freeBytes');
  }
  if (total >= 0 && free >= 0 && total >= free) {
    target.set('storage.usedBytes', total - free);
  } else {
    target.delete('storage.usedBytes');
  }
}

// ── Async probes and event refreshes ─────────────────────────────────
async function refreshTime(gen: number): Promise<void> {
  if (gen !== gSessionGen || gDestroyed || gCtx === null) return;
  let tz = 'unknown';
  try {
    const t = i18n.getTimeZone().getID();
    if (typeof t === 'string' && t.length > 0) tz = t;
  } catch (_e) {
  }
  let tf = 'unknown';
  let df = 'unknown';
  try {
    const v = await settings.getValue(gCtx, settings.date.TIME_FORMAT,
                                      settings.domainName.USER_PROPERTY);
    tf = (v === '12' || v === '24') ? v : 'unknown';
  } catch (_e) {
  }
  try {
    const v = await settings.getValue(gCtx, 'dateFormat',
                                      settings.domainName.USER_PROPERTY);
    df = (typeof v === 'string' && v.length > 0) ? v : 'unknown';
  } catch (_e) {
  }
  if (gen !== gSessionGen || gDestroyed) return;
  const m = new Map<string, StateValue>();
  m.set('time.timeZone', tz);
  m.set('time.timeFormat', tf);
  m.set('time.dateFormat', df);
  applySubsystemFields(m, TIME_KEYS, 'time');
}

function applyInputPresence(p: InputPresence, gen: number): void {
  if (gen !== gSessionGen || gDestroyed) return;
  gInputPresence = p;
  const m = new Map<string, StateValue>();
  fillInputFields(m, p);
  applySubsystemFields(m, INPUT_KEYS, 'input');
}

async function refreshInput(gen: number): Promise<void> {
  if (gen !== gSessionGen || gDestroyed) return;
  let p: InputPresence;
  try {
    p = await refreshInputPresence(true);
  } catch (_e) {
    return;
  }
  applyInputPresence(p, gen);
}

async function refreshBundleStats(gen: number): Promise<void> {
  if (gen !== gSessionGen || gDestroyed) return;
  try {
    const stats = await storageStatistics.getCurrentBundleStats();
    if (gen !== gSessionGen || gDestroyed || !gForeground) return;
    const m = new Map<string, StateValue>();
    if (typeof stats.appSize === 'number' && Number.isFinite(stats.appSize) && stats.appSize >= 0) {
      m.set('storage.appBytes', stats.appSize);
    }
    if (typeof stats.dataSize === 'number' && Number.isFinite(stats.dataSize) && stats.dataSize >= 0) {
      m.set('storage.dataBytes', stats.dataSize);
    }
    if (typeof stats.cacheSize === 'number' && Number.isFinite(stats.cacheSize) && stats.cacheSize >= 0) {
      m.set('storage.cacheBytes', stats.cacheSize);
    }
    if (m.size > 0) {
      applySubsystemFields(m, STORAGE_BUNDLE_KEYS, 'storage');
    }
  } catch (_e) {
    logWarn('bundle stats query failed');
  }
}

function refreshPower(): void {
  if (!gStarted || gDestroyed) return;
  const m = new Map<string, StateValue>();
  readPowerInto(m);
  applySubsystemFields(m, POWER_KEYS, 'power');
}

function schedulePowerRefresh(): void {
  if (!gStarted || gDestroyed) return;
  if (gPowerTimer >= 0) {
    clearTimeout(gPowerTimer);
  }
  gPowerTimer = setTimeout(() => {
    gPowerTimer = -1;
    refreshPower();
  }, 250);
}

function refreshNetwork(): void {
  if (!gStarted || gDestroyed) return;
  const m = new Map<string, StateValue>();
  readNetworkInto(m);
  applySubsystemFields(m, NET_KEYS, 'network');
}

function scheduleNetworkRefresh(): void {
  if (!gStarted || gDestroyed) return;
  if (gNetworkTimer >= 0) {
    clearTimeout(gNetworkTimer);
  }
  gNetworkTimer = setTimeout(() => {
    gNetworkTimer = -1;
    refreshNetwork();
  }, 200);
}

function refreshDisplay(): void {
  if (!gStarted || gDestroyed) return;
  // Start from a copy so a failed display read keeps the old geometry, and
  // event-driven screenOn/lockState keep their current values.
  const m = copyStateMap(gState);
  readDisplayInto(m);
  applySubsystemFields(m, DISPLAY_KEYS, 'display');
}

function scheduleDisplayRefresh(): void {
  if (!gStarted || gDestroyed) return;
  if (gDisplayTimer >= 0) {
    clearTimeout(gDisplayTimer);
  }
  gDisplayTimer = setTimeout(() => {
    gDisplayTimer = -1;
    refreshDisplay();
  }, 50);
}

function refreshStorage(): void {
  if (!gStarted || gDestroyed) return;
  const m = new Map<string, StateValue>();
  readStorageTotalsInto(m);
  applySubsystemFields(m, STORAGE_SYNC_KEYS, 'storage');
  refreshBundleStats(gSessionGen).catch(() => {});
}

function onScreenState(on: boolean): void {
  if (!gStarted || gDestroyed) return;
  const fields: Record<string, StateValue> = {};
  fields['display.screenOn'] = on;
  try {
    fields['power.standby'] = power.isStandby();
  } catch (_e) {
  }
  applyStateChanges(fields, [], 'screen');
}

function mapMemoryLevel(level: AbilityConstant.MemoryLevel): string {
  const v = Number(level);
  if (v === Number(AbilityConstant.MemoryLevel.MEMORY_LEVEL_MODERATE)) return 'moderate';
  if (v === Number(AbilityConstant.MemoryLevel.MEMORY_LEVEL_LOW)) return 'low';
  if (v === Number(AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL)) return 'critical';
  return '';
}

function onMemoryLevelChanged(level: AbilityConstant.MemoryLevel): void {
  if (!gStarted || gDestroyed) return;
  const mapped = mapMemoryLevel(level);
  if (mapped === '') return;
  const fields: Record<string, StateValue> = {};
  fields['env.memoryLevel'] = mapped;
  applyStateChanges(fields, [], 'memory');
}

function handleCommonEvent(event: string): void {
  if (!gStarted || gDestroyed) return;
  switch (event) {
    case 'usual.event.BATTERY_CHANGED':
    case 'usual.event.POWER_CONNECTED':
    case 'usual.event.POWER_DISCONNECTED':
    case 'usual.event.CHARGING':
    case 'usual.event.DISCHARGING':
    case 'usual.event.POWER_SAVE_MODE_CHANGED':
      schedulePowerRefresh();
      break;
    case 'usual.event.SCREEN_ON':
      onScreenState(true);
      break;
    case 'usual.event.SCREEN_OFF':
      onScreenState(false);
      break;
    case 'usual.event.SCREEN_LOCKED': {
      const fields: Record<string, StateValue> = {};
      fields['display.lockState'] = 'locked';
      applyStateChanges(fields, [], 'screen');
      break;
    }
    case 'usual.event.SCREEN_UNLOCKED': {
      const fields: Record<string, StateValue> = {};
      fields['display.lockState'] = 'unlocked';
      applyStateChanges(fields, [], 'screen');
      break;
    }
    case 'usual.event.TIMEZONE_CHANGED':
    case 'usual.event.DATE_CHANGED':
    case 'usual.event.TIME_CHANGED':
    case 'usual.event.LOCALE_CHANGED':
      refreshTime(gSessionGen).catch(() => {});
      break;
    default:
      break;
  }
}

// ── Printer summary ──────────────────────────────────────────────────
function printerStatusName(status: number): string {
  switch (status) {
    case print.PrinterStatus.PRINTER_IDLE: return 'idle';
    case print.PrinterStatus.PRINTER_BUSY: return 'busy';
    case print.PrinterStatus.PRINTER_UNAVAILABLE: return 'unavailable';
    default: return 'unknown';
  }
}

function schedulePrinterRefresh(): void {
  if (!gStarted || gDestroyed) return;
  if (gPrinterTimer >= 0) return;   // fixed 300 ms merge window
  gPrinterTimer = setTimeout(() => {
    gPrinterTimer = -1;
    refreshPrinters(gSessionGen).catch(() => {});
  }, LCL_SYSTEM_PRINTER_DEBOUNCE_MS);
}

// ── Printer capability summary (printer.<n>.pageSizes / colorModes / ...) ──
function pushUniqueToken(parts: Array<string>, token: string): void {
  if (token.length === 0 || parts.length >= 32) return;
  if (parts.indexOf(token) < 0) {
    parts.push(token);
  }
}

function printerPageSizes(info: print.PrinterInformation | null): string {
  if (info === null || info === undefined) return '';
  const cap = info.capability;
  if (cap === undefined || cap === null) return '';
  const sizes = cap.supportedPageSizes;
  if (sizes === undefined || sizes === null) return '';
  const parts: Array<string> = [];
  for (let i = 0; i < sizes.length; i++) {
    const s = sizes[i];
    if (s === undefined || s === null) continue;
    let label = '';
    if (typeof s.name === 'string' && s.name.length > 0) {
      label = s.name;
    } else if (typeof s.id === 'string') {
      label = s.id;
    }
    pushUniqueToken(parts, label.trim().slice(0, 32));
  }
  return parts.join(',');
}

function printerColorModes(info: print.PrinterInformation | null): string {
  if (info === null || info === undefined) return '';
  const cap = info.capability;
  if (cap === undefined || cap === null) return '';
  const modes = cap.supportedColorModes;
  if (modes === undefined || modes === null) return '';
  const parts: Array<string> = [];
  for (let i = 0; i < modes.length; i++) {
    const m = Number(modes[i]);
    if (m === print.PrintColorMode.COLOR_MODE_MONOCHROME) {
      pushUniqueToken(parts, 'mono');
    } else if (m === print.PrintColorMode.COLOR_MODE_COLOR) {
      pushUniqueToken(parts, 'color');
    }
  }
  return parts.join(',');
}

function printerDuplexModes(info: print.PrinterInformation | null): string {
  if (info === null || info === undefined) return '';
  const cap = info.capability;
  if (cap === undefined || cap === null) return '';
  const modes = cap.supportedDuplexModes;
  if (modes === undefined || modes === null) return '';
  const parts: Array<string> = [];
  for (let i = 0; i < modes.length; i++) {
    const m = Number(modes[i]);
    if (m === print.PrintDuplexMode.DUPLEX_MODE_NONE) {
      pushUniqueToken(parts, 'none');
    } else if (m === print.PrintDuplexMode.DUPLEX_MODE_LONG_EDGE) {
      pushUniqueToken(parts, 'longEdge');
    } else if (m === print.PrintDuplexMode.DUPLEX_MODE_SHORT_EDGE) {
      pushUniqueToken(parts, 'shortEdge');
    }
  }
  return parts.join(',');
}

function printerOrientations(info: print.PrinterInformation | null): string {
  if (info === null || info === undefined) return '';
  const cap = info.capability;
  if (cap === undefined || cap === null) return '';
  const modes = cap.supportedOrientations;
  if (modes === undefined || modes === null) return '';
  const parts: Array<string> = [];
  for (let i = 0; i < modes.length; i++) {
    const m = Number(modes[i]);
    if (m === print.PrintOrientationMode.ORIENTATION_MODE_PORTRAIT) {
      pushUniqueToken(parts, 'portrait');
    } else if (m === print.PrintOrientationMode.ORIENTATION_MODE_LANDSCAPE) {
      pushUniqueToken(parts, 'landscape');
    } else if (m === print.PrintOrientationMode.ORIENTATION_MODE_REVERSE_LANDSCAPE) {
      pushUniqueToken(parts, 'reverseLandscape');
    } else if (m === print.PrintOrientationMode.ORIENTATION_MODE_REVERSE_PORTRAIT) {
      pushUniqueToken(parts, 'reversePortrait');
    }
  }
  return parts.join(',');
}

function printerPreferencesSummary(info: print.PrinterInformation | null): string {
  if (info === null || info === undefined) return '';
  const pref = info.preferences;
  if (pref === undefined || pref === null) return '';
  const parts: Array<string> = [];
  if (pref.defaultDuplexMode !== undefined && pref.defaultDuplexMode !== null) {
    const m = Number(pref.defaultDuplexMode);
    if (m === print.PrintDuplexMode.DUPLEX_MODE_NONE) pushUniqueToken(parts, 'duplex=none');
    else if (m === print.PrintDuplexMode.DUPLEX_MODE_LONG_EDGE) pushUniqueToken(parts, 'duplex=longEdge');
    else if (m === print.PrintDuplexMode.DUPLEX_MODE_SHORT_EDGE) pushUniqueToken(parts, 'duplex=shortEdge');
  }
  if (pref.defaultPrintQuality !== undefined && pref.defaultPrintQuality !== null) {
    parts.push('quality=' + String(Number(pref.defaultPrintQuality)));
  }
  if (typeof pref.defaultMediaType === 'string' && pref.defaultMediaType.length > 0) {
    parts.push('media=' + pref.defaultMediaType.trim().slice(0, 24));
  }
  if (typeof pref.defaultPageSizeId === 'string' && pref.defaultPageSizeId.length > 0) {
    parts.push('page=' + pref.defaultPageSizeId.trim().slice(0, 24));
  }
  if (pref.defaultOrientation !== undefined && pref.defaultOrientation !== null) {
    parts.push('orientation=' + String(Number(pref.defaultOrientation)));
  }
  if (pref.borderless === true) parts.push('borderless');
  // defaultColorMode and defaultCollate were added to PrinterPreferences
  // in API 24.  Read them through a record view so the same source compiles
  // against API 23 while newer devices still report them.
  const prefExtra = pref as Record<string, Object>;
  const defaultColorMode = prefExtra['defaultColorMode'];
  if (typeof defaultColorMode === 'number') {
    parts.push('color=' + String(defaultColorMode));
  }
  const defaultCollate = prefExtra['defaultCollate'];
  if (defaultCollate === true) parts.push('collate');
  let out = parts.join(';');
  if (out.length > 256) out = out.slice(0, 256);
  return out;
}

async function refreshPrinters(gen: number): Promise<void> {
  if (gen !== gSessionGen || gDestroyed) return;
  const myGen = ++gPrinterRefreshGen;
  const fields: Record<string, StateValue> = {};
  const newKeys: Set<string> = new Set<string>();
  let available = false;
  let count = 0;
  let truncated = false;

  try {
    if (!canIUse('SystemCapability.Print.PrintFramework')) {
      throw new Error('PrintFramework capability unavailable');
    }
    const rawIds = await print.getAddedPrinters();
    const unique: Array<string> = [];
    if (rawIds !== undefined && rawIds !== null) {
      for (let i = 0; i < rawIds.length; i++) {
        const id = rawIds[i];
        if (typeof id === 'string' && id.length > 0 && unique.indexOf(id) < 0) {
          unique.push(id);
        }
      }
    }
    unique.sort();
    truncated = unique.length > LCL_SYSTEM_PRINTER_MAX_ENTRIES;
    const limit = Math.min(unique.length, LCL_SYSTEM_PRINTER_MAX_ENTRIES);
    available = true;

    for (let n = 0; n < limit; n++) {
      const id = unique[n];
      let info: print.PrinterInformation | null = null;
      try {
        info = await print.getPrinterInformationById(id);
      } catch (_e) {
        info = null;
        if (!gPrinterInfoWarned) {
          gPrinterInfoWarned = true;
          logWarn('printer detail query failed for one or more printers');
        }
      }
      if (gen !== gSessionGen || gDestroyed || myGen !== gPrinterRefreshGen) return;

      const nameKey = `printer.${n}.name`;
      const statusKey = `printer.${n}.status`;
      const makeKey = `printer.${n}.make`;
      const idKey = `printer.${n}.id`;
      fields[idKey] = id;
      fields[nameKey] = (info !== null && typeof info.printerName === 'string') ? info.printerName : '';
      fields[statusKey] = (info !== null) ? printerStatusName(Number(info.printerStatus)) : 'unknown';
      newKeys.add(idKey);
      newKeys.add(nameKey);
      newKeys.add(statusKey);
      if (info !== null && typeof info.printerMake === 'string' && info.printerMake.length > 0) {
        fields[makeKey] = info.printerMake;
        newKeys.add(makeKey);
      }
      // Capability / description summary (M3 printer.* refinement).
      if (info !== null && typeof info.description === 'string' && info.description.length > 0) {
        const descKey = `printer.${n}.description`;
        fields[descKey] = info.description.trim().slice(0, 160);
        newKeys.add(descKey);
      }
      const pageSizesVal = printerPageSizes(info);
      if (pageSizesVal.length > 0) {
        const key = `printer.${n}.pageSizes`;
        fields[key] = pageSizesVal.slice(0, 512);
        newKeys.add(key);
      }
      const colorModesVal = printerColorModes(info);
      if (colorModesVal.length > 0) {
        const key = `printer.${n}.colorModes`;
        fields[key] = colorModesVal;
        newKeys.add(key);
      }
      const duplexModesVal = printerDuplexModes(info);
      if (duplexModesVal.length > 0) {
        const key = `printer.${n}.duplexModes`;
        fields[key] = duplexModesVal;
        newKeys.add(key);
      }
      const orientationsVal = printerOrientations(info);
      if (orientationsVal.length > 0) {
        const key = `printer.${n}.orientations`;
        fields[key] = orientationsVal;
        newKeys.add(key);
      }
      const preferencesVal = printerPreferencesSummary(info);
      if (preferencesVal.length > 0) {
        const key = `printer.${n}.preferences`;
        fields[key] = preferencesVal;
        newKeys.add(key);
      }
      count++;
    }
  } catch (_e) {
    available = false;
    count = 0;
    truncated = false;
    fields['printer.available'] = false;
    fields['printer.count'] = 0;
    fields['printer.truncated'] = false;
    newKeys.add('printer.available');
    newKeys.add('printer.count');
    newKeys.add('printer.truncated');
    if (!gPrinterWarned) {
      gPrinterWarned = true;
      logWarn('printer list unavailable or PRINT permission denied, degrading');
    }
    if (gen !== gSessionGen || gDestroyed || myGen !== gPrinterRefreshGen) return;
    const del: string[] = [];
    gPrinterKeys.forEach((k: string) => {
      if (!newKeys.has(k)) del.push(k);
    });
    gPrinterKeys = newKeys;
    applyStateChanges(fields, del, 'printer');
    return;
  }

  if (gen !== gSessionGen || gDestroyed || myGen !== gPrinterRefreshGen) return;

  fields['printer.available'] = available;
  fields['printer.count'] = count;
  fields['printer.truncated'] = truncated;
  newKeys.add('printer.available');
  newKeys.add('printer.count');
  newKeys.add('printer.truncated');

  const del: string[] = [];
  gPrinterKeys.forEach((k: string) => {
    if (!newKeys.has(k)) del.push(k);
  });
  gPrinterKeys = newKeys;
  applyStateChanges(fields, del, 'printer');
}

// ── Subscriptions ────────────────────────────────────────────────────
function registerNetworkEvents(gen: number): void {
  try {
    const netConn = connection.createNetConnection();
    gNetConn = netConn;
    netConn.register((err: BusinessError) => {
      if (err) {
        logWarn('network register failed');
      }
    });
    netConn.on('netAvailable', (_data: connection.NetHandle) => {
      if (gen === gSessionGen) scheduleNetworkRefresh();
    });
    netConn.on('netLost', (_data: connection.NetHandle) => {
      if (gen === gSessionGen) scheduleNetworkRefresh();
    });
    netConn.on('netCapabilitiesChange', (_data: connection.NetCapabilityInfo) => {
      if (gen === gSessionGen) scheduleNetworkRefresh();
    });
    netConn.on('netConnectionPropertiesChange', (_data: connection.NetConnectionPropertyInfo) => {
      if (gen === gSessionGen) scheduleNetworkRefresh();
    });
    netConn.on('netUnavailable', () => {
      if (gen === gSessionGen) scheduleNetworkRefresh();
    });
  } catch (_e) {
    logWarn('createNetConnection failed');
  }
}

function registerDisplayEvents(gen: number): void {
  const onDisplayChange = (_id: number): void => {
    if (gen === gSessionGen) scheduleDisplayRefresh();
  };
  try {
    display.on('change', onDisplayChange);
    display.on('add', onDisplayChange);
    display.on('remove', onDisplayChange);
    gDisplaySubscribed = true;
  } catch (_e) {
    logWarn('display.on(change) unavailable');
  }
  try {
    display.on('foldStatusChange', (_status: display.FoldStatus) => {
      if (gen === gSessionGen) scheduleDisplayRefresh();
    });
    display.on('foldDisplayModeChange', (_mode: display.FoldDisplayMode) => {
      if (gen === gSessionGen) scheduleDisplayRefresh();
    });
    gFoldSubscribed = true;
  } catch (_e) {
    // Foldable APIs are optional; non-fold devices may not support them.
  }
}

function registerPrinterEvents(gen: number): void {
  if (gPrinterChangeRegistered) return;
  try {
    if (!canIUse('SystemCapability.Print.PrintFramework')) return;
    const cb = (_event: print.PrinterEvent, _info: print.PrinterInformation): void => {
      if (gen === gSessionGen) schedulePrinterRefresh();
    };
    print.on('printerChange', cb);
    gPrinterChangeCb = cb;
    gPrinterChangeRegistered = true;
  } catch (_e) {
    logWarn('printerChange subscription unavailable');
    const fields: Record<string, StateValue> = {};
    fields['printer.available'] = false;
    fields['printer.count'] = 0;
    fields['printer.truncated'] = false;
    const del: string[] = [];
    gPrinterKeys.forEach((k: string) => {
      if (k !== 'printer.available' && k !== 'printer.count' && k !== 'printer.truncated') {
        del.push(k);
      }
    });
    const keep: Set<string> = new Set<string>();
    keep.add('printer.available');
    keep.add('printer.count');
    keep.add('printer.truncated');
    gPrinterKeys = keep;
    applyStateChanges(fields, del, 'printer');
  }
}

async function subscribeCommonEvents(gen: number): Promise<void> {
  try {
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: COMMON_EVENTS
    };
    const subscriber = await commonEventManager.createSubscriber(info);
    if (gen !== gSessionGen || gDestroyed) {
      return;
    }
    gCommonEventSubscriber = subscriber;
    commonEventManager.subscribe(subscriber, (err: BusinessError, data: commonEventManager.CommonEventData) => {
      if (err) {
        return;
      }
      if (gen !== gSessionGen || gDestroyed) return;
      if (data !== undefined && data !== null && typeof data.event === 'string') {
        handleCommonEvent(data.event);
      }
    });
  } catch (_e) {
    logWarn('common event subscription failed');
  }
}

function registerEnvironmentCallback(ctx: common.UIAbilityContext): void {
  try {
    const appCtx = ctx.getApplicationContext();
    const cb = new LclEnvCallback();
    gEnvCallback = cb;
    gEnvCallbackId = appCtx.on('environment', cb);
  } catch (_e) {
    logWarn('environment callback registration failed');
  }
}

function onInputDevicesChanged(): void {
  if (!gStarted || gDestroyed) return;
  if (gInputTimer >= 0) {
    clearTimeout(gInputTimer);
  }
  gInputTimer = setTimeout(() => {
    gInputTimer = -1;
    // KeyboardDetector already refreshed its shared presence cache before
    // notifying; reuse it instead of enumerating devices a second time.
    applyInputPresence(getInputPresence(), gSessionGen);
  }, 150);
}

function registerSubscriptions(ctx: common.UIAbilityContext, gen: number): void {
  initKeyboardDetector();
  setInputPresenceListener(onInputDevicesChanged);
  registerDisplayEvents(gen);
  registerNetworkEvents(gen);
  registerPrinterEvents(gen);
  registerEnvironmentCallback(ctx);
  subscribeCommonEvents(gen).catch(() => {});
}

function clearTimer(timer: number): number {
  if (timer >= 0) {
    clearTimeout(timer);
    clearInterval(timer);
  }
  return -1;
}

function cleanupSubscriptions(): void {
  gPowerTimer = clearTimer(gPowerTimer);
  gNetworkTimer = clearTimer(gNetworkTimer);
  gInputTimer = clearTimer(gInputTimer);
  gDisplayTimer = clearTimer(gDisplayTimer);
  gPrinterTimer = clearTimer(gPrinterTimer);
  gStorageTimer = clearTimer(gStorageTimer);

  setInputPresenceListener(null);

  if (gDisplaySubscribed) {
    try {
      display.off('change');
      display.off('add');
      display.off('remove');
    } catch (_e) {
    }
    gDisplaySubscribed = false;
  }
  if (gFoldSubscribed) {
    try {
      display.off('foldStatusChange');
      display.off('foldDisplayModeChange');
    } catch (_e) {
    }
    gFoldSubscribed = false;
  }
  if (gNetConn !== null) {
    try {
      gNetConn.unregister((_err: BusinessError) => {});
    } catch (_e) {
    }
    gNetConn = null;
  }
  if (gPrinterChangeRegistered && gPrinterChangeCb !== null) {
    try {
      print.off('printerChange', gPrinterChangeCb);
    } catch (_e) {
    }
    gPrinterChangeRegistered = false;
    gPrinterChangeCb = null;
  }
  if (gCommonEventSubscriber !== null) {
    try {
      commonEventManager.unsubscribe(gCommonEventSubscriber, (_err: BusinessError) => {});
    } catch (_e) {
    }
    gCommonEventSubscriber = null;
  }
  if (gEnvCallback !== null && gCtx !== null && gEnvCallbackId >= 0) {
    try {
      const appCtx = gCtx.getApplicationContext();
      appCtx.off('environment', gEnvCallbackId).catch(() => {});
    } catch (_e) {
    }
  }
  gEnvCallback = null;
  gEnvCallbackId = -1;
}

function startStoragePolling(): void {
  if (gStorageTimer >= 0) return;
  gStorageTimer = setInterval(() => {
    if (!gStarted || gDestroyed || !gForeground) return;
    refreshStorage();
  }, LCL_SYSTEM_STORAGE_POLL_MS);
}

// ── Lifecycle API (called only for the primary instance) ─────────────
export function startSystemCollector(ctx: common.UIAbilityContext,
                                     launchParam: AbilityConstant.LaunchParam): void {
  if (gStarted && !gDestroyed) {
    gCtx = ctx;
    onPrimaryForeground();
    return;
  }

  gSessionGen++;
  const gen = gSessionGen;
  gCtx = ctx;
  gStarted = true;
  gForeground = false;
  gDestroyed = false;
  gResyncPending = false;
  gPrinterWarned = false;
  gNetworkWarned = false;
  gPrinterInfoWarned = false;
  gPrinterRefreshGen++;
  gPrinterKeys = new Set<string>();
  gInputPresence = {
    keyboardPresent: false,
    mousePresent: false,
    touchpadPresent: false,
    touchPresent: false
  };
  gHasPointerDevice = false;
  gState = new Map<string, StateValue>();

  try {
    ctx.getApplicationContext().setColorMode(
      ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
  } catch (_e) {
    logWarn('setColorMode(COLOR_MODE_NOT_SET) failed');
  }

  let config: Configuration | null = null;
  try {
    config = ctx.config;
  } catch (_e) {
    config = null;
  }
  gLastConfig = config;

  gState.set('env.lifecycle', 'created');
  gState.set('env.foreground', false);
  gState.set('env.memoryLevel', 'unknown');
  gState.set('display.lockState', 'unknown');
  try {
    gState.set('display.screenOn', power.isActive());
  } catch (_e) {
  }

  fillDeviceFields(gState);
  fillConfigFields(gState, config);
  readTimeZoneInto(gState);
  readDisplayInto(gState);
  fillInputFields(gState, gInputPresence);
  readPowerInto(gState);
  readNetworkInto(gState);
  readStorageTotalsInto(gState);

  gRev++;
  publishSnapshot('initial');
  registerSubscriptions(ctx, gen);

  refreshTime(gen).catch(() => {});
  refreshInput(gen).catch(() => {});
  refreshBundleStats(gen).catch(() => {});
  refreshPrinters(gen).catch(() => {});
  logInfo('system collector started');
}

export function onPrimaryForeground(): void {
  if (!gStarted || gDestroyed || gCtx === null) return;
  gForeground = true;
  const gen = gSessionGen;

  const fresh = copyStateMap(gState);
  fresh.set('env.lifecycle', 'foreground');
  fresh.set('env.foreground', true);
  if (gLastConfig === null) {
    try {
      gLastConfig = gCtx.config;
    } catch (_e) {
    }
  }
  fillConfigFields(fresh, gLastConfig);
  readTimeZoneInto(fresh);
  try {
    fresh.set('display.screenOn', power.isActive());
  } catch (_e) {
  }
  readDisplayInto(fresh);
  fillInputFields(fresh, gInputPresence);
  readPowerInto(fresh);
  readNetworkInto(fresh);
  readStorageTotalsInto(fresh);

  if (!mapsEqual(gState, fresh)) {
    gRev++;
  }
  gState = fresh;
  publishSnapshot('foreground');

  startStoragePolling();
  refreshTime(gen).catch(() => {});
  refreshInput(gen).catch(() => {});
  refreshBundleStats(gen).catch(() => {});
  refreshPrinters(gen).catch(() => {});
}

export function onPrimaryBackground(): void {
  if (!gStarted || gDestroyed) return;
  gForeground = false;
  gStorageTimer = clearTimer(gStorageTimer);
  const fields: Record<string, StateValue> = {};
  fields['env.lifecycle'] = 'background';
  fields['env.foreground'] = false;
  applyStateChanges(fields, [], 'background');
}

export function onPrimaryDestroy(): void {
  if (!gStarted || gDestroyed) return;
  const fields: Record<string, StateValue> = {};
  fields['env.lifecycle'] = 'destroyed';
  fields['env.foreground'] = false;
  gForeground = false;
  applyStateChanges(fields, [], 'destroy');

  gDestroyed = true;
  gStarted = false;
  gSessionGen++;
  gPrinterRefreshGen++;
  cleanupSubscriptions();
  gCtx = null;
  gLastConfig = null;
  gState = new Map<string, StateValue>();
  logInfo('system collector stopped');
}

export function onPrimaryConfigurationUpdate(config: Configuration): void {
  if (!gStarted || gDestroyed) return;
  gLastConfig = config;
  const m = new Map<string, StateValue>();
  fillConfigFields(m, config);
  m.set('input.pointerPresent',
    gHasPointerDevice || gInputPresence.mousePresent || gInputPresence.touchpadPresent);
  const keys: string[] = CONFIG_KEYS.concat(['input.pointerPresent']);
  applySubsystemFields(m, keys, 'configuration');
}
