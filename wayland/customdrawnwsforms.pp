{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }
{
 *****************************************************************************
 *                            CustomDrawnWSForms.pp                          *
 *                               ------------                                * 
 *                                                                           *
 *                                                                           *
 *****************************************************************************

 *****************************************************************************
  This file is part of the Lazarus Component Library (LCL)

  See the file COPYING.modifiedLGPL.txt, included in this distribution,
  for details about the license.
 *****************************************************************************
}
unit CustomDrawnWSForms;

{$mode objfpc}{$H+}

{$I customdrawndefines.inc}

interface

//{$I qtdefines.inc}

uses
  // RTL
  SysUtils, Classes, types, ctypes, TypInfo,
  {$ifdef CD_Windows}Windows, customdrawn_WinProc,{$endif}
  {$ifdef CD_Cocoa}MacOSAll, CocoaAll, customdrawn_cocoaproc, CocoaUtils, CocoaGDIObjects,{$endif}
  {$ifdef CD_X11}XShm, X, XLib, XUtil, XAtom, customdrawn_x11proc,
    {$ifdef CD_X11_UseATK}atk, {$endif} {unitxft, Xft font support}{$endif}
  {$ifdef CD_Android}customdrawn_androidproc,{$endif}
  {$ifdef CD_Wayland}BaseUnix, waylandwire, waylandcore, xdgshell, xdgdecoration, customdrawn_waylandproc, waylandconfig,{$endif}
  // LazUtils
  LazSysUtils,
  // LCL
  Controls, LCLType, Forms, LCLProc, GraphType, fpimage, fpcanvas, ftfont,
  EasyLazFreeType, IntfGraphics, lazcanvas,
  lazregions, LCLIntf, Lmessages, LazUTF8,
  customdrawncontrols,
  // Widgetset
  InterfaceBase, WSForms, WSProc, WSLCLClasses, LCLMessageGlue,
  customdrawnwscontrols, customdrawnint, customdrawnproc, customdrawnprivate;

type
  { TCDWSScrollingWinControl }

  TCDWSScrollingWinControl = class(TWSScrollingWinControl)
  published
  end;

  { TCDWSScrollBox }

  TCDWSScrollBox = class(TWSScrollBox)
  published
//    class procedure ScrollBy(const AWinControl: TWinControl;
//      DeltaX, DeltaY: integer); override;
  end;

  { TCDWSCustomFrame }

  TCDWSCustomFrame = class(TWSCustomFrame)
  published
