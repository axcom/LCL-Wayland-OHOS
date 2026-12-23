{%MainUnit customdrawnint.pas}
{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }
{******************************************************************************
                  All CustomDrawn interface support routines
                   Initial Revision  : Sat Jan 17 19:00:00 2004


  !! Keep alphabetical !!

 ******************************************************************************
 Implementation
 ******************************************************************************

 *****************************************************************************
  This file is part of the Lazarus Component Library (LCL)

  See the file COPYING.modifiedLGPL.txt, included in this distribution,
  for details about the license.
 *****************************************************************************
}

//##apiwiz##sps##   // Do not remove

(*

function TQtWidgetSet.AddEventHandler(AHandle: TLCLHandle; AFlags: dword;
  AEventHandler: TWaitHandleEvent; AData: PtrInt): PEventHandler;
{
  QSocketNotifier requires 1 notifier per event type
  and doesn't provide userdata in the callback. We need to
  make a map of socket -> userdata to store userdata
  and also create 3 notifiers for each event. We also need to
  use our own constants for the event types in the userland callback.
  For simplicity same as GTK G_IO values are used here and
  their ORs will be emulated. The callback will always only get
  1 event tho.
}

  function CreateQt4NotifierRec(aNR: PWaitHandleEventHandler;
           const aType: QSocketNotifierType; aCallback: QSocketNotifier_activated_Event): PWaitHandleEventHandler;
  var
    qsn: QSocketNotifierH;
    qsn_hook: QSocketNotifier_hookH;
    i: QSocketNotifierType;
  begin
    if aNR = nil then begin
      Result := new(PWaitHandleEventHandler);
      for i := QSocketNotifierRead to QSocketNotifierException do begin
        Result^.qsn[i] := nil; // nil them so removeeventhandler can find out what to free
        Result^.qsn_hook[i] := nil;
      end;
    end else
      Result := aNR;

    qsn := QSocketNotifier_create(aHandle, aType);
    qsn_hook := QSocketNotifier_hook_create(qsn);
    QSocketNotifier_hook_hook_activated(qsn_hook, aCallback); // todo: !!

    Result^.qsn[aType] := qsn;
    Result^.qsn_hook[aType] := qsn_hook;
  end;

begin
  Result := nil;

  if AFlags and (EVE_IO_READ or EVE_IO_WRITE or EVE_IO_ERROR) = 0 then
    Exit; // no flag set, no dice

  if AFlags and EVE_IO_READ = EVE_IO_READ then
    Result := CreateQt4NotifierRec(Result, QSocketNotifierRead, @SocketNotifierRead_cb);

  if AFlags and EVE_IO_WRITE = EVE_IO_WRITE then
    Result := CreateQt4NotifierRec(Result, QSocketNotifierWrite, @SocketNotifierWrite_cb);

  if AFlags and EVE_IO_ERROR = EVE_IO_ERROR then
    Result := CreateQt4NotifierRec(Result, QSocketNotifierException, @SocketNotifierError_cb);

  PWaitHandleEventHandler(Result)^.user_callback := AEventHandler;
  PWaitHandleEventHandler(Result)^.udata := aData;
  PWaitHandleEventHandler(Result)^.socket := AHandle;

  if FSocketEventMap.HasId(aHandle) then begin // if we encounter this (shouldn't happen)
    Debugln('TQtWidgetSet.AddEventHandler Duplicate handle: ' + IntToStr(aHandle));
    FSocketEventMap.Delete(aHandle); // delete the previous one, potentially losing it..
  end;
  FSocketEventMap.Add(AHandle, Result);
end;

function TQtWidgetSet.AddPipeEventHandler(AHandle: TLCLHandle;
  AEventHandler: TPipeEvent; AData: PtrInt): PPipeEventHandler;
begin
  // todo
  Result := nil;
end;

function TQtWidgetSet.AddProcessEventHandler(AHandle: TLCLHandle;
  AEventHandler: TChildExitEvent; AData: PtrInt): PProcessEventHandler;
begin
  // todo
  Result := nil;
end;*)

{------------------------------------------------------------------------------
  Function: CreateEmptyRegion
  Params:
  Returns: valid empty region
 ------------------------------------------------------------------------------}
function TCDWidgetSet.CreateEmptyRegion: hRGN;
begin
  Result:= HRGN(TLazRegion.Create());
end;

