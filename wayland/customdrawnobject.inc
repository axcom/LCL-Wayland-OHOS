{%MainUnit customdrawnint.pas}
{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }
{
 *****************************************************************************
  This file is part of the Lazarus Component Library (LCL)

  See the file COPYING.modifiedLGPL.txt, included in this distribution,
  for details about the license.
 *****************************************************************************
}
//---------------------------------------------------------------

{ Returns True for controls that benefit from the OSK / IME path on
  focus: edits (csRequiresKeyboardInput is set in TCustomEdit.Create)
  plus listboxes, which consume printable characters for type-ahead
  search and on Wayland route IME commit_string into the same
  TypeAheadAdvance entrypoint. Other csRequiresKeyboardInput-bearing
  classes (e.g. third-party ones the user has added) keep working as
  before. }
function CDNeedsKeyboardInput(AControl: TWinControl): Boolean;
var
  {$ifdef CD_Wayland}
  Ime: IWlImeEditable;
  {$endif}
begin
  { TyControls' self-drawn TTyEdit / TTyMemo do not set
    csRequiresKeyboardInput (and are not TCustomEdit), but they implement
    the public ITyImeEditable composition interface.  Query it by GUID so
    this widgetset stays independent of the TyControls units and does not
    guess from ClassName strings (which could not deliver committed text
    anyway).  Wayland-only: other customdrawn backends have their own IME
    integration inside TyControls and must not get an extra OSK request. }
  Result := (AControl <> nil)
    and ((csRequiresKeyboardInput in AControl.ControlStyle)
         or (AControl is TCustomListBox)
         {$ifdef CD_Wayland}
         or Supports(AControl, IWlImeEditable, Ime)
         {$endif}
        );
end;

procedure TCDWidgetSet.AccumulatingDebugOut(ASender: TObject; AStr: string; var AHandled: Boolean;
  Target: TLazLoggerWriteTarget; Data: Pointer);
begin
  AHandled := Target in [lwtStdOut, lwtStdErr];
  if not AHandled then exit;
  AccumulatedStr := AccumulatedStr + AStr;
end;

function WLFocusControlUsable(AControl: TWinControl;
  ARequireParent: Boolean): Boolean; inline;
begin
  { A focused control can be detached before the next SetFocus arrives:
    LCL's TTreeView.EndEditing sets FEditor.Parent := nil and then calls
    SetFocus on the tree view.  Sending CM_KILLFOCUS to that parentless
    anonymous editor recreates its handle with WndParent=0 (sParentRequired)
    or dereferences a stale object. }
  Result := (AControl <> nil) and
    (not (csDestroying in AControl.ComponentState));
  if Result and ARequireParent then
    Result := (AControl.Parent <> nil) and AControl.HandleAllocated;
end;

procedure TCDWidgetSet.CDSetFocusToControl(ALCLControl, AIntfControl: TWinControl);
var
  lForm, OldFocusedControl, OldFocusedIntfControl: TWinControl;
  OldFocusUsable: Boolean;
