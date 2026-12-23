{
 *****************************************************************************
 *                          CustomDrawnWSDialogs.pp                          *
 *                              --------------                               * 
 *                                                                           *
 *                                                                           *
 *****************************************************************************

 *****************************************************************************
  This file is part of the Lazarus Component Library (LCL)

  See the file COPYING.modifiedLGPL.txt, included in this distribution,
  for details about the license.
 *****************************************************************************
}
unit CustomDrawnWSDialogs;

{$mode objfpc}{$H+}
{$I customdrawndefines.inc}

{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }

{ This copy of customdrawndefines.inc belongs to the Wayland interface
  directory: every unit that includes it is part of the Wayland widgetset.
  lazbuild/IDE compile the LCL package (entry point lcl.pas -> lcl.pas uses
  AllLCLIntfUnits) without passing -dCD_Wayland on the command line, and
  defines written in one unit do not reliably reach the units compiled
  before it in the uses chain. Deriving the backend here makes every unit
  in this directory take the Wayland branches regardless of the entry
  point (demo project, LCL package or make); without it the default
  backend selection below picks CD_X11 and the build fails or silently
  links X11 code. }
{$IFNDEF CD_Wayland}
{$DEFINE CD_Wayland}
{$ENDIF}

{$ifdef Darwin}
{$modeswitch objectivec1}{$H+}// modeswitch seams to deactivate H+
{$endif}

// For now default to Android for arm-linux,
// because LCL-CustomDrawn is our main Android widgetset.
// Remove this when Android gets it's own target
{$ifdef UNIX}{$ifndef Darwin}{$ifdef CPUARM}
  {$define Android}
{$endif}{$endif}{$endif}


// Check if a backend which can be utilized in multiple-systems is already defined
{$if defined(CD_X11) or defined(CD_Android) or defined(CD_Wayland)}
{$else}
  // Choosing the default backend
  {$ifdef Windows}
    {$define CD_WINDOWS}
  {$endif}
  {$ifdef UNIX}
    {$ifdef Darwin}
      {$define CD_Cocoa}
    {$else}
      {$ifdef Android}
        {$define CD_Android}
      {$else}
        {$define CD_X11}
      {$endif}
    {$endif}
  {$endif}
{$endif}

// Default options for various backends
{$if defined(CD_Android)}
  {$define CD_UseNativeText}
  {$define CD_HasNativeSelectItemDialog}
{$endif}
{$if defined(CD_WINDOWS)}
  //{$define CD_UseNativeText}
{$endif}
{$if defined(CD_X11)}
  {$define CD_UseNativeMonitors}
{$endif}

// ==================
// Other options
// ==================

// ==================
// Android options
// ==================
{.$define VerboseCDShowSelectItemDialog}

// ==================
// X11 options
// ==================
{$define CD_X11_NewNativePaint}
{$define CD_X11_UseLCL_MainLoop}
{$define CD_X11_UseNewTimer}
{$define CD_X11_SmartPaint}

// ==================
// X11 experimental options
// ==================
{$ifdef CD_X11}
// To be able to use TThreads, UseCThreads must be defined in the application!
{ $ifdef UseCTthreads}
 {$ifdef CD_X11_UseNewTimer}
   {.$define TimerUseCThreads}
 {$endif}
{ $endif}
{$endif}

// ==================
// Debug options
// ==================
{.$define VerboseCDPaintProfiler}
{.$define Verbose_CD_X11_Timer}
{.$define CD_Debug_TTF}
{.$define VerboseCDDrawing}
{.$define VerboseCDBitmap}
{.$define VerboseCDForms}
{.$define VerboseCDX11WinAPI}
{.$define VerboseCDEvents}
{.$define VerboseCDAccessibility}
{.$define VerboseCDClipboard}
{.$define VerboseCDFocus}
{.$define VerboseCDKeyInput}
{.$define VerboseCDInjectedControlNames}

interface

uses
  // RTL
  SysUtils, Classes, Types,