(*{------------------------------------------------------------------------------
  Function: CreateStandardCursor
  Params:
  Returns:
 ------------------------------------------------------------------------------}
function TQtWidgetSet.CreateStandardCursor(ACursor: SmallInt): HCURSOR;
var
  CursorShape: QtCursorShape;
begin
  Result := 0;
  if ACursor < crLow then Exit;
  if ACursor > crHigh then Exit;

  // TODO: map is better
  case ACursor of
    crNone      : CursorShape := QtBlankCursor;
    crArrow     : CursorShape := QtArrowCursor;
    crCross     : CursorShape := QtCrossCursor;
    crIBeam     : CursorShape := QtIBeamCursor;
    crSizeAll   : CursorShape := QtSizeAllCursor;
    crSizeNESW  : CursorShape := QtSizeBDiagCursor;
    crSizeNS    : CursorShape := QtSizeVerCursor;
    crSizeNWSE  : CursorShape := QtSizeFDiagCursor;
    crSizeWE    : CursorShape := QtSizeHorCursor;
    crSizeNW    : CursorShape := QtSizeFDiagCursor;
    crSizeN     : CursorShape := QtSizeVerCursor;
    crSizeNE    : CursorShape := QtSizeBDiagCursor;
    crSizeW     : CursorShape := QtSizeHorCursor;
    crSizeE     : CursorShape := QtSizeHorCursor;
    crSizeSW    : CursorShape := QtSizeBDiagCursor;
    crSizeS     : CursorShape := QtSizeVerCursor;
    crSizeSE    : CursorShape := QtSizeFDiagCursor;
    crUpArrow   : CursorShape := QtUpArrowCursor;
    crHourGlass : CursorShape := QtWaitCursor;
    crHSplit    : CursorShape := QtSplitHCursor;
    crVSplit    : CursorShape := QtSplitVCursor;
    crNo        : CursorShape := QtForbiddenCursor;
    crAppStart  : CursorShape := QtBusyCursor;
    crHelp      : CursorShape := QtWhatsThisCursor;
    crHandPoint : CursorShape := QtPointingHandCursor;
  else
    CursorShape := QtCursorShape(-1);
  end;
  if CursorShape <> QtCursorShape(-1) then
    Result := HCURSOR(TQtCursor.Create(CursorShape));
end;

function TQtWidgetSet.CreateRubberBand(const ARect: TRect; const ABrush: HBrush): HWND;
begin
  // todo: think of ABrush
  Result := HWND(QRubberBand_create(QRubberBandRectangle));
  QRubberBand_setGeometry(QRubberBandH(Result), @ARect);
  QWidget_show(QRubberBandH(Result));
end;

procedure TQtWidgetSet.DrawDefaultDockImage(AOldRect, ANewRect: TRect; AOperation: TDockImageOperation);
begin
  if FDockImage = nil then
    FDockImage := QRubberBand_create(QRubberBandRectangle);

  QRubberBand_setGeometry(FDockImage, @ANewRect);
  case AOperation of
    disShow: QWidget_show(FDockImage);
    disHide: QWidget_hide(FDockImage);
  end;
end;

procedure TQtWidgetSet.DrawGrid(DC: HDC; const R: TRect; DX, DY: Integer);
var
  QtDC: TQtDeviceContext absolute DC;
  X, Y: Integer;
  W, H: Integer;
begin
  if not IsValidDC(DC) then
    exit;
  QtDC.save;
  try
    W := (R.Right - R.Left - 1) div DX;
    H := (R.Bottom - R.Top - 1) div DY;

    for X := 0 to W do
      for Y := 0 to H do
        QtDC.drawPoint(R.Left + X * DX, R.Top + Y * DY + 1);
  finally
    QtDC.restore;
  end;
end;

procedure TQtWidgetSet.DestroyRubberBand(ARubberBand: HWND);
begin
  QWidget_destroy(QRubberBandH(ARubberBand));
end;

{------------------------------------------------------------------------------
  Function: FontIsMonoSpace
  Params:
  Returns:
 ------------------------------------------------------------------------------}
function TQtWidgetSet.FontIsMonoSpace(Font: HFont): Boolean;
var
  QtFontInfo: QFontInfoH;
begin
  Result := IsValidGDIObject(Font);
  if Result then
  begin
    QtFontInfo := QFontInfo_create(TQtFont(Font).FHandle);
    try
  	  Result := QFontInfo_fixedPitch(QtFontInfo);
    finally
	    QFontInfo_destroy(QtFontInfo);
    end;
  end;
end;*)

function TCDWidgetSet.GetAvailableNativeCanvasTypes(DC: HDC; AAllowFallbackToParent: Boolean = False): TNativeCanvasTypes;
begin
  Result := [nctLazCanvas];
end;

function TCDWidgetSet.GetAvailableNativeHandleTypes(Handle: HWND; AAllowFallbackToParent: Boolean = False): TNativeHandleTypes;
var
  lBaseControl: TCDBaseControl absolute Handle;
begin
  Result := [];
  {$ifdef CD_HasNativeFormHandle}
  if Handle = 0 then Exit;
  if (lBaseControl is TCDForm) or AAllowFallbackToParent then
    Result := [CDBackendNativeHandle];
  {$endif}
end;

(*function TQtWidgetSet.GetDesignerDC(WindowHandle: HWND): HDC;
var
  Widget: TQtWidget;
begin
  Widget := TQtWidget(WindowHandle);

  if (Widget <> nil) and (Widget is TQtDesignWidget) then
    Result := TQtDesignWidget(Widget).DesignContext
  else
    Result := 0;

  if Result = 0 then
    Result := GetDC(WindowHandle);
end;*)

function TCDWidgetSet.GetNativeCanvas(DC: HDC; AHandleType: TNativeCanvasType; AAllowFallbackToParent: Boolean = False): PtrInt;
begin
  Result := 0;
  if AHandleType = nctLazCanvas then Result := PtrInt(DC);