begin
  {$ifdef VerboseCDForms}
  if FocusedControl <> nil then DebugLn('[TCDWidgetSet.CDSetFocusToControl] OldFocusedControl=%s:%s', [FocusedControl.Name, FocusedControl.ClassName]);
  if FocusedIntfControl <> nil then DebugLn('[TCDWidgetSet.CDSetFocusToControl] OldIntfFocusedControl=%s:%s', [FocusedIntfControl.Name, FocusedIntfControl.ClassName]);
  if ALCLControl <> nil then DebugLn('[TCDWidgetSet.CDSetFocusToControl] ALCLControl=%s:%s', [ALCLControl.Name, ALCLControl.ClassName]);
  if AIntfControl <> nil then DebugLn('[TCDWidgetSet.CDSetFocusToControl] AIntfControl=%s:%s', [AIntfControl.Name, AIntfControl.ClassName]);
  {$endif}
  OldFocusedControl := FocusedControl;
  OldFocusedIntfControl := FocusedIntfControl;
  if ALCLControl = nil then
  begin
    FocusedControl := nil;
    FocusedIntfControl := nil;
    Exit;
  end;
  lForm := GetParentForm(ALCLControl);
  if (lForm = nil) or (not lForm.HandleAllocated) then
  begin
    { The new target is detached (e.g. an editor being removed).  Drop the
      focus bookkeeping instead of touching TCDForm(nil) or reparenting a
      window without a parent. }
    FocusedControl := nil;
    FocusedIntfControl := nil;
    Exit;
  end;
  if (FocusedControl <> ALCLControl) then
  begin
    { First kill focus in the previous control, but only if it is still
      attached to a parent and not being destroyed.  The old pair is
      skipped together: a detached LCL editor's injected CD control is
      still its child and must not receive focus messages either. }
    OldFocusUsable := WLFocusControlUsable(OldFocusedControl, True);
    if OldFocusUsable then
    begin
      LCLSendKillFocusMsg(OldFocusedControl);
      if WLFocusControlUsable(OldFocusedIntfControl, False) then
        LCLSendKillFocusMsg(OldFocusedIntfControl);
    end
    else
      OldFocusedControl := nil;

    { Publish the new focus before sending CM_SETFOCUS so nested focus
      handlers see a consistent widgetset and form state. }
    FocusedControl := ALCLControl;
    FocusedIntfControl := AIntfControl;
    TCDForm(lForm.Handle).FocusedControl := ALCLControl;
    TCDForm(lForm.Handle).FocusedIntfControl := AIntfControl;

    if WLFocusControlUsable(ALCLControl, True) then
      LCLSendSetFocusMsg(ALCLControl);
    if WLFocusControlUsable(AIntfControl, False) then
      LCLSendSetFocusMsg(AIntfControl);

    // Verify if the virtual keyboard needs to be shown/hidden
    // Only show if there is no hardware keyboard, but hide always in case
    // the user flopped the keyboard in the mean time
    //
    // TCustomListBox doesn't ship with csRequiresKeyboardInput in stock
    // LCL, but it consumes characters for type-ahead search and benefits
    // from the IME path (so kanji / emoji / speech-to-text engines'
    // commit_string events drive TCDListBox.TypeAheadAdvance). Treat it
    // as keyboard-input here without poking the upstream class.
    if OldFocusedControl <> nil then
    begin
      if (CDNeedsKeyboardInput(OldFocusedControl))
       and (not CDNeedsKeyboardInput(ALCLControl)) then
       HideVirtualKeyboard();

      if (not CDNeedsKeyboardInput(OldFocusedControl))
       and (CDNeedsKeyboardInput(ALCLControl)) then
       ShowVirtualKeyboard();
    end
    else if CDNeedsKeyboardInput(ALCLControl) then
      ShowVirtualKeyboard();

    // Invalidate the entire window to reflect the focus change
    LCLIntf.InvalidateRect(lForm.Handle, nil, False);
  end;
end;

function TCDWidgetSet.CreateThemeServices: TThemeServices;
begin
  Result := TCDThemeServices.Create;
end;

procedure TCDWidgetSet.GenericAppInit;
begin
  {$ifndef CD_UseNativeText}
  // if it's the first time, we must create the list
  if FFontPaths.Count = 0 then BackendListFontPaths(FFontPaths, FFontList);
  {$endif}

  // Init stock objects
  FStockBlackBrush := TFPCustomBrush.Create;
  FStockBlackBrush.FPColor := colBlack;
  FStockDKGrayBrush := TFPCustomBrush.Create;
  FStockDKGrayBrush.FPColor := colDkGray;
  FStockGrayBrush := TFPCustomBrush.Create;
  FStockGrayBrush.FPColor := colGray;
  FStockLtGrayBrush := TFPCustomBrush.Create;
  FStockLtGrayBrush.FPColor := colLtGray;
  FStockNullBrush := TFPCustomBrush.Create;
  FStockNullBrush.Style := bsClear;
  FStockWhiteBrush := TFPCustomBrush.Create;
  FStockWhiteBrush.FPColor := colWhite;

  FStockBlackPen := TFPCustomPen.Create;
  FStockBlackPen.FPColor := colBlack;
  FStockNullPen := TFPCustomPen.Create;
  FStockNullPen.Style := psClear;
  FStockWhitePen := TFPCustomPen.Create;
  FStockWhitePen.FPColor := colWhite;

  FDefaultGUIFont := TFPCustomFont.Create;
end;

{------------------------------------------------------------------------------
  Method: TCDWidgetSet.Create
  Params:  None
  Returns: Nothing

  Constructor for the class.
 ------------------------------------------------------------------------------}
