unit lcl_ohos_bridge;

{ OHOS host bridge for the LCL CustomDrawn Wayland widgetset.

  This unit owns the reverse host bridge to the OHOS host library
  (libwlhost.so): it opens the library, performs the versioned
  lcl_bridge_init handshake, and keeps the C-ABI tables and host function
  pointers.  It is compiled only when OHOS is defined.  The platform-neutral
  facade in customdrawn_waylandproc forwards to it from its {$ifdef OHOS}
  branches and compiles to no-ops/fallbacks everywhere else, so Linux and
  other targets never pull in libwlhost.so, lcl_ohos_system or
  libnative_drawing.so through this bridge.

  Keep TWLClientApi / TWLHostApi / TWlWindowMetrics in sync with
  entry/src/main/cpp/lcl_bridge.h.  The initialization section checks the
  record sizes before any host call is made. }

{$mode objfpc}{$H+}
{$packrecords c}

{$ifndef OHOS}
  {$error lcl_ohos_bridge is the OHOS host bridge and is only compiled when OHOS is defined.}
{$endif}

interface

uses
  Types, SysUtils;

const
  { Keep in sync with WL_BRIDGE_VERSION in entry/src/main/cpp/lcl_bridge.h.
    Bump both whenever a field is added, removed or reordered. }
  WL_BRIDGE_VERSION = 6;

  { The OHOS host library: owns the Wayland compositor, the ArkTS window
    and the platform services (sandbox dirs, clipboard, tray, pickers). }
  WL_BRIDGE_HOST_LIBRARY = 'libwlhost.so';