end;

function TCDWidgetSet.GetNativeHandle(Handle: HWND; AHandleType: TNativeHandleType; AAllowFallbackToParent: Boolean = False): PtrInt;
var
  lBaseControl: TCDBaseControl absolute Handle;
  lFormHandle: TCDForm;
  lForm: TCustomForm;
begin
  Result := 0;
  {$ifdef CD_HasNativeFormHandle}
  if Handle = 0 then Exit;
  if (lBaseControl is TCDForm) or AAllowFallbackToParent then
  begin
    if (lBaseControl is TCDWinControl) then
    begin
      lForm := Forms.GetParentForm((lBaseControl as TCDWinControl).WinControl);
      if lForm = nil then Exit;
      lFormHandle := TCDForm(lForm.Handle);
    end
    else
      lFormHandle := TCDForm(lBaseControl);

    if AHandleType = CDBackendNativeHandle then
    begin
      Result := lFormHandle.NativeHandle;
    end;
  end;
  {$endif}
end;

(*function TQtWidgetSet.IsDesignerDC(WindowHandle: HWND; DC: HDC): Boolean;
begin
  Result := (WindowHandle <> 0) and (TQtWidget(WindowHandle) is TQtDesignWidget);
  if Result then
    Result := TQtDesignWidget(WindowHandle).DesignContext = DC;
end;*)

function TCDWidgetSet.IsScreenDC(ADC: HDC): Boolean;
begin
  Result := (ADC = HDC(Self.ScreenDC));
end;

function TCDWidgetSet.IsCDIntfControl(AWinControl: TObject): Boolean;
begin
  Result := IsIntfControl(TWinControl(AWinControl));
end;

function TCDWidgetSet.RadialPie(DC: HDC; x1, y1, x2, y2, Angle1, Angle2: Integer): Boolean;
begin
  Result := IsValidDC(DC);
{  if Result then
    QPainter_drawPie(TQtDeviceContext(DC).Widget, x1, y1, x2, y2, Angle1, Angle2);}
end;

{------------------------------------------------------------------------------
  Function: RawImage_CreateBitmaps
  Params: ARawImage:
          ABitmap:
          AMask:
          ASkipMask: When set, no mask is created
  Returns:

  This functions is for TBitmap support

  The memory allocation code was added because it is necessary for
  TBitmap.LoadFromDevice support. For other operations it isnt needed

  Make sure to copy the image into a new buffer here!!! If we just pass the memory
  from our main TLazIntfImage then it will make a double release and corrupt the memory
  See bug 21274
 ------------------------------------------------------------------------------}
function TCDWidgetSet.RawImage_CreateBitmaps(const ARawImage: TRawImage; out ABitmap, AMask: HBitmap; ASkipMask: Boolean): Boolean;
var
  NewData, NewMaskData: PByte;
  lRawImage: TRawImage;
  lBitmap: TCDBitmap;
begin
  {$ifdef VerboseCDBitmap}
  DebugLn(Format(':>[TCDWidgetSet.RawImage_CreateBitmaps] ARawImage.Description=%s', [ARawImage.Description.AsString]));
  {$endif}

  Result := False;
  ABitmap := 0;
  AMask := 0;
  NewMaskData := nil;

  // Copy the data (see bug 21274 as to why it is necessary)
  if ARawImage.DataSize > 0 then
  begin
    NewData := AllocMem(ARawImage.DataSize);
    System.Move(ARawImage.Data^, NewData^, ARawImage.DataSize);
  end
  else
    NewData := nil;
  {$ifdef VerboseCDBitmap}
  DebugLn(Format(':[TCDWidgetSet.RawImage_CreateBitmaps] Data=%x Data size=%d NewData=%x',
    [PtrUInt(ARawImage.Data), ARawImage.DataSize, PtrUInt(NewData)]));
  {$endif}

  // this is only a rough implementation, there is no check against bitsperpixel
  lBitmap := TCDBitmap.Create;
  ABitmap := HBITMAP(lBitmap);
  System.Move(ARawImage, lRawImage, SizeOf(TRawImage));
  lRawImage.Data := NewData;
  lRawImage.Mask := nil;//Setting it to NewMaskData crashes
  lRawImage.Palette := nil;
  lBitmap.Image := TLazIntfImage.Create(lRawImage, True);
  Result := ABitmap <> 0;

  // Also create a bitmap for the mask
  if (not ASkipMask) then
  begin
    // The Mask data
    if (ARawImage.Mask <> nil) and (ARawImage.MaskSize > 0) then
    begin
      NewMaskData := GetMem(ARawImage.MaskSize);
      System.Move(ARawImage.Mask^, NewMaskData^, ARawImage.MaskSize);
    end
    else
      NewMaskData := nil;

    lBitmap := TCDBitmap.Create;
    AMask := HBITMAP(lBitmap);
    lRawImage.Description.Init_BPP1(ARawImage.Description.Width, ARawImage.Description.Height);
    lRawImage.Data := NewMaskData;
    lRawImage.DataSize := ARawImage.MaskSize;
    lRawImage.Mask := nil;
    lRawImage.Palette := nil;
    lBitmap.Image := TLazIntfImage.Create(lRawImage, True);
  end;

  {$ifdef VerboseCDBitmap}
  DebugLn(Format(':<[TCDWidgetSet.RawImage_CreateBitmaps] out ABitmap=%x AMask=%x', [ABitmap, AMask]));
  {$endif}
