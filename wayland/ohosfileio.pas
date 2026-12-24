unit ohosfileio;

{ System file picker request helper and TOHOSFileStream for OHOS.

  This unit is the Pascal-side client of the v6 host slots show_file_picker
  and file_io:
    - WLShowFilePicker / WLFilePickerPoll / WLFilePickerCancel:
      asynchronous picker requests whose results arrive through the system
      event queue (lcl_ohos_system kind = "picker").
    - TOHOSFileStream: synchronous random-access stream over a picker
      file:// URI.  Each operation blocks in C++ HostFileIo() until ArkTS
      answers through notifyFileIoResult() (30 s host timeout) and loops over
      at most 1 MiB per request.
    - WLUriToPath / WLUriToLocalFile: percent-decode a file:// URI and copy
      its content into a normal sandbox path for APIs that need one.

  The unit only depends on the FPC RTL (and lcl_ohos_system, which is
  RTL-only).  The OHOS host bridge (lcl_ohos_bridge) is referenced only when
  OHOS is defined; other targets compile to stubs so demo code stays portable. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, lcl_ohos_system;

const
  { Maximum bytes transferred in one READ/WRITE request (matches the host). }
  WLFileIoMaxChunk = 1024 * 1024;

var
  { Pascal-side picker wait limit used by TCDWSFileDialog.ShowModal. }
  WLFilePickerTimeoutMs: LongInt = 120000;

type
  { File I/O sub-operations; values match FileIoOp in ArkTS and the op codes
    in entry/src/main/cpp/napi_init.cpp. }
  TFileIoOp = (fioOpen, fioRead, fioWrite, fioTruncate,
               fioFsync, fioClose, fioStat, fioDelete);

  TOHOSFileStream = class(TStream)
  private
    FHandle: Integer;
    FPosition: Int64;
    FSize: Int64;
    FUri: string;
    FBroken: Boolean;
    procedure CheckHandle;
  protected
    function GetPosition: Int64; override;
    procedure SetPosition(const Pos: Int64); override;
    function GetSize: Int64; override;
    procedure SetSize64(const NewSize: Int64); override;
    procedure SetSize(NewSize: LongInt); override; overload;
  public
    constructor Create(const AUri: string; AMode: Word);
    destructor Destroy; override;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
    function Seek(Offset: LongInt; Origin: Word): LongInt; override; overload;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override; overload;
    property Uri: string read FUri;
  end;

{ Picker requests }

function WLNextRequestId: LongInt;
function WLShowFilePicker(AReqId, APickerType: LongInt;
  const AOptsJson: string): Boolean;
function WLFilePickerPoll(AReqId: LongInt;
  out AResult: TWLFilePickerResult): Boolean;
procedure WLFilePickerCancel(AReqId: LongInt);
function WLFilePickerAvailable: Boolean;

{ File I/O requests (low level, mostly used by TOHOSFileStream) }

function WLFileIoAvailable: Boolean;
function WLFileIoOpen(const AUri: string; AMode: LongInt;
  out AHandle: Integer; out ASize: Int64): Boolean;
function WLFileIoRead(AHandle: Integer; AOffset: Int64; ALength: Int64;
  out AData: TBytes; out ASize: Int64): Boolean;
function WLFileIoWrite(AHandle: Integer; AOffset: Int64; AData: Pointer;
  ALength: LongInt; out AWritten: Int64; out ASize: Int64): Boolean;
function WLFileIoTruncate(AHandle: Integer; ANewSize: Int64;
  out ASize: Int64): Boolean;
function WLFileIoFsync(AHandle: Integer): Boolean;
function WLFileIoClose(AHandle: Integer): Boolean;
function WLFileIoStat(const AUri: string; out ASize: Int64): Boolean;
function WLFileIoDelete(const AUri: string): Boolean;

{ URI helpers }

function WLUriToPath(const AUri: string): string;
function WLUriToLocalFile(const AUri, ACacheDir: string): string;

implementation

uses
  SyncObjs
  {$ifdef OHOS}, lcl_ohos_bridge{$endif};

type
  TFileIoReply = record
    Received: Boolean;
    Json: string;
    Code: Int64;
    ErrCode: Int64;
    Handle: Int64;
    N: Int64;
    Size: Int64;
    Data: TBytes;
    DataLen: Integer;
  end;
  PFileIoReply = ^TFileIoReply;

var
  FNextPickerReqId: LongInt = 0;
  FActivePickerReqId: LongInt = 0;
  FPickerHasResult: Boolean = False;
  FPickerResult: TWLFilePickerResult;
  FCurrentReply: PFileIoReply = nil;
  FCurrentReplyReqId: LongInt = 0;
  { HostFileIo is a synchronous request/response keyed by reqId, but the
    Pascal-side dispatch variables above hold one active request.  Serialize
    calls so a background drop-staging thread and a UI Picker/Stream operation
    cannot overwrite each other's reply slot. }
  FFileIoCallLock: TCriticalSection = nil;

{ ------------------------------------------------------------------ }
{ Picker                                                             }
{ ------------------------------------------------------------------ }

function WLFilePickerAvailable: Boolean;
begin
{$ifdef OHOS}
  Result := OHOSBridgeFilePickerAvailable;
{$else}
  Result := False;
{$endif}
end;

function WLNextRequestId: LongInt;
begin
  Inc(FNextPickerReqId);
  if FNextPickerReqId <= 0 then
    FNextPickerReqId := 1;
  Result := FNextPickerReqId;
end;

function WLShowFilePicker(AReqId, APickerType: LongInt;
  const AOptsJson: string): Boolean;
begin
  Result := False;
  if AReqId <= 0 then Exit;
  if not WLFilePickerAvailable then Exit;
  FActivePickerReqId := AReqId;
  FPickerHasResult := False;
  FPickerResult := Default(TWLFilePickerResult);
{$ifdef OHOS}
  if not OHOSBridgeShowFilePicker(AReqId, APickerType, AOptsJson) then
  begin
    FActivePickerReqId := 0;
    Exit;
  end;
  Result := True;
{$endif}
end;

function WLFilePickerPoll(AReqId: LongInt;
  out AResult: TWLFilePickerResult): Boolean;
begin
  AResult := Default(TWLFilePickerResult);
  Result := False;
  if (AReqId <= 0) or (FActivePickerReqId <> AReqId) then Exit;
  if not FPickerHasResult then Exit;
  AResult := FPickerResult;
  FPickerHasResult := False;
  FPickerResult := Default(TWLFilePickerResult);
  FActivePickerReqId := 0;
  Result := True;
end;

procedure WLFilePickerCancel(AReqId: LongInt);
begin
  if (AReqId > 0) and (FActivePickerReqId = AReqId) then
  begin
    FActivePickerReqId := 0;
    FPickerHasResult := False;
    FPickerResult := Default(TWLFilePickerResult);
  end;
end;

procedure WLPickerResultDispatch(const AResult: TWLFilePickerResult);
begin
  if (FActivePickerReqId <= 0) or (AResult.ReqId <> FActivePickerReqId) then Exit;
  FPickerResult := AResult;
  FPickerHasResult := True;
end;

{ ------------------------------------------------------------------ }
{ File I/O                                                           }
{ ------------------------------------------------------------------ }

function JsonFindInt(const AJson, AKey: string; out AVal: Int64): Boolean;
var
  Needle: string;
  P, I, N: Integer;
  Neg, HasDigit: Boolean;
  V: Int64;
begin
  AVal := 0;
  Result := False;
  Needle := '"' + AKey + '"';
  P := Pos(Needle, AJson);
  if P <= 0 then Exit;
  I := P + Length(Needle);
  N := Length(AJson);
  while (I <= N) and ((AJson[I] = ' ') or (AJson[I] = #9) or
    (AJson[I] = #13) or (AJson[I] = #10)) do
    Inc(I);
  if (I > N) or (AJson[I] <> ':') then Exit;
  Inc(I);
  while (I <= N) and ((AJson[I] = ' ') or (AJson[I] = #9) or
    (AJson[I] = #13) or (AJson[I] = #10)) do
    Inc(I);
  if I > N then Exit;
  if AJson[I] = '-' then
  begin
    Neg := True;
    Inc(I);
  end
  else if AJson[I] = '+' then
  begin
    Neg := False;
    Inc(I);
  end
  else
    Neg := False;
  V := 0;
  HasDigit := False;
  while (I <= N) and (AJson[I] >= '0') and (AJson[I] <= '9') do
  begin
    if V > (High(Int64) - 9) div 10 then Exit;
    V := V * 10 + (Ord(AJson[I]) - Ord('0'));
    HasDigit := True;
    Inc(I);
  end;
  if not HasDigit then Exit;
  if (I <= N) and ((AJson[I] = '.') or (AJson[I] = 'e') or (AJson[I] = 'E')) then
    Exit;
  if Neg then V := -V;
  AVal := V;
  Result := True;
end;

procedure WLFileIoResultDispatch(AReqId: LongInt; AJson: PChar;
  AData: Pointer; ADataLen: LongInt);
var
  S: string;
begin
  if (FCurrentReply = nil) or (AReqId <> FCurrentReplyReqId) then Exit;
  if AJson <> nil then
  begin
    SetString(S, AJson, StrLen(AJson));
    FCurrentReply^.Json := S;
  end
  else
    FCurrentReply^.Json := '';
  FCurrentReply^.Received := True;
  if not JsonFindInt(FCurrentReply^.Json, 'code', FCurrentReply^.Code) then
    FCurrentReply^.Code := -2;
  if not JsonFindInt(FCurrentReply^.Json, 'errCode', FCurrentReply^.ErrCode) then
    FCurrentReply^.ErrCode := 0;
  if not JsonFindInt(FCurrentReply^.Json, 'handle', FCurrentReply^.Handle) then
    FCurrentReply^.Handle := 0;
  if not JsonFindInt(FCurrentReply^.Json, 'n', FCurrentReply^.N) then
    FCurrentReply^.N := 0;
  if not JsonFindInt(FCurrentReply^.Json, 'size', FCurrentReply^.Size) then
    FCurrentReply^.Size := -1;
  FCurrentReply^.Data := nil;
  FCurrentReply^.DataLen := 0;
  if (AData <> nil) and (ADataLen > 0) and (ADataLen <= WLFileIoMaxChunk) then
  begin
    SetLength(FCurrentReply^.Data, ADataLen);
    Move(AData^, FCurrentReply^.Data[0], ADataLen);
    FCurrentReply^.DataLen := ADataLen;
  end;
end;

function WLFileIoAvailable: Boolean;
begin
{$ifdef OHOS}
  Result := OHOSBridgeFileIoAvailable;
{$else}
  Result := False;
{$endif}
end;

function WLFileIoCall(AOp: TFileIoOp; AArg: LongInt; AOffset, ALength: Int64;
  const AUri: string; AData: Pointer; ADataLen: LongInt;
  out AReply: TFileIoReply): Boolean;
var
  ReqId: LongInt;
  Posted: Boolean;
begin
  Result := False;
  AReply := Default(TFileIoReply);
  AReply.Received := False;
  AReply.Code := -2;
  AReply.Size := -1;
{$ifdef OHOS}
  if not WLFileIoAvailable then Exit;
  if FFileIoCallLock <> nil then FFileIoCallLock.Enter;
  try
    ReqId := WLNextRequestId;
    FCurrentReply := @AReply;
    FCurrentReplyReqId := ReqId;
    try
      Posted := OHOSBridgeFileIo(ReqId, Ord(AOp), AArg, AOffset, ALength,
        AUri, AData, ADataLen);
    finally
      FCurrentReply := nil;
      FCurrentReplyReqId := 0;
    end;
  finally
    if FFileIoCallLock <> nil then FFileIoCallLock.Leave;
  end;
  if not Posted then Exit;
  Result := AReply.Received and (AReply.Code = 0);
{$else}
  if (AOp = fioOpen) or (AArg = 0) or (ADataLen = 0) then
    ;   // keep parameters referenced in the cross-platform stub
{$endif}
end;

function WLFileIoOpen(const AUri: string; AMode: LongInt;
  out AHandle: Integer; out ASize: Int64): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  AHandle := 0;
  ASize := 0;
  if AUri = '' then Exit;
  if not WLFileIoCall(fioOpen, AMode, 0, 0, AUri, nil, 0, Reply) then Exit;
  if Reply.Handle <= 0 then Exit;
  AHandle := Integer(Reply.Handle);
  ASize := Reply.Size;
  Result := True;
end;

function WLFileIoRead(AHandle: Integer; AOffset: Int64; ALength: Int64;
  out AData: TBytes; out ASize: Int64): Boolean;
var
  Reply: TFileIoReply;
  N: Integer;
begin
  Result := False;
  AData := nil;
  ASize := 0;
  if (AHandle <= 0) or (AOffset < 0) or (ALength <= 0) or
     (ALength > WLFileIoMaxChunk) then Exit;
  if not WLFileIoCall(fioRead, AHandle, AOffset, ALength, '', nil, 0, Reply) then Exit;
  ASize := Reply.Size;
  if Reply.N < 0 then Exit;
  N := Integer(Reply.N);
  if N > 0 then
  begin
    if Reply.DataLen < N then Exit;
    SetLength(AData, N);
    Move(Reply.Data[0], AData[0], N);
  end
  else
    SetLength(AData, 0);
  Result := True;
end;

function WLFileIoWrite(AHandle: Integer; AOffset: Int64; AData: Pointer;
  ALength: LongInt; out AWritten: Int64; out ASize: Int64): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  AWritten := 0;
  ASize := 0;
  if (AHandle <= 0) or (AOffset < 0) or (ALength < 0) or
     (ALength > WLFileIoMaxChunk) then Exit;
  if (ALength > 0) and (AData = nil) then Exit;
  if not WLFileIoCall(fioWrite, AHandle, AOffset, ALength, '', AData,
    ALength, Reply) then Exit;
  AWritten := Reply.N;
  ASize := Reply.Size;
  Result := True;
end;

function WLFileIoTruncate(AHandle: Integer; ANewSize: Int64;
  out ASize: Int64): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  ASize := 0;
  if (AHandle <= 0) or (ANewSize < 0) then Exit;
  if not WLFileIoCall(fioTruncate, AHandle, 0, ANewSize, '', nil, 0, Reply) then Exit;
  ASize := Reply.Size;
  Result := True;
end;

function WLFileIoFsync(AHandle: Integer): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  if AHandle <= 0 then Exit;
  Result := WLFileIoCall(fioFsync, AHandle, 0, 0, '', nil, 0, Reply);
end;

function WLFileIoClose(AHandle: Integer): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  if AHandle <= 0 then Exit;
  Result := WLFileIoCall(fioClose, AHandle, 0, 0, '', nil, 0, Reply);
end;

function WLFileIoStat(const AUri: string; out ASize: Int64): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  ASize := 0;
  if AUri = '' then Exit;
  if not WLFileIoCall(fioStat, 0, 0, 0, AUri, nil, 0, Reply) then Exit;
  ASize := Reply.Size;
  Result := True;
end;

function WLFileIoDelete(const AUri: string): Boolean;
var
  Reply: TFileIoReply;
begin
  Result := False;
  if AUri = '' then Exit;
  Result := WLFileIoCall(fioDelete, 0, 0, 0, AUri, nil, 0, Reply);
end;

{ ------------------------------------------------------------------ }
{ TOHOSFileStream                                                    }
{ ------------------------------------------------------------------ }

procedure TOHOSFileStream.CheckHandle;
begin
  if FBroken or (FHandle <= 0) then
    raise EStreamError.Create('OHOS file stream is not open');
end;

constructor TOHOSFileStream.Create(const AUri: string; AMode: Word);
var
  Mode: LongInt;
  Handle: Integer;
  Sz: Int64;
begin
  inherited Create;
  FHandle := 0;
  FPosition := 0;
  FSize := 0;
  FUri := AUri;
  FBroken := False;
  if AUri = '' then
  begin
    FBroken := True;
    raise EStreamError.Create('OHOS file stream: empty URI');
  end;
  if (AMode and fmCreate) = fmCreate then
    { CREATE | TRUNC | READ_WRITE }
    Mode := 64 or 512 or 2
  else
  begin
    case AMode and 3 of
      fmOpenWrite: Mode := 1;         { WRITE_ONLY }
      fmOpenReadWrite: Mode := 2;     { READ_WRITE }
    else
      Mode := 0;                      { fmOpenRead: READ_ONLY }
    end;
  end;
  if not WLFileIoOpen(AUri, Mode, Handle, Sz) then
  begin
    FBroken := True;
    raise EStreamError.CreateFmt('OHOS file stream: cannot open %s', [AUri]);
  end;
  FHandle := Handle;
  FSize := Sz;
  FPosition := 0;
end;

destructor TOHOSFileStream.Destroy;
begin
  if FHandle > 0 then
  try
    WLFileIoClose(FHandle);
  except
  end;
  FHandle := 0;
  inherited Destroy;
end;

function TOHOSFileStream.GetPosition: Int64;
begin
  Result := FPosition;
end;

procedure TOHOSFileStream.SetPosition(const Pos: Int64);
begin
  if Pos < 0 then
    raise EStreamError.Create('OHOS file stream: negative position');
  FPosition := Pos;
end;

function TOHOSFileStream.GetSize: Int64;
begin
  Result := FSize;
end;

procedure TOHOSFileStream.SetSize64(const NewSize: Int64);
var
  NewSz: Int64;
begin
  CheckHandle;
  if NewSize < 0 then
    raise EStreamError.Create('OHOS file stream: negative size');
  if not WLFileIoTruncate(FHandle, NewSize, NewSz) then
  begin
    FBroken := True;
    raise EStreamError.CreateFmt('OHOS file stream: truncate to %d failed', [NewSize]);
  end;
  FSize := NewSz;
  if FPosition > FSize then
    FPosition := FSize;
end;

procedure TOHOSFileStream.SetSize(NewSize: LongInt);
begin
  SetSize64(NewSize);
end;

function TOHOSFileStream.Read(var Buffer; Count: LongInt): LongInt;
var
  Done, Want, NewSize: Int64;
  Chunk: TBytes;
begin
  CheckHandle;
  if Count <= 0 then Exit(0);
  Done := 0;
  while Done < Count do
  begin
    Want := Count - Done;
    if Want > WLFileIoMaxChunk then
      Want := WLFileIoMaxChunk;
    if not WLFileIoRead(FHandle, FPosition + Done, Want, Chunk, NewSize) then
    begin
      FBroken := True;
      raise EStreamError.CreateFmt('OHOS file stream: read failed at %d',
        [FPosition + Done]);
    end;
    FSize := NewSize;
    if Length(Chunk) = 0 then Break;
    Move(Chunk[0], PByte(@Buffer)[Done], Length(Chunk));
    Inc(Done, Length(Chunk));
    if Length(Chunk) < Want then Break;
  end;
  Inc(FPosition, Done);
  Result := Done;
end;

function TOHOSFileStream.Write(const Buffer; Count: LongInt): LongInt;
var
  Done, Written, NewSize: Int64;
  Want: LongInt;
begin
  CheckHandle;
  if Count <= 0 then Exit(0);
  Done := 0;
  while Done < Count do
  begin
    Want := Count - Done;
    if Want > WLFileIoMaxChunk then
      Want := WLFileIoMaxChunk;
    if not WLFileIoWrite(FHandle, FPosition + Done,
      Pointer(PByte(@Buffer) + Done), Want, Written, NewSize) then
    begin
      FBroken := True;
      raise EStreamError.CreateFmt('OHOS file stream: write failed at %d',
        [FPosition + Done]);
    end;
    FSize := NewSize;
    if Written <= 0 then Break;
    Inc(Done, Written);
    if Written < Want then Break;
  end;
  Inc(FPosition, Done);
  Result := Done;
end;

function TOHOSFileStream.Seek(const Offset: Int64;
  Origin: TSeekOrigin): Int64;
var
  NewPos: Int64;
begin
  CheckHandle;
  case Ord(Origin) of
    Ord(soBeginning): NewPos := Offset;
    Ord(soCurrent): NewPos := FPosition + Offset;
    Ord(soEnd): NewPos := FSize + Offset;
  else
    raise EStreamError.Create('OHOS file stream: invalid seek origin');
  end;
  if NewPos < 0 then
    raise EStreamError.Create('OHOS file stream: negative seek position');
  FPosition := NewPos;
  Result := FPosition;
end;

function TOHOSFileStream.Seek(Offset: LongInt; Origin: Word): LongInt;
var
  O: TSeekOrigin;
  NewPos: Int64;
begin
  case Origin of
    0: O := soBeginning;
    1: O := soCurrent;
    2: O := soEnd;
  else
    raise EStreamError.Create('OHOS file stream: invalid seek origin');
  end;
  NewPos := Seek(Int64(Offset), O);
  if (NewPos < Low(LongInt)) or (NewPos > High(LongInt)) then
    raise EStreamError.Create('OHOS file stream: seek position out of range');
  Result := LongInt(NewPos);
end;

{ ------------------------------------------------------------------ }
{ URI helpers                                                        }
{ ------------------------------------------------------------------ }

function HexVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function WLUriDecode(const S: string): string;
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
      Hi := HexVal(S[I + 1]);
      Lo := HexVal(S[I + 2]);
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

function WLUriToPath(const AUri: string): string;
begin
  if Pos('file://', AUri) <> 1 then
    raise EConvertError.Create('not a file URI: ' + AUri);
  Result := WLUriDecode(Copy(AUri, 8, MaxInt));
end;

function WLUriToLocalFile(const AUri, ACacheDir: string): string;
var
  Name: string;
  Src: TOHOSFileStream;
  Dst: TFileStream;
begin
  Name := ExtractFileName(WLUriToPath(AUri));
  if Name = '' then
    Name := 'file.bin';
  if ACacheDir = '' then
    raise EConvertError.Create('empty cache directory');
  if not ForceDirectories(ACacheDir) then
    raise EStreamError.Create('cannot create cache directory: ' + ACacheDir);
  Result := IncludeTrailingPathDelimiter(ACacheDir) + Name;
  Src := TOHOSFileStream.Create(AUri, fmOpenRead);
  try
    Dst := TFileStream.Create(Result, fmCreate);
    try
      Dst.CopyFrom(Src, 0);
    finally
      Dst.Free;
    end;
  finally
    Src.Free;
  end;
end;

initialization
  FFileIoCallLock := TCriticalSection.Create;
  WLSystemSetOnPickerResult(@WLPickerResultDispatch);
{$ifdef OHOS}
  OHOSBridgeSetFileIoResultHandler(@WLFileIoResultDispatch);
{$endif}
finalization
  WLSystemSetOnPickerResult(nil);
  FreeAndNil(FFileIoCallLock);
{$ifdef OHOS}
  OHOSBridgeSetFileIoResultHandler(nil);
{$endif}
end.
