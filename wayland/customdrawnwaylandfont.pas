unit customdrawnwaylandfont;

{ Central font selection and fallback for the Wayland/OHOS CustomDrawn
  widgetset.

  The unit intentionally has no OHOS-only link dependency in its common
  path.  System font directories are selected with an ifdef; the actual
  text rasterisation still goes through EasyLazFreeType, matching the
  rest of the widgetset. }

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  Classes, SysUtils, Math, Graphics, FPImage, LCLType, LCLProc,
  EasyLazFreeType, LazFreeTypeIntfDrawer, LazUTF8
  {$ifdef OHOS}, customdrawnwaylandfont_ohos{$endif};

type
  TWlFontPitch = (wfpDefault, wfpFixed, wfpVariable);

  TWlFontStyle = record
    Bold: Boolean;
    Italic: Boolean;
    Underline: Boolean;
    Strikeout: Boolean;
    Pitch: TWlFontPitch;
  end;

  TWlFontFace = class
  private
    FPath: string;
    FFaceIndex: Integer;
    FFamily: string;
    FFamilyLoaded: Boolean;
    FProbe: TFreeTypeFont;
    FProbeBroken: Boolean;
    FCoverage: array[0..$FFFF] of Byte;
    FIsMonospace: Boolean;
    FIsBoldStyle: Boolean;
    FIsItalicStyle: Boolean;
    FStyleFlagsLoaded: Boolean;
    FOnlyFormat12: Boolean;
    FNative: Boolean;
    FNativeTypeface: Pointer;
    FNativeChar: LongWord;
    function GetFamily: string;
    function GetIsBoldStyle: Boolean;
    function GetIsItalicStyle: Boolean;
    procedure EnsureStyleFlags;
  public
    constructor Create(const APath: string; AFaceIndex: Integer = 0);
    constructor CreateNative(AChar: LongWord; ATypeface: Pointer);
    destructor Destroy; override;
    function HasGlyph(ACodepoint: LongWord): Boolean;
    function HasBmpGlyph(ACodepoint: Word): Boolean;
    property Path: string read FPath;
    property FaceIndex: Integer read FFaceIndex;
    property Family: string read GetFamily;
    property IsMonospace: Boolean read FIsMonospace;
    property IsBoldStyle: Boolean read GetIsBoldStyle;
    property IsItalicStyle: Boolean read GetIsItalicStyle;
    property OnlyFormat12: Boolean read FOnlyFormat12;
    property IsNative: Boolean read FNative;
    property NativeTypeface: Pointer read FNativeTypeface;
  end;

  TWlFontChain = class
  private
    FBase: TWlFontFace;
    FFallbacks: TList;
    FStyle: TWlFontStyle;
    FLatinFace: TWlFontFace;
    FPreferLatinForAscii: Boolean;
    FPreferMonoFallback: Boolean;
    FBaseIsCjk: Boolean;
    FBmpFace: array[0..$FFFF] of TWlFontFace;
    function FaceRank(AFace: TWlFontFace): Integer;
  public
    constructor Create(ABase: TWlFontFace; const AStyle: TWlFontStyle);
    destructor Destroy; override;
    procedure AddFallback(AFace: TWlFontFace);
    procedure Configure(APreferLatinForAscii, APreferMonoFallback: Boolean;
      ALatinFace: TWlFontFace);
    procedure SortFallbacksForPitch;
    function Resolve(ACodepoint: LongWord): TWlFontFace;
    property Base: TWlFontFace read FBase;
    property Style: TWlFontStyle read FStyle;
    property LatinFace: TWlFontFace read FLatinFace;
  end;

  TWlTextRun = record
    StartByte: Integer;
    LenBytes: Integer;
    Face: TWlFontFace;
    Font: TFreeTypeFont;
  end;
  TWlTextRunArray = array of TWlTextRun;

  TWlFontManager = class
  private
    FConfigLoaded: Boolean;
    FEnabled: Boolean;
    FPreferLatinForAscii: Boolean;
    FPreferMonoFallback: Boolean;
    FLazySystemFonts: Boolean;
    FScanSystem: Boolean;
    FDebug: Boolean;
    FHinting: Boolean;
    FConfigPath: string;
    FHomeDir: string;
    FAppDir: string;
    FExtraDirs: TStringList;
    FAliases: TStringList;
    FFallbackMap: TStringList;
    FAliasPaths: TStringList;
    FSystemPaths: TStringList;
    FFaces: TStringList;
    FChains: TStringList;
    FFonts: TStringList;
    FNativeFaces: TStringList;
    FBaseFamilyMap: TStringList;
    FFamilyNames: TStringList;
    FFamilyNamesLoaded: Boolean;
    FDiscovered: Boolean;
    FCachedCjk: string;
    FCachedLatin: string;
    FCachedMono: string;
    FCachedCjkValid: Boolean;
    FCachedLatinValid: Boolean;
    FCachedMonoValid: Boolean;
    FConfigRevision: Integer;
    procedure Log(const S: string);
    procedure LoadConfig;
    procedure ResetConfig;
    procedure EnsureDiscovered;
    procedure AddScanDir(const ADir: string);
    procedure AddFontPath(const APath: string);
    procedure ScanDir(const ADir: string; ADepth: Integer);
    function GetEnabled: Boolean;
    function GetDebug: Boolean;
    function GetHinting: Boolean;
    function GetNativeText: Boolean;
    function DefaultFallbackSpec: string;
    function FamilyFallbackSpec(const AFamily: string): string;
    function ResolveFilePath(const AValue: string): string;
    function ResolveStylePath(const APath, AAlias: string;
      const AStyle: TWlFontStyle): string;
    function FindFamily(const AFamily: string): string;
    function FindCjk: string;
    function FindLatin: string;
    function FindMono: string;
    function FindByCodepoint(ACodepoint: LongWord): string;
    function FirstSystemPath: string;
    procedure InvalidateFindCache;
    function ResolveNativeFace(ACodepoint: LongWord;
      const AStyle: TWlFontStyle): TWlFontFace;
  public
    constructor Create;
    destructor Destroy; override;
    function GetFace(const APath: string): TWlFontFace;
    procedure GetFamilies(AList: TStrings);
    function RegisterFontPath(const APath: string): string;
    function ResolveAlias(const AAlias: string; const AStyle: TWlFontStyle): string;
    function ResolveBasePath(const AFamily: string; const AStyle: TWlFontStyle): string;
    function GetChain(const ABasePath: string; const AStyle: TWlFontStyle): TWlFontChain;
    function GetFont(AFace: TWlFontFace; APointSize, ADPI: Integer): TFreeTypeFont;
    function BuildRuns(const S: string; AChain: TWlFontChain;
      APointSize, ADPI: Integer): TWlTextRunArray;
    function BuildLayout(const S: string; AChain: TWlFontChain;
      APointSize, ADPI: Integer): Single;
    function TextWidth(const ABasePath: string; APointSize, ADPI: Integer;
      const S: string; const AStyle: TWlFontStyle): Single;
    function TextHeight(const ABasePath: string; APointSize, ADPI: Integer;
      const S: string; const AStyle: TWlFontStyle): Single;
    function FontAscent(const ABasePath: string; APointSize, ADPI: Integer;
      const AStyle: TWlFontStyle): Single;
    function FontDescent(const ABasePath: string; APointSize, ADPI: Integer;
      const AStyle: TWlFontStyle): Single;
    function IsCjkFirst(const APath: string): Boolean;
    procedure ReloadConfig;
    property Enabled: Boolean read GetEnabled;
    property Debug: Boolean read GetDebug;
    property Hinting: Boolean read GetHinting;
    property NativeTextEnabled: Boolean read GetNativeText;
  end;

var
  WlFontFallbackEnabled: Boolean = True;

function WlFonts: TWlFontManager;
function WlFontFallbackActive: Boolean;
function WlDefaultFontFamily: string;
function WlTextNeedsComplexLayout(const S: string): Boolean;
function WlMakeStyle(ABold, AItalic: Boolean; APitch: TWlFontPitch;
  AUnderline: Boolean = False; AStrikeout: Boolean = False): TWlFontStyle;

procedure WlDrawText(ADrawer: TIntfFreeTypeDrawer; X, Y: Single;
  const S: string; const ABasePath: string; APointSize, ADPI: Integer;
  AColor: TFPColor; const AStyle: TWlFontStyle);
function WlTextWidth(const ABasePath: string; APointSize, ADPI: Integer;
  const S: string; const AStyle: TWlFontStyle): Single;
function WlTextHeight(const ABasePath: string; APointSize, ADPI: Integer;
  const S: string; const AStyle: TWlFontStyle): Single;
function WlFontAscent(const ABasePath: string; APointSize, ADPI: Integer;
  const AStyle: TWlFontStyle): Single;
function WlFontDescent(const ABasePath: string; APointSize, ADPI: Integer;
  const AStyle: TWlFontStyle): Single;
function WlResolveBasePath(const AFamily: string;
  const AStyle: TWlFontStyle): string;

implementation

type
  { Scanline receiver for synthetic oblique text.  EasyLazFreeType's
    RenderText reports pixel rows through a TDirectRenderingFunction callback;
    shifting each row horizontally by slope * (baseline - y) leans the glyphs
    right at the top exactly like a true italic face. }
  TWlShearRenderer = class
  private
    FDrawer: TIntfFreeTypeDrawer;
    FColor: TFPColor;
    FBaseline: Single;
    FSlope: Single;
  public
    procedure RenderDirectly(X, Y, Tx: Integer; Data: Pointer);
  end;

var
  FWlFonts: TWlFontManager = nil;

{ ---------------------------------------------------------------------------
  Small TTF helpers

  Only the tables needed for family matching and pitch detection are read.
  EasyLazFreeType remains responsible for the actual glyph rasterisation.
  --------------------------------------------------------------------------- }

function WlTagEquals(const A: array of Byte; const ATag: string): Boolean;
begin
  Result := (Length(A) = 4) and (Length(ATag) = 4) and
    (A[0] = Ord(ATag[1])) and (A[1] = Ord(ATag[2])) and
    (A[2] = Ord(ATag[3])) and (A[3] = Ord(ATag[4]));
end;

function WlReadU16(AStream: TStream): Word;
var
  B: array[0..1] of Byte;
begin
  AStream.ReadBuffer(B, SizeOf(B));
  Result := (Word(B[0]) shl 8) or Word(B[1]);
end;

function WlReadU32(AStream: TStream): LongWord;
var
  B: array[0..3] of Byte;
begin
  AStream.ReadBuffer(B, SizeOf(B));
  Result := (LongWord(B[0]) shl 24) or (LongWord(B[1]) shl 16) or
    (LongWord(B[2]) shl 8) or LongWord(B[3]);
end;

function WlTtfFindTable(AStream: TStream; const ATag: string): Int64;
var
  Version: array[0..3] of Byte;
  NumTables: Word;
  Tag: array[0..3] of Byte;
  I: Integer;
  TableOffset: LongWord;
