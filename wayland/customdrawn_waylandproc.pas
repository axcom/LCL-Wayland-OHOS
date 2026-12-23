{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }
unit customdrawn_waylandproc;

{ Helper unit for the LCL CustomDrawn Wayland host: defines per-window
  state and a few utilities. Mirrors customdrawn_x11proc. }

{$mode objfpc}{$H+}

{$I customdrawndefines.inc}

{$if not defined(LINUX) and not defined(OHOS)}
  {$error customdrawn_waylandproc targets Linux/OHOS: it uses Linux-compatible timerfd syscalls and the kernel itimerspec ABI.}
{$endif}

{ Pin C alignment for TWLTimerSpec below -- the layout has to match the
  Linux kernel's struct itimerspec exactly because we hand it to
  timerfd_settime via Do_SysCall. }
{$packrecords c}

interface

uses
  Types, Classes, SysUtils, ctypes,
  BaseUnix, Unix,
  {$ifdef LINUX}Linux,{$endif}
  Syscall,
  fpimage, fpcanvas,
  IntfGraphics, lazcanvas,
  GraphType, Controls, LCLMessageGlue, WSControls, LCLType, LCLProc,
  customdrawnproc,
  waylandwire, waylandcore, xdgshell, xdgdecoration
  {$ifdef OHOS}, lcl_ohos_bridge{$endif};

const
  { wl_seat capabilities bitmask. }
  WL_SEAT_CAPABILITY_POINTER  = 1;
  WL_SEAT_CAPABILITY_KEYBOARD = 2;
  WL_SEAT_CAPABILITY_TOUCH    = 4;

  { Linux evdev pointer button codes (linux/input-event-codes.h). }
  BTN_LEFT   = $110;
  BTN_RIGHT  = $111;
  BTN_MIDDLE = $112;

  { wl_pointer button state. }
  WL_POINTER_BUTTON_RELEASED = 0;
  WL_POINTER_BUTTON_PRESSED  = 1;

  { Client-side decoration height in surface pixels. Wayland compositors
    without zxdg_decoration_manager_v1 (notably GNOME/mutter) expect the
    client to draw its own title bar and window buttons. }
  WL_CSD_HEIGHT = 32;

  { Width of the transparent shadow ring drawn around a decorated toplevel.
    A Wayland client can only paint inside its own surface, so the ring would
    be part of the surface and xdg_surface.set_window_geometry tells the
    compositor which sub-rectangle is the real window (see WLPaintForm).

    On OHOS the native surface is composited as opaque: alpha in the ring
    shows as a black frame instead of a shadow. The ring width is therefore
    0 and the soft halo comes from the OHOS window manager. The border is
    drawn on the outermost content pixels, inside the window geometry, so
    set_window_geometry has no margin to compensate for. }
  WL_CSD_SHADOW_LT = 0;
  WL_CSD_SHADOW_RB = 0;
  WL_CSD_POPUP_SHADOW_LT = 0;
  WL_CSD_POPUP_SHADOW_RB = 0;

  { Ring darkness: alpha of the pixel touching the window edge, fading to
    (almost) nothing at the outer edge. }
  WL_SHADOW_ALPHA_WINDOW = 104;
  WL_SHADOW_ALPHA_POPUP  = 60;

  { wl_keyboard key state. }
  WL_KEYBOARD_KEY_RELEASED = 0;
  WL_KEYBOARD_KEY_PRESSED  = 1;

  { wl_pointer.axis. }
  WL_POINTER_AXIS_VERTICAL_SCROLL   = 0;
  WL_POINTER_AXIS_HORIZONTAL_SCROLL = 1;

  { timerfd_create / timerfd_settime flag constants. The syscall
    numbers themselves are CPU-gated below; FPC's RTL declares them
    for some CPUs and not others, so we declare locally for every CPU
    we build on so the call site stays uniform. }
  TFD_CLOEXEC                  = $80000;

{ timerfd syscall numbers: taken directly from FPC's RTL.

  This unit already 'uses' BaseUnix/Linux/Syscall, which expose
  syscall_nr_timerfd_create and syscall_nr_timerfd_settime on every
  supported Linux CPU (own syscall tables such as x86_64/arm/mips*
  define them; asm-generic CPUs aarch64/riscv64/loongarch64 get them
  via sysnr-gen.inc). Verified on all available cross targets, so no
  per-CPU magic numbers are required. }