type

  { Screen geometry of one OHOS window, in physical pixels.  content_* is
    the XComponent origin/size (windowRect + Area.globalPosition; the
    globalPosition carries the status-bar inset when maximized), work_* is
    the usable screen area, window_* is the raw OHOS windowRect.  All
    rects are screen-relative.  Keep in sync with WlWindowMetrics in
    entry/src/main/cpp/lcl_bridge.h.

    customdrawn_waylandproc exposes this record under the same name: on OHOS
    it is a type alias to this one, on other targets it mirrors the layout
    so the widgetset's host-metrics call sites compile unchanged. }
  TWlWindowMetrics = record
    valid:          LongInt;
    generation:     LongInt;
    content_left:   LongInt;
    content_top:    LongInt;
    content_width:  LongInt;
    content_height: LongInt;
    work_left:      LongInt;
    work_top:       LongInt;
    work_width:     LongInt;
    work_height:    LongInt;
    window_left:    LongInt;
    window_top:     LongInt;
    window_width:   LongInt;
    window_height:  LongInt;
    display_width:  LongInt;   { full physical display, not XComponent output }
    display_height: LongInt;
    maximized:      LongInt;   { WMS MAXIMIZE / FULL_SCREEN }
  end;
  PWlWindowMetrics = ^TWlWindowMetrics;

  { The argument is the client-side wl_surface id, which the compositor
    maps back to its own toplevel id.  Using the surface id avoids
    duplicating the compositor's window numbering inside the client.
    surface id 0 asks the host for the primary window's metrics. }
  TWLHostWindowResizeProc = procedure(ASurfaceId, AWidth, AHeight: LongInt); cdecl;

  { Tells the OHOS host whether this toplevel draws its own title bar
    (LCL BorderStyle = bsNone) and whether it offers a maximize button.
    Flags: bit0 = csd, bit1 = maximize not offered (0 = offered, keeping
    older 0/1 callers compatible).  Like the resize callback this uses the
    client-side wl_surface id. }
  TWLHostWindowDecorProc = procedure(ASurfaceId, ACSD: LongInt); cdecl;

  { Explicit host-side window move.  ALeft/ATop are screen pixels in the
    same content-origin space as ClientToScreen/GetWindowRelativePosition. }
  TWLHostWindowMoveProc = procedure(ASurfaceId, ALeft, ATop: LongInt); cdecl;

  { Host getter for the window metrics.  Returns nonzero when the host has
    a report for the surface; zero leaves the record untouched/invalid. }
  TWLHostWindowMetricsProc = function(ASurfaceId: LongInt;
    AMetrics: PWlWindowMetrics): LongInt; cdecl;

  { Sandbox directory getter.  Returns a strdup'ed path the caller frees
    with libc free; nil when the directory is unavailable. }
  TWLHostGetUserDirProc = function(ADirType: LongInt): PChar; cdecl;

  { System clipboard (pasteboard).  Set returns 0 on success; get returns
    a strdup'ed UTF-8 string the caller frees with libc free. }
  TWLHostClipboardSetTextProc = function(AText: PChar): LongInt; cdecl;
  TWLHostClipboardGetTextProc = function: PChar; cdecl;

  { System file picker request (v6 host slot show_file_picker).  APickerType
    is 0 Document, 1 Photo, 2 Audio, 3 DocumentSave; AOptsJson is a UTF-8
    JSON object ({"max":..,"suffix":[..]} or {"name":"..","suffix":[..]}).
    The host answers asynchronously through the system event queue. }
  TWLHostShowFilePickerProc = procedure(AReqId, APickerType: LongInt;
    AOptsJson: PChar); cdecl;

  { File I/O request (v6 host slot file_io).  AOp is a FileIoOp value
    (0 OPEN, 1 READ, 2 WRITE, 3 TRUNCATE, 4 FSYNC, 5 CLOSE, 6 STAT, 7 DELETE),
    AArg the OpenMode bitmask (OPEN) or handle id (other ops), AOffset/ALength
    the file offset/length, AUri the URI (OPEN/STAT/DELETE) and AData/ADataLen
    the write buffer (WRITE).  The host invokes the registered file_io_result
    callback synchronously before returning. }
  TWLHostFileIoProc = procedure(AReqId, AOp, AArg: LongInt;
    AOffset, ALength: Int64; AUri: PChar; AData: Pointer;
    ADataLen: LongInt); cdecl;

  { Source-side drag start (v6 reserved slot drag_start).
    ADataJson: text/html/files/uris/...; AExtraJson: {"surfaceId":N,...}.
    Returns the host drag session id (> 0) or 0 when unavailable. }
  TWLHostDragStartProc = function(ADataJson, AExtraJson: PChar): Int64; cdecl;

  { Per-window drop enable switch (v6 reserved slot set_dnd_enabled).
    ASurfaceId is the client wl_surface id (TWaylandWindowInfo.Surface.Id). }
  TWLHostSetDndEnabledProc = procedure(ASurfaceId, AEnabled: LongInt); cdecl;

  { Pascal -> host callbacks declared in TWLClientApi's v2 fixed slots. }
  TWLClientFilePickerResultProc = procedure(AReqId: LongInt; AJson: PChar); cdecl;
  TWLClientFileIoResultProc = procedure(AReqId: LongInt; AJson: PChar;
    AData: Pointer; ADataLen: LongInt); cdecl;
  TWLClientDragEventProc = procedure(ASurfaceId, AKind, AX, AY: LongInt;
    ASummaryJson: PChar); cdecl;
  TWLClientDragDropProc = function(ASurfaceId, AX, AY: LongInt;
    ARecordsJson: PChar): LongInt; cdecl;
  TWLClientDragEndProc = procedure(ASessionId: Int64; AResult: LongInt); cdecl;

  { Plain handler types used by the platform-neutral units (no `of object`). }
  TWLFilePickerResultHandler = procedure(AReqId: LongInt; AJson: PChar);
  TWLFileIoResultHandler = procedure(AReqId: LongInt; AJson: PChar;
    AData: Pointer; ADataLen: LongInt);

  { System state push callback (v6).  The host invokes it only during
    lcl_bridge_init to flush queued envelopes; Pascal only copies the JSON. }
  TWLSystemStateUpdateProc = procedure(AJson: PChar); cdecl;

  { Runtime system event pull (v6).  Returns a strdup'ed UTF-8 JSON
    envelope the caller frees with libc free; nil when the queue is empty. }
  TWLHostTakeEventProc = function: PChar; cdecl;

  { Optional print submit entry exported by libwlhost.so (resolved with
    dlsym; not part of the versioned host table, so ABI v6 is unchanged).
    AJson is a UTF-8 request {"type":"printSubmit","id":N,"title":"...",
    "files":["/sandbox/path.pdf"],...}; returns 0 when the request was
    queued to ArkTS, negative on failure. }
  TWLHostPrintSubmitProc = function(AJson: PChar): LongInt; cdecl;

  { Standalone drop-URI staging export wlhost_dnd_stage (dlsym, like
    wlhost_print_submit): AReqId request id, AUri source URI, ADestJson
    {"dest":"<abs path>","isDir":true|false}.  Blocks the calling worker
    thread until ArkTS copied the file/folder or the host timed out.  Returns
    a strdup'ed JSON {"code":0|-2|-3,...}; caller frees with libc free. }
  TWLHostDndStageProc = function(AReqId: LongInt; AUri, ADestJson: PChar): PChar; cdecl;

  { Pascal -> host table.  v2 declares the full event table up front so
    the tray / picker / drag-and-drop services can be filled in without
    another ABI break.  Unused slots stay nil. }
  TWLClientApi = record
    version:            LongInt;
    tray_event:         Pointer;
    file_picker_result: Pointer;
    file_io_result:     Pointer;
    drag_event:         Pointer;
    drag_process_drop:  Pointer;
    drag_end:           Pointer;
    { v6: system state / want envelope push (flush during lcl_bridge_init). }
    system_state_update: Pointer;   { TWLSystemStateUpdateProc }
  end;
  PWLClientApi = ^TWLClientApi;

  { Host -> Pascal table.  lcl_bridge_init fills this in and Pascal calls
    the entries through the OHOSBridge* functions below.
    Fields are untyped pointers so the record stays C-ABI sized; they are
    cast to the cdecl types above at the call site. }
  TWLHostApi = record
    version:            LongInt;
    request_window_resize: Pointer;   { TWLHostWindowResizeProc }
    request_window_decor:  Pointer;   { TWLHostWindowDecorProc }
    get_window_metrics:    Pointer;   { TWLHostWindowMetricsProc }
    get_user_dir:          Pointer;
    clipboard_set_text:    Pointer;
    clipboard_get_text:    Pointer;
    tray_add:              Pointer;
    tray_set_menu:         Pointer;
    tray_remove:           Pointer;
    show_file_picker:      Pointer;
    file_io:               Pointer;
    drag_start:            Pointer;
    set_dnd_enabled:       Pointer;
    request_window_move:   Pointer;   { TWLHostWindowMoveProc }
    lclfont_measure:       Pointer;   { TLclFontMeasure }
    lclfont_render:        Pointer;   { TLclFontRender }
    lclfont_free:          Pointer;   { TLclFontFree }
    { Phase 3 Typography paragraph layout API (v5). }
    lclfont_layout_create:   Pointer;
    lclfont_layout_destroy:  Pointer;
    lclfont_layout_metrics:  Pointer;
    lclfont_layout_clusters: Pointer;
    lclfont_layout_lines:    Pointer;
    lclfont_layout_hittest:  Pointer;
    lclfont_layout_render:   Pointer;
    { v6: runtime system state / want event pull. }
    take_event:              Pointer;   { TWLHostTakeEventProc }
  end;
  PWLHostApi = ^TWLHostApi;

  { lcl_bridge_init signature.  Returns 0 on success, -1 on a version
    mismatch, -2 when a required entry is missing. }
  TWLBridgeInitFn = function(AVersion: LongInt; AClientApi: PWLClientApi;
    AHostApi: PWLHostApi): LongInt; cdecl;

{ Opens libwlhost.so and performs the versioned table handshake.  Call once
  before Application.Initialize; idempotent.  Returns False when the host
  library or entry point is missing or the ABI does not match, in which
  case host window services stay no-ops. }
function OHOSBridgeConnect: Boolean;

procedure OHOSBridgeRequestWindowResize(ASurfaceId, AWidth, AHeight: LongInt);
procedure OHOSBridgeRequestWindowDecor(ASurfaceId, ACSD: LongInt);
procedure OHOSBridgeRequestWindowMove(ASurfaceId, ALeft, ATop: LongInt);

{ Reads the host-cached screen geometry of the window that owns
  ASurfaceId.  Returns False when the bridge is down or the host has not
  reported yet. }
function OHOSBridgeGetWindowMetrics(ASurfaceId: LongInt;
  out AMetrics: TWlWindowMetrics): Boolean;

{ Sandbox directory query.  ADirType follows the host convention:
  0 files, 1 cache, 2 temp, 3 resource, 4 database, 5 preferences,
  6 bundleCode, 7 distributed, 8 cloud, 10..16 public user dirs,
  101 sandbox Downloads, 102 sandbox Documents.  Returns '' when the
  bridge is down or the directory is unavailable. }
function OHOSBridgeGetUserDir(ADirType: LongInt): string;

{ System clipboard text.  Set returns True when the host accepted the
  text; Get returns '' when the clipboard has no text or is unreadable. }
function OHOSBridgeClipboardSetText(const AText: string): Boolean;
function OHOSBridgeClipboardGetText: string;

{ Print submit (optional host export wlhost_print_submit).  Returns 0 when
  the request was handed to ArkTS, -100 when the loaded libwlhost.so does
  not export it, other negative values for host-side failures (-2 = the
  ArkTS window event callback is not registered yet). }
function OHOSBridgePrintSubmit(const AJson: string): LongInt;
function OHOSBridgePrintAvailable: Boolean;

{ System file picker (v6).  ShowFilePicker posts an asynchronous request and
  returns True when the host accepted it; the result arrives through the
  system event queue (WLSystemSetOnPickerResult).  Returns False when the
  bridge or the show_file_picker slot is unavailable. }
procedure OHOSBridgeSetFilePickerResultHandler(AHandler: TWLFilePickerResultHandler);
procedure OHOSBridgeSetFileIoResultHandler(AHandler: TWLFileIoResultHandler);
function OHOSBridgeShowFilePicker(AReqId, APickerType: LongInt;
  const AOptsJson: string): Boolean;
function OHOSBridgeFilePickerAvailable: Boolean;

{ File I/O (v6).  Blocks inside the host until the matching result arrives
  (or the host's timeout expires); the registered result handler receives
  the JSON reply and optional read data synchronously before this returns.
  Returns False when the bridge or the file_io slot is unavailable. }
function OHOSBridgeFileIo(AReqId, AOp, AArg: LongInt; AOffset, ALength: Int64;
  const AUri: string; AData: Pointer; ADataLen: LongInt): Boolean;
function OHOSBridgeFileIoAvailable: Boolean;

{ System drag-and-drop (v6 reserved host/client slots).  Source and target
  capabilities are optional independently: an older host leaving the slots
  nil only disables DnD. }
function OHOSBridgeDragSourceAvailable: Boolean;
function OHOSBridgeDragTargetAvailable: Boolean;
function OHOSBridgeStartDrag(ASurfaceId: LongWord;
  const ADataJson, AExtraJson: string): Int64;
procedure OHOSBridgeSetDndEnabled(ASurfaceId: LongWord; AEnabled: Boolean);
function OHOSBridgeDndStageAvailable: Boolean;
function OHOSBridgeDndStage(AReqId: LongInt; const AUri,
  ADestJson: string): string;

implementation

uses
  lcl_ohos_system, customdrawnwaylandfont_ohos, ohosdrag;

{ libc dynamic loader.  On OHOS musl the dl* functions live in libc; the
  FPC dynlibs unit would add another layer without buying anything here.
  RTLD_LAZY matches the value used by fpGUI's bridge. }
const
  RTLD_LAZY = 1;

function dlopen(AFileName: PChar; AMode: LongInt): Pointer; cdecl;
  external 'c' name 'dlopen';
function dlsym(AHandle: Pointer; AName: PChar): Pointer; cdecl;
  external 'c' name 'dlsym';

var
  WLHostWindowResize: TWLHostWindowResizeProc = nil;
  WLHostWindowDecor: TWLHostWindowDecorProc = nil;
  WLHostWindowMetrics: TWLHostWindowMetricsProc = nil;
  WLHostWindowMove: TWLHostWindowMoveProc = nil;
  WLHostGetUserDir: TWLHostGetUserDirProc = nil;
  WLHostClipboardSetText: TWLHostClipboardSetTextProc = nil;
  WLHostClipboardGetText: TWLHostClipboardGetTextProc = nil;
  WLHostTakeEventPtr: TWLHostTakeEventProc = nil;
  WLHostPrintSubmitPtr: TWLHostPrintSubmitProc = nil;
  WLHostShowFilePicker: TWLHostShowFilePickerProc = nil;
  WLHostFileIo: TWLHostFileIoProc = nil;
  WLHostDragStart: TWLHostDragStartProc = nil;
  WLHostSetDndEnabled: TWLHostSetDndEnabledProc = nil;
  WLHostDndStagePtr: TWLHostDndStageProc = nil;
  WLFilePickerResultHandler: TWLFilePickerResultHandler = nil;
  WLFileIoResultHandler: TWLFileIoResultHandler = nil;
  WLClientApiTable: TWLClientApi;
  WLHostApiTable: TWLHostApi;
  WLBridgeConnected: Boolean = False;

procedure WLSystemStateCallback(AJson: PChar); cdecl;
begin
  { Only copy the raw JSON into lcl_ohos_system's pending list.  No LCL
    call is allowed here: the flush runs before Application.Initialize. }
  WLSystemAcceptPushJson(AJson);
end;

procedure WLFilePickerResultCallback(AReqId: LongInt; AJson: PChar); cdecl;
begin
  if Assigned(WLFilePickerResultHandler) then
    WLFilePickerResultHandler(AReqId, AJson);
end;

procedure WLFileIoResultCallback(AReqId: LongInt; AJson: PChar;
  AData: Pointer; ADataLen: LongInt); cdecl;
begin
  if Assigned(WLFileIoResultHandler) then
    WLFileIoResultHandler(AReqId, AJson, AData, ADataLen);
end;

{ DnD bridge callbacks.  These run on the JS/ArkTS UI thread: copy the UTF-8
  payload into the thread-safe ohosdrag queue and return immediately.  Never
  call LCL or wait for the Pascal UI thread here. }
procedure WLClientDragEventCallback(ASurfaceId, AKind, AX, AY: LongInt;
  ASummaryJson: PChar); cdecl;
var
  S: string;
begin
  if ASurfaceId <= 0 then Exit;
  if ASummaryJson <> nil then
  begin
    S := string(AnsiString(ASummaryJson));
    if Length(S) > OHOSDragMaxSummaryBytes then Exit;
  end
  else
    S := '';
  OHOSDragEnqueueHover(LongWord(ASurfaceId), AKind, AX, AY, S);
end;

function WLClientDragDropCallback(ASurfaceId, AX, AY: LongInt;
  ARecordsJson: PChar): LongInt; cdecl;
var
  S: string;
begin
  Result := 0;
  if (ASurfaceId <= 0) or (ARecordsJson = nil) then Exit;
  S := string(AnsiString(ARecordsJson));
  if Length(S) > OHOSDragMaxRecordsBytes then Exit;
  if OHOSDragEnqueueDrop(LongWord(ASurfaceId), AX, AY, S) then
    Result := (1 shl OHOS_DROP_ACCEPT_SHIFT) or OHOS_DROP_ACTION_COPY;
end;

procedure WLClientDragEndCallback(ASessionId: Int64; AResult: LongInt); cdecl;
begin
  OHOSDragEnqueueEnd(ASessionId, AResult);
end;

function WLHostTakeEvent: PChar; cdecl;
begin
  if Assigned(WLHostTakeEventPtr) then
    Result := WLHostTakeEventPtr()
  else
    Result := nil;
end;

function OHOSBridgeConnect: Boolean;
var
  LibHandle: Pointer;
  Init: TWLBridgeInitFn;
begin
  if WLBridgeConnected then Exit(True);
  Result := False;

  LibHandle := dlopen(WL_BRIDGE_HOST_LIBRARY, RTLD_LAZY);
  if LibHandle = nil then Exit;
  Init := TWLBridgeInitFn(dlsym(LibHandle, 'lcl_bridge_init'));
  if not Assigned(Init) then Exit;

  FillChar(WLClientApiTable, SizeOf(WLClientApiTable), 0);
  WLClientApiTable.version := WL_BRIDGE_VERSION;
  WLClientApiTable.file_picker_result := @WLFilePickerResultCallback;
  WLClientApiTable.file_io_result := @WLFileIoResultCallback;
  WLClientApiTable.drag_event := @WLClientDragEventCallback;
  WLClientApiTable.drag_process_drop := @WLClientDragDropCallback;
  WLClientApiTable.drag_end := @WLClientDragEndCallback;
  WLClientApiTable.system_state_update := @WLSystemStateCallback;
  { Drop anything queued by a previous bridge session. }
  OHOSDragReset;
  FillChar(WLHostApiTable, SizeOf(WLHostApiTable), 0);
  if Init(WL_BRIDGE_VERSION, @WLClientApiTable, @WLHostApiTable) <> 0 then Exit;

  { Validate what the host returned instead of trusting the version check:
    an old libwlhost that ignores the table would otherwise leave nil slots
    that later turn into crashes at the first form resize. }
  if WLHostApiTable.version <> WL_BRIDGE_VERSION then Exit;
  if (WLHostApiTable.request_window_resize = nil) or
     (WLHostApiTable.request_window_decor = nil) or
     (WLHostApiTable.request_window_move = nil) or
     (WLHostApiTable.take_event = nil) then Exit;

  WLHostTakeEventPtr := TWLHostTakeEventProc(WLHostApiTable.take_event);
  WLSystemSetHostTakeEvent(@WLHostTakeEvent);

  WLHostWindowResize :=
    TWLHostWindowResizeProc(WLHostApiTable.request_window_resize);
  WLHostWindowDecor :=
    TWLHostWindowDecorProc(WLHostApiTable.request_window_decor);
  { Optional: a missing metrics slot only disables screen-absolute
    positioning, which then falls back to form-local coordinates. }
  WLHostWindowMetrics :=
    TWLHostWindowMetricsProc(WLHostApiTable.get_window_metrics);
  WLHostWindowMove :=
    TWLHostWindowMoveProc(WLHostApiTable.request_window_move);
  { Sandbox / clipboard slots are optional: an older host leaves them nil
    and the corresponding helpers degrade to no-ops. }
  WLHostGetUserDir :=
    TWLHostGetUserDirProc(WLHostApiTable.get_user_dir);
  WLHostClipboardSetText :=
    TWLHostClipboardSetTextProc(WLHostApiTable.clipboard_set_text);
  WLHostClipboardGetText :=
    TWLHostClipboardGetTextProc(WLHostApiTable.clipboard_get_text);
  { Optional standalone export (not in the versioned host table): a host
    library without it only disables the OHOS printing backend. }
  WLHostPrintSubmitPtr :=
    TWLHostPrintSubmitProc(dlsym(LibHandle, 'wlhost_print_submit'));
  WLHostDndStagePtr :=
    TWLHostDndStageProc(dlsym(LibHandle, 'wlhost_dnd_stage'));
  { Picker / file I/O slots are optional: a host without them leaves the
    helpers as no-ops and TOHOSFileStream refuses to open. }
  WLHostShowFilePicker :=
    TWLHostShowFilePickerProc(WLHostApiTable.show_file_picker);
  WLHostFileIo := TWLHostFileIoProc(WLHostApiTable.file_io);
  { DnD slots are optional: an older host leaves them nil. }
  WLHostDragStart :=
    TWLHostDragStartProc(WLHostApiTable.drag_start);
  WLHostSetDndEnabled :=
    TWLHostSetDndEnabledProc(WLHostApiTable.set_dnd_enabled);
  { Optional complex-text shim, linked into libwlhost.  A host without it
    leaves the pointers nil and complex text falls back to the normal font
    path. }
  if (WLHostApiTable.lclfont_measure <> nil) and
     (WLHostApiTable.lclfont_render <> nil) and
     (WLHostApiTable.lclfont_free <> nil) then
    WLInstallLclFontShim(WLHostApiTable.lclfont_measure,
      WLHostApiTable.lclfont_render,
      WLHostApiTable.lclfont_free,
      WLHostApiTable.lclfont_layout_create,
      WLHostApiTable.lclfont_layout_destroy,
      WLHostApiTable.lclfont_layout_metrics,
      WLHostApiTable.lclfont_layout_clusters,
      WLHostApiTable.lclfont_layout_lines,
      WLHostApiTable.lclfont_layout_hittest,
      WLHostApiTable.lclfont_layout_render);
  WLBridgeConnected := True;
  Result := True;
end;

procedure OHOSBridgeRequestWindowResize(ASurfaceId, AWidth, AHeight: LongInt);
begin
  if Assigned(WLHostWindowResize) then
    WLHostWindowResize(ASurfaceId, AWidth, AHeight);
end;

procedure OHOSBridgeRequestWindowDecor(ASurfaceId, ACSD: LongInt);
begin
  if Assigned(WLHostWindowDecor) then
    WLHostWindowDecor(ASurfaceId, ACSD);
end;

procedure OHOSBridgeRequestWindowMove(ASurfaceId, ALeft, ATop: LongInt);
begin
  if Assigned(WLHostWindowMove) then
    WLHostWindowMove(ASurfaceId, ALeft, ATop);
end;

function OHOSBridgeGetWindowMetrics(ASurfaceId: LongInt;
  out AMetrics: TWlWindowMetrics): Boolean;
begin
  FillChar(AMetrics, SizeOf(AMetrics), 0);
  Result := False;
  if not Assigned(WLHostWindowMetrics) then Exit;
  if WLHostWindowMetrics(ASurfaceId, @AMetrics) = 0 then Exit;
  Result := AMetrics.valid <> 0;
end;

{ Host-returned strings are allocated with C strdup; free them with libc
  free, never with FPC's FreeMem (different allocator). }
procedure libc_free(P: Pointer); cdecl; external 'c' name 'free';

function OHOSBridgeGetUserDir(ADirType: LongInt): string;
var
  P: PChar;
begin
  Result := '';
  if not Assigned(WLHostGetUserDir) then Exit;
  P := WLHostGetUserDir(ADirType);
  if P = nil then Exit;
  try
    Result := string(P);
  finally
    libc_free(P);
  end;
end;

function OHOSBridgeClipboardSetText(const AText: string): Boolean;
begin
  Result := False;
  if not Assigned(WLHostClipboardSetText) then Exit;
  if AText = '' then
    Result := WLHostClipboardSetText(PChar(#0)) = 0
  else
    Result := WLHostClipboardSetText(PChar(AText)) = 0;
end;

function OHOSBridgeClipboardGetText: string;
var
  P: PChar;
begin
  Result := '';
  if not Assigned(WLHostClipboardGetText) then Exit;
  P := WLHostClipboardGetText();
  if P = nil then Exit;
  try
    Result := string(P);
  finally
    libc_free(P);
  end;
end;

function OHOSBridgePrintSubmit(const AJson: string): LongInt;
begin
  if not Assigned(WLHostPrintSubmitPtr) then Exit(-100);
  if AJson = '' then Exit(-1);
  Result := WLHostPrintSubmitPtr(PChar(AJson));
end;

function OHOSBridgePrintAvailable: Boolean;
begin
  Result := Assigned(WLHostPrintSubmitPtr);
end;

procedure OHOSBridgeSetFilePickerResultHandler(AHandler: TWLFilePickerResultHandler);
begin
  WLFilePickerResultHandler := AHandler;
end;

procedure OHOSBridgeSetFileIoResultHandler(AHandler: TWLFileIoResultHandler);
begin
  WLFileIoResultHandler := AHandler;
end;

function OHOSBridgeShowFilePicker(AReqId, APickerType: LongInt;
  const AOptsJson: string): Boolean;
begin
  Result := False;
  if not Assigned(WLHostShowFilePicker) then Exit;
  if AOptsJson = '' then
    WLHostShowFilePicker(AReqId, APickerType, PChar('{}'))
  else
    WLHostShowFilePicker(AReqId, APickerType, PChar(AOptsJson));
  Result := True;
end;

function OHOSBridgeFilePickerAvailable: Boolean;
begin
  Result := Assigned(WLHostShowFilePicker);
end;

function OHOSBridgeFileIo(AReqId, AOp, AArg: LongInt; AOffset, ALength: Int64;
  const AUri: string; AData: Pointer; ADataLen: LongInt): Boolean;
begin
  Result := False;
  if not Assigned(WLHostFileIo) then Exit;
  if AUri = '' then
    WLHostFileIo(AReqId, AOp, AArg, AOffset, ALength, PChar(#0),
      AData, ADataLen)
  else
    WLHostFileIo(AReqId, AOp, AArg, AOffset, ALength, PChar(AUri),
      AData, ADataLen);
  Result := True;
end;

function OHOSBridgeFileIoAvailable: Boolean;
begin
  Result := Assigned(WLHostFileIo);
end;

function OHOSBridgeDragSourceAvailable: Boolean;
begin
  Result := Assigned(WLHostDragStart);
end;

function OHOSBridgeDragTargetAvailable: Boolean;
begin
  Result := Assigned(WLHostSetDndEnabled);
end;

function OHOSBridgeStartDrag(ASurfaceId: LongWord;
  const ADataJson, AExtraJson: string): Int64;
begin
  Result := 0;
  if (ASurfaceId = 0) or not Assigned(WLHostDragStart) then Exit;
  if (Length(ADataJson) = 0) or
     (Length(ADataJson) > OHOSDragMaxStartJsonBytes) then Exit;
  if Length(AExtraJson) = 0 then Exit;
  Result := WLHostDragStart(PChar(ADataJson), PChar(AExtraJson));
end;

procedure OHOSBridgeSetDndEnabled(ASurfaceId: LongWord; AEnabled: Boolean);
begin
  if (ASurfaceId = 0) or not Assigned(WLHostSetDndEnabled) then Exit;
  WLHostSetDndEnabled(ASurfaceId, Ord(AEnabled));
end;

function OHOSBridgeDndStageAvailable: Boolean;
begin
  Result := Assigned(WLHostDndStagePtr);
end;

function OHOSBridgeDndStage(AReqId: LongInt; const AUri,
  ADestJson: string): string;
var
  P: PChar;
begin
  Result := '';
  if (AReqId <= 0) or (AUri = '') or (ADestJson = '') or
     not Assigned(WLHostDndStagePtr) then Exit;
  P := WLHostDndStagePtr(AReqId, PChar(AUri), PChar(ADestJson));
  if P = nil then Exit;
  try
    Result := string(AnsiString(P));
  finally
    libc_free(P);
  end;
end;

initialization
  { The ABI tables and metrics record are C-ABI records.  A mismatch means
    the .so and the Pascal library were built from different revisions of
    the bridge; fail loudly instead of letting lcl_bridge_init write past
    the record or reading metrics with the wrong layout. }
  if SizeOf(TWLHostApi) <> 208 then
    raise Exception.CreateFmt('TWLHostApi size %d <> 208',
                              [SizeOf(TWLHostApi)]);
  if SizeOf(TWLClientApi) <> 64 then
    raise Exception.CreateFmt('TWLClientApi size %d <> 64',
                              [SizeOf(TWLClientApi)]);
  if SizeOf(TWlWindowMetrics) <> 68 then
    raise Exception.CreateFmt('TWlWindowMetrics size %d <> 68',
                              [SizeOf(TWlWindowMetrics)]);

end.