constructor TCDWidgetSet.Create;
begin
  inherited Create;

  CDWidgetSet := Self;
  FTerminating := False;
  DefaultFontSize := 10;

  ActivityClassName := 'com/pascal/lcltest/LCLActivity';

  FClipBoardFormats := TStringList.Create;
  FClipBoardFormats.Add('foo'); // 0 is reserved
  FClipBoardFormats.Add('text/plain'); // 1 - text/plain should always be supported

  // To be resistent against backend issues
  CDWidgetset.ScreenFormat := clfARGB32;

  {$ifndef CD_UseNativeText}
  FFontPaths:= TStringList.Create;
  FFontList := THashedStringList.Create;
  FFontList.CaseSensitive:= False;
  TT_Init_FreeType;
  {$endif}

  BackendCreate;
end;

{------------------------------------------------------------------------------
  Method: TQtWidgetSet.Destroy
  Params:  None
  Returns: Nothing

  Destructor for the class.
 ------------------------------------------------------------------------------}
destructor TCDWidgetSet.Destroy;
begin
  BackendDestroy;

  {$ifndef CD_UseNativeText}
  //TT_Done_FreeType; Causes crashes =( Uncomment when bug 21470 is fixed
  FFontPaths.Free;
  FFontList.Free;
  {$endif}

  FClipBoardFormats.Free;

  CDWidgetSet := nil;
  inherited Destroy;
end;

function TCDWidgetSet.LCLPlatform: TLCLPlatform;
begin
  Result:= lpWayland;
end;

function TCDWidgetSet.GetLCLCapability(ACapability: TLCLCapability): PtrUInt;
begin
  case ACapability of
    lcCanDrawOutsideOnPaint: Result := LCL_CAPABILITY_NO;
    {$ifdef CD_Cocoa}
    lcNeedMininimizeAppWithMainForm,
    lcApplicationTitle,
    lcFormIcon:
      Result := LCL_CAPABILITY_NO;
    {$endif}
    lcReceivesLMClearCutCopyPasteReliably: Result := LCL_CAPABILITY_NO;
    lcAntialiasingEnabledByDefault: Result := LCL_CAPABILITY_NO;
    lcAllowChildControlsInNativeControls: Result := LCL_CAPABILITY_YES;
    { Customdrawn-Wayland's ShowModal only sets the xdg_toplevel parent
      hint (window-stacking) -- the compositor doesn't block input to
      the parent surface, and we don't either. Returning NO makes
      TCustomForm.ShowModal call Screen.DisableForms(Self) before the
      modal pump, so the parent's controls become inert until the
      dialog closes. }
    lcModalWindow: Result := LCL_CAPABILITY_NO
  else
    Result := inherited GetLCLCapability(ACapability);
  end;
end;

function TCDWidgetSet.DCGetPixel(CanvasHandle: HDC; X, Y: integer): TGraphicsColor;
var
  LazCanvas: TLazCanvas;
begin
  Result := clNone;

  if not IsValidDC(CanvasHandle) then Exit;
  LazCanvas := TLazCanvas(CanvasHandle);
  
  Result := FPColorToTColor(LazCanvas.Colors[X, Y]);
end;

procedure TCDWidgetSet.DCSetPixel(CanvasHandle: HDC; X, Y: integer; AColor: TGraphicsColor);
var
  LazCanvas: TLazCanvas;
begin
  if not IsValidDC(CanvasHandle) then Exit;
  LazCanvas := TLazCanvas(CanvasHandle);

  LazCanvas.Colors[X, Y] := TColorToFPColor(AColor);
end;

procedure TCDWidgetSet.DCRedraw(CanvasHandle: HDC);
begin
  // TODO: implement me
end;

procedure TCDWidgetSet.DCSetAntialiasing(CanvasHandle: HDC; AEnabled: Boolean);
{var
  DC: TQtDeviceContext;}
begin
{  if IsValidDC(CanvasHandle) then
  begin
    if CanvasHandle = 1 then
      DC := QtDefaultContext
    else
      DC := TQtDeviceContext(CanvasHandle);
    DC.setRenderHint(QPainterAntialiasing, AEnabled);
  end;}
end;

procedure TCDWidgetSet.SetDesigning(AComponent: TComponent);
begin

end;

function CDMessageBoxFunction(Text, Caption : PChar; Flags : Longint) : Integer;
begin
  Result := CDWidgetset.MessageBox(0, Text, Caption, Flags);
end;

//------------------------------------------------------------------------
