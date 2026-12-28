{%MainUnit customdrawnint.pas}
{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }

{ All TCDWidgetSet methods specific to the Wayland backend.

  Modelled on the Cocoa backend (smallest existing host). The Wayland
  protocol grunt-work lives in waylandwire / waylandcore / xdgshell. }

{ TCDWidgetSet }

procedure TCDWidgetSet.WLHandleGlobal(Name: LongWord;
  const Iface: AnsiString; Version: LongWord);
var
  V: LongWord;
begin
  if Iface = 'wl_compositor' then
  begin
    if Version > 4 then V := 4 else V := Version;
    FWlCompositor := TWaylandCompositor(
      FWlRegistry.BindRaw(Name, Iface, V, TWaylandCompositor));
  end
  else if Iface = 'wl_shm' then
  begin
    FWlShm := TWaylandShm(
      FWlRegistry.BindRaw(Name, Iface, 1, TWaylandShm));
  end
  else if (Iface = 'xdg_wm_base') or (Iface = 'zxdg_shell_v6') then
  begin
    { zxdg_shell_v6 (unstable v6) and stable xdg_wm_base have an
      identical wire layout -- same request/event opcodes in the same
      order (verified against xdg-shell-unstable-v6.xml and
      xdg-shell.xml). Only the global interface name differs. Older
      compositors such as weston 5.0 advertise only zxdg_shell_v6, so
      bind it into the same TXdgWmBase wrapper. The objects created
      from it (get_xdg_surface / get_toplevel / create_positioner)
      also share opcodes, so the rest of the widgetset is unchanged.
      Cap the version at 3 for v6 (its highest), 5 for stable. }
    if Iface = 'zxdg_shell_v6' then
    begin
      if Version > 3 then V := 3 else V := Version;
    end
    else
    begin
      if Version > 5 then V := 5 else V := Version;
    end;
    FXdgWmBase := TXdgWmBase(
      FWlRegistry.BindRaw(Name, Iface, V, TXdgWmBase));
    FXdgWmBase.OnPing := @WLHandlePing;
  end
  else if Iface = 'zxdg_decoration_manager_v1' then
  begin
    { Ask the compositor for server-side decorations (title bar and
      minimize / maximize / close buttons). GNOME/mutter advertises
      this global; compositors that do not simply leave the flag nil. }
    FXdgDecorationMgr := TXdgDecorationManagerV1(
      FWlRegistry.BindRaw(Name, Iface, 1, TXdgDecorationManagerV1));
  end
  else if Iface = 'xdg_activation_v1' then
  begin
    FXdgActivation := TXdgActivationV1(
      FWlRegistry.BindRaw(Name, Iface, 1, TXdgActivationV1));
  end
  else if Iface = 'wl_seat' then
  begin
    { v1 is enough for non-frame'd pointer + key + modifiers events.
      v5+ adds frame/axis_source/etc. that we currently ignore. }
    FWlSeat := TWaylandSeat(
      FWlRegistry.BindRaw(Name, Iface, 1, TWaylandSeat));
    FWlSeat.OnCapabilities := @WLHandleSeatCaps;
  end
  else if Iface = 'wp_cursor_shape_manager_v1' then
  begin
    FWpCursorShapeMgr := TWpCursorShapeManagerV1(
      FWlRegistry.BindRaw(Name, Iface, 1, TWpCursorShapeManagerV1));
  end
  else if Iface = 'wl_data_device_manager' then
  begin
    { v3 has set_actions / dnd_drop_performed / dnd_finished / action,
      a destroy request, and source_actions / action on offers. v1 is
      enough for selection (clipboard); we cap at 3 to take whatever
      the compositor offers up to that. }
    if Version > 3 then V := 3 else V := Version;
    FWlDataDeviceManager := TWlDataDeviceManager(
      FWlRegistry.BindRaw(Name, Iface, V, TWlDataDeviceManager));
  end
  else if Iface = 'wl_output' then
  begin
    { Bind v2 minimum so we get the scale event (HiDPI). v3 adds release;
      v4 adds name / description (informational). The compositor can
      advertise more than one wl_output (one per monitor); each shows up
      as its own global so this branch fires per monitor. }
    if Version > 4 then V := 4
    else if Version < 2 then V := Version  { older compositors -- no scale }
    else V := Version;
    if FWlOutputs = nil then FWlOutputs := TFPList.Create;
    FWlOutputs.Add(FWlRegistry.BindRaw(Name, Iface, V, TWaylandOutput));
  end
  else if Iface = 'zwp_text_input_manager_v3' then
  begin
    { Wayland IME path used by ibus / fcitx5 + KDE / sway / hyprland.
      GNOME (mutter) does NOT advertise this -- their IME goes through
      a separate GTK bridge protocol, so on GNOME-Wayland this branch
      never fires and FZwpTextInputMgr stays nil. v1 is the only
      version of v3. }
    FZwpTextInputMgr := TZwpTextInputManagerV3(
      FWlRegistry.BindRaw(Name, Iface, 1, TZwpTextInputManagerV3));
  end;
end;

procedure TCDWidgetSet.WLHandlePing(Serial: LongWord);
begin
  if Assigned(FXdgWmBase) then
    FXdgWmBase.Pong(Serial);
end;

procedure TCDWidgetSet.WLHandleSeatCaps(Sender: TWaylandSeat; Caps: LongWord);
begin
  if ((Caps and WL_SEAT_CAPABILITY_POINTER) <> 0)
     and (FWlPointer = nil) then
  begin
    FWlPointer := Sender.GetPointer;
    FWlPointer.OnEnter  := @WLHandlePointerEnter;
    FWlPointer.OnLeave  := @WLHandlePointerLeave;
    FWlPointer.OnMotion := @WLHandlePointerMotion;
    FWlPointer.OnButton := @WLHandlePointerButton;
    FWlPointer.OnAxis   := @WLHandlePointerAxis;
    if (FWpCursorShapeMgr <> nil) and (FWpCursorShapeDev = nil) then
      FWpCursorShapeDev := FWpCursorShapeMgr.GetPointer(FWlPointer);
  end;
  if ((Caps and WL_SEAT_CAPABILITY_KEYBOARD) <> 0)
     and (FWlKeyboard = nil) then
  begin
    FWlKeyboard := Sender.GetKeyboard;
    FWlKeyboard.OnKeymap    := @WLHandleKeymap;
    FWlKeyboard.OnEnter     := @WLHandleKeyboardEnter;
    FWlKeyboard.OnLeave     := @WLHandleKeyboardLeave;
    FWlKeyboard.OnKey       := @WLHandleKey;
    FWlKeyboard.OnModifiers := @WLHandleKeyMods;
  end;
end;

function TCDWidgetSet.WLFindWindowBySurface(Surface: TWaylandSurface): TWaylandWindowInfo;
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  Result := nil;
  if (FWlWindowList = nil) or (Surface = nil) then Exit;
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.Surface = Surface) then Exit(WI);
  end;
end;
{ ------------------------------------------------------------------
  Input handling. Mouse + keyboard both arrive on a single wl_seat
  bound at registry-time. We never reach LCL with raw scancodes --
  we translate evdev codes to VK_* and (for printable keys) a
  hardcoded US-QWERTY layout. FIXME: a real implementation should
  mmap the wl_keyboard.keymap fd and feed it to xkbcommon for
  correct character translation under non-US layouts.
  ------------------------------------------------------------------ }

function TCDWidgetSet.WLCurrentShiftState: TShiftState;
begin
  Result := FWlMouseButtons;
  if FWlShiftHeld then Include(Result, ssShift);
  if FWlCtrlHeld  then Include(Result, ssCtrl);
  if FWlAltHeld   then Include(Result, ssAlt);
end;

{ Width of the grab band along each window edge. The surface has no visible
  border (the CSD is just a title strip), so this band is invisible; it only
  decides where a press turns into a resize grab. }
const
  WLResizeBorder = 5;

{ Surface size of a toplevel. PoolWidth/PoolHeight are the dimensions of the
  last committed buffer, i.e. exactly the coordinate space the pointer
  events arrive in; the LCL form size is only a fallback for the very first
  press, before anything has been painted. }
{ Size of the *window* part of a toplevel surface: PoolWidth/PoolHeight
  describe the whole surface, which for a decorated window includes the
  shadow ring. Every coordinate the input code works with is window-local,
  so the ring is subtracted here. }
procedure WLSurfaceSize(WI: TWaylandWindowInfo; out W, H: LongInt);
begin
  W := WI.PoolWidth;
  H := WI.PoolHeight;
  if (W <= 0) and (WI.LCLForm <> nil) then
    W := WI.LCLForm.Width + WI.ShadowMargin + WI.ShadowMarginRB;
  if (H <= 0) and (WI.LCLForm <> nil) then
    H := WI.LCLForm.Height + WI.DecorHeight + WI.MenuHeight
      + WI.ShadowMargin + WI.ShadowMarginRB;
  Dec(W, WI.ShadowMargin + WI.ShadowMarginRB);
  Dec(H, WI.ShadowMargin + WI.ShadowMarginRB);
end;

function TCDWidgetSet.WLResizeEdgesAt(WI: TWaylandWindowInfo;
  X, Y: LongInt): LongWord;
var
  W, H, Border: LongInt;
  OnLeft, OnRight, OnTop, OnBottom: Boolean;
begin
  Result := XDG_TOPLEVEL_RESIZE_EDGE_NONE;
  { Only a toplevel can be resized; popups are positioned by the compositor
    from their anchor rect and have no user-grabbable edge. }
  if (WI = nil) or (WI.Toplevel = nil) then Exit;
  WLSurfaceSize(WI, W, H);
  if (W <= 0) or (H <= 0) then Exit;
  if (X < 0) or (X >= W) or (Y < 0) or (Y >= H) then Exit;
  Border := MulDiv(WLResizeBorder, Screen.PixelsPerInch, 96);
  OnLeft   := X < Border;
  OnRight  := X >= W - Border;
  OnTop    := Y < Border;
  OnBottom := Y >= H - Border;
  if OnTop and OnLeft then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_TOP_LEFT
  else if OnTop and OnRight then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_TOP_RIGHT
  else if OnBottom and OnLeft then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_LEFT
  else if OnBottom and OnRight then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT
  else if OnTop then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_TOP
  else if OnBottom then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM
  else if OnLeft then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_LEFT
  else if OnRight then
    Result := XDG_TOPLEVEL_RESIZE_EDGE_RIGHT;
end;

function WLCursorShapeForEdges(Edges: LongWord): LongWord;
begin
  case Edges of
    XDG_TOPLEVEL_RESIZE_EDGE_TOP:          Result := WP_CURSOR_SHAPE_N_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM:       Result := WP_CURSOR_SHAPE_S_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_LEFT:         Result := WP_CURSOR_SHAPE_W_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_RIGHT:        Result := WP_CURSOR_SHAPE_E_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_TOP_LEFT:     Result := WP_CURSOR_SHAPE_NW_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_TOP_RIGHT:    Result := WP_CURSOR_SHAPE_NE_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_LEFT:  Result := WP_CURSOR_SHAPE_SW_RESIZE;
    XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT: Result := WP_CURSOR_SHAPE_SE_RESIZE;
  else
    Result := WP_CURSOR_SHAPE_DEFAULT;
  end;
end;

const
  WL_CURSOR_HANDLE_MAGIC = $574C4100; { 'WLA' tag + shape in low byte }

function WLCursorShapeForLCLCursor(ACursor: SmallInt): LongWord;
begin
  case ACursor of
    crDefault, crArrow, crUpArrow, crDrag, crMultiDrag:
      Result := WP_CURSOR_SHAPE_DEFAULT;
    crCross:       Result := WP_CURSOR_SHAPE_CROSSHAIR;
    crIBeam:       Result := WP_CURSOR_SHAPE_TEXT;
    crSizeAll:     Result := WP_CURSOR_SHAPE_ALL_SCROLL;
    crSizeNESW:    Result := WP_CURSOR_SHAPE_NESW_RESIZE;
    crSizeNS:      Result := WP_CURSOR_SHAPE_NS_RESIZE;
    crSizeNWSE:    Result := WP_CURSOR_SHAPE_NWSE_RESIZE;
    crSizeWE:      Result := WP_CURSOR_SHAPE_EW_RESIZE;
    crSizeNW:      Result := WP_CURSOR_SHAPE_NW_RESIZE;
    crSizeN:       Result := WP_CURSOR_SHAPE_N_RESIZE;
    crSizeNE:      Result := WP_CURSOR_SHAPE_NE_RESIZE;
    crSizeW:       Result := WP_CURSOR_SHAPE_W_RESIZE;
    crSizeE:       Result := WP_CURSOR_SHAPE_E_RESIZE;
    crSizeSW:      Result := WP_CURSOR_SHAPE_SW_RESIZE;
    crSizeS:       Result := WP_CURSOR_SHAPE_S_RESIZE;
    crSizeSE:      Result := WP_CURSOR_SHAPE_SE_RESIZE;
    crHourGlass, crSQLWait:
                   Result := WP_CURSOR_SHAPE_WAIT;
    crNoDrop:      Result := WP_CURSOR_SHAPE_NO_DROP;
    crHSplit:      Result := WP_CURSOR_SHAPE_COL_RESIZE;
    crVSplit:      Result := WP_CURSOR_SHAPE_ROW_RESIZE;
    crNo:          Result := WP_CURSOR_SHAPE_NOT_ALLOWED;
    crAppStart:    Result := WP_CURSOR_SHAPE_PROGRESS;
    crHelp:        Result := WP_CURSOR_SHAPE_HELP;
    crHandPoint:   Result := WP_CURSOR_SHAPE_POINTER;
    crNone:        Result := 0; { wp_cursor_shape_v1 has no hidden shape }
  else
    Result := WP_CURSOR_SHAPE_DEFAULT;
  end;
end;

function WLMakeCursorHandle(Shape: LongWord): HCURSOR;
begin
  Result := HCURSOR(PtrUInt(WL_CURSOR_HANDLE_MAGIC) or PtrUInt(Shape and $FF));
end;

function WLCursorShapeFromHandle(ACursor: HCURSOR): LongWord;
var
  H: PtrUInt;
begin
  H := PtrUInt(ACursor);
  if (H and $FFFFFF00) = PtrUInt(WL_CURSOR_HANDLE_MAGIC) then
    Result := LongWord(H and $FF)
  else
    Result := 0;
end;

function TCDWidgetSet.CreateStandardCursor(ACursor: SmallInt): hCursor;
begin
  if (ACursor < crLow) or (ACursor > crHigh) then
    Exit(0);
  Result := WLMakeCursorHandle(WLCursorShapeForLCLCursor(ACursor));