//    class procedure ScrollBy(const AWinControl: TWinControl;
//      DeltaX, DeltaY: integer); override;
  end;

  { TCDWSFrame }

  TCDWSFrame = class(TWSFrame)
  published
  end;

  { TCDWSCustomForm }

  TCDWSCustomForm = class(TWSCustomForm)
  public
    {$ifdef CD_Windows}
    class function CalcBorderIconsFlags(const AForm: TCustomForm): dword;
    class function CalcBorderIconsFlagsEx(const AForm: TCustomForm): DWORD;
    class procedure CalcFormWindowFlags(const AForm: TCustomForm;
      var Flags, FlagsEx: dword);
    //class procedure CalculateDialogPosition(var Params: TCreateWindowExParams;
     //Bounds: TRect; lForm: TCustomForm);
    class function GetDesigningBorderStyle(const AForm: TCustomForm): TFormBorderStyle;
    class function CalcBorderStyleFlags(const AForm: TCustomForm): DWORD;
    class function CalcBorderStyleFlagsEx(const AForm: TCustomForm): DWORD;
    class procedure AdjustFormBounds(const AForm: TCustomForm; out SizeRect: TRect);
    class procedure WSWinControl_SetBounds(const AWinControl: TWinControl;
      const ALeft, ATop, AWidth, AHeight: Integer);
    {$endif}
    {$ifdef CD_X11}
    class procedure UpdateMotifWMHints(const AWinControl: TWinControl; CanMaximize: Boolean);
    class procedure SetPosition(const AWinControl: TWinControl; const APosition: TPoint);
    class procedure SetSize(const AWinControl: TWinControl; const ASize: TSize);
    class procedure SetMinMaxSize(const AWinControl: TWinControl; const AMinSize, AMaxSize: TSize);
    class procedure CreateX11Canvas(AWindowInfo: TX11WindowInfo);
    class procedure DrawRawImageToGC(ARawImage: TRawImage;
      ADestWindowInfo: TX11WindowInfo; ADestX, ADestY, ADestWidth, ADestHeight: Integer);
    class function alloc_xshm_image(dpy: PDisplay; vis: PVisual;
      width, height, depth: Integer; out shminfo: TXShmSegmentInfo): PXImage;
    class procedure destroy_xshm_image(img: PXImage; var shminfo: TXShmSegmentInfo);
    class procedure DrawRawImageToGC_XShmPutImage(ARawImage: TRawImage;
      ADestWindowInfo: TX11WindowInfo; ADestX, ADestY, ADestWidth, ADestHeight: Integer);
    class procedure DrawRawImageToGC_XPutImage(ARawImage: TRawImage;
      ADestWindowInfo: TX11WindowInfo; ADestX, ADestY, ADestWidth, ADestHeight: Integer);
    // Event handling
    class procedure EvKeyPressed(const AWinControl: TWinControl;
      AWindowInfo: TX11WindowInfo; var Event: TXKeyEvent);
    class procedure EvKeyReleased(const AWinControl: TWinControl;
      AWindowInfo: TX11WindowInfo; var Event: TXKeyEvent);
    class procedure EvMousePressed(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo;
      var Event: TXButtonEvent);
    class procedure EvMouseReleased(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo;
      var Event: TXButtonEvent);
    class procedure EvMouseEnter(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo);
    class procedure EvMouseLeave(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo);
    class procedure EvMouseMove(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo;
      var Event: TXMotionEvent);
    class procedure EvFocusIn(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo);
    class procedure EvFocusOut(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo);
    class procedure EvPaint(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo);
    class procedure EvPaintEx(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo);
    class procedure EvConfigureNotify(const AWinControl: TWinControl; AWindowInfo: TX11WindowInfo;
      var Event: TXConfigureEvent);
    class procedure EvClientMessage(const AWinControl: TWinControl;
      AWindowInfo: TX11WindowInfo; var Event: TXClientMessageEvent);
    // Key routines
    class function StartComposing(const Event: TXKeyEvent): TKeySym;
    class function X11KeyToLCLKey(AX11Key: TKeySym): Word;
    {$endif}
    {$ifdef CD_Wayland}
    class function WLEnsurePool(WI: TWaylandWindowInfo; AWidth, AHeight: LongInt;
      ADirect: Boolean): Boolean;
    class procedure WLPaintForm(WI: TWaylandWindowInfo);
    class procedure WLTeardownPopup(WI: TWaylandWindowInfo);
    { Pull host window position + maximized state back into the LCL forms.
      Called from the widgetset's low-frequency host-state timer. }
    class procedure WLSyncHostState;
    {$endif}
    class function  DoCreateHandle(const AWinControl: TWinControl; const AParams: TCreateParams): TLCLHandle;
    class procedure DoShowHide(const AWinControl: TWinControl);
  published
    class function  CreateHandle(const AWinControl: TWinControl; const AParams: TCreateParams): TLCLHandle; override;
    class procedure DestroyHandle(const AWinControl: TWinControl); override;

    class procedure SetBounds(const AWinControl: TWinControl;
      const ALeft, ATop, AWidth, AHeight: Integer); override;
    class procedure SetBorderIcons(const AForm: TCustomForm;
                                   const ABorderIcons: TBorderIcons); override;
    class procedure SetFormBorderStyle(const AForm: TCustomForm;
                             const AFormBorderStyle: TFormBorderStyle); override;
//    class procedure SetFormStyle(const AForm: TCustomform; const AFormStyle, AOldFormStyle: TFormStyle); override;
    {$ifdef CD_Wayland}
    class procedure SetRealPopupParent(const ACustomForm: TCustomForm;
       const APopupParent: TCustomForm); override;
    {$endif}
    class procedure SetIcon(const AForm: TCustomForm; const Small, Big: HICON); override;
    class procedure SetAllowDropFiles(const AForm: TCustomForm; AValue: Boolean); override;
    class procedure SetShowInTaskbar(const AForm: TCustomForm; const AValue: TShowInTaskbar); override;
    class procedure ShowModal(const ACustomForm: TCustomForm); override;
    class procedure CloseModal(const ACustomForm: TCustomForm); override;
    class procedure ShowHide(const AWinControl: TWinControl); override;

    class function  GetText(const AWinControl: TWinControl; var AText: String): Boolean; override;
    class function  GetTextLen(const AWinControl: TWinControl; var ALength: Integer): Boolean; override;
    class procedure SetText(const AWinControl: TWinControl; const AText: String); override;
    class function  GetClientBounds(const AWincontrol: TWinControl; var ARect: TRect): Boolean; override;
    class function  GetClientRect(const AWincontrol: TWinControl; var ARect: TRect): Boolean; override;

{    class function  CanFocus(const AWinControl: TWinControl): Boolean; override;
    class procedure CloseModal(const ACustomForm: TCustomForm); override;
    class procedure SetAllowDropFiles(const AForm: TCustomForm; AValue: Boolean); override;
    class procedure SetAlphaBlend(const ACustomForm: TCustomForm;
       const AlphaBlend: Boolean; const Alpha: Byte); override;}
  end;

  { TCDWSForm }

  TCDWSForm = class(TWSForm)
  published
  end;

  { TCDWSHintWindow }

  TCDWSHintWindow = class(TWSHintWindow)
  published
//    class function CreateHandle(const AWinControl: TWinControl; const AParams: TCreateParams): TLCLHandle; override;
  end;

  { TCDWSScreen }

  TCDWSScreen = class(TWSScreen)
  published
  end;

  { TCDWSApplicationProperties }

  TCDWSApplicationProperties = class(TWSApplicationProperties)
  published
  end;


implementation

{$ifdef CD_Wayland}
uses customdrawnwaylandfont
  {$ifdef OHOS}, ohosdraglcl{$endif};
{$endif}

{$ifdef CD_Windows}
  {$include customdrawnwsforms_win.inc}
{$endif}
{$ifdef CD_Cocoa}
  {$include customdrawnwsforms_cocoa.inc}
{$endif}
{$ifdef CD_X11}
  {$include customdrawnwsforms_x11.inc}
{$endif}
{$ifdef CD_Android}
  {$include customdrawnwsforms_android.inc}
{$endif}
{$ifdef CD_Wayland}
{$ifdef WLDIAG_TEXTSHAKE}
var
  WLDiagFrame: LongInt = 0;
  WLDiagPrev: PByte = nil;
  WLDiagRef: PByte = nil;
  WLDiagSize: PtrInt = 0;
  WLDiagSaved: Boolean = False;
  WLDiagDumpCount: Integer = 0;
  WLDiagDumpW: LongInt = 0;
  WLDiagDumpH: LongInt = 0;
  WLDiagSeqCount: Integer = 0;

{ Temporary diagnostic: compare every composed frame with the previous one
  and with the first one, and report how many pixels differ plus their
  bounding box. This separates "the frame content really changes" from
  "the content is stable but presentation flickers". }
procedure WLDiagCopyFrame(AImage: TLazIntfImage; AWidth, AHeight: LongInt;
  Dst: PByte);
var
  Y: LongInt;
begin
  for Y := 0 to AHeight - 1 do
    Move(PByte(AImage.GetDataLineStart(Y))^,
      PByte(PtrUInt(Dst) + PtrUInt(Y) * PtrUInt(AWidth) * 4)^, AWidth * 4);
end;

{ Write a composed frame out as a binary PPM so the actual pixels can be
  inspected offline: a diff count says something moved, only the image says
  what moved. }
procedure WLDiagSavePPMFromImage(AImage: TLazIntfImage; AWidth, AHeight: LongInt;
  const AFileName: string);
var
  F: TFileStream;
  Hdr: string;
  Y, X: LongInt;
  Row, Buf: PByte;
begin
  F := TFileStream.Create(AFileName, fmCreate);
  try
    Hdr := 'P6'#10 + IntToStr(AWidth) + ' ' + IntToStr(AHeight) + #10'255'#10;
    F.WriteBuffer(Hdr[1], Length(Hdr));
    GetMem(Buf, AWidth * 3);
    try
      for Y := 0 to AHeight - 1 do
      begin
        Row := PByte(AImage.GetDataLineStart(Y));
        for X := 0 to AWidth - 1 do
        begin
          Buf[X * 3 + 0] := Row[X * 4 + 2];
          Buf[X * 3 + 1] := Row[X * 4 + 1];
          Buf[X * 3 + 2] := Row[X * 4 + 0];
        end;
        F.WriteBuffer(Buf^, AWidth * 3);
      end;
    finally
      FreeMem(Buf);
    end;
  finally
    F.Free;
  end;
end;

procedure WLDiagSavePPMFromRaw(AData: PByte; AWidth, AHeight: LongInt;
  const AFileName: string);
var
  F: TFileStream;
  Hdr: string;
  Y, X: LongInt;
  Row, Buf: PByte;
begin
  F := TFileStream.Create(AFileName, fmCreate);
  try
    Hdr := 'P6'#10 + IntToStr(AWidth) + ' ' + IntToStr(AHeight) + #10'255'#10;
    F.WriteBuffer(Hdr[1], Length(Hdr));
    GetMem(Buf, AWidth * 3);
    try
      for Y := 0 to AHeight - 1 do
      begin
        Row := PByte(PtrUInt(AData) + PtrUInt(Y) * PtrUInt(AWidth) * 4);
        for X := 0 to AWidth - 1 do
        begin
          Buf[X * 3 + 0] := Row[X * 4 + 2];
          Buf[X * 3 + 1] := Row[X * 4 + 1];
          Buf[X * 3 + 2] := Row[X * 4 + 0];
        end;
        F.WriteBuffer(Buf^, AWidth * 3);
      end;
    finally
      FreeMem(Buf);
    end;
  finally
    F.Free;
  end;
end;

{ Ink weight of a rectangle: sum of (255 - luminance) over pixels darker than
  200. Used to tell whether a label came out bold in the LCL's own offscreen
  image (rendering) or only in the composed frame (composition). }
function WLDiagInk(AImage: TLazIntfImage; X0, Y0, X1, Y1: LongInt): LongInt;
var
  X, Y, Lum: LongInt;
  Row: PByte;
begin
  Result := 0;
  if AImage = nil then Exit;
  if X1 > AImage.Width then X1 := AImage.Width;
  if Y1 > AImage.Height then Y1 := AImage.Height;
  for Y := Y0 to Y1 - 1 do
  begin
    Row := PByte(AImage.GetDataLineStart(Y));
    for X := X0 to X1 - 1 do
    begin
      Lum := (Row[X * 4 + 2] * 299 + Row[X * 4 + 1] * 587 + Row[X * 4] * 114) div 1000;
      if Lum < 200 then
        Inc(Result, 255 - Lum);
    end;
  end;
end;

procedure WLDumpTextShake(WI: TWaylandWindowInfo; AImage: TLazIntfImage;
  AWidth, AHeight: LongInt);var
  Size: PtrInt;
  Y, X, DiffPrev, DiffRef, X0, Y0, X1, Y1: LongInt;
  RowU, RowPrev, RowRef: PtrUInt;
  Buckets: array[0..63] of LongInt;
  BucketStr: string;
begin
  Inc(WLDiagFrame);
  if (AImage = nil) or (AWidth <= 0) or (AHeight <= 0) then Exit;
  { Opt-in pixel dump: WLD_DUMP=1 writes the first frames of every window
    size to /tmp so the composed result can be inspected without a
    compositor-side screenshot tool. }
  if GetEnvironmentVariable('WLD_DUMP') <> '' then
    if (AWidth <> WLDiagDumpW) or (AHeight <> WLDiagDumpH)
       or (WLDiagDumpCount < 3) then
    begin
      WLDiagDumpW := AWidth;
      WLDiagDumpH := AHeight;
      Inc(WLDiagDumpCount);
      WLDiagSavePPMFromImage(AImage, AWidth, AHeight,
        Format('/tmp/wl_%dx%d_%03d.ppm', [AWidth, AHeight, WLDiagDumpCount]));
    end;
  { Sequential dump: enabled by creating /tmp/seq_on (rather than by an env
    var at start-up) so the capture window can be opened right before the
    action under study -- e.g. the frames produced by typing into an edit --
    instead of being spent on start-up paints. }
  if FileExists('/tmp/seq_on') and (AWidth >= 400) and (WLDiagSeqCount < 60) then
  begin
    Inc(WLDiagSeqCount);
    WLDiagSavePPMFromImage(AImage, AWidth, AHeight,
      Format('/tmp/seq_%03d.ppm', [WLDiagSeqCount]));
    WriteLn(StdErr, Format('[seq#%d t=%d] %dx%d',
      [WLDiagSeqCount, LongInt(GetTickCount64), AWidth, AHeight]));
  end;
  Size := PtrInt(AWidth) * 4 * PtrInt(AHeight);
  if WLDiagSize <> Size then
  begin
    ReAllocMem(WLDiagPrev, Size);
    ReAllocMem(WLDiagRef, Size);
    WLDiagSize := Size;
    WLDiagCopyFrame(AImage, AWidth, AHeight, WLDiagPrev);
    WLDiagCopyFrame(AImage, AWidth, AHeight, WLDiagRef);
    WriteLn(StdErr, Format('[paint#%d] reference %dx%d', [WLDiagFrame, AWidth, AHeight]));
    Exit;
  end;
  DiffPrev := 0;
  DiffRef := 0;
  X0 := MaxInt;
  Y0 := MaxInt;
  X1 := -1;
  Y1 := -1;
  FillChar(Buckets, SizeOf(Buckets), 0);
  for Y := 0 to AHeight - 1 do
  begin
    RowU := PtrUInt(AImage.GetDataLineStart(Y));
    RowPrev := PtrUInt(WLDiagPrev) + PtrUInt(Y) * PtrUInt(AWidth) * 4;
    RowRef := PtrUInt(WLDiagRef) + PtrUInt(Y) * PtrUInt(AWidth) * 4;
    for X := 0 to AWidth - 1 do
    begin
      if PInteger(RowU + PtrUInt(X) * 4)^ <> PInteger(RowPrev + PtrUInt(X) * 4)^ then
      begin
        Inc(DiffPrev);
        Inc(Buckets[Y div 20]);
        if X < X0 then X0 := X;
        if X > X1 then X1 := X;
        if Y < Y0 then Y0 := Y;
        if Y > Y1 then Y1 := Y;
      end;
      if PInteger(RowU + PtrUInt(X) * 4)^ <> PInteger(RowRef + PtrUInt(X) * 4)^ then
        Inc(DiffRef);
    end;
  end;
  BucketStr := '';
  for Y := 0 to High(Buckets) do
    if Buckets[Y] > 0 then
      BucketStr := BucketStr + Format('y%d=%d ', [Y * 20, Buckets[Y]]);
  if (DiffPrev > 0) or (DiffRef > 0) then
    WriteLn(StdErr, Format('[paint#%d t=%d] diffprev=%d diffref=%d bbox=%d,%d..%d,%d %s',
      [WLDiagFrame, LongInt(GetTickCount64), DiffPrev, DiffRef, X0, Y0, X1, Y1,
       BucketStr]))
  else
    WriteLn(StdErr, Format('[paint#%d t=%d] identical',
      [WLDiagFrame, LongInt(GetTickCount64)]));
  if (DiffPrev > 300) and (not WLDiagSaved) then
  begin
    WLDiagSaved := True;
    WLDiagSavePPMFromRaw(WLDiagPrev, AWidth, AHeight, '/tmp/wld_prev.ppm');
    WLDiagSavePPMFromImage(AImage, AWidth, AHeight, '/tmp/wld_cur.ppm');
    WriteLn(StdErr, '[saved] frame pair written');
  end;
  WLDiagCopyFrame(AImage, AWidth, AHeight, WLDiagPrev);
  if WLDiagFrame >= 5000 then
  begin
    ReAllocMem(WLDiagPrev, 0);
    ReAllocMem(WLDiagRef, 0);
    WLDiagPrev := nil;
    WLDiagRef := nil;
    WLDiagSize := 0;
  end;
end;
{$endif}
  {$include customdrawnwsforms_wayland.inc}
{$endif}

end.
