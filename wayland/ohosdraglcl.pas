unit ohosdraglcl;

{ LCL / OHOS system drag-and-drop adaptation (target dispatch + source API).

  Bridge callbacks in lcl_ohos_bridge enqueue hover/drop/end events into
  ohosdrag.  OHOSDragPump (called from TCDWidgetSet.WLHostStateTimerProc every
  80 ms on the Pascal UI thread) drains them here:

    hover enter/move/leave -> hit-test -> LCL DoDragMsg(dmDragEnter/Move/Leave)
    drop                   -> fresh hit-test -> dmDragDrop, or
                              Form.IntfDropFiles(local paths) when no control
                              target exists and Form.AllowDropFiles is true
    source end             -> application callback OnSystemDragEnd

  File URIs are never handed to TyZip directly.  Direct sandbox files are used
  as-is; other file:// URIs are staged into cacheDir/dnd/drop-* in a worker
  thread (wlhost_dnd_stage on new hosts handles files and folders in ArkTS;
  older hosts fall back to TOHOSFileStream for regular files). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Controls, Forms, LCLType,
  ohosdrag;

type
  TOHOSSystemDragResult = (osdrFailed, osdrSuccessful, osdrCanceled);
  TOHOSSystemDragEndEvent = procedure(ASessionId: Int64;
    AResult: TOHOSSystemDragResult; AUserData: PtrInt) of object;

  TWLDropDragObject = class(TDragObject)
  private
    FPayload: TOHOSDragPayload;
    FDropAction: LongInt;
    function GetText: string;
    function GetHtml: string;
    function GetUris: TOHOSStringArray;
    function GetImageUris: TOHOSStringArray;
    function GetLinks: TOHOSDragLinks;
  public
    constructor Create(AControl: TControl); override;
    procedure SetSummary(const ASummaryJson: string);
    procedure SetRecords(const ARecordsJson: string);
    function HasFormat(const AMime: string): Boolean;
    function HasType(const AUtf: string): Boolean;
    property Payload: TOHOSDragPayload read FPayload write FPayload;
    property Text: string read GetText;
    property Html: string read GetHtml;
    property Uris: TOHOSStringArray read GetUris;
    property ImageUris: TOHOSStringArray read GetImageUris;
    property Links: TOHOSDragLinks read GetLinks;
    property DropAction: LongInt read FDropAction write FDropAction;
  end;

{ Public application API. }
function WLStartSystemDrag(AForm: TCustomForm; const AData: TOHOSDragData;
  AUserData: PtrInt = 0): Int64;
procedure WLSetOnSystemDragEnd(AHandler: TOHOSSystemDragEndEvent);
procedure WLSetFormDndEnabled(AForm: TCustomForm; AEnabled: Boolean);
function WLSystemDragAvailable: Boolean;
function WLSystemDragTargetAvailable: Boolean;

{ Widgetset / form lifecycle hooks. }
procedure OHOSDragPump;
procedure OHOSSetFormDndEnabled(AForm: TCustomForm; AEnabled: Boolean);
procedure OHOSFormDestroyed(AForm: TCustomForm);
procedure OHOSDragShutdown;

implementation

uses
  SyncObjs, LCLIntf, LCLProc, customdrawn_waylandproc, lcl_ohos_bridge,
  lcl_ohos_system, ohosfileio;

type
  TControlDragAccess = class(TControl)
  public
    function DispatchDrag(AMsg: TDragMessage; APos: TPoint;
      ADragObject: TDragObject; ATarget: TControl): LRESULT;
  end;

  TOHOSHoverState = record
    SurfaceId: LongWord;
    Form: TCustomForm;
    Target: TControl;
    DragObj: TWLDropDragObject;
    LastScreen: TPoint;
    LastClient: TPoint;
    Accepted: Boolean;
    Active: Boolean;
  end;

  TOHOSStageItem = record
    Direct: Boolean;
    DirectPath: string;
    Uri: string;
    IsDir: Boolean;
    DestName: string;
    DestPath: string;
  end;

  TOHOSStageTask = class
  public
    SurfaceId: LongWord;
    Form: TCustomForm;
    StageDir: string;
    Items: array of TOHOSStageItem;
    ResultPaths: TOHOSStringArray;
    ErrorMsg: string;
    Succeeded: Boolean;
  end;

  TOHOSStageThread = class(TThread)
  private
    FTask: TOHOSStageTask;
  protected
    procedure Execute; override;
  public
    constructor Create(ATask: TOHOSStageTask);
  end;

  TOHOSStageNotifier = class
  public
    procedure StageDone(AData: PtrInt);
  end;

  TOHOSDragSessionEntry = record
    SessionId: Int64;
    UserData: PtrInt;
    StartedTick: QWord;
  end;

var
  FHoverStates: array of TOHOSHoverState;
  FOnSystemDragEnd: TOHOSSystemDragEndEvent = nil;
  FDragSessions: array of TOHOSDragSessionEntry;
  FStageSeq: LongInt = 0;
  FStageReqSeq: LongInt = 0;
  FSeqLock: TCriticalSection;
  FStageNotifier: TOHOSStageNotifier;
  FShuttingDown: Boolean = False;
  FDropCleanupDone: Boolean = False;

procedure OHOSDeliverDropFiles(AForm: TCustomForm;
  const APaths: TOHOSStringArray); forward;

function TControlDragAccess.DispatchDrag(AMsg: TDragMessage; APos: TPoint;
  ADragObject: TDragObject; ATarget: TControl): LRESULT;
begin
  Result := DoDragMsg(AMsg, APos, ADragObject, ATarget, False);
end;

{ TWLDropDragObject }

constructor TWLDropDragObject.Create(AControl: TControl);
begin
  inherited Create(AControl);
  FPayload := Default(TOHOSDragPayload);
  FDropAction := OHOS_DROP_ACTION_COPY;
end;

function TWLDropDragObject.GetText: string;
begin
  Result := FPayload.Text;
end;

function TWLDropDragObject.GetHtml: string;
begin
  Result := FPayload.Html;
end;

function TWLDropDragObject.GetUris: TOHOSStringArray;
begin
  Result := FPayload.Uris;
end;

function TWLDropDragObject.GetImageUris: TOHOSStringArray;
begin
  Result := FPayload.ImageUris;
end;

function TWLDropDragObject.GetLinks: TOHOSDragLinks;
begin
  Result := FPayload.Links;
end;

procedure TWLDropDragObject.SetSummary(const ASummaryJson: string);
begin
  OHOSDragApplySummary(ASummaryJson, FPayload);
end;

procedure TWLDropDragObject.SetRecords(const ARecordsJson: string);
begin
  FPayload := OHOSDragPayloadFromRecords(ARecordsJson);
end;

function TWLDropDragObject.HasFormat(const AMime: string): Boolean;
begin
  Result := OHOSDragPayloadHasMime(FPayload, AMime);
end;

function TWLDropDragObject.HasType(const AUtf: string): Boolean;
begin
  Result := OHOSDragPayloadHasType(FPayload, AUtf);
end;

{ ------------------------------------------------------------------ }
{ Window / coordinate helpers                                         }
{ ------------------------------------------------------------------ }

function OHOSFindWindowInfo(ASurfaceId: LongWord): TWaylandWindowInfo;
var
  I: Integer;
  F: TCustomForm;
  WI: TWaylandWindowInfo;
begin
  Result := nil;
  if ASurfaceId = 0 then Exit;
  for I := 0 to Screen.FormCount - 1 do
  begin
    F := Screen.Forms[I];
    if (F = nil) or not F.HandleAllocated or (F.Handle = 0) then Continue;
    WI := TWaylandWindowInfo(F.Handle);
    if (WI <> nil) and (WI.Surface <> nil) and
       (LongWord(WI.Surface.Id) = ASurfaceId) then
      Exit(WI);
  end;
end;

procedure OHOSDeleteTree(const APath: string);
var
  SR: TSearchRec;
  P: string;
begin
  if (APath = '') or not DirectoryExists(APath) then Exit;
  if FindFirst(IncludeTrailingPathDelimiter(APath) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      P := IncludeTrailingPathDelimiter(APath) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then OHOSDeleteTree(P)
      else DeleteFile(P);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  RemoveDir(APath);
end;

{ At the first form registration of a new process, remove drop staging dirs
  left by previous sessions.  A drag cannot be active yet, so deleting all
  drop-* children of cacheDir/dnd is safe. }
procedure OHOSCleanupOldDropStageDirs;
var
  Root: string;
  SR: TSearchRec;
begin
  if FDropCleanupDone then Exit;
  FDropCleanupDone := True;
  try
    Root := IncludeTrailingPathDelimiter(WLGetUserDir(1)) + 'dnd';
    if not DirectoryExists(Root) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(Root) + 'drop-*', faDirectory, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') or
           ((SR.Attr and faDirectory) = 0) then Continue;
        OHOSDeleteTree(IncludeTrailingPathDelimiter(Root) + SR.Name);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  except
    // Best effort: cache eviction also removes leftovers.
  end;
end;

function OHOSFormStillAlive(AForm: TCustomForm): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AForm = nil then Exit;
  for I := 0 to Screen.FormCount - 1 do
    if Screen.Forms[I] = AForm then Exit(True);
end;

function OHOSSurfaceToFormClient(WI: TWaylandWindowInfo;
  ASurfaceX, ASurfaceY: LongInt; out AClient: TPoint): Boolean;
var
  X, Y: LongInt;
begin
  Result := False;
  AClient := Point(0, 0);
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  X := ASurfaceX - WI.ShadowMargin;
  Y := ASurfaceY - WI.ShadowMargin - WI.DecorHeight - WI.MenuHeight;
  if (X < 0) or (Y < 0) then Exit;
  if (X >= WI.LCLForm.ClientWidth) or (Y >= WI.LCLForm.ClientHeight) then Exit;
  AClient := Point(X, Y);
  Result := True;
end;

procedure OHOSSetDragTarget(ADragObj: TWLDropDragObject; ATarget: TControl;
  AScreenPt: TPoint);
begin
  if ADragObj = nil then Exit;
  ADragObj.DragTarget := ATarget;
  ADragObj.DragPos := AScreenPt;
  if ATarget <> nil then
    ADragObj.DragTargetPos := ATarget.ScreenToClient(AScreenPt)
  else
    ADragObj.DragTargetPos := Point(0, 0);
end;

{ Walk from the deepest control under AScreenPt up to AForm, sending AMsg
  (dmDragEnter or dmDragMove) until one control accepts (DoDragMsg returns
  non-zero).  A control with no OnDragOver handler returns 0, so form-level
  OnDragOver handlers still work when the pointer is over a child control.
  Note: if a child handler exists but returns Accept=False, its parent handler
  may still be tried; this is slightly more permissive than TDragPerformer. }
function OHOSFindAcceptingTarget(AForm: TCustomForm; AScreenPt: TPoint;
  ADragObj: TWLDropDragObject; AMsg: TDragMessage): TControl;
var
  C: TControl;
  R: LRESULT;
  Redirect: TControl;
begin
  Result := nil;
  if (AForm = nil) or (ADragObj = nil) then Exit;
  C := FindControlAtPosition(AScreenPt, False);
  if C = nil then C := AForm;
  if not (C is TControl) then Exit;
  OHOSSetDragTarget(ADragObj, nil, AScreenPt);
  R := TControlDragAccess(C).DispatchDrag(dmFindTarget, AScreenPt, ADragObj, nil);
  Redirect := TControl(PtrInt(R));
  if Redirect <> nil then C := Redirect;

  while C <> nil do
  begin
    OHOSSetDragTarget(ADragObj, C, AScreenPt);
    try
      R := TControlDragAccess(C).DispatchDrag(AMsg, AScreenPt, ADragObj, C);
    except
      on E: Exception do
      begin
        WLSystemDiag('drag over exception: ' + E.Message);
        R := 0;
      end;
    end;
    if R <> 0 then Exit(C);
    if C = AForm then Break;
    C := C.Parent;
  end;
  OHOSSetDragTarget(ADragObj, nil, AScreenPt);
  Result := nil;
end;

{ ------------------------------------------------------------------ }
{ Hover state machine                                                 }
{ ------------------------------------------------------------------ }

function OHOSFindHoverState(ASurfaceId: LongWord): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FHoverStates) do
    if FHoverStates[I].Active and (FHoverStates[I].SurfaceId = ASurfaceId) then
      Exit(I);
end;

procedure OHOSFreeHoverState(AIndex: Integer; ASendLeave: Boolean);
var
  St: TOHOSHoverState;
begin
  if (AIndex < 0) or (AIndex > High(FHoverStates)) then Exit;
  St := FHoverStates[AIndex];
  if ASendLeave and (St.Target <> nil) and (St.DragObj <> nil) then
  try
    St.DragObj.DragTarget := St.Target;
    St.DragObj.DragPos := St.LastScreen;
    St.DragObj.DragTargetPos := St.Target.ScreenToClient(St.LastScreen);
    TControlDragAccess(St.Target).DispatchDrag(dmDragLeave, St.LastScreen,
      St.DragObj, St.Target);
  except
    on E: Exception do
      WLSystemDiag('drag leave exception: ' + E.Message);
  end;
  if St.DragObj <> nil then
    St.DragObj.Free;
  Delete(FHoverStates, AIndex, 1);
end;

function OHOSCreateHoverState(WI: TWaylandWindowInfo;
  ASurfaceX, ASurfaceY: LongInt; const ASummaryJson: string): Integer;
var
  St: TOHOSHoverState;
  ClientPt, ScreenPt: TPoint;
  Target: TControl;
  DragObj: TWLDropDragObject;
  Accepted: Boolean;
begin
  Result := -1;
  if (WI = nil) or (WI.LCLForm = nil) or (WI.Surface = nil) then Exit;
  if not OHOSSurfaceToFormClient(WI, ASurfaceX, ASurfaceY, ClientPt) then Exit;
  ScreenPt := WI.LCLForm.ClientToScreen(ClientPt);
  DragObj := TWLDropDragObject.Create(nil);
  DragObj.DragPos := ScreenPt;
  DragObj.SetSummary(ASummaryJson);
  Target := OHOSFindAcceptingTarget(WI.LCLForm, ScreenPt, DragObj, dmDragEnter);
  Accepted := Target <> nil;

  St.SurfaceId := LongWord(WI.Surface.Id);
  St.Form := WI.LCLForm;
  St.Target := Target;
  St.DragObj := DragObj;
  St.LastScreen := ScreenPt;
  St.LastClient := ClientPt;
  St.Accepted := Accepted;
  St.Active := True;
  SetLength(FHoverStates, Length(FHoverStates) + 1);
  Result := High(FHoverStates);
  FHoverStates[Result] := St;
end;

function OHOSMoveHoverState(AIndex: Integer;
  ASurfaceX, ASurfaceY: LongInt): Boolean;
var
  St: ^TOHOSHoverState;
  WI: TWaylandWindowInfo;
  ClientPt, ScreenPt: TPoint;
  OldTarget: TControl;
  OldScreen: TPoint;
begin
  Result := False;
  if (AIndex < 0) or (AIndex > High(FHoverStates)) then Exit;
  St := @FHoverStates[AIndex];
  if not St^.Active or (St^.DragObj = nil) then Exit;
  WI := OHOSFindWindowInfo(St^.SurfaceId);
  if (WI = nil) or (WI.LCLForm <> St^.Form) then
  begin
    OHOSFreeHoverState(AIndex, False);
    Exit;
  end;

  if not OHOSSurfaceToFormClient(WI, ASurfaceX, ASurfaceY, ClientPt) then
  begin
    // Left the LCL client area (e.g. dragged onto CSD title bar): deliver
    // drag leave to the old target now, keep the state for a later re-entry.
    if St^.Target <> nil then
    begin
      OldTarget := St^.Target;
      OldScreen := St^.LastScreen;
      St^.Target := nil;
      St^.Accepted := False;
      St^.DragObj.DragTarget := nil;
      try
        St^.DragObj.DragPos := OldScreen;
        TControlDragAccess(OldTarget).DispatchDrag(dmDragLeave, OldScreen,
          St^.DragObj, OldTarget);
      except
        on E: Exception do WLSystemDiag('drag leave exception: ' + E.Message);
      end;
    end;
    St^.Accepted := False;
    Exit(False);
  end;

  ScreenPt := St^.Form.ClientToScreen(ClientPt);
  if St^.Target <> nil then
  begin
    OHOSSetDragTarget(St^.DragObj, St^.Target, ScreenPt);
    try
      St^.Accepted := TControlDragAccess(St^.Target).DispatchDrag(dmDragMove,
        ScreenPt, St^.DragObj, St^.Target) <> 0;
    except
      on E: Exception do St^.Accepted := False;
    end;
    if not St^.Accepted then
    begin
      // Current target no longer accepts: try to find another (parent etc.)
      OldTarget := St^.Target;
      OldScreen := St^.LastScreen;
      OHOSSetDragTarget(St^.DragObj, OldTarget, OldScreen);
      try
        TControlDragAccess(OldTarget).DispatchDrag(dmDragLeave, OldScreen,
          St^.DragObj, OldTarget);
      except
        on E: Exception do begin end;
      end;
      St^.Target := OHOSFindAcceptingTarget(St^.Form, ScreenPt, St^.DragObj,
        dmDragEnter);
      St^.Accepted := St^.Target <> nil;
    end;
  end
  else
  begin
    St^.Target := OHOSFindAcceptingTarget(St^.Form, ScreenPt, St^.DragObj,
      dmDragEnter);
    St^.Accepted := St^.Target <> nil;
  end;

  St^.LastScreen := ScreenPt;
  St^.LastClient := ClientPt;
  Result := St^.Accepted;
end;

procedure OHOSProcessHover(const AEv: TOHOSHoverEvent);
var
  WI: TWaylandWindowInfo;
  Idx: Integer;
begin
  WI := OHOSFindWindowInfo(AEv.SurfaceId);
  if WI = nil then Exit;
  Idx := OHOSFindHoverState(AEv.SurfaceId);
  case AEv.Kind of
    OHOS_DRAG_KIND_ENTER:
      begin
        if Idx >= 0 then OHOSFreeHoverState(Idx, True);
        OHOSCreateHoverState(WI, AEv.X, AEv.Y, AEv.SummaryJson);
      end;
    OHOS_DRAG_KIND_MOVE:
      begin
        if Idx < 0 then
          OHOSCreateHoverState(WI, AEv.X, AEv.Y, AEv.SummaryJson)
        else
          OHOSMoveHoverState(Idx, AEv.X, AEv.Y);
      end;
    OHOS_DRAG_KIND_LEAVE:
      if Idx >= 0 then OHOSFreeHoverState(Idx, True);
  end;
end;

{ ------------------------------------------------------------------ }
{ Drop handling and file staging                                      }
{ ------------------------------------------------------------------ }

function OHOSJsonEscape(const S: string): string;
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
      #0..#7, #11, #14..#31:
        Result := Result + '\u' + IntToHex(Ord(C), 4);
    else
      Result := Result + C;
    end;
  end;
end;

function OHOSNextStageReqId: LongInt;
begin
  FSeqLock.Enter;
  try
    Inc(FStageReqSeq);
    if FStageReqSeq <= 0 then FStageReqSeq := 1;
    Result := FStageReqSeq;
  finally
    FSeqLock.Leave;
  end;
end;

function OHOSStageJsonCode(const AJson: string): Integer;
var
  P: Integer;
  S: string;
begin
  Result := -2;
  P := Pos('"code"', AJson);
  if P <= 0 then Exit;
  S := Copy(AJson, P + 6, MaxInt);
  P := Pos(':', S);
  if P <= 0 then Exit;
  S := Trim(Copy(S, P + 1, MaxInt));
  try
    Result := StrToInt(Copy(S, 1, Pos(',', S + ',') - 1));
  except
    Result := -2;
  end;
end;

function OHOSIsUnderDir(const APath, ADir: string): Boolean;
var
  D: string;
begin
  Result := False;
  if (APath = '') or (ADir = '') then Exit;
  D := IncludeTrailingPathDelimiter(ADir);
  Result := Copy(APath, 1, Length(D)) = D;
end;

function OHOSTryDirectLocalPath(const AUri: string; AIsDir: Boolean;
  out ALocalPath: string): Boolean;
var
  P: string;
  I: Integer;
begin
  Result := False;
  ALocalPath := '';
  if Copy(AUri, 1, 7) <> 'file://' then Exit;
  try
    P := WLUriToPath(AUri);
  except
    Exit;
  end;
  if (P = '') or (P[1] <> '/') then Exit;
  if not (OHOSIsUnderDir(P, WLGetUserDir(0)) or
          OHOSIsUnderDir(P, WLGetUserDir(1)) or
          OHOSIsUnderDir(P, WLGetUserDir(2))) then Exit;
  if AIsDir then
  begin
    if not DirectoryExists(P) then Exit;
  end
  else
  begin
    if not FileExists(P) then Exit;
  end;
  ALocalPath := P;
  Result := True;
end;

function OHOSUriIsDir(const APayload: TOHOSDragPayload;
  const AUri: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(APayload.FolderUris) do
    if APayload.FolderUris[I] = AUri then Exit(True);
end;

function OHOSHexVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function OHOSUriDecode(const S: string): string;
var
  I, N, OutPos, Hi, Lo: Integer;
  B: Byte;
begin
  N := Length(S);
  SetLength(Result, N);
  OutPos := 0;
  I := 1;
  while I <= N do
  begin
    if (S[I] = '%') and (I + 2 <= N) then
    begin
      Hi := OHOSHexVal(S[I + 1]);
      Lo := OHOSHexVal(S[I + 2]);
      if (Hi >= 0) and (Lo >= 0) then
      begin
        B := Byte(Hi * 16 + Lo);
        Inc(OutPos);
        Result[OutPos] := Chr(B);
        Inc(I, 3);
        Continue;
      end;
    end;
    Inc(OutPos);
    Result[OutPos] := S[I];
    Inc(I);
  end;
  SetLength(Result, OutPos);
end;

function OHOSSafeBaseName(const AUri: string; AIsDir: Boolean): string;
var
  P, I: Integer;
  S, R: string;
  C: Char;
begin
  S := AUri;
  P := LastDelimiter('/', S);
  if P > 0 then S := Copy(S, P + 1, MaxInt);
  P := LastDelimiter('?', S);
  if P > 0 then S := Copy(S, 1, P - 1);
  P := Pos('%', S);
  if P > 0 then
  try
    S := OHOSUriDecode(S);
  except
  end;
  S := Trim(S);
  R := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if (C < #32) or (C = '/') or (C = '\') or (C = ':') or (C = '*') or
       (C = '?') or (C = '"') or (C = '<') or (C = '>') or (C = '|') then
      C := '_';
    R := R + C;
  end;
  while (Length(R) > 0) and ((R[1] = '.') or (R[1] = ' ')) do
    Delete(R, 1, 1);
  if (R = '') or (R = '.') or (R = '..') then
    R := 'item';
  if Length(R) > 120 then R := Copy(R, 1, 120);
  if AIsDir and (Copy(R, 1, 1) = '.') then R := '_' + R;
  Result := R;
end;

function OHOSUniqueName(const ADir, AName: string;
  var AUsed: TOHOSStringArray): string;
var
  Base, Ext, Cand: string;
  N, I: Integer;
  Taken: Boolean;

  function InUsed(const S: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(AUsed) do
      if SameText(AUsed[K], S) then Exit(True);
    Result := False;
  end;

begin
  Base := ChangeFileExt(AName, '');
  Ext := ExtractFileExt(AName);
  N := 1;
  repeat
    if N = 1 then Cand := AName
    else Cand := Base + '_' + IntToStr(N) + Ext;
    Taken := InUsed(Cand) or FileExists(IncludeTrailingPathDelimiter(ADir) + Cand) or
             DirectoryExists(IncludeTrailingPathDelimiter(ADir) + Cand);
    Inc(N);
  until (not Taken) or (N > 9999);
  SetLength(AUsed, Length(AUsed) + 1);
  AUsed[High(AUsed)] := Cand;
  Result := Cand;
end;

function OHOSCopyUriWithFileStream(const AUri, ADest: string;
  out AErr: string): Boolean;
var
  Src: TOHOSFileStream;
  Dst: TFileStream;
begin
  Result := False;
  AErr := '';
  try
    Src := TOHOSFileStream.Create(AUri, fmOpenRead);
    try
      Dst := TFileStream.Create(ADest, fmCreate);
      try
        Dst.CopyFrom(Src, 0);
      finally
        Dst.Free;
      end;
    finally
      Src.Free;
    end;
    Result := True;
  except
    on E: Exception do
      AErr := E.Message;
  end;
end;

constructor TOHOSStageThread.Create(ATask: TOHOSStageTask);
begin
  inherited Create(True);
  FreeOnTerminate := True;
  FTask := ATask;
end;

procedure TOHOSStageThread.Execute;
var
  I: Integer;
  Err, DestJson, ResJson, BoolStr: string;
  ReqId: LongInt;
begin
  try
    FTask.Succeeded := False;
    FTask.ErrorMsg := '';

    for I := 0 to High(FTask.Items) do
    begin
      with FTask.Items[I] do
      begin
        if Direct then
        begin
          if FileExists(DirectPath) or DirectoryExists(DirectPath) then
          begin
            SetLength(FTask.ResultPaths, Length(FTask.ResultPaths) + 1);
            FTask.ResultPaths[High(FTask.ResultPaths)] := DirectPath;
          end;
          Continue;
        end;

        DestPath := IncludeTrailingPathDelimiter(FTask.StageDir) + DestName;

        Err := '';
        if OHOSBridgeDndStageAvailable then
        begin
          if IsDir then BoolStr := 'true' else BoolStr := 'false';
          DestJson := '{"dest":"' + OHOSJsonEscape(DestPath) +
            '","isDir":' + BoolStr + '}';
          ReqId := OHOSNextStageReqId;
          ResJson := OHOSBridgeDndStage(ReqId, Uri, DestJson);
          if OHOSStageJsonCode(ResJson) <> 0 then
            Err := 'dnd_stage failed: ' + ResJson;
        end
        else if IsDir then
          Err := 'folder staging requires a newer libwlhost.so (wlhost_dnd_stage)'
        else
        begin
          if not OHOSCopyUriWithFileStream(Uri, DestPath, Err) then
            Err := 'copy failed: ' + Err;
        end;

        if Err = '' then
        begin
          SetLength(FTask.ResultPaths, Length(FTask.ResultPaths) + 1);
          FTask.ResultPaths[High(FTask.ResultPaths)] := DestPath;
        end
        else
          WLSystemDiag('drop stage item skipped: ' + Err + ' uri=' + Uri);
      end;
    end;

    FTask.Succeeded := Length(FTask.ResultPaths) > 0;
  except
    on E: Exception do
    begin
      FTask.Succeeded := False;
      FTask.ErrorMsg := E.Message;
    end;
  end;

  try
    if Application <> nil then
      Application.QueueAsyncCall(@FStageNotifier.StageDone, PtrInt(FTask))
    else
      FTask.Free;
  except
    FTask.Free;
  end;
end;

procedure TOHOSStageNotifier.StageDone(AData: PtrInt);
var
  Task: TOHOSStageTask;
  I: Integer;
begin
  Task := TOHOSStageTask(AData);
  if Task = nil then Exit;
  try
    if FShuttingDown then Exit;
    if Task.Succeeded and OHOSFormStillAlive(Task.Form) then
    begin
      WLSystemDiag(Format('drop stage ok: count=%d dir=%s',
        [Length(Task.ResultPaths), Task.StageDir]));
      OHOSDeliverDropFiles(Task.Form, Task.ResultPaths);
      // Keep the staged files: TyZip opens archives asynchronously and the
      // target may read them later.  Old dnd/drop-* dirs are cleaned by
      // OHOSCleanupOldDropStageDirs at application start.
      Exit;
    end;
    if (Task.ErrorMsg <> '') then
      WLSystemDiag('drop stage failed: ' + Task.ErrorMsg);
  finally
    Task.Free;
  end;
end;

procedure OHOSDeliverDropFiles(AForm: TCustomForm;
  const APaths: TOHOSStringArray);
begin
  if (AForm = nil) or (Length(APaths) = 0) then Exit;
  if not OHOSFormStillAlive(AForm) then Exit;
  try
    WLSystemDiag(Format('drop files -> %s count=%d first=%s', [AForm.ClassName, Length(APaths), APaths[0]]));
    AForm.IntfDropFiles(APaths);
  except
    on E: Exception do
      WLSystemDiag('drop files handler exception: ' + E.Message);
  end;
end;

function OHOSMaterializeDropUris(AForm: TCustomForm;
  const APayload: TOHOSDragPayload; ASurfaceId: LongWord): TOHOSStringArray;
var
  I, N: Integer;
  Uri, DirectPath, StageRoot, StageDir, BaseName: string;
  IsDir, NeedStage, Direct: Boolean;
  Task: TOHOSStageTask;
  Thr: TOHOSStageThread;
  Used: TOHOSStringArray;
  NBase: Integer;
begin
  Result := nil;
  N := Length(APayload.Uris);
  if (N = 0) or (AForm = nil) then Exit;

  NeedStage := False;
  Used := nil;
  FSeqLock.Enter;
  try
    Inc(FStageSeq);
    NBase := FStageSeq;
  finally
    FSeqLock.Leave;
  end;

  StageRoot := IncludeTrailingPathDelimiter(WLGetUserDir(1)) + 'dnd';
  if WLGetUserDir(1) = '' then
    StageRoot := IncludeTrailingPathDelimiter(GetTempDir) + 'dnd';
  StageDir := IncludeTrailingPathDelimiter(StageRoot) + 'drop-' +
    IntToStr(GetProcessID) + '-' + IntToHex(GetTickCount64, 8) + '-' +
    IntToStr(NBase);

  Task := TOHOSStageTask.Create;
  Task.SurfaceId := ASurfaceId;
  Task.Form := AForm;
  Task.StageDir := StageDir;
  SetLength(Task.Items, N);
  try
    for I := 0 to N - 1 do
    begin
      Uri := APayload.Uris[I];
      IsDir := OHOSUriIsDir(APayload, Uri);
      Direct := OHOSTryDirectLocalPath(Uri, IsDir, DirectPath);
      Task.Items[I].Direct := Direct;
      Task.Items[I].DirectPath := DirectPath;
      Task.Items[I].Uri := Uri;
      Task.Items[I].IsDir := IsDir;
      BaseName := OHOSSafeBaseName(Uri, IsDir);
      Task.Items[I].DestName := BaseName;
      if not Direct then
      begin
        NeedStage := True;
        // Reserve unique names in original order; the worker reuses these
        // exact names (OHOSUniqueName is deterministic on empty Used list).
        Task.Items[I].DestName := OHOSUniqueName(StageDir, BaseName, Used);
      end;
    end;

    if not NeedStage then
    begin
      // Fast path: every URI is already a readable sandbox path.  Note the
      // per-item uniqueness was applied only for staged names, so use
      // DirectPath directly and preserve record order.
      SetLength(Result, N);
      NBase := 0;
      for I := 0 to N - 1 do
        if Task.Items[I].Direct then
        begin
          Result[NBase] := Task.Items[I].DirectPath;
          Inc(NBase);
        end;
      SetLength(Result, NBase);
      Task.Free;
      Exit;
    end;

    if not ForceDirectories(StageDir) then
    begin
      WLSystemDiag('drop stage: cannot create ' + StageDir);
      Task.Free;
      Exit;
    end;
    // The worker must not re-uniquify names already reserved above.
    for I := 0 to N - 1 do
      if (not Task.Items[I].Direct) and (Task.Items[I].DestName <> '') then
        Task.Items[I].DestPath := IncludeTrailingPathDelimiter(StageDir) +
          Task.Items[I].DestName;
    Thr := TOHOSStageThread.Create(Task);
    Thr.Start;
  except
    on E: Exception do
    begin
      WLSystemDiag('drop stage setup failed: ' + E.Message);
      Task.Free;
    end;
  end;
end;

procedure OHOSHandleDrop(const AEv: TOHOSDropEvent);
var
  WI: TWaylandWindowInfo;
  Form: TCustomForm;
  ClientPt, ScreenPt: TPoint;
  Payload: TOHOSDragPayload;
  DragObj: TWLDropDragObject;
  Target: TControl;
  StateIdx: Integer;
  HoverTarget: TControl;
  HadHover: Boolean;
  Accepted: Boolean;
  Paths: TOHOSStringArray;
begin
  WI := OHOSFindWindowInfo(AEv.SurfaceId);
  if (WI = nil) or (WI.LCLForm = nil) then Exit;
  Form := WI.LCLForm;
  if not OHOSSurfaceToFormClient(WI, AEv.X, AEv.Y, ClientPt) then Exit;

  ScreenPt := Form.ClientToScreen(ClientPt);
  Payload := OHOSDragPayloadFromRecords(AEv.RecordsJson);
  WLSystemDiag(Format('drop event: surface=%u pt=%d,%d uris=%d text=%d html=%d',
    [AEv.SurfaceId, AEv.X, AEv.Y, Length(Payload.Uris),
     Length(Payload.Text), Length(Payload.Html)]));

  DragObj := TWLDropDragObject.Create(nil);
  try
    DragObj.Payload := Payload;
    DragObj.DragPos := ScreenPt;

    StateIdx := OHOSFindHoverState(AEv.SurfaceId);
    HadHover := StateIdx >= 0;
    HoverTarget := nil;
    Target := nil;
    Accepted := False;
    if HadHover then
    begin
      HoverTarget := FHoverStates[StateIdx].Target;
      Accepted := FHoverStates[StateIdx].Accepted;
      Target := HoverTarget;
      OHOSFreeHoverState(StateIdx, False);
    end;

    // Fresh hit-test at the drop point when there was no accepted hover
    // target, or when the pointer moved since the last move event.
    if (Target = nil) or (not Accepted) then
    begin
      Target := OHOSFindAcceptingTarget(Form, ScreenPt, DragObj, dmDragEnter);
      Accepted := Target <> nil;
      if Target <> nil then
      begin
        OHOSSetDragTarget(DragObj, Target, ScreenPt);
        try
          Accepted := TControlDragAccess(Target).DispatchDrag(dmDragMove,
            ScreenPt, DragObj, Target) <> 0;
        except
          on E: Exception do Accepted := False;
        end;
      end;
    end;

    if Target <> nil then
    begin
      OHOSSetDragTarget(DragObj, Target, ScreenPt);
      try
        if Accepted then
          TControlDragAccess(Target).DispatchDrag(dmDragDrop, ScreenPt,
            DragObj, Target)
        else
          TControlDragAccess(Target).DispatchDrag(dmDragCancel, ScreenPt,
            DragObj, Target);
      except
        on E: Exception do
          WLSystemDiag('drag drop handler exception: ' + E.Message);
      end;
      Exit;
    end;

    if not Form.AllowDropFiles then Exit;
    Paths := OHOSMaterializeDropUris(Form, Payload, AEv.SurfaceId);
    if Length(Paths) > 0 then
      OHOSDeliverDropFiles(Form, Paths);
  finally
    DragObj.Free;
  end;
end;

{ ------------------------------------------------------------------ }
{ Source sessions                                                     }
{ ------------------------------------------------------------------ }

procedure RegisterDragSession(ASessionId: Int64; AUserData: PtrInt);
begin
  FSeqLock.Enter;
  try
    SetLength(FDragSessions, Length(FDragSessions) + 1);
    FDragSessions[High(FDragSessions)].SessionId := ASessionId;
    FDragSessions[High(FDragSessions)].UserData := AUserData;
    FDragSessions[High(FDragSessions)].StartedTick := GetTickCount64;
  finally
    FSeqLock.Leave;
  end;
end;

function TakeDragSessionUserData(ASessionId: Int64): PtrInt;
var
  I: Integer;
begin
  Result := 0;
  FSeqLock.Enter;
  try
    for I := 0 to High(FDragSessions) do
      if FDragSessions[I].SessionId = ASessionId then
      begin
        Result := FDragSessions[I].UserData;
        Delete(FDragSessions, I, 1);
        Exit;
      end;
  finally
    FSeqLock.Leave;
  end;
end;

procedure OHOSHandleDragEnd(const AEv: TOHOSEndEvent);
var
  UserData: PtrInt;
  R: TOHOSSystemDragResult;
  H: TOHOSSystemDragEndEvent;
begin
  UserData := TakeDragSessionUserData(AEv.SessionId);
  case AEv.Result of
    OHOS_DRAG_RESULT_SUCCESS: R := osdrSuccessful;
    OHOS_DRAG_RESULT_FAILED:  R := osdrFailed;
  else
    R := osdrCanceled;
  end;
  H := FOnSystemDragEnd;
  if Assigned(H) then
  try
    H(AEv.SessionId, R, UserData);
  except
    on E: Exception do
      WLSystemDiag('system drag end handler exception: ' + E.Message);
  end;
end;

procedure OHOSDragPump;
var
  I: Integer;
  H: TOHOSHoverEvent;
  D: TOHOSDropEvent;
  E: TOHOSEndEvent;
begin
  if FShuttingDown then Exit;
  I := 0;
  while (I < 32) and OHOSDragTakeHover(H) do
  begin
    Inc(I);
    try
      OHOSProcessHover(H);
    except
      on Ex: Exception do
        WLSystemDiag('drag hover exception: ' + Ex.Message);
    end;
  end;

  I := 0;
  while (I < 8) and OHOSDragTakeDrop(D) do
  begin
    Inc(I);
    try
      OHOSHandleDrop(D);
    except
      on Ex: Exception do
        WLSystemDiag('drag drop pump exception: ' + Ex.Message);
    end;
  end;

  I := 0;
  while (I < 8) and OHOSDragTakeEnd(E) do
  begin
    Inc(I);
    try
      OHOSHandleDragEnd(E);
    except
      on Ex: Exception do
        WLSystemDiag('drag end pump exception: ' + Ex.Message);
    end;
  end;
end;

{ ------------------------------------------------------------------ }
{ Form lifecycle / public API                                         }
{ ------------------------------------------------------------------ }

procedure OHOSSetFormDndEnabled(AForm: TCustomForm; AEnabled: Boolean);
var
  WI: TWaylandWindowInfo;
begin
  if (AForm = nil) then Exit;
  OHOSCleanupOldDropStageDirs;
  if not AForm.HandleAllocated or (AForm.Handle = 0) then Exit;
  WI := TWaylandWindowInfo(AForm.Handle);
  if (WI = nil) or (WI.Surface = nil) then Exit;
  OHOSBridgeSetDndEnabled(LongWord(WI.Surface.Id), AEnabled);
end;

procedure WLSetFormDndEnabled(AForm: TCustomForm; AEnabled: Boolean);
begin
  OHOSSetFormDndEnabled(AForm, AEnabled);
end;

procedure OHOSFormDestroyed(AForm: TCustomForm);
var
  I: Integer;
begin
  if AForm = nil then Exit;
  I := High(FHoverStates);
  while I >= 0 do
  begin
    if FHoverStates[I].Form = AForm then
      OHOSFreeHoverState(I, False);
    Dec(I);
  end;
end;

procedure OHOSDragShutdown;
var
  I: Integer;
begin
  FShuttingDown := True;
  FOnSystemDragEnd := nil;
  I := High(FHoverStates);
  while I >= 0 do
  begin
    OHOSFreeHoverState(I, False);
    Dec(I);
  end;
  SetLength(FDragSessions, 0);
  OHOSDragReset;
end;

function WLSystemDragAvailable: Boolean;
begin
  Result := OHOSBridgeDragSourceAvailable and Assigned(Application);
end;

function WLSystemDragTargetAvailable: Boolean;
begin
  Result := OHOSBridgeDragTargetAvailable;
end;

procedure WLSetOnSystemDragEnd(AHandler: TOHOSSystemDragEndEvent);
begin
  FOnSystemDragEnd := AHandler;
end;

function WLStartSystemDrag(AForm: TCustomForm; const AData: TOHOSDragData;
  AUserData: PtrInt): Int64;
var
  WI: TWaylandWindowInfo;
  DataJson, ExtraJson: string;
begin
  Result := 0;
  if FShuttingDown or (AForm = nil) or not AForm.HandleAllocated or
     (AForm.Handle = 0) then Exit;
  if not OHOSBridgeDragSourceAvailable then Exit;
  if not OHOSDragDataHasFormat(AData) then Exit;
  WI := TWaylandWindowInfo(AForm.Handle);
  if (WI = nil) or (WI.Surface = nil) then Exit;
  DataJson := OHOSDragDataToJson(AData);
  if (DataJson = '') or (Length(DataJson) > OHOSDragMaxStartJsonBytes) then Exit;
  ExtraJson := OHOSDragEncodeExtraJson(LongWord(WI.Surface.Id), AData);
  Result := OHOSBridgeStartDrag(LongWord(WI.Surface.Id), DataJson, ExtraJson);
  if Result > 0 then
    RegisterDragSession(Result, AUserData);
end;

initialization
  FSeqLock := TCriticalSection.Create;
  FStageNotifier := TOHOSStageNotifier.Create;

finalization
  OHOSDragShutdown;
  FreeAndNil(FStageNotifier);
  FreeAndNil(FSeqLock);

end.
