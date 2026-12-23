unit lcl_ohos_system;

{ OHOS system state channel and launch argument consumer for the LCL
  Wayland widgetset.  LCL-owned unit: does not depend on TyControls or
  fpGUI.  See docs/OHOS_SystemState_And_LaunchArgs_Design.md.

  Data path:
    ArkTS collector -> notifySystemState(json) -> C++ FIFO
      -> lcl_bridge_init flush callback (before Application.Initialize, copy only)
      -> WLSystemAcceptPushJson
    runtime -> take_event() -> WLSystemPump (UI thread, 80 ms timer)
      -> minimal JSON parser -> state / want / flags / callbacks.

  The unit only uses the FPC RTL. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  WLSystemEnvelopeVersion = 1;
  WLSystemMaxEnvelopeBytes = 64 * 1024;
  WLSystemMaxPendingEvents = 256;
  WLSystemMaxPendingBytes = 2 * 1024 * 1024;
  WLSystemMaxPumpEventsPerTick = 64;
  WLSystemMaxArgv = 65;

  { CFG_CHANGED_* flags (LongWord bit mask). }
  CFG_CHANGED_COLORMODE  = LongWord($00000001);
  CFG_CHANGED_DIRECTION  = LongWord($00000002);
  CFG_CHANGED_LANGUAGE   = LongWord($00000004);
  CFG_CHANGED_LOCALE     = LongWord($00000008);
  CFG_CHANGED_DENSITY    = LongWord($00000010);
  CFG_CHANGED_FONTSCALE  = LongWord($00000020);
  CFG_CHANGED_DISPLAYSZ  = LongWord($00000040);
  CFG_CHANGED_KEYBOARD   = LongWord($00000080);
  CFG_CHANGED_TIMEFORMAT = LongWord($00000100);
  CFG_CHANGED_DATEFORMAT = LongWord($00000200);
  CFG_CHANGED_TIMEZONE   = LongWord($00000400);
  CFG_CHANGED_POINTER    = LongWord($00000800);
  CFG_CHANGED_THEME      = LongWord($00001000);
  CFG_CHANGED_MEMORY     = LongWord($00002000);
  CFG_CHANGED_POWER      = LongWord($00004000);
  CFG_CHANGED_NETWORK    = LongWord($00008000);
  CFG_CHANGED_LIFECYCLE  = LongWord($00010000);
  CFG_CHANGED_PRINTER    = LongWord($00020000);
  { CFG_CHANGED_STORAGE (bit 18, $00040000) is a review point and not
    defined in phase 1. }

type
  TWLWantInfo = record
    Valid: Boolean;
    Seq: Int64;
    Source: string;              { 'cold' | 'hot' }
    LaunchReason: string;
    LaunchReasonCode: Integer;
    LastExitReason: string;
    LastExitReasonCode: Integer;
    ReceivedAt: Int64;
    DeviceId: string;
    BundleName: string;
    ModuleName: string;
    AbilityName: string;
    Uri: string;
    MimeType: string;            { JSON field name: type }
    Action: string;
    Entities: array of string;
    Flags: QWord;
    ParametersJson: string;      // sanitized parameters object JSON; empty object if none
    ParametersOmitted: Boolean;
  end;

  TWLSystemStateChangeEvent = procedure(AFlags: LongWord;
    const AChangedKeys: array of string) of object;
  TWLWantEvent = procedure(const AWant: TWLWantInfo) of object;
  TWLSystemTakeEventFn = function: PChar; cdecl;
  TWLSystemDiagProc = procedure(const AText: string);

  TWLConfigState = record
    Language: string;
    Locale: string;
    Direction: string;           { unknown|vertical|horizontal }
    ColorMode: string;           { light|dark|not_set|unknown }
    Theme: string;               { light|dark|unknown }
    ScreenDensity: Integer;
    FontSizeScale: Double;
    FontId: string;
    FontWeightScale: Double;
  end;

  TWLTimeState = record
    TimeFormat: string;          { '12'|'24'|'unknown' }
    DateFormat: string;
    TimeZone: string;
  end;

  TWLDisplayState = record
    Width, Height: Integer;
    AvailableWidth, AvailableHeight: Integer;
    Density, DensityDPI, ScaledDensity: Double;
    Orientation: string;
    Rotation: Integer;
    ScreenOn: Boolean;
    LockState: string;           { unknown|locked|unlocked }
    FoldStatus: string;
    FoldMode: string;
  end;

  TWLInputState = record
    KeyboardPresent: Boolean;
    PointerPresent: Boolean;
    MousePresent: Boolean;
    TouchpadPresent: Boolean;
    TouchPresent: Boolean;
  end;

  TWLEnvState = record
    Lifecycle: string;           { created|foreground|background|destroyed }
    Foreground: Boolean;
    MemoryLevel: string;         { unknown|moderate|low|critical }
  end;

  TWLPowerState = record
    BatteryLevel: Integer;
    ChargingState: string;
    PluggedType: string;
    Plugged: Boolean;
    BatteryTemperature: Double;  { degrees C }
    BatteryVoltageMv: Double;
    BatteryHealth: string;
    BatteryPresent: Boolean;
    BatteryCurrentMa: Double;
    CapacityLevel: string;
    SaveMode: Boolean;
    Mode: string;
    Standby: Boolean;
  end;

  TWLNetState = record
    Connected: Boolean;
    NetId: Int64;
    NetType: string;             { none|wifi|cellular|ethernet|bluetooth|vpn|unknown }
    Bearers: string;
    Internet: Boolean;
    Validated: Boolean;
    Metered: Boolean;
    Portal: Boolean;
    Vpn: Boolean;
    UpBandwidthKbps: Int64;
    DownBandwidthKbps: Int64;
  end;

  TWLStorageState = record
    TotalBytes, FreeBytes, UsedBytes: Int64;
    AppBytes, DataBytes, CacheBytes: Int64;
  end;

  TWLPrinterState = record
    Available: Boolean;          { printer.available }
    Count: Integer;              { printer.count (0..16) }
    Truncated: Boolean;          { printer.truncated }
  end;

  TWLPrinterEntry = record
    Id: string;                  { printer.<n>.id }
    Name: string;                { printer.<n>.name }
    Status: string;              { idle|busy|unavailable|unknown }
    Make: string;                { printer.<n>.make (empty when absent) }
    Description: string;         { printer.<n>.description }
    PageSizes: string;           { printer.<n>.pageSizes (comma separated names) }
    ColorModes: string;          { printer.<n>.colorModes (mono,color) }
    DuplexModes: string;         { printer.<n>.duplexModes (none,longEdge,shortEdge) }
    Orientations: string;        { printer.<n>.orientations }
    Preferences: string;         { printer.<n>.preferences (duplex=..;quality=..;...) }
  end;

  { Print job result pushed by the host through the system event queue
    (kind = "print").  State is one of: submitted, succeed, fail, cancel,
    block, closed, error.  Delivered on the UI thread from WLSystemPump. }
  TWLPrintJobResult = record
    JobId: Int64;
    Ok: Boolean;
    State: string;
    Error: string;
  end;
  TWLPrintResultEvent = procedure(const AResult: TWLPrintJobResult) of object;

  { File picker result pushed by the host through the system event queue
    (kind = "picker").  Code is 0 success, -1 user canceled, -2 error.
    Uris holds the selected file:// URIs (empty unless Code = 0); Json keeps
    the raw result JSON reported by ArkTS. }
  TWLFilePickerResult = record
    ReqId: Int64;
    Code: Integer;
    Uris: array of string;
    Json: string;
  end;
  TWLFilePickerResultEvent = procedure(const AResult: TWLFilePickerResult);

  TWLDeviceState = record
    PCMode: string;              { only equals raw deviceInfo.deviceType }
    Brand: string;
    Manufacture: string;
    MarketName: string;
    ProductModel: string;
    HardwareModel: string;
    OsFullName: string;
    SdkApiVersion: Integer;
    DistributionOSName: string;
    DistributionOSVersion: string;
  end;

  TWLSystemState = record
    HasSnapshot: Boolean;
    LastSeq: Int64;
    LastRev: Int64;
    LastUpdateTs: Int64;
    Config: TWLConfigState;
    Time: TWLTimeState;
    Display: TWLDisplayState;
    Input: TWLInputState;
    Env: TWLEnvState;
    Power: TWLPowerState;
    Net: TWLNetState;
    Storage: TWLStorageState;
    Printer: TWLPrinterState;
    Device: TWLDeviceState;
  end;

var
  WLSystemState: TWLSystemState;   { read-only convention; UI thread updates via pump }

{ Lifecycle / initialization }
procedure WLSystemInitFromArgv(AArgc: Integer; AArgv: PPChar);
procedure WLSystemMarkReady;
procedure WLSystemSetHostTakeEvent(AFn: TWLSystemTakeEventFn);
procedure WLSystemAcceptPushJson(AJson: PChar);   { copy only; called from bridge flush }
procedure WLSystemPump;
procedure WLSystemSetDiagHook(AHook: TWLSystemDiagProc);
procedure WLSystemDiag(const AText: string);

{ Callback registration }
procedure WLSystemSetOnStateChange(AEvent: TWLSystemStateChangeEvent);
procedure WLSystemSetOnWant(AEvent: TWLWantEvent);
procedure WLSystemSetOnPrintResult(AEvent: TWLPrintResultEvent);
procedure WLSystemSetOnPickerResult(AEvent: TWLFilePickerResultEvent);

{ State queries }
function WLSystemGetState: TWLSystemState;
function WLSystemHasKey(const AKey: string): Boolean;
function WLSystemGetLastWant: TWLWantInfo;
function WLSystemHasLastWant: Boolean;
function WLSystemNeedsResync: Boolean;
function WLSystemLastSeq: Int64;
function WLSystemLastRev: Int64;
function WLSystemGetPrinter(AIndex: Integer; out AEntry: TWLPrinterEntry): Boolean;

{ Read-only argv queries (from RunMain argc/argv; empty for MainProc) }
function WLSystemArgv0: string;
function WLSystemArgCount: Integer;
function WLSystemArg(AIndex: Integer): string;
{ Value of an option in the host argv: '--lang=zh_CN', '--lang zh_CN' or
  '--lang:zh_CN' all return 'zh_CN'.  Empty when absent or valueless.  LCL's
  own ParamStr/ParamCount belong to the host process, not to this library. }
function WLSystemArgValue(const AFlag: string): string;

implementation

{$ifdef WINDOWS}
procedure libc_free(P: Pointer); cdecl; external 'msvcrt.dll' name 'free';
{$else}
procedure libc_free(P: Pointer); cdecl; external 'c' name 'free';
{$endif}

type
  EJsonParse = class(Exception);

  TJsonKind = (jvkNull, jvkBool, jvkNumber, jvkString, jvkArray, jvkObject);

  TJsonValue = class
  public
    Kind: TJsonKind;
    BoolVal: Boolean;
    IsInt: Boolean;
    IntVal: Int64;
    NumVal: Double;
    NumText: string;
    StrVal: string;
    Items: array of TJsonValue;
    Keys: array of string;
    destructor Destroy; override;
  end;

  TJsonParser = class
  private
    FText: string;
    FPos: Integer;
    FLen: Integer;
    FMembers: Integer;
    FLastError: string;
    function Peek: Char;
    procedure SkipWs;
    function HexVal(C: Char): Integer;
    function ParseHex4: Integer;
    procedure AppendUtf8(var S: string; CP: Cardinal);
    function ParseStringValue: string;
    function ParseNumber: TJsonValue;
    procedure ExpectLiteral(const ALit: string);
    function ParseValue(ADepth: Integer): TJsonValue;
    function ParseObject(ADepth: Integer): TJsonValue;
    function ParseArray(ADepth: Integer): TJsonValue;
  public
    constructor Create(const AText: string);
    function Parse(out ARoot: TJsonValue): Boolean;
    property LastError: string read FLastError;
  end;

  TKVKind = (kvString, kvNumber, kvBool);

  TKVRec = record
    Key: string;
    Kind: TKVKind;
    StrVal: string;
    BoolVal: Boolean;
    IsInt: Boolean;
    IntVal: Int64;
    NumVal: Double;
  end;
  TKVArray = array of TKVRec;
  TStringArray = array of string;

var
  FKV: TKVArray;
  FArgv: TStringArray;
  FArgv0: string;
  FPending: TStringArray;
  FPendingHead: Integer;
  FPendingBytes: SizeInt;
  FHostTakeEvent: TWLSystemTakeEventFn = nil;
  FReady: Boolean = False;
  FPumping: Boolean = False;
  FOnStateChange: TWLSystemStateChangeEvent = nil;
  FOnWant: TWLWantEvent = nil;
  FOnPrintResult: TWLPrintResultEvent = nil;
  FOnPickerResult: TWLFilePickerResultEvent = nil;
  FDiagHook: TWLSystemDiagProc = nil;
  FResyncNeeded: Boolean = False;
  FLastWant: TWLWantInfo;
  FHasLastWant: Boolean = False;
  FLastWantSeq: Int64 = 0;
  FArgWarned: Boolean = False;

{ ------------------------------------------------------------------ }
{ Diagnostics                                                        }
{ ------------------------------------------------------------------ }

procedure LogDiag(const S: string);
begin
  if Assigned(FDiagHook) then
    try
      FDiagHook(S);
    except
    end;
end;

{ ------------------------------------------------------------------ }
{ Minimal JSON DOM / parser / serializer                             }
{ ------------------------------------------------------------------ }

destructor TJsonValue.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(Items) do
    Items[I].Free;
  SetLength(Items, 0);
  SetLength(Keys, 0);
  inherited Destroy;
end;

constructor TJsonParser.Create(const AText: string);
begin
  inherited Create;
  FText := AText;
  FPos := 1;
  FLen := Length(AText);
  FMembers := 0;
  FLastError := '';
end;

function TJsonParser.Peek: Char;
begin
  if (FPos >= 1) and (FPos <= FLen) then
    Result := FText[FPos]
  else
    Result := #0;
end;

procedure TJsonParser.SkipWs;
begin
  while FPos <= FLen do
  begin
    case FText[FPos] of
      ' ', #9, #10, #13: Inc(FPos);
    else
      Break;
    end;
  end;
end;

function TJsonParser.HexVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function TJsonParser.ParseHex4: Integer;
var
  I, V: Integer;
begin
  Result := 0;
  for I := 1 to 4 do
  begin
    if FPos > FLen then
      raise EJsonParse.Create('truncated unicode escape');
    V := HexVal(FText[FPos]);
    if V < 0 then
      raise EJsonParse.Create('bad unicode escape');
    Result := (Result shl 4) or V;
    Inc(FPos);
  end;
end;

procedure TJsonParser.AppendUtf8(var S: string; CP: Cardinal);
begin
  if CP <= $7F then
    S := S + Chr(CP)
  else if CP <= $7FF then
    S := S + Chr($C0 or (CP shr 6)) + Chr($80 or (CP and $3F))
  else if CP <= $FFFF then
    S := S + Chr($E0 or (CP shr 12)) +
             Chr($80 or ((CP shr 6) and $3F)) +
             Chr($80 or (CP and $3F))
  else
    S := S + Chr($F0 or (CP shr 18)) +
             Chr($80 or ((CP shr 12) and $3F)) +
             Chr($80 or ((CP shr 6) and $3F)) +
             Chr($80 or (CP and $3F));
end;

function TJsonParser.ParseStringValue: string;
var
  C: Char;
  CP, Low: Integer;
begin
  if Peek <> '"' then
    raise EJsonParse.Create('expected string');
  Inc(FPos);
  Result := '';
  while FPos <= FLen do
  begin
    C := FText[FPos];
    Inc(FPos);
    if C = '"' then
      Exit;
    if C = '\' then
    begin
      if FPos > FLen then
        Break;
      C := FText[FPos];
      Inc(FPos);
      case C of
        '"': Result := Result + '"';
        '\': Result := Result + '\';
        '/': Result := Result + '/';
        'b': Result := Result + #8;
        'f': Result := Result + #12;
        'n': Result := Result + #10;
        'r': Result := Result + #13;
        't': Result := Result + #9;
        'u':
          begin
            CP := ParseHex4;
            if (CP >= $D800) and (CP <= $DBFF) then
            begin
              Low := -1;
              if (FPos + 1 <= FLen) and (FText[FPos] = '\') and
                 (FText[FPos + 1] = 'u') then
              begin
                Inc(FPos, 2);
                Low := ParseHex4;
              end;
              if (Low >= $DC00) and (Low <= $DFFF) then
                CP := $10000 + ((CP - $D800) shl 10) + (Low - $DC00)
              else
                CP := $FFFD;
            end
            else if (CP >= $DC00) and (CP <= $DFFF) then
              CP := $FFFD;
            AppendUtf8(Result, Cardinal(CP));
          end;
      else
        raise EJsonParse.Create('bad escape');
      end;
    end
    else
    begin
      if Ord(C) < $20 then
        raise EJsonParse.Create('control char in string');
      Result := Result + C;
    end;
  end;
  raise EJsonParse.Create('unterminated string');
end;

function TJsonParser.ParseNumber: TJsonValue;
var
  StartPos: Integer;
  Tok: string;
  IV: Int64;
  DV: Double;
  Fmt: TFormatSettings;
  HasFrac: Boolean;
begin
  StartPos := FPos;
  if Peek = '-' then
    Inc(FPos);
  if Peek = '0' then
    Inc(FPos)
  else if (Peek >= '1') and (Peek <= '9') then
  begin
    while (Peek >= '0') and (Peek <= '9') do
      Inc(FPos);
  end
  else
    raise EJsonParse.Create('bad number');

  HasFrac := False;
  if Peek = '.' then
  begin
    HasFrac := True;
    Inc(FPos);
    if not ((Peek >= '0') and (Peek <= '9')) then
      raise EJsonParse.Create('bad fraction');
    while (Peek >= '0') and (Peek <= '9') do
      Inc(FPos);
  end;
  if (Peek = 'e') or (Peek = 'E') then
  begin
    HasFrac := True;
    Inc(FPos);
    if (Peek = '+') or (Peek = '-') then
      Inc(FPos);
    if not ((Peek >= '0') and (Peek <= '9')) then
      raise EJsonParse.Create('bad exponent');
    while (Peek >= '0') and (Peek <= '9') do
      Inc(FPos);
  end;

  Tok := Copy(FText, StartPos, FPos - StartPos);
  Result := TJsonValue.Create;
  try
    Result.Kind := jvkNumber;
    Result.NumText := Tok;
    if (not HasFrac) and TryStrToInt64(Tok, IV) then
    begin
      Result.IsInt := True;
      Result.IntVal := IV;
      Result.NumVal := IV;
    end
    else
    begin
      Result.IsInt := False;
      Result.IntVal := 0;
      Fmt := DefaultFormatSettings;
      Fmt.DecimalSeparator := '.';
      try
        DV := StrToFloat(Tok, Fmt);
      except
        raise EJsonParse.Create('bad float');
      end;
      Result.NumVal := DV;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure TJsonParser.ExpectLiteral(const ALit: string);
var
  Lit: string;
begin
  Lit := Copy(FText, FPos, Length(ALit));
  if Lit <> ALit then
    raise EJsonParse.Create('bad literal');
  Inc(FPos, Length(ALit));
end;

function TJsonParser.ParseValue(ADepth: Integer): TJsonValue;
begin
  SkipWs;
  if FPos > FLen then
    raise EJsonParse.Create('unexpected end');
  case FText[FPos] of
    '{': Result := ParseObject(ADepth + 1);
    '[': Result := ParseArray(ADepth + 1);
    '"':
      begin
        Result := TJsonValue.Create;
        try
          Result.Kind := jvkString;
          Result.StrVal := ParseStringValue;
        except
          Result.Free;
          raise;
        end;
      end;
    't':
      begin
        ExpectLiteral('true');
        Result := TJsonValue.Create;
        Result.Kind := jvkBool;
        Result.BoolVal := True;
      end;
    'f':
      begin
        ExpectLiteral('false');
        Result := TJsonValue.Create;
        Result.Kind := jvkBool;
        Result.BoolVal := False;
      end;
    'n':
      begin
        ExpectLiteral('null');
        Result := TJsonValue.Create;
        Result.Kind := jvkNull;
      end;
    '-', '0'..'9': Result := ParseNumber;
  else
    raise EJsonParse.Create('unexpected character');
  end;
end;

function TJsonParser.ParseObject(ADepth: Integer): TJsonValue;
var
  Child: TJsonValue;
  Key: string;
  I, Idx, N: Integer;
begin
  if ADepth > 8 then
    raise EJsonParse.Create('depth limit');
  Result := TJsonValue.Create;
  try
    Result.Kind := jvkObject;
    Inc(FPos); // opening brace
    SkipWs;
    if Peek = '}' then
    begin
      Inc(FPos);
      Exit;
    end;
    while True do
    begin
      SkipWs;
      if Peek <> '"' then
        raise EJsonParse.Create('expected object key');
      Key := ParseStringValue;
      SkipWs;
      if Peek <> ':' then
        raise EJsonParse.Create('expected colon');
      Inc(FPos);
      Child := ParseValue(ADepth);
      Inc(FMembers);
      if FMembers > 512 then
        raise EJsonParse.Create('member limit');
      Idx := -1;
      for I := 0 to High(Result.Keys) do
        if Result.Keys[I] = Key then
        begin
          Idx := I;
          Break;
        end;
      if Idx >= 0 then
      begin
        Result.Items[Idx].Free;
        Result.Items[Idx] := Child;
      end
      else
      begin
        N := Length(Result.Items);
        SetLength(Result.Items, N + 1);
        SetLength(Result.Keys, N + 1);
        Result.Items[N] := Child;
        Result.Keys[N] := Key;
      end;
      SkipWs;
      if Peek = ',' then
      begin
        Inc(FPos);
        Continue;
      end;
      if Peek = '}' then
      begin
        Inc(FPos);
        Break;
      end;
      raise EJsonParse.Create('expected comma or }');
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TJsonParser.ParseArray(ADepth: Integer): TJsonValue;
var
  Child: TJsonValue;
  N: Integer;
begin
  if ADepth > 8 then
    raise EJsonParse.Create('depth limit');
  Result := TJsonValue.Create;
  try
    Result.Kind := jvkArray;
    Inc(FPos); // opening bracket
    SkipWs;
    if Peek = ']' then
    begin
      Inc(FPos);
      Exit;
    end;
    while True do
    begin
      Child := ParseValue(ADepth);
      N := Length(Result.Items);
      SetLength(Result.Items, N + 1);
      Result.Items[N] := Child;
      SkipWs;
      if Peek = ',' then
      begin
        Inc(FPos);
        Continue;
      end;
      if Peek = ']' then
      begin
        Inc(FPos);
        Break;
      end;
      raise EJsonParse.Create('expected comma or ]');
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TJsonParser.Parse(out ARoot: TJsonValue): Boolean;
begin
  ARoot := nil;
  FLastError := '';
  try
    SkipWs;
    ARoot := ParseValue(0);
    SkipWs;
    if FPos <= FLen then
      raise EJsonParse.Create('trailing characters');
    Result := True;
  except
    on E: Exception do
    begin
      FreeAndNil(ARoot);
      FLastError := E.Message;
      Result := False;
    end;
  end;
end;

function FindMember(AObj: TJsonValue; const AName: string): TJsonValue;
var
  I: Integer;
begin
  Result := nil;
  if (AObj = nil) or (AObj.Kind <> jvkObject) then
    Exit;
  for I := 0 to High(AObj.Keys) do
    if AObj.Keys[I] = AName then
    begin
      Result := AObj.Items[I];
      Exit;
    end;
end;

function GetStrField(AObj: TJsonValue; const AName: string): string;
var
  N: TJsonValue;
begin
  Result := '';
  N := FindMember(AObj, AName);
  if (N <> nil) and (N.Kind = jvkString) then
    Result := N.StrVal;
end;

function GetIntField(AObj: TJsonValue; const AName: string; out AVal: Int64): Boolean;
var
  N: TJsonValue;
begin
  AVal := 0;
  N := FindMember(AObj, AName);
  Result := (N <> nil) and (N.Kind = jvkNumber) and N.IsInt;
  if Result then
    AVal := N.IntVal;
end;

function HexDigit(N: Integer): Char;
begin
  if N < 10 then
    Result := Chr(Ord('0') + N)
  else
    Result := Chr(Ord('a') + N - 10);
end;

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
      #12: Result := Result + '\f';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      #9: Result := Result + '\t';
    else
      if Ord(C) < $20 then
        Result := Result + '\u00' + HexDigit(Ord(C) shr 4) + HexDigit(Ord(C) and $0F)
      else
        Result := Result + C;
    end;
  end;
end;

function JsonSerialize(ANode: TJsonValue): string;
var
  I: Integer;
begin
  Result := '';
  if ANode = nil then
    Exit('null');
  case ANode.Kind of
    jvkNull: Result := 'null';
    jvkBool:
      if ANode.BoolVal then Result := 'true' else Result := 'false';
    jvkNumber:
      if ANode.NumText <> '' then
        Result := ANode.NumText
      else if ANode.IsInt then
        Result := IntToStr(ANode.IntVal)
      else
        Result := '0';
    jvkString: Result := '"' + JsonEscape(ANode.StrVal) + '"';
    jvkArray:
      begin
        Result := '[';
        for I := 0 to High(ANode.Items) do
        begin
          if I > 0 then Result := Result + ',';
          Result := Result + JsonSerialize(ANode.Items[I]);
        end;
        Result := Result + ']';
      end;
    jvkObject:
      begin
        Result := '{';
        for I := 0 to High(ANode.Items) do
        begin
          if I > 0 then Result := Result + ',';
          Result := Result + '"' + JsonEscape(ANode.Keys[I]) + '":' +
                    JsonSerialize(ANode.Items[I]);
        end;
        Result := Result + '}';
      end;
  end;
end;

{ ------------------------------------------------------------------ }
{ Known-key classification and raw key/value table                   }
{ ------------------------------------------------------------------ }

function KeyIn(const AKey: string; const AKeys: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AKeys) do
    if AKey = AKeys[I] then
      Exit(True);
  Result := False;
end;

function IsPrinterEntryKey(const AKey: string; out ASuffix: string): Boolean;
var
  DotPos, I: Integer;
  NumPart: string;
begin
  Result := False;
  ASuffix := '';
  if Copy(AKey, 1, 8) <> 'printer.' then
    Exit;
  DotPos := 0;
  for I := 9 to Length(AKey) do
    if AKey[I] = '.' then
    begin
      DotPos := I;
      Break;
    end;
  if DotPos <= 9 then
    Exit;
  NumPart := Copy(AKey, 9, DotPos - 9);
  for I := 1 to Length(NumPart) do
    if not (NumPart[I] in ['0'..'9']) then
      Exit;
  ASuffix := Copy(AKey, DotPos + 1, MaxInt);
  Result := (ASuffix = 'id') or (ASuffix = 'name') or
            (ASuffix = 'status') or (ASuffix = 'make') or
            (ASuffix = 'description') or (ASuffix = 'pageSizes') or
            (ASuffix = 'colorModes') or (ASuffix = 'duplexModes') or
            (ASuffix = 'orientations') or (ASuffix = 'preferences');
end;

{ 0 = unknown (any scalar), 1 = string, 2 = number, 3 = boolean }
function ExpectedKind(const AKey: string): Integer;
var
  Suffix: string;
begin
  Result := 0;
  if KeyIn(AKey, [
    'cfg.language', 'cfg.locale', 'cfg.direction', 'cfg.colorMode',
    'cfg.theme', 'cfg.fontId',
    'time.timeFormat', 'time.dateFormat', 'time.timeZone',
    'display.orientation', 'display.lockState', 'display.foldStatus',
    'display.foldMode',
    'env.lifecycle', 'env.memoryLevel',
    'power.chargingState', 'power.pluggedType', 'power.batteryHealth',
    'power.capacityLevel', 'power.mode',
    'net.type', 'net.bearers',
    'device.pcMode', 'device.brand', 'device.manufacture',
    'device.marketName', 'device.productModel', 'device.hardwareModel',
    'device.osFullName', 'device.distributionOSName',
    'device.distributionOSVersion']) then
    Exit(1);

  if KeyIn(AKey, [
    'cfg.screenDensity', 'cfg.fontSizeScale', 'cfg.fontWeightScale',
    'display.width', 'display.height', 'display.availableWidth',
    'display.availableHeight', 'display.density', 'display.densityDPI',
    'display.scaledDensity', 'display.rotation',
    'power.batteryLevel', 'power.batteryTemperature',
    'power.batteryVoltageMv', 'power.batteryCurrentMa',
    'net.netId', 'net.upBandwidthKbps', 'net.downBandwidthKbps',
    'storage.totalBytes', 'storage.freeBytes', 'storage.usedBytes',
    'storage.appBytes', 'storage.dataBytes', 'storage.cacheBytes',
    'device.sdkApiVersion',
    'printer.count']) then
    Exit(2);

  if KeyIn(AKey, [
    'display.screenOn',
    'input.keyboardPresent', 'input.pointerPresent', 'input.mousePresent',
    'input.touchpadPresent', 'input.touchPresent',
    'env.foreground',
    'power.plugged', 'power.batteryPresent', 'power.saveMode',
    'power.standby',
    'net.connected', 'net.internet', 'net.validated', 'net.metered',
    'net.portal', 'net.vpn',
    'printer.available', 'printer.truncated']) then
    Exit(3);

  if IsPrinterEntryKey(AKey, Suffix) then
    Exit(1);
end;

function KVFind(const AKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FKV) do
    if FKV[I].Key = AKey then
      Exit(I);
  Result := -1;
end;

function KVLookup(const AKey: string; out ARec: TKVRec): Boolean;
var
  Idx: Integer;
begin
  Idx := KVFind(AKey);
  Result := Idx >= 0;
  if Result then
    ARec := FKV[Idx];
end;

function KVSame(const A, B: TKVRec): Boolean;
begin
  if (A.Key <> B.Key) or (A.Kind <> B.Kind) then
    Exit(False);
  case A.Kind of
    kvString: Result := A.StrVal = B.StrVal;
    kvBool: Result := A.BoolVal = B.BoolVal;
    kvNumber:
      if A.IsInt and B.IsInt then
        Result := A.IntVal = B.IntVal
      else
        Result := A.NumVal = B.NumVal;
  end;
end;

function KVFromNode(const AKey: string; ANode: TJsonValue; out ARec: TKVRec): Boolean;
var
  Exp: Integer;
begin
  Result := False;
  ARec := Default(TKVRec);
  if (ANode = nil) or (AKey = '') then
    Exit;
  Exp := ExpectedKind(AKey);
  case ANode.Kind of
    jvkString:
      begin
        if (Exp <> 0) and (Exp <> 1) then Exit;
        ARec.Kind := kvString;
        ARec.StrVal := ANode.StrVal;
      end;
    jvkNumber:
      begin
        if (Exp <> 0) and (Exp <> 2) then Exit;
        ARec.Kind := kvNumber;
        ARec.IsInt := ANode.IsInt;
        ARec.IntVal := ANode.IntVal;
        ARec.NumVal := ANode.NumVal;
      end;
    jvkBool:
      begin
        if (Exp <> 0) and (Exp <> 3) then Exit;
        ARec.Kind := kvBool;
        ARec.BoolVal := ANode.BoolVal;
      end;
  else
    Exit;
  end;
  ARec.Key := AKey;
  Result := True;
end;

{ Returns True when the stored value changed (new key or different value). }
function KVSetOrReplace(const ARec: TKVRec): Boolean;
var
  Idx: Integer;
begin
  Idx := KVFind(ARec.Key);
  if Idx >= 0 then
  begin
    if KVSame(FKV[Idx], ARec) then
      Exit(False);
    FKV[Idx] := ARec;
    Exit(True);
  end;
  Idx := Length(FKV);
  SetLength(FKV, Idx + 1);
  FKV[Idx] := ARec;
  Result := True;
end;

function KVDelete(const AKey: string): Boolean;
var
  Idx, I: Integer;
begin
  Idx := KVFind(AKey);
  if Idx < 0 then
    Exit(False);
  for I := Idx to High(FKV) - 1 do
    FKV[I] := FKV[I + 1];
  SetLength(FKV, Length(FKV) - 1);
  Result := True;
end;

procedure AddUniqueKey(var AKeys: TStringArray; const AKey: string);
var
  I: Integer;
begin
  for I := 0 to High(AKeys) do
    if AKeys[I] = AKey then
      Exit;
  SetLength(AKeys, Length(AKeys) + 1);
  AKeys[High(AKeys)] := AKey;
end;

{ ------------------------------------------------------------------ }
{ Typed state rebuild from the raw key/value table                   }
{ ------------------------------------------------------------------ }

function KVInt(const ARec: TKVRec): Int64;
begin
  if ARec.IsInt then
    Result := ARec.IntVal
  else
    Result := Trunc(ARec.NumVal);
end;

function KVDouble(const ARec: TKVRec): Double;
begin
  if ARec.IsInt then
    Result := ARec.IntVal
  else
    Result := ARec.NumVal;
end;

procedure RebuildTypedState;
var
  I: Integer;
  K: string;
  R: TKVRec;
  C: TWLConfigState;
  T: TWLTimeState;
  D: TWLDisplayState;
  Inp: TWLInputState;
  Env: TWLEnvState;
  P: TWLPowerState;
  N: TWLNetState;
  S: TWLStorageState;
  Pr: TWLPrinterState;
  Dev: TWLDeviceState;
begin
  C := Default(TWLConfigState);
  C.ColorMode := 'unknown';
  C.Theme := 'unknown';

  T := Default(TWLTimeState);
  T.TimeFormat := 'unknown';
  T.DateFormat := 'unknown';
  T.TimeZone := 'unknown';

  D := Default(TWLDisplayState);
  D.Orientation := 'unknown';
  D.LockState := 'unknown';
  D.FoldStatus := 'unknown';
  D.FoldMode := 'unknown';

  Inp := Default(TWLInputState);

  Env := Default(TWLEnvState);
  Env.MemoryLevel := 'unknown';

  P := Default(TWLPowerState);
  N := Default(TWLNetState);
  S := Default(TWLStorageState);
  Pr := Default(TWLPrinterState);

  Dev := Default(TWLDeviceState);
  Dev.PCMode := 'unknown';

  for I := 0 to High(FKV) do
  begin
    R := FKV[I];
    K := R.Key;

    { cfg.* }
    if K = 'cfg.language' then C.Language := R.StrVal
    else if K = 'cfg.locale' then C.Locale := R.StrVal
    else if K = 'cfg.direction' then C.Direction := R.StrVal
    else if K = 'cfg.colorMode' then C.ColorMode := R.StrVal
    else if K = 'cfg.theme' then C.Theme := R.StrVal
    else if K = 'cfg.screenDensity' then C.ScreenDensity := Integer(KVInt(R))
    else if K = 'cfg.fontSizeScale' then C.FontSizeScale := KVDouble(R)
    else if K = 'cfg.fontId' then C.FontId := R.StrVal
    else if K = 'cfg.fontWeightScale' then C.FontWeightScale := KVDouble(R)

    { time.* }
    else if K = 'time.timeFormat' then T.TimeFormat := R.StrVal
    else if K = 'time.dateFormat' then T.DateFormat := R.StrVal
    else if K = 'time.timeZone' then T.TimeZone := R.StrVal

    { display.* }
    else if K = 'display.width' then D.Width := Integer(KVInt(R))
    else if K = 'display.height' then D.Height := Integer(KVInt(R))
    else if K = 'display.availableWidth' then D.AvailableWidth := Integer(KVInt(R))
    else if K = 'display.availableHeight' then D.AvailableHeight := Integer(KVInt(R))
    else if K = 'display.density' then D.Density := KVDouble(R)
    else if K = 'display.densityDPI' then D.DensityDPI := KVDouble(R)
    else if K = 'display.scaledDensity' then D.ScaledDensity := KVDouble(R)
    else if K = 'display.orientation' then D.Orientation := R.StrVal
    else if K = 'display.rotation' then D.Rotation := Integer(KVInt(R))
    else if K = 'display.screenOn' then D.ScreenOn := R.BoolVal
    else if K = 'display.lockState' then D.LockState := R.StrVal
    else if K = 'display.foldStatus' then D.FoldStatus := R.StrVal
    else if K = 'display.foldMode' then D.FoldMode := R.StrVal

    { input.* }
    else if K = 'input.keyboardPresent' then Inp.KeyboardPresent := R.BoolVal
    else if K = 'input.pointerPresent' then Inp.PointerPresent := R.BoolVal
    else if K = 'input.mousePresent' then Inp.MousePresent := R.BoolVal
    else if K = 'input.touchpadPresent' then Inp.TouchpadPresent := R.BoolVal
    else if K = 'input.touchPresent' then Inp.TouchPresent := R.BoolVal

    { env.* }
    else if K = 'env.lifecycle' then Env.Lifecycle := R.StrVal
    else if K = 'env.foreground' then Env.Foreground := R.BoolVal
    else if K = 'env.memoryLevel' then Env.MemoryLevel := R.StrVal

    { power.* }
    else if K = 'power.batteryLevel' then P.BatteryLevel := Integer(KVInt(R))
    else if K = 'power.chargingState' then P.ChargingState := R.StrVal
    else if K = 'power.pluggedType' then P.PluggedType := R.StrVal
    else if K = 'power.plugged' then P.Plugged := R.BoolVal
    else if K = 'power.batteryTemperature' then P.BatteryTemperature := KVDouble(R)
    else if K = 'power.batteryVoltageMv' then P.BatteryVoltageMv := KVDouble(R)
    else if K = 'power.batteryHealth' then P.BatteryHealth := R.StrVal
    else if K = 'power.batteryPresent' then P.BatteryPresent := R.BoolVal
    else if K = 'power.batteryCurrentMa' then P.BatteryCurrentMa := KVDouble(R)
    else if K = 'power.capacityLevel' then P.CapacityLevel := R.StrVal
    else if K = 'power.saveMode' then P.SaveMode := R.BoolVal
    else if K = 'power.mode' then P.Mode := R.StrVal
    else if K = 'power.standby' then P.Standby := R.BoolVal

    { net.* }
    else if K = 'net.connected' then N.Connected := R.BoolVal
    else if K = 'net.netId' then N.NetId := KVInt(R)
    else if K = 'net.type' then N.NetType := R.StrVal
    else if K = 'net.bearers' then N.Bearers := R.StrVal
    else if K = 'net.internet' then N.Internet := R.BoolVal
    else if K = 'net.validated' then N.Validated := R.BoolVal
    else if K = 'net.metered' then N.Metered := R.BoolVal
    else if K = 'net.portal' then N.Portal := R.BoolVal
    else if K = 'net.vpn' then N.Vpn := R.BoolVal
    else if K = 'net.upBandwidthKbps' then N.UpBandwidthKbps := KVInt(R)
    else if K = 'net.downBandwidthKbps' then N.DownBandwidthKbps := KVInt(R)

    { storage.* }
    else if K = 'storage.totalBytes' then S.TotalBytes := KVInt(R)
    else if K = 'storage.freeBytes' then S.FreeBytes := KVInt(R)
    else if K = 'storage.usedBytes' then S.UsedBytes := KVInt(R)
    else if K = 'storage.appBytes' then S.AppBytes := KVInt(R)
    else if K = 'storage.dataBytes' then S.DataBytes := KVInt(R)
    else if K = 'storage.cacheBytes' then S.CacheBytes := KVInt(R)

    { printer.* summary (entries are read from the raw table) }
    else if K = 'printer.available' then Pr.Available := R.BoolVal
    else if K = 'printer.count' then Pr.Count := Integer(KVInt(R))
    else if K = 'printer.truncated' then Pr.Truncated := R.BoolVal

    { device.* }
    else if K = 'device.pcMode' then Dev.PCMode := R.StrVal
    else if K = 'device.brand' then Dev.Brand := R.StrVal
    else if K = 'device.manufacture' then Dev.Manufacture := R.StrVal
    else if K = 'device.marketName' then Dev.MarketName := R.StrVal
    else if K = 'device.productModel' then Dev.ProductModel := R.StrVal
    else if K = 'device.hardwareModel' then Dev.HardwareModel := R.StrVal
    else if K = 'device.osFullName' then Dev.OsFullName := R.StrVal
    else if K = 'device.sdkApiVersion' then Dev.SdkApiVersion := Integer(KVInt(R))
    else if K = 'device.distributionOSName' then Dev.DistributionOSName := R.StrVal
    else if K = 'device.distributionOSVersion' then Dev.DistributionOSVersion := R.StrVal;
  end;

  WLSystemState.Config := C;
  WLSystemState.Time := T;
  WLSystemState.Display := D;
  WLSystemState.Input := Inp;
  WLSystemState.Env := Env;
  WLSystemState.Power := P;
  WLSystemState.Net := N;
  WLSystemState.Storage := S;
  WLSystemState.Printer := Pr;
  WLSystemState.Device := Dev;
end;

{ ------------------------------------------------------------------ }
{ Flags and callbacks                                                }
{ ------------------------------------------------------------------ }

function FlagForKey(const AKey: string): LongWord;
begin
  if AKey = 'cfg.colorMode' then Exit(CFG_CHANGED_COLORMODE);
  if AKey = 'cfg.direction' then Exit(CFG_CHANGED_DIRECTION);
  if AKey = 'cfg.language' then Exit(CFG_CHANGED_LANGUAGE);
  if AKey = 'cfg.locale' then Exit(CFG_CHANGED_LOCALE);
  if KeyIn(AKey, ['cfg.screenDensity', 'display.density', 'display.densityDPI',
                  'display.scaledDensity']) then
    Exit(CFG_CHANGED_DENSITY);
  if KeyIn(AKey, ['cfg.fontSizeScale', 'cfg.fontId', 'cfg.fontWeightScale']) then
    Exit(CFG_CHANGED_FONTSCALE);
  if KeyIn(AKey, ['display.width', 'display.height', 'display.availableWidth',
                  'display.availableHeight', 'display.orientation',
                  'display.rotation', 'display.foldStatus', 'display.foldMode']) then
    Exit(CFG_CHANGED_DISPLAYSZ);
  if AKey = 'input.keyboardPresent' then Exit(CFG_CHANGED_KEYBOARD);
  if AKey = 'time.timeFormat' then Exit(CFG_CHANGED_TIMEFORMAT);
  if AKey = 'time.dateFormat' then Exit(CFG_CHANGED_DATEFORMAT);
  if AKey = 'time.timeZone' then Exit(CFG_CHANGED_TIMEZONE);
  if KeyIn(AKey, ['input.pointerPresent', 'input.mousePresent',
                  'input.touchpadPresent', 'input.touchPresent']) then
    Exit(CFG_CHANGED_POINTER);
  if AKey = 'cfg.theme' then Exit(CFG_CHANGED_THEME);
  if AKey = 'env.memoryLevel' then Exit(CFG_CHANGED_MEMORY);
  if KeyIn(AKey, ['env.lifecycle', 'env.foreground', 'display.screenOn',
                  'display.lockState']) then
    Exit(CFG_CHANGED_LIFECYCLE);
  Result := 0;
  if Copy(AKey, 1, 6) = 'power.' then Exit(CFG_CHANGED_POWER);
  if Copy(AKey, 1, 4) = 'net.' then Exit(CFG_CHANGED_NETWORK);
  if Copy(AKey, 1, 8) = 'printer.' then Exit(CFG_CHANGED_PRINTER);
end;

procedure FireStateChanged(const AChanged: TStringArray);
var
  Flags: LongWord;
  I: Integer;
begin
  Flags := 0;
  for I := 0 to High(AChanged) do
    Flags := Flags or FlagForKey(AChanged[I]);
  if Assigned(FOnStateChange) then
    try
      FOnStateChange(Flags, AChanged);
    except
      on E: Exception do
        LogDiag('state callback exception: ' + E.Message);
    end;
end;

{ ------------------------------------------------------------------ }
{ Envelope processing                                                }
{ ------------------------------------------------------------------ }

procedure ParseWant(ARoot: TJsonValue; ASeq: Int64; out AW: TWLWantInfo);
var
  S: string;
  V: Int64;
  Node: TJsonValue;
  I, N: Integer;
begin
  AW := Default(TWLWantInfo);
  AW.Valid := True;
  AW.Seq := ASeq;

  S := GetStrField(ARoot, 'source');
  if (S = 'cold') or (S = 'hot') then
    AW.Source := S
  else
    AW.Source := 'hot';

  S := GetStrField(ARoot, 'launchReason');
  if S = '' then S := 'UNKNOWN';
  AW.LaunchReason := S;
  if GetIntField(ARoot, 'launchReasonCode', V) then
    AW.LaunchReasonCode := Integer(V)
  else
    AW.LaunchReasonCode := 0;

  S := GetStrField(ARoot, 'lastExitReason');
  if S = '' then S := 'UNKNOWN';
  AW.LastExitReason := S;
  if GetIntField(ARoot, 'lastExitReasonCode', V) then
    AW.LastExitReasonCode := Integer(V)
  else
    AW.LastExitReasonCode := 0;

  AW.DeviceId := GetStrField(ARoot, 'deviceId');
  AW.BundleName := GetStrField(ARoot, 'bundleName');
  AW.ModuleName := GetStrField(ARoot, 'moduleName');
  AW.AbilityName := GetStrField(ARoot, 'abilityName');
  AW.Uri := GetStrField(ARoot, 'uri');
  AW.MimeType := GetStrField(ARoot, 'type');
  AW.Action := GetStrField(ARoot, 'action');

  SetLength(AW.Entities, 0);
  Node := FindMember(ARoot, 'entities');
  if (Node <> nil) and (Node.Kind = jvkArray) then
  begin
    N := 0;
    for I := 0 to High(Node.Items) do
      if (Node.Items[I].Kind = jvkString) and (N < 64) then
      begin
        SetLength(AW.Entities, N + 1);
        AW.Entities[N] := Node.Items[I].StrVal;
        Inc(N);
      end;
  end;

  AW.Flags := 0;
  Node := FindMember(ARoot, 'flags');
  if (Node <> nil) and (Node.Kind = jvkNumber) then
  begin
    if Node.IsInt and (Node.IntVal >= 0) then
      AW.Flags := QWord(Node.IntVal)
    else if (not Node.IsInt) and (Node.NumVal >= 0) and
            (Node.NumVal <= 9007199254740992.0) then
      AW.Flags := QWord(Trunc(Node.NumVal));
  end;

  if GetIntField(ARoot, 'receivedAt', V) then
    AW.ReceivedAt := V
  else if GetIntField(ARoot, 'ts', V) then
    AW.ReceivedAt := V
  else
    AW.ReceivedAt := 0;

  Node := FindMember(ARoot, 'parameters');
  if (Node <> nil) and (Node.Kind = jvkObject) then
    AW.ParametersJson := JsonSerialize(Node)
  else
    AW.ParametersJson := '{}';

  AW.ParametersOmitted := False;
  Node := FindMember(ARoot, 'parametersOmitted');
  if (Node <> nil) and (Node.Kind = jvkBool) then
    AW.ParametersOmitted := Node.BoolVal;
end;

procedure ProcessSnapshot(const ARoot: TJsonValue; ASeq, ARev, ATs: Int64;
  const AReason: string);
var
  SetNode: TJsonValue;
  NewKV: TKVArray;
  Rec: TKVRec;
  I, J: Integer;
  Changed: TStringArray;
  OldIdx, NewIdx: Integer;
  Same: Boolean;
begin
  if ARev < 1 then
  begin
    LogDiag('snapshot invalid rev ignored');
    Exit;
  end;
  if (ASeq <= WLSystemState.LastSeq) and (ARev <= WLSystemState.LastRev) then
  begin
    LogDiag('snapshot stale seq/rev ignored');
    Exit;
  end;
  SetNode := FindMember(ARoot, 'set');
  if (SetNode = nil) or (SetNode.Kind <> jvkObject) then
  begin
    LogDiag('snapshot missing set ignored');
    Exit;
  end;

  SetLength(NewKV, 0);
  for I := 0 to High(SetNode.Keys) do
  begin
    if KVFromNode(SetNode.Keys[I], SetNode.Items[I], Rec) then
    begin
      J := Length(NewKV);
      SetLength(NewKV, J + 1);
      NewKV[J] := Rec;
    end
    else
      LogDiag('snapshot invalid key ignored: ' + SetNode.Keys[I]);
  end;

  SetLength(Changed, 0);
  if not WLSystemState.HasSnapshot then
  begin
    for I := 0 to High(FKV) do
      AddUniqueKey(Changed, FKV[I].Key);
    for I := 0 to High(NewKV) do
      AddUniqueKey(Changed, NewKV[I].Key);
  end
  else
  begin
    for I := 0 to High(FKV) do
    begin
      NewIdx := -1;
      for J := 0 to High(NewKV) do
        if NewKV[J].Key = FKV[I].Key then
        begin
          NewIdx := J;
          Break;
        end;
      if (NewIdx < 0) or (not KVSame(FKV[I], NewKV[NewIdx])) then
        AddUniqueKey(Changed, FKV[I].Key);
    end;
    for I := 0 to High(NewKV) do
    begin
      OldIdx := -1;
      for J := 0 to High(FKV) do
        if FKV[J].Key = NewKV[I].Key then
        begin
          OldIdx := J;
          Break;
        end;
      Same := (OldIdx >= 0) and KVSame(FKV[OldIdx], NewKV[I]);
      if not Same then
        AddUniqueKey(Changed, NewKV[I].Key);
    end;
  end;

  FKV := NewKV;
  WLSystemState.HasSnapshot := True;
  WLSystemState.LastRev := ARev;
  if ASeq > WLSystemState.LastSeq then
    WLSystemState.LastSeq := ASeq;
  WLSystemState.LastUpdateTs := ATs;
  FResyncNeeded := False;
  RebuildTypedState;

  if Length(Changed) > 0 then
    FireStateChanged(Changed);
end;

procedure ProcessDelta(const ARoot: TJsonValue; ASeq, ARev, ATs: Int64;
  const AReason: string);
var
  DelNode, SetNode, Item: TJsonValue;
  Rec: TKVRec;
  I: Integer;
  Changed: TStringArray;
  HasAny: Boolean;
begin
  if ARev < 1 then
  begin
    LogDiag('delta invalid rev ignored');
    Exit;
  end;
  if ASeq <= WLSystemState.LastSeq then
  begin
    LogDiag('delta duplicate seq ignored');
    Exit;
  end;
  if ASeq > WLSystemState.LastSeq + 1 then
  begin
    FResyncNeeded := True;
    LogDiag('delta seq gap');
  end;
  if ARev <= WLSystemState.LastRev then
  begin
    LogDiag('delta stale rev ignored');
    WLSystemState.LastSeq := ASeq;
    Exit;
  end;
  if ARev > WLSystemState.LastRev + 1 then
  begin
    FResyncNeeded := True;
    LogDiag('delta rev gap');
  end;

  DelNode := FindMember(ARoot, 'del');
  SetNode := FindMember(ARoot, 'set');
  HasAny := (DelNode <> nil) or (SetNode <> nil);
  if not HasAny then
  begin
    LogDiag('delta has neither set nor del ignored');
    Exit;
  end;

  SetLength(Changed, 0);
  if DelNode <> nil then
  begin
    if DelNode.Kind <> jvkArray then
      LogDiag('delta del is not an array ignored')
    else
      for I := 0 to High(DelNode.Items) do
      begin
        Item := DelNode.Items[I];
        if Item.Kind <> jvkString then
          LogDiag('delta del non-string item ignored')
        else if KVDelete(Item.StrVal) then
          AddUniqueKey(Changed, Item.StrVal);
      end;
  end;

  if SetNode <> nil then
  begin
    if SetNode.Kind <> jvkObject then
      LogDiag('delta set is not an object ignored')
    else
      for I := 0 to High(SetNode.Keys) do
      begin
        if KVFromNode(SetNode.Keys[I], SetNode.Items[I], Rec) then
        begin
          if KVSetOrReplace(Rec) then
            AddUniqueKey(Changed, SetNode.Keys[I]);
        end
        else
          LogDiag('delta invalid key ignored: ' + SetNode.Keys[I]);
      end;
  end;

  WLSystemState.LastRev := ARev;
  WLSystemState.LastSeq := ASeq;
  WLSystemState.LastUpdateTs := ATs;
  if Length(Changed) > 0 then
  begin
    RebuildTypedState;
    FireStateChanged(Changed);
  end;
end;

procedure ProcessWant(const ARoot: TJsonValue; ASeq: Int64);
var
  W: TWLWantInfo;
begin
  if ASeq <= FLastWantSeq then
  begin
    LogDiag('want duplicate skipped');
    Exit;
  end;
  if ASeq <= WLSystemState.LastSeq then
  begin
    LogDiag('want old seq skipped');
    Exit;
  end;
  if ASeq > WLSystemState.LastSeq + 1 then
  begin
    FResyncNeeded := True;
    LogDiag('want seq gap');
  end;
  ParseWant(ARoot, ASeq, W);
  WLSystemState.LastSeq := ASeq;
  FLastWant := W;
  FHasLastWant := True;
  FLastWantSeq := ASeq;
  if Assigned(FOnWant) then
    try
      FOnWant(FLastWant);
    except
      on E: Exception do
        LogDiag('want callback exception: ' + E.Message);
    end;
end;

procedure ProcessPrintResult(const ARoot: TJsonValue);
var
  R: TWLPrintJobResult;
  JobId: Int64;
  OkNode: TJsonValue;
begin
  R := Default(TWLPrintJobResult);
  if not GetIntField(ARoot, 'id', JobId) or (JobId <= 0) then
  begin
    LogDiag('print result bad id ignored');
    Exit;
  end;
  R.JobId := JobId;
  R.State := GetStrField(ARoot, 'state');
  R.Error := GetStrField(ARoot, 'error');
  OkNode := FindMember(ARoot, 'ok');
  R.Ok := (OkNode <> nil) and (OkNode.Kind = jvkBool) and OkNode.BoolVal;
  LogDiag('print result id=' + IntToStr(JobId) + ' state=' + R.State +
    ' ok=' + BoolToStr(R.Ok, True));
  if Assigned(FOnPrintResult) then
    try
      FOnPrintResult(R);
    except
      on E: Exception do
        LogDiag('print callback exception: ' + E.Message);
    end;
end;

procedure ProcessFilePickerResult(const ARoot: TJsonValue);
var
  R: TWLFilePickerResult;
  ReqId, Code64: Int64;
  JsonText: string;
  Inner: TJsonValue;
  InnerParser: TJsonParser;
  UrisNode, Item: TJsonValue;
  I: Integer;
  S: string;
begin
  R := Default(TWLFilePickerResult);
  R.Code := -2;
  if not GetIntField(ARoot, 'reqId', ReqId) or (ReqId <= 0) then
  begin
    LogDiag('picker result bad reqId ignored');
    Exit;
  end;
  R.ReqId := ReqId;
  JsonText := GetStrField(ARoot, 'json');
  R.Json := JsonText;
  if JsonText <> '' then
  begin
    Inner := nil;
    InnerParser := TJsonParser.Create(JsonText);
    try
      if InnerParser.Parse(Inner) then
      begin
        try
          if Inner.Kind = jvkObject then
          begin
            if GetIntField(Inner, 'code', Code64) then
              R.Code := Integer(Code64)
            else
              R.Code := -2;
            UrisNode := FindMember(Inner, 'uris');
            if (UrisNode <> nil) and (UrisNode.Kind = jvkArray) then
              for I := 0 to High(UrisNode.Items) do
              begin
                Item := UrisNode.Items[I];
                if (Item <> nil) and (Item.Kind = jvkString) and
                   (Item.StrVal <> '') then
                begin
                  S := Item.StrVal;
                  SetLength(R.Uris, Length(R.Uris) + 1);
                  R.Uris[High(R.Uris)] := S;
                end;
              end;
          end;
        finally
          Inner.Free;
        end;
      end
      else
        LogDiag('picker result inner json parse error: ' + InnerParser.LastError);
    finally
      InnerParser.Free;
    end;
  end;
  LogDiag('picker result req=' + IntToStr(ReqId) + ' code=' + IntToStr(R.Code) +
    ' uris=' + IntToStr(Length(R.Uris)));
  if Assigned(FOnPickerResult) then
    try
      FOnPickerResult(R);
    except
      on E: Exception do
        LogDiag('picker callback exception: ' + E.Message);
    end;
end;

procedure ProcessEnvelope(const AText: string);
var
  Parser: TJsonParser;
  Root: TJsonValue;
  V, Seq, Rev, Ts: Int64;
  KindStr, Reason: string;
begin
  Parser := TJsonParser.Create(AText);
  try
    if not Parser.Parse(Root) then
    begin
      LogDiag('json parse error: ' + Parser.LastError);
      Exit;
    end;
    try
      if Root.Kind <> jvkObject then
      begin
        LogDiag('envelope root is not object ignored');
        Exit;
      end;
      if (not GetIntField(Root, 'v', V)) or (V <> WLSystemEnvelopeVersion) then
      begin
        LogDiag('envelope bad version ignored');
        Exit;
      end;
      KindStr := GetStrField(Root, 'kind');
      if KindStr = 'print' then
      begin
        { Print job results are standalone events; they do not consume a
          system-state seq/rev slot. }
        ProcessPrintResult(Root);
        Exit;
      end;
      if KindStr = 'picker' then
      begin
        { Picker results are standalone events; they do not consume a
          system-state seq/rev slot. }
        ProcessFilePickerResult(Root);
        Exit;
      end;
      if not GetIntField(Root, 'seq', Seq) or (Seq <= 0) then
      begin
        LogDiag('envelope bad seq ignored');
        Exit;
      end;
      if not GetIntField(Root, 'rev', Rev) then
        Rev := 0;
      if not GetIntField(Root, 'ts', Ts) then
        Ts := 0;
      Reason := GetStrField(Root, 'reason');

      if KindStr = 'snapshot' then
        ProcessSnapshot(Root, Seq, Rev, Ts, Reason)
      else if KindStr = 'delta' then
        ProcessDelta(Root, Seq, Rev, Ts, Reason)
      else if KindStr = 'want' then
        ProcessWant(Root, Seq)
      else
        LogDiag('unknown envelope kind ignored: ' + KindStr);
    finally
      Root.Free;
    end;
  finally
    Parser.Free;
  end;
end;

procedure ProcessEnvelopeSafe(const AText: string);
begin
  try
    ProcessEnvelope(AText);
  except
    on E: Exception do
      LogDiag('envelope exception: ' + E.Message);
  end;
end;

{ ------------------------------------------------------------------ }
{ Public API                                                         }
{ ------------------------------------------------------------------ }

procedure WLSystemInitFromArgv(AArgc: Integer; AArgv: PPChar);
var
  I, N: Integer;
  P: PChar;
begin
  SetLength(FArgv, 0);
  FArgv0 := '';
  FArgWarned := False;
  if (AArgv <> nil) and (AArgc > 0) then
  begin
    N := AArgc;
    if N > WLSystemMaxArgv then
    begin
      LogDiag('argv count truncated');
      N := WLSystemMaxArgv;
    end;
    SetLength(FArgv, N);
    for I := 0 to N - 1 do
    begin
      P := AArgv[I];
      if P <> nil then
        SetString(FArgv[I], P, StrLen(P))
      else
        FArgv[I] := '';
    end;
    if N > 0 then
      FArgv0 := FArgv[0];
  end;

  { New session: first snapshot is a fresh baseline and reports all keys as
    changed; LastWant is empty until a want event arrives.  Sequence and
    revision counters stay monotonic within the process.  Any queued raw
    envelopes from a previous session are discarded and pumping stays
    disabled until WLSystemMarkReady after Application.Initialize. }
  FReady := False;
  FPumping := False;
  SetLength(FPending, 0);
  FPendingHead := 0;
  FPendingBytes := 0;
  FHasLastWant := False;
  FLastWant := Default(TWLWantInfo);
  WLSystemState.HasSnapshot := False;
  WLSystemState.LastUpdateTs := 0;
  FResyncNeeded := False;
  SetLength(FKV, 0);
  RebuildTypedState;
end;

procedure WLSystemMarkReady;
begin
  FReady := True;
end;

procedure WLSystemSetHostTakeEvent(AFn: TWLSystemTakeEventFn);
begin
  FHostTakeEvent := AFn;
end;

procedure WLSystemSetDiagHook(AHook: TWLSystemDiagProc);
begin
  FDiagHook := AHook;
end;

procedure WLSystemDiag(const AText: string);
begin
  LogDiag(AText);
end;

procedure WLSystemSetOnStateChange(AEvent: TWLSystemStateChangeEvent);
begin
  FOnStateChange := AEvent;
end;

procedure WLSystemSetOnWant(AEvent: TWLWantEvent);
begin
  FOnWant := AEvent;
end;

procedure WLSystemSetOnPrintResult(AEvent: TWLPrintResultEvent);
begin
  FOnPrintResult := AEvent;
end;

procedure WLSystemSetOnPickerResult(AEvent: TWLFilePickerResultEvent);
begin
  FOnPickerResult := AEvent;
end;

procedure WLSystemAcceptPushJson(AJson: PChar);
var
  S: string;
  L: SizeInt;
begin
  if AJson = nil then
    Exit;
  L := StrLen(AJson);
  if L <= 0 then
    Exit;
  if L > WLSystemMaxEnvelopeBytes then
  begin
    LogDiag('push envelope oversize dropped');
    Exit;
  end;
  if ((Length(FPending) - FPendingHead) >= WLSystemMaxPendingEvents) or
     (FPendingBytes + L > WLSystemMaxPendingBytes) then
  begin
    LogDiag('push pending queue full dropped');
    Exit;
  end;
  SetString(S, AJson, L);
  SetLength(FPending, Length(FPending) + 1);
  FPending[High(FPending)] := S;
  Inc(FPendingBytes, L);
end;

procedure WLSystemPump;
var
  S: string;
  P: PChar;
  Count: Integer;
  L: SizeInt;
begin
  if not FReady then
    Exit;
  if FPumping then
    Exit;
  FPumping := True;
  try
    Count := 0;
    while (Count < WLSystemMaxPumpEventsPerTick) and
          (FPendingHead < Length(FPending)) do
    begin
      S := FPending[FPendingHead];
      Dec(FPendingBytes, Length(S));
      FPending[FPendingHead] := '';
      Inc(FPendingHead);
      if FPendingHead >= Length(FPending) then
      begin
        SetLength(FPending, 0);
        FPendingHead := 0;
      end;
      Inc(Count);
      ProcessEnvelopeSafe(S);
    end;

    while (Count < WLSystemMaxPumpEventsPerTick) and Assigned(FHostTakeEvent) do
    begin
      P := FHostTakeEvent();
      if P = nil then
        Break;
      try
        L := StrLen(P);
        if L > 0 then
          SetString(S, P, L)
        else
          S := '';
      finally
        libc_free(P);
      end;
      if Length(S) = 0 then
        Continue;
      if Length(S) > WLSystemMaxEnvelopeBytes then
      begin
        LogDiag('runtime envelope oversize skipped');
        Continue;
      end;
      Inc(Count);
      ProcessEnvelopeSafe(S);
    end;
  finally
    FPumping := False;
  end;
end;

function WLSystemGetState: TWLSystemState;
begin
  Result := WLSystemState;
end;

function WLSystemHasKey(const AKey: string): Boolean;
begin
  Result := KVFind(AKey) >= 0;
end;

function WLSystemGetLastWant: TWLWantInfo;
begin
  Result := FLastWant;
end;

function WLSystemHasLastWant: Boolean;
begin
  Result := FHasLastWant;
end;

function WLSystemNeedsResync: Boolean;
begin
  Result := FResyncNeeded;
end;

function WLSystemLastSeq: Int64;
begin
  Result := WLSystemState.LastSeq;
end;

function WLSystemLastRev: Int64;
begin
  Result := WLSystemState.LastRev;
end;

function WLSystemGetPrinter(AIndex: Integer; out AEntry: TWLPrinterEntry): Boolean;
var
  Prefix: string;
  R: TKVRec;
  Any: Boolean;
begin
  AEntry := Default(TWLPrinterEntry);
  AEntry.Status := 'unknown';
  Result := False;
  if (AIndex < 0) or (AIndex >= WLSystemState.Printer.Count) then
    Exit;
  Prefix := 'printer.' + IntToStr(AIndex) + '.';
  Any := False;
  if KVLookup(Prefix + 'id', R) and (R.Kind = kvString) then
  begin
    AEntry.Id := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'name', R) and (R.Kind = kvString) then
  begin
    AEntry.Name := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'status', R) and (R.Kind = kvString) then
  begin
    if R.StrVal <> '' then
      AEntry.Status := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'make', R) and (R.Kind = kvString) then
  begin
    AEntry.Make := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'description', R) and (R.Kind = kvString) then
  begin
    AEntry.Description := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'pageSizes', R) and (R.Kind = kvString) then
  begin
    AEntry.PageSizes := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'colorModes', R) and (R.Kind = kvString) then
  begin
    AEntry.ColorModes := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'duplexModes', R) and (R.Kind = kvString) then
  begin
    AEntry.DuplexModes := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'orientations', R) and (R.Kind = kvString) then
  begin
    AEntry.Orientations := R.StrVal;
    Any := True;
  end;
  if KVLookup(Prefix + 'preferences', R) and (R.Kind = kvString) then
  begin
    AEntry.Preferences := R.StrVal;
    Any := True;
  end;
  Result := Any;