end;

function TCDWidgetSet.DestroyCursor(Handle: HCURSOR): Boolean;
begin
  if (PtrUInt(Handle) and $FFFFFF00) = PtrUInt(WL_CURSOR_HANDLE_MAGIC) then
    Result := True
  else
    Result := inherited DestroyCursor(Handle);
end;

function TCDWidgetSet.SetCursor(ACursor: HCURSOR): HCURSOR;
var
  Shape: LongWord;
begin
  Result := 0;
  Shape := WLCursorShapeFromHandle(ACursor);
  if Shape <= WP_CURSOR_SHAPE_DEFAULT then
    FWlWantShape := 0
  else
    FWlWantShape := Shape;
  WLApplyCursorShape(FWlLastInputSerial);
end;

procedure TCDWidgetSet.WLSetCursorShape(Serial, Shape: LongWord);
begin
  if (FWpCursorShapeDev = nil) or (Shape = FWlCursorShape) then Exit;
  { wp_cursor_shape requires a serial from an enter event of this seat.
    Before the first one arrives there is nothing valid to send. }
  if Serial = 0 then Exit;
  FWpCursorShapeDev.SetShape(Serial, Shape);
  FWlCursorShape := Shape;
end;

procedure TCDWidgetSet.WLApplyCursorShape(Serial: LongWord);
var
  Shape: LongWord;
begin
  if (FWpCursorShapeDev = nil) or (Serial = 0) or (FWlPointerFocus = nil) then Exit;
  if (FWlEdgeShape <> 0) and (FWlEdgeShape <> WP_CURSOR_SHAPE_DEFAULT) then
    Shape := FWlEdgeShape
  else if (FWlWantShape <> 0) and (FWlWantShape <> WP_CURSOR_SHAPE_DEFAULT) then
    Shape := FWlWantShape
  else
    Shape := WP_CURSOR_SHAPE_DEFAULT;
  WLSetCursorShape(Serial, Shape);
end;

procedure TCDWidgetSet.WLHandlePointerEnter(Sender: TWaylandPointer;
  Serial: LongWord; Surface: TWaylandSurface; X, Y: LongInt);
var
  Edges, Shape: LongWord;
begin
  if WaylandTrace then Trace(' input',
    Format('pointer enter surface=%p at (%d,%d)', [Pointer(Surface), X, Y]));
  { Wayland requires the client to set the cursor on every pointer enter
    event; without it the cursor shape stays at whatever the previous
    surface owner left it on (manifests as wrong/sticky cursor inside
    our window). Use wp_cursor_shape_v1 if the compositor offers it
    (server provides a themed cursor) -- nothing to fall back to without
    a wl_shm cursor bitmap, and we don't ship one.
    The enter serial doubles as the serial every later set_shape call
    needs, so keep it: without a stored serial the cursor could not
    switch to a resize arrow while moving along an edge, before any
    button press happened. }
  if Serial <> 0 then
    FWlLastInputSerial := Serial;
  FWlPointerFocus := WLFindWindowBySurface(Surface);
  { Surface coordinates are relative to the whole buffer, which starts at
    the shadow ring. Everything below this line (resize edges, CSD hit
    tests, LCL mouse messages) works window-relative. }
  if FWlPointerFocus <> nil then
  begin
    Dec(X, FWlPointerFocus.ShadowMargin);
    Dec(Y, FWlPointerFocus.ShadowMargin);
  end;
  FWlPointerX := X;
  FWlPointerY := Y;
  { Entering straight onto an edge (a corner, typically) should already
    show the resize arrow instead of the default cursor.  The CSD title and
    menu strips are not LCL controls, so no control cursor applies there.
    In the client area the mouse-move callback below refines the shape from
    the control under the pointer. }
  Edges := WLResizeEdgesAt(FWlPointerFocus, X, Y);
  FWlEdgeShape := WLCursorShapeForEdges(Edges);
  if (FWlPointerFocus <> nil) and
     (Y < FWlPointerFocus.DecorHeight + FWlPointerFocus.MenuHeight) then
    FWlWantShape := 0;
  if (FWlEdgeShape <> 0) and (FWlEdgeShape <> WP_CURSOR_SHAPE_DEFAULT) then
    Shape := FWlEdgeShape
  else if (FWlWantShape <> 0) and (FWlWantShape <> WP_CURSOR_SHAPE_DEFAULT) then
    Shape := FWlWantShape
  else
    Shape := WP_CURSOR_SHAPE_DEFAULT;
  if FWpCursorShapeDev <> nil then
    FWpCursorShapeDev.SetShape(Serial, Shape);
  FWlCursorShape := Shape;
  { Only the LCL client area receives mouse messages.  The self-drawn CSD
    title strip and main-menu strip are not part of the LCL client
    rectangle, so skip both and remove their combined height from Y. }
  if (FWlPointerFocus <> nil) and
     (Y >= FWlPointerFocus.DecorHeight + FWlPointerFocus.MenuHeight) then
    CallbackMouseMove(FWlPointerFocus, X,
      Y - FWlPointerFocus.DecorHeight - FWlPointerFocus.MenuHeight,
      WLCurrentShiftState);
end;

procedure TCDWidgetSet.WLHandlePointerLeave(Sender: TWaylandPointer;
  Serial: LongWord; Surface: TWaylandSurface);
begin
  FWlPointerFocus := nil;
  FWlEdgeShape := 0;
  { No more button events will arrive until the pointer re-enters; keeping
    the button down or the capture handle would leave the next drag armed
    with a stale ssLeft / CaptureControl. }
  FWlMouseButtons := [];
  FWlCapture := 0;
end;

procedure TCDWidgetSet.WLHandlePointerMotion(Sender: TWaylandPointer;
  TimeMs: LongWord; X, Y: LongInt);
var
  WI: TWaylandWindowInfo;
  i, NewHover: Integer;
begin
  FWlPointerX := X;
  FWlPointerY := Y;
  WI := FWlPointerFocus;
  if WI = nil then Exit;
  if WI.InputDisabled then Exit;
  { Buffer coordinates -> window coordinates (drop the shadow ring). }
  Dec(X, WI.ShadowMargin);
  Dec(Y, WI.ShadowMargin);
  FWlPointerX := X;
  FWlPointerY := Y;

  { Edge bands get the matching resize arrow instead of whatever the
    control under the pointer asked for; the CSD title and menu strips are
    not LCL controls and use the default cursor. }
  FWlEdgeShape := WLCursorShapeForEdges(WLResizeEdgesAt(WI, X, Y));
  if Y < WI.DecorHeight + WI.MenuHeight then
    FWlWantShape := 0;
  if (FWlEdgeShape <> 0) and (FWlEdgeShape <> WP_CURSOR_SHAPE_DEFAULT) then
    WLApplyCursorShape(FWlLastInputSerial);

  { Self-drawn menu bar: track which top-level entry the pointer is over so
    the strip can highlight it. Only the owner form is redrawn when the
    entry actually changes, so ordinary motion costs nothing. }
  if (WI.MenuHeight > 0) and (Y >= WI.DecorHeight)
     and (Y < WI.DecorHeight + WI.MenuHeight) then
  begin
    NewHover := -1;
    for i := 0 to High(WI.MenuRects) do
      if PtInRect(WI.MenuRects[i], Point(X, Y)) then
      begin
        NewHover := i;
        Break;
      end;
  end
  else
    NewHover := -1;
  if NewHover <> WI.HoverMenuIndex then
  begin
    WI.HoverMenuIndex := NewHover;
    WI.PendingDraw := True;
  end;

  { The LCL client area starts below both the CSD title strip and the
    self-drawn menu strip.  Mouse-down/up and wheel already remove both;
    motion must use the same mapping or every hover/drag coordinate is
    MenuHeight pixels too high. }
  if Y >= WI.DecorHeight + WI.MenuHeight then
  begin
    FWlInPointerMove := True;
    try
      CallbackMouseMove(WI, X,
        Y - WI.DecorHeight - WI.MenuHeight, WLCurrentShiftState);
    finally
      FWlInPointerMove := False;
    end;
  end;
  { WMMouseMove -> UpdateMouseCursor -> SetTempCursor -> TCDWSWinControl.SetCursor
    has updated FWlWantShape when a control is under the pointer; make sure
    the effective shape (edge override or requested shape) is on the wire. }
  WLApplyCursorShape(FWlLastInputSerial);
end;

{ Pop up the drop-down of one top-level main-menu entry. The popup is a
  throw-away TPopupMenu whose entries clone the original items' captions
  and handlers, because TCDWSPopupMenu.Popup only knows how to render a
  TPopupMenu. The previous popup is freed on the next invocation -- it
  must outlive the click that selects an entry. }
var
  FWLPendingMenuPopup: TPopupMenu = nil;

procedure WLShowMainMenuItem(WI: TWaylandWindowInfo; SX, SY: LongInt);
var
  i, Idx: Integer;
  Item, Clone: TMenuItem;
  PM: TPopupMenu;
