{%MainUnit customdrawnwsforms.pp}
{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }

{ TCDWSCustomForm -- Wayland host implementation. }

{ Remove a NAME=VALUE entry from the process env. Walks BaseUnix.envp
  (which is the kernel-provided env array, exposed by FPC's RTL via
  the symbol operatingsystem_parameter_envp -- no libc) and unlinks
  the matching slot by shifting later entries down. }
procedure WLUnsetEnv(const Name: AnsiString);
var
  i, j, NameLen: Integer;
  Entry: PAnsiChar;
  Match: Boolean;
begin
  if envp = nil then Exit;
  NameLen := Length(Name);
  i := 0;
  while envp[i] <> nil do
  begin
    Entry := envp[i];
    Match := True;
    for j := 1 to NameLen do
      if Entry[j - 1] <> Name[j] then
      begin
        Match := False;
        Break;
      end;
    if Match and (Entry[NameLen] = '=') then
    begin
      { Shift later entries down by one slot, including the trailing nil. }
      j := i;
      while envp[j] <> nil do
      begin
        envp[j] := envp[j + 1];
        Inc(j);
      end;
      Exit;
    end;
    Inc(i);
  end;
end;

{ CSD/menu chrome used to be drawn at 96 DPI.  With the client now working
  in physical pixels, scale those fixed design-time values by the real PPI so
  the title bar, buttons and menu strip keep their physical size. }
function WLScalePx(AValue: Integer): Integer; inline;
begin
  Result := MulDiv(AValue, Screen.PixelsPerInch, 96);
  if (AValue > 0) and (Result <= 0) then Result := 1;
end;

{ Whether the form is user-resizable.  BorderStyle is not enough on this
  widgetset: TyControls' TTyForm always reports bsNone (it paints its own
  title bar) but exposes a published Resizable property.  Fixed-size means
  "host as an OHOS subwindow"; a resizable form must be a real main window
  even when its BorderStyle is bsNone.  Plain LCL forms have no Resizable
  property, so bsSizeable remains the correct test for them. }
function WLFormIsResizable(AForm: TCustomForm): Boolean;
var
  PI: PPropInfo;
begin
  Result := False;
  if AForm = nil then Exit;
  PI := GetPropInfo(AForm, 'Resizable');
  if PI <> nil then
    Result := GetOrdProp(AForm, PI) <> 0
  else
    Result := AForm.BorderStyle = bsSizeable;
end;

{ Whether this form offers a maximize button (so the OHOS host may keep it as
  a real main window when SECONDARY_WINDOW_USE_MAIN_ABILITY is on).  Mirrors
  the widgetset chrome policy:
  - TyControls TTyForm exposes published Resizable and BorderIcons, and the
    optional TitleBar.ShowMaximize switch gates the maximize button;
  - a plain LCL form offers maximize only for bsSizeable and biMaximize.
  Windows that cannot maximize are hosted as OHOS subwindows + enableDrag so
  they still resize by edge drag without needing a separate main window. }
function WLFormAllowsMaximize(AForm: TCustomForm): Boolean;
var
  PI: PPropInfo;
  TB: TObject;
begin
  Result := False;
  if AForm = nil then Exit;
  if not (biMaximize in AForm.BorderIcons) then Exit;
  PI := GetPropInfo(AForm, 'Resizable');
  if PI <> nil then
  begin
    if GetOrdProp(AForm, PI) = 0 then Exit;
    TB := GetObjectProp(AForm, 'TitleBar');
    if TB <> nil then
    begin
      PI := GetPropInfo(TB, 'ShowMaximize');
      if (PI <> nil) and (GetOrdProp(TB, PI) = 0) then Exit;
    end;
  end
  else if AForm.BorderStyle <> bsSizeable then
    Exit;
  Result := True;
end;

{ Decor flags passed through WLRequestHostWindowDecor:
  bit0 = csd (BorderStyle = bsNone, app paints its own title bar),
  bit1 = maximize button NOT allowed (0 means allowed, which keeps an older
  client that only sends 0/1 compatible with the new host). }
function WLFormDecorFlags(AForm: TCustomForm; ACSD: Boolean): LongInt;
begin
  Result := Ord(ACSD);
  if not WLFormAllowsMaximize(AForm) then
    Result := Result or 2;
end;

{ The Wayland surface is client + CSD title bar + self-drawn menu strip.
  MenuHeight is recomputed on every paint and DecorHeight can change at
  runtime (BorderStyle), so tell the host when that chrome total changes.
  Keeping the LCL client height unchanged means the configure that follows
  subtracts the same chrome and the content does not jump. }
procedure WLApplyChromeHeight(WI: TWaylandWindowInfo);
var
  NewW, NewH: LongInt;
begin
  if (WI = nil) or (WI.LCLForm = nil) or (WI.Surface = nil) or
     (WI.Toplevel = nil) or (WI.Popup <> nil) then Exit;
  NewW := WI.LCLForm.Width;
  NewH := WI.LCLForm.Height + WI.DecorHeight + WI.MenuHeight;
  if (NewW <= 0) or (NewH <= 0) then Exit;
  if not WI.HostSizeSent then
  begin
    WI.PreferredW := NewW;
    WI.PreferredH := NewH;
    Exit;
  end;
  if WI.ApplyingConfigure or WI.Maximized then Exit;
  if (NewW = WI.LastHostW) and (NewH = WI.LastHostH) then Exit;
  WI.LastHostW := NewW;
  WI.LastHostH := NewH;
  WLRequestHostWindowResize(WI.Surface.Id, NewW, NewH);
end;

{ Create a TLazIntfImage/TLazCanvas view over an existing shm slot.

  The view never owns the pixels: freeing it must not unmap the slot.
  AStride must equal AWidth * 4 because TLazIntfImage derives its line
  starts from the width; that holds when the CSD shadow margin is zero
  (the OHOS target).  A nonzero margin keeps the legacy compose path. }
function WLMakeShmView(AData: Pointer; AWidth, AHeight, AStride: LongInt;
  out AImage: TLazIntfImage; out ACanvas: TLazCanvas): Boolean;
var
  Raw: TRawImage;
begin
  AImage := nil;
  ACanvas := nil;
  Result := False;
  if (AData = nil) or (AWidth <= 0) or (AHeight <= 0) then Exit;
  if AStride <> AWidth * 4 then Exit;

  Raw.Init;
  Raw.Description.Init_BPP32_B8G8R8A8_BIO_TTB(AWidth, AHeight);
  Raw.Data := PByte(AData);
  Raw.DataSize := PtrUInt(AStride) * PtrUInt(AHeight);

  AImage := TLazIntfImage.Create(Raw, False);
  ACanvas := TLazCanvas.Create(AImage);
  ACanvas.ImageFormat := clfBGRA32;
  Result := True;
end;

{ Keep WI.Image / WI.Canvas pointing at the current slot's client area.
  Recreate only when the slot pointer or the size changed. }
function WLEnsureClientView(WI: TWaylandWindowInfo;
  AData: Pointer; AWidth, AHeight: LongInt): Boolean;
begin
  Result := False;
  if (WI = nil) or (AData = nil) or (AWidth <= 0) or (AHeight <= 0) then Exit;
  if (WI.Image <> nil) and (WI.ImageData = AData) and
     (WI.Image.Width = AWidth) and (WI.Image.Height = AHeight) then
    Exit(True);

  FreeAndNil(WI.Canvas);
  FreeAndNil(WI.Image);
  WI.ImageData := nil;
  if not WLMakeShmView(AData, AWidth, AHeight, AWidth * 4,
                       WI.Image, WI.Canvas) then Exit;
  WI.ImageData := AData;
  Result := True;
end;

procedure WLFreeSlotView(WI: TWaylandWindowInfo);
begin
  if WI = nil then Exit;
  FreeAndNil(WI.Canvas);
  FreeAndNil(WI.Image);
  WI.ImageData := nil;
end;

{ Allocate (or re-allocate) the wl_shm pool.

  ADirect=True creates a single slot and the paint path draws the whole
  surface (client + CSD chrome) straight into it.  ADirect=False keeps
  the two-slot legacy path for surfaces with a non-zero shadow ring.
  Idempotent for an unchanged size and mode. }
class function TCDWSCustomForm.WLEnsurePool(WI: TWaylandWindowInfo;
  AWidth, AHeight: LongInt; ADirect: Boolean): Boolean;
var
  Stride: LongInt;
  SlotSize, TotalSize: PtrInt;
  Fd: cint;
  Data: Pointer;
  i, SlotCount: Integer;
begin
  Result := False;
  if (WI = nil) or (AWidth <= 0) or (AHeight <= 0) then Exit;

  if (WI.PoolBuffers[0] <> nil) and
     (WI.PoolWidth = AWidth) and (WI.PoolHeight = AHeight) and
     (WI.PoolDirect = ADirect) then
    Exit(True);

  { The client may drop its own mapping/buffers even while the compositor
    still has a frame in flight: the C++ side pins the server mapping with
    wl_shm_buffer_ref_pool until the GL upload is done. }
  WLFreeSlotView(WI);

  if WI.PoolData <> nil then
  begin
    FpMUnMap(WI.PoolData, WI.PoolSize);
    WI.PoolData := nil;
  end;
  for i := Low(WI.PoolBuffers) to High(WI.PoolBuffers) do
    if WI.PoolBuffers[i] <> nil then
    begin
      WI.PoolBuffers[i].DestroyRequest;
      WI.PoolBuffers[i] := nil;
    end;
  if WI.Pool <> nil then
  begin
    WI.Pool.DestroyRequest;
    WI.Pool := nil;
  end;

  Stride := AWidth * 4;
  SlotSize := PtrInt(Stride) * PtrInt(AHeight);
  if ADirect then SlotCount := 1 else SlotCount := 2;
  TotalSize := SlotCount * SlotSize;
  { Several buffers can carve one pool at different offsets, so a single
    fd/mapping is enough for both the direct and the double-buffered path. }
  Fd := AllocateAnonymousFile(TotalSize);
  Data := FpMMap(nil, TotalSize, PROT_READ or PROT_WRITE, MAP_SHARED, Fd, 0);
  if PtrUInt(Data) = High(PtrUInt) then
  begin
    FpClose(Fd);
    raise Exception.CreateFmt('mmap failed (errno=%d)', [fpgeterrno]);
  end;

  WI.Pool := CDWidgetset.FWlShm.CreatePool(Fd, TotalSize);
  for i := Low(WI.PoolBuffers) to High(WI.PoolBuffers) do
  begin
    WI.PoolFree[i] := True;
    WI.PoolBuffers[i] := nil;
  end;
  for i := 0 to SlotCount - 1 do
  begin
    WI.PoolBuffers[i] := WI.Pool.CreateBuffer(i * SlotSize, AWidth, AHeight,
      Stride, WL_SHM_FORMAT_ARGB8888);
    WI.PoolFree[i] := True;
    { Track release so a slot is only rewritten once the compositor is done
      with it; without this, the next frame would collide with the upload. }
    if WI.PoolBuffers[i] <> nil then
      WI.PoolBuffers[i].OnRelease := @WI.WLPoolBufferReleased;
  end;
  CDWidgetset.FWlDisplay.Connection.Flush;
  FpClose(Fd);

  WI.PoolData     := Data;
  WI.PoolSlotSize := SlotSize;
  WI.PoolSize     := TotalSize;
  WI.PoolWidth    := AWidth;
  WI.PoolHeight   := AHeight;
  WI.PoolStride   := Stride;
  WI.PoolDirect   := ADirect;
  WI.PoolSlot     := -1;
  WI.PoolSkipCount := 0;
  { A fresh mapping holds no previous frame: repaint the background and all
    controls on the next paint, and force a full-surface damage even when
    the geometry happens to be unchanged. }
  WI.LastBgValid := False;
  WI.NeedsFullPaint := True;
  WI.PrevFrameSize := 0;
  Result := True;
end;

