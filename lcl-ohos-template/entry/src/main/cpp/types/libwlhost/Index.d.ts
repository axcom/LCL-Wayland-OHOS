// appLibName is the Pascal app library base name from AppConfig.APP_LIB_NAME:
// bare name only (no lib prefix / .so suffix), e.g. 'lclwayland' -> liblclwayland.so.
// appArgs is the optional 9th argument: the raw AppConfig.APP_ARGS template
// (may contain %want.<field>% macros). Omit or pass '' for no extra argv.
export const start: (appLibName: string, surfaceId: string, width: number, height: number,
                     density: number, filesDir: string, cacheDir: string,
                     fontDir: string, appArgs?: string) => string;
export const stop: () => void;
export const attachWindow: (waylandId: number, surfaceId: string,
                            width: number, height: number, density: number) => void;
export const detachWindow: (waylandId: number) => void;
export const resizeWindow: (waylandId: number, width: number, height: number,
                            density: number) => void;
// Keep the primary OHOS window on its current startup/HAP rect and ask the
// Pascal client to repaint at this content size (forced configure).
export const configurePrimaryWindow: (width: number, height: number,
                                      density: number) => void;
export const focusWindow: (waylandId: number) => void;
export const closeWindow: (waylandId: number) => void;
export const dismissPopups: () => void;
export const setWindowMetrics: (waylandId: number, generation: number,
                               contentLeft: number, contentTop: number,
                               contentWidth: number, contentHeight: number,
                               workLeft: number, workTop: number,
                               workWidth: number, workHeight: number,
                               windowLeft: number, windowTop: number,
                               windowWidth: number, windowHeight: number,
                               displayWidth: number, displayHeight: number,
                               maximized: number) => void;
export const setSandboxPaths: (filesDir: string, cacheDir: string,
                               tempDir: string, resourceDir: string,
                               databaseDir: string, preferencesDir: string,
                               bundleCodeDir: string, distributedFilesDir: string,
                               cloudFileDir: string) => void;
export const setWindowEventCallback: (cb: (json: string) => void) => void;
export const pointer: (waylandId: number, action: number, x: number, y: number,
                       button: number, axis: number) => void;
export const key: (waylandId: number, evdev: number, pressed: boolean,
                   mods: number) => void;
export const clearModifiers: () => void;
export const imeCommit: (waylandId: number, text: string) => void;
export const imeDelete: (waylandId: number, before: number, after: number) => void;
export const version: () => string;
// System state / want envelope (UTF-8 JSON). Returns false when rejected
// (empty / non-string / over 64 KiB / queue full / bad parameters).
export const notifySystemState: (json: string) => boolean;
// Cold launch basic fields; also the %want.<field>% macro source for APP_ARGS.
// Missing/non-string arguments are treated as empty strings; entitiesJson is
// a JSON array text and flagsText is a decimal string.
export const setLaunchInfo: (deviceId: string, bundleName: string, moduleName: string,
                             abilityName: string, uri: string, type: string, action: string,
                             entitiesJson: string, flagsText: string) => void;
// Print job result from ArkTS (PrintBridge.ets) back to Pascal: state is one of
// submitted | succeed | fail | cancel | block | closed | error. Returns true
// when the result was queued for the Pascal UI thread.
export const printResult: (jobId: number, state: string, ok: boolean, error: string) => boolean;
// Host command delivered from Pascal (liblclwayland) to ArkTS: file picker
// requests (type 4) and file I/O operations (type 5).
export interface HostCommand {
  type: number;
  reqId: number;
  x: number;
  y: number;
  offset: number;
  length: number;
  payload: string;
  data?: ArrayBuffer;
}
export const setHostCommandCallback: (cb: (cmd: HostCommand) => void) => void;
// Picker result from ArkTS (FilePicker.ets): resultJson is
// '{"uris":[...],"code":0|-1|-2}'. Returns true when queued for Pascal.
export const notifyFilePickerResult: (reqId: number, resultJson: string) => boolean;
// File I/O result from ArkTS (FileIo.ets): resultJson is
// '{"code":0,"errCode":0,"handle":1,"n":123,"size":456}', data is the read
// payload (optional). Returns true when delivered to the waiting request.
export const notifyFileIoResult: (reqId: number, resultJson: string, data?: ArrayBuffer) => boolean;