begin
  if (WI = nil) or (WI.LCLForm = nil) or (WI.LCLForm.Menu = nil) then Exit;
  Idx := -1;
  for i := 0 to High(WI.MenuRects) do
    if PtInRect(WI.MenuRects[i], Point(SX, SY)) then
    begin
      Idx := i;
      Break;
    end;
  if (Idx < 0) or (Idx >= WI.LCLForm.Menu.Items.Count) then Exit;
  Item := WI.LCLForm.Menu.Items[Idx];
  if Item.Count = 0 then
  begin
    Item.Click;
    Exit;
  end;

  if FWLPendingMenuPopup <> nil then
  begin
    FWLPendingMenuPopup.Free;
    FWLPendingMenuPopup := nil;
  end;

  PM := TPopupMenu.Create(nil);
  for i := 0 to Item.Count - 1 do
  begin
    Clone := TMenuItem.Create(PM);
    Clone.Caption := Item.Items[i].Caption;
    Clone.Enabled := Item.Items[i].Enabled;
    Clone.OnClick := Item.Items[i].OnClick;
    PM.Items.Add(Clone);
  end;
  FWLPendingMenuPopup := PM;
  { Anchor the drop-down on the clicked menu entry: its left edge and its
    bottom edge, widened to the entry. Wayland coordinates are the parent
    surface's, which is what the menu strip is drawn in. }
  CDWidgetset.FWlNextPopupAnchor := Bounds(WI.MenuRects[Idx].Left,
    WI.DecorHeight + WI.MenuHeight,
    WI.MenuRects[Idx].Right - WI.MenuRects[Idx].Left, 1);
  CDWidgetset.FWlHasNextPopupAnchor := True;
  PM.PopUp(WI.MenuRects[Idx].Left, 0);
end;

function TCDWidgetSet.StartWindowMove(AForm: TCustomForm): Boolean;
var
  WI: TWaylandWindowInfo;
begin
  Result := False;
  if AForm = nil then Exit;
  WI := WLFindFormWindowInfo(AForm);
  if (WI = nil) or (WI.Toplevel = nil) then Exit;
  if (FWlSeat = nil) or (FWlLastPressSerial = 0) then Exit;

  { xdg_toplevel.move requires the serial of the button press that started
    the drag.  WLHandlePointerButton stores it before dispatching the LCL
    mouse-down, so TyControls' synchronous Perform() still sees it. }
  WI.Toplevel.Move(FWlSeat, FWlLastPressSerial);

  { The host drag takes over from here; drop LCL's capture so it does not
    fight the manual OHOS window move. }
  FWlCapture := 0;
  Result := True;
end;

procedure TCDWidgetSet.WLHandlePointerButton(Sender: TWaylandPointer;
  Serial, TimeMs, Button, State: LongWord);
var
  WI, PopWI: TWaylandWindowInfo;
  Btn: TMouseButton;
  Known: Boolean;
  i, PressedMenuIdx: Integer;
  Edges: LongWord;
begin
  { Stash the serial so wl_data_device.set_selection (clipboard
    ownership) can use it -- the compositor requires the serial of a
    recent input event from this seat. Track the press serial
    separately for xdg_popup.grab, which only accepts a press-flavoured
    serial as a valid grab trigger. }
  FWlLastInputSerial := Serial;
  if State = WL_POINTER_BUTTON_PRESSED then
    FWlLastPressSerial := Serial;
  if WaylandTrace then Trace(' input',
    Format('pointer button=$%x state=%d at (%d,%d) focus=%p',
      [Button, State, FWlPointerX, FWlPointerY, Pointer(FWlPointerFocus)]));
  { Mirror the button state before any of the early exits below: a drag can
    end on the title bar / menu strip / a popup, and leaving ssLeft set would
    make the next mouse move look like a held-button drag. MouseDown carries
    the pressed button (Win32 MK_LBUTTON semantics); MouseUp clears it. }
  if State = WL_POINTER_BUTTON_PRESSED then
  begin
    case Button of
      BTN_LEFT:   Include(FWlMouseButtons, ssLeft);
      BTN_RIGHT:  Include(FWlMouseButtons, ssRight);
      BTN_MIDDLE: Include(FWlMouseButtons, ssMiddle);
    end;
  end
  else if State = WL_POINTER_BUTTON_RELEASED then
  begin
    case Button of
      BTN_LEFT:   Exclude(FWlMouseButtons, ssLeft);
      BTN_RIGHT:  Exclude(FWlMouseButtons, ssRight);
      BTN_MIDDLE: Exclude(FWlMouseButtons, ssMiddle);
    end;
  end;
  WI := FWlPointerFocus;
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  { Screen.DisableForms (ShowModal) sets InputDisabled on every other
    form. The CSD title bar and menu strip are handled below, before the
    LCL mouse callbacks that check the same flag, so gate them here too:
    a modal window must also make the owner's title bar / buttons inert. }
  if WI.InputDisabled then Exit;
  Known := True;
  case Button of
    BTN_LEFT:   Btn := mbLeft;
    BTN_RIGHT:  Btn := mbRight;
    BTN_MIDDLE: Btn := mbMiddle;
  else
    Known := False;  { FIXME: side/extra/forward/back buttons not mapped. }
  end;
  if not Known then Exit;

  { wlroots' xdg_popup grab does NOT auto-dismiss on within-app
    outside-clicks: when the focus moves to a same-client parent
    surface, xdg_pointer_grab_button delivers the button event
    normally and keeps the grab active (see wlroots
    types/xdg_shell/wlr_xdg_popup.c -- xdg_pointer_grab_enter
    routes same-client surface focus through wlr_seat_pointer_enter,
    and xdg_pointer_grab_button only ends the grab when send_button
    returns 0, which only happens after focus has been cleared for
    a cross-client surface). The compositor only sends popup_done
    for cross-client outside-clicks. We dismiss any active popup on
    every press whose target surface isn't the popup itself, matching
    the GTK / Qt convention of client-side outside-click handling.
    Iterate backwards because Hide -> ShowHide -> WLTeardownPopup
    flips state during the loop. }
  if State = WL_POINTER_BUTTON_PRESSED then
  begin
    PressedMenuIdx := WLMenuIndexAt(WI, FWlPointerX, FWlPointerY);
    for i := FWlWindowList.Count - 1 downto 0 do
    begin
      PopWI := TWaylandWindowInfo(FWlWindowList[i]);
      if (PopWI = nil) or (PopWI = WI) then Continue;
      if (PopWI.Popup <> nil) and (PopWI.LCLForm <> nil) then
      begin
        { A press on the owner's menu strip belongs to the top-level menu
          tracker: the motion that preceded the press may already have
          switched the open drop-down to the pressed entry. Tearing that
          popup down here would destroy the menu the same click just
          activated, and its configure is still in flight. Only popups for
          a different entry (or outside the strip) are dismissed. }
        if PopWI.PopupFromHover and (PopWI.ParentWI = WI) then
          Continue;
        if (PressedMenuIdx >= 0) and PopWI.PopupIsMenu
           and (PopWI.ParentWI = WI)
           and (PopWI.PopupMenuIndex = PressedMenuIdx) then
          Continue;
        PopWI.LCLForm.Hide;
      end;
    end;
  end;

  { Interactive resize. Mutter advertises no zxdg_decoration_manager_v1, so
    the server draws no frame: there is nothing to grab but our own border
    band, and until this was wired a press on the window edge did nothing at
    all -- the window could only be resized via the maximize button.
    xdg_toplevel.resize hands the drag to the compositor, which then drives
    the size through xdg_toplevel.configure, the same path maximize already
    uses. Checked before the title strip so the top edge / corners win over
    drag-to-move. }
  if (Button = BTN_LEFT) and (State = WL_POINTER_BUTTON_PRESSED)
     and (WI.Toplevel <> nil) then
  begin
    Edges := WLResizeEdgesAt(WI, FWlPointerX, FWlPointerY);
    if Edges <> XDG_TOPLEVEL_RESIZE_EDGE_NONE then
    begin
      if WaylandTrace then
        Trace(' input', Format('resize start edges=%d at (%d,%d) surface=%dx%d',
          [Edges, FWlPointerX, FWlPointerY, WI.PoolWidth, WI.PoolHeight]));
      if FWlSeat <> nil then
        WI.Toplevel.Resize(FWlSeat, Serial, Edges);
      Exit;
    end;
  end;

  { Client-side decoration strip: buttons and drag-to-move are handled
    here instead of being forwarded to LCL child controls. }
  if (WI.DecorHeight > 0) and (FWlPointerY < WI.DecorHeight) then
  begin
    if (Button = BTN_LEFT) and (State = WL_POINTER_BUTTON_PRESSED) then
    begin
      if PtInRect(WI.CloseBtnRect, Point(FWlPointerX, FWlPointerY)) then
      begin
        WI.ShouldClose := True;
        if WI.LCLForm <> nil then LCLSendCloseQueryMsg(WI.LCLForm);
      end
      else if PtInRect(WI.MaxBtnRect, Point(FWlPointerX, FWlPointerY)) then
      begin
        if WI.Toplevel <> nil then
        begin
          WI.Maximized := not WI.Maximized;
          if WI.Maximized then WI.Toplevel.SetMaximized
          else WI.Toplevel.UnsetMaximized;
          WI.PendingDraw := True;
        end;
      end
      else if PtInRect(WI.MinBtnRect, Point(FWlPointerX, FWlPointerY)) then
      begin
        if WI.Toplevel <> nil then WI.Toplevel.SetMinimized;
      end
      else if (WI.Toplevel <> nil) and (FWlSeat <> nil) then
        WI.Toplevel.Move(FWlSeat, Serial);
    end;
    Exit;
  end;

  { Self-drawn main menu strip: open the clicked entry's drop-down and
    keep the event away from the LCL controls, which know nothing about
    this strip (their coordinates start below it). Opening on RELEASE (not
    press) is deliberate: the drop-down is a new xdg_popup that appears
    under the pointer, and a compositor without a popup grab would deliver
    the matching release to the freshly mapped menu -- selecting its first
    item immediately. Consuming the release here means the menu is open
    and waiting for the next click. }
  if (WI.MenuHeight > 0) and (FWlPointerY >= WI.DecorHeight)
     and (FWlPointerY < WI.DecorHeight + WI.MenuHeight) then
  begin
    if (Button = BTN_LEFT) and (State = WL_POINTER_BUTTON_RELEASED) then
    begin
      { The menu tracker may have switched to this entry on the preceding
        motion (Alt+accelerator path); the popup is already up and must not
        be duplicated. }
      if not WLOpenMenuPopupFor(WI,
        WLMenuIndexAt(WI, FWlPointerX, FWlPointerY)) then
        WLShowMainMenuItem(WI, FWlPointerX, FWlPointerY);
    end;
    Exit;
  end;

  if State = WL_POINTER_BUTTON_PRESSED then
    CallbackMouseDown(WI, FWlPointerX,
      FWlPointerY - WI.DecorHeight - WI.MenuHeight, Btn, WLCurrentShiftState)
  else
    CallbackMouseUp(WI, FWlPointerX,
      FWlPointerY - WI.DecorHeight - WI.MenuHeight, Btn, WLCurrentShiftState);
end;

procedure TCDWidgetSet.WLHandlePointerAxis(Sender: TWaylandPointer;
  TimeMs, Axis: LongWord; Value: TWlFixed);
var
  WI: TWaylandWindowInfo;
  Delta: SmallInt;
  Target: TWinControl;
begin
  WI := FWlPointerFocus;
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  if WI.InputDisabled then Exit;
  if Axis <> WL_POINTER_AXIS_VERTICAL_SCROLL then Exit;  { TODO: horizontal wheel / touchpad scroll }
  { Wayland axis value is wl_fixed in surface units (roughly pixel rows
    scrolled). Wayland convention: positive = scroll down; LCL/Win
    convention: positive = scroll up; hence the negation. We treat
    each axis event as one notch -- LCL's WHEEL_DELTA convention. }
  if Value > 0 then Delta := -120
  else if Value < 0 then Delta := 120
  else Exit;
  { Route to the control under the cursor (same pattern CallbackMouseDown
    uses). Sending to the form leaves wheel bubbling to LCL's default
    "scroll the focused control" path, which doesn't do the right
    thing if the cursor is over a non-focused listbox. }
  if FWlPointerY < WI.DecorHeight + WI.MenuHeight then Exit;
  Target := FindControlWhichReceivedEvent(WI.LCLForm, WI.Children,
                                          FWlPointerX,
                                          FWlPointerY - WI.DecorHeight - WI.MenuHeight);
  if Target = nil then Target := WI.LCLForm;
  LCLSendMouseWheelMsg(Target, FWlPointerX,
                       FWlPointerY - WI.DecorHeight - WI.MenuHeight, Delta,
                       WLCurrentShiftState);
end;

procedure TCDWidgetSet.WLHandleKeymap(Sender: TWaylandKeyboard;
  Format: LongWord; Fd: cint; Size: LongWord);
begin
  { FIXME: We close the fd without using the keymap. A real
    implementation would mmap it (Format=1 means xkb_v1) and feed
    the bytes to xkbcommon for layout-correct character translation
    and modifier state. For now we use a hardcoded US-QWERTY map. }
  if Fd >= 0 then FpClose(Fd);
end;

procedure TCDWidgetSet.WLHandleKeyboardEnter(Sender: TWaylandKeyboard;
  Serial: LongWord; Surface: TWaylandSurface);
begin
  FWlKeyboardFocus := WLFindWindowBySurface(Surface);
  if WaylandTrace then Trace(' input',
    Format('keyboard ENTER surface=%p focus=%p',
      [Pointer(Surface), Pointer(FWlKeyboardFocus)]));
end;

procedure TCDWidgetSet.WLHandleKeyboardLeave(Sender: TWaylandKeyboard;
  Serial: LongWord; Surface: TWaylandSurface);
begin
  FWlKeyboardFocus := nil;
  { Drop any held modifier state so we don't leak into the next focus. }
  FWlShiftHeld := False;
  FWlCtrlHeld  := False;
  FWlAltHeld   := False;
end;

{ Linux evdev keycode -> Windows VK_*. Covers the common keys for a
  US-QWERTY layout. FIXME: not exhaustive; numpad, media keys, and
  most non-US keys are missing. }
function WLEvdevToVK(Code: LongWord): Word;
begin
  case Code of
    1:   Result := VK_ESCAPE;
    2..10: Result := VK_1 + (Code - 2);                  { 1..9 }
    11:  Result := VK_0;
    12:  Result := VK_OEM_MINUS;
    13:  Result := VK_OEM_PLUS;
    14:  Result := VK_BACK;
    15:  Result := VK_TAB;
    16:  Result := VK_Q;  17: Result := VK_W;  18: Result := VK_E;
    19:  Result := VK_R;  20: Result := VK_T;  21: Result := VK_Y;
    22:  Result := VK_U;  23: Result := VK_I;  24: Result := VK_O;
    25:  Result := VK_P;
    26:  Result := VK_OEM_4;   { [ }
    27:  Result := VK_OEM_6;   { ] }
    28:  Result := VK_RETURN;
    29:  Result := VK_LCONTROL;
    30:  Result := VK_A;  31: Result := VK_S;  32: Result := VK_D;
    33:  Result := VK_F;  34: Result := VK_G;  35: Result := VK_H;
    36:  Result := VK_J;  37: Result := VK_K;  38: Result := VK_L;
    39:  Result := VK_OEM_1;   { ; }
    40:  Result := VK_OEM_7;   { ' }
    41:  Result := VK_OEM_3;   { ` }
    42:  Result := VK_LSHIFT;
    43:  Result := VK_OEM_5;   { \ }
    44:  Result := VK_Z;  45: Result := VK_X;  46: Result := VK_C;
    47:  Result := VK_V;  48: Result := VK_B;  49: Result := VK_N;
    50:  Result := VK_M;
    51:  Result := VK_OEM_COMMA;
    52:  Result := VK_OEM_PERIOD;
    53:  Result := VK_OEM_2;   { / }
    54:  Result := VK_RSHIFT;
    56:  Result := VK_LMENU;   { Left Alt }
    57:  Result := VK_SPACE;
    58:  Result := VK_CAPITAL;
    59..68: Result := VK_F1 + (Code - 59);   { F1..F10 }
    87:  Result := VK_F11;
    88:  Result := VK_F12;
    97:  Result := VK_RCONTROL;
    100: Result := VK_RMENU;   { Right Alt }
    102: Result := VK_HOME;
    103: Result := VK_UP;
    104: Result := VK_PRIOR;   { PageUp }
    105: Result := VK_LEFT;
    106: Result := VK_RIGHT;
    107: Result := VK_END;
    108: Result := VK_DOWN;
    109: Result := VK_NEXT;    { PageDown }
    110: Result := VK_INSERT;
    111: Result := VK_DELETE;
    125: Result := VK_LWIN;
    126: Result := VK_RWIN;
  else
    Result := 0;
  end;
end;

{ Convert evdev keycode to a printable ASCII character given current
  modifiers. US-QWERTY hardcoded. Returns 0 for non-printable keys.
  FIXME: ignores capslock; non-US layouts need keymap support. }
function WLEvdevToChar(Code: LongWord; Shifted: Boolean): Char;
const
  Lower: array[0..127] of Char = (
    {0..15}    #0, #27, '1','2','3','4','5','6','7','8','9','0','-','=', #8, #9,
    {16..31}   'q','w','e','r','t','y','u','i','o','p','[',']', #13, #0, 'a','s',
    {32..47}   'd','f','g','h','j','k','l',';',#39, '`', #0, '\','z','x','c','v',
    {48..63}   'b','n','m',',','.','/', #0, '*', #0,' ', #0, #0, #0, #0, #0, #0,
    {64..79}   #0, #0, #0, #0, #0, #0, #0, '7','8','9','-','4','5','6','+','1',
    {80..95}   '2','3','0','.', #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0,
    {96..111}  #13, #0, '/', #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0,
    {112..127} #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0
  );
  Upper: array[0..127] of Char = (
    {0..15}    #0, #27, '!','@','#','$','%','^','&','*','(',')','_','+', #8, #9,
    {16..31}   'Q','W','E','R','T','Y','U','I','O','P','{','}', #13, #0, 'A','S',
    {32..47}   'D','F','G','H','J','K','L',':','"','~', #0, '|','Z','X','C','V',
    {48..63}   'B','N','M','<','>','?', #0, '*', #0,' ', #0, #0, #0, #0, #0, #0,
    {64..79}   #0, #0, #0, #0, #0, #0, #0, '7','8','9','-','4','5','6','+','1',
    {80..95}   '2','3','0','.', #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0,
    {96..111}  #13, #0, '/', #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0,
    {112..127} #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0, #0
  );
begin
  if Code > 127 then Exit(#0);
  if Shifted then Result := Upper[Code]
  else            Result := Lower[Code];
end;

procedure TCDWidgetSet.WLHandleKey(Sender: TWaylandKeyboard;
  Serial, TimeMs, Key, State: LongWord);
var
  WI: TWaylandWindowInfo;
  VK: Word;
  Ch: Char;
  FocusBefore: TWinControl;
begin
  { Stash the serial; see comment in WLHandlePointerButton. }
  FWlLastInputSerial := Serial;
  if WaylandTrace then Trace(' input',
    Format('keyboard key evdev=%d state=%d focus=%p',
      [Key, State, Pointer(FWlKeyboardFocus)]));
  WI := FWlKeyboardFocus;
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  if WI.InputDisabled then Exit;

  VK := WLEvdevToVK(Key);
  if VK = 0 then Exit;

  if State = WL_KEYBOARD_KEY_PRESSED then
  begin
    FocusBefore := nil;
    if WI.LCLForm.HandleAllocated then
      FocusBefore := TCDForm(WI.LCLForm.Handle).GetFocusedControl();
    CallbackKeyDown(WI, VK);
    { KeyDown may end in-place editing (LCL TTreeView.EndEditing sets the
      editor Parent := nil and moves focus), close a dialog or destroy the
      window.  Do not synthesize the character event for a target that is
      gone or no longer focused: previously Enter delivered #13 to the
      detached tree editor and crashed in IntfUTF8KeyPress. }
    if (FWlKeyboardFocus <> WI) or (WI.LCLForm = nil) or
       (not WI.LCLForm.HandleAllocated) then Exit;
    { Our hardcoded US-QWERTY keymap is modifier-agnostic: it returns
      the printable letter even with Ctrl/Alt held, which would land
      'c' / 'v' / 'x' in the edit on a clipboard chord. Skip the
      char delivery when Ctrl or Alt is held -- the chord still
      reaches OnKeyDown via CallbackKeyDown above. }
    if not (FWlCtrlHeld or FWlAltHeld) then
    begin
      Ch := WLEvdevToChar(Key, FWlShiftHeld);
      if (Ch <> #0) and (FocusBefore <> nil) and
         (TCDForm(WI.LCLForm.Handle).GetFocusedControl() = FocusBefore) and
         (not (csDestroying in FocusBefore.ComponentState)) and
         ((FocusBefore = WI.LCLForm) or
          (GetParentForm(FocusBefore) = WI.LCLForm)) then
        CallbackKeyChar(WI, 0, Ch);
    end
    else if FWlAltHeld and not FWlCtrlHeld then
    begin
      { Alt+printable must become LM_SYSCHAR, not LM_CHAR: that is the
        message LCL turns into the form-level DialogChar broadcast, which
        is how Alt+F opens the File menu (and Alt+mnemonic activates a
        button/checkbox).  It must not insert the character into an edit,
        so CallbackSysChar deliberately skips IntfUTF8KeyPress. }
      Ch := WLEvdevToChar(Key, FWlShiftHeld);
      if Ch <> #0 then
      begin
        CallbackSysChar(WI, Ch);
        { The physical Alt release is not guaranteed to reach the client
          once the menu/popup owns focus.  The mnemonic has been consumed;
          drop the mirror so GetKeyState(VK_MENU) stops painting
          underlines.  A later Alt-modified key re-arms it via
          WLHandleKeyMods. }
        FWlAltHeld := False;
      end;
    end;
  end
  else
  begin
    { If the popup/IME does deliver the raw release, use it; when focus
      eats it, the mnemonic/popup-local clears above still cover the menu
      underlines. }
    if VK = VK_MENU then FWlAltHeld := False;
    CallbackKeyUp(WI, VK);
  end;
end;

procedure TCDWidgetSet.WLHandleKeyMods(Sender: TWaylandKeyboard;
  Serial, ModsDepressed, ModsLatched, ModsLocked, Group: LongWord);
const
  { Standard XKB modifier-mask bit positions: Shift / Lock / Control /
    Mod1..Mod5 are the X11 modifier indices that XKB inherits and
    Wayland forwards verbatim in wl_keyboard.modifiers. }
  XKB_MOD_SHIFT = 1 shl 0;
  XKB_MOD_LOCK  = 1 shl 1;     { caps lock (X11 'Lock' index) }
  XKB_MOD_CTRL  = 1 shl 2;
  { Mod1..Mod5 are virtual indices the keymap re-binds; the names
    below are the bindings used by typical desktop keymaps (US, GB, DE, FR,
    dvorak, ...), but a custom xkb_compatibility section
    could put Num Lock on any of Mod2..Mod5 in principle. }
  XKB_MOD_MOD1  = 1 shl 3;     { almost always Alt }
  XKB_MOD_MOD2  = 1 shl 4;     { almost always Num Lock }
var
  Active: LongWord;
begin
  { Active modifiers = depressed (held physically) | latched (one-shot
    that fires on the next key, e.g. sticky-keys). Locked is the
    sticky toggle state (caps lock / num lock) and lives separately
    so it doesn't appear as ssShift / ssAlt during typing. }
  Active := ModsDepressed or ModsLatched;
  FWlShiftHeld  := (Active and XKB_MOD_SHIFT) <> 0;
  FWlCtrlHeld   := (Active and XKB_MOD_CTRL)  <> 0;
  FWlAltHeld    := (Active and XKB_MOD_MOD1)  <> 0;
  FWlCapsLocked := (ModsLocked and XKB_MOD_LOCK) <> 0;
  FWlNumLocked  := (ModsLocked and XKB_MOD_MOD2) <> 0;
end;

{ ------------------------------------------------------------------
  zwp_text_input_v3 (IME / kanji / virtual keyboard / speech-to-text)

  Enter / leave bracket the surface that has text-input focus. The
  preedit / commit / delete events are double-buffered per the spec
  and applied atomically on the next done, in this order:
    1. clear old preedit
    2. delete_surrounding_text(before, after)
    3. insert commit_string at cursor
    4. (caller re-sends set_surrounding_text)
    5. set new preedit at cursor
    6. place cursor inside preedit
  ------------------------------------------------------------------ }

{ Helper: resolve the LCL TCDEdit (the injected drawer-rendered edit)
  living behind an LCL TCustomEdit's handle. Returns nil if the LCL
  control has no handle yet, or if the handle's CDControl isn't a
  TCDEdit (TCDIntfEdit / TCDIntfSpinEdit / TCDIntfComboBox all derive
  from TCDEdit so the cast is safe for any of those). }
function CDIntfEditFromLCL(LCLEdit: TWinControl): TCDEdit;
var
  WSCtrl: TCDWinControl;
begin
  Result := nil;
  if (LCLEdit = nil) or (LCLEdit.Handle = 0) then Exit;
  WSCtrl := TCDWinControl(LCLEdit.Handle);
  if (WSCtrl = nil) or (WSCtrl.CDControl = nil) then Exit;
  if WSCtrl.CDControl is TCDEdit then
    Result := TCDEdit(WSCtrl.CDControl);
end;

{ Helper: walk parent chain from an LCL control to its TCustomForm
  and return the form's TWaylandWindowInfo, nil if not on a Wayland-
  hosted form. Mirrors TWinControl.GetParentForm but stops at the
  first ancestor whose Handle is a registered WI (which is, for our
  backend, exactly TCustomForm-class controls). }
{ Runtime query for the IME composition seam implemented by TyControls'
  self-drawn text controls.  The interface GUID is the public
  tyControls.TextMenu.ITyImeEditable contract; no TyControls unit is linked
  here, so the widgetset remains usable without TyControls. }
function WLGetImeEditable(AControl: TWinControl;
  out Ime: IWlImeEditable): Boolean;
begin
  Ime := nil;
  Result := (AControl <> nil) and Supports(AControl, IWlImeEditable, Ime);
end;

function TCDWidgetSet.WLFindFormWindowInfo(LCLCtrl: TWinControl): TWaylandWindowInfo;
var
  P: TWinControl;
  i: Integer;
begin
  Result := nil;
  P := LCLCtrl;
  while P <> nil do
  begin
    if P.HandleAllocated then
      for i := 0 to FWlWindowList.Count - 1 do
        if TWaylandWindowInfo(FWlWindowList[i]).LCLForm = P then
          Exit(TWaylandWindowInfo(FWlWindowList[i]));
    P := P.Parent;
  end;
end;

procedure TCDWidgetSet.WLHandleTextInputEnter(Sender: TZwpTextInputV3;
  Surface: TWaylandSurface);
begin
  { A new text-input surface invalidates any composition left on the old
    one.  No-op when nothing is marked. }
  WLFinishImeComposition;
  FTextInputFocus := WLFindWindowBySurface(Surface);
  { Per spec, enter invalidates all prior state. Drop any pending
    composition we hadn't applied yet. }
  FTIPendingPreedit := False; FTIPendingPreeditText := '';
  FTIPendingCommit  := False; FTIPendingCommitText  := '';
  FTIPendingDelete  := False;
  FTextInputEnabled := False;
  { Now that the surface is focused, send the enable + state +
    commit the spec wants. We deferred this when the LCL set focus
    on a control that wants IME because at the time the surface
    wasn't focused yet (auto-focus on form show fires the LCL focus
    change before the compositor delivers keyboard focus), and per
    spec "the focused surface must commit ... enable" -- behaviour
    when committing on a non-focused surface is unspecified, and in
    practice sway never activates the IME bridge in that case. }
  if (FImeDesiredEdit <> nil) and (FZwpTextInput <> nil) then
    WLPushTextInputEnable;
end;

procedure TCDWidgetSet.WLHandleTextInputLeave(Sender: TZwpTextInputV3;
  Surface: TWaylandSurface);
begin
  if FTextInputFocus = WLFindWindowBySurface(Surface) then
  begin
    WLFinishImeComposition;
    FTextInputFocus := nil;
  end;
  FTextInputEnabled := False;
  FTIPendingPreedit := False;
  FTIPendingCommit  := False;
  FTIPendingDelete  := False;
end;

procedure TCDWidgetSet.WLHandleTextInputPreedit(Sender: TZwpTextInputV3;
  const Text: AnsiString; CursorBegin, CursorEnd: LongInt);
begin
  FTIPendingPreedit := True;
  FTIPendingPreeditText := Text;
  FTIPendingPreeditB := CursorBegin;
  FTIPendingPreeditE := CursorEnd;
end;

procedure TCDWidgetSet.WLHandleTextInputCommit(Sender: TZwpTextInputV3;
  const Text: AnsiString);
begin
  FTIPendingCommit := True;
  FTIPendingCommitText := Text;
end;

procedure TCDWidgetSet.WLHandleTextInputDelete(Sender: TZwpTextInputV3;
  BeforeLength, AfterLength: LongWord);
begin
  FTIPendingDelete := True;
  FTIPendingDeleteB := BeforeLength;
  FTIPendingDeleteA := AfterLength;
end;

procedure TCDWidgetSet.WLFinishImeComposition;
var
  Ime: IWlImeEditable;
begin
  if not FImeCompositionActive then Exit;
  { Remove the marked text before dropping the session.  A control can
    already be tearing down when this runs (focus left during a close),
    so failure to query/call it must not escape into the Wayland loop. }
  if WLGetImeEditable(FImeCompositionControl, Ime) then
  begin
    try
      if FImeCompositionLen > 0 then
        Ime.ImeReplace(FImeCompositionStart, FImeCompositionLen, '');
      Ime.ImeSessionEnd;
    except
    end;
  end;
  FImeCompositionActive := False;
  FImeCompositionControl := nil;
  FImeCompositionStart := 0;
  FImeCompositionLen := 0;
  FWlLastImePreedit := '';
end;

procedure TCDWidgetSet.WLApplyImeToEditable(AControl: TWinControl;
  const Ime: IWlImeEditable);
begin
  if (AControl = nil) or (Ime = nil) then Exit;
  if Ime.ImeIsReadOnly then Exit;

  { A composition belongs to exactly one control.  Finish the old one
    before applying state for a newly focused control. }
  if FImeCompositionActive and (FImeCompositionControl <> AControl) then
    WLFinishImeComposition;

  if FTIPendingPreedit and (FTIPendingPreeditText <> '') then
  begin
    if not FImeCompositionActive then
    begin
      Ime.ImeSessionBegin;
      FImeCompositionActive := True;
      FImeCompositionControl := AControl;
      FImeCompositionStart := Ime.ImeCaretIndex;
      FImeCompositionLen := 0;
    end;
    Ime.ImeReplace(FImeCompositionStart, FImeCompositionLen,
                   FTIPendingPreeditText);
    FImeCompositionLen := UTF8Length(FTIPendingPreeditText);
    FWlLastImePreedit := FTIPendingPreeditText;
  end
  else if FTIPendingPreedit and (FTIPendingPreeditText = '') then
  begin
    { Empty preedit = the IME cancelled the composition. }
    if FImeCompositionActive then
    begin
      if FImeCompositionLen > 0 then
        Ime.ImeReplace(FImeCompositionStart, FImeCompositionLen, '');
      Ime.ImeSessionEnd;
      FImeCompositionActive := False;
      FImeCompositionControl := nil;
      FImeCompositionStart := 0;
      FImeCompositionLen := 0;
      FWlLastImePreedit := '';
    end;
  end;

  if FTIPendingCommit and (FTIPendingCommitText <> '') then
  begin
    if not FImeCompositionActive then
    begin
      Ime.ImeSessionBegin;
      FImeCompositionActive := True;
      FImeCompositionControl := AControl;
      FImeCompositionStart := Ime.ImeCaretIndex;
      FImeCompositionLen := 0;
    end;
    Ime.ImeReplace(FImeCompositionStart, FImeCompositionLen,
                   FTIPendingCommitText);
    Ime.ImeSessionEnd;
    FImeCompositionActive := False;
    FImeCompositionControl := nil;
    FImeCompositionStart := 0;
    FImeCompositionLen := 0;
    FWlLastImeCommit := FTIPendingCommitText;
    FWlLastImePreedit := '';
  end;

  { The OHOS bridge forwards deleteLeft/deleteRight as real Backspace /
    Delete keys, not delete_surrounding_text.  A byte-offset delete would
    need the control's full text, which IWlImeEditable does not expose, so
    drop it rather than corrupt a multibyte line. }
  FTIPendingPreedit := False; FTIPendingPreeditText := '';
  FTIPendingCommit  := False; FTIPendingCommitText := '';
  FTIPendingDelete  := False;

  { Only refresh surrounding text / caret after the composition has
    finished.  Sending set_surrounding_text on every preedit update can
    reset the system IME's own composition. }
  if (not FImeCompositionActive) and FTextInputEnabled then
    WLPushTextInputContext(AControl);
end;

procedure TCDWidgetSet.WLHandleTextInputDone(Sender: TZwpTextInputV3;
  Serial: LongWord);
var
  LCLForm: TCustomForm;
  LCLEdit: TWinControl;
  Ime: IWlImeEditable;
  Edit: TCDEdit;
  Line, Left, Right, Inserted: AnsiString;
  CaretByte, NewCaretByte, BeforeBytes, AfterBytes, LineByteLen: Integer;
  WSCtrl: TCDWinControl;
  ListBox: TCDListBox;
begin
  { Apply pending state atomically per the spec's six-step order.
    All offsets in the protocol are in BYTES; UTF8Copy / Length etc.
    are byte-based on AnsiString in FPC, which lines up. }
  if FTextInputFocus = nil then Exit;
  { Modal gating: TCDWidgetSet.EnableWindow flips InputDisabled on a
    form when Screen.DisableForms walks past it during ShowModal.
    Mouse / key callbacks already short-circuit on that flag; do the
    same here so pending text input cannot modify controls on the
    disabled parent form while a modal dialog is active. Drop pending
    state too so the next done after re-enabling starts clean. }
  if FTextInputFocus.InputDisabled then
  begin
    FTIPendingPreedit := False;
    FTIPendingCommit  := False;
    FTIPendingDelete  := False;
    Exit;
  end;
  LCLForm := FTextInputFocus.LCLForm;
  if LCLForm = nil then Exit;
  LCLEdit := LCLForm.ActiveControl;
  if LCLEdit = nil then
  begin
    { Some self-drawn controls do not publish themselves through
      TCustomForm.ActiveControl; the focus hook still recorded them in
      FImeDesiredEdit.  Only use it when it belongs to this form. }
    if (FImeDesiredEdit <> nil) and
       (GetParentForm(FImeDesiredEdit) = LCLForm) then
      LCLEdit := FImeDesiredEdit
    else
      Exit;
  end;
  { Form.ActiveControl is the injected inner TCDIntfEdit, not the
    LCL-side TCustomEdit; walk up so the type checks below match.
    Mirrors WLEnableTextInputForEdit. }
  if IsIntfControl(LCLEdit) and (LCLEdit.Parent <> nil) then
    LCLEdit := LCLEdit.Parent;

  { TyControls' self-drawn TTyEdit / TTyMemo: apply the composition through
    their IWlImeEditable seam instead of the injected TCDEdit path. }
  if WLGetImeEditable(LCLEdit, Ime) then
  begin
    WLApplyImeToEditable(LCLEdit, Ime);
    Exit;
  end;

  { Non-Edit branch: TCustomListBox uses commit_string for type-ahead
    search. Pre-edit isn't drawn (no caret to draw it at), and
    delete_surrounding_text doesn't apply. Feed the committed text to
    the listbox's TypeAheadAdvance. Other non-Edit, non-ListBox
    focus targets ignore IME entirely. }
  if not (LCLEdit is TCustomEdit) then
  begin
    if LCLEdit is TCustomListBox then
    begin
      WSCtrl := TCDWinControl(LCLEdit.Handle);
      if (WSCtrl <> nil) and (WSCtrl.CDControl is TCDListBox) then
      begin
        ListBox := TCDListBox(WSCtrl.CDControl);
        if FTIPendingCommit and (FTIPendingCommitText <> '') then
        begin
          ListBox.TypeAheadAdvance(FTIPendingCommitText);
          FWlLastImeCommit := FTIPendingCommitText;
        end;
      end;
    end;
    if FTIPendingPreedit then
      FWlLastImePreedit := FTIPendingPreeditText;
    FTIPendingPreedit := False; FTIPendingPreeditText := '';
    FTIPendingCommit  := False; FTIPendingCommitText  := '';
    FTIPendingDelete  := False;
    Exit;
  end;

  Edit := CDIntfEditFromLCL(LCLEdit);
  if Edit = nil then Exit;

  { Step 1: clear old preedit. Replace it with the normal caret. }
  Edit.SetPreedit('', -1, -1);

  { preedit_string and commit_string replace any existing selection
    before applying new text. Keep delete_surrounding_text on the same
    path because it also mutates the edit buffer; clearing selection
    first keeps SelStart / SelLength consistent with the shortened
    line used by the caret recompute below. }
  if Edit.IsSomethingSelected and
     ((FTIPendingPreedit and (FTIPendingPreeditText <> ''))
      or (FTIPendingCommit and (FTIPendingCommitText <> ''))
      or FTIPendingDelete) then
    Edit.DoDeleteSelection;

  { Steps 2 + 3 operate on Edit's current line. CaretByte is the byte
    offset of the caret within the line (single-line edits — multi-
    line preedit is out of scope). For simple ASCII the byte offset
    equals the UTF-8 char index times 1; for multibyte chars the
    edit's internal CaretPos is in UTF-8 chars, so we have to convert
    via UTF8Copy. }
  Line := Edit.GetCurrentLine;
  CaretByte := Length(UTF8Copy(Line, 1, Edit.CaretPos.X));
  NewCaretByte := CaretByte;

  if FTIPendingDelete then
  begin
    LineByteLen := Length(Line);
    BeforeBytes := FTIPendingDeleteB;
    AfterBytes  := FTIPendingDeleteA;
    if BeforeBytes > CaretByte then BeforeBytes := CaretByte;
    if AfterBytes  > LineByteLen - CaretByte then
      AfterBytes := LineByteLen - CaretByte;
    Left  := Copy(Line, 1, CaretByte - BeforeBytes);
    Right := Copy(Line, CaretByte + AfterBytes + 1, MaxInt);
    Line := Left + Right;
    NewCaretByte := CaretByte - BeforeBytes;
  end;

  if FTIPendingCommit and (FTIPendingCommitText <> '') then
  begin
    Inserted := FTIPendingCommitText;
    Left  := Copy(Line, 1, NewCaretByte);
    Right := Copy(Line, NewCaretByte + 1, MaxInt);
    Line := Left + Inserted + Right;
    NewCaretByte := NewCaretByte + Length(Inserted);
    FWlLastImeCommit := Inserted;
  end;

  if FTIPendingDelete or (FTIPendingCommit and (FTIPendingCommitText <> '')) then
  begin
    Edit.SetCurrentLine(Line);
    { Convert byte offset back to UTF-8 char index. }
    Edit.CaretPos := Point(UTF8Length(Copy(Line, 1, NewCaretByte)),
                           Edit.CaretPos.Y);
    { The edit buffer changed; keep the empty selection anchored at
      the recomputed caret so later selection reads use valid offsets. }
    Edit.SetSelStartX(Edit.CaretPos.X);
    Edit.SetSelLength(0);
  end;

  { Step 5: set new preedit. Empty preedit clears -- already done
    in step 1, so only re-set if non-empty. }
  if FTIPendingPreedit then
  begin
    if FTIPendingPreeditText <> '' then
      Edit.SetPreedit(FTIPendingPreeditText,
                      FTIPendingPreeditB, FTIPendingPreeditE);
    FWlLastImePreedit := FTIPendingPreeditText;
  end;

  { Pending state consumed. }
  FTIPendingPreedit := False; FTIPendingPreeditText := '';
  FTIPendingCommit  := False; FTIPendingCommitText  := '';
  FTIPendingDelete  := False;

  { Re-send surrounding text + cursor rectangle so the IME knows
    where the field is now. Per spec step 4. }
  if FTextInputEnabled then
    WLPushTextInputContext(LCLEdit);
end;

{ Wire-side enable. Sends enable + state + commit on the v3 object
  for FImeDesiredEdit. Caller must have ensured FImeDesiredEdit is
  set, FZwpTextInput is bound, and -- critically -- the surface is
  focused (FTextInputFocus <> nil), since v3 spec says "the focused
  surface must commit zwp_text_input_v3.enable" and sway refuses to
  activate the input-method bridge for an enable that
  arrived before its enter event. }
procedure TCDWidgetSet.WLPushTextInputEnable;
begin
  FZwpTextInput.Enable;
  FZwpTextInput.SetContentType([], tipNormal);
  WLPushTextInputContext(FImeDesiredEdit);
  FZwpTextInput.Commit;
  FTextInputEnabled := True;
  FWlDisplay.Connection.Flush;
end;

{ LCL focus moved TO a keyboard-input control. Stash the intent;
  only push enable on the wire if the surface is already focused
  (text_input.enter has fired). Otherwise WLHandleTextInputEnter
  picks up the deferred enable when focus arrives. }
procedure TCDWidgetSet.WLEnableTextInputForEdit(LCLEdit: TWinControl);
var
  Ime: IWlImeEditable;
begin
  if FZwpTextInput = nil then Exit;        { compositor has no v3 (e.g. mutter) }
  if LCLEdit = nil then Exit;
  { Screen.ActiveControl is the injected inner TCDIntfEdit, not the
    user-facing TEdit; walk up so the type checks below see the LCL
    control. Mirrors the walk in WLHandleTextInputDone. }
  if IsIntfControl(LCLEdit) and (LCLEdit.Parent <> nil) then
    LCLEdit := LCLEdit.Parent;

  { TyControls self-drawn edit/memo: enabled through the public
    IWlImeEditable composition seam.  No ClassName guessing is needed,
    and the same interface supplies the commit/caret operations. }
  if WLGetImeEditable(LCLEdit, Ime) then
  begin
    if Ime.ImeIsReadOnly then
    begin
      WLDisableTextInput;
      Exit;
    end;
    if FImeCompositionActive and (FImeCompositionControl <> LCLEdit) then
      WLFinishImeComposition;
    FImeDesiredEdit := LCLEdit;
    FImeDesiredForm := GetParentForm(LCLEdit);
    { Only enable immediately when this form's surface already owns
      text-input focus.  A newly-created dialog still has the main form's
      focus here; WLHandleTextInputEnter will pick up the deferred enable
      after its enter arrives. }
    if (FTextInputFocus <> nil) and
       (FTextInputFocus.LCLForm = FImeDesiredForm) then
      WLPushTextInputEnable;
    Exit;
  end;

  { Accept TCustomEdit (full IME with preedit) and TCustomListBox
    (commit_string drives type-ahead search). Other control types are
    skipped because they do not consume text-input commits. }
  if not ((LCLEdit is TCustomEdit) or (LCLEdit is TCustomListBox)) then Exit;
  FImeDesiredEdit := LCLEdit;
  FImeDesiredForm := GetParentForm(LCLEdit);
  if FTextInputFocus <> nil then
    WLPushTextInputEnable;
end;

procedure TCDWidgetSet.WLForgetTextInputForForm(AForm: TCustomForm;
  AWI: TWaylandWindowInfo);
begin
  if (AForm = nil) and (AWI = nil) then Exit;
  if ((AForm <> nil) and (FImeDesiredForm = AForm))
     or ((AWI <> nil) and (FTextInputFocus = AWI)) then
  begin
    FImeDesiredEdit := nil;
    FImeDesiredForm := nil;
    if (AWI <> nil) and (FTextInputFocus = AWI) then
      FTextInputFocus := nil;
    FTextInputEnabled := False;
    FTIPendingPreedit := False; FTIPendingPreeditText := '';
    FTIPendingCommit  := False; FTIPendingCommitText  := '';
    FTIPendingDelete  := False;
    { Do not call back into the control here: it may already be freed.
      Just drop the bookkeeping; the surface is going away with it. }
    FImeCompositionActive := False;
    FImeCompositionControl := nil;
    FImeCompositionStart := 0;
    FImeCompositionLen := 0;
  end;
end;

procedure TCDWidgetSet.WLDisableTextInput;
begin
  { Remove any marked composition before the focus leaves; otherwise the
    intermediate pinyin text would stay in the control. }
  WLFinishImeComposition;
  FImeDesiredEdit := nil;
  FImeDesiredForm := nil;
  if FZwpTextInput = nil then Exit;
  if not FTextInputEnabled then Exit;        { nothing to disable on the wire }
  FZwpTextInput.Disable;
  FZwpTextInput.Commit;
  FWlDisplay.Connection.Flush;
  FTextInputEnabled := False;
end;

procedure TCDWidgetSet.WLPushTextInputContext(LCLEdit: TWinControl);
var
  Ime: IWlImeEditable;
  Edit: TCDEdit;
  WI:   TWaylandWindowInfo;
  Surrounding: AnsiString;
  CaretByte: Integer;
  R: TRect;
  CtlOriginInForm: TPoint;
begin
  if FZwpTextInput = nil then Exit;
  if LCLEdit = nil then Exit;

  { TyControls self-drawn edit/memo: the interface knows the caret rect in
    client device pixels.  There is no generic text getter, so surrounding
    text stays empty; the IME still commits composition and only needs the
    caret for candidate-window placement. }
  if WLGetImeEditable(LCLEdit, Ime) then
  begin
    FZwpTextInput.SetSurroundingText('', 0, 0);
    FZwpTextInput.SetTextChangeCause(ticOther);
    R := Ime.ImeCaretBoundClient;
    if (R.Right <= R.Left) or (R.Bottom <= R.Top) then
      R := Rect(0, 0, Max(LCLEdit.Width, 1), Max(LCLEdit.Height, 1));
    CtlOriginInForm := Point(0, 0);
    WI := WLFindFormWindowInfo(LCLEdit);
    if WI <> nil then
      CtlOriginInForm := Ime.ImeTargetControl.ClientToParent(
        Point(0, 0), WI.LCLForm);
    FZwpTextInput.SetCursorRectangle(
      CtlOriginInForm.X + R.Left,
      CtlOriginInForm.Y + R.Top,
      Max(1, R.Right - R.Left),
      Max(1, R.Bottom - R.Top));
    Exit;
  end;

  { Edit-style targets: report surrounding text + caret rectangle. }
  Edit := CDIntfEditFromLCL(LCLEdit);
  if Edit <> nil then
  begin
    Surrounding := Edit.GetCurrentLine;
    CaretByte := Length(UTF8Copy(Surrounding, 1, Edit.CaretPos.X));
    FZwpTextInput.SetSurroundingText(Surrounding, CaretByte, CaretByte);
    FZwpTextInput.SetTextChangeCause(ticOther);

    { Cursor rectangle in surface-local coords. The injected control's
      pixel rect is in client coords; translate to the form's surface. }
    R := Edit.GetCaretPixelRect;
    CtlOriginInForm := Point(0, 0);
    WI := WLFindFormWindowInfo(LCLEdit);
    if WI <> nil then
      CtlOriginInForm := LCLEdit.ClientToParent(Point(0, 0), WI.LCLForm);
    FZwpTextInput.SetCursorRectangle(
      CtlOriginInForm.X + R.Left,
      CtlOriginInForm.Y + R.Top,
      R.Right - R.Left,
      R.Bottom - R.Top);
    Exit;
  end;

  { ListBox: no caret, no per-line text. Send the listbox's bounding
    rect as the cursor rectangle so an OSK / candidate window pops up
    near it. Surrounding text is empty (no per-row context to report). }
  if LCLEdit is TCustomListBox then
  begin
    FZwpTextInput.SetSurroundingText('', 0, 0);
    FZwpTextInput.SetTextChangeCause(ticOther);
    CtlOriginInForm := Point(0, 0);
    WI := WLFindFormWindowInfo(LCLEdit);
    if WI <> nil then
      CtlOriginInForm := LCLEdit.ClientToParent(Point(0, 0), WI.LCLForm);
    FZwpTextInput.SetCursorRectangle(
      CtlOriginInForm.X, CtlOriginInForm.Y,
      LCLEdit.Width, LCLEdit.Height);
  end;
end;

function TCDWidgetSet.GetAppHandle: TLCLHandle;
begin
  Result := TLCLHandle(FWlDisplay);
end;

procedure TCDWidgetSet.BackendCreate;
begin
  if Application.ApplicationType = atDefault then
    Application.ApplicationType := atDesktop;
  if Application.LayoutAdjustmentPolicy = lapDefault then
    Application.LayoutAdjustmentPolicy := lapFixedLayout;

  { Connect to the Wayland compositor }
  FWlDisplay := TWaylandDisplay.Create;
  FWlDisplay.Connection.Connect(WaylandSocketPath);

  FWlRegistry := FWlDisplay.GetRegistry;
  FWlRegistry.OnGlobal := @WLHandleGlobal;

  { Two roundtrips: the first delivers globals, the second ensures
    binds are processed by the compositor. }
  FWlDisplay.Roundtrip;
  FWlDisplay.Roundtrip;

  if FWlCompositor = nil then
    raise Exception.Create('Wayland: compositor does not advertise wl_compositor');
  if FWlShm = nil then
    raise Exception.Create('Wayland: compositor does not advertise wl_shm');
  if FXdgWmBase = nil then
    raise Exception.Create('Wayland: compositor does not advertise xdg_wm_base');

  { Open the per-seat data device for clipboard ops. Both globals are
    already bound by the registry roundtrip above; if either is missing
    the compositor doesn't support the clipboard protocol and we leave
    FWlDataDevice nil (clipboard ops will return False / no-op). }
  if (FWlDataDeviceManager <> nil) and (FWlSeat <> nil) then
    FWlDataDevice := FWlDataDeviceManager.GetDataDevice(FWlSeat);

  { Open the per-seat zwp_text_input_v3 for IME ops (kanji input via
    ibus, virtual keyboard, speech-to-text, dead-key composition).
    As with the data device above, leave FZwpTextInput nil if the
    compositor doesn't advertise the protocol (most notably
    GNOME/mutter); Show/HideVirtualKeyboard then becomes a no-op. }
  if (FZwpTextInputMgr <> nil) and (FWlSeat <> nil) then
  begin
    FZwpTextInput := FZwpTextInputMgr.GetTextInput(FWlSeat);
    FZwpTextInput.OnEnter                 := @WLHandleTextInputEnter;
    FZwpTextInput.OnLeave                 := @WLHandleTextInputLeave;
    FZwpTextInput.OnPreeditString         := @WLHandleTextInputPreedit;
    FZwpTextInput.OnCommitString          := @WLHandleTextInputCommit;
    FZwpTextInput.OnDeleteSurroundingText := @WLHandleTextInputDelete;
    FZwpTextInput.OnDone                  := @WLHandleTextInputDone;
  end;

  FWlWindowList := TFPList.Create;
  FWlTimerList  := TFPList.Create;

  { ScreenDC scratch surface. Wayland gives us no concept of "the screen
    DC", so we use a 1x1 placeholder; per-form drawing happens on the
    form's own canvas. }
  ScreenBitmapWidth := 1;
  ScreenBitmapHeight := 1;
  ScreenBitmapRawImage.Description.Init_BPP32_A8R8G8B8_BIO_TTB(ScreenBitmapWidth, ScreenBitmapHeight);
  ScreenBitmapRawImage.CreateData(True);
  ScreenImage := TLazIntfImage.Create(ScreenBitmapRawImage, True);
  ScreenDC := TLazCanvas.Create(ScreenImage);
  ScreenFormat := clfBGRA32;
end;

procedure TCDWidgetSet.BackendDestroy;
var
  i: Integer;
begin
  if WaylandTrace then Trace('  loop', 'BackendDestroy enter');
  if Assigned(ScreenDC) then ScreenDC.Free;
  if Assigned(ScreenImage) then ScreenImage.Free;
  if FWlHostStateTimer <> 0 then
  begin
    DestroyTimer(FWlHostStateTimer);
    FWlHostStateTimer := 0;
  end;
  if Assigned(FWlTimerList) then
  begin
    for i := 0 to FWlTimerList.Count - 1 do
      TWLTimer(FWlTimerList[i]).Free;
    FWlTimerList.Free;
  end;
  if Assigned(FWlWindowList) then FWlWindowList.Free;
  if Assigned(FWlDisplay) then FWlDisplay.Free;
  FWlDisplay := nil;
  FWlCompositor := nil;
  FWlShm := nil;
  FXdgWmBase := nil;
  FXdgActivation := nil;
  FWlRegistry := nil;
end;

procedure TCDWidgetSet.AppInit(var ScreenInfo: TScreenInfo);
var
  DpiStr: string;
  Dpi: Integer;
begin
  { The compositor now exposes physical pixels (no /density downscale) and the
    host passes the display density as 96*density.  Keeping the old hard-coded
    96 would make the UI physically half-size; the real PPI makes LCL scale
    the LFM layout while FreeType rasterises glyphs at native resolution. }
  DpiStr := GetEnvironmentVariable('LCL_WAYLAND_DPI');
  Dpi := StrToIntDef(DpiStr, 96);
  if Dpi < 48 then Dpi := 96;
  if Dpi > 960 then Dpi := 960;
  ScreenInfo.PixelsPerInchX := Dpi;
  ScreenInfo.PixelsPerInchY := Dpi;
  ScreenInfo.ColorDepth     := 32;
  WLLogDiag(Format('AppInit PPI=%d', [Dpi]));
  GenericAppInit;
  { Wake the event loop periodically so host-only position/state changes
    reach the LCL forms even while no Wayland input is arriving. }
  FWlHostStateTimer := CreateTimer(80, @WLHostStateTimerProc);
end;

procedure TCDWidgetSet.AppRun(const ALoop: TApplicationMainLoop);
begin
  if WaylandTrace then Trace('  loop',
    Format('AppRun enter (Terminated=%d, FTerminating=%d)',
      [Ord(Application.Terminated), Ord(FTerminating)]));
  { Prefer the LCL's own message loop: TApplication.RunLoop ->
    HandleMessage -> AppProcessMessages + Application.Idle.  Idle drains
    Application.QueueAsyncCall(), which every deferred LCL action depends
    on -- most visibly TyControls' combo dropdown, whose row pick defers
    CloseUp through QueueAsyncCall.  It also runs OnIdle handlers and
    ReleaseComponents, so deferred frees finally happen.  The old bare
    loop below -- AppProcessMessages/AppWaitMessage only -- never touched
    the async queue or idles. }
  if Assigned(ALoop) then
  begin
    ALoop;
    if WaylandTrace then Trace('  loop', 'AppRun exit (LCL loop)');
    Exit;
  end;
  while not (FTerminating or Application.Terminated) do
  begin
    AppProcessMessages;
    if FTerminating or Application.Terminated then Break;
    AppWaitMessage;
  end;
  if WaylandTrace then Trace('  loop', 'AppRun exit');
end;

procedure TCDWidgetSet.WLHostStateTimerProc;
begin
  { Drain host system state / want envelopes on the UI thread before
    syncing host window state.  Safe before Application.Initialize:
    WLSystemPump exits immediately while the unit is not ready. }
  {$ifdef OHOS}
  WLSystemPump;
  OHOSDragPump;
  {$endif}
  { Low-frequency fallback for host-side moves/maximize changes that do
    not produce any Wayland input event (for example an OHOS title-bar
    drag or a WMS maximize). }
  TCDWSCustomForm.WLSyncHostState;
end;

procedure TCDWidgetSet.AppProcessMessages;
begin
  if FWlDisplay = nil then Exit;
  if WaylandTrace then Trace('  loop', 'AppProcessMessages enter');
  FWlDisplay.Connection.Flush;
  if WaylandTrace then Trace('  loop', 'AppProcessMessages flushed');
  { DispatchOne(False) returns True iff it pulled a message off the
    in-memory buffer (or the socket, opportunistically). Loop until
    drained -- crucial because a single recvmsg() often returns
    several messages, and waking on poll alone would leave the
    rest buffered until the next compositor write. }
  while (not FTerminating) and FWlDisplay.DispatchOne(False) do
    ;
  if WaylandTrace then Trace('  loop', 'AppProcessMessages -> paint');
  WLPaintAllPending;
  if WaylandTrace then Trace('  loop', 'AppProcessMessages exit');
end;

procedure TCDWidgetSet.AppWaitMessage;
var
  PFds: array of TFDSet;  { unused }
  Fds: array of pollfd;
  Fire: array of TWLTimer;
  i, R: Integer;
  Timer: TWLTimer;
  Buf: QWord;             { timerfd read returns 8 bytes = expiration count }
begin
  if FWlDisplay = nil then Exit;
  { Application.Terminate may be called from an async call or an OnIdle
    handler; the LCL Idle still reaches AppWaitMessage afterwards, so do
    not block the loop when the app is already going down. }
  if FTerminating or Application.Terminated then Exit;
  if WaylandTrace then Trace('  loop', 'AppWaitMessage enter');
  FWlDisplay.Connection.Flush;
  { Application.Idle runs async calls and OnIdle handlers before it comes
    here; any of them may have invalidated a window.  Paint those pending
    draws now, otherwise their commit (and the frame callback that would
    wake the poll) is only sent after the next unrelated input event. }
  WLPaintAllPending;

  { Build the poll set: wayland socket first, then every active timer fd. }
  SetLength(Fds, 1 + FWlTimerList.Count);
  Fds[0].fd      := FWlDisplay.Connection.SocketFd;
  Fds[0].events  := POLLIN;
  Fds[0].revents := 0;
  for i := 0 to FWlTimerList.Count - 1 do
  begin
    Fds[1 + i].fd      := TWLTimer(FWlTimerList[i]).Fd;
    Fds[1 + i].events  := POLLIN;
    Fds[1 + i].revents := 0;
  end;

  R := FpPoll(@Fds[0], Length(Fds), -1);  { -1 = block forever }
  if R <= 0 then Exit;

  { Drain any expired timers first; their callbacks may queue Wayland
    requests we'd want flushed before we go back to waiting.

    Collect the ready timers before firing any of them: an LCL TTimer
    commonly disables itself (or is freed) from inside its OnTimer, and
    that removes it from FWlTimerList. Iterating the live list while a
    callback shortens it made the next index read fall off the end
    (EListError: List index (N) out of bounds). }
  SetLength(Fire, 0);
  for i := 0 to FWlTimerList.Count - 1 do
  begin
    if (Fds[1 + i].revents and POLLIN) = 0 then continue;
    Timer := TWLTimer(FWlTimerList[i]);
    { Read the expiration count to clear the readable state. We
      ignore how many times it expired -- the LCL only wants one
      callback per wakeup. }
    FpRead(Timer.Fd, Buf, SizeOf(Buf));
    SetLength(Fire, Length(Fire) + 1);
    Fire[High(Fire)] := Timer;
  end;
  for i := 0 to High(Fire) do
  begin
    { A previous callback may have destroyed this timer; DestroyTimer
      unlinks it first, so a negative IndexOf means "do not touch". }
    if FWlTimerList.IndexOf(Fire[i]) < 0 then continue;
    if Assigned(Fire[i].Func) then Fire[i].Func();
  end;

  { Then drain any compositor events. }
  if (Fds[0].revents and POLLIN) <> 0 then
    FWlDisplay.DispatchOne(True);

  WLPaintAllPending;
end;

procedure TCDWidgetSet.AppTerminate;
begin
  if FTerminating then Exit;
  WLLogDiag('AppTerminate called');
  FTerminating := True;
end;

procedure TCDWidgetSet.AppMinimize;
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  if FWlWindowList = nil then Exit;
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.Popup = nil) and Assigned(WI.Toplevel) then
      WI.Toplevel.SetMinimized;
  end;
end;

{ xdg_toplevel has no single "show window" request; LCL's WindowState
  changes arrive here through ShowWindow.  Map them onto the xdg
  maximize/minimize requests so an application-drawn title bar works on
  a BorderStyle = bsNone form (the widgetset draws no CSD buttons for it). }
function TCDWidgetSet.ShowWindow(hWnd: HWND; nCmdShow: Integer): Boolean;
var
  WI: TWaylandWindowInfo;
begin
  Result := False;
  if hWnd = 0 then Exit;
  WI := TWaylandWindowInfo(hWnd);
  if (WI = nil) or (WI.Toplevel = nil) then Exit;

  case nCmdShow of
    SW_SHOWMAXIMIZED, SW_SHOWFULLSCREEN:
      if not WI.Maximized then
      begin
        WI.Maximized := True;
        WI.Toplevel.SetMaximized;
        WI.PendingDraw := True;
      end;
    SW_MINIMIZE:
      WI.Toplevel.SetMinimized;
    SW_SHOWNORMAL, SW_RESTORE:
      { TCustomForm.Show calls ShowWindow on every show.  Sending an
        unset_maximized request while the window is already normal would
        make the compositor configure a freshly created secondary window
        with the primary output rectangle before its first commit. }
      if WI.Maximized then
      begin
        WI.Maximized := False;
        WI.Toplevel.UnsetMaximized;
        WI.PendingDraw := True;
      end;
  else
    Exit;
  end;
  Result := True;
end;

procedure TCDWidgetSet.AppRestore;
begin
  { xdg-shell has no generic "restore from minimized" request. A client
    can unset maximized / fullscreen state, but de-minimizing and focus
    decisions belong to the compositor. }
end;

procedure TCDWidgetSet.AppBringToFront;
begin
  { TODO: wire xdg_activation_v1 if/when the LCL can provide an
    activation token from recent user input. Arbitrary focus stealing is
    intentionally not available on Wayland. }
end;

procedure TCDWidgetSet.AppSetIcon(const Small, Big: HICON);
begin
  { Wayland has no per-window icon request in xdg-shell. Shells look up
    icons through app_id / desktop-entry metadata instead. }
end;

procedure TCDWidgetSet.AppSetTitle(const ATitle: string);
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  if FWlWindowList = nil then Exit;
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and Assigned(WI.Toplevel) then
    begin
      WI.Title := ATitle;
      WI.Toplevel.SetTitle(ATitle);
    end;
  end;
end;

procedure TCDWidgetSet.AppSetVisible(const AVisible: Boolean);
begin
  { App-level visibility is not an xdg-shell client setting; per-form
    visibility is represented by creating/destroying or attaching buffers
    for the form's surface. }
end;

function TCDWidgetSet.AppRemoveStayOnTopFlags(const ASystemTopAlso: Boolean = False): Boolean;
begin
  { xdg-shell has no normal-window stay-on-top request. Layer-shell is
    for desktop components such as panels/overlays, not a drop-in
    replacement for application toplevels. }
  Result := False;
end;

function TCDWidgetSet.AppRestoreStayOnTopFlags(const ASystemTopAlso: Boolean = False): Boolean;
begin
  { See AppRemoveStayOnTopFlags. }
  Result := False;
end;

procedure TCDWidgetSet.AppSetMainFormOnTaskBar(const DoSet: Boolean);
begin
  { Taskbar visibility is compositor/shell policy, usually keyed from
    app_id / desktop-entry metadata; xdg-shell has no client knob for
    this. }
end;

function TCDWidgetSet.CreateTimer(Interval: integer; TimerFunc: TWSTimerProc): TLCLHandle;
var
  Fd: cint;
  Spec: TWLTimerSpec;
  Timer: TWLTimer;
begin
  { Linux timerfd. The fd is added to AppWaitMessage's poll set; when
    the kernel fires the timer the fd becomes readable, AppWaitMessage
    drains 8 bytes from it (the kernel-supplied expiration count) and
    invokes TimerFunc. CLOCK_MONOTONIC=1, CLOCK_REALTIME=0; we want
    monotonic so DST/clock-jumps don't shift LCL timers. }
  Fd := WLTimerfdCreate(1, TFD_CLOEXEC);
  if Fd < 0 then
  begin
    Result := 0;
    Exit;
  end;
  Spec.it_value_sec     :=  Interval div 1000;
  Spec.it_value_nsec    := (Interval mod 1000) * 1000000;
  Spec.it_interval_sec  :=  Spec.it_value_sec;
  Spec.it_interval_nsec :=  Spec.it_value_nsec;
  if WLTimerfdSettime(Fd, 0, Spec, nil) <> 0 then
  begin
    FpClose(Fd);
    Result := 0;
    Exit;
  end;
  Timer := TWLTimer.Create(Fd, Interval, TimerFunc);
  FWlTimerList.Add(Timer);
  Result := TLCLHandle(Timer);
end;

function TCDWidgetSet.DestroyTimer(TimerHandle: TLCLHandle): boolean;
var
  Timer: TWLTimer;
  Idx: Integer;
begin
  Result := False;
  if TimerHandle = 0 then Exit;
  Timer := TWLTimer(TimerHandle);
  Idx := FWlTimerList.IndexOf(Timer);
  if Idx >= 0 then
  begin
    FWlTimerList.Delete(Idx);
    Timer.Free;     { closes fd in destructor }
    Result := True;
  end;
end;

{ Internal helper: walk the form list, allocate/resize each pending
  window's wl_shm buffer, paint the form into it, and commit. }

procedure TCDWidgetSet.WLFrameDone(CallbackData: LongWord);
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  { Called from inside the callback's own Dispatch, so the object itself is
    not freed here -- WLPaintForm releases it on the next pass. All this has
    to do is lift the in-flight marker and re-arm the paint that was
    deferred while the compositor was still displaying the previous frame. }
  if FWlWindowList = nil then Exit;
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.FrameCb <> nil) and WI.FrameCb.Done then
    begin
      WI.FramePending := False;
      WI.PendingDraw := True;
      Break;
    end;
  end;
end;

{ Phase 0 frame profile: paint wall time per window.  Kept always-on at a
  low log cadence during the renderer work; set WLProfilePaintEnabled=False
  when the measurements are no longer needed. }
var
  WLProfilePaintEnabled: Boolean = True;
  WLProfilePaintFrames: LongInt = 0;
  WLProfilePaintTotal: QWord = 0;
  WLProfilePaintMax: QWord = 0;

procedure WLProfilePaint(AMs: QWord);
begin
  if not WLProfilePaintEnabled then Exit;
  Inc(WLProfilePaintFrames);
  Inc(WLProfilePaintTotal, AMs);
  if AMs > WLProfilePaintMax then WLProfilePaintMax := AMs;
  if WLProfilePaintFrames >= 60 then
  begin
    WLLogDiag(Format('profile paint frames=%d avg=%dms max=%dms',
      [WLProfilePaintFrames, WLProfilePaintTotal div QWord(WLProfilePaintFrames),
       WLProfilePaintMax]));
    WLProfilePaintFrames := 0;
    WLProfilePaintTotal := 0;
    WLProfilePaintMax := 0;
  end;
end;

procedure TCDWidgetSet.WLPaintAllPending;
var
  i: Integer;
  WI: TWaylandWindowInfo;
  PaintStart: QWord;
begin
  if FWlWindowList = nil then
  begin
    if WaylandTrace then Trace('  paint', 'WLPaintAllPending: window list nil');
    Exit;
  end;
  if WaylandTrace then Trace('  paint',
    Format('WLPaintAllPending enter, count=%d', [FWlWindowList.Count]));
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if WaylandTrace then Trace('  paint',
      Format('  window %d: HasConfigure=%d PendingDraw=%d',
        [i, Ord((WI <> nil) and WI.HasConfigure),
            Ord((WI <> nil) and WI.PendingDraw)]));
    if (WI = nil) or (not WI.HasConfigure) or (not WI.PendingDraw) then continue;
    { Clear before painting: a paint that cannot present right now (both
      buffers still held by the compositor) re-arms the flag, and clearing it
      afterwards would silently drop that request. }
    WI.PendingDraw := False;
    PaintStart := GetTickCount64;
    WLDrawWindow(WI);
    WLProfilePaint(GetTickCount64 - PaintStart);
  end;
  if Assigned(FWlDisplay) then FWlDisplay.Connection.Flush;
  if WaylandTrace then Trace('  paint', 'WLPaintAllPending exit');
end;

procedure TCDWidgetSet.WLDrawWindow(WI: TWaylandWindowInfo);
begin
  TCDWSCustomForm.WLPaintForm(WI);
end;

{ Per-window xdg_surface / xdg_toplevel callbacks. These walk
  FWlWindowList to find the per-form WindowInfo whose xdg_surface or
  xdg_toplevel matches Sender, then update its state. }

procedure TCDWidgetSet.WLHandleSurfaceConfigure(Sender: TXdgSurface;
  Serial: LongWord);
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  if FWlWindowList = nil then Exit;
  { Acknowledge only surfaces still owned by a live window. A popup can be
    torn down (menu switch, outside click) while its configure is already
    queued on the socket; ack_configure then targets a destroyed
    xdg_surface, which the compositor rejects with "invalid object" and
    closes the connection. libwayland-client would have dropped the event
    with the proxy; this wire layer keeps objects registered, so check the
    window table instead. }
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.XdgSurf = Sender) then
    begin
      Sender.AckConfigure(Serial);
      WI.HasConfigure := True;
      WI.PendingDraw := True;
      Exit;
    end;
  end;
end;

procedure TCDWidgetSet.WLHandleToplevelConfigure(Sender: TXdgToplevel;
  W, H: LongInt; const States: array of LongWord);
var
  i, j: Integer;
  WI: TWaylandWindowInfo;
  MaxNow: Boolean;
begin
  if (W <= 0) or (H <= 0) then Exit;
  if WaylandTrace then
    Trace(' resz', Format('toplevel configure %dx%d', [W, H]));
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.Toplevel = Sender) then
    begin
      if WI.LCLForm <> nil then
      begin
        { W/H are the full OHOS/Wayland surface size, including the CSD
          title bar and the self-drawn menu strip.  Remember it before
          turning H into the LCL client height so SetBounds can dedupe
          against the host size. }
        WI.LastHostW := W;
        WI.LastHostH := H;
        { The compositor now knows this surface/toplevel, so the deferred
          startup request can be mapped safely.  This is what makes the
          main window adopt the LFM client size instead of the WMS default
          freeform rectangle. }
        if not WI.HostSizeSent then
        begin
          WI.HostSizeSent := True;
          if (WI.PreferredW > 0) and (WI.PreferredH > 0) and
             ((WI.PreferredW <> W) or (WI.PreferredH <> H)) then
            WLRequestHostWindowResize(WI.Surface.Id, WI.PreferredW, WI.PreferredH);
        end;
        { Flush a position captured before the toplevel was mapped. }
        if WI.HasPendingMove then
        begin
          WI.HasPendingMove := False;
          WI.IgnoreHostPosUntil := GetTickCount64 + 500;
          WLRequestHostWindowMove(WI.Surface.Id,
            WI.PendingMoveLeft, WI.PendingMoveTop);
        end;
        { xdg_toplevel states are authoritative for the maximize flag.
          1 = MAXIMIZED, 2 = FULLSCREEN in xdg-shell. }
        MaxNow := False;
        for j := Low(States) to High(States) do
          if (States[j] = 1) or (States[j] = 2) then
          begin
            MaxNow := True;
            Break;
          end;
        { The OHOS server does not always know that the WMS maximized a
          window (the ArkTS maximize() path bypasses xdg_toplevel state).
          Only let a configure turn the flag on; the metrics timer clears it
          when the host reports FLOATING again. }
        if MaxNow and (not WI.Maximized) then
        begin
          WI.Maximized := True;
          WI.PendingDraw := True;
        end;
        Dec(H, WI.DecorHeight + WI.MenuHeight);
        if H < 1 then H := 1;
        if (WI.LCLForm.Width <> W) or (WI.LCLForm.Height <> H) then
        begin
          WI.ResizePending := True;
          WI.ApplyingConfigure := True;
          try
            WI.LCLForm.SetBounds(WI.LCLForm.Left, WI.LCLForm.Top, W, H);
          finally
            WI.ApplyingConfigure := False;
          end;
          WI.PendingDraw := True;
        end;
      end;
      Exit;
    end;
  end;
end;

procedure TCDWidgetSet.WLHandleToplevelClose(Sender: TXdgToplevel);
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.Toplevel = Sender) then
    begin
      WLLogDiag(Format('toplevel close %s', [WI.LCLForm.Name]));
      WI.ShouldClose := True;
      if WI.LCLForm <> nil then
        LCLSendCloseQueryMsg(WI.LCLForm);
      Exit;
    end;
  end;
end;

{ ------------------------------------------------------------------
  xdg_popup support: dropdowns, menus, tooltips. The popup must be
  parented under another mapped xdg_surface; the compositor handles
  click-outside / Escape dismiss via xdg_popup.grab + popup_done, and
  positions the popup relative to an anchor rectangle in parent-
  surface-local coordinates so it never falls off-screen.
  ------------------------------------------------------------------ }

function TCDWidgetSet.WLChoosePopupParent(LCLForm: TCustomForm): TWaylandWindowInfo;

  function FormIsRegistered(AForm: TCustomForm): Boolean;
  var
    i: Integer;
  begin
    Result := False;
    if AForm = nil then Exit;
    for i := 0 to Screen.CustomFormCount - 1 do
      if Screen.CustomForms[i] = AForm then Exit(True);
  end;

var
  i: Integer;
  Cand: TWaylandWindowInfo;
begin
  Result := nil;
  if FWlWindowList = nil then Exit;

  { 1. Honour LCL's PopupParent if the user set one explicitly.  Ignore a
       stale parent that is no longer registered with Screen (it can survive
       as a dangling pointer after a modal window closed). }
  if (LCLForm <> nil) and (LCLForm.PopupParent <> nil)
     and FormIsRegistered(LCLForm.PopupParent)
     and (LCLForm.PopupParent.Handle <> 0) then
  begin
    Cand := TWaylandWindowInfo(LCLForm.PopupParent.Handle);
    if (Cand <> nil) and (Cand.LCLForm <> LCLForm) then
      Exit(Cand);
  end;

  { 2. Pointer focus -- a click-triggered popup almost always wants
       this as its anchor surface. }
  if FWlPointerFocus <> nil then
    Exit(FWlPointerFocus);

  { 3. Keyboard focus -- keyboard-triggered popups (menu key, accel). }
  if FWlKeyboardFocus <> nil then
    Exit(FWlKeyboardFocus);

  { 4. Last resort: first non-popup, non-self window in the list. }
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    Cand := TWaylandWindowInfo(FWlWindowList[i]);
    if (Cand = nil) or (Cand.LCLForm = LCLForm) then Continue;
    if Cand.Toplevel <> nil then Exit(Cand);
  end;
end;

function TCDWidgetSet.WLMenuIndexAt(WI: TWaylandWindowInfo;
  X, Y: LongInt): Integer;
var
  i: Integer;
begin
  Result := -1;
  if (WI = nil) or (WI.MenuHeight <= 0) then Exit;
  if (Y < WI.DecorHeight) or (Y >= WI.DecorHeight + WI.MenuHeight) then Exit;
  for i := 0 to High(WI.MenuRects) do
    if PtInRect(WI.MenuRects[i], Point(X, Y)) then
      Exit(i);
end;

function TCDWidgetSet.WLOpenMenuPopupFor(WI: TWaylandWindowInfo;
  Index: Integer): Boolean;
var
  i: Integer;
  P: TWaylandWindowInfo;
begin
  Result := False;
  if (WI = nil) or (Index < 0) or (FWlWindowList = nil) then Exit;
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    P := TWaylandWindowInfo(FWlWindowList[i]);
    if (P <> nil) and (P <> WI) and (P.Popup <> nil) and P.PopupIsMenu
       and (P.ParentWI = WI) and (P.PopupMenuIndex = Index) then
      Exit(True);
  end;
end;

function TCDWidgetSet.WLComputePopupAnchorRect(LCLForm: TCustomForm;
  ParentWI: TWaylandWindowInfo; out R: TRect): Boolean;
var
  SurfW, SurfH: LongInt;
  Ctrl, C: TWinControl;
  CtrlOrigin, Reported: TPoint;
  ParentMetrics: TWlWindowMetrics;
  HasParentOrigin: Boolean;
  OriginX, OriginY: LongInt;
begin
  { The anchor rect is expressed in the parent *surface's* coordinates,
    while the LCL gives us either parent-client coordinates or -- since
    bridge v2 -- true screen coordinates from ClientToScreen. Two
    corrections:

    1. Add the CSD title bar + menu strip height to Y -- that is the
       exact inverse of the mapping mouse events use when they hand
       parent-client coordinates to the LCL.
    2. Prefer the live pointer position when the parent owns the
       pointer. The LCL computes the popup position in a "screen"
       coordinate space that CustomDrawn on Wayland does not have
       (the compositor never tells a client where its surface sits),
       so the value it hands us can land outside the window -- a
       negative X, for example. Anchoring on the click point is both
       what the user expects and always inside the parent.

    Finally clamp into the parent surface: xdg-shell rejects an anchor
    rectangle that is not inside the parent surface. }
  Result := False;
  if (LCLForm = nil) or (ParentWI = nil) or (ParentWI.LCLForm = nil) then Exit;
  SurfW := ParentWI.LCLForm.Width;
  SurfH := ParentWI.LCLForm.Height + ParentWI.DecorHeight + ParentWI.MenuHeight;
  HasParentOrigin := (ParentWI.Surface <> nil) and
    WLGetWindowMetrics(ParentWI.Surface.Id, ParentMetrics);
  if HasParentOrigin then
  begin
    OriginX := ParentMetrics.content_left;
    OriginY := ParentMetrics.content_top;
    { The LCL form can be wider/taller than the actual Wayland/OHOS
      surface (an invisible menu margin, for example).  Clamp the anchor
      to the real surface reported by the host; otherwise a submenu anchor
      sits outside the parent surface and the child is offset by exactly
      that margin (View -> More showed a 34vp gap).  ShadowMargin=0 keeps
      this in the same coordinate space as R. }
    if (ParentWI.ShadowMargin = 0) and
       (ParentMetrics.content_width > 0) and
       (ParentMetrics.content_width < SurfW) then
      SurfW := ParentMetrics.content_width;
    if (ParentWI.ShadowMargin = 0) and
       (ParentMetrics.content_height > 0) and
       (ParentMetrics.content_height < SurfH) then
      SurfH := ParentMetrics.content_height;
  end
  else if ParentWI.PopupScreenValid then
  begin
    { No host metrics for the parent popup yet, but its compositor
      configure carried the actual screen origin.  Use that so a nested
      menu anchors to the visible parent rather than the requested
      (possibly flipped/slid) position. }
    OriginX := ParentWI.PopupScreenLeft;
    OriginY := ParentWI.PopupScreenTop;
    HasParentOrigin := True;
  end
  else
  begin
    OriginX := 0;
    OriginY := 0;
  end;

  if FWlHasNextPopupAnchor then
  begin
    { The caller knows the owner rectangle (menu entry / combobox), so use
      it directly. One-shot: a later popup that doesn't set it must not
      inherit this anchor. }
    R := FWlNextPopupAnchor;
    FWlHasNextPopupAnchor := False;
  end
  else
  begin
    { Library popups (TyControls TTyDropdownPopup / TTyMenuPopup) do not use
      FWlNextPopupAnchor.  The popup form's Left/Top is where the library
      wanted the popup, but both it and LCL's ClientToScreen carry the same
      stale FBoundsRealized delta for nested panels (TTyPanel, menu bar).
      Subtract the anchor control's *reported* screen origin and add its
      *current* form-client origin: the shared delta cancels and the popup
      lands at the control/cell without class-name or pointer heuristics.
      Since ClientToScreen now includes the parent content origin on both
      sides, that origin cancels here as well -- no extra adjustment. }
    Ctrl := nil;
    if (FWlPointerFocus = ParentWI) and (ParentWI.LCLForm <> nil) then
      Ctrl := FindControlWhichReceivedEvent(ParentWI.LCLForm, ParentWI.Children,
        FWlPointerX, FWlPointerY - ParentWI.DecorHeight - ParentWI.MenuHeight);
    if Ctrl <> nil then
    begin
      CtrlOrigin := Point(0, 0);
      C := Ctrl;
      while (C <> nil) and (C <> ParentWI.LCLForm) do
      begin
        Inc(CtrlOrigin.X, C.Left);
        Inc(CtrlOrigin.Y, C.Top);
        C := C.Parent;
      end;
      Reported := Ctrl.ClientToScreen(Point(0, 0));
      R.Left := CtrlOrigin.X + (LCLForm.Left - Reported.X);
      R.Top  := CtrlOrigin.Y + (LCLForm.Top - Reported.Y);
      { ClientToScreen (and therefore the popup form's Left/Top) uses the
        window-origin + LCL-client space: it does not include the CSD
        title strip or the self-drawn menu strip.  The positioner wants
        parent-surface coordinates, so add that chrome exactly once here.
        The fallback branch below already does the same. }
      Inc(R.Top, ParentWI.DecorHeight + ParentWI.MenuHeight);
      { A dropdown's left edge is the control's left edge (delta 0), and it
        should be at least as wide as the control.  A submenu/menu cell is
        offset from the control origin; using the whole parent menu view
        width there would widen the submenu to the parent width and let
        SLIDE_X pull it sideways.  Keep those anchors one pixel wide. }
      if Abs(LCLForm.Left - Reported.X) <= 1 then
        R.Right := R.Left + Max(Ctrl.Width, 1)
      else
        R.Right := R.Left + 1;
      R.Bottom := R.Top + 1;
    end
    else
    begin
      { Fallback: LCL popup coordinates are now screen pixels (form-local
        before v2), so remove the parent content origin to get surface
        coordinates, then add the CSD title bar + menu strip (the inverse
        of the mapping mouse events use before handing coordinates to the
        LCL). }
      R.Left := LCLForm.Left - OriginX;
      R.Top  := LCLForm.Top - OriginY + ParentWI.DecorHeight + ParentWI.MenuHeight;
      R.Right  := R.Left + 1;
      R.Bottom := R.Top + 1;
    end;
  end;

  if R.Left < 0 then R.Left := 0 else if R.Left > SurfW - 1 then R.Left := SurfW - 1;
  if R.Top  < 0 then R.Top  := 0 else if R.Top  > SurfH - 1 then R.Top  := SurfH - 1;
  { xdg-shell requires the whole anchor rectangle to stay inside the
    parent surface, not just its top-left corner.  A right/bottom edge
    past SurfW/SurfH can make strict compositors reject the popup or
    offset it by the overhang. }
  if R.Right > SurfW then R.Right := SurfW;
  if R.Bottom > SurfH then R.Bottom := SurfH;
  if R.Right <= R.Left then R.Right := Min(SurfW, R.Left + 1);
  if R.Bottom <= R.Top then R.Bottom := Min(SurfH, R.Top + 1);
  { Everything above is window-relative; the positioner wants parent
    *surface* coordinates, and the surface starts at the shadow ring. }
  if ParentWI.ShadowMargin > 0 then
  begin
    Inc(R.Left, ParentWI.ShadowMargin);
    Inc(R.Right, ParentWI.ShadowMargin);
    Inc(R.Top, ParentWI.ShadowMargin);
    Inc(R.Bottom, ParentWI.ShadowMargin);
  end;
  Result := True;
end;

procedure TCDWidgetSet.WLCreatePopupForWindow(WI, ParentWI: TWaylandWindowInfo;
  const Anchor: TRect);
var
  Pos: TXdgPositioner;
  IsTooltip: Boolean;
  i: Integer;
begin
  if (WI = nil) or (ParentWI = nil) or (FXdgWmBase = nil) then Exit;

  { Classify a drop-down anchored on the owner's self-drawn menu strip.
    Both the Alt+accelerator path (LCL's menu tracker) and the direct click
    path land here; neither sets a marker, so derive it from the anchor
    geometry: menu entries anchor at the strip's bottom edge with a
    one-pixel-tall rectangle. }
  WI.PopupIsMenu := False;
  WI.PopupMenuIndex := -1;
  if (ParentWI.LCLForm <> nil) and (ParentWI.MenuHeight > 0)
     and ((Anchor.Bottom - Anchor.Top) <= 1)
     and (Abs((Anchor.Top - ParentWI.ShadowMargin) -
              (ParentWI.DecorHeight + ParentWI.MenuHeight))
          <= ParentWI.MenuHeight) then
    for i := 0 to High(ParentWI.MenuRects) do
      if (Anchor.Left - ParentWI.ShadowMargin >= ParentWI.MenuRects[i].Left)
         and (Anchor.Left - ParentWI.ShadowMargin < ParentWI.MenuRects[i].Right) then
      begin
        WI.PopupIsMenu := True;
        WI.PopupMenuIndex := i;
        Break;
      end;
  WI.PopupFromHover := FWlInPointerMove;

  { A drop-down that is narrower than the control it belongs to looks
    broken; the anchor rect carries that control's width. Widen the popup
    form before the positioner snapshots its size. }
  if (WI.LCLForm <> nil) and ((Anchor.Right - Anchor.Left) > WI.LCLForm.Width) then
    WI.LCLForm.Width := Anchor.Right - Anchor.Left;

  IsTooltip := (WI.LCLForm <> nil) and (WI.LCLForm is THintWindow);
  if not IsTooltip then
    FWlAltHeld := False;

  { Tooltip-safety invariant (rule (1)): a tooltip is always a leaf in
    the popup chain. Before opening any non-tooltip popup, dismiss the
    currently-active tooltip so the new popup never becomes its
    sibling -- xdg_shell would later return a "destroy popup with
    children" protocol error if the tooltip outlived its original
    parent. The .Hide call routes through ShowHide -> WLTeardownPopup
    which clears FWlActiveTooltip. }
  if (not IsTooltip) and (FWlActiveTooltip <> nil) then
  begin
    if FWlActiveTooltip.LCLForm <> nil then
      FWlActiveTooltip.LCLForm.Hide;
    FWlActiveTooltip := nil;
  end;

  Pos := FXdgWmBase.CreatePositioner;
  Pos.SetSize(Max(1, WI.LCLForm.Width), Max(1, WI.LCLForm.Height));
  { The popup surface has no CSD shadow ring on OHOS; the soft shadow is
    supplied by the window manager. Content and geometry both start at (0,0),
    so no offset is needed to align the visible menu with the anchor. }
  Pos.SetOffset(-WL_CSD_POPUP_SHADOW_LT, -WL_CSD_POPUP_SHADOW_LT);
  Pos.SetAnchorRect(Anchor.Left, Anchor.Top,
                    Max(1, Anchor.Right - Anchor.Left),
                    Max(1, Anchor.Bottom - Anchor.Top));
  Pos.SetAnchor (XDG_POSITIONER_ANCHOR_BOTTOM_LEFT);
  Pos.SetGravity(XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT);
  Pos.SetConstraintAdjustment(
    XDG_POSITIONER_CONSTRAINT_FLIP_Y or
    XDG_POSITIONER_CONSTRAINT_SLIDE_X);

  WI.Popup := WI.XdgSurf.GetPopup(ParentWI.XdgSurf, Pos);
  WI.Popup.OnConfigure := @WLHandlePopupConfigure;
  WI.Popup.OnDone      := @WLHandlePopupDone;

  if WaylandTrace then Trace(' popup',
    Format('create popup=%p parent=%p anchor=(%d,%d) size=%dx%d',
      [Pointer(WI.Popup), Pointer(ParentWI.XdgSurf),
       Anchor.Left, Anchor.Top, WI.LCLForm.Width, WI.LCLForm.Height]));

  { No xdg_popup.grab. The LCL opens dropdowns and menus from the
    pointer-button RELEASE handler, and mutter only accepts a grab while
    the button that produced the serial is still held
    (meta_wayland_seat_can_popup). Handing it a press serial after that
    press ended makes mutter drop the grab and dismiss the popup a few
    milliseconds after it maps -- the dropdown visibly flickers in and
    out and can never be clicked. Outside-clicks are dismissed
    client-side in WLHandlePointerButton instead, which also covers
    clicks on our own windows (mutter only sends popup_done for
    cross-client clicks). }
  if (not IsTooltip) and (FWlSeat <> nil) and (FWlLastPressSerial <> 0)
     and (GetEnvironmentVariable('WL_POPUP_GRAB') = '1') then
  begin
    if WaylandTrace then Trace(' popup',
      Format('grab seat=%p serial=%u', [Pointer(FWlSeat), FWlLastPressSerial]));
    WI.Popup.Grab(FWlSeat, FWlLastPressSerial);
  end;

  if IsTooltip then
    FWlActiveTooltip := WI;

  { Compositor took its own snapshot of the positioner state at
    GetPopup; we don't need our handle anymore. }
  Pos.DestroyRequest;
end;

procedure TCDWidgetSet.WLHandlePopupConfigure(Sender: TXdgPopup;
  X, Y, W, H: LongInt);
var
  i: Integer;
  WI: TWaylandWindowInfo;
  PM: TWlWindowMetrics;
begin
  if FWlWindowList = nil then Exit;
  if WaylandTrace then Trace(' popup', Format('configure x=%d y=%d w=%d h=%d', [X, Y, W, H]));
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.Popup = Sender) then
    begin
      { A popup has no separate xdg_surface.configure-paint gate: the
        xdg_popup.configure IS the map event, so mark it ready here.
        Without this the paint loop skips the popup forever. }
      WI.HasConfigure := True;
      { Remember the compositor-chosen position.  X/Y are relative to the
        parent's window geometry; add the parent content origin to get the
        screen position used by nested popup anchors. }
      if (WI.ParentWI <> nil) and (WI.ParentWI.Surface <> nil) and
         WLGetWindowMetrics(WI.ParentWI.Surface.Id, PM) then
      begin
        WI.PopupScreenLeft := PM.content_left + X;
        WI.PopupScreenTop  := PM.content_top + Y;
        WI.PopupScreenValid := True;
      end
      else
        WI.PopupScreenValid := False;
      { If the compositor chose a different size (shouldn't happen
        without resize_x|y in our constraint mask, but defensive),
        push it to the LCL form so the layout follows. }
      if (W > 0) and (H > 0) and (WI.LCLForm <> nil)
         and ((WI.LCLForm.Width <> W) or (WI.LCLForm.Height <> H)) then
        WI.LCLForm.SetBounds(WI.LCLForm.Left, WI.LCLForm.Top, W, H);
      WI.PendingDraw := True;
      Exit;
    end;
  end;
end;

procedure TCDWidgetSet.WLHandlePopupDone(Sender: TXdgPopup);
var
  i: Integer;
  WI: TWaylandWindowInfo;
begin
  if FWlWindowList = nil then Exit;
  if WaylandTrace then Trace(' popup', 'popup_done (dismissed by compositor)');
  for i := 0 to FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(FWlWindowList[i]);
    if (WI <> nil) and (WI.Popup = Sender) then
    begin
      WI.ShouldClose := True;
      { Hide rather than LCLSendCloseQueryMsg: CloseQuery only asks "may
        I close?", it doesn't actually act. Hide flips Visible to False
        which routes through ShowHide(visible=False) into
        WLTeardownPopup -- the same path Self.Close from
        HandleItemClick uses. }
      if WI.LCLForm <> nil then WI.LCLForm.Hide;
      Exit;
    end;
  end;
end;

function CDWaylandKeepFocusForPopup(AForm: TCustomForm): Boolean;
var
  Active: TCustomForm;
  WI: TWaylandWindowInfo;
begin
  Result := False;
  if Screen = nil then Exit;
  Active := Screen.ActiveForm;
  if (Active = nil) or (Active = AForm) or (Active.Handle = 0) then Exit;
  WI := TWaylandWindowInfo(Active.Handle);
  if (WI = nil) or (WI.Popup = nil) then Exit;
  { The LCL's own popups (TCDPopUpMenuForm, hint windows) expect the normal
    mouse-down focus handoff and close on deactivate.  Only library popups
    (TyControls menu/dropdown: borderless + stay-on-top + never in the
    taskbar) need their just-granted focus preserved. }
  Result := (Active.ClassName <> 'TCDPopUpMenuForm')
    and (not (Active is THintWindow))
    and (Active.BorderStyle = bsNone)
    and (Active.FormStyle = fsStayOnTop)
    and (Active.ShowInTaskBar = stNever);
end;