//  {$ifdef CD_Windows}Windows, customdrawn_WinProc,{$endif}
//  {$ifdef CD_Cocoa}MacOSAll, CocoaAll, customdrawn_cocoaproc, CocoaGDIObjects,{$endif}
//  {$ifdef CD_X11}X, XLib, XUtil, BaseUnix, customdrawn_x11proc,{$ifdef CD_UseNativeText}xft, fontconfig,{$endif}{$endif}
//  {$ifdef CD_Android}customdrawn_androidproc, jni, bitmap, log, keycodes,{$endif}
  // LCL
  // RTL + LCL
  LCLType, LCLProc, Dialogs, Controls, Forms, Graphics,
  // Widgetset
  WSDialogs, WSLCLClasses,
  customdrawncontrols, customdrawnwscontrols, customdrawnproc;

type

  { TCDWSCommonDialog }

  TCDWSCommonDialog = class(TWSCommonDialog)
  published
{    class function CreateHandle(const ACommonDialog: TCommonDialog): TLCLHandle; override;
    class procedure DestroyHandle(const ACommonDialog: TCommonDialog); override;
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;}
  end;

  { TCDWSFileDialog }

  TCDWSFileDialog = class(TWSFileDialog)
  published
    { System file picker (OHOS): Document / Photo / Audio / Save.  On other
      targets the dialog falls back to mrCancel. }
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;
  end;

  { TCDWSOpenDialog }

  TCDWSOpenDialog = class(TWSOpenDialog)
  published
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;
  end;

  { TCDWSSaveDialog }

  TCDWSSaveDialog = class(TWSSaveDialog)
  published
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;
  end;

  { TCDWSSelectDirectoryDialog }

  TCDWSSelectDirectoryDialog = class(TWSSelectDirectoryDialog)
  published
{    class function CreateHandle(const ACommonDialog: TCommonDialog): TLCLHandle; override;
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;}
  end;

  { TCDWSColorDialog }

  TCDWSColorDialog = class(TWSColorDialog)
  published
{    class function CreateHandle(const ACommonDialog: TCommonDialog): TLCLHandle; override;
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;}
  end;

  { TCDWSColorButton }

  TCDWSColorButton = class(TWSColorButton)
  published
  end;

  { TCDWSFontDialog }

  TCDWSFontDialog = class(TWSFontDialog)
  published
{    class function CreateHandle(const ACommonDialog: TCommonDialog): TLCLHandle; override;
    class procedure ShowModal(const ACommonDialog: TCommonDialog); override;}
  end;


implementation

{$ifdef OHOS}
uses
  lcl_ohos_system, ohosfileio;

const
  { Matches the host picker maximum for a multi-select open dialog. }
  WLPickerMaxMultiSelect = 100;

procedure ShowOHOSFileDialog(Dlg: TFileDialog); forward;
{$endif}

{ ------------------------------------------------------------------ }
{ Shared implementation                                              }
{ ------------------------------------------------------------------ }

procedure DoShowFileDialog(const ACommonDialog: TCommonDialog);
var
  Dlg: TFileDialog;
begin
  if not (ACommonDialog is TFileDialog) then Exit;
  Dlg := TFileDialog(ACommonDialog);
  { Default: cancel; the picker code below sets mrOk only after at least one
    non-empty URI was returned with code 0. }
  Dlg.UserChoice := mrCancel;
  Dlg.Files.Clear;
  {$ifdef OHOS}
  ShowOHOSFileDialog(Dlg);
  {$endif}
end;

{$ifdef OHOS}