begin
  Result := 0;
  AStream.Position := 0;
  if AStream.Read(Version, SizeOf(Version)) <> SizeOf(Version) then Exit;
  { TTC collections are deliberately skipped in M1. }
  if (Version[0] = Ord('t')) and (Version[1] = Ord('t')) and
     (Version[2] = Ord('c')) and (Version[3] = Ord('f')) then Exit;
  NumTables := WlReadU16(AStream);
  AStream.Seek(6, soCurrent); { searchRange, entrySelector, rangeShift }
  for I := 0 to NumTables - 1 do
  begin
    AStream.ReadBuffer(Tag, SizeOf(Tag));
    AStream.Seek(4, soCurrent); { checksum }
    TableOffset := WlReadU32(AStream);
    AStream.Seek(4, soCurrent); { length }
    if WlTagEquals(Tag, ATag) then
      Exit(TableOffset);
  end;
end;

{ EasyLazFreeType needs an outline table (glyf + loca) to open a TrueType face.
  Bitmap-only color emoji fonts (CBDT/CBLC) and CFF/OpenType faces cannot be
  rasterised by it; opening them raises EFreeType from the first text query.
  Filter them out at discovery so enumeration and family/fallback resolution
  only see faces the renderer can actually draw. }
function WlTtfHasOutlineTables(const APath: string): Boolean;
var
  Stream: TFileStream;
  Version: array[0..3] of Byte;
  NumTables: Word;
  Tag: array[0..3] of Byte;
  I: Integer;
  HasGlyf, HasLoca: Boolean;
begin
  Result := False;
  HasGlyf := False;
  HasLoca := False;
  Stream := nil;
  try
    try
      Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
      Stream.Position := 0;
      if Stream.Read(Version, SizeOf(Version)) <> SizeOf(Version) then Exit;
      { TrueType sfnt version 0x00010000 or Apple 'true'; skip TTC/OTTO. }
      if not (((Version[0] = 0) and (Version[1] = 1) and
               (Version[2] = 0) and (Version[3] = 0)) or
              ((Version[0] = Ord('t')) and (Version[1] = Ord('r')) and
               (Version[2] = Ord('u')) and (Version[3] = Ord('e')))) then
        Exit;
      NumTables := WlReadU16(Stream);
      Stream.Seek(6, soCurrent); { searchRange, entrySelector, rangeShift }
      for I := 0 to NumTables - 1 do
      begin
        if Stream.Read(Tag, SizeOf(Tag)) <> SizeOf(Tag) then Break;
        Stream.Seek(12, soCurrent); { checksum, offset, length }
        if WlTagEquals(Tag, 'glyf') then HasGlyf := True
        else if WlTagEquals(Tag, 'loca') then HasLoca := True;
        if HasGlyf and HasLoca then Exit(True);
      end;
    except
      Result := False;
    end;
  finally
    Stream.Free;
  end;
end;

function WlUtf16BeToUtf8(const ABytes: array of Byte): string;
var
  I, Cp: Integer;
  W1, W2: Word;
begin
  Result := '';
  I := 0;
  while I + 1 <= High(ABytes) do
  begin
    W1 := (Word(ABytes[I]) shl 8) or Word(ABytes[I + 1]);
    Inc(I, 2);
    if (W1 >= $D800) and (W1 <= $DBFF) and (I + 1 <= High(ABytes)) then
    begin
      W2 := (Word(ABytes[I]) shl 8) or Word(ABytes[I + 1]);
      Inc(I, 2);
      if (W2 >= $DC00) and (W2 <= $DFFF) then
        Cp := $10000 + ((W1 - $D800) shl 10) + (W2 - $DC00)
      else
        Cp := W1;
    end
    else
      Cp := W1;
    if Cp <> 0 then
      Result := Result + UnicodeToUTF8(Cp);
  end;
end;

function WlTtfFamilyName(const APath: string): string;
var
  Stream: TFileStream;
  NameOffset: Int64;
  Format, Count, StringOffset: Word;
  I: Integer;
  Platform, Encoding, Language, NameID, RecLen, RecOffset: Word;
  Buf: array of Byte;
  Fam16, Fam1, S: string;
begin
  Result := '';
  Fam16 := '';
  Fam1 := '';
  Stream := nil;
  try
    try
      Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
      NameOffset := WlTtfFindTable(Stream, 'name');
      if NameOffset = 0 then Exit;
      Stream.Position := NameOffset;
      Format := WlReadU16(Stream);
      if Format > 1 then Exit;
      Count := WlReadU16(Stream);
      StringOffset := WlReadU16(Stream);
      for I := 0 to Count - 1 do
      begin
        Platform := WlReadU16(Stream);
        Encoding := WlReadU16(Stream);
        Language := WlReadU16(Stream);
        NameID := WlReadU16(Stream);
        RecLen := WlReadU16(Stream);
        RecOffset := WlReadU16(Stream);
        if (NameID <> 1) and (NameID <> 16) then Continue;
        if RecLen = 0 then Continue;
        if (Platform <> 0) and (Platform <> 3) and (Platform <> 1) then Continue;
        if (Platform = 3) and (Encoding <> 1) and (Encoding <> 10) then Continue;
        SetLength(Buf, RecLen);
        Stream.Position := NameOffset + StringOffset + RecOffset;
        Stream.ReadBuffer(Buf[0], RecLen);
        if (Platform = 0) or (Platform = 3) then
        begin
          SetLength(S, RecLen);
          S := WlUtf16BeToUtf8(Buf);
        end
        else
        begin
          SetLength(S, RecLen);
          for Language := 0 to RecLen - 1 do
            S[Language + 1] := AnsiChar(Buf[Language]);
        end;
        if S = '' then Continue;
        if NameID = 16 then
        begin
          if Fam16 = '' then Fam16 := S;
        end
        else if Fam1 = '' then
          Fam1 := S;
      end;
    except
      { A malformed or unreadable font is not fatal. }
    end;
  finally
    Stream.Free;
  end;
  if Fam16 <> '' then Result := Fam16
  else Result := Fam1;
end;

procedure WlSplitFallbackList(const S: string; AList: TStrings);
var
  P, StartPos: Integer;
  Item: string;
begin
  AList.Clear;
  StartPos := 1;
  P := 1;
  while P <= Length(S) + 1 do
  begin
    if (P > Length(S)) or (S[P] = ',') or (S[P] = ';') then
    begin
      Item := Trim(Copy(S, StartPos, P - StartPos));
      if Item <> '' then AList.Add(Item);
      StartPos := P + 1;
    end;
    Inc(P);
  end;
end;

function WlTtfIsFixedPitch(const APath: string): Boolean;
var
  Stream: TFileStream;
  PostOffset: Int64;
  Version, FixedPitch: LongWord;
begin
  Result := False;
  Stream := nil;
  try
    try
      Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
      PostOffset := WlTtfFindTable(Stream, 'post');
      if PostOffset = 0 then Exit;
      Stream.Position := PostOffset;
      Version := WlReadU32(Stream);
      if Version = $00030000 then
      begin
        { post v3 has no glyph names but keeps the fixed-pitch field. }
      end;
      Stream.Seek(8, soCurrent); { italicAngle, underlinePosition/Thickness }
      FixedPitch := WlReadU32(Stream);
      Result := FixedPitch <> 0;
    except
      Result := False;
    end;
  finally
    Stream.Free;
  end;
end;

{ Read the font's own bold/italic flags.  OS/2.fsSelection is authoritative
  for modern fonts; head.macStyle covers older/Apple-oriented faces.  A
  filename fallback catches faces whose style tables omit the flag.  These
  flags decide whether synthetic emboldening/oblique drawing is needed. }
procedure WlTtfStyleFlags(const APath: string; out ABold, AItalic: Boolean);
var
  Stream: TFileStream;
  Off: Int64;
  Bits: Word;
  LowName: string;
begin
  ABold := False;
  AItalic := False;
  Stream := nil;
  try
    try
      Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
      Off := WlTtfFindTable(Stream, 'OS/2');
      if Off <> 0 then
      begin
        Stream.Position := Off + 62; { fsSelection }
        Bits := WlReadU16(Stream);
        if (Bits and $0020) <> 0 then ABold := True;  { BOLD }
        if (Bits and $0001) <> 0 then AItalic := True; { ITALIC }
      end;
      Off := WlTtfFindTable(Stream, 'head');
      if Off <> 0 then
      begin
        Stream.Position := Off + 44; { macStyle }
        Bits := WlReadU16(Stream);
        if (Bits and $0001) <> 0 then ABold := True;  { Bold }
        if (Bits and $0002) <> 0 then AItalic := True; { Italic }
      end;
    except
      { A malformed optional table must not reject the face; the filename
        heuristic below still gives a sensible answer. }
    end;
  finally
    Stream.Free;
  end;
  LowName := LowerCase(ExtractFileName(APath));
  if (Pos('bold', LowName) > 0) or (Pos('black', LowName) > 0) or
     (Pos('heavy', LowName) > 0) then
    ABold := True;
  if (Pos('italic', LowName) > 0) or (Pos('oblique', LowName) > 0) then
    AItalic := True;
end;

{ ---------------------------------------------------------------------------
  TWlFontFace
  --------------------------------------------------------------------------- }

constructor TWlFontFace.Create(const APath: string; AFaceIndex: Integer);
var
  LowName: string;
begin
  inherited Create;
  FPath := APath;
  FFaceIndex := AFaceIndex;
  FFamily := '';
  FFamilyLoaded := False;
  FProbe := nil;
  FProbeBroken := False;
  FIsBoldStyle := False;
  FIsItalicStyle := False;
  FStyleFlagsLoaded := False;
  FOnlyFormat12 := False;
  FNative := False;
  FNativeTypeface := nil;
  FNativeChar := 0;
  LowName := LowerCase(ExtractFileName(APath));
  FIsMonospace := WlTtfIsFixedPitch(APath) or
    (Pos('mono', LowName) > 0) or (Pos('courier', LowName) > 0) or
    (Pos('fixed', LowName) > 0);
end;

constructor TWlFontFace.CreateNative(AChar: LongWord; ATypeface: Pointer);
begin
  inherited Create;
  FPath := 'FontMgr:U+' + IntToHex(AChar, 4);
  FFaceIndex := 0;
  FFamily := 'OHOS FontMgr';
  FFamilyLoaded := True;
  FProbe := nil;
  FProbeBroken := False;
  FIsBoldStyle := False;
  FIsItalicStyle := False;
  FStyleFlagsLoaded := True;
  FOnlyFormat12 := False;
  FNative := True;
  FNativeTypeface := ATypeface;
  FNativeChar := AChar;
  FIsMonospace := False;
end;

destructor TWlFontFace.Destroy;
begin
  FProbe.Free;
  {$ifdef OHOS}
  if FNative and (FNativeTypeface <> nil) then
    WlOhosDestroyTypeface(FNativeTypeface);
  {$endif}
  inherited Destroy;
end;