{ Fill the margin of the composed surface with the drop-shadow ring.

  The pixels are written straight into the BGRA image instead of going
  through TLazCanvas: the ring must carry nothing but black plus an alpha
  level, and a canvas fill would blend into whatever the freshly created
  image happens to hold. Alpha ramps from the outermost pixel (almost
  transparent) towards the window edge (darkest), which is what makes the
  ring read as a shadow rather than a frame. }
procedure WLFillShadowRing(Img: TLazIntfImage; SW, SH, ML, MR, AMaxAlpha: LongInt);
const
  ShadowMinAlpha = 4;
var
  X, Y, DX, DY, D, M, T, A: LongInt;
  P: PLongWord;
begin
  if Img = nil then Exit;
  if (SW <= 0) or (SH <= 0) then Exit;
  { A disabled shadow must leave the margin fully transparent instead of
    painting the minimum 4/255 haze. The surface keeps its size so the
    compositor's configure math stays unchanged. }
  if AMaxAlpha <= 0 then
  begin
    for Y := 0 to SH - 1 do
      FillChar(Img.GetDataLineStart(Y)^, SW * 4, 0);
    Exit;
  end;
  if ((ML <= 0) and (MR <= 0)) then Exit;
  if (SW <= ML + MR) or (SH <= ML + MR) then Exit;
  for Y := 0 to SH - 1 do
  begin
    P := PLongWord(Img.GetDataLineStart(Y));
    for X := 0 to SW - 1 do
    begin
      if X < ML then
        DX := ML - X
      else if X >= SW - MR then
        DX := X - (SW - MR) + 1
      else
        DX := 0;
      if Y < ML then
        DY := ML - Y
      else if Y >= SH - MR then
        DY := Y - (SH - MR) + 1
      else
        DY := 0;
      if (DX = 0) and (DY = 0) then Continue;
      if DY > DX then D := DY else D := DX;
      { D is 1 for the pixel touching the window and equals the local margin
        at the outer edge. Which margin is local depends on the side: the
        ring is asymmetric, so the ramp is normalised against ML on the
        left/top and against MR on the right/bottom. }
      if (X >= SW - MR) or (Y >= SH - MR) then M := MR else M := ML;
      if M <= 0 then Continue;
      T := (M - D + 1) * 256 div M;
      if T < 0 then T := 0;
      if T > 256 then T := 256;
      { The ramp is quadratic on purpose: a linear one reads as a hard
        1px line followed by a barely visible haze, while the squared
        falloff mimics a blurred edge and keeps the window outline crisp
        against a light desktop. }
      A := ShadowMinAlpha + ((AMaxAlpha - ShadowMinAlpha) * T * T) div (256 * 256);
      if A < ShadowMinAlpha then A := ShadowMinAlpha;
      if A > 255 then A := 255;
      P[X] := LongWord(A) shl 24;
    end;
  end;
end;

{ Draw the optional solid border on the outermost pixels of the window
  content. The border is part of the window geometry (it does not enlarge
  the surface), so it stays visible and clickable even when the compositor
  draws no CSD shadow ring. The color is $AARRGGBB, matching the BGRA
  pixels the rest of the surface uses. }
procedure WLFillSolidBorder(Img: TLazIntfImage; SW, SH, ML, MR, W, H,
  BorderWidth: LongInt; Color: LongWord);
var
  X, Y, X0, Y0, X1, Y1, BW: LongInt;
  P: PLongWord;
begin
  if Img = nil then Exit;
  if (W <= 0) or (H <= 0) then Exit;
  BW := BorderWidth;
  if BW <= 0 then Exit;
  if BW > (W div 2) then BW := W div 2;
  if BW > (H div 2) then BW := H div 2;
  if BW <= 0 then Exit;
  X0 := ML;
  Y0 := ML;
  X1 := ML + W - 1;
  Y1 := ML + H - 1;
  if (X0 < 0) or (Y0 < 0) or (X1 >= SW) or (Y1 >= SH) then Exit;
  { Horizontal bands. }
  for Y := 0 to BW - 1 do
  begin
    P := PLongWord(Img.GetDataLineStart(Y0 + Y));
    for X := X0 to X1 do P[X] := Color;
    P := PLongWord(Img.GetDataLineStart(Y1 - Y));
    for X := X0 to X1 do P[X] := Color;
  end;
  { Vertical bands, corners included -- harmless to paint them twice. }
  for Y := Y0 to Y1 do
  begin
    P := PLongWord(Img.GetDataLineStart(Y));
    for X := 0 to BW - 1 do
    begin
      P[X0 + X] := Color;
      P[X1 - X] := Color;
    end;
  end;
end;

{ Copy the client image over the shadow image and make it fully opaque.

  The source is the LCL's own form image: pixels the LCL never painted keep
  whatever alpha the freshly allocated image had (zero, in practice), and
  with an ARGB buffer those would punch transparent holes into the window.
  Forcing alpha to $FF while copying is one pass over the frame, and it also
  is the copy itself -- no separate fix-up loop. }
procedure WLBlitOpaque(Src, Dst: TLazIntfImage; DX, DY, W, H: LongInt);
var
  X, Y: LongInt;
  SRow, DRow: PLongWord;
begin
  if (Src = nil) or (Dst = nil) then Exit;
  for Y := 0 to H - 1 do
  begin
    SRow := PLongWord(Src.GetDataLineStart(Y));
    DRow := PLongWord(Dst.GetDataLineStart(Y + DY));
    Inc(DRow, DX);
    for X := 0 to W - 1 do
      DRow[X] := SRow[X] or $FF000000;
  end;
end;


{ Push the window rectangle as the surface's input region, so pointer
  events never land on the shadow ring. Cached: every update costs a
  wl_region object plus three requests, and the geometry only changes when
  the window is resized or the ring appears/disappears. }
procedure WLUpdateInputRegion(WI: TWaylandWindowInfo; M, W, H: LongInt);
var
  Reg: TWaylandRegion;
begin
  if (WI = nil) or (WI.Surface = nil) then Exit;
  if WI.InputRegionSet and (WI.InputRegionM = M)
     and (WI.InputRegionW = W) and (WI.InputRegionH = H) then Exit;
  Reg := CDWidgetSet.FWlCompositor.CreateRegion;
  if Reg = nil then Exit;
  Reg.Add(M, M, W, H);
  WI.Surface.SetInputRegion(Reg);
  Reg.DestroyRequest;
  WI.InputRegionSet := True;
  WI.InputRegionM := M;
  WI.InputRegionW := W;
  WI.InputRegionH := H;
end;

{ Phase-2 client-side profile: split the panel paint wall time into the LCL
  form render, full-surface composition, damage diff/copy, and commit.  This
  runs alongside profile paint and resets every 60 paints. }
var
  WLWlPaintFrames: LongInt = 0;
  WLWlPaintWait: QWord = 0;
  WLWlPaintRender: QWord = 0;
  WLWlPaintCompose: QWord = 0;
  WLWlPaintDiff: QWord = 0;
  WLWlPaintCommit: QWord = 0;
  WLWlPaintTotal: QWord = 0;
  WLWlSmallLogs: LongInt = 0;

procedure WLWlDiag(const S: string);
var
  F: Text;
  FN: string;
begin
  FN := GetEnvironmentVariable('HOME');
  if FN = '' then Exit;
  FN := IncludeTrailingPathDelimiter(FN) + 'lcldiag.log';
  try
    AssignFile(F, FN);
    if FileExists(FN) then Append(F) else Rewrite(F);
    try
      WriteLn(F, S);
    finally
      CloseFile(F);
    end;
  except
  end;
end;

procedure WLProfileWlPaint(AWaitMs, ARenderMs, AComposeMs, ADiffMs,
  ACommitMs, ATotalMs: QWord; ADmgW, ADmgH: LongInt; ASmall: Boolean);
begin
  if ASmall and (WLWlSmallLogs < 10) then
  begin
    WLWlDiag(Format('profile wlpaint small dmg=%dx%d render=%dms compose=%dms diff=%dms commit=%dms total=%dms',
      [ADmgW, ADmgH, ARenderMs, AComposeMs, ADiffMs, ACommitMs, ATotalMs]));
    Inc(WLWlSmallLogs);
  end;
  Inc(WLWlPaintFrames);
  Inc(WLWlPaintWait, AWaitMs);
  Inc(WLWlPaintRender, ARenderMs);
  Inc(WLWlPaintCompose, AComposeMs);
  Inc(WLWlPaintDiff, ADiffMs);
  Inc(WLWlPaintCommit, ACommitMs);
  Inc(WLWlPaintTotal, ATotalMs);
  if WLWlPaintFrames >= 60 then
  begin
    WLWlDiag(Format('profile wlpaint wait=%dms render=%dms compose=%dms diff=%dms commit=%dms total=%dms dmg=%dx%d',
      [WLWlPaintWait div QWord(WLWlPaintFrames),
       WLWlPaintRender div QWord(WLWlPaintFrames),
       WLWlPaintCompose div QWord(WLWlPaintFrames),
       WLWlPaintDiff div QWord(WLWlPaintFrames),
       WLWlPaintCommit div QWord(WLWlPaintFrames),
       WLWlPaintTotal div QWord(WLWlPaintFrames),
       ADmgW, ADmgH]));
    WLWlPaintFrames := 0;
    WLWlPaintWait := 0;
    WLWlPaintRender := 0;
    WLWlPaintCompose := 0;
    WLWlPaintDiff := 0;
    WLWlPaintCommit := 0;
    WLWlPaintTotal := 0;
  end;
end;

{ Paint the form into the shm buffer, then attach + damage + commit.
  The composed surface is the window plus, for decorated toplevels, a
  transparent shadow ring around it. }
class procedure TCDWSCustomForm.WLSyncHostState;
var
  i: Integer;
  WI: TWaylandWindowInfo;
  M: TWlWindowMetrics;
  NewLeft, NewTop: LongInt;
  MaxNow: Boolean;
begin
  if (CDWidgetset = nil) or (CDWidgetset.FWlWindowList = nil) then Exit;
  for i := 0 to CDWidgetset.FWlWindowList.Count - 1 do
  begin
    WI := TWaylandWindowInfo(CDWidgetset.FWlWindowList[i]);
    if (WI = nil) or (WI.LCLForm = nil) or (WI.Surface = nil) or
       (WI.Toplevel = nil) or (WI.Popup <> nil) or WI.ApplyingConfigure then
      Continue;
    if not WLGetWindowMetrics(WI.Surface.Id, M) then
      Continue;

    MaxNow := M.maximized <> 0;
    if WI.Maximized <> MaxNow then
    begin
      { Keep the widgetset state only.  Assigning LCL WindowState here
        re-enters ShowWindow during the host configure and produced a
        zoomed/clipped frame on OHOS; internal WI.Maximized is enough for
        SetBounds, shadowing and configure bookkeeping. }
      WI.Maximized := MaxNow;
      WI.PendingDraw := True;
    end;

    { An LCL-initiated move is still in flight; do not pull the form back
      to the stale host rect. }
    if WI.HasPendingMove or (GetTickCount64 < WI.IgnoreHostPosUntil) then
      Continue;

    NewLeft := M.content_left;
    NewTop  := M.content_top;
    if (WI.LCLForm.Left <> NewLeft) or (WI.LCLForm.Top <> NewTop) then
    begin
      WI.ApplyingHostPosition := True;
      try
        WI.LastMoveLeft := NewLeft;
        WI.LastMoveTop  := NewTop;
        WI.LCLForm.SetBounds(NewLeft, NewTop,
          WI.LCLForm.Width, WI.LCLForm.Height);
      finally
        WI.ApplyingHostPosition := False;
      end;
      WI.PendingDraw := True;
    end;
  end;
end;

class procedure TCDWSCustomForm.WLPaintForm(WI: TWaylandWindowInfo);
var
  W, HClient, HTotal, Y, BtnSize, BtnTop, BtnU: LongInt;
  M, MRB, SW, SH, ShadowAlpha, BorderW: LongInt;
  BorderColor: LongWord;
  MenuFontPx: LongInt;
  MenuAscent: LongInt;
  FpcMenuFont: EasyLazFreeType.TFreeTypeFont;
  SrcImage: TLazIntfImage;
  ShotPath: String;
  ShotTemp: String;
  OuterCanvas: TLazCanvas;
  RowBytes: LongInt;
  FrameBytes: PtrInt;
  SrcRow, DstRow, DstBase, PrevRow: PByte;
  Slot: Integer;
  NeedFull: Boolean;
  HasPrev: Boolean;
  Direct: Boolean;
  RowChanged: Boolean;
  ComposeOk: Boolean;
  DmgL, DmgT, DmgR, DmgB, L, R, PL, PR: LongInt;
  FullImage: TLazIntfImage;
  FullCanvas: TLazCanvas;
  LF: TLogFont;
  FontPath: string;
  BtnRect: TRect;
  TitleBG: TFPColor;
  MenuTop, MenuX, MenuIdx, MenuW, MenuTextTop, MenuTextH: LongInt;
  MenuCap: string;
  Style: TWlFontStyle;
  TStart, TWait, TRender, TCompose, TDiff, TEnd: QWord;
  DmgW, DmgH: LongInt;
  DrawBg: Boolean;
  {$IFDEF WLDIAG_TEXTSHAKE}
  DiagPaintBefore: LongInt;
  DiagTextBefore: LongInt;
  DiagInkBefore: LongInt;
  {$ENDIF}
  IsDialog: Boolean;
begin
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  TStart := GetTickCount64;

  { Presentation pacing. wl_surface.frame asks the compositor to say when it
    can take the next frame. Committing without waiting lets a burst of
    invalidates -- a keystroke plus the caret blink, typically -- land two or
    three frames inside one compositor refresh, and the surface visibly
    alternates between them: that is the flicker. While a request is in
    flight the paint is deferred and re-armed by the done event; the timeout
    only exists so a surface that never receives done (hidden window) cannot
    freeze its content. }
  if WI.FrameCb <> nil then
  begin
    if WI.ResizePending or WI.FrameCb.Done or
       (GetTickCount64 - WI.FrameTick >= 200) then
    begin
      CDWidgetset.FWlDisplay.Unregister(WI.FrameCb);
      FreeAndNil(WI.FrameCb);
      WI.FramePending := False;
    end
    else
    begin
      WI.PendingDraw := True;
      Exit;
    end;
  end;
  TWait := GetTickCount64;

  W := WI.LCLForm.Width;
  HClient := WI.LCLForm.Height;
  if (W <= 0) or (HClient <= 0) then Exit;
  { LCL treats TMainMenu as a native menu bar (TCDWSMenu.CreateHandle
    returns a non-zero handle for it), so nothing ever paints it. Give
    the form its own strip for the menu and refresh its height here, on
    every paint, so a menu assigned after the handle is created is
    picked up on the next draw. The strip is sized from the font the
    entries are drawn with -- a fixed 22 px only fits a 9 pt face and
    clips anything larger. }
  MenuFontPx := Abs(WI.LCLForm.Font.Height);
  if MenuFontPx <= 0 then MenuFontPx := 12;
  MenuAscent := 0;
  if (WI.LCLForm.Menu <> nil) and (WI.LCLForm.Menu.Items.Count > 0) then
  begin
    { Measured with the same rasterizer the entries are drawn with
      (EasyLazFreeType through WLDualTextOut). The fcl-image TFreeTypeFont
      the canvas uses exposes no ascent, and mixing the two renderers is
      what made the chrome and the controls disagree on other machines. }
    FpcMenuFont := EasyLazFreeType.TFreeTypeFont.Create;
    try
      FillChar(LF, SizeOf(LF), 0);
      LF.lfHeight := -MenuFontPx;
      StrPCopy(LF.lfFaceName, 'default');
      FpcMenuFont.Name := CDWidgetSet.BackendGetFontPath(LF, '');
      FpcMenuFont.DPI := Screen.PixelsPerInch;
      FpcMenuFont.Hinted := CDWLFontHinting;
      FpcMenuFont.ClearType := False;
      FpcMenuFont.Quality := grqHighQuality;
      FpcMenuFont.SizeInPoints := MulDiv(MenuFontPx, 72, Screen.PixelsPerInch);
      MenuTextH := Round(FpcMenuFont.TextHeight('Wg'));
      MenuAscent := Round(FpcMenuFont.Ascent);
    finally
      FpcMenuFont.Free;
    end;
    WI.MenuHeight := MenuTextH + WLScalePx(8);
  end
  else
  begin
    WI.MenuHeight := 0;
    MenuTextH := 0;
  end;
  { A menu assigned/removed or resized at runtime changes the surface
    height without changing the LCL client height.  Ask the host to
    resize once; the next configure maps back to the same client size. }
  WLApplyChromeHeight(WI);
  HTotal := HClient + WI.DecorHeight + WI.MenuHeight;

  { CSD ring width for this frame. OHOS composites the native surface as
    opaque, so a transparent alpha ring turns into a black frame. Both
    margins are therefore 0 and the soft halo is drawn by the OHOS window
    manager; window_border / popup_border are painted on the content edge
    below. The code keeps the ring machinery for ports that can blend the
    surface alpha. }
  BorderColor := $FF000000;
  BorderW := 0;
  if (WI.Popup <> nil) then
  begin
    M := WL_CSD_POPUP_SHADOW_LT;
    MRB := WL_CSD_POPUP_SHADOW_RB;
    if WLPopupShadowEnabled then
      ShadowAlpha := WL_SHADOW_ALPHA_POPUP
    else
      ShadowAlpha := 0;
    BorderW := WLPopupBorderWidth;
    BorderColor := WLPopupBorderColor;
  end
  else if (WI.Toplevel <> nil) and (WI.DecorHeight > 0) and (not WI.Maximized) then
  begin
    M := WL_CSD_SHADOW_LT;
    MRB := WL_CSD_SHADOW_RB;
    if WLWindowShadowEnabled then
      ShadowAlpha := WL_SHADOW_ALPHA_WINDOW
    else
      ShadowAlpha := 0;
    BorderW := WLWindowBorderWidth;
    BorderColor := WLWindowBorderColor;
  end
  else
  begin
    M := 0;
    MRB := 0;
    ShadowAlpha := 0;
  end;
  WI.ShadowMargin := M;
  WI.ShadowMarginRB := MRB;

  { Publish the form's resizability to the compositor.  A fixed-size form
    is hosted in an OHOS subwindow; a resizable form must become a normal
    main window.  Do not key this off BorderStyle alone: TTyForm uses
    bsNone for its self-drawn title bar while still being resizable.  The
    geometry (W x HTotal) matches SetWindowGeometry below: it includes the
    CSD title bar and menu strip but not the shadow ring. }
  if WI.Toplevel <> nil then
  begin
    if not WLFormIsResizable(WI.LCLForm) then
    begin
      if (WI.LastFixedW <> W) or (WI.LastFixedH <> HTotal) then
      begin
        WI.LastFixedW := W;
        WI.LastFixedH := HTotal;
        WI.Toplevel.SetMinSize(W, HTotal);
        WI.Toplevel.SetMaxSize(W, HTotal);
        if WaylandTrace then
          Trace('  resize', Format('fixed size %dx%d', [W, HTotal]));
      end;
    end
    else if (WI.LastFixedW <> 0) or (WI.LastFixedH <> 0) then
    begin
      WI.LastFixedW := 0;
      WI.LastFixedH := 0;
      WI.Toplevel.SetMinSize(0, 0);
      WI.Toplevel.SetMaxSize(0, 0);
    end;
  end;

  SW := W + M + MRB;
  SH := HTotal + M + MRB;
  Direct := (M = 0) and (MRB = 0);
  if not WLEnsurePool(WI, SW, SH, Direct) then
  begin
    WI.PendingDraw := True;
    Exit;
  end;

  if Direct then
  begin
    { Single-slot direct paint: the slot is also the buffer the compositor
      may still hold, so only write it after wl_buffer.release.  A missed
      release re-arms PendingDraw; the release event wakes the loop. }
    if not WI.PoolFree[0] then
    begin
      Inc(WI.PoolSkipCount);
      WI.PendingDraw := True;
      Exit;
    end;
    DstBase := PByte(WI.PoolData);
    { Point WI.Image / WI.Canvas at the client area inside the slot. }
    if not WLEnsureClientView(WI,
      PByte(PtrUInt(DstBase) +
        PtrUInt(WI.DecorHeight + WI.MenuHeight) * PtrUInt(WI.PoolStride)),
      W, HClient) then
    begin
      WI.PendingDraw := True;
      Exit;
    end;
  end
  else
  begin
    { Legacy compose path (non-zero shadow ring): the client image stays a
      real offscreen buffer that is later blitted into the composed surface. }
    { Allocate / resize the form's TCDForm.Image + .Canvas pair. We use
      the helper directly (not WI.UpdateImageAndCanvas) because TCDForm
      inherits .UpdateImageAndCanvas from TCDBaseControl, where it
      updates the ControlImage / ControlCanvas fields -- *not* .Image /
      .Canvas, which is what RenderForm draws into. The X11 host has the
      same arrangement; see customdrawnwsforms_x11.inc EvPaint. }
    UpdateControlLazImageAndCanvas(WI.Image, WI.Canvas, W, HClient, clfBGRA32);
  end;
  if (WI.Canvas = nil) or (WI.Image = nil) then Exit;

  { Let the LCL fill the form's offscreen canvas. }
  {$IFDEF WLDIAG_TEXTSHAKE}
  DiagPaintBefore := CDFormPaintCount;
  DiagTextBefore := CDTextOutCount;
  DiagInkBefore := WLDiagInk(WI.Image, 18, 14, 218, 38);
  {$ENDIF}
  DrawBg := WI.NeedsFullPaint or (not WI.LastBgValid)
    or (WI.LastBgW <> W) or (WI.LastBgH <> HClient)
    or (WI.LastBgColor <> LongInt(WI.LCLForm.Color));
  RenderForm(WI.Image, WI.Canvas, WI.LCLForm, DrawBg);
  WI.NeedsFullPaint := False;
  if DrawBg then
  begin
    WI.LastBgColor := LongInt(WI.LCLForm.Color);
    WI.LastBgW := W;
    WI.LastBgH := HClient;
    WI.LastBgValid := True;
  end;
  TRender := GetTickCount64;
  {$IFDEF WLDIAG_TEXTSHAKE}
  WriteLn(StdErr, Format('[render t=%d] formpaints=%d textout=%d inkbefore=%d labelink=%d statusink=%d total=%d/%d',
    [LongInt(GetTickCount64), CDFormPaintCount - DiagPaintBefore,
     CDTextOutCount - DiagTextBefore, DiagInkBefore,
     WLDiagInk(WI.Image, 18, 14, 218, 38),
     WLDiagInk(WI.Image, 18, 520, 718, 544),
     CDFormPaintCount, CDTextOutCount]));
  {$ENDIF}

  FullImage := nil;
  FullCanvas := nil;
  ComposeOk := False;
  try
    if Direct then
    begin
      { The whole surface is a view over the slot.  With M=0, SW=W and
        SH=HTotal, so the slot stride equals SW*4 and no compose copy is
        needed before the decorations are drawn. }
      if not WLMakeShmView(DstBase, SW, SH, WI.PoolStride,
                           FullImage, FullCanvas) then
      begin
        WI.PendingDraw := True;
        Exit;
      end;
    end
    else
    begin
      { Compose the full surface: client pixels below the CSD strip. }
      UpdateControlLazImageAndCanvas(FullImage, FullCanvas, W, HTotal, clfBGRA32);
      if (FullImage = nil) or (FullCanvas = nil) then Exit;
      RowBytes := W * 4;
      for Y := 0 to HClient - 1 do
        Move(PByte(WI.Image.GetDataLineStart(Y))^,
             PByte(FullImage.GetDataLineStart(Y + WI.DecorHeight + WI.MenuHeight))^, RowBytes);
    end;

    { Client-side decorations: title bar plus minimize / maximize / close.
      GNOME/mutter does not advertise zxdg_decoration_manager_v1, so the
      compositor expects the client to draw these itself. }
    if WI.DecorHeight > 0 then
    begin
	  {$ifdef OHOS}
		IsDialog := WI.LCLForm.BorderStyle in [bsDialog, bsSingle, bsToolWindow];
		BtnSize := WLScalePx(22);
		BtnTop := (WI.DecorHeight - BtnSize) div 2;
		if IsDialog then
		  WI.CloseBtnRect := Bounds(W - BtnSize - WLScalePx(4), BtnTop, BtnSize, BtnSize)
		else
		  WI.CloseBtnRect := Rect(0, 0, 0, 0);
		WI.MaxBtnRect := Rect(0, 0, 0, 0);
		WI.MinBtnRect := Rect(0, 0, 0, 0);      
	  {$else}
      BtnSize := WLScalePx(22);
      BtnTop := (WI.DecorHeight - BtnSize) div 2;
      WI.CloseBtnRect := Bounds(W - BtnSize - WLScalePx(4), BtnTop, BtnSize, BtnSize);
      WI.MaxBtnRect := Bounds(W - 2 * BtnSize - WLScalePx(6), BtnTop, BtnSize, BtnSize);
      WI.MinBtnRect := Bounds(W - 3 * BtnSize - WLScalePx(8), BtnTop, BtnSize, BtnSize);
	  {$endif}	
      BtnU := BtnSize div 22;
      if BtnU < 1 then BtnU := 1;
      if W < 3 * BtnSize + WLScalePx(16) then
      begin
        WI.MinBtnRect := Rect(0, 0, 0, 0);
        WI.MaxBtnRect := Rect(0, 0, 0, 0);
        WI.CloseBtnRect := Rect(0, 0, 0, 0);
      end;

      { Title bar: a light grey, deliberately a shade lighter than the
        window button faces so the three buttons read as separate
        controls instead of merging into the strip. }
      TitleBG.Red := $F0F0;
      TitleBG.Green := $F0F0;
      TitleBG.Blue := $F0F0;
      TitleBG.Alpha := $FFFF;
      FullCanvas.Brush.FPColor := TitleBG;
      FullCanvas.FillRect(0, 0, W, WI.DecorHeight);
      TitleBG.Red := $D2D2;
      TitleBG.Green := $D2D2;
      TitleBG.Blue := $D2D2;
      FullCanvas.Brush.FPColor := TitleBG;
      {$ifdef OHOS}if WI.MinBtnRect.Right > WI.MinBtnRect.Left then{$endif}
        FullCanvas.FillRect(WI.MinBtnRect);
      {$ifdef OHOS}if WI.MaxBtnRect.Right > WI.MaxBtnRect.Left then{$endif}
        FullCanvas.FillRect(WI.MaxBtnRect);
      {$ifdef OHOS}if WI.CloseBtnRect.Right > WI.CloseBtnRect.Left then{$endif}
        FullCanvas.FillRect(WI.CloseBtnRect);

      { Title text is drawn by WLDualTextOut with its own EasyLazFreeType
        face and the window buttons are vector lines -- there is no
        TextOut here. The old fcl-image TFreeTypeFont was assigned to
        FullCanvas.Font only to satisfy a stale TextOut comment, but its
        unit dlopen()s libfreetype.so by a hard-coded name, which fails on
        systems that only ship the versioned libfreetype.so.6. Resolve the
        font path directly and let WLDualTextOut rasterise it. }
      FillChar(LF, SizeOf(LF), 0);
      LF.lfHeight := -12;
      StrPCopy(LF.lfFaceName, 'default');
      FontPath := CDWidgetSet.BackendGetFontPath(LF, '');
      { TextOut's Y is the font baseline. With a 9pt face (about 12px
        tall) a baseline of 8 pushes the glyphs to the very top edge of
        the strip. Place the baseline so the glyph body is vertically
        centered in the title bar, in line with the buttons. }
      WLDualTextOut(FullCanvas, WLScalePx(8),
        (WI.DecorHeight + WLScalePx(10)) div 2,
        WI.LCLForm.Caption, FontPath, 9, colBlack);

      { Draw the three window buttons as vector glyphs. The previous
        TextOut('-'/'+'/'X') approach relied on a 9pt font whose glyphs
        were nearly invisible against the light grey button faces. }
      FullCanvas.Pen.FPColor := colBlack;
      FullCanvas.Pen.Width := 1;
      { Minimize: horizontal rule centered in the face. }
      {$ifdef OHOS}if WI.MinBtnRect.Right > WI.MinBtnRect.Left then{$endif}
      begin
      BtnRect := WI.MinBtnRect;
      FullCanvas.Line(BtnRect.Left + 6 * BtnU, BtnRect.Top + BtnSize div 2,
                          BtnRect.Right - 6 * BtnU, BtnRect.Top + BtnSize div 2);
	  end;
      { Maximize / restore: outlined square, double square when restored. }
      {$ifdef OHOS}if WI.MaxBtnRect.Right > WI.MaxBtnRect.Left then{$endif}
      begin
      BtnRect := WI.MaxBtnRect;
      FullCanvas.Line(BtnRect.Left + 6 * BtnU, BtnRect.Top + 6 * BtnU,
                          BtnRect.Right - 6 * BtnU, BtnRect.Top + 6 * BtnU);
      FullCanvas.Line(BtnRect.Left + 6 * BtnU, BtnRect.Top + 6 * BtnU,
                          BtnRect.Left + 6 * BtnU, BtnRect.Bottom - 6 * BtnU);
      FullCanvas.Line(BtnRect.Left + 6 * BtnU, BtnRect.Bottom - 6 * BtnU,
                          BtnRect.Right - 6 * BtnU, BtnRect.Bottom - 6 * BtnU);
      FullCanvas.Line(BtnRect.Right - 6 * BtnU, BtnRect.Bottom - 6 * BtnU,
                          BtnRect.Right - 6 * BtnU, BtnRect.Top + 6 * BtnU);
      { The restore glyph must live inside the same guard: OHOS hides the
        client-drawn max button (the host shows its own), leaving
        MaxBtnRect empty.  Drawing it unconditionally used the previous
        BtnRect value -- stack garbage on the first maximized paint -- and
        Line() then spent seconds clipping lines to nowhere. }
      if WI.Maximized then
      begin
        FullCanvas.Line(BtnRect.Left + 9 * BtnU, BtnRect.Top + 9 * BtnU,
                            BtnRect.Right - 3 * BtnU, BtnRect.Top + 9 * BtnU);
        FullCanvas.Line(BtnRect.Right - 3 * BtnU, BtnRect.Top + 9 * BtnU,
                            BtnRect.Right - 3 * BtnU, BtnRect.Bottom - 3 * BtnU);
        FullCanvas.Line(BtnRect.Right - 3 * BtnU, BtnRect.Bottom - 3 * BtnU,
                            BtnRect.Left + 9 * BtnU, BtnRect.Bottom - 3 * BtnU);
        FullCanvas.Line(BtnRect.Left + 9 * BtnU, BtnRect.Bottom - 3 * BtnU,
                            BtnRect.Left + 9 * BtnU, BtnRect.Top + 9 * BtnU);
      end;
      end;
      { Close: X. }
      {$ifdef OHOS}if WI.CloseBtnRect.Right > WI.CloseBtnRect.Left then{$endif}
      begin
      BtnRect := WI.CloseBtnRect;
      FullCanvas.Line(BtnRect.Left + 6 * BtnU, BtnRect.Top + 6 * BtnU,
                          BtnRect.Right - 6 * BtnU, BtnRect.Bottom - 6 * BtnU);
      FullCanvas.Line(BtnRect.Right - 6 * BtnU, BtnRect.Top + 6 * BtnU,
                          BtnRect.Left + 6 * BtnU, BtnRect.Bottom - 6 * BtnU);
	  end;
	  
      { Modal dialogs (TPromptDialog uses bsDialog) get a crisp frame
        around the client area and a separator under the title strip, so
        they read as a standard dialog instead of bare text on a form. }
      if WI.LCLForm.BorderStyle = bsDialog then
      begin
        FullCanvas.Pen.FPColor := colGray;
        FullCanvas.Pen.Width := 1;
        FullCanvas.Line(0, WI.DecorHeight - 1, W, WI.DecorHeight - 1);
        FullCanvas.Line(0, WI.DecorHeight, 0, HTotal - 1);
        FullCanvas.Line(W - 1, WI.DecorHeight, W - 1, HTotal - 1);
        FullCanvas.Line(0, HTotal - 1, W, HTotal - 1);
      end;
    end;

    { Self-drawn main menu strip, sitting directly under the CSD title
      bar. LCL never paints this bar for a widgetset that reports a
      native menu handle, so it has to be drawn and hit-tested here. }
    if WI.MenuHeight > 0 then
    begin
      MenuTop := WI.DecorHeight;
      TitleBG.Red := $ECEC;
      TitleBG.Green := $ECEC;
      TitleBG.Blue := $ECEC;
      TitleBG.Alpha := $FFFF;
      FullCanvas.Brush.FPColor := TitleBG;
      FullCanvas.FillRect(0, MenuTop, W, MenuTop + WI.MenuHeight);

      FillChar(LF, SizeOf(LF), 0);
      LF.lfHeight := -MenuFontPx;
      StrPCopy(LF.lfFaceName, 'default');
      FontPath := CDWidgetSet.BackendGetFontPath(LF, '');

      MenuX := WLScalePx(4);
      SetLength(WI.MenuRects, WI.LCLForm.Menu.Items.Count);
      for MenuIdx := 0 to WI.LCLForm.Menu.Items.Count - 1 do
      begin
        MenuCap := WI.LCLForm.Menu.Items[MenuIdx].Caption;
        DeleteAmpersands(MenuCap);
        { Measure with the same fallback manager WLDualTextOut paints
          with; the old UTF-8-length estimate over-measured narrow Latin
          and under-measured mixed CJK entries. }
        Style := CDWLStyleOf(WI.LCLForm.Font);
        MenuW := Round(WlTextWidth(FontPath,
          MulDiv(MenuFontPx, 72, Screen.PixelsPerInch),
          Screen.PixelsPerInch, MenuCap, Style));
        if MenuW <= 0 then
          MenuW := UTF8Length(MenuCap) * MenuFontPx;
        Inc(MenuW, WLScalePx(20));
        WI.MenuRects[MenuIdx] := Bounds(MenuX, MenuTop, MenuW, WI.MenuHeight);
        { Highlight the entry under the pointer, the way every desktop
          menu bar reacts to hover. }
        if MenuIdx = WI.HoverMenuIndex then
        begin
          { TFPColor carries 16 bit per channel, so an 8 bit $CC has to
            be written as $CCCC. Writing the raw 8 bit value here paints
            an almost black entry. }
          TitleBG.Red := $CCCC;
          TitleBG.Green := $E8E8;
          TitleBG.Blue := $FFFF;
          TitleBG.Alpha := $FFFF;
          FullCanvas.Brush.FPColor := TitleBG;
          FullCanvas.FillRect(WI.MenuRects[MenuIdx]);
        end;
        { Baseline, not a line box: centring the ascent inside the strip
          keeps the entry optically centred whatever face the machine
          resolves 'default' to. }
        MenuTextTop := (WI.MenuHeight - MenuTextH) div 2 + MenuAscent;
        WLDualTextOut(FullCanvas, MenuX + WLScalePx(10), MenuTop + MenuTextTop,
          MenuCap, FontPath, MulDiv(MenuFontPx, 72, Screen.PixelsPerInch), colBlack);
        MenuX := MenuX + MenuW;
      end;

      TitleBG.Red := $C8C8;
      TitleBG.Green := $C8C8;
      TitleBG.Blue := $C8C8;
      FullCanvas.Pen.FPColor := TitleBG;
      FullCanvas.Pen.Width := 1;
      FullCanvas.Line(0, MenuTop + WI.MenuHeight - 1,
                      W, MenuTop + WI.MenuHeight - 1);
    end;

    { Draw the configured 1 px border on the content edge before the
      surface is composed. The border is opaque and part of the window
      geometry, so it does not depend on the compositor supporting an
      alpha shadow ring. }
    if BorderW > 0 then
      WLFillSolidBorder(FullImage, W, HTotal, 0, 0, W, HTotal,
        BorderW, BorderColor);

    { Compose the shadow ring around the client image. A Wayland client can
      only paint inside its own surface, so a drop shadow has to live in a
      margin and xdg_surface.set_window_geometry (sent just before the
      commit) declares the inner rectangle as the real window -- the
      compositor places, snaps and maximizes by it and treats the ring as
      decoration which may run past the screen edge. The ring image is
      cached: it only changes when the surface size changes, while the blit
      into it happens on every frame. }
    M := WI.ShadowMargin;
    MRB := WI.ShadowMarginRB;
    SW := W + M + MRB;
    SH := HTotal + M + MRB;
    if M > 0 then
    begin
      if (WI.OuterImage = nil) or (WI.OuterImageW <> SW)
         or (WI.OuterImageH <> SH) then
      begin
        FreeAndNil(WI.OuterImage);
        OuterCanvas := nil;
        UpdateControlLazImageAndCanvas(WI.OuterImage, OuterCanvas, SW, SH, clfBGRA32);
        if OuterCanvas <> nil then OuterCanvas.Free;
        if WI.OuterImage <> nil then
          WLFillShadowRing(WI.OuterImage, SW, SH, M, MRB, ShadowAlpha);
        WI.OuterImageW := SW;
        WI.OuterImageH := SH;
      end;
      if WI.OuterImage = nil then Exit;
      WLBlitOpaque(FullImage, WI.OuterImage, M, M, W, HTotal);
      SrcImage := WI.OuterImage;
    end
    else
    begin
      SrcImage := FullImage;
      { Drop the cached ring: it is keyed on the surface size alone, and a
        maximized window can reach the same size with a different margin
        (e.g. width+16 unmaximized vs width maximized), which would leave a
        stale ring behind on the next restore. }
      if WI.OuterImage <> nil then
      begin
        FreeAndNil(WI.OuterImage);
        WI.OuterImageW := 0;
        WI.OuterImageH := 0;
      end;
    end;
    RowBytes := SW * 4;
    FrameBytes := PtrInt(RowBytes) * PtrInt(SH);
    TCompose := GetTickCount64;

    { Diagnostic: dump the composed surface (including the shadow ring) to a
      PNG. The test machine's screen-capture service is unreliable, and this
      is the only way to inspect the shadow and the anti-aliased text exactly
      as they are submitted. Disabled unless WLSHOT names an output file. }
    ShotPath := GetEnvironmentVariable('WLSHOT');
    if (ShotPath <> '') and (SrcImage <> nil) then
      try
        { Write next to the target and rename: the file is rewritten on every
          frame, and a reader that catches it mid-write gets a truncated PNG.
          The temporary keeps a .png extension -- the image writer is chosen
          from the extension and would reject anything else. Popups live in
          their own surfaces, so they go to a separate file instead of
          overwriting the main window. }
        if WI.Popup <> nil then
        begin
          ShotTemp := ChangeFileExt(ShotPath, '_popup.tmp.png');
          SrcImage.SaveToFile(ShotTemp);
          RenameFile(ShotTemp, ChangeFileExt(ShotPath, '_popup.png'));
        end
        else
        begin
          ShotTemp := ChangeFileExt(ShotPath, '.tmp.png');
          SrcImage.SaveToFile(ShotTemp);
          RenameFile(ShotTemp, ShotPath);
        end;
      except
      end;

    if Direct then
    begin
      { The slot was free before RenderForm and nobody else can take it in
        this thread, so it is still ours. }
      Slot := 0;
      DstBase := PByte(WI.PoolData);
    end
    else
    begin
      { Legacy: pick a released slot, alternating where possible. }
      Slot := (WI.PoolSlot + 1) and 1;
      if not WI.PoolFree[Slot] then
      begin
        if WI.PoolFree[WI.PoolSlot and 1] then
          Slot := WI.PoolSlot and 1
        else
        begin
          { Both buffers are still in the compositor's hands. Writing either
            one would overwrite the frame it is displaying and show a torn
            image -- the flicker that appears as soon as typing raises the
            frame rate. Retry after the next wl_buffer.release; the cap only
            exists so a surface that never releases (hidden window) cannot
            stall updates forever. }
          if WI.PoolSkipCount < 5 then
          begin
            Inc(WI.PoolSkipCount);
            WI.PendingDraw := True;
            {$IFDEF WLDIAG_TEXTSHAKE}
            WriteLn(StdErr, Format('[skip] both slots busy, frame dropped (n=%d)',
              [WI.PoolSkipCount]));
            {$ENDIF}
            Exit;
          end;
        end;
      end;
      DstBase := PByte(PtrUInt(WI.PoolData) + PtrUInt(Slot) * PtrUInt(WI.PoolSlotSize));
    end;
    WI.PoolSkipCount := 0;

    { Damage only what actually changed since the previous frame. The LCL
      invalidates the whole window for things as small as the caret blink
      (19 pixels here), and a full-surface damage makes the compositor
      composite and scan out the entire surface twice a second, which reads
      as a visible flash. Comparing against the previous composed frame
      gives an exact bounding box of the real change. }
    NeedFull := (WI.PrevFrame = nil) or (WI.PrevFrameSize <> FrameBytes);
    if NeedFull then
    begin
      ReAllocMem(WI.PrevFrame, FrameBytes);
      WI.PrevFrameSize := FrameBytes;
      { ReAllocMem may fail under memory pressure; the comparison is a pure
        optimisation, so fall back to a full damage instead of writing
        through a nil pointer. }
      if WI.PrevFrame = nil then
        WI.PrevFrameSize := 0;
    end;
    HasPrev := (not NeedFull) and (WI.PrevFrame <> nil);
    DmgL := MaxInt; DmgT := MaxInt; DmgR := -1; DmgB := -1;
    for Y := 0 to SH - 1 do
    begin
      SrcRow := PByte(SrcImage.GetDataLineStart(Y));
      if WI.PrevFrame <> nil then
        PrevRow := PByte(PtrUInt(WI.PrevFrame) + PtrUInt(Y) * PtrUInt(RowBytes))
      else
        PrevRow := nil;
      RowChanged := False;
      if HasPrev then
      begin
        if not CompareMem(SrcRow, PrevRow, RowBytes) then
        begin
          RowChanged := True;
          L := 0;
          while (L < RowBytes) and (SrcRow[L] = PrevRow[L]) do Inc(L);
          R := RowBytes - 1;
          while (R > L) and (SrcRow[R] = PrevRow[R]) do Dec(R);
          PL := L div 4;
          PR := R div 4;
          if PL < DmgL then DmgL := PL;
          if PR > DmgR then DmgR := PR;
          if Y < DmgT then DmgT := Y;
          DmgB := Y;
        end;
      end;
      if not Direct then
      begin
        { Legacy double buffering: the new slot does not hold the previous
          frame, so the whole composed image must be copied into it. }
        DstRow := PByte(PtrUInt(DstBase) + PtrUInt(Y) * PtrUInt(WI.PoolStride));
        Move(SrcRow^, DstRow^, RowBytes);
      end;
      { Direct mode already painted in place; only keep the damage snapshot
        in sync, and only for rows that actually changed. }
      if (WI.PrevFrame <> nil) and (NeedFull or RowChanged) then
        Move(SrcRow^, PrevRow^, RowBytes);
    end;
    {$IFDEF WLDIAG_TEXTSHAKE}
    WLDumpTextShake(WI, FullImage, W, HTotal);
    {$ENDIF}
    ComposeOk := True;
  finally
    if Direct and (not ComposeOk) then
    begin
      { The slot is written in place: a failure or early abort after the
        first pixel must not leave the next paint diffing against a
        partially updated frame.  Force a full repaint and retry. }
      WI.LastBgValid := False;
      WI.NeedsFullPaint := True;
      WI.PendingDraw := True;
    end;
    FullCanvas.Free;
    FullImage.Free;
  end;
  TDiff := GetTickCount64;
  if (not NeedFull) and HasPrev and (DmgR >= 0) then
  begin
    DmgW := DmgR - DmgL + 1;
    DmgH := DmgB - DmgT + 1;
  end
  else
  begin
    DmgW := SW;
    DmgH := SH;
  end;

  { A redundant invalidate produced a byte-identical frame. Re-presenting it
    would make the compositor composite and scan out the surface again for
    no visible reason, so drop the commit altogether. PoolSlot is left
    untouched, which keeps the slot bookkeeping consistent. }
  if (not NeedFull) and HasPrev and (DmgR < 0) then
  begin
    WLProfileWlPaint(TWait - TStart, TRender - TWait, TCompose - TRender,
      TDiff - TCompose, 0, GetTickCount64 - TStart, DmgW, DmgH,
      (Int64(DmgW) * DmgH * 4) < (Int64(SW) * SH div 4));
    Exit;
  end;

  WI.PoolSlot := Slot;
  { Request the frame callback before commit: wl_surface.frame only takes
    effect at the next commit, and the done event is what allows the paint
    after this one. }
  WI.FrameCb := WI.Surface.RequestFrame;
  if WI.FrameCb <> nil then
  begin
    WI.FrameCb.OnDone := @CDWidgetset.WLFrameDone;
    WI.FrameTick := GetTickCount64;
    WI.FramePending := True;
  end;
  { Tell the compositor which sub-rectangle of the surface is the window.
    Everything outside it (the shadow ring) is treated as decoration: it may
    hang off the screen edge, it is ignored for snapping/tiling/maximize,
    and -- with the input region set to the same rectangle -- clicks that
    land on it reach whatever is behind instead of this window. Must be sent
    before the commit that carries the buffer; the two calls are cheap and
    self-caching, so they simply go out with every frame. }
  WI.XdgSurf.SetWindowGeometry(M, M, W, HTotal);
  WLUpdateInputRegion(WI, M, W, HTotal);
  WI.Surface.Attach(WI.PoolBuffers[WI.PoolSlot], 0, 0);
  if NeedFull or (not HasPrev) then
    WI.Surface.Damage(0, 0, SW, SH)
  else
    WI.Surface.Damage(DmgL, DmgT, DmgR - DmgL + 1, DmgB - DmgT + 1);
  WI.Surface.Commit;
  WI.PoolFree[WI.PoolSlot] := False;
  WI.ResizePending := False;
  TEnd := GetTickCount64;
  WLProfileWlPaint(TWait - TStart, TRender - TWait, TCompose - TRender,
    TDiff - TCompose, TEnd - TDiff, TEnd - TStart, DmgW, DmgH,
    (Int64(DmgW) * DmgH * 4) < (Int64(SW) * SH div 4));
end;



{ Forms with these classes are mapped as xdg_popup, not xdg_toplevel:
  short-lived transient surfaces that need the compositor's grab /
  auto-dismiss / on-screen-positioning. Detection by class-name string
  is the standard Lazarus widgetset cross-cutting check (the LCL's own
  Cocoa / Qt glue uses the same idiom) and keeps customdrawnwsmenus.pas
  free of Wayland-specific imports. THintWindow is forward-looking: a
  follow-up commit will route hint windows through the same path. }
function WLIsPopupClass(F: TCustomForm): Boolean;
begin
  Result := (F <> nil)
    and ( (F.ClassName = 'TCDPopUpMenuForm')
       or (F is THintWindow)
       { Library dropdowns/menus (TyControls TTyMenuPopup / TTyDropdownPopup
         and similar) are plain TForm.CreateNew instances.  Their classic
         popup signature is borderless + stay-on-top + not in the taskbar;
         without this they are treated as fixed-size toplevels and the OHOS
         subwindow is centered instead of anchored to the trigger. }
       or ((F.BorderStyle = bsNone)
           and (F.FormStyle = fsStayOnTop)
           and (F.ShowInTaskBar = stNever)) );
end;

procedure WLCreateToplevelStack(WI: TWaylandWindowInfo);
var
  F: TCustomForm;
  ParentForm: TCustomForm;
  ParentWI: TWaylandWindowInfo;
begin
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  F := WI.LCLForm;
  WI.Surface := CDWidgetset.FWlCompositor.CreateSurface;
  WI.XdgSurf := CDWidgetset.FXdgWmBase.GetXdgSurface(WI.Surface);
  WI.XdgSurf.OnConfigure := @CDWidgetset.WLHandleSurfaceConfigure;
  WI.Toplevel := WI.XdgSurf.GetToplevel;
  WI.Toplevel.OnConfigure := @CDWidgetset.WLHandleToplevelConfigure;
  WI.Toplevel.OnClose := @CDWidgetset.WLHandleToplevelClose;

  if F.BorderStyle = bsNone then
    WI.DecorHeight := 0
  else
    WI.DecorHeight := WLScalePx(WL_CSD_HEIGHT);
  if (F.Menu <> nil) and (F.Menu.Items.Count > 0) then
    WI.MenuHeight := WLScalePx(22)
  else
    WI.MenuHeight := 0;

  if F.Caption <> '' then
    WI.Toplevel.SetTitle(F.Caption);
  WI.Toplevel.SetAppId('org.lazarus.customdrawn');

  ParentForm := F.GetRealPopupParent;
  if (ParentForm = nil) or (ParentForm = F) then
    ParentForm := Application.MainForm;
  if (ParentForm <> nil) and (ParentForm <> F) and (ParentForm.Handle <> 0) then
  begin
    ParentWI := TWaylandWindowInfo(ParentForm.Handle);
    if (ParentWI <> nil) and (ParentWI.Toplevel <> nil) then
      WI.Toplevel.SetParent(ParentWI.Toplevel);
  end;

  WLRequestHostWindowDecor(WI.Surface.Id, WLFormDecorFlags(F, F.BorderStyle = bsNone));
  WI.PreferredW := F.Width;
  WI.PreferredH := F.Height + WI.DecorHeight + WI.MenuHeight;
  WI.HasConfigure := False;
  WI.HostSizeSent := False;
  { A rebuilt xdg_toplevel has none of the old host state.  In particular
    the min/max fixed-size request must be sent again by WLPaintForm, and
    an old Maximized flag must not suppress SetBounds or the shadow-ring
    decision for the new surface. }
  WI.LastFixedW := 0;
  WI.LastFixedH := 0;
  WI.LastHostW := 0;
  WI.LastHostH := 0;
  WI.Maximized := False;
  WI.LastMoveLeft := F.Left;
  WI.LastMoveTop  := F.Top;
  WI.PendingMoveLeft := F.Left;
  WI.PendingMoveTop  := F.Top;
  WI.HasPendingMove := True;
  WI.ApplyingHostPosition := False;
  WI.IgnoreHostPosUntil := 0;
  WI.PendingDraw := True;
end;

procedure WLTeardownToplevel(WI: TWaylandWindowInfo);
var
  i: Integer;
begin
  if (WI = nil) or (WI.Surface = nil) then Exit;
  { LCL hides a modeless dialog on Close (caHide).  Wayland has no hide
    request: destroy the surface stack so native sends window destroy and
    the OHOS window really disappears.  The LCL form and WI stay alive;
    the next Show recreates the stack with WLCreateToplevelStack. }
  if CDWidgetset.FWlPointerFocus = WI then CDWidgetset.FWlPointerFocus := nil;
  if CDWidgetset.FWlKeyboardFocus = WI then CDWidgetset.FWlKeyboardFocus := nil;
  CDWidgetset.WLForgetTextInputForForm(WI.LCLForm, WI);

  WLFreeSlotView(WI);
  if WI.PoolData <> nil then
  begin
    FpMUnMap(WI.PoolData, WI.PoolSize);
    WI.PoolData := nil;
    WI.PoolSize := 0;
  end;
  for i := Low(WI.PoolBuffers) to High(WI.PoolBuffers) do
    if WI.PoolBuffers[i] <> nil then
    begin
      WI.PoolBuffers[i].DestroyRequest;
      WI.PoolBuffers[i] := nil;
    end;
  if WI.PrevFrame <> nil then
  begin
    FreeMem(WI.PrevFrame);
    WI.PrevFrame := nil;
    WI.PrevFrameSize := 0;
  end;
  if WI.FrameCb <> nil then
  begin
    CDWidgetset.FWlDisplay.Unregister(WI.FrameCb);
    FreeAndNil(WI.FrameCb);
    WI.FramePending := False;
  end;
  FreeAndNil(WI.OuterImage);
  WI.OuterImageW := 0;
  WI.OuterImageH := 0;
  WI.PoolSlot := -1;
  if WI.Pool <> nil then begin WI.Pool.DestroyRequest; WI.Pool := nil; end;
  if WI.Toplevel <> nil then begin WI.Toplevel.DestroyRequest; WI.Toplevel := nil; end;
  if WI.XdgSurf <> nil then begin WI.XdgSurf.DestroyRequest; WI.XdgSurf := nil; end;
  if WI.Surface <> nil then begin WI.Surface.DestroyRequest; WI.Surface := nil; end;
  WI.HasConfigure := False;
  WI.PendingDraw := False;
  WI.HostSizeSent := False;
  WI.InputRegionSet := False;
  WI.ParentWI := nil;
  { Do not carry the old toplevel's fixed-size/maximize bookkeeping into
    the next Show.  Without this, a hidden fixed-size dialog reappears
    without its min=max hints and the host classifies it as a main
    window instead of a subwindow. }
  WI.LastFixedW := 0;
  WI.LastFixedH := 0;
  WI.LastHostW := 0;
  WI.LastHostH := 0;
  WI.Maximized := False;
  WI.HasPendingMove := False;
  WI.ApplyingHostPosition := False;
  WI.IgnoreHostPosUntil := 0;
  CDWidgetset.FWlDisplay.Connection.Flush;
end;

class function TCDWSCustomForm.DoCreateHandle(const AWinControl: TWinControl;
  const AParams: TCreateParams): TLCLHandle;
var
  WI: TWaylandWindowInfo;
  WSet: TCDWidgetSet;
  EnvToken: string;
  ParentWI: TWaylandWindowInfo;
  Anchor: TRect;
begin
  { LCL class method -- no widget-set Self. Resolve the typed view of
    the LCL global once and use it through the rest of this method, so
    callbacks bind as method pointers on a real instance. }
  WSet := CDWidgetset;

  WI := TWaylandWindowInfo.Create;
  WI.LCLForm := TCustomForm(AWinControl);
  WI.HoverMenuIndex := -1;

  WI.Surface  := WSet.FWlCompositor.CreateSurface;
  WI.XdgSurf  := WSet.FXdgWmBase.GetXdgSurface(WI.Surface);
  WI.XdgSurf.OnConfigure := @WSet.WLHandleSurfaceConfigure;

  if WLIsPopupClass(WI.LCLForm) then
  begin
    { Popup branch: defer role assignment + first commit to DoShowHide.
      The LCL's TCDWSPopupMenu.Popup sets Left/Top before triggering
      handle creation (via Canvas access for TextHeight) but only sets
      Width/Height + adds child items afterwards. Calling get_popup
      with the default 320x240 bounds would lock in a wrong-size
      surface; we wait for ShowHide(visible=True), by which point all
      bounds and children are in place. }
    WI.PopupPending := True;
  end
  else
  begin
    WI.Toplevel := WI.XdgSurf.GetToplevel;
    WI.Toplevel.OnConfigure := @WSet.WLHandleToplevelConfigure;
    WI.Toplevel.OnClose     := @WSet.WLHandleToplevelClose;
    if TCustomForm(AWinControl).BorderStyle = bsNone then
      WI.DecorHeight := 0
    else
      WI.DecorHeight := WLScalePx(WL_CSD_HEIGHT);
    { The menu strip is part of the surface, not of the LCL client area,
      so its height has to be known before the first xdg_toplevel
      configure arrives -- otherwise the client height handed to the LCL
      would be 22px too large and the bottom of the form would be cut
      off. WLPaintForm refreshes this on every paint. }
    if (TCustomForm(AWinControl).Menu <> nil)
       and (TCustomForm(AWinControl).Menu.Items.Count > 0) then
      WI.MenuHeight := WLScalePx(22)
    else
      WI.MenuHeight := 0;
    if AWinControl.Caption <> '' then
      WI.Toplevel.SetTitle(AWinControl.Caption);
    WI.Toplevel.SetAppId('org.lazarus.customdrawn');
    if AParams.WndParent <> 0 then
    begin
      ParentWI := TWaylandWindowInfo(AParams.WndParent);
      if (ParentWI <> nil) and (ParentWI.Toplevel <> nil) then
        WI.Toplevel.SetParent(ParentWI.Toplevel);
    end;

    { Tell the OHOS host whether this toplevel draws its own title bar.
      bsNone means the application paints the title bar and the system
      window buttons are hidden; every other border style keeps the
      current scheme (system title bar hidden, system buttons visible).
      The toplevel request may still be buffered here, so the host stores
      the value and applies it once the xdg_toplevel is registered. }
    if WI.Surface <> nil then
      WLRequestHostWindowDecor(WI.Surface.Id,
        WLFormDecorFlags(TCustomForm(AWinControl),
          TCustomForm(AWinControl).BorderStyle = bsNone));

    { Remember the LCL form's own size.  The actual host request is
      deferred to the first xdg_toplevel.configure: at handle-creation time
      the compositor has not yet registered the new surface, so
      RequestWindowResizeBySurface cannot map the wl_surface id. }
    if WI.Surface <> nil then
    begin
      WI.PreferredW := TCustomForm(AWinControl).Width;
      WI.PreferredH := TCustomForm(AWinControl).Height +
                       WI.DecorHeight + WI.MenuHeight;
    end;
    { The first xdg_toplevel.configure can map the surface id; remember
      the designed/LCL position and flush it then. }
    WI.LastMoveLeft := TCustomForm(AWinControl).Left;
    WI.LastMoveTop  := TCustomForm(AWinControl).Top;
    WI.PendingMoveLeft := WI.LastMoveLeft;
    WI.PendingMoveTop  := WI.LastMoveTop;
    WI.HasPendingMove := True;
  end;

  WI.PendingDraw := True;
  CDWidgetset.FWlWindowList.Add(WI);

  {$ifdef OHOS}
  { Flush the current AllowDropFiles state even when SetAllowDropFiles was
    called before the form handle (and its wl_surface) existed.  The host
    stores the switch by surface id, so it is already valid once the toplevel
    is registered. }
  OHOSSetFormDndEnabled(TCustomForm(AWinControl),
    TCustomForm(AWinControl).AllowDropFiles);
  {$endif}

  { Consume any launcher-supplied XDG_ACTIVATION_TOKEN exactly once.
    This tells the compositor that the newly launched window has arrived;
    without it many compositors keep showing
    the loading/busy cursor until a hard timeout expires. We unset
    the env var afterwards per the xdg-activation spec, so that any
    process this app spawns later doesn't inherit and re-use it.
    Toplevel-only: most compositors ignore activation tokens for popup
    surfaces. }
  if (CDWidgetset.FXdgActivation <> nil)
     and (CDWidgetset.FWlWindowList.Count = 1)
     and (WI.Toplevel <> nil) then
  begin
    EnvToken := GetEnvironmentVariable('XDG_ACTIVATION_TOKEN');
    if EnvToken <> '' then
    begin
      CDWidgetset.FXdgActivation.Activate(EnvToken, WI.Surface);
      WLUnsetEnv('XDG_ACTIVATION_TOKEN');
    end;
  end;

  { Initial commit asks the compositor for the first xdg_surface.configure.
    Skip this for popup-pending WIs: an xdg_surface with no role assigned
    is a protocol error to commit. The deferred path in DoShowHide
    commits after attaching the popup role. }
  if not WI.PopupPending then
  begin
    WI.Surface.Commit;
    CDWidgetset.FWlDisplay.Connection.Flush;
  end;

  Result := TLCLHandle(WI);
end;

class procedure TCDWSCustomForm.DoShowHide(const AWinControl: TWinControl);
begin
  { No-op: the WS layer routes show/hide through ShowHide (override),
    not this method. Wayland has no explicit hide -- visibility is
    implied by attaching / detaching a buffer. Real hide-by-detach is
    a follow-up. }
end;

class function TCDWSCustomForm.CreateHandle(const AWinControl: TWinControl;
  const AParams: TCreateParams): TLCLHandle;
begin
  Result := DoCreateHandle(AWinControl, AParams);
end;

class procedure TCDWSCustomForm.DestroyHandle(const AWinControl: TWinControl);
var
  WI: TWaylandWindowInfo;
  Idx: Integer;
  i: Integer;
begin
  if AWinControl.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(AWinControl.Handle);
  {$ifdef OHOS}
  { Disable host-side drop delivery and drop any hover state referencing this
    form before its children and TWaylandWindowInfo are freed. }
  OHOSSetFormDndEnabled(TCustomForm(AWinControl), False);
  OHOSFormDestroyed(TCustomForm(AWinControl));
  {$endif}
  { The form owns the control that asked for the IME; drop the intent before
    its children are gone.  A later text_input.enter must not enable the
    freed edit (it would dereference stale LCL memory). }
  CDWidgetset.WLForgetTextInputForForm(TCustomForm(AWinControl), WI);
  { Drop any focus references before we Free the WI. Wayland may not
    deliver a final keyboard.leave / pointer.leave when we destroy the
    surface ourselves (the focus loss is implicit), so without this
    the next key / motion event dereferences a freed pointer. }
  if CDWidgetset.FWlKeyboardFocus = WI then
    CDWidgetset.FWlKeyboardFocus := nil;
  if CDWidgetset.FWlPointerFocus = WI then
    CDWidgetset.FWlPointerFocus := nil;
  { TCDWidgetSet.FocusedControl / FocusedIntfControl point at LCL
    TWinControls. By the time a form's DestroyHandle runs,
    TWinControl.Destroy has already freed the form's children -- we
    can't safely walk Parent to test "does this focused control belong
    to me?". Clear unconditionally: if we don't, the next focus shift
    LCLSendKillFocusMsg's a dangling pointer. We may discard a
    legitimate focus belonging to another (still-alive) form, but the
    next focus event re-establishes it. }
  CDWidgetset.FocusedControl := nil;
  CDWidgetset.FocusedIntfControl := nil;
  Idx := CDWidgetset.FWlWindowList.IndexOf(WI);
  if Idx >= 0 then CDWidgetset.FWlWindowList.Delete(Idx);
  WLFreeSlotView(WI);
  if WI.PoolData <> nil then FpMUnMap(WI.PoolData, WI.PoolSize);
  if WI.PrevFrame <> nil then
  begin
    FreeMem(WI.PrevFrame);
    WI.PrevFrame := nil;
    WI.PrevFrameSize := 0;
  end;
  FreeAndNil(WI.OuterImage);
  WI.OuterImageW := 0;
  WI.OuterImageH := 0;
  if WI.FrameCb <> nil then
  begin
    CDWidgetset.FWlDisplay.Unregister(WI.FrameCb);
    FreeAndNil(WI.FrameCb);
    WI.FramePending := False;
  end;
  for i := Low(WI.PoolBuffers) to High(WI.PoolBuffers) do
    if WI.PoolBuffers[i] <> nil then WI.PoolBuffers[i].DestroyRequest;
  if WI.Pool <> nil then WI.Pool.DestroyRequest;
  { xdg-shell teardown order: role object (toplevel / popup) -> xdg_surface
    -> wl_surface. Toplevel and Popup are mutually exclusive. }
  if WI.Popup    <> nil then WI.Popup.DestroyRequest;
  if WI.Toplevel <> nil then WI.Toplevel.DestroyRequest;
  if WI.XdgSurf <> nil then WI.XdgSurf.DestroyRequest;
  if WI.Surface <> nil then WI.Surface.DestroyRequest;
  WI.Free;
end;

class procedure TCDWSCustomForm.SetBounds(const AWinControl: TWinControl;
  const ALeft, ATop, AWidth, AHeight: Integer);
var
  WI: TWaylandWindowInfo;
  WSet: TCDWidgetSet;
  ParentWI: TWaylandWindowInfo;
  Anchor: TRect;
  SurfaceW, SurfaceH: LongInt;
begin
  if AWinControl.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(AWinControl.Handle);
  WI.PendingDraw := True;
  { A visible library popup reused at a new position (TyControls menu-bar
    hover switch) cannot be moved by SetBounds: the xdg_popup and its OHOS
    subwindow were positioned when the role was created.  Recreate the role
    at the new anchor.  Guard re-entry because WLCreatePopupForWindow may
    widen the form and call SetBounds again. }
  if (WI.Popup <> nil) and (WI.LCLForm <> nil) and WI.LCLForm.Visible
     and (not WI.PopupRecreating)
     and ((ALeft <> WI.PopupLeft) or (ATop <> WI.PopupTop)) then
  begin
    WSet := CDWidgetset;
    WI.PopupRecreating := True;
    try
      WLTeardownPopup(WI);
      WI.PopupLeft := ALeft;
      WI.PopupTop := ATop;
      if WI.Surface = nil then
      begin
        WI.Surface := WSet.FWlCompositor.CreateSurface;
        WI.XdgSurf := WSet.FXdgWmBase.GetXdgSurface(WI.Surface);
        WI.XdgSurf.OnConfigure := @WSet.WLHandleSurfaceConfigure;
      end;
      WI.PopupPending := True;
      ParentWI := WSet.WLChoosePopupParent(WI.LCLForm);
      if ParentWI <> nil then
      begin
        WI.ParentWI := ParentWI;
        if WSet.WLComputePopupAnchorRect(WI.LCLForm, ParentWI, Anchor) then
          WSet.WLCreatePopupForWindow(WI, ParentWI, Anchor);
        if WI.Popup <> nil then WI.PopupPending := False;
        if WI.Surface <> nil then WI.Surface.Commit;
        WSet.FWlDisplay.Connection.Flush;
      end;
    finally
      WI.PopupRecreating := False;
    end;
  end;
  { Explicit LCL position changes need a host move.  Do not bounce a
    host-reported position (ApplyingHostPosition) or a configure back to
    the host.  Popups have their own reposition path above. }
  if (WI.Toplevel <> nil) and (WI.Surface <> nil) and (WI.Popup = nil) and
     (not WI.ApplyingConfigure) and (not WI.ApplyingHostPosition) and
     (not WI.Maximized) then
  begin
    if not WI.HostSizeSent then
    begin
      { Before the first configure, also tell the host the LCL position.
        The host folds it into the window-create event so the OHOS
        subwindow is created at the final position instead of the
        owner-centered guess, which used to make dialogs visibly slide. }
      WI.LastMoveLeft := ALeft;
      WI.LastMoveTop  := ATop;
      WI.PendingMoveLeft := ALeft;
      WI.PendingMoveTop  := ATop;
      WI.HasPendingMove  := True;
      if WI.LCLForm <> Application.MainForm then
        WLRequestHostWindowMove(WI.Surface.Id, ALeft, ATop);
    end
    else if (ALeft <> WI.LastMoveLeft) or (ATop <> WI.LastMoveTop) then
    begin
      WI.LastMoveLeft := ALeft;
      WI.LastMoveTop  := ATop;
      WI.IgnoreHostPosUntil := GetTickCount64 + 500;
      WLRequestHostWindowMove(WI.Surface.Id, ALeft, ATop);
    end;
  end;

  { The compositor-chosen configure must not bounce back as a new host
    resize request.  Popups are positioned by xdg_positioner, not by the
    OHOS window size. }
  if (WI.Toplevel = nil) or (WI.Surface = nil) or (WI.Popup <> nil)
     or WI.ApplyingConfigure or WI.Maximized then Exit;
  SurfaceW := AWidth;
  { LCLForm.Height is the client area; the Wayland surface also carries
    the CSD title bar and the self-drawn menu strip. }
  SurfaceH := AHeight + WI.DecorHeight + WI.MenuHeight;
  if (SurfaceW <= 0) or (SurfaceH <= 0) then Exit;
  { Before the first configure the compositor has not registered the
    toplevel yet; remember the desired size and let the configure handler
    issue the request once the surface id can be mapped. }
  if not WI.HostSizeSent then
  begin
    WI.PreferredW := SurfaceW;
    WI.PreferredH := SurfaceH;
    Exit;
  end;
  if (SurfaceW = WI.LastHostW) and (SurfaceH = WI.LastHostH) then Exit;
  WI.LastHostW := SurfaceW;
  WI.LastHostH := SurfaceH;
  WLRequestHostWindowResize(WI.Surface.Id, SurfaceW, SurfaceH);
end;

class procedure TCDWSCustomForm.SetBorderIcons(const AForm: TCustomForm;
  const ABorderIcons: TBorderIcons);
begin
  { TODO: future decoration work. If we use client-side decorations,
    close/min/max buttons have to be drawn and handled by customdrawn. }
end;

class procedure TCDWSCustomForm.SetFormBorderStyle(const AForm: TCustomForm;
  const AFormBorderStyle: TFormBorderStyle);
var
  WI: TWaylandWindowInfo;
begin
  if AForm.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(AForm.Handle);
  if WI.Toplevel = nil then Exit;
  if AFormBorderStyle = bsNone then
    WI.DecorHeight := 0
  else
    WI.DecorHeight := WLScalePx(WL_CSD_HEIGHT);
  { A runtime BorderStyle change also switches the system-button policy. }
  if WI.Surface <> nil then
    WLRequestHostWindowDecor(WI.Surface.Id,
      WLFormDecorFlags(AForm, AFormBorderStyle = bsNone));
  { Keep the client area unchanged while the title-bar height changes. }
  WLApplyChromeHeight(WI);
  WI.PendingDraw := True;
end;

class procedure TCDWSCustomForm.SetAllowDropFiles(const AForm: TCustomForm;
  AValue: Boolean);
begin
  if AForm = nil then Exit;
  {$ifdef OHOS}
  // LCL has already stored AValue in FAllowDropFiles.  If the handle is not
  // created yet, DoCreateHandle flushes the current value after surface
  // creation; here we only notify the host for an existing surface.
  OHOSSetFormDndEnabled(AForm, AValue);
  {$else}
  if AValue then ; // keep parameter referenced
  {$endif}
end;

class procedure TCDWSCustomForm.SetIcon(const AForm: TCustomForm;
  const Small, Big: HICON);
begin
  { See TCDWidgetSet.AppSetIcon: xdg-shell has no per-window icon
    request; shells normally resolve icons from app_id / desktop-entry
    metadata. }
end;

class procedure TCDWSCustomForm.SetShowInTaskbar(const AForm: TCustomForm;
  const AValue: TShowInTaskbar);
begin
  { Taskbar visibility is compositor/shell policy rather than an
    xdg-shell client setting. }
end;

class procedure TCDWSCustomForm.SetRealPopupParent(const ACustomForm: TCustomForm;
  const APopupParent: TCustomForm);
var
  WI, ParentWI: TWaylandWindowInfo;
begin
  { Hooked from TCustomForm.SetPopupParent (and the same code path
    LCL takes when a non-modal child's PopupMode/PopupParent change).
    Forward to xdg_toplevel.set_parent: passing nil detaches. }
  if ACustomForm.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(ACustomForm.Handle);
  if (WI = nil) or (WI.Toplevel = nil) then Exit;
  if (APopupParent = nil) or (APopupParent.Handle = 0) then
  begin
    WI.Toplevel.SetParent(nil);
    Exit;
  end;
  ParentWI := TWaylandWindowInfo(APopupParent.Handle);
  if (ParentWI = nil) or (ParentWI.Toplevel = nil) then Exit;
  WI.Toplevel.SetParent(ParentWI.Toplevel);
end;

class procedure TCDWSCustomForm.ShowModal(const ACustomForm: TCustomForm);
var
  WI, ParentWI: TWaylandWindowInfo;
  ParentForm: TCustomForm;
begin
  { Wayland's analogue of the win32 / gtk "set transient for" hint is
    xdg_toplevel.set_parent: tells the compositor this toplevel is a
    child of another, so it stacks above the parent, fades / dims the
    parent on capable shells, and returns focus to the parent on
    close. The LCL itself runs the modal loop in TForm.ShowModal; this
    method only wires the compositor transient-parent hint. }
  if ACustomForm.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(ACustomForm.Handle);
  if (WI = nil) or (WI.Toplevel = nil) then Exit;

  ParentForm := ACustomForm.GetRealPopupParent;
  { GetRealPopupParent returns Screen.ActiveForm for fsModal/pmNone; by the
    time LCL calls this hook, Show has already made Self the active form, so
    it can return nil (and the old code silently did nothing). Fall back to
    the application main form so a resizable ShowModal window still gets a
    transient parent and the OHOS modality marker. }
  if ParentForm = nil then
    ParentForm := Application.MainForm;
  if (ParentForm = nil) or (ParentForm.Handle = 0) then Exit;
  ParentWI := TWaylandWindowInfo(ParentForm.Handle);
  if (ParentWI = nil) or (ParentWI.Toplevel = nil) then Exit;

  WI.Toplevel.SetParent(ParentWI.Toplevel);
  { OHOS-level modality for resizable ShowModal windows. Fixed-size
    dialogs are already created as modal OHOS subwindows; only a
    resizable ShowModal form needs the explicit marker. The app_id suffix
    is consumed by tl_set_app_id and turned into a {"type":"modal"} event. }
  if not (ACustomForm.BorderStyle in [bsDialog, bsSingle, bsToolWindow]) then
    WI.Toplevel.SetAppId('org.lazarus.customdrawn.modal');
end;

class procedure TCDWSCustomForm.CloseModal(const ACustomForm: TCustomForm);
var
  WI: TWaylandWindowInfo;
begin
  { LCL calls this before hiding the form. Drop the marker so the
    compositor can release OHOS application modality; the modal window
    itself is normally destroyed right afterwards. }
  if ACustomForm.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(ACustomForm.Handle);
  if (WI = nil) or (WI.Toplevel = nil) then Exit;
  WI.Toplevel.SetAppId('org.lazarus.customdrawn');
end;

{ Tear down the Wayland-side state of a popup form so the surface
  vanishes from the screen. Used for both LCL Hide (Self.Close ->
  caHide -> SetVisible(False) -> ShowHide) and grab-dismiss via
  popup_done. The LCL TCustomForm survives so caching schemes like
  TCDWSPopupMenu.Popup's CDPopUpMenus list keep working; only the
  Wayland objects are dropped. The next Show on this same handle
  would re-allocate them, but customdrawnwsmenus.pas creates a fresh
  TCDPopUpMenuForm each time so that path doesn't actually exercise. }
class procedure TCDWSCustomForm.WLTeardownPopup(WI: TWaylandWindowInfo);
var
  i: Integer;
begin
  if WI = nil then Exit;
  if (WI.Popup = nil) and not WI.PopupPending then Exit;

  { The popup overlaid a rectangle of the parent's surface.  Repaint it:
    library dropdowns (TyControls and similar) may have painted their list
    into the parent's canvas before being reparented, and without this the
    closed dropdown leaves a ghost in the parent until some unrelated
    control invalidates the same rectangle. }
  if (WI.ParentWI <> nil) and (WI.ParentWI.LCLForm <> nil) then
    WI.ParentWI.LCLForm.Invalidate;

  { Tooltip-safety invariant (rule (2)): if the popup we're tearing
    down is the parent of the active tooltip, dismiss the tooltip
    first. Otherwise our xdg_popup.destroy on WI would land while it
    still has a live child popup -> "destroy popup with children"
    protocol error. The .Hide call recurses through ShowHide ->
    WLTeardownPopup for the tooltip; FWlActiveTooltip is cleared at
    the bottom of that recursive call. }
  if (CDWidgetset.FWlActiveTooltip <> nil)
     and (CDWidgetset.FWlActiveTooltip <> WI)
     and (CDWidgetset.FWlActiveTooltip.ParentWI = WI) then
  begin
    if CDWidgetset.FWlActiveTooltip.LCLForm <> nil then
      CDWidgetset.FWlActiveTooltip.LCLForm.Hide;
  end;

  if CDWidgetset.FWlPointerFocus  = WI then CDWidgetset.FWlPointerFocus  := nil;
  if CDWidgetset.FWlKeyboardFocus = WI then CDWidgetset.FWlKeyboardFocus := nil;
  WLFreeSlotView(WI);
  if WI.PoolData <> nil then
  begin
    FpMUnMap(WI.PoolData, WI.PoolSize);
    WI.PoolData := nil;
    WI.PoolSize := 0;
  end;
  for i := Low(WI.PoolBuffers) to High(WI.PoolBuffers) do
    if WI.PoolBuffers[i] <> nil then
    begin
      WI.PoolBuffers[i].DestroyRequest;
      WI.PoolBuffers[i] := nil;
    end;
  { The frame snapshot belongs to the surface that is going away; keeping it
    would compare the next show against stale pixels. }
  if WI.PrevFrame <> nil then
  begin
    FreeMem(WI.PrevFrame);
    WI.PrevFrame := nil;
    WI.PrevFrameSize := 0;
  end;
  if WI.FrameCb <> nil then
  begin
    CDWidgetset.FWlDisplay.Unregister(WI.FrameCb);
    FreeAndNil(WI.FrameCb);
    WI.FramePending := False;
  end;
  WI.PoolSlot := -1;
  if WI.Pool      <> nil then begin WI.Pool.DestroyRequest;       WI.Pool := nil; end;
  if WI.Popup     <> nil then begin WI.Popup.DestroyRequest;      WI.Popup := nil; end;
  if WI.XdgSurf   <> nil then begin WI.XdgSurf.DestroyRequest;    WI.XdgSurf := nil; end;
  if WI.Surface   <> nil then begin WI.Surface.DestroyRequest;    WI.Surface := nil; end;
  WI.HasConfigure := False;
  WI.PendingDraw  := False;
  WI.PopupPending := False;
  WI.ParentWI     := nil;
  WI.PopupIsMenu  := False;
  WI.PopupMenuIndex := -1;
  WI.PopupFromHover := False;
  { The input region is surface state; the surface just went away. }
  WI.InputRegionSet := False;
  if CDWidgetset.FWlActiveTooltip = WI then
    CDWidgetset.FWlActiveTooltip := nil;
  CDWidgetset.FWlDisplay.Connection.Flush;
end;

class procedure TCDWSCustomForm.ShowHide(const AWinControl: TWinControl);
var
  WI: TWaylandWindowInfo;
  WSet: TCDWidgetSet;
  ParentWI: TWaylandWindowInfo;
  Anchor: TRect;
begin
  if AWinControl.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(AWinControl.Handle);
  WSet := CDWidgetset;

  { Toplevel hide path.  Modeless TyControls dialogs (Find/Replace/
    Progress) close with caHide; without destroying the surface stack the
    OHOS window stayed on screen forever.  Keep the LCL form alive and
    recreate the stack in the Show branch below.  Never tear down the
    application's primary window: its OHOS window has no destroy event. }
  if not WLIsPopupClass(WI.LCLForm) then
  begin
    if not AWinControl.Visible then
    begin
      if WI.LCLForm <> Application.MainForm then
        WLTeardownToplevel(WI);
      Exit;
    end;
    if (WI.Surface = nil) and AWinControl.Visible then
    begin
      WLCreateToplevelStack(WI);
      WI.Surface.Commit;
      WSet.FWlDisplay.Connection.Flush;
      Exit;
    end;
  end;

  if WLIsPopupClass(WI.LCLForm) and not AWinControl.Visible then
  begin
    { Hide path for popup-class forms: tear down Wayland objects so the
      surface vanishes immediately. Without this the dropdown stays on
      screen until the popup role is torn down -- Self.Close from HandleItemClick lands here
      with Visible=False, but customdrawn's default ShowHide is a
      no-op. }
    WLTeardownPopup(WI);
    Exit;
  end;

  { Re-show after a previous teardown: WLTeardownPopup destroyed the
    wl_surface / xdg_surface so the popup could vanish, but the LCL
    handle survives. THintWindow specifically gets reused across many
    hover cycles, so we have to recreate the role-less surface stack
    and mark the popup pending again -- the deferred create block
    below then attaches a fresh xdg_popup with the new bounds. }
  if WLIsPopupClass(WI.LCLForm) and AWinControl.Visible
     and (WI.Surface = nil) then
  begin
    WI.Surface := WSet.FWlCompositor.CreateSurface;
    WI.XdgSurf := WSet.FXdgWmBase.GetXdgSurface(WI.Surface);
    WI.XdgSurf.OnConfigure := @WSet.WLHandleSurfaceConfigure;
    WI.PopupPending := True;
  end;

  { Deferred xdg_popup creation. By the time TCDWSPopupMenu.Popup
    reaches here, the popup form's Left / Top / Width / Height +
    child items are all settled (DoCreateHandle ran early during
    Canvas access for TextHeight measurement, when only Left / Top
    were known). Attach the popup role with the now-correct bounds
    and issue the first commit so the compositor sends configure. }
  if WI.PopupPending and AWinControl.Visible then
  begin
    ParentWI := WSet.WLChoosePopupParent(WI.LCLForm);
    if ParentWI <> nil then
    begin
      WI.ParentWI := ParentWI;
      if not WSet.WLComputePopupAnchorRect(WI.LCLForm, ParentWI, Anchor) then
        Anchor := Bounds(0, 0, 1, 1);
      WSet.WLCreatePopupForWindow(WI, ParentWI, Anchor);
      WI.PopupLeft := WI.LCLForm.Left;
      WI.PopupTop  := WI.LCLForm.Top;
      WI.PopupPending := False;
      WI.Surface.Commit;
      WSet.FWlDisplay.Connection.Flush;
    end
    else if WaylandTrace then
      Trace('  popup', 'no parent window for popup, staying unmapped');
  end;

  WI.PendingDraw := True;
end;

class function TCDWSCustomForm.GetText(const AWinControl: TWinControl;
  var AText: String): Boolean;
var
  WI: TWaylandWindowInfo;
begin
  { Wayland has no request for reading another client's title from the
    compositor. For our own form, return the title cached by SetText;
    do not read Caption here because Caption routes back through this
    widgetset method once the handle exists. }
  if AWinControl.Handle = 0 then
    Exit(False);
  WI := TWaylandWindowInfo(AWinControl.Handle);
  AText := WI.Title;
  Result := True;
end;

class function TCDWSCustomForm.GetTextLen(const AWinControl: TWinControl;
  var ALength: Integer): Boolean;
var
  S: String;
begin
  Result := GetText(AWinControl, S);
  if Result then
    ALength := Length(S)
  else
    ALength := 0;
end;

class procedure TCDWSCustomForm.SetText(const AWinControl: TWinControl;
  const AText: String);
var
  WI: TWaylandWindowInfo;
begin
  if AWinControl.Handle = 0 then Exit;
  WI := TWaylandWindowInfo(AWinControl.Handle);
  WI.Title := AText;
  if Assigned(WI.Toplevel) then
    WI.Toplevel.SetTitle(AText);
end;

class function TCDWSCustomForm.GetClientBounds(const AWincontrol: TWinControl;
  var ARect: TRect): Boolean;
begin
  ARect := Bounds(0, 0, AWinControl.Width, AWinControl.Height);
  Result := True;
end;

class function TCDWSCustomForm.GetClientRect(const AWincontrol: TWinControl;
  var ARect: TRect): Boolean;
begin
  ARect := Bounds(0, 0, AWinControl.Width, AWinControl.Height);
  Result := True;
end;