end;

{------------------------------------------------------------------------------
  Function: RawImage_DescriptionFromBitmap
  Params: ABitmap:
          ADesc:
  Returns:

  Describes the inner format utilized by CustomDrawn + the specific information for this image
 ------------------------------------------------------------------------------}
function TCDWidgetSet.RawImage_DescriptionFromBitmap(ABitmap: HBITMAP; out ADesc: TRawImageDescription): Boolean;
var
  CDBitmap: TCDBitmap;
  lRawImage: TRawImage;
begin
  {$ifdef VerboseCDBitmap}
  DebugLn(Format('[TCDWidgetSet.RawImage_DescriptionFromBitmap] ABitmap=%x', [ABitmap]));
  {$endif}

  Result := IsValidBitmap(ABitmap);
  if not Result then
  begin
    DebugLn('[RawImage_DescriptionFromBitmap] Invalid ABitmap');
    Exit;
  end;

  CDBitmap := TCDBitmap(ABitmap);

  CDBitmap.Image.GetRawImage(lRawImage);
  ADesc := lRawImage.Description;
end;

{------------------------------------------------------------------------------
  Function: RawImage_DescriptionFromDevice
  Params: ADC:
          ADesc:
  Returns:
 ------------------------------------------------------------------------------}
function TCDWidgetSet.RawImage_DescriptionFromDevice(ADC: HDC; out ADesc: TRawImageDescription): Boolean;
var
  lSize: TPoint;
begin
  Result := true;

  if ADC = 0 then
  begin
    GetDeviceSize(ADC, lSize);
    ADesc.Init_BPP32_A8R8G8B8_BIO_TTB(lSize.X, lSize.Y);
    Exit;
  end;

  ADesc := TLazIntfImage(TLazCanvas(ADC).Image).DataDescription;
end;

{------------------------------------------------------------------------------
  Function: RawImage_FromBitmap
  Params: ABitmap:
          AMask:
          ARect:
          ARawImage:
  Returns:

  Creates a raw image from a bitmap
 ------------------------------------------------------------------------------}
procedure CDBleedMaskedPixels32(AData: PByte; ADataSize: PtrUInt;
  const ADesc: TRawImageDescription;
  AMaskData: PByte; AMaskDataSize: PtrUInt;
  const AMaskDesc: TRawImageDescription);
{ Copy the RGB bits of a neighbouring opaque pixel into masked (transparent)
  pixels of a 32-bit RGBA raw image, a few pixels deep. The alpha of masked
  pixels is cleared later by the consumer; padding their RGB avoids the colour
  of the keyed background (e.g. clFuchsia) bleeding into edges when a
  straight-alpha scaler enlarges the image. }
var
  Width, Height, x, y, Pass, idx, i, NewlyCount: Integer;
  ColorStride, MaskStride: PtrUInt;
  Filled: array of Boolean;
  NewlyFilled: array of Integer;
  RGBMask, SrcPixel: Cardinal;
  P: PCardinal;
  MaskByte: Byte;

  function PhysRow(AY: Integer): Integer;
  begin
    if ADesc.LineOrder = riloBottomToTop then
      Result := Height - 1 - AY
    else
      Result := AY;
  end;

  function MaskPhysRow(AY: Integer): Integer;
  begin
    if AMaskDesc.LineOrder = riloBottomToTop then
      Result := Height - 1 - AY
    else
      Result := AY;
  end;

  function IsMaskedAt(AX, AY: Integer): Boolean;
  begin
    MaskByte := (AMaskData + PtrUInt(MaskPhysRow(AY)) * MaskStride)[AX shr 3];
    if ADesc.MaskBitOrder = riboReversedBits then
      Result := (MaskByte and (Byte(1) shl (7 - (AX and 7)))) <> 0
    else
      Result := (MaskByte and (Byte(1) shl (AX and 7))) <> 0;
  end;

  function PixelPtr(AX, AY: Integer): PCardinal;
  begin
    Result := PCardinal(AData + PtrUInt(PhysRow(AY)) * ColorStride + PtrUInt(AX) * 4);
  end;

  function ChannelMask(APrec, AShift: Byte): Cardinal;
  begin
    if (APrec = 0) or (APrec > 8) or (AShift > 24) or (Integer(AShift) + Integer(APrec) > 32) then
      Result := 0
    else
      Result := ((Cardinal(1) shl APrec) - 1) shl AShift;
  end;