function TWlFontFace.GetFamily: string;
begin
  if not FFamilyLoaded then
  begin
    FFamilyLoaded := True;
    FFamily := WlTtfFamilyName(FPath);
    if FFamily = '' then
      FFamily := ChangeFileExt(ExtractFileName(FPath), '');
  end;
  Result := FFamily;
end;

procedure TWlFontFace.EnsureStyleFlags;
begin
  if FStyleFlagsLoaded then Exit;
  FStyleFlagsLoaded := True;
  if FNative then Exit;
  WlTtfStyleFlags(FPath, FIsBoldStyle, FIsItalicStyle);
end;

function TWlFontFace.GetIsBoldStyle: Boolean;
begin
  EnsureStyleFlags;
  Result := FIsBoldStyle;
end;

function TWlFontFace.GetIsItalicStyle: Boolean;
begin
  EnsureStyleFlags;
  Result := FIsItalicStyle;
end;

function TWlFontFace.HasBmpGlyph(ACodepoint: Word): Boolean;
begin
  Result := HasGlyph(ACodepoint);
end;

function TWlFontFace.HasGlyph(ACodepoint: LongWord): Boolean;
begin
  if FNative then Exit(ACodepoint = FNativeChar);
  if ACodepoint > $FFFF then Exit(False);
  if FCoverage[ACodepoint] = 0 then
  begin
    if FProbeBroken then
      FCoverage[ACodepoint] := 2
    else
    begin
      try
        if FProbe = nil then
        begin
          FProbe := TFreeTypeFont.Create;
          FProbe.Name := FPath;
          FProbe.DPI := 96;
          FProbe.SizeInPoints := 12;
          FProbe.Hinted := False;
          FProbe.ClearType := False;
          FProbe.Quality := grqHighQuality;
        end;
        if FProbe.CharIndex[ACodepoint] <> 0 then
          FCoverage[ACodepoint] := 1
        else
          FCoverage[ACodepoint] := 2;
      except
        FProbeBroken := True;
        FCoverage[ACodepoint] := 2;
      end;
    end;
  end;
  Result := FCoverage[ACodepoint] = 1;
end;

{ ---------------------------------------------------------------------------
  TWlFontChain
  --------------------------------------------------------------------------- }

constructor TWlFontChain.Create(ABase: TWlFontFace; const AStyle: TWlFontStyle);
begin
  inherited Create;
  FBase := ABase;
  FStyle := AStyle;
  FFallbacks := TList.Create;
  FLatinFace := nil;
  FPreferLatinForAscii := True;
  FPreferMonoFallback := True;
  FBaseIsCjk := (ABase <> nil) and
    (ABase.HasGlyph($4E00) or ABase.HasGlyph($3042) or
     ABase.HasGlyph($AC00) or ABase.HasGlyph($FF21));
end;

destructor TWlFontChain.Destroy;
begin
  FFallbacks.Free;
  inherited Destroy;
end;

procedure TWlFontChain.AddFallback(AFace: TWlFontFace);
begin
  if (AFace = nil) or (AFace = FBase) then Exit;
  if FFallbacks.IndexOf(AFace) < 0 then
    FFallbacks.Add(AFace);
end;

procedure TWlFontChain.Configure(APreferLatinForAscii,
  APreferMonoFallback: Boolean; ALatinFace: TWlFontFace);
begin
  FPreferLatinForAscii := APreferLatinForAscii;
  FPreferMonoFallback := APreferMonoFallback;
  FLatinFace := ALatinFace;
end;

function TWlFontChain.FaceRank(AFace: TWlFontFace): Integer;
begin
  if (AFace <> nil) and AFace.IsMonospace then
    Result := 0
  else
    Result := 1;
end;

procedure TWlFontChain.SortFallbacksForPitch;
var
  I, J: Integer;
  Item: TWlFontFace;
begin
  if not FPreferMonoFallback then Exit;
  if not ((FStyle.Pitch = wfpFixed) or ((FBase <> nil) and FBase.IsMonospace)) then
    Exit;
  { Stable insertion sort: monospaced faces first, proportional faces last. }
  for I := 1 to FFallbacks.Count - 1 do
  begin
    Item := TWlFontFace(FFallbacks[I]);
    J := I - 1;
    while (J >= 0) and
      (FaceRank(TWlFontFace(FFallbacks[J])) > FaceRank(Item)) do
    begin
      FFallbacks[J + 1] := FFallbacks[J];
      Dec(J);
    end;
    FFallbacks[J + 1] := Item;
  end;
end;

function TWlFontChain.Resolve(ACodepoint: LongWord): TWlFontFace;
var
  I: Integer;
begin
  if ACodepoint <= $FFFF then
  begin
    if FBmpFace[ACodepoint] <> nil then Exit(FBmpFace[ACodepoint]);

    if (ACodepoint >= $AC00) and (ACodepoint <= $D7AF) then
    begin
      { Hangul is normally only available through the system TTC/FontMgr;
        EasyLazFreeType cannot open that collection. }
      Result := WlFonts.ResolveNativeFace(ACodepoint, FStyle);
      if Result <> nil then
      begin
        FBmpFace[ACodepoint] := Result;
        Exit;
      end;
    end;

    if ACodepoint < $20 then
      Result := FBase
    else if FPreferLatinForAscii and (ACodepoint < $80) and FBaseIsCjk and
      (FLatinFace <> nil) and FLatinFace.HasGlyph(ACodepoint) then
      Result := FLatinFace
    else if (FBase <> nil) and FBase.HasGlyph(ACodepoint) then
      Result := FBase
    else
    begin
      Result := nil;
      for I := 0 to FFallbacks.Count - 1 do
        if TWlFontFace(FFallbacks[I]).HasGlyph(ACodepoint) then
        begin
          Result := TWlFontFace(FFallbacks[I]);
          Break;
        end;
      if Result = nil then
        Result := WlFonts.ResolveNativeFace(ACodepoint, FStyle);
    end;

    if Result = nil then Result := FBase;
    FBmpFace[ACodepoint] := Result;
    Exit;
  end;

  { EasyLazFreeType cannot probe astral cmap subtables.  FontMgr can. }
  Result := WlFonts.ResolveNativeFace(ACodepoint, FStyle);
  if Result = nil then Result := FBase;
end;

{ ---------------------------------------------------------------------------
  TWlFontManager
  --------------------------------------------------------------------------- }

constructor TWlFontManager.Create;
begin
  inherited Create;
  FConfigLoaded := False;
  FEnabled := True;
  FPreferLatinForAscii := True;
  FPreferMonoFallback := True;
  FLazySystemFonts := True;
  FScanSystem := True;
  FDebug := False;
  FHinting := True;
  FConfigRevision := 0;
  FExtraDirs := TStringList.Create;
  FAliases := TStringList.Create;
  FAliases.CaseSensitive := False;
  FFallbackMap := TStringList.Create;
  FFallbackMap.CaseSensitive := False;
  FAliasPaths := TStringList.Create;
  FAliasPaths.CaseSensitive := False;
  FSystemPaths := TStringList.Create;
  FFaces := TStringList.Create;
  FChains := TStringList.Create;
  FFonts := TStringList.Create;
  FNativeFaces := TStringList.Create;
  FBaseFamilyMap := TStringList.Create;
  FBaseFamilyMap.CaseSensitive := False;
  FFamilyNames := TStringList.Create;
  FFamilyNames.CaseSensitive := False;
  FFamilyNames.UseLocale := False;
  FFamilyNames.Sorted := True;
  FFamilyNames.Duplicates := dupIgnore;
  FFamilyNamesLoaded := False;
  InvalidateFindCache;
end;

destructor TWlFontManager.Destroy;
var
  I: Integer;
begin
  for I := 0 to FChains.Count - 1 do
    FChains.Objects[I].Free;
  for I := 0 to FFonts.Count - 1 do
    FFonts.Objects[I].Free;
  for I := 0 to FNativeFaces.Count - 1 do
    FNativeFaces.Objects[I].Free;
  for I := 0 to FFaces.Count - 1 do
    FFaces.Objects[I].Free;
  FChains.Free;
  FFonts.Free;
  FNativeFaces.Free;
  FFaces.Free;
  FBaseFamilyMap.Free;
  FFamilyNames.Free;
  FSystemPaths.Free;
  FAliasPaths.Free;
  FFallbackMap.Free;
  FAliases.Free;
  FExtraDirs.Free;
  inherited Destroy;
end;

procedure TWlFontManager.InvalidateFindCache;
begin
  FCachedCjk := '';
  FCachedLatin := '';
  FCachedMono := '';
  FCachedCjkValid := False;
  FCachedLatinValid := False;
  FCachedMonoValid := False;
  if FFamilyNames <> nil then
    FFamilyNames.Clear;
  FFamilyNamesLoaded := False;
end;

procedure TWlFontManager.ResetConfig;
begin
  FEnabled := True;
  FPreferLatinForAscii := True;
  FPreferMonoFallback := True;
  FLazySystemFonts := True;
  FScanSystem := True;
  FDebug := False;
  FConfigPath := '';
  FHomeDir := GetEnvironmentVariable('HOME');
  FAppDir := '';
  FExtraDirs.Clear;
  FAliases.Clear;
  FFallbackMap.Clear;
  FAliasPaths.Clear;
  InvalidateFindCache;
end;

procedure TWlFontManager.Log(const S: string);
begin
  if FDebug then
    DebugLn('[WLFONT] ' + S);
end;

function TWlFontManager.GetEnabled: Boolean;
begin
  LoadConfig;
  Result := FEnabled and WlFontFallbackEnabled;
end;

function TWlFontManager.GetDebug: Boolean;
begin
  LoadConfig;
  Result := FDebug;
end;

function TWlFontManager.GetHinting: Boolean;
begin
  Result := FHinting;
end;

function TWlFontManager.GetNativeText: Boolean;
begin
  Result := GetEnabled and FLazySystemFonts;
end;

function TWlFontManager.DefaultFallbackSpec: string;
begin
  { D2: a fresh OHOS install defaults to a CJK base; ASCII is routed to a
    Latin or monospaced face by TWlFontChain. }
  Result := 'cjk, latin, mono, symbols';
end;

function WlIsBuiltinMonoFamily(const AKey: string): Boolean;
begin
  Result := (AKey = 'monospace') or (AKey = 'ui-monospace') or
    (AKey = 'consolas') or (AKey = 'courier new') or (AKey = 'courier') or
    (AKey = 'dejavu sans mono') or (AKey = 'liberation mono') or
    (AKey = 'sf mono') or (AKey = 'menlo') or (AKey = 'monaco') or
    (AKey = 'cascadia mono') or (AKey = 'cascadia code') or
    (AKey = 'lucida console') or (AKey = 'lucida sans typewriter');
end;

function WlIsBuiltinSerifFamily(const AKey: string): Boolean;
begin
  Result := (AKey = 'serif') or (AKey = 'ui-serif') or
    (AKey = 'times new roman') or (AKey = 'times') or
    (AKey = 'georgia') or (AKey = 'cambria') or (AKey = 'garamond') or
    (AKey = 'palatino') or (AKey = 'book antiqua') or
    (AKey = 'noto serif') or (AKey = 'dejavu serif') or
    (AKey = 'liberation serif');
