unit ohosdrag;

{ OHOS system drag-and-drop protocol, payload model and thread-safe queues.

  This unit deliberately has no LCL dependency.  The C++ host invokes the
  bridge callbacks on the JS/ArkTS UI thread; those callbacks only copy the
  UTF-8 payload into the bounded queues below.  The Pascal UI thread drains
  them from OHOSDragPump (every 80 ms) and hands them to ohosdraglcl.

  Keep the JSON field names in sync with:
    entry/src/main/ets/common/DragBridge.ets
    entry/src/main/cpp/napi_init.cpp

  Bridge layout stays v6 (lcl_bridge.h): only the existing reserved slots
  drag_start / set_dnd_enabled / drag_event / drag_process_drop / drag_end
  are used. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, SyncObjs;

const
  OHOS_DRAG_KIND_ENTER = 0;
  OHOS_DRAG_KIND_MOVE  = 1;
  OHOS_DRAG_KIND_LEAVE = 2;

  OHOS_DRAG_RESULT_FAILED   = 0;
  OHOS_DRAG_RESULT_SUCCESS  = 1;
  OHOS_DRAG_RESULT_CANCELED = 2;

  OHOS_DROP_ACCEPT_SHIFT = 8;
  OHOS_DROP_ACTION_NONE  = 0;
  OHOS_DROP_ACTION_COPY  = 1;
  OHOS_DROP_ACTION_MOVE  = 2;
  OHOS_DROP_ACTION_LINK  = 3;

  OHOSDragMaxStartJsonBytes = 2 * 1024 * 1024;
  OHOSDragMaxSummaryBytes   = 16 * 1024;
  OHOSDragMaxRecordsBytes   = 4 * 1024 * 1024;
  OHOSDragMaxHoverEvents    = 64;
  OHOSDragMaxDropEvents     = 16;
  OHOSDragMaxEndEvents      = 16;

type
  TOHOSStringArray = array of string;

  TOHOSDragLink = record
    Url: string;
    Title: string;
  end;
  TOHOSDragLinks = array of TOHOSDragLink;

  { Source-side drag data.  Local paths are converted to file:// URIs by
    ArkTS; Uris are passed through as-is. }
  TOHOSDragData = record
    Text: string;
    Html: string;
    Files: TOHOSStringArray;
    Uris: TOHOSStringArray;
    ImagePaths: TOHOSStringArray;
    ImageUris: TOHOSStringArray;
    FolderPaths: TOHOSStringArray;
    FolderUris: TOHOSStringArray;
    Links: TOHOSDragLinks;
    Actions: LongInt;        // bit0 copy, bit1 move, bit2 link
    DefaultAction: LongInt;
    PreviewText: string;
  end;

  { Target-side parsed payload (recordsJson).  Unknown UTDs are retained in
    Types and RawJson for application-defined handling. }
  TOHOSDragPayload = record
    Text: string;
    Html: string;
    Uris: TOHOSStringArray;       // file / image / folder URI, in record order
    ImageUris: TOHOSStringArray;
    FolderUris: TOHOSStringArray;
    Links: TOHOSDragLinks;
    Types: TOHOSStringArray;      // raw UTDs (general.file, general.image, ...)
    Mimes: TOHOSStringArray;      // derived MIME names (text/plain, ...)
    RawJson: string;
    TotalSize: Int64;
  end;

  TOHOSHoverEvent = record
    SurfaceId: LongWord;
    Kind: LongInt;
    X, Y: LongInt;
    SummaryJson: string;
  end;

  TOHOSDropEvent = record
    SurfaceId: LongWord;
    X, Y: LongInt;
    RecordsJson: string;
  end;

  TOHOSEndEvent = record
    SessionId: Int64;
    Result: LongInt;
  end;

{ Queue management.  Enqueue functions are safe from any thread (normally the
  JS thread); Take functions must be called on the Pascal UI thread. }
procedure OHOSDragReset;
procedure OHOSDragEnqueueHover(ASurfaceId: LongWord; AKind, AX, AY: LongInt;
  const ASummaryJson: string);
function OHOSDragEnqueueDrop(ASurfaceId: LongWord; AX, AY: LongInt;
  const ARecordsJson: string): Boolean;
procedure OHOSDragEnqueueEnd(ASessionId: Int64; AResult: LongInt);

function OHOSDragTakeHover(out AEvent: TOHOSHoverEvent): Boolean;
function OHOSDragTakeDrop(out AEvent: TOHOSDropEvent): Boolean;
function OHOSDragTakeEnd(out AEvent: TOHOSEndEvent): Boolean;
function OHOSDragHoverCount: Integer;
function OHOSDragDropCount: Integer;
function OHOSDragEndCount: Integer;

{ Serialization / parsing helpers (RTL + fcl-json only). }
function OHOSDragDataToJson(const AData: TOHOSDragData): string;
function OHOSDragEncodeExtraJson(ASurfaceId: LongWord;
  const AData: TOHOSDragData): string;
function OHOSDragPayloadFromRecords(const AJson: string): TOHOSDragPayload;
function OHOSDragApplySummary(const ASummaryJson: string;
  var APayload: TOHOSDragPayload): Boolean;
function OHOSDragSummaryToHoverPayload(const ASummaryJson: string): TOHOSDragPayload;
function OHOSDragMimeFromType(const AType: string): string;
function OHOSDragDataHasFormat(const AData: TOHOSDragData): Boolean;

function OHOSDragPayloadHasMime(const APayload: TOHOSDragPayload;
  const AMime: string): Boolean;
function OHOSDragPayloadHasType(const APayload: TOHOSDragPayload;
  const AType: string): Boolean;
function OHOSDragPayloadUriCount(const APayload: TOHOSDragPayload): Integer;

implementation

uses
  fpjson, jsonparser;

var
  FQueueLock: TCriticalSection;
  FHoverEvents: array of TOHOSHoverEvent;
  FDropEvents: array of TOHOSDropEvent;
  FEndEvents: array of TOHOSEndEvent;

function OHOSDragMimeFromType(const AType: string): string;
begin
  Result := '';
  if (AType = 'general.plain-text') or (AType = 'general.text') then
    Result := 'text/plain'
  else if (AType = 'general.html') or (AType = 'general.xhtml') then
    Result := 'text/html'
  else if AType = 'general.hyperlink' then
    Result := 'text/uri-list'
  else if (AType = 'general.file') or (AType = 'general.file-uri') or
          (AType = 'general.folder') or (AType = 'general.directory') or
          (Copy(AType, 1, 12) = 'general.video') or
          (Copy(AType, 1, 12) = 'general.audio') then
    Result := 'text/uri-list'
  else if (AType = 'general.image') or
          ((Copy(AType, 1, 8) = 'general.') and
           (Pos('image', AType) > 0)) then
    Result := 'image/*';
end;

function OHOSDragIsImageType(const AType: string): Boolean;
begin
  Result := (AType = 'general.image') or
            ((Copy(AType, 1, 8) = 'general.') and (Pos('image', AType) > 0));
end;

procedure AddUniqueString(var AArr: TOHOSStringArray; const AValue: string);
var
  I: Integer;
begin
  if AValue = '' then Exit;
  for I := 0 to High(AArr) do
    if AArr[I] = AValue then Exit;
  SetLength(AArr, Length(AArr) + 1);
  AArr[High(AArr)] := AValue;
end;

procedure AddString(var AArr: TOHOSStringArray; const AValue: string);
begin
  if AValue = '' then Exit;
  SetLength(AArr, Length(AArr) + 1);
  AArr[High(AArr)] := AValue;
end;

function OHOSDragDataHasFormat(const AData: TOHOSDragData): Boolean;
begin
  Result := (AData.Text <> '') or (AData.Html <> '') or
            (Length(AData.Files) > 0) or (Length(AData.Uris) > 0) or
            (Length(AData.ImagePaths) > 0) or (Length(AData.ImageUris) > 0) or
            (Length(AData.FolderPaths) > 0) or (Length(AData.FolderUris) > 0) or
            (Length(AData.Links) > 0);
end;

function OHOSDragPayloadHasMime(const APayload: TOHOSDragPayload;
  const AMime: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AMime = '' then Exit;
  if AMime = '*/*' then
    Exit((APayload.Text <> '') or (APayload.Html <> '') or
         (Length(APayload.Uris) > 0) or (Length(APayload.Links) > 0) or
         (Length(APayload.ImageUris) > 0) or (Length(APayload.FolderUris) > 0));
  if AMime = 'text/plain' then
    Exit((APayload.Text <> '') or OHOSDragPayloadHasType(APayload, 'general.plain-text') or
         OHOSDragPayloadHasType(APayload, 'general.text'));
  if AMime = 'text/html' then
    Exit((APayload.Html <> '') or OHOSDragPayloadHasType(APayload, 'general.html') or
         OHOSDragPayloadHasType(APayload, 'general.xhtml'));
  if AMime = 'text/uri-list' then
    Exit((Length(APayload.Uris) > 0) or (Length(APayload.Links) > 0) or
         (Length(APayload.ImageUris) > 0) or (Length(APayload.FolderUris) > 0) or
         OHOSDragPayloadHasType(APayload, 'general.file') or
         OHOSDragPayloadHasType(APayload, 'general.file-uri') or
         OHOSDragPayloadHasType(APayload, 'general.folder') or
         OHOSDragPayloadHasType(APayload, 'general.directory'));
  if AMime = 'image/*' then
    Exit((Length(APayload.ImageUris) > 0) or
         OHOSDragPayloadHasType(APayload, 'general.image'));
  if OHOSDragPayloadHasType(APayload, AMime) then Exit(True);
  for I := 0 to High(APayload.Mimes) do
    if APayload.Mimes[I] = AMime then Exit(True);
end;

function OHOSDragPayloadHasType(const APayload: TOHOSDragPayload;
  const AType: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AType = '' then Exit;
  for I := 0 to High(APayload.Types) do
    if APayload.Types[I] = AType then Exit(True);
end;

function OHOSDragPayloadUriCount(const APayload: TOHOSDragPayload): Integer;
begin
  Result := Length(APayload.Uris);
end;

function OHOSDragDataToJson(const AData: TOHOSDragData): string;
var
  Obj, LinkObj: TJSONObject;
  Arr: TJSONArray;
  I: Integer;

  procedure AddStrArray(const AName: string; const AValues: TOHOSStringArray);
  var
    J: Integer;
  begin
    if Length(AValues) = 0 then Exit;
    Arr := TJSONArray.Create;
    try
      for J := 0 to High(AValues) do
        if AValues[J] <> '' then Arr.Add(AValues[J]);
      if Arr.Count > 0 then Obj.Add(AName, Arr);
    finally
      if Obj.IndexOfName(AName) < 0 then Arr.Free;
    end;
  end;

begin
  Result := '';
  Obj := TJSONObject.Create;
  try
    if AData.Text <> '' then Obj.Add('text', AData.Text);
    if AData.Html <> '' then Obj.Add('html', AData.Html);
    AddStrArray('files', AData.Files);
    AddStrArray('uris', AData.Uris);
    AddStrArray('imagePaths', AData.ImagePaths);
    AddStrArray('imageUris', AData.ImageUris);
    AddStrArray('folderPaths', AData.FolderPaths);
    AddStrArray('folderUris', AData.FolderUris);
    if Length(AData.Links) > 0 then
    begin
      Arr := TJSONArray.Create;
      for I := 0 to High(AData.Links) do
      begin
        if AData.Links[I].Url = '' then Continue;
        LinkObj := TJSONObject.Create;
        LinkObj.Add('url', AData.Links[I].Url);
        if AData.Links[I].Title <> '' then
          LinkObj.Add('title', AData.Links[I].Title);
        Arr.Add(LinkObj);
      end;
      if Arr.Count > 0 then Obj.Add('links', Arr) else Arr.Free;
    end;
    if AData.Actions <> 0 then Obj.Add('actions', AData.Actions);
    if AData.DefaultAction <> 0 then Obj.Add('default', AData.DefaultAction);
    if AData.PreviewText <> '' then Obj.Add('previewText', AData.PreviewText);
    Result := Obj.AsJSON;
  finally
    Obj.Free;
  end;
end;

function OHOSDragEncodeExtraJson(ASurfaceId: LongWord;
  const AData: TOHOSDragData): string;
var
  Obj: TJSONObject;
  Actions, Def: LongInt;
begin
  Actions := AData.Actions;
  if Actions = 0 then Actions := OHOS_DROP_ACTION_COPY;
  Def := AData.DefaultAction;
  if Def = 0 then Def := OHOS_DROP_ACTION_COPY;
  Obj := TJSONObject.Create;
  try
    Obj.Add('surfaceId', Int64(ASurfaceId));
    Obj.Add('actions', Actions);
    Obj.Add('default', Def);
    Obj.Add('pointerId', 0);
    Result := Obj.AsJSON;
  finally
    Obj.Free;
  end;
end;

function JsonObjStr(AObj: TJSONObject; const AName: string): string;
var
  D: TJSONData;
begin
  Result := '';
  if AObj = nil then Exit;
  D := AObj.Find(AName);
  if (D <> nil) and (D.JSONType = jtString) then
    Result := D.AsString;
end;

function OHOSDragPayloadFromRecords(const AJson: string): TOHOSDragPayload;
var
  Data: TJSONData;
  Arr: TJSONArray;
  Rec: TJSONObject;
  I: Integer;
  Typ, S, Plain: string;
  Uri: string;

  procedure AddMimeFor(const ATyp: string);
  var
    M: string;
  begin
    AddUniqueString(Result.Types, ATyp);
    M := OHOSDragMimeFromType(ATyp);
    if M <> '' then AddUniqueString(Result.Mimes, M);
  end;

begin
  Result := Default(TOHOSDragPayload);
  Result.RawJson := AJson;
  if AJson = '' then Exit;
  Data := nil;
  try
    Data := GetJSON(AJson);
  except
    Data := nil;
  end;
  if Data = nil then Exit;
  try
    if Data.JSONType = jtArray then
    begin
      Arr := TJSONArray(Data);
      for I := 0 to Arr.Count - 1 do
      begin
        if Arr.Items[I].JSONType <> jtObject then Continue;
        Rec := TJSONObject(Arr.Items[I]);
        Typ := JsonObjStr(Rec, 'type');
        if Typ = '' then Continue;
        AddMimeFor(Typ);

        if (Typ = 'general.plain-text') or (Typ = 'general.text') then
        begin
          S := JsonObjStr(Rec, 'textContent');
          if S <> '' then
          begin
            if Result.Text <> '' then Result.Text := Result.Text + LineEnding;
            Result.Text := Result.Text + S;
          end;
        end
        else if (Typ = 'general.html') or (Typ = 'general.xhtml') then
        begin
          S := JsonObjStr(Rec, 'htmlContent');
          if S <> '' then
          begin
            if Result.Html <> '' then Result.Html := Result.Html + LineEnding;
            Result.Html := Result.Html + S;
          end;
          Plain := JsonObjStr(Rec, 'textContent');
          if (Result.Text = '') and (Plain <> '') then
            Result.Text := Plain;
        end
        else if Typ = 'general.hyperlink' then
        begin
          S := JsonObjStr(Rec, 'url');
          if S <> '' then
          begin
            SetLength(Result.Links, Length(Result.Links) + 1);
            Result.Links[High(Result.Links)].Url := S;
            Result.Links[High(Result.Links)].Title :=
              JsonObjStr(Rec, 'description');
          end;
        end
        else if OHOSDragIsImageType(Typ) then
        begin
          Uri := JsonObjStr(Rec, 'uri');
          if (Uri = '') and (Rec.Find('imageUri') <> nil) then
            Uri := JsonObjStr(Rec, 'imageUri');
          if Uri <> '' then
          begin
            AddString(Result.Uris, Uri);
            AddString(Result.ImageUris, Uri);
          end;
        end
        else if (Typ = 'general.folder') or (Typ = 'general.directory') then
        begin
          Uri := JsonObjStr(Rec, 'uri');
          if Uri <> '' then
          begin
            AddString(Result.Uris, Uri);
            AddString(Result.FolderUris, Uri);
          end;
        end
        else if (Typ = 'general.file') or (Typ = 'general.file-uri') or
                (Copy(Typ, 1, 12) = 'general.video') or
                (Copy(Typ, 1, 12) = 'general.audio') then
        begin
          Uri := JsonObjStr(Rec, 'uri');
          if Uri <> '' then AddString(Result.Uris, Uri);
        end;
      end;
    end;
  finally
    Data.Free;
  end;
end;

function OHOSDragApplySummary(const ASummaryJson: string;
  var APayload: TOHOSDragPayload): Boolean;
var
  Data: TJSONData;
  Root, Item: TJSONObject;
  TypesArr: TJSONArray;
  I: Integer;
  Utd: string;
  M: string;
  D: TJSONData;
begin
  Result := False;
  if ASummaryJson = '' then Exit;
  Data := nil;
  try
    Data := GetJSON(ASummaryJson);
  except
    Data := nil;
  end;
  if Data = nil then Exit;
  try
    if Data.JSONType <> jtObject then Exit;
    Root := TJSONObject(Data);
    D := Root.Find('totalSize');
    if (D <> nil) and (D.JSONType = jtNumber) then
      APayload.TotalSize := D.AsInt64;
    D := Root.Find('types');
    if (D <> nil) and (D.JSONType = jtArray) then
    begin
      TypesArr := TJSONArray(D);
      for I := 0 to TypesArr.Count - 1 do
      begin
        if TypesArr.Items[I].JSONType <> jtObject then Continue;
        Item := TJSONObject(TypesArr.Items[I]);
        Utd := JsonObjStr(Item, 'utd');
        if Utd = '' then Continue;
        AddUniqueString(APayload.Types, Utd);
        M := OHOSDragMimeFromType(Utd);
        if M <> '' then AddUniqueString(APayload.Mimes, M);
        Result := True;
      end;
    end;
  finally
    Data.Free;
  end;
end;

function OHOSDragSummaryToHoverPayload(const ASummaryJson: string): TOHOSDragPayload;
begin
  Result := Default(TOHOSDragPayload);
  OHOSDragApplySummary(ASummaryJson, Result);
end;

{ ------------------------------------------------------------------ }
{ Thread-safe queues                                                 }
{ ------------------------------------------------------------------ }

procedure OHOSDragReset;
begin
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    SetLength(FHoverEvents, 0);
    SetLength(FDropEvents, 0);
    SetLength(FEndEvents, 0);
  finally
    FQueueLock.Leave;
  end;
end;

procedure OHOSDragEnqueueHover(ASurfaceId: LongWord; AKind, AX, AY: LongInt;
  const ASummaryJson: string);
var
  N: Integer;
begin
  if (ASurfaceId = 0) or (FQueueLock = nil) then Exit;
  FQueueLock.Enter;
  try
    N := Length(FHoverEvents);
    if AKind = OHOS_DRAG_KIND_MOVE then
    begin
      // Coalesce consecutive moves for the same surface (keep one pending).
      if (N > 0) and (FHoverEvents[N - 1].SurfaceId = ASurfaceId) and
         (FHoverEvents[N - 1].Kind = OHOS_DRAG_KIND_MOVE) then
      begin
        FHoverEvents[N - 1].X := AX;
        FHoverEvents[N - 1].Y := AY;
        FHoverEvents[N - 1].SummaryJson := ASummaryJson;
        Exit;
      end;
    end;
    while N >= OHOSDragMaxHoverEvents do
    begin
      Delete(FHoverEvents, 0, 1);
      N := Length(FHoverEvents);
    end;
    SetLength(FHoverEvents, N + 1);
    FHoverEvents[N].SurfaceId := ASurfaceId;
    FHoverEvents[N].Kind := AKind;
    FHoverEvents[N].X := AX;
    FHoverEvents[N].Y := AY;
    FHoverEvents[N].SummaryJson := ASummaryJson;
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragEnqueueDrop(ASurfaceId: LongWord; AX, AY: LongInt;
  const ARecordsJson: string): Boolean;
var
  N: Integer;
begin
  Result := False;
  if (ASurfaceId = 0) or (FQueueLock = nil) then Exit;
  if Length(ARecordsJson) > OHOSDragMaxRecordsBytes then Exit;
  FQueueLock.Enter;
  try
    N := Length(FDropEvents);
    if N >= OHOSDragMaxDropEvents then Exit;
    SetLength(FDropEvents, N + 1);
    FDropEvents[N].SurfaceId := ASurfaceId;
    FDropEvents[N].X := AX;
    FDropEvents[N].Y := AY;
    FDropEvents[N].RecordsJson := ARecordsJson;
    Result := True;
  finally
    FQueueLock.Leave;
  end;
end;

procedure OHOSDragEnqueueEnd(ASessionId: Int64; AResult: LongInt);
var
  N: Integer;
begin
  if (ASessionId <= 0) or (FQueueLock = nil) then Exit;
  FQueueLock.Enter;
  try
    N := Length(FEndEvents);
    if N >= OHOSDragMaxEndEvents then
    begin
      Delete(FEndEvents, 0, 1);
      N := Length(FEndEvents);
    end;
    SetLength(FEndEvents, N + 1);
    FEndEvents[N].SessionId := ASessionId;
    FEndEvents[N].Result := AResult;
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragTakeHover(out AEvent: TOHOSHoverEvent): Boolean;
begin
  Result := False;
  AEvent := Default(TOHOSHoverEvent);
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    if Length(FHoverEvents) = 0 then Exit;
    AEvent := FHoverEvents[0];
    Delete(FHoverEvents, 0, 1);
    Result := True;
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragTakeDrop(out AEvent: TOHOSDropEvent): Boolean;
begin
  Result := False;
  AEvent := Default(TOHOSDropEvent);
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    if Length(FDropEvents) = 0 then Exit;
    AEvent := FDropEvents[0];
    Delete(FDropEvents, 0, 1);
    Result := True;
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragTakeEnd(out AEvent: TOHOSEndEvent): Boolean;
begin
  Result := False;
  AEvent := Default(TOHOSEndEvent);
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    if Length(FEndEvents) = 0 then Exit;
    AEvent := FEndEvents[0];
    Delete(FEndEvents, 0, 1);
    Result := True;
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragHoverCount: Integer;
begin
  Result := 0;
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    Result := Length(FHoverEvents);
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragDropCount: Integer;
begin
  Result := 0;
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    Result := Length(FDropEvents);
  finally
    FQueueLock.Leave;
  end;
end;

function OHOSDragEndCount: Integer;
begin
  Result := 0;
  if FQueueLock = nil then Exit;
  FQueueLock.Enter;
  try
    Result := Length(FEndEvents);
  finally
    FQueueLock.Leave;
  end;
end;

initialization
  FQueueLock := TCriticalSection.Create;

finalization
  if FQueueLock <> nil then
  begin
    OHOSDragReset;
    FreeAndNil(FQueueLock);
  end;

end.