begin
  if (AData = nil) or (AMaskData = nil) or (ADataSize = 0) or (AMaskDataSize = 0)
    or (ADesc.Format <> ricfRGBA) or (ADesc.BitsPerPixel <> 32)
    or (ADesc.MaskBitsPerPixel <> 1) or (ADesc.MaskShift <> 0)
    or (ADesc.Width = 0) or (ADesc.Height = 0)
    or (AMaskDesc.Width <> ADesc.Width)
    or (AMaskDesc.Height <> ADesc.Height) then
    Exit;

  RGBMask := ChannelMask(ADesc.RedPrec, ADesc.RedShift)
    or ChannelMask(ADesc.GreenPrec, ADesc.GreenShift)
    or ChannelMask(ADesc.BluePrec, ADesc.BlueShift);
  if RGBMask = 0 then Exit;

  Width := ADesc.Width;
  Height := ADesc.Height;
  ColorStride := ADesc.BytesPerLine;
  MaskStride := AMaskDesc.BytesPerLine;
  if (ColorStride < PtrUInt(Width) * 4) or (MaskStride = 0)
    or (ADataSize < ColorStride * PtrUInt(Height))
    or (AMaskDataSize < MaskStride * PtrUInt(Height)) then
    Exit;

  SetLength(Filled, Width * Height);
  for y := 0 to Height - 1 do
    for x := 0 to Width - 1 do
      Filled[y * Width + x] := not IsMaskedAt(x, y);

  SetLength(NewlyFilled, Width * Height);
  for Pass := 1 to 8 do
  begin
    NewlyCount := 0;
    for y := 0 to Height - 1 do
      for x := 0 to Width - 1 do
      begin
        idx := y * Width + x;
        if Filled[idx] then Continue;

        if (x > 0) and Filled[idx - 1] then
          SrcPixel := PixelPtr(x - 1, y)^
        else if (x + 1 < Width) and Filled[idx + 1] then
          SrcPixel := PixelPtr(x + 1, y)^
        else if (y > 0) and Filled[idx - Width] then
          SrcPixel := PixelPtr(x, y - 1)^
        else if (y + 1 < Height) and Filled[idx + Width] then
          SrcPixel := PixelPtr(x, y + 1)^
        else
          Continue;

        P := PixelPtr(x, y);
        P^ := (P^ and not RGBMask) or (SrcPixel and RGBMask);
        NewlyFilled[NewlyCount] := idx;
        Inc(NewlyCount);
      end;

    if NewlyCount = 0 then Break;
    for i := 0 to NewlyCount - 1 do
      Filled[NewlyFilled[i]] := True;
  end;
end;

function TCDWidgetSet.RawImage_FromBitmap(out ARawImage: TRawImage; ABitmap, AMask: HBITMAP; ARect: PRect = nil): Boolean;
var
  Desc: TRawImageDescription absolute ARawImage.Description;
  CDBitmap: TCDBitmap;
  lBmpRawImage: TRawImage;
  lMaskRawImage: TRawImage;
  NewData: PByte;
  NewMaskData: PByte;
  (*var
    Image: TQtImage absolute ABitmap;
    Mask: TQtImage absolute AMask;

    WorkImage, WorkMask: TQtImage;
    R: TRect;
    Width, Height: Integer;
    InvertPixels: Boolean;
    Px: QRgb;*)
begin
  {$ifdef VerboseCDBitmap}
  DebugLn(Format('[TCDWidgetSet.RawImage_FromBitmap] ABitmap=%x', [ABitmap]));
  {$endif}

  Result := IsValidBitmap(ABitmap);
  if not Result then
  begin
    DebugLn('[RawImage_FromBitmap] Invalid ABitmap');
    Exit;
  end;

  CDBitmap := TCDBitmap(ABitmap);

  ARawImage.Init;
  RawImage_DescriptionFromBitmap(ABitmap, Desc);

  // Copy the data
  CDBitmap.Image.GetRawImage(lBmpRawImage);
  if lBmpRawImage.DataSize > 0 then
  begin
    NewData := AllocMem(lBmpRawImage.DataSize);
    System.Move(lBmpRawImage.Data^, NewData^, lBmpRawImage.DataSize);
  end
  else
    NewData := nil;

  ARawImage.Data := NewData;
  ARawImage.DataSize := lBmpRawImage.DataSize;

  { CustomDrawn keeps the 1bpp transparency mask in a separate TCDBitmap (AMask).
    The colour bitmap's description can still carry stale mask fields
    (RawImage_CreateBitmaps copies the whole description but drops its Mask), so
    either publish the mask data/description from AMask or clear the mask fields
    explicitly. Without this, TLazIntfImage.Masked is always False (or reads a
    phantom mask) and masked images such as clFuchsia-keyed glyphs lose
    transparency. }
  if IsValidBitmap(AMask) and (TCDBitmap(AMask).Image <> nil) then
  begin
    TCDBitmap(AMask).Image.GetRawImage(lMaskRawImage);
    if (lMaskRawImage.Data <> nil) and (lMaskRawImage.DataSize > 0)
      and (lMaskRawImage.Description.Width = Desc.Width)
      and (lMaskRawImage.Description.Height = Desc.Height) then
    begin
      NewMaskData := AllocMem(lMaskRawImage.DataSize);
      System.Move(lMaskRawImage.Data^, NewMaskData^, lMaskRawImage.DataSize);
      ARawImage.Mask := NewMaskData;
      ARawImage.MaskSize := lMaskRawImage.DataSize;
      Desc.MaskBitsPerPixel := lMaskRawImage.Description.BitsPerPixel;
      Desc.MaskShift := lMaskRawImage.Description.RedShift;
      Desc.MaskBitOrder := lMaskRawImage.Description.BitOrder;
      Desc.MaskLineEnd := lMaskRawImage.Description.LineEnd;
      CDBleedMaskedPixels32(NewData, lBmpRawImage.DataSize, Desc,
        NewMaskData, lMaskRawImage.DataSize, lMaskRawImage.Description);
    end
    else
    begin
      Desc.MaskBitsPerPixel := 0;
      Desc.MaskShift := 0;
      Desc.MaskBitOrder := riboBitsInOrder;
      Desc.MaskLineEnd := rileDWordBoundary;
    end;
  end
  else
  begin
    Desc.MaskBitsPerPixel := 0;
    Desc.MaskShift := 0;
    Desc.MaskBitOrder := riboBitsInOrder;
    Desc.MaskLineEnd := rileDWordBoundary;
  end;