end;

function WlIsBuiltinSymbolFamily(const AKey: string): Boolean;
begin
  Result := (AKey = 'segoe ui symbol') or (AKey = 'seguisym') or
    (AKey = 'segoe mdl2 assets') or (AKey = 'segoe mdl2 assets regular') or
    (AKey = 'symbola') or (AKey = 'noto sans symbols') or
    (AKey = 'noto sans symbols2') or (AKey = 'wingdings') or
    (AKey = 'webdings');
end;

function WlIsBuiltinEmojiFamily(const AKey: string): Boolean;
begin
  Result := (AKey = 'emoji') or (AKey = 'noto color emoji') or
    (AKey = 'apple color emoji') or (AKey = 'segoe ui emoji');
end;

function WlIsBuiltinUiFamily(const AKey: string): Boolean;
begin
  Result := (AKey = 'system-ui') or (AKey = 'ui-sans-serif') or
    (AKey = 'sans') or (AKey = 'sans-serif') or
    (AKey = 'segoe ui') or (AKey = 'segoe ui text') or
    (AKey = 'segoe ui variable') or
    (AKey = 'microsoft yahei') or (AKey = 'microsoft yahei ui') or
    (AKey = 'pingfang sc') or (AKey = 'sf pro text') or
    (AKey = 'sf pro display') or (AKey = 'roboto') or
    (AKey = 'helvetica') or (AKey = 'helvetica neue') or
    (AKey = 'arial') or (AKey = 'calibri') or (AKey = 'tahoma') or
    (AKey = 'verdana') or (AKey = 'ubuntu') or (AKey = 'cantarell') or
    (AKey = 'noto sans');
end;

function TWlFontManager.FamilyFallbackSpec(const AFamily: string): string;
var
  Key: string;
begin
  Key := LowerCase(Trim(AFamily));
  if Key = '' then Key := 'default';
  Result := FFallbackMap.Values[Key];
  if (Result = '') and (Key = 'default') then
    Result := FFallbackMap.Values['*'];
  if Result = '' then
  begin
    if WlIsBuiltinMonoFamily(Key) then
      Result := 'mono, cjk, latin, symbols'
    else if WlIsBuiltinSerifFamily(Key) then
      Result := 'serif, cjk, latin, symbols'
    else if WlIsBuiltinSymbolFamily(Key) then
      Result := 'symbols, emoji, cjk, latin'
    else if WlIsBuiltinEmojiFamily(Key) then
      Result := 'emoji, symbols, cjk, latin'
    else if WlIsBuiltinUiFamily(Key) then
      Result := DefaultFallbackSpec
    else
      Result := DefaultFallbackSpec;
  end;
end;

function TWlFontManager.ResolveFilePath(const AValue: string): string;
var
  V, Candidate, LclDir: string;
  I: Integer;
begin
  Result := '';
  V := Trim(AValue);
  if V = '' then Exit;
  if Pos('family:', LowerCase(V)) = 1 then
  begin
    Delete(V, 1, 7);
    Exit(FindFamily(Trim(V)));
  end;
  if Pos('file:', LowerCase(V)) = 1 then
    Delete(V, 1, 5);
  if Pos('#', V) > 0 then
    V := Copy(V, 1, Pos('#', V) - 1);
  if V = '' then Exit;
  if LowerCase(ExtractFileExt(V)) = '.ttc' then Exit; { M1 limitation }

  if FileExists(V) then Exit(V);
  if ExtractFileExt(V) = '' then
  begin
    if FileExists(V + '.ttf') then Exit(V + '.ttf');
  end;

  if FAppDir <> '' then
  begin
    Candidate := IncludeTrailingPathDelimiter(FAppDir) + V;
    if FileExists(Candidate) then Exit(Candidate);
    if (ExtractFileExt(Candidate) = '') and FileExists(Candidate + '.ttf') then
      Exit(Candidate + '.ttf');
  end;

  LclDir := GetEnvironmentVariable('LCL_WAYLAND_FONT_DIR');
  if LclDir <> '' then
  begin
    Candidate := IncludeTrailingPathDelimiter(LclDir) + V;
    if FileExists(Candidate) then Exit(Candidate);
    if (ExtractFileExt(Candidate) = '') and FileExists(Candidate + '.ttf') then
      Exit(Candidate + '.ttf');
  end;

  for I := 0 to FExtraDirs.Count - 1 do
  begin
    Candidate := IncludeTrailingPathDelimiter(FExtraDirs[I]) + V;
    if FileExists(Candidate) then Exit(Candidate);
    if (ExtractFileExt(Candidate) = '') and FileExists(Candidate + '.ttf') then
      Exit(Candidate + '.ttf');
  end;
end;

procedure TWlFontManager.LoadConfig;
var
  Lines: TStringList;
  I, P: Integer;
  Line, Section, Key, Value, Home: string;
  DirValue: string;