function JsonEscape(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #8: Result := Result + '\b';
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #12: Result := Result + '\f';
      #13: Result := Result + '\r';
    else
      if Ord(C) < 32 then
        Result := Result + '\u' + IntToHex(Ord(C), 4)
      else
        Result := Result + C;
    end;
  end;
end;

procedure CollectFilterSuffixes(const AFilter: string; ASuffixes: TStrings);
var
  Rest, Part, Group, Pat, Suffix: string;
  Idx, P, Sep, I: Integer;
  Valid: Boolean;
begin
  if (AFilter = '') or (ASuffixes = nil) then Exit;
  { Filter groups are 'Description|patterns|Description|patterns...'; only
    the odd (0-based) pattern parts carry file masks. }
  Rest := AFilter;
  Idx := 0;
  while Rest <> '' do
  begin
    P := Pos('|', Rest);
    if P > 0 then
    begin
      Part := Copy(Rest, 1, P - 1);
      Delete(Rest, 1, P);
    end
    else
    begin
      Part := Rest;
      Rest := '';
    end;
    if (Idx mod 2) = 1 then
    begin
      Group := Part;
      while Group <> '' do
      begin
        Sep := Pos(';', Group);
        if Sep > 0 then
        begin
          Pat := Copy(Group, 1, Sep - 1);
          Delete(Group, 1, Sep);
        end
        else
        begin
          Pat := Group;
          Group := '';
        end;
        Pat := LowerCase(Trim(Pat));
        if Pat = '' then Continue;
        if Pat = '*.*' then Continue;
        if Copy(Pat, 1, 2) = '*.' then
          Suffix := Copy(Pat, 2, MaxInt)
        else if Pat[1] = '.' then
          Suffix := Pat
        else
          Continue;
        if (Suffix = '.*') or (Length(Suffix) < 2) then Continue;
        Valid := True;
        for I := 2 to Length(Suffix) do
          if not (Suffix[I] in ['a'..'z', '0'..'9', '_', '-', '+', '.']) then
          begin
            Valid := False;
            Break;
          end;
        if not Valid then Continue;
        if ASuffixes.IndexOf(Suffix) < 0 then
          ASuffixes.Add(Suffix);
      end;
    end;
    Inc(Idx);
  end;
end;

procedure ClassifySuffixes(ASuffixes: TStrings;
  out AHasImage, AHasVideo, AHasAudio, AHasOther: Boolean);
var
  I: Integer;
  S: string;
begin
  AHasImage := False;
  AHasVideo := False;
  AHasAudio := False;
  AHasOther := False;
  for I := 0 to ASuffixes.Count - 1 do
  begin
    S := LowerCase(Trim(ASuffixes[I]));
    if (S = '.jpg') or (S = '.jpeg') or (S = '.png') or (S = '.bmp') or
       (S = '.gif') or (S = '.webp') or (S = '.heic') or (S = '.heif') then
      AHasImage := True
    else if (S = '.mp4') or (S = '.mov') or (S = '.mkv') or (S = '.avi') or
            (S = '.3gp') or (S = '.webm') or (S = '.ts') then
      AHasVideo := True
    else if (S = '.mp3') or (S = '.wav') or (S = '.aac') or (S = '.flac') or
            (S = '.ogg') or (S = '.m4a') or (S = '.amr') or (S = '.opus') then
      AHasAudio := True
    else
      AHasOther := True;
  end;
end;

function SuffixListToJson(ASuffixes: TStrings): string;
var
  I: Integer;
begin
  Result := '[';
  for I := 0 to ASuffixes.Count - 1 do
  begin
    if I > 0 then Result := Result + ',';
    Result := Result + '"' + JsonEscape(ASuffixes[I]) + '"';
  end;
  Result := Result + ']';
end;

{ Picker type: 0 Document, 1 Photo (images/videos), 2 Audio, 3 Save. }
function PickerTypeForDialog(Dlg: TFileDialog): Integer;
var
  Suffixes: TStringList;
  HasImage, HasVideo, HasAudio, HasOther: Boolean;
begin
  if Dlg is TSaveDialog then Exit(3);
  Suffixes := TStringList.Create;
  try
    CollectFilterSuffixes(Dlg.Filter, Suffixes);
    ClassifySuffixes(Suffixes, HasImage, HasVideo, HasAudio, HasOther);
  finally
    Suffixes.Free;
  end;
  if HasImage or HasVideo then Exit(1);
  if HasAudio and (not HasOther) then Exit(2);
  Result := 0;
end;

(* Options JSON passed to the host picker:
    Save:   name + suffix list;
    Open:   max + suffix list, plus mime "image", "video" or "image_video"
            for the Photo picker derived from the filter suffixes. *)
function PickerOptionsForDialog(Dlg: TFileDialog; PickerType: Integer): string;
var
  Suffixes: TStringList;
  Max: Integer;
  Mime: string;
  HasImage, HasVideo, HasAudio, HasOther: Boolean;
begin
  Suffixes := TStringList.Create;
  try
    CollectFilterSuffixes(Dlg.Filter, Suffixes);
    if Dlg.InitialDir <> '' then
      WLSystemDiag('picker: InitialDir not mapped, ignored: ' + Dlg.InitialDir);
    if PickerType = 3 then
    begin
      Result := '{"name":"' + JsonEscape(ExtractFileName(Dlg.FileName)) +
        '","suffix":' + SuffixListToJson(Suffixes) + '}';
      Exit;
    end;
    if (Dlg is TOpenDialog) and
       (ofAllowMultiSelect in TOpenDialog(Dlg).Options) then
      Max := WLPickerMaxMultiSelect
    else
      Max := 1;
    Result := '{"max":' + IntToStr(Max) +
      ',"suffix":' + SuffixListToJson(Suffixes);
    if PickerType = 1 then
    begin
      ClassifySuffixes(Suffixes, HasImage, HasVideo, HasAudio, HasOther);
      if HasImage and HasVideo then
        Mime := 'image_video'
      else if HasImage then
        Mime := 'image'
      else if HasVideo then
        Mime := 'video'
      else
        Mime := 'image_video';
      Result := Result + ',"mime":"' + Mime + '"';
    end;
    Result := Result + '}';
  finally
    Suffixes.Free;
  end;
end;

procedure ShowOHOSFileDialog(Dlg: TFileDialog);
var
  ReqId, PickerType, I: Integer;
  Opts: string;
  Res: TWLFilePickerResult;
  Done: Boolean;
  StartTick, Elapsed: QWord;
begin
  if GetCurrentThreadId <> MainThreadID then
  begin
    WLSystemDiag('picker: ShowModal called from a non-main thread, ignored');
    Exit;
  end;
  PickerType := PickerTypeForDialog(Dlg);
  Opts := PickerOptionsForDialog(Dlg, PickerType);
  ReqId := WLNextRequestId;
  if not WLShowFilePicker(ReqId, PickerType, Opts) then
  begin
    WLSystemDiag('picker: host unavailable, req=' + IntToStr(ReqId) +
      ' type=' + IntToStr(PickerType));
    Exit;
  end;
  WLSystemDiag('picker: start req=' + IntToStr(ReqId) +
    ' type=' + IntToStr(PickerType) + ' opts=' + Opts);

  Done := False;
  StartTick := GetTickCount64;
  while (not Done) and
        (GetTickCount64 - StartTick < QWord(WLFilePickerTimeoutMs)) do
  begin
    Application.ProcessMessages;
    WLSystemPump;
    Done := WLFilePickerPoll(ReqId, Res);
    if not Done then
      Sleep(10);
  end;
  Elapsed := GetTickCount64 - StartTick;

  if not Done then
  begin
    WLFilePickerCancel(ReqId);
    WLSystemDiag('picker: timeout req=' + IntToStr(ReqId) +
      ' elapsedMs=' + IntToStr(Elapsed));
    Exit;
  end;

  if Res.Code <> 0 then
  begin
    WLSystemDiag('picker: no selection req=' + IntToStr(ReqId) +
      ' code=' + IntToStr(Res.Code) + ' elapsedMs=' + IntToStr(Elapsed));
    Exit;
  end;

  for I := 0 to High(Res.Uris) do
    if Res.Uris[I] <> '' then
      Dlg.Files.Add(Res.Uris[I]);
  if Dlg.Files.Count = 0 then
  begin
    WLSystemDiag('picker: empty result req=' + IntToStr(ReqId) +
      ' elapsedMs=' + IntToStr(Elapsed));
    Exit;
  end;
  Dlg.FileName := Dlg.Files[0];
  Dlg.UserChoice := mrOk;
  WLSystemDiag('picker: ok req=' + IntToStr(ReqId) +
    ' count=' + IntToStr(Dlg.Files.Count) +
    ' elapsedMs=' + IntToStr(Elapsed) +
    ' first=' + Dlg.FileName);
end;

{$endif OHOS}

{ ------------------------------------------------------------------ }
{ TCDWSFileDialog / TCDWSOpenDialog / TCDWSSaveDialog                }
{ ------------------------------------------------------------------ }

class procedure TCDWSFileDialog.ShowModal(const ACommonDialog: TCommonDialog);
begin
  DoShowFileDialog(ACommonDialog);
end;

class procedure TCDWSOpenDialog.ShowModal(const ACommonDialog: TCommonDialog);
begin
  DoShowFileDialog(ACommonDialog);
end;

class procedure TCDWSSaveDialog.ShowModal(const ACommonDialog: TCommonDialog);
begin
  DoShowFileDialog(ACommonDialog);
end;

end.