type
  TWLTimerSpec = record
    it_interval_sec:  clong;
    it_interval_nsec: clong;
    it_value_sec:     clong;
    it_value_nsec:    clong;
  end;

function WLTimerfdCreate(ClockId, Flags: cint): cint;
function WLTimerfdSettime(Fd, Flags: cint;
  const NewSpec: TWLTimerSpec; OldSpec: Pointer): cint;

type

  { Screen geometry of one OHOS window, in physical pixels (see
    lcl_ohos_bridge.TWlWindowMetrics for the field semantics and
    entry/src/main/cpp/lcl_bridge.h for the C side).  On OHOS this is the
    bridge's record; non-OHOS targets see the same flat layout so the
    widgetset call sites compile unchanged without pulling in the bridge. }
  {$ifdef OHOS}
  TWlWindowMetrics = lcl_ohos_bridge.TWlWindowMetrics;
  PWlWindowMetrics = lcl_ohos_bridge.PWlWindowMetrics;
  {$else}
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
  {$endif}

{ Host services facade.

  The functions below are the platform-neutral host entry points used by the
  Wayland widgetset.  On OHOS builds they forward to lcl_ohos_bridge, which
  owns the versioned reverse bridge to libwlhost.so (the same handshake fpGUI
  uses with fp_bridge_init): the client passes a table of callbacks the host
  may invoke and receives a table of host functions it may call.  Both tables
  start with a version field so a stale .so cannot be paired with a newer
  host; see docs/OHOS_Sandbox_Clipboard_Tray_Picker_DnD_Plan.md.

  On Linux and other non-OHOS targets the same declarations compile to
  no-ops / fallbacks: no libwlhost.so, lcl_ohos_system or libnative_drawing
  dependency is pulled in and the widgetset keeps using its native Wayland
  paths. }

{ Opens libwlhost.so and performs the versioned table handshake.  Call once
  before Application.Initialize; idempotent.  Returns False when the host
  library or entry point is missing or the ABI does not match, in which
  case host window services stay no-ops.  Non-OHOS builds always return
  False. }
function WLBridgeConnect: Boolean;

procedure WLRequestHostWindowResize(ASurfaceId, AWidth, AHeight: LongInt);
procedure WLRequestHostWindowDecor(ASurfaceId, ACSD: LongInt);
procedure WLRequestHostWindowMove(ASurfaceId, ALeft, ATop: LongInt);

{ Reads the host-cached screen geometry of the window that owns ASurfaceId.
  Returns False when the bridge is down or the host has not reported yet
  (and always on non-OHOS builds); callers then keep the old form-local
  behaviour. }
function WLGetWindowMetrics(ASurfaceId: LongInt;
  out AMetrics: TWlWindowMetrics): Boolean;

{ Work area in screen pixels from the primary window's metrics.  Falls
  back to the Wayland output size when the host is not ready. }
function WLGetWorkArea(out ARect: TRect): Boolean;

{ Sandbox directory query.  ADirType follows the host convention:
  0 files, 1 cache, 2 temp, 3 resource, 4 database, 5 preferences,
  6 bundleCode, 7 distributed, 8 cloud, 10..16 public user dirs,
  101 sandbox Downloads, 102 sandbox Documents.  Returns '' when the
  bridge is down, the directory is unavailable or the target is not OHOS. }
function WLGetUserDir(ADirType: LongInt): string;

{ System clipboard text.  Set returns True when the host accepted the
  text; Get returns '' when the clipboard has no text or is unreadable
  (and always on non-OHOS builds, where the native Wayland clipboard path
  is used instead). }
function WLClipboardSetText(const AText: string): Boolean;
function WLClipboardGetText: string;