begin
  if FConfigLoaded then Exit;
  FConfigLoaded := True;
  ResetConfig;

  FConfigPath := GetEnvironmentVariable('LCL_WL_FONT_CONFIG');
  Home := FHomeDir;
  if FConfigPath = '' then
  begin
    if Home <> '' then
      FConfigPath := IncludeTrailingPathDelimiter(Home) + 'lcl_wayland.ini';
    if not FileExists(FConfigPath) then 
      FConfigPath := 'lcl_wayland.ini';
  end;

  if (FConfigPath = '') or (not FileExists(FConfigPath)) then
  begin
    if GetEnvironmentVariable('LCL_WL_FONT_FALLBACK') = '0' then
      FEnabled := False;
    Exit;
  end;

  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(FConfigPath);
    except
      Exit;
    end;

    Section := '';
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);
      if Line = '' then Continue;
      if (Line[1] = ';') or (Line[1] = '#') then Continue;
      if (Line[1] = '[') and (Line[Length(Line)] = ']') then
      begin
        Section := LowerCase(Trim(Copy(Line, 2, Length(Line) - 2)));
        Continue;
      end;
      P := Pos('=', Line);
      if P <= 0 then Continue;
      Key := LowerCase(Trim(Copy(Line, 1, P - 1)));
      Value := Trim(Copy(Line, P + 1, MaxInt));
      if Section = 'fonts' then
      begin
        if Key = 'enable' then
          FEnabled := not ((Value = '0') or (LowerCase(Value) = 'false') or
            (LowerCase(Value) = 'no') or (LowerCase(Value) = 'off'))
        else if Key = 'prefer_latin_face_for_ascii' then
          FPreferLatinForAscii := not ((Value = '0') or (LowerCase(Value) = 'false'))
        else if Key = 'prefer_mono_fallback' then
          FPreferMonoFallback := not ((Value = '0') or (LowerCase(Value) = 'false'))
        else if Key = 'lazy_system_fonts' then
          FLazySystemFonts := (Value = '1') or (LowerCase(Value) = 'true')
        else if Key = 'scan_system' then
          FScanSystem := not ((Value = '0') or (LowerCase(Value) = 'false'))
        else if Key = 'dir' then
          DirValue := Value
        else if Key = 'extra_dirs' then
        begin
          FExtraDirs.Clear;
          { split by comma or semicolon }
          while Value <> '' do
          begin
            P := Pos(',', Value);
            if P = 0 then P := Pos(';', Value);
            if P = 0 then
            begin
              DirValue := Trim(Value);
              Value := '';
            end
            else
            begin
              DirValue := Trim(Copy(Value, 1, P - 1));
              Value := Copy(Value, P + 1, MaxInt);
            end;
            if DirValue <> '' then
            begin
              if not (DirValue[1] in ['/', '\']) and (Home <> '') then
                DirValue := IncludeTrailingPathDelimiter(Home) + DirValue;
              FExtraDirs.Add(ExpandFileName(DirValue));
            end;
          end;
        end
        else if Key = 'debug' then
          FDebug := (Value = '1') or (LowerCase(Value) = 'true');
      end
      else if Section = 'fonts.files' then
        FAliases.Values[Key] := Value
      else if Section = 'fonts.fallback' then
        FFallbackMap.Values[Key] := Value;

      if Key = 'dir' then
      begin
        if DirValue = '' then DirValue := 'fonts';
        if not (DirValue[1] in ['/', '\']) and (Home <> '') then
          DirValue := IncludeTrailingPathDelimiter(Home) + DirValue;
        FAppDir := ExpandFileName(DirValue);
      end;
    end;
  finally
    Lines.Free;
  end;

  if FAppDir = '' then
  begin
    if Home <> '' then
      FAppDir := IncludeTrailingPathDelimiter(Home) + 'fonts'
    else
      FAppDir := '';
  end;

  if GetEnvironmentVariable('LCL_WL_FONT_FALLBACK') = '0' then
    FEnabled := False;
  if GetEnvironmentVariable('LCL_WL_FONT_SCAN_SYSTEM') = '0' then
    FScanSystem := False;
  if GetEnvironmentVariable('LCL_WL_FONT_DEBUG') = '1' then
    FDebug := True;
  Log('config=' + FConfigPath + ' enable=' + BoolToStr(FEnabled, True) +
    ' latin=' + BoolToStr(FPreferLatinForAscii, True) +
    ' mono=' + BoolToStr(FPreferMonoFallback, True) +
    ' appdir=' + FAppDir);
end;

procedure TWlFontManager.AddFontPath(const APath: string);
begin
  if (APath = '') or (not FileExists(APath)) then Exit;
  if LowerCase(ExtractFileExt(APath)) <> '.ttf' then Exit;
  if FSystemPaths.IndexOf(APath) >= 0 then Exit;
  if not WlTtfHasOutlineTables(APath) then
  begin
    Log('skip unsupported font: ' + APath);
    Exit;
  end;
  FSystemPaths.Add(APath);
end;

procedure TWlFontManager.ScanDir(const ADir: string; ADepth: Integer);
var
  SR: TSearchRec;
  Base: string;
begin
  if (ADir = '') or (not DirectoryExists(ADir)) then Exit;
  Base := IncludeTrailingPathDelimiter(ADir);
  if FindFirst(Base + '*.ttf', faAnyFile, SR) = 0 then
  begin
    try
      repeat
        if (SR.Attr and faDirectory) = 0 then
          AddFontPath(Base + SR.Name);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
  if ADepth <= 0 then Exit;
  if FindFirst(Base + '*', faDirectory, SR) = 0 then
  begin
    try
      repeat
        if ((SR.Attr and faDirectory) <> 0) and (SR.Name <> '') and
          (SR.Name <> '.') and (SR.Name <> '..') then
          ScanDir(Base + SR.Name, ADepth - 1);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
end;

procedure TWlFontManager.AddScanDir(const ADir: string);
begin
  if (ADir <> '') and DirectoryExists(ADir) then
    ScanDir(ADir, 1);
end;

procedure TWlFontManager.EnsureDiscovered;
var
  LclDir: string;
  I: Integer;
begin
  LoadConfig;
  if FDiscovered then Exit;
  FDiscovered := True;

  LclDir := GetEnvironmentVariable('LCL_WAYLAND_FONT_DIR');
  AddScanDir(LclDir);
  AddScanDir(FAppDir);
  if FHomeDir <> '' then
  begin
    AddScanDir(IncludeTrailingPathDelimiter(FHomeDir) + 'fonts');
    AddScanDir(IncludeTrailingPathDelimiter(FHomeDir) + '.fonts');
  end;
  for I := 0 to FExtraDirs.Count - 1 do
    AddScanDir(FExtraDirs[I]);

  if FScanSystem then
  begin
    {$ifdef OHOS}
    AddScanDir('/system/fonts');
    {$else}
    AddScanDir('/usr/share/fonts');
    AddScanDir('/usr/share/fonts/truetype');
    AddScanDir('/usr/local/share/fonts');
    AddScanDir('/usr/share/fonts/TTF');
    {$endif}
  end;
  Log('scan fonts=' + IntToStr(FSystemPaths.Count));
end;

function TWlFontManager.GetFace(const APath: string): TWlFontFace;
var
  Idx: Integer;
begin
  Result := nil;
  if (APath = '') or (not FileExists(APath)) then Exit;
  Idx := FFaces.IndexOf(APath);
  if Idx >= 0 then Exit(TWlFontFace(FFaces.Objects[Idx]));
  Result := TWlFontFace.Create(APath);
  FFaces.AddObject(APath, Result);
end;

procedure TWlFontManager.GetFamilies(AList: TStrings);
var
  I: Integer;
  Face: TWlFontFace;
  Family: string;
begin
  if AList = nil then Exit;
  if not FFamilyNamesLoaded then
  begin
    EnsureDiscovered;
    FFamilyNames.Clear;
    for I := 0 to FSystemPaths.Count - 1 do
    begin
      Face := GetFace(FSystemPaths[I]);
      if Face = nil then Continue;
      Family := Face.Family;
      if Family = '' then Continue;
      { TLogFont.lfFaceName is LF_FACESIZE bytes including the terminator
        and Screen.Fonts copies it through an AnsiChar LOGFONT.  Skip names
        that would be silently truncated there. }
      if Length(Family) > LF_FACESIZE - 1 then
      begin
        Log('skip overlong family name: ' + Family);
        Continue;
      end;
      FFamilyNames.Add(Family);
    end;
    FFamilyNamesLoaded := True;
    Log('families=' + IntToStr(FFamilyNames.Count));
  end;
  AList.BeginUpdate;
  try
    AList.Clear;
    for I := 0 to FFamilyNames.Count - 1 do
      AList.Add(FFamilyNames[I]);
  finally
    AList.EndUpdate;
  end;
end;

function TWlFontManager.RegisterFontPath(const APath: string): string;
var
  FullPath: string;
  Face: TWlFontFace;
  Added: Boolean;
begin
  Result := '';
  if not GetEnabled then Exit;
  if Trim(APath) = '' then Exit;
  FullPath := ExpandFileName(APath);
  if (FullPath = '') or (not FileExists(FullPath)) then Exit;
  if LowerCase(ExtractFileExt(FullPath)) <> '.ttf' then
  begin
    Log('register skipped non-ttf: ' + FullPath);
    Exit;
  end;

  EnsureDiscovered;
  Added := FSystemPaths.IndexOf(FullPath) < 0;
  AddFontPath(FullPath);
  if FSystemPaths.IndexOf(FullPath) < 0 then Exit;

  Face := GetFace(FullPath);
  if Face = nil then Exit;
  Result := Face.Family;
  if Result = '' then
    Result := ChangeFileExt(ExtractFileName(FullPath), '');

  if Added then
  begin
    FAliasPaths.Clear;
    InvalidateFindCache;
    Log('register font=' + FullPath + ' family=' + Result);
  end;
end;

function TWlFontManager.FindByCodepoint(ACodepoint: LongWord): string;
var
  I: Integer;
  Face: TWlFontFace;
begin
  EnsureDiscovered;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Face := GetFace(FSystemPaths[I]);
    if (Face <> nil) and Face.HasGlyph(ACodepoint) then
      Exit(Face.Path);
  end;
  Result := '';
end;

function TWlFontManager.FindCjk: string;
var
  I: Integer;
  Face: TWlFontFace;
  Name: string;
begin
  if FCachedCjkValid then Exit(FCachedCjk);
  EnsureDiscovered;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Name := LowerCase(ExtractFileName(FSystemPaths[I]));
    if (Pos('harmonyos_sans_sc', Name) > 0) or
       (Pos('cjk', Name) > 0) or
       (Pos('sourcehan', Name) > 0) or
       (Pos('noto sans sc', Name) > 0) or
       (Pos('notosanssc', Name) > 0) or
       (Pos('droidsansfallback', Name) > 0) or
       (Pos('msyh', Name) > 0) or
       (Pos('simsun', Name) > 0) then
    begin
      Face := GetFace(FSystemPaths[I]);
      if (Face <> nil) and Face.HasGlyph($4E00) then
      begin
        FCachedCjk := Face.Path;
        FCachedCjkValid := True;
        Exit(FCachedCjk);
      end;
    end;
  end;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Face := GetFace(FSystemPaths[I]);
    if (Face <> nil) and Face.HasGlyph($4E00) then
    begin
      FCachedCjk := Face.Path;
      FCachedCjkValid := True;
      Log('cjk=' + FCachedCjk);
      Exit(FCachedCjk);
    end;
  end;
  FCachedCjk := '';
  FCachedCjkValid := True;
  Result := '';
end;

function TWlFontManager.FindLatin: string;
var
  I: Integer;
  Face: TWlFontFace;
  Name: string;
begin
  if FCachedLatinValid then Exit(FCachedLatin);
  EnsureDiscovered;
  { Prefer a face that has ASCII but not CJK: a CJK face's Latin glyphs are
    full-width and look wrong next to normal UI text. }
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Name := LowerCase(ExtractFileName(FSystemPaths[I]));
    if (Pos('harmonyos_sans.ttf', Name) > 0) or
       (Pos('dejavusans.ttf', Name) > 0) or
       (Pos('liberationsans-regular', Name) > 0) or
       (Pos('notosans-regular', Name) > 0) or
       (Pos('roboto-regular', Name) > 0) or
       (Pos('arial', Name) > 0) then
    begin
      Face := GetFace(FSystemPaths[I]);
      if (Face <> nil) and Face.HasGlyph(Ord('A')) and
        (not Face.HasGlyph($4E00)) then
      begin
        FCachedLatin := Face.Path;
        FCachedLatinValid := True;
        Log('latin=' + FCachedLatin);
        Exit(FCachedLatin);
      end;
    end;
  end;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Face := GetFace(FSystemPaths[I]);
    if (Face <> nil) and Face.HasGlyph(Ord('A')) then
    begin
      FCachedLatin := Face.Path;
      FCachedLatinValid := True;
      Exit(FCachedLatin);
    end;
  end;
  FCachedLatin := '';
  FCachedLatinValid := True;
  Result := '';
end;

function TWlFontManager.FindMono: string;
var
  I: Integer;
  Face: TWlFontFace;
  Name: string;
begin
  if FCachedMonoValid then Exit(FCachedMono);
  EnsureDiscovered;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Name := LowerCase(ExtractFileName(FSystemPaths[I]));
    if (Pos('mono', Name) > 0) or (Pos('courier', Name) > 0) then
    begin
      Face := GetFace(FSystemPaths[I]);
      if (Face <> nil) and Face.IsMonospace and Face.HasGlyph(Ord('A')) then
      begin
        FCachedMono := Face.Path;
        FCachedMonoValid := True;
        Log('mono=' + FCachedMono);
        Exit(FCachedMono);
      end;
    end;
  end;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Face := GetFace(FSystemPaths[I]);
    if (Face <> nil) and Face.IsMonospace and Face.HasGlyph(Ord('A')) then
    begin
      FCachedMono := Face.Path;
      FCachedMonoValid := True;
      Exit(FCachedMono);
    end;
  end;
  FCachedMono := '';
  FCachedMonoValid := True;
  Result := '';
end;

function TWlFontManager.FirstSystemPath: string;
begin
  EnsureDiscovered;
  if FSystemPaths.Count > 0 then Result := FSystemPaths[0] else Result := '';
end;

function TWlFontManager.ResolveNativeFace(ACodepoint: LongWord;
  const AStyle: TWlFontStyle): TWlFontFace;
{$ifdef OHOS}
var
  Key: string;
  Idx: Integer;
  Typeface: Pointer;
{$endif}
begin
  Result := nil;
  {$ifdef OHOS}
  if (not GetEnabled) or (not FLazySystemFonts) then Exit;
  Key := 'FontMgr|' + IntToHex(ACodepoint, 6) + '|' +
    IntToStr(Ord(AStyle.Bold)) + IntToStr(Ord(AStyle.Italic));
  Idx := FNativeFaces.IndexOf(Key);
  if Idx >= 0 then Exit(TWlFontFace(FNativeFaces.Objects[Idx]));
  Typeface := WlOhosMatchTypeface(ACodepoint, AStyle.Bold, AStyle.Italic);
  if Typeface = nil then Exit;
  Result := TWlFontFace.CreateNative(ACodepoint, Typeface);
  FNativeFaces.AddObject(Key, Result);
  Log('fontmgr cp=U+' + IntToHex(ACodepoint, 4));
  {$endif}
end;

function TWlFontManager.ResolveStylePath(const APath, AAlias: string;
  const AStyle: TWlFontStyle): string;
var
  Value, Dir, BaseName, Ext, Candidate: string;

  function TryFile(const AFileName: string): string;
  begin
    if (AFileName <> '') and FileExists(AFileName) then
      Result := AFileName
    else
      Result := '';
  end;

  function AliasVariant(const ASuffix: string): string;
  var
    V, P: string;
  begin
    Result := '';
    if AAlias = '' then Exit;
    V := FAliases.Values[LowerCase(AAlias + ASuffix)];
    if V = '' then Exit;
    P := ResolveFilePath(V);
    if P = '' then
      P := FindFamily(V);
    Result := P;
  end;

  function TrySuffixes(const ASuffixes: array of string): string;
  var
    I: Integer;
  begin
    Result := '';
    for I := Low(ASuffixes) to High(ASuffixes) do
    begin
      Result := TryFile(IncludeTrailingPathDelimiter(Dir) + BaseName +
        ASuffixes[I] + Ext);
      if Result <> '' then Exit;
    end;
  end;

begin
  Result := APath;
  if (APath = '') or ((not AStyle.Bold) and (not AStyle.Italic)) then Exit;

  { Explicit [fonts.files] style aliases win: cjk_bold, mono_italic, ... }
  if AStyle.Bold and AStyle.Italic then
  begin
    Value := AliasVariant('_bold_italic');
    if Value = '' then Value := AliasVariant('_italic');
    if Value = '' then Value := AliasVariant('_bold');
  end
  else if AStyle.Bold then
    Value := AliasVariant('_bold')
  else
    Value := AliasVariant('_italic');
  if Value <> '' then Exit(Value);

  { Filename variants used by Noto/DejaVu/HarmonyOS packages. }
  Dir := ExtractFileDir(APath);
  Ext := ExtractFileExt(APath);
  BaseName := ChangeFileExt(ExtractFileName(APath), '');
  BaseName := StringReplace(BaseName, '-Regular', '', [rfReplaceAll, rfIgnoreCase]);
  BaseName := StringReplace(BaseName, '_Regular', '', [rfReplaceAll, rfIgnoreCase]);

  if AStyle.Bold and AStyle.Italic then
  begin
    { Prefer a real BoldItalic face.  If only one variant exists, take it
      and let the renderer synthesize the missing axis (italic first: real
      slant plus synthetic weight generally looks better than the reverse). }
    Value := TrySuffixes(['-BoldItalic', '_BoldItalic', '-BoldOblique',
      '_BoldOblique', 'BoldItalic', 'BoldOblique']);
    if Value <> '' then Exit(Value);
    Value := TrySuffixes(['-Italic', '_Italic', '-Oblique', '_Oblique',
      'Italic', 'Oblique']);
    if Value <> '' then Exit(Value);
    Value := TrySuffixes(['-Bold', '_Bold', 'Bold']);
    if Value <> '' then Exit(Value);
  end
  else if AStyle.Bold then
  begin
    Value := TrySuffixes(['-Bold', '_Bold', 'Bold']);
    if Value <> '' then Exit(Value);
  end
  else
  begin
    Value := TrySuffixes(['-Italic', '_Italic', '-Oblique', '_Oblique',
      'Italic', 'Oblique']);
    if Value <> '' then Exit(Value);
  end;

  { Some HarmonyOS families use _SemiBold or _Bold_Italic. }
  if AStyle.Bold then
    for Candidate in ['_SemiBold', '-SemiBold', '_Medium', '-Medium'] do
    begin
      Value := TryFile(IncludeTrailingPathDelimiter(Dir) + BaseName + Candidate + Ext);
      if Value <> '' then Exit(Value);
    end;
end;

function TWlFontManager.FindFamily(const AFamily: string): string;
var
  I: Integer;
  Face: TWlFontFace;
  Needle: string;
begin
  Result := '';
  if Trim(AFamily) = '' then Exit;
  Needle := LowerCase(Trim(AFamily));
  EnsureDiscovered;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Face := GetFace(FSystemPaths[I]);
    if (Face <> nil) and (LowerCase(Face.Family) = Needle) then
      Exit(Face.Path);
  end;
  for I := 0 to FSystemPaths.Count - 1 do
  begin
    Face := GetFace(FSystemPaths[I]);
    if (Face <> nil) and (Pos(Needle, LowerCase(Face.Family)) > 0) then
      Exit(Face.Path);
  end;
end;

function TWlFontManager.ResolveAlias(const AAlias: string;
  const AStyle: TWlFontStyle): string;
var
  AliasName, CacheKey, Value, Spec: string;
  Paths: TStringList;
  I: Integer;
  Idx: Integer;
begin
  AliasName := LowerCase(Trim(AAlias));
  if AliasName = '' then Exit('');
  CacheKey := AliasName + '|' + IntToStr(Ord(AStyle.Bold)) +
    IntToStr(Ord(AStyle.Italic)) + IntToStr(Ord(AStyle.Underline)) +
    IntToStr(Ord(AStyle.Strikeout));
  Idx := FAliasPaths.IndexOfName(CacheKey);
  if Idx >= 0 then Exit(FAliasPaths.ValueFromIndex[Idx]);

  Result := '';
  Value := FAliases.Values[AliasName];
  if Value <> '' then
  begin
    Result := ResolveFilePath(Value);
    if (Result = '') and (Pos(':', Value) = 0) then
      Result := FindFamily(Value);
  end;

  if (Result = '') and (AliasName = 'cjk') then Result := FindCjk
  else if (Result = '') and ((AliasName = 'latin') or (AliasName = 'sans') or
    (AliasName = 'sans-serif')) then Result := FindLatin
  else if (Result = '') and ((AliasName = 'mono') or (AliasName = 'monospace') or
    (AliasName = 'latin_mono')) then Result := FindMono
  else if (Result = '') and (AliasName = 'cjk_mono') then
  begin
    Result := FindMono;
    if Result = '' then Result := FindCjk;
  end
  else if (Result = '') and (AliasName = 'serif') then
  begin
    Result := FindFamily('serif');
    if Result = '' then Result := FindLatin;
  end
  else if (Result = '') and (AliasName = 'symbols') then
    Result := FindByCodepoint($2605)
  else if (Result = '') and (AliasName = 'emoji') then
    Result := FindByCodepoint($1F600);

  if Result = '' then
  begin
    Spec := FFallbackMap.Values[AliasName];
    if (Spec <> '') and (AliasName <> 'default') then
    begin
      Paths := TStringList.Create;
      try
        WlSplitFallbackList(Spec, Paths);
        for I := 0 to Paths.Count - 1 do
        begin
          Result := ResolveAlias(Paths[I], AStyle);
          if Result <> '' then Break;
        end;
      finally
        Paths.Free;
      end;
    end;
  end;

  if Result = '' then
    Result := ResolveFilePath(AAlias);
  if Result = '' then
    Result := FindFamily(AAlias);

  if Result <> '' then
    Result := ResolveStylePath(Result, AliasName, AStyle);

  FAliasPaths.Values[CacheKey] := Result;
end;

function TWlFontManager.ResolveBasePath(const AFamily: string;
  const AStyle: TWlFontStyle): string;
var
  FamilyKey, Spec, P: string;
  Paths: TStringList;
  I: Integer;
begin
  Result := '';
  if not GetEnabled then Exit('');
  EnsureDiscovered;

  if FileExists(AFamily) then
  begin
    Result := ResolveStylePath(AFamily, '', AStyle);
    FBaseFamilyMap.Values[Result] := 'default';
    Exit;
  end;

  FamilyKey := LowerCase(Trim(AFamily));
  if FamilyKey = '' then FamilyKey := 'default';

  P := ResolveFilePath(AFamily);
  if (P <> '') and (LowerCase(ExtractFileExt(P)) = '.ttf') then
  begin
    Result := ResolveStylePath(P, '', AStyle);
    FBaseFamilyMap.Values[Result] := FamilyKey;
    Exit;
  end;

  if not ((FamilyKey = 'default') or (FamilyKey = 'sans') or
    (FamilyKey = 'sans-serif') or (FamilyKey = 'monospace') or
    (FamilyKey = 'serif')) then
  begin
    P := FindFamily(AFamily);
    if P <> '' then
    begin
      Result := ResolveStylePath(P, '', AStyle);
      FBaseFamilyMap.Values[Result] := FamilyKey;
      Exit;
    end;
  end;

  Spec := FamilyFallbackSpec(FamilyKey);
  Paths := TStringList.Create;
  try
    WlSplitFallbackList(Spec, Paths);
    for I := 0 to Paths.Count - 1 do
    begin
      P := ResolveAlias(Paths[I], AStyle);
      if P <> '' then
      begin
        Result := P;
        Break;
      end;
    end;
  finally
    Paths.Free;
  end;

  if Result = '' then
  begin
    Result := FindCjk;
    if Result = '' then Result := FindLatin;
    if Result = '' then Result := FirstSystemPath;
  end;

  if Result <> '' then
  begin
    Result := ResolveStylePath(Result, '', AStyle);
    FBaseFamilyMap.Values[Result] := FamilyKey;
    Log('base family=' + FamilyKey + ' -> ' + Result);
  end
  else
    Log('base family=' + FamilyKey + ' -> (none)');
end;

function TWlFontManager.GetChain(const ABasePath: string;
  const AStyle: TWlFontStyle): TWlFontChain;
var
  Key, FamilyKey, Spec, P: string;
  Idx, I: Integer;
  BaseFace, Face, LatinFace: TWlFontFace;
  Paths: TStringList;
begin
  Result := nil;
  if not GetEnabled then Exit;
  EnsureDiscovered;
  BaseFace := GetFace(ResolveStylePath(ABasePath, '', AStyle));
  if BaseFace = nil then Exit;

  Key := LowerCase(ABasePath) + '|' + IntToStr(Ord(AStyle.Bold)) + '|' +
    IntToStr(Ord(AStyle.Italic)) + '|' + IntToStr(Ord(AStyle.Underline)) + '|' +
    IntToStr(Ord(AStyle.Strikeout)) + '|' + IntToStr(Ord(AStyle.Pitch)) + '|' +
    IntToStr(FConfigRevision);
  Idx := FChains.IndexOf(Key);
  if Idx >= 0 then Exit(TWlFontChain(FChains.Objects[Idx]));

  FamilyKey := FBaseFamilyMap.Values[ABasePath];
  if FamilyKey = '' then FamilyKey := 'default';
  Spec := FamilyFallbackSpec(FamilyKey);

  Result := TWlFontChain.Create(BaseFace, AStyle);
  try
    Paths := TStringList.Create;
    try
      WlSplitFallbackList(Spec, Paths);
      for I := 0 to Paths.Count - 1 do
      begin
        P := ResolveAlias(Paths[I], AStyle);
        if P <> '' then
        begin
          Face := GetFace(P);
          Result.AddFallback(Face);
        end;
      end;
    finally
      Paths.Free;
    end;

    { Always make the common script faces available, even when the config
      only names the base family. }
    Result.AddFallback(GetFace(FindCjk));
    Result.AddFallback(GetFace(FindLatin));
    Result.AddFallback(GetFace(FindMono));
    Result.AddFallback(GetFace(FindByCodepoint($2605)));

    { Last resort: system faces cover Arabic/Thai/Devanagari even when no
      alias was configured.  Keep the list bounded; the chain only probes
      these for characters the earlier faces miss. }
    for I := 0 to FSystemPaths.Count - 1 do
      Result.AddFallback(GetFace(FSystemPaths[I]));

    if (AStyle.Pitch = wfpFixed) or BaseFace.IsMonospace then
      LatinFace := GetFace(FindMono)
    else
      LatinFace := GetFace(FindLatin);

    Result.Configure(FPreferLatinForAscii, FPreferMonoFallback, LatinFace);
    Result.SortFallbacksForPitch;
    Log('chain base=' + ABasePath + ' pitch=' + IntToStr(Ord(AStyle.Pitch)) +
      ' fallbacks=' + IntToStr(Result.FFallbacks.Count));
    FChains.AddObject(Key, Result);
  except
    Result.Free;
    raise;
  end;
end;

function TWlFontManager.GetFont(AFace: TWlFontFace; APointSize,
  ADPI: Integer): TFreeTypeFont;
var
  Key: string;
  Idx: Integer;
  F: TFreeTypeFont;
begin
  Result := nil;
  if (AFace = nil) or (AFace.Path = '') or AFace.IsNative then Exit;
  if APointSize <= 0 then APointSize := 10;
  if ADPI <= 0 then ADPI := 96;
  Key := AFace.Path + '|' + IntToStr(APointSize) + '|' + IntToStr(ADPI);
  Idx := FFonts.IndexOf(Key);
  if Idx >= 0 then Exit(TFreeTypeFont(FFonts.Objects[Idx]));
  try
    F := TFreeTypeFont.Create;
    try
      F.Name := AFace.Path;
      F.DPI := ADPI;
      F.SizeInPoints := APointSize;
      F.Hinted := FHinting;
      F.ClearType := False;
      F.Quality := grqHighQuality;
      { Underline/strikeout are drawn by WlDrawText itself so they also
        apply to synthetic italic and native OHOS runs. }
      F.UnderlineDecoration := False;
      F.StrikeOutDecoration := False;
      { EasyLazFreeType opens the face lazily on its first glyph query.
        Force that here so an unsupported or corrupt file is rejected now
        instead of raising later from TextWidth/DrawText.  TextWidth('')
        reaches CheckInstance -> CheckFace and returns 0 for a valid face. }
      F.TextWidth('');
    except
      F.Free;
      Exit;
    end;
  except
    Exit;
  end;
  FFonts.AddObject(Key, F);
  Result := F;
end;

function WlIsCombiningMark(ACodepoint: LongWord): Boolean;
begin
  Result :=
    ((ACodepoint >= $0300) and (ACodepoint <= $036F)) or
    ((ACodepoint >= $1AB0) and (ACodepoint <= $1AFF)) or
    ((ACodepoint >= $1DC0) and (ACodepoint <= $1DFF)) or
    ((ACodepoint >= $20D0) and (ACodepoint <= $20FF)) or
    ((ACodepoint >= $FE20) and (ACodepoint <= $FE2F)) or
    ((ACodepoint >= $0E31) and (ACodepoint <= $0E3A)) or
    ((ACodepoint >= $0E47) and (ACodepoint <= $0E4E)) or
    ((ACodepoint >= $093E) and (ACodepoint <= $094D));
end;

function TWlFontManager.BuildRuns(const S: string; AChain: TWlFontChain;
  APointSize, ADPI: Integer): TWlTextRunArray;
var
  P, RunStart: PChar;
  Len, Cp: Integer;
  NewFace, PrevFace: TWlFontFace;
  RunLen: Integer;
  Font: TFreeTypeFont;

  procedure AddRun(AStart: PChar; ALen: Integer; AFace: TWlFontFace);
  var
    N: Integer;
  begin
    if (ALen <= 0) or (AFace = nil) then Exit;
    if AFace.IsNative then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N].StartByte := AStart - PChar(S);
      Result[N].LenBytes := ALen;
      Result[N].Face := AFace;
      Result[N].Font := nil;
      Exit;
    end;
    Font := GetFont(AFace, APointSize, ADPI);
    if Font = nil then
    begin
      AFace := AChain.Base;
      Font := GetFont(AFace, APointSize, ADPI);
    end;
    if Font = nil then Exit;
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N].StartByte := AStart - PChar(S);
    Result[N].LenBytes := ALen;
    Result[N].Face := AFace;
    Result[N].Font := Font;
  end;

begin
  SetLength(Result, 0);
  if (S = '') or (AChain = nil) or (AChain.Base = nil) then Exit;
  P := PChar(S);
  while P^ <> #0 do
  begin
    RunStart := P;
    PrevFace := nil;
    while P^ <> #0 do
    begin
      Cp := Integer(UTF8CodepointToUnicode(P, Len));
      if Len <= 0 then Len := 1;
      if Cp < $20 then
        NewFace := AChain.Base
      else if (PrevFace <> nil) and WlIsCombiningMark(Cp) and
        PrevFace.HasGlyph(Cp) then
        NewFace := PrevFace
      else
        NewFace := AChain.Resolve(Cp);
      if NewFace = nil then NewFace := AChain.Base;
      if (PrevFace <> nil) and (NewFace <> PrevFace) then Break;
      PrevFace := NewFace;
      Inc(P, Len);
    end;
    RunLen := P - RunStart;
    if RunLen <= 0 then Break;
    AddRun(RunStart, RunLen, PrevFace);
    if PrevFace = nil then Break;
  end;
end;

function TWlFontManager.BuildLayout(const S: string; AChain: TWlFontChain;
  APointSize, ADPI: Integer): Single;
var
  Runs: TWlTextRunArray;
  I: Integer;
  Run: string;
  W: Single;
begin
  Result := 0;
  Runs := BuildRuns(S, AChain, APointSize, ADPI);
  for I := 0 to High(Runs) do
  begin
    Run := Copy(S, Runs[I].StartByte + 1, Runs[I].LenBytes);
    if Runs[I].Face.IsNative then
    begin
      {$ifdef OHOS}
      W := WlOhosMeasureText(Runs[I].Face.NativeTypeface, Run,
        APointSize, ADPI);
      {$else}
      W := 0;
      {$endif}
    end
    else
    begin
      try
        W := Runs[I].Font.TextWidth(Run);
      except
        W := 0;
      end;
    end;
    if W <= 0 then
      W := APointSize * ADPI / 72 * 0.6;
    Result := Result + W;
  end;
end;

function TWlFontManager.TextWidth(const ABasePath: string;
  APointSize, ADPI: Integer; const S: string;
  const AStyle: TWlFontStyle): Single;
var
  Chain: TWlFontChain;
  BasePath: string;
begin
  Result := 0;
  if (S = '') or (not GetEnabled) then Exit;
  {$ifdef OHOS}
  if NativeTextEnabled and WlTextNeedsComplexLayout(S) then
  begin
    Result := WlOhosMeasureComplexText(S, APointSize, ADPI,
      AStyle.Bold, AStyle.Italic);
    if Result > 0 then Exit;
  end;
  {$endif}
  BasePath := ABasePath;
  if (BasePath = '') or (not FileExists(BasePath)) then
    BasePath := ResolveBasePath(ABasePath, AStyle);
  if BasePath = '' then Exit;
  Chain := GetChain(BasePath, AStyle);
  if Chain = nil then Exit;
  Result := BuildLayout(S, Chain, APointSize, ADPI);
end;

function TWlFontManager.TextHeight(const ABasePath: string;
  APointSize, ADPI: Integer; const S: string;
  const AStyle: TWlFontStyle): Single;
var
  Chain: TWlFontChain;
  F: TFreeTypeFont;
  BasePath: string;
  {$ifdef OHOS}
  A, D, W: Single;
  {$endif}
begin
  Result := 0;
  if not GetEnabled then Exit;
  {$ifdef OHOS}
  if NativeTextEnabled and (S <> '') and WlTextNeedsComplexLayout(S) then
    if WlOhosComplexMetrics(S, APointSize, ADPI, AStyle.Bold, AStyle.Italic,
      A, D, W) then
      Exit(A + D);
  {$endif}
  BasePath := ABasePath;
  if (BasePath = '') or (not FileExists(BasePath)) then
    BasePath := ResolveBasePath(ABasePath, AStyle);
  if BasePath = '' then Exit;
  Chain := GetChain(BasePath, AStyle);
  if Chain = nil then Exit;
  F := GetFont(Chain.Base, APointSize, ADPI);
  if F <> nil then
    Result := F.TextHeight('Wg');
  if Result <= 0 then
    Result := APointSize * ADPI / 72;
end;

function TWlFontManager.FontAscent(const ABasePath: string;
  APointSize, ADPI: Integer; const AStyle: TWlFontStyle): Single;
var
  Chain: TWlFontChain;
  F: TFreeTypeFont;
  BasePath: string;
begin
  Result := 0;
  if not GetEnabled then Exit;
  BasePath := ABasePath;
  if (BasePath = '') or (not FileExists(BasePath)) then
    BasePath := ResolveBasePath(ABasePath, AStyle);
  if BasePath = '' then Exit;
  Chain := GetChain(BasePath, AStyle);
  if Chain = nil then Exit;
  F := GetFont(Chain.Base, APointSize, ADPI);
  if F <> nil then Result := F.Ascent;
  if Result <= 0 then Result := APointSize * ADPI / 72 * 0.8;
end;

function TWlFontManager.FontDescent(const ABasePath: string;
  APointSize, ADPI: Integer; const AStyle: TWlFontStyle): Single;
var
  Chain: TWlFontChain;
  F: TFreeTypeFont;
  BasePath: string;
begin
  Result := 0;
  if not GetEnabled then Exit;
  BasePath := ABasePath;
  if (BasePath = '') or (not FileExists(BasePath)) then
    BasePath := ResolveBasePath(ABasePath, AStyle);
  if BasePath = '' then Exit;
  Chain := GetChain(BasePath, AStyle);
  if Chain = nil then Exit;
  F := GetFont(Chain.Base, APointSize, ADPI);
  if F <> nil then Result := F.Descent;
  if Result < 0 then Result := 0;
end;

function TWlFontManager.IsCjkFirst(const APath: string): Boolean;
var
  Face: TWlFontFace;
begin
  Face := GetFace(APath);
  Result := (Face <> nil) and
    (Face.HasGlyph($4E00) or Face.HasGlyph($3042) or
     Face.HasGlyph($AC00) or Face.HasGlyph($FF21));
end;

procedure TWlFontManager.ReloadConfig;
var
  I: Integer;
begin
  for I := 0 to FChains.Count - 1 do
    FChains.Objects[I].Free;
  FChains.Clear;
  for I := 0 to FFonts.Count - 1 do
    FFonts.Objects[I].Free;
  FFonts.Clear;
  for I := 0 to FNativeFaces.Count - 1 do
    FNativeFaces.Objects[I].Free;
  FNativeFaces.Clear;
  for I := 0 to FFaces.Count - 1 do
    FFaces.Objects[I].Free;
  FFaces.Clear;
  FSystemPaths.Clear;
  FBaseFamilyMap.Clear;
  FDiscovered := False;
  FConfigLoaded := False;
  Inc(FConfigRevision);
  InvalidateFindCache;
  LoadConfig;
end;

{ ---------------------------------------------------------------------------
  Public helpers
  --------------------------------------------------------------------------- }

function WlFonts: TWlFontManager;
begin
  if FWlFonts = nil then
    FWlFonts := TWlFontManager.Create;
  Result := FWlFonts;
end;

function WlFontFallbackActive: Boolean;
begin
  Result := WlFonts.Enabled;
end;

function WlDefaultFontFamily: string;
var
  Style: TWlFontStyle;
  BasePath, Family: string;
  Face: TWlFontFace;
begin
  Result := 'default';
  if not WlFontFallbackActive then Exit;
  Style := WlMakeStyle(False, False, wfpDefault);
  BasePath := WlFonts.ResolveBasePath('', Style);
  if BasePath = '' then Exit;
  Face := WlFonts.GetFace(BasePath);
  if Face = nil then Exit;
  Family := Trim(Face.Family);
  if (Family = '') or (Length(Family) > LF_FACESIZE - 1) then Exit;
  Result := Family;
end;

function WlTextNeedsComplexLayout(const S: string): Boolean;
var
  P: PChar;
  Len: Integer;
  Cp: LongWord;
begin
  Result := False;
  P := PChar(S);
  while P^ <> #0 do
  begin
    Cp := UTF8CodepointToUnicode(P, Len);
    if Len <= 0 then Break;
    if ((Cp >= $0590) and (Cp <= $08FF)) or   { Hebrew/Arabic/Syriac/NKo }
       ((Cp >= $0900) and (Cp <= $0DFF)) or   { Indic }
       ((Cp >= $0E00) and (Cp <= $0E7F)) or   { Thai }
       ((Cp >= $0E80) and (Cp <= $0FFF)) or   { Lao/Tibetan }
       ((Cp >= $1000) and (Cp <= $109F)) or   { Myanmar }
       ((Cp >= $1700) and (Cp <= $1CFF)) or   { Khmer/Mongolian/Tai/... }
       ((Cp >= $A800) and (Cp <= $A8FF)) or   { Syloti Nagri }
       ((Cp >= $FB1D) and (Cp <= $FDFF)) or   { Hebrew/Arabic presentation }
       ((Cp >= $FE70) and (Cp <= $FEFF)) or   { Arabic presentation B }
       ((Cp >= $10800) and (Cp <= $10FFF)) then { historic RTL scripts }
    begin
      Result := True;
      Exit;
    end;
    Inc(P, Len);
  end;
end;

function WlMakeStyle(ABold, AItalic: Boolean; APitch: TWlFontPitch;
  AUnderline: Boolean = False; AStrikeout: Boolean = False): TWlFontStyle;
begin
  Result.Bold := ABold;
  Result.Italic := AItalic;
  Result.Underline := AUnderline;
  Result.Strikeout := AStrikeout;
  Result.Pitch := APitch;
end;

procedure TWlShearRenderer.RenderDirectly(X, Y, Tx: Integer; Data: Pointer);
var
  I, Shift: Integer;
  Src: PByte;
  C: TFPColor;
begin
  if (FDrawer = nil) or (Data = nil) or (Tx <= 0) then Exit;
  Shift := Round(FSlope * (FBaseline - Y));
  Src := PByte(Data);
  C := FColor;
  for I := 0 to Tx - 1 do
  begin
    if Src[I] <> 0 then
    begin
      C.alpha := Word((Cardinal(FColor.alpha) * Src[I]) div 255);
      FDrawer.ClippedDrawPixel(X + I + Shift, Y, C);
    end;
  end;
end;

procedure WlDrawStyledRun(ADrawer: TIntfFreeTypeDrawer; AFont: TFreeTypeFont;
  const ARun: string; AX, AY: Single; const AColor: TFPColor;
  ASyntheticBold, ASyntheticItalic: Boolean; ABoldOffset: Single);
var
  Shearer: TWlShearRenderer;
  R: TRect;

  procedure DrawPass(AOffset: Single);
  begin
    if ASyntheticItalic and (ADrawer.Destination <> nil) then
    begin
      R.Left := 0;
      R.Top := 0;
      R.Right := ADrawer.Destination.Width;
      R.Bottom := ADrawer.Destination.Height;
      AFont.RenderText(ARun, AX + AOffset, AY, R,
        @Shearer.RenderDirectly);
    end
    else
      ADrawer.DrawText(ARun, AFont, AX + AOffset, AY, AColor);
  end;

begin
  if (ADrawer = nil) or (AFont = nil) or (ARun = '') then Exit;
  if ASyntheticItalic and (ADrawer.Destination <> nil) then
  begin
    Shearer := TWlShearRenderer.Create;
    Shearer.FDrawer := ADrawer;
    Shearer.FColor := AColor;
    Shearer.FBaseline := AY;
    Shearer.FSlope := 0.2;
    try
      DrawPass(0);
      if ASyntheticBold and (ABoldOffset > 0) then
        DrawPass(ABoldOffset);
    finally
      Shearer.Free;
    end;
  end
  else
  begin
    ADrawer.DrawText(ARun, AFont, AX, AY, AColor);
    if ASyntheticBold and (ABoldOffset > 0) then
      ADrawer.DrawText(ARun, AFont, AX + ABoldOffset, AY, AColor);
  end;
end;

procedure WlDrawDecorationLines(ADrawer: TIntfFreeTypeDrawer; AX, ABaselineY,
  AWidth, AAscent: Single; const AColor: TFPColor;
  const AStyle: TWlFontStyle);
var
  Left, Right, Top, Thick: Integer;
begin
  if (ADrawer = nil) or (ADrawer.Destination = nil) or (AWidth <= 0) then Exit;
  if not (AStyle.Underline or AStyle.Strikeout) then Exit;
  if AAscent <= 0 then AAscent := 10;
  Left := Round(AX);
  Right := Round(AX + AWidth);
  if Right <= Left then Right := Left + 1;
  if AStyle.Underline then
  begin
    Top := Round(ABaselineY + AAscent * 0.12);
    Thick := Max(1, Round(AAscent * 0.08));
    ADrawer.FillRect(Left, Top, Right, Top + Thick, AColor, False);
  end;
  if AStyle.Strikeout then
  begin
    Top := Round(ABaselineY - AAscent * 0.30);
    Thick := Max(1, Round(AAscent * 0.06));
    ADrawer.FillRect(Left, Top, Right, Top + Thick, AColor, False);
  end;
end;

procedure WlDrawText(ADrawer: TIntfFreeTypeDrawer; X, Y: Single;
  const S: string; const ABasePath: string; APointSize, ADPI: Integer;
  AColor: TFPColor; const AStyle: TWlFontStyle);
var
  Manager: TWlFontManager;
  Chain: TWlFontChain;
  Runs: TWlTextRunArray;
  I: Integer;
  PenX: Single;
  Run: string;
  W: Single;
  TotalW: Single;
  BaseAscent: Single;
  BoldOffset: Single;
  NeedBold, NeedItalic: Boolean;
  BasePath: string;
  {$ifdef OHOS}
  CA, CD, CW: Single;
  {$endif}
begin
  try
    if (ADrawer = nil) or (S = '') then Exit;
    Manager := WlFonts;
    if not Manager.Enabled then Exit;
    {$ifdef OHOS}
    if Manager.NativeTextEnabled and WlTextNeedsComplexLayout(S) and
      (ADrawer.Destination <> nil) then
    begin
      if WlOhosDrawComplexText(ADrawer.Destination, X, Y, S, APointSize, ADPI,
        AStyle.Bold, AStyle.Italic, AColor) then
      begin
        if AStyle.Underline or AStyle.Strikeout then
        begin
          if WlOhosComplexMetrics(S, APointSize, ADPI, AStyle.Bold,
            AStyle.Italic, CA, CD, CW) then
            WlDrawDecorationLines(ADrawer, X, Y, CW, CA, AColor, AStyle)
          else
            WlDrawDecorationLines(ADrawer, X, Y,
              WlOhosMeasureComplexText(S, APointSize, ADPI, AStyle.Bold,
                AStyle.Italic),
              APointSize * ADPI / 72 * 0.8, AColor, AStyle);
        end;
        Exit;
      end;
    end;
    {$endif}
    BasePath := ABasePath;
    if (BasePath = '') or (not FileExists(BasePath)) then
      BasePath := Manager.ResolveBasePath(ABasePath, AStyle);
    if BasePath = '' then Exit;
    Chain := Manager.GetChain(BasePath, AStyle);
    if Chain = nil then Exit;
    Runs := Manager.BuildRuns(S, Chain, APointSize, ADPI);
    BoldOffset := Max(1, Round(APointSize * ADPI / 72 / 24));
    PenX := X;
    TotalW := 0;
    for I := 0 to High(Runs) do
    begin
      Run := Copy(S, Runs[I].StartByte + 1, Runs[I].LenBytes);
      if Runs[I].Face.IsNative then
      begin
        {$ifdef OHOS}
        if ADrawer.Destination <> nil then
          WlOhosDrawText(ADrawer.Destination, PenX, Y, Run,
            Runs[I].Face.NativeTypeface, APointSize, ADPI, AColor);
        W := WlOhosMeasureText(Runs[I].Face.NativeTypeface, Run,
          APointSize, ADPI);
        {$else}
        W := 0;
        {$endif}
      end
      else
      begin
        NeedBold := AStyle.Bold and (not Runs[I].Face.IsBoldStyle);
        NeedItalic := AStyle.Italic and (not Runs[I].Face.IsItalicStyle);
        WlDrawStyledRun(ADrawer, Runs[I].Font, Run, PenX, Y, AColor,
          NeedBold, NeedItalic, BoldOffset);
        W := Runs[I].Font.TextWidth(Run);
      end;
      if W <= 0 then
        W := APointSize * ADPI / 72 * 0.6;
      PenX := PenX + W;
      TotalW := TotalW + W;
    end;
    if AStyle.Underline or AStyle.Strikeout then
    begin
      BaseAscent := WlFontAscent(BasePath, APointSize, ADPI, AStyle);
      if BaseAscent <= 0 then
        BaseAscent := APointSize * ADPI / 72 * 0.8;
      WlDrawDecorationLines(ADrawer, X, Y, TotalW, BaseAscent, AColor, AStyle);
    end;
  except
    { A face FreeType cannot open or a malformed glyph must not escape into
      LCL/BGRA: BGRA's text renderer catches measurement exceptions by
      disabling text rendering process-wide. }
  end;
end;

function WlTextWidth(const ABasePath: string; APointSize, ADPI: Integer;
  const S: string; const AStyle: TWlFontStyle): Single;
begin
  Result := 0;
  try
    Result := WlFonts.TextWidth(ABasePath, APointSize, ADPI, S, AStyle);
  except
    Result := 0;
  end;
end;

function WlTextHeight(const ABasePath: string; APointSize, ADPI: Integer;
  const S: string; const AStyle: TWlFontStyle): Single;
begin
  Result := 0;
  try
    Result := WlFonts.TextHeight(ABasePath, APointSize, ADPI, S, AStyle);
  except
    Result := 0;
  end;
end;

function WlFontAscent(const ABasePath: string; APointSize, ADPI: Integer;
  const AStyle: TWlFontStyle): Single;
begin
  Result := 0;
  try
    Result := WlFonts.FontAscent(ABasePath, APointSize, ADPI, AStyle);
  except
    Result := 0;
  end;
end;

function WlFontDescent(const ABasePath: string; APointSize, ADPI: Integer;
  const AStyle: TWlFontStyle): Single;
begin
  Result := 0;
  try
    Result := WlFonts.FontDescent(ABasePath, APointSize, ADPI, AStyle);
  except
    Result := 0;
  end;
end;

function WlResolveBasePath(const AFamily: string;
  const AStyle: TWlFontStyle): string;
begin
  Result := WlFonts.ResolveBasePath(AFamily, AStyle);
end;

initialization

finalization
  FWlFonts.Free;
  FWlFonts := nil;

end.