end;

function WLSystemArgv0: string;
begin
  Result := FArgv0;
end;

function WLSystemArgCount: Integer;
begin
  Result := Length(FArgv);
end;

function WLSystemArg(AIndex: Integer): string;
begin
  if (AIndex < 0) or (AIndex >= Length(FArgv)) then
  begin
    if not FArgWarned then
    begin
      FArgWarned := True;
      LogDiag('WLSystemArg index out of range');
    end;
    Exit('');
  end;
  Result := FArgv[AIndex];
end;

function WLSystemArgValue(const AFlag: string): string;
var
  I, N, L: Integer;
  S: string;
begin
  Result := '';
  if AFlag = '' then Exit;
  L := Length(AFlag);
  N := Length(FArgv);
  for I := 0 to N - 1 do
  begin
    S := FArgv[I];
    if S = AFlag then
    begin
      if I + 1 < N then Result := FArgv[I + 1];
      Exit;
    end;
    if (Length(S) > L + 1) and (Copy(S, 1, L) = AFlag) and
       ((S[L + 1] = '=') or (S[L + 1] = ':')) then
    begin
      Result := Copy(S, L + 2, MaxInt);
      Exit;
    end;
  end;
end;

initialization
  SetLength(FKV, 0);
  SetLength(FArgv, 0);
  SetLength(FPending, 0);
  FPendingHead := 0;
  FPendingBytes := 0;
  RebuildTypedState;
end.