(*  if ARect = nil
  then begin
    Width := Image.Width;
    Height := Image.Height;
    R := Rect(0, 0, Width, Height)
  end
  else begin
    R := ARect^;
    Width := R.Right - R.Left;
    Height := R.Bottom - R.Top;
  end;
  
  if (Width = Image.Width) and (Height = Image.Height)
  then begin
    WorkImage := Image;
    WorkMask := Mask;
  end
  else begin
    WorkImage := TQtImage.Create;
    WorkImage.CopyFrom(Image.FHandle, R.Left, R.Top, Width, Height);
    if Mask <> nil then
    begin
      WorkMask := TQtImage.Create;
      WorkMask.CopyFrom(Mask.FHandle, R.Left, R.Top, Width, Height);
    end
    else
      WorkMask := nil;
  end;

  Desc.Width := WorkImage.width;
  Desc.Height := WorkImage.height;

  // copy data
  ARawImage.DataSize := WorkImage.numBytes;
  ReAllocMem(ARawImage.Data, ARawImage.DataSize);
  if ARawImage.DataSize > 0 then
    Move(WorkImage.bits^, ARawImage.Data^, ARawImage.DataSize);

  if WorkMask <> nil then
  begin
    Desc.MaskLineEnd := rileDWordBoundary;
    Desc.MaskBitOrder := riboReversedBits;
    Desc.MaskBitsPerPixel := 1;
    ARawImage.MaskSize := WorkMask.numBytes;
    ReAllocMem(ARawImage.Mask, ARawImage.MaskSize);
    if ARawImage.MaskSize > 0 then
    begin
      InvertPixels := False;
      if WorkImage <> nil then
      begin
        Px := QImage_pixel(WorkImage.FHandle, 0, 0);
        InvertPixels :=
          not QImage_hasAlphaChannel(WorkMask.FHandle) and
          not QImage_hasAlphaChannel(WorkImage.FHandle) and
          // invert only if WorkImage is RGB32 fmt and allGray
          (WorkImage.getFormat = QImageFormat_RGB32) and
          QImage_allGray(WorkImage.FHandle) and
          ((Px = 0) or (Px = $FF))
      end;
      if InvertPixels then
        WorkMask.invertPixels(QImageInvertRGB);
      Move(WorkMask.bits^, ARawImage.Mask^, ARawImage.MaskSize);
      if InvertPixels then
        WorkMask.invertPixels(QImageInvertRGB);
    end;
  end;
  
  if WorkImage <> Image then
    WorkImage.Free;
  if WorkMask <> Mask then
    WorkMask.Free;*)

  Result := True;
end;