type

  { TWaylandWindowInfo
    One per CustomDrawn form. Owns the Wayland surface, xdg_surface,
    xdg_toplevel and the wl_shm pool/buffer used to push pixels. }

  TWaylandWindowInfo = class(TCDForm)
  public
    Surface:        TWaylandSurface;
    XdgSurf:        TXdgSurface;
    Toplevel:       TXdgToplevel;       { non-nil iff this WI is a toplevel; mutually exclusive with Popup }
    Decoration:     TXdgToplevelDecorationV1; { server-side decoration request, may be nil }
    DecorHeight:    LongInt;            { CSD title bar height; 0 for popups / bsNone }
    { Shadow ring width currently in use, in surface pixels. 0 means the
      surface is exactly the window (popups, bsNone forms, maximized
      toplevels). Every surface coordinate handed to the rest of the code --
      pointer positions, resize edges, popup anchors -- is window-relative,
      so this value is what converts between the two spaces. }
    ShadowMargin:   LongInt;
    { Right/bottom half of the shadow ring. The ring is asymmetric (light
      from the top-left), so the surface is Width + ShadowMargin +
      ShadowMarginRB wide and the window sits at (ShadowMargin, ShadowMargin). }
    ShadowMarginRB: LongInt;
    { Composed surface including the shadow ring: the client image is
      blitted into it at (ShadowMargin, ShadowMargin). Cached because the
      ring only changes when the surface size changes, while the blit
      happens on every paint. }
    OuterImage:     TLazIntfImage;
    OuterImageW:    LongInt;
    OuterImageH:    LongInt;
    { Last input region pushed to the compositor, so an unchanged one is
      not rebuilt on every frame (each update costs create_region +
      add + set_input_region + destroy_region). }
    InputRegionSet: Boolean;
    InputRegionM:   LongInt;
    InputRegionW:   LongInt;
    InputRegionH:   LongInt;
    MenuHeight:     LongInt;            { height of the self-drawn main menu strip; 0 when the form has no menu }
    MenuRects:      array of TRect;     { per top-level menu item hit rects, in surface coordinates }
    HoverMenuIndex: Integer;            { top-level menu entry under the pointer, -1 for none }
    Maximized:      Boolean;
    { Last xdg_toplevel min/max size pushed (window geometry units, without
      the shadow ring; 0 = resizable). The compositor turns a non-zero
      min==max into an OHOS fixed-size subwindow, so this is how LCL's
      BorderStyle reaches the host window system. }
    LastFixedW:     LongInt;
    LastFixedH:     LongInt;
    { True while WLHandleToplevelConfigure applies a compositor-chosen
      size to the LCL form.  SetBounds must not bounce that size back to
      OHOS as a new resize request. }
    ApplyingConfigure: Boolean;
    { Last size (surface units, including CSD/menu) sent to or received
      from OHOS.  Used to deduplicate SetBounds calls that come from LCL
      layout rather than from an explicit user resize. }
    LastHostW:      LongInt;
    LastHostH:      LongInt;
    { The size requested before the compositor has registered the toplevel.
      The host resize call is deferred to the first xdg_toplevel.configure,
      when the wl_surface id can be mapped to the toplevel id. }
    PreferredW:     LongInt;
    PreferredH:     LongInt;
    HostSizeSent:   Boolean;
    { Position requested by LCL before the toplevel could be mapped, and
      the last position we actually sent to the host.  The pending request
      is flushed from WLHandleToplevelConfigure once the surface id can be
      resolved by the host. }
    LastMoveLeft:   LongInt;
    LastMoveTop:    LongInt;
    PendingMoveLeft: LongInt;
    PendingMoveTop: LongInt;
    HasPendingMove: Boolean;
    { True while a host-reported position is being applied back to the LCL
      form; SetBounds must not bounce it to the host again. }
    ApplyingHostPosition: Boolean;
    { Ignore stale host positions for a short interval after an explicit
      LCL move request; the OHOS windowRect change arrives asynchronously. }
    IgnoreHostPosUntil: QWord;
    MinBtnRect:     TRect;
    MaxBtnRect:     TRect;
    CloseBtnRect:   TRect;
    Popup:          TXdgPopup;          { non-nil iff this WI is an xdg_popup }
    Title:          String;             { last title set through the widgetset; Wayland cannot query it back }
    PopupPending:   Boolean;            { popup-class form whose role assignment is deferred to DoShowHide }
    ParentWI:       TWaylandWindowInfo; { popup's anchor parent, retained for grab + position math }
    { Main-menu drop-down: its anchor is one of the owner form's
      self-drawn menu-strip entries. The menu tracker switches between
      these on hover, so a press on the strip must keep the entry that the
      preceding motion already activated. }
    PopupIsMenu:    Boolean;
    PopupMenuIndex: Integer;            { top-level entry, or -1 }
    { Opened by LCL's top-level menu tracker during a pointer-move
      callback: the press that follows the move belongs to the same
      gesture and must not dismiss it as an outside click. }
    PopupFromHover: Boolean;
    { Popup-form position for which the xdg_popup/OHOS subwindow was built.
      A visible library popup reused at a new position (menu-bar hover
      switch) must be torn down and recreated; SetBounds alone cannot move
      an already-mapped xdg_popup. }
    PopupLeft:      LongInt;
    PopupTop:       LongInt;
    { Screen position chosen by the compositor for this popup
      (parent content origin + xdg_popup.configure X/Y).  Nested menus
      prefer it when the parent was flipped/slid or host metrics are not
      available yet. }
    PopupScreenLeft: LongInt;
    PopupScreenTop:  LongInt;
    PopupScreenValid: Boolean;
    PopupRecreating: Boolean;
    Pool:           TWaylandShmPool;
    { Two shm buffers carved out of one pool. A single buffer gets written
      while the compositor may still be displaying its previous contents,
      which tears the window as soon as two frames follow each other
      quickly -- typing does exactly that, and the symptom is text that
      appears to flicker between the old and the new frame. Paints
      therefore alternate between two slots. }
    PoolBuffers:    array[0..1] of TWaylandBuffer;
    PoolData:       Pointer;            { base of the whole mapping }
    PoolSlotSize:   PtrInt;             { bytes per slot }
    PoolSize:       PtrInt;             { total mapping size }
    PoolWidth:      LongInt;
    PoolHeight:     LongInt;
    PoolStride:     LongInt;
    { One slot drawn in place when the surface has no shadow ring
      (OHOS: ShadowMargin=0).  The client area is then a view over the
      slot instead of a separate buffer. }
    PoolDirect:     Boolean;
    PoolSlot:       Integer;            { slot used by the most recent paint }
    PoolFree:       array[0..1] of Boolean; { slot released by the compositor }
    { External view into the current slot's client area (direct path).
      nil while the legacy compose path owns WI.Image.  Used to know when
      the view has to be rebuilt after a pool/size change. }
    ImageData:      Pointer;
    { Previous composed frame, kept so the next paint can damage only the
      region that really changed. The LCL invalidates the entire window for
      a caret blink; damaging the whole surface twice a second makes the
      compositor re-composite everything and reads as a flash. }
    PrevFrame:      PByte;
    PrevFrameSize:  PtrInt;
    { Persistent form background: the full-surface background/paint is only
      repeated when the form colour or client size changes.  Small control
      invalidations then only repaint/blit the affected controls. }
    LastBgColor:    LongInt;
    LastBgW:        LongInt;
    LastBgH:        LongInt;
    LastBgValid:    Boolean;
    { Consecutive paints that had to be dropped because both buffers were
      still held by the compositor. }
    PoolSkipCount:  Integer;
    { Presentation pacing. Without a wl_surface.frame request the client may
      commit several frames inside one compositor refresh, and the surface
      visibly alternates between them. FramePending is set while a request is
      in flight; FrameCb is the callback object to release once it fires. }
    FrameCb:        TWaylandCallback;
    FramePending:   Boolean;
    FrameTick:      QWord;
    HasConfigure:   Boolean;
    PendingDraw:    Boolean;
    { A compositor configure changed the client size.  The next paint must
      not wait for the previous wl_surface.frame callback: that callback
      belongs to the old size and can add up to 200 ms before the frame the
      host is waiting for is committed. }
    ResizePending:  Boolean;
    { A graphic control (TTyProgressBar, label, ...) or a container that
      hosts one was invalidated. RenderForm's DrawBg=False fast path sets
      CDSkipContainers, which skips both containers and graphic controls;
      those pixels would keep the previous frame even though the animation
      state advanced. Force one full form paint for this invalidation. }
    NeedsFullPaint: Boolean;
    ShouldClose:    Boolean;
    LastConfigSerial: LongWord;
    { wl_buffer.release: the compositor is done reading this buffer, so it
      may be written again. }
    procedure WLPoolBufferReleased(Buffer: TWaylandBuffer);
  end;

  { Per-timer record. Backed by a Linux timerfd; the host's poll loop
    treats each one as another fd and fires Func when it becomes
    readable. }
  TWLTimerCallback = procedure of object;

  TWLTimer = class
  public
    Fd:        cint;
    IntervalMs: LongInt;
    Func:      TWLTimerCallback;
    constructor Create(AFd: cint; AIntervalMs: LongInt; AFunc: TWLTimerCallback);
    destructor Destroy; override;
  end;

implementation

procedure TWaylandWindowInfo.WLPoolBufferReleased(Buffer: TWaylandBuffer);
var
  i: Integer;
begin
  for i := Low(PoolBuffers) to High(PoolBuffers) do
    if PoolBuffers[i] = Buffer then
    begin
      PoolFree[i] := True;
      if WaylandTrace then
        Trace('  buffer', Format('slot %d released', [i]));
    end;
end;

function WLTimerfdCreate(ClockId, Flags: cint): cint;
begin
  Result := cint(do_syscall(syscall_nr_timerfd_create,
                            TSysParam(ClockId), TSysParam(Flags)));
end;

function WLTimerfdSettime(Fd, Flags: cint;
  const NewSpec: TWLTimerSpec; OldSpec: Pointer): cint;
begin
  Result := cint(do_syscall(syscall_nr_timerfd_settime,
                            TSysParam(Fd), TSysParam(Flags),
                            TSysParam(@NewSpec), TSysParam(OldSpec)));
end;

constructor TWLTimer.Create(AFd: cint; AIntervalMs: LongInt;
  AFunc: TWLTimerCallback);
begin
  inherited Create;
  Fd := AFd;
  IntervalMs := AIntervalMs;
  Func := AFunc;
end;

destructor TWLTimer.Destroy;
begin
  if Fd >= 0 then FpClose(Fd);
  inherited Destroy;
end;

{ Host services facade.  OHOS forwards to the versioned libwlhost bridge;
  all other targets compile the no-op / fallback bodies below. }

function WLBridgeConnect: Boolean;
begin
  {$ifdef OHOS}
  Result := OHOSBridgeConnect;
  {$else}
  Result := False;
  {$endif}
end;

procedure WLRequestHostWindowResize(ASurfaceId, AWidth, AHeight: LongInt);
begin
  {$ifdef OHOS}
  OHOSBridgeRequestWindowResize(ASurfaceId, AWidth, AHeight);
  {$else}
  { No OHOS host on this target: the compositor owns toplevel sizing. }
  {$endif}
end;

procedure WLRequestHostWindowDecor(ASurfaceId, ACSD: LongInt);
begin
  {$ifdef OHOS}
  OHOSBridgeRequestWindowDecor(ASurfaceId, ACSD);
  {$else}
  { No OHOS host on this target: the client draws its own CSD. }
  {$endif}
end;

procedure WLRequestHostWindowMove(ASurfaceId, ALeft, ATop: LongInt);
begin
  {$ifdef OHOS}
  OHOSBridgeRequestWindowMove(ASurfaceId, ALeft, ATop);
  {$else}
  { No OHOS host on this target: Wayland clients cannot position toplevels. }
  {$endif}
end;

function WLGetWindowMetrics(ASurfaceId: LongInt;
  out AMetrics: TWlWindowMetrics): Boolean;
begin
  {$ifdef OHOS}
  Result := OHOSBridgeGetWindowMetrics(ASurfaceId, AMetrics);
  {$else}
  FillChar(AMetrics, SizeOf(AMetrics), 0);
  Result := False;
  {$endif}
end;

function WLGetWorkArea(out ARect: TRect): Boolean;
var
  M: TWlWindowMetrics;
begin
  Result := False;
  ARect := Rect(0, 0, 1024, 1024);
  { Surface id 0 asks the host for the primary window, which is enough
    for a device-global work area. }
  if not WLGetWindowMetrics(0, M) then Exit;
  if (M.work_width <= 0) or (M.work_height <= 0) then Exit;
  ARect := Rect(M.work_left, M.work_top,
                M.work_left + M.work_width,
                M.work_top + M.work_height);
  Result := True;
end;

function WLGetUserDir(ADirType: LongInt): string;
begin
  {$ifdef OHOS}
  Result := OHOSBridgeGetUserDir(ADirType);
  {$else}
  Result := '';
  {$endif}
end;

function WLClipboardSetText(const AText: string): Boolean;
begin
  {$ifdef OHOS}
  Result := OHOSBridgeClipboardSetText(AText);
  {$else}
  Result := False;
  {$endif}
end;

function WLClipboardGetText: string;
begin
  {$ifdef OHOS}
  Result := OHOSBridgeClipboardGetText;
  {$else}
  Result := '';
  {$endif}
end;

end.