(*{------------------------------------------------------------------------------
  Function: RawImage_FromDevice
  Params: ADC:
          ARect:
          ARawImage:
  Returns:

  This function is utilized when the function TBitmap.LoadFromDevice is called

  The main use for this function is to get a screenshot. It may have other uses,
   but this is the only one implemented here.

  MWE: exept for the desktop, there is always a bitmep selected in the DC.
       So get this internal bitmap and pass it to RawImage_FromBitmap
 ------------------------------------------------------------------------------}
function TQtWidgetSet.RawImage_FromDevice(out ARawImage: TRawImage; ADC: HDC; const ARect: TRect): Boolean;
var
  Desc: TRawImageDescription absolute ARawImage.Description;

  //SrcWidth, SrcHeight: Integer;
  WinID: Cardinal;
  DCSize: TSize;
  Pixmap: TQtPixmap;
  Image: QImageH;
  Context: TQtDeviceContext;
  
  procedure RawImage_FromImage(AImage: QImageH);
  begin
    ARawImage.DataSize := QImage_numBytes(AImage);
    ARawImage.Data := GetMem(ARawImage.DataSize);
    Move(QImage_bits(AImage)^, ARawImage.Data^, ARawImage.DataSize);
    ARawImage.Mask := nil;
  end;
  
begin
  {$ifdef VerboseQtWinAPI}
    WriteLn('Trace:> [WinAPI GetRawImageFromDevice] SrcDC: ', dbghex(ADC),
     ' SrcWidth: ', dbgs(ARect.Right - ARect.Left),
     ' SrcHeight: ', dbgs(ARect.Bottom - ARect.Top));
  {$endif}

  // todo: copy only passed rectangle

  Result := True;

  ARawImage.Init;
  FillStandardDescription(ARawImage.Description);
  Context := TQtDeviceContext(ADC);

  with DCSize, Context.getDeviceSize do
  begin
    cx := x;
    cy := y;
  end;

  if Context.Parent <> nil then
  begin
    Pixmap := TQtPixmap.Create(@DCSize);
    WinID := QWidget_winId(Context.Parent);
    try
      // if you have dual monitors then getDeviceSize return
      // more width than screen width, but grabWindow will only grab one
      // screen, so its width will be less
      // Solution: we can either pass prefered size to grabWindow or
      // correct Description size after. I see the first solution as more correct.
      Pixmap.grabWindow(WinID, 0, 0, DCSize.cx, DCSize.cy);
      Image := QImage_Create;
      Pixmap.toImage(Image);
      RawImage_FromImage(Image);
      QImage_destroy(Image);
    finally
      Pixmap.Free;
    end;
  end else
  begin
    if Context.vImage <> nil then
      RawImage_FromImage(Context.vImage.FHandle)
    else
    if Context.ParentPixmap <> nil then
    begin
      Image := QImage_create();
      QPixmap_toImage(Context.ParentPixmap, Image);
      RawImage_FromImage(Image);
      QImage_destroy(Image);
    end else
      Result := False;
  end;

  // In this case we use the size of the context
  Desc.Width := DCSize.cx;
  Desc.Height := DCSize.cy;

  {$ifdef VerboseQtWinAPI}
    WriteLn('Trace:< [WinAPI GetRawImageFromDevice]');
  {$endif}
end;*)

{------------------------------------------------------------------------------
  Function: RawImage_QueryDescription
  Params: AFlags:
          ADesc:
  Returns:
 ------------------------------------------------------------------------------}
function TCDWidgetSet.RawImage_QueryDescription(AFlags: TRawImageQueryFlags; var ADesc: TRawImageDescription): Boolean;
begin
  {$ifdef VerboseCDBitmap}
  DebugLn(Format('[TCDWidgetSet.RawImage_QueryDescription] AFlags=%s', [RawImageQueryFlagsToString(AFlags)]));
  {$endif}

  // The default implementation is good enough, don't change this without a very good reason
  Result := inherited RawImage_QueryDescription(AFlags, ADesc);
end;

(*function TQtWidgetSet.ReleaseDesignerDC(Window: HWND; DC: HDC): Integer;
begin
  Result := 1;
end;

procedure TQtWidgetSet.RemoveEventHandler(var AHandler: PEventHandler);
var
  wheh: PWaitHandleEventHandler;
  i: QSocketNotifierType;
begin
  wheh := PWaitHandleEventHandler(aHandler);
  FSocketEventMap.Delete(wheh^.socket); // delete from the map

  for i := QSocketNotifierRead to QSocketNotifierException do
    if Assigned(wheh^.qsn[i]) then begin
      QSocketNotifier_destroy(wheh^.qsn[i]);
      QSocketNotifier_hook_destroy(wheh^.qsn_hook[i]);
    end;
  dispose(wheh);
  aHandler := nil;
end;

procedure TQtWidgetSet.RemovePipeEventHandler(var AHandler: PPipeEventHandler);
begin
  // todo
end;

procedure TQtWidgetSet.RemoveProcessEventHandler(var AHandler: PProcessEventHandler);
begin
  // todo
end;

procedure TQtWidgetSet.SetEventHandlerFlags(AHandler: PEventHandler;
  NewFlags: dword);
var
  wheh: PWaitHandleEventHandler;
  do_read: boolean;
  do_write: boolean;
  do_error: boolean;
begin
  wheh := PWaitHandleEventHandler(aHandler);

  do_read := NewFlags and EVE_IO_READ = EVE_IO_READ;
  do_write := NewFlags and EVE_IO_WRITE = EVE_IO_WRITE;
  do_error := NewFlags and EVE_IO_ERROR = EVE_IO_ERROR;

  QSocketNotifier_setEnabled(wheh^.qsn[QSocketNotifierRead], do_read);
  QSocketNotifier_setEnabled(wheh^.qsn[QSocketNotifierWrite], do_write);
  QSocketNotifier_setEnabled(wheh^.qsn[QSocketNotifierException], do_error);
end;

procedure TQtWidgetSet.SetRubberBandRect(const ARubberBand: HWND; const ARect: TRect);
begin
  QRubberBand_setGeometry(QRubberBandH(ARubberBand), @ARect);
end;*)

{$ifndef CD_HasNativeSelectItemDialog}
function TCDWidgetset.ShowSelectItemDialog(const AItems: TStrings; APos: TPoint): Boolean;
var
  i: Integer;
  lPopUpMenu: TPopUpMenu;
  lCurItem: TMenuItem;
  lCtrl: TWinControl;
  lStrip, lAnchorWidth: Integer;
  M: TWlWindowMetrics;
  HasMetrics: Boolean;
  ClientPos: TPoint;
  OwnerWI: TWaylandWindowInfo;
  DropCount: Integer;
  lCombo: TCustomComboBox;
begin
  lPopUpMenu := TPopupMenu.Create(nil);
  { Standard TComboBox's DropDownCount.  The custom-drawn menu has no
    native scrollbar, so TCDWSPopupMenu.Popup wraps tall combo lists in a
    TScrollBox when Tag is positive; normal menus leave Tag at 0.  The
    owner control is resolved below, so start with the LCL default and
    update Tag once the hit-test/active-control fallback has run. }
  DropCount := 8;
  lPopUpMenu.Tag := DropCount;
  for i := 0 to AItems.Count-1 do
  begin
    lCurItem := TMenuItem.Create(lPopUpMenu);
    lPopUpMenu.Items.Add(lCurItem);
    lCurItem.Caption := AItems[i];
  end;
  { APos is the owner control's bottom-left in screen coordinates.  The
    pointer-focus window is the normal owner; a keyboard-opened dropdown
    (F4/Alt+Down) may have no pointer inside any window, so fall back to
    the keyboard focus and then the active form.  Without this fallback
    the anchor width stayed 1 and the popup could not match the combo. }
  OwnerWI := FWlPointerFocus;
  if (OwnerWI = nil) or (OwnerWI.LCLForm = nil) then
    OwnerWI := FWlKeyboardFocus;
  if ((OwnerWI = nil) or (OwnerWI.LCLForm = nil)) and
     (Screen.ActiveCustomForm <> nil) then
    OwnerWI := WLFindFormWindowInfo(Screen.ActiveCustomForm);
  if (OwnerWI <> nil) and (OwnerWI.LCLForm <> nil) then
  begin
    lStrip := OwnerWI.DecorHeight + OwnerWI.MenuHeight;
    HasMetrics := (OwnerWI.Surface <> nil) and
      WLGetWindowMetrics(OwnerWI.Surface.Id, M);
    if HasMetrics then
      ClientPos := Point(APos.X - M.content_left, APos.Y - M.content_top)
    else
      ClientPos := APos;
    lAnchorWidth := 0;
    lCtrl := FindControlWhichReceivedEvent(OwnerWI.LCLForm,
      OwnerWI.Children, ClientPos.X, Max(0, ClientPos.Y - 1));
    { Keyboard path: the hit-test above can fail when the combo was focused
      without a recent pointer move.  Use the active control's width so the
      dropdown is at least as wide as the combo. }
    if (lCtrl = nil) and (Screen.ActiveControl <> nil) and
       (GetParentForm(Screen.ActiveControl) = OwnerWI.LCLForm) then
      lCtrl := Screen.ActiveControl;
    if lCtrl <> nil then lAnchorWidth := lCtrl.Width;
    { Prefer the actual combo under the anchor (mouse path) and fall back
      to the focused control (keyboard path).  The hit-test returns the
      injected TCDIntfComboBox, which exposes the LCL TCustomComboBox that
      owns DropDownCount. }
    lCombo := nil;
    if lCtrl is TCDComboBox then
      lCombo := TCDComboBox(lCtrl).GetLCLComboBox
    else if lCtrl is TCustomComboBox then
      lCombo := TCustomComboBox(lCtrl);
    if (lCombo = nil) and (Screen.ActiveControl is TCustomComboBox) then
      lCombo := TCustomComboBox(Screen.ActiveControl);
    if lCombo <> nil then
      DropCount := lCombo.DropDownCount;
    if DropCount < 1 then DropCount := 8;
    lPopUpMenu.Tag := DropCount;
    if HasMetrics then
      FWlNextPopupAnchor := Bounds(
        APos.X - M.content_left,
        APos.Y + lStrip - M.content_top,
        Max(lAnchorWidth, 1), 1)
    else
      FWlNextPopupAnchor := Bounds(APos.X, APos.Y + lStrip,
        Max(lAnchorWidth, 1), 1);
    FWlHasNextPopupAnchor := True;
  end;
  lPopUpMenu.OnClose := @HandleSelectItemDialogClose;
  lPopUpMenu.PopUp(APos.X, APos.Y);
  Result := True;
end;

procedure TCDWidgetset.HandleSelectItemDialogClose(ASender: TObject);
begin
  //ASender.Free; Crashes in X11 =( Fix me!!!
end;

{$endif}

(*function TQtWidgetSet.TextUTF8Out(DC: HDC; X, Y: Integer; Str: PChar; Count: Longint): Boolean;
begin
  Result := False;
  if IsValidDC(DC) then
    Result := TextOut(DC, X, Y, Str, Count);
end;*)

//##apiwiz##eps##   // Do not remove, no wizard declaration after this line
