unit customdrawnwaylandfont_ohos;

{ OHOS-only bridge for glyphs that EasyLazFreeType cannot read from files:
  TTC collections, CFF/OTF faces and non-BMP characters.  The common font
  unit keeps no link dependency on libnative_drawing.so; only this unit is
  compiled when OHOS is defined. }

{$mode objfpc}{$H+}
{$packrecords c}

interface

uses
  SysUtils, Math, FPImage, IntfGraphics, lclfontshimtypes;

type
  POhosTypeface = Pointer;
  POhosFontMgr = Pointer;
  POhosFont = Pointer;
  POhosBitmap = Pointer;
  POhosCanvas = Pointer;
  POhosBrush = Pointer;
  POhosTextBlob = Pointer;

  TOhosColorFormat = (
    OHOS_COLOR_UNKNOWN,
    OHOS_COLOR_ALPHA_8,
    OHOS_COLOR_RGB_565,
    OHOS_COLOR_ARGB_4444,
    OHOS_COLOR_RGBA_8888,
    OHOS_COLOR_BGRA_8888
  );

  TOhosAlphaFormat = (
    OHOS_ALPHA_UNKNOWN,
    OHOS_ALPHA_OPAQUE,
    OHOS_ALPHA_PREMUL,
    OHOS_ALPHA_UNPREMUL
  );

  TOhosBitmapFormat = record
    colorFormat: TOhosColorFormat;
    alphaFormat: TOhosAlphaFormat;
  end;
  POhosBitmapFormat = ^TOhosBitmapFormat;

  TOhosImageInfo = record
    width: Int32;
    height: Int32;
    colorType: TOhosColorFormat;
    alphaType: TOhosAlphaFormat;
  end;
  POhosImageInfo = ^TOhosImageInfo;

  TOhosFontWeight = (
    OHOS_WEIGHT_100, OHOS_WEIGHT_200, OHOS_WEIGHT_300, OHOS_WEIGHT_400,
    OHOS_WEIGHT_500, OHOS_WEIGHT_600, OHOS_WEIGHT_700, OHOS_WEIGHT_800,
    OHOS_WEIGHT_900
  );

  TOhosFontWidth = (
    OHOS_WIDTH_ULTRA_CONDENSED = 1,
    OHOS_WIDTH_EXTRA_CONDENSED = 2,
    OHOS_WIDTH_CONDENSED = 3,
    OHOS_WIDTH_SEMI_CONDENSED = 4,
    OHOS_WIDTH_NORMAL = 5,
    OHOS_WIDTH_SEMI_EXPANDED = 6,
    OHOS_WIDTH_EXPANDED = 7,
    OHOS_WIDTH_EXTRA_EXPANDED = 8,
    OHOS_WIDTH_ULTRA_EXPANDED = 9
  );

  TOhosFontStyle = (
    OHOS_FONT_NORMAL, OHOS_FONT_ITALIC, OHOS_FONT_OBLIQUE
  );

  TOhosFontStyleStruct = record
    weight: TOhosFontWeight;
    width: TOhosFontWidth;
    slant: TOhosFontStyle;
  end;

  TOhosFontMetrics = record
    fFlags: LongWord;
    fTop: Single;
    fAscent: Single;
    fDescent: Single;
    fBottom: Single;
    fLeading: Single;
    fAvgCharWidth: Single;
    fMaxCharWidth: Single;
    fXMin: Single;
    fXMax: Single;
    fXHeight: Single;
    fCapHeight: Single;
    fUnderlineThickness: Single;
    fUnderlinePosition: Single;
    fStrikethroughThickness: Single;
    fStrikethroughPosition: Single;
  end;
  POhosFontMetrics = ^TOhosFontMetrics;

  TOhosTextEncoding = (
    OHOS_TEXT_UTF8, OHOS_TEXT_UTF16, OHOS_TEXT_UTF32, OHOS_TEXT_GLYPH_ID
  );

const
  LIB_DRAWING = 'libnative_drawing.so';

function OH_Drawing_FontMgrCreate: POhosFontMgr; cdecl; external LIB_DRAWING;
procedure OH_Drawing_FontMgrDestroy(AMgr: POhosFontMgr); cdecl; external LIB_DRAWING;
function OH_Drawing_FontMgrMatchFamilyStyleCharacter(AMgr: POhosFontMgr;
  AFamilyName: PChar; const AStyle: TOhosFontStyleStruct;
  ABCP47: PPChar; ABCP47Count: Int32; ACharacter: Int32): POhosTypeface;
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_TypefaceDestroy(ATypeface: POhosTypeface);
  cdecl; external LIB_DRAWING;

function OH_Drawing_FontCreate: POhosFont; cdecl; external LIB_DRAWING;
procedure OH_Drawing_FontDestroy(AFont: POhosFont); cdecl; external LIB_DRAWING;
procedure OH_Drawing_FontSetTypeface(AFont: POhosFont; ATypeface: POhosTypeface);
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_FontSetTextSize(AFont: POhosFont; ASize: Single);
  cdecl; external LIB_DRAWING;
function OH_Drawing_FontGetMetrics(AFont: POhosFont;
  AMetrics: POhosFontMetrics): Single; cdecl; external LIB_DRAWING;
function OH_Drawing_FontMeasureText(AFont: POhosFont; AText: Pointer;
  ATextLength: QWord; AEncoding: TOhosTextEncoding;
  ABounds: Pointer; AWidth: PSingle): Int32; cdecl; external LIB_DRAWING;

function OH_Drawing_BitmapCreate: POhosBitmap; cdecl; external LIB_DRAWING;
procedure OH_Drawing_BitmapDestroy(ABitmap: POhosBitmap); cdecl; external LIB_DRAWING;
procedure OH_Drawing_BitmapBuild(ABitmap: POhosBitmap; AWidth, AHeight: UInt32;
  AFormat: POhosBitmapFormat); cdecl; external LIB_DRAWING;
function OH_Drawing_BitmapGetPixels(ABitmap: POhosBitmap): Pointer;
  cdecl; external LIB_DRAWING;
function OH_Drawing_BitmapReadPixels(ABitmap: POhosBitmap;
  const ADstInfo: POhosImageInfo; ADstPixels: Pointer;
  ADstRowBytes: PtrUInt; ASrcX, ASrcY: Int32): Boolean;
  cdecl; external LIB_DRAWING;

function OH_Drawing_CanvasCreate: POhosCanvas; cdecl; external LIB_DRAWING;
procedure OH_Drawing_CanvasDestroy(ACanvas: POhosCanvas); cdecl; external LIB_DRAWING;
procedure OH_Drawing_CanvasBind(ACanvas: POhosCanvas; ABitmap: POhosBitmap);
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_CanvasClear(ACanvas: POhosCanvas; AColor: LongWord);
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_CanvasAttachBrush(ACanvas: POhosCanvas; ABrush: POhosBrush);
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_CanvasDetachBrush(ACanvas: POhosCanvas);
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_CanvasDrawTextBlob(ACanvas: POhosCanvas;
  ABlob: POhosTextBlob; X, Y: Single); cdecl; external LIB_DRAWING;

function OH_Drawing_BrushCreate: POhosBrush; cdecl; external LIB_DRAWING;
procedure OH_Drawing_BrushDestroy(ABrush: POhosBrush); cdecl; external LIB_DRAWING;
procedure OH_Drawing_BrushSetColor(ABrush: POhosBrush; AColor: LongWord);
  cdecl; external LIB_DRAWING;

function OH_Drawing_TextBlobCreateFromText(AText: PChar; ATextLength: QWord;
  AFont: POhosFont; AEncoding: TOhosTextEncoding): POhosTextBlob;
  cdecl; external LIB_DRAWING;
procedure OH_Drawing_TextBlobDestroy(ABlob: POhosTextBlob);
  cdecl; external LIB_DRAWING;

function WlOhosMatchTypeface(AChar: LongWord; ABold, AItalic: Boolean): POhosTypeface;
procedure WlOhosDestroyTypeface(ATypeface: POhosTypeface);
function WlOhosMeasureText(ATypeface: POhosTypeface; const S: string;
  APointSize, ADPI: Integer): Single;
function WlOhosDrawText(AImage: TLazIntfImage; X, BaselineY: Single;
  const S: string; ATypeface: POhosTypeface; APointSize, ADPI: Integer;
  AColor: TFPColor): Boolean;
function WlOhosFontAscent(ATypeface: POhosTypeface; APointSize, ADPI: Integer): Single;
function WlOhosFontDescent(ATypeface: POhosTypeface; APointSize, ADPI: Integer): Single;
function WlOhosComplexMetrics(const S: string; APointSize, ADPI: Integer;
  ABold, AItalic: Boolean; out AAscent, ADescent, AWidth: Single): Boolean;
function WlOhosMeasureComplexText(const S: string; APointSize, ADPI: Integer;
  ABold, AItalic: Boolean): Single;
function WlOhosDrawComplexText(AImage: TLazIntfImage; X, BaselineY: Single;
  const S: string; APointSize, ADPI: Integer; ABold, AItalic: Boolean;
  AColor: TFPColor): Boolean;

{ Phase 3 Typography paragraph layout structures (TLclFontCharBox,
  TLclFontLineRange, TLclFontLayoutFlags and LCLFONT_LAYOUT_* live in
  lclfontshimtypes so non-OHOS builds can compile wlOhosTextLayout's stubs
  without this unit). }
function WlOhosLayoutSupported: Boolean;
function WlOhosLayoutCreate(const AText: string; APixelSize: Single;
  AWeight: Integer; AItalic: Boolean; AMaxWidth: Single;
  AFlags: TLclFontLayoutFlags; AMaxLines: Integer;
  AColor: LongWord = $FF000000): Pointer;
procedure WlOhosLayoutDestroy(ALayout: Pointer);
function WlOhosLayoutGetMetrics(ALayout: Pointer; out AWidth, AHeight,
  AAscent, ADescent: Single; out ALineCount: Integer): Boolean;
function WlOhosLayoutGetClusters(ALayout: Pointer;
  out AClusters: PLclFontCharBox; out ACount: Integer): Boolean;
function WlOhosLayoutGetLines(ALayout: Pointer;
  out ALines: PLclFontLineRange; out ACount: Integer): Boolean;
function WlOhosLayoutHitTest(ALayout: Pointer; AX, AY: Single;
  out ACp, AAffinity, ALine: Integer): Boolean;
function WlOhosLayoutRender(ALayout: Pointer; out AWidth, AHeight,
  ARowBytes, APad: Integer; out AWidthPx, AHeightPx: Single): Pointer;
procedure WlOhosFreeBuffer(ABuffer: Pointer);

{ Installs the complex-text entry points supplied by libwlhost through the
  lcl_bridge_init host table.  Called once before Application.Initialize. }
procedure WLInstallLclFontShim(AMeasure, ARender, AFree: Pointer;
  ALayoutCreate, ALayoutDestroy, ALayoutMetrics, ALayoutClusters,
  ALayoutLines, ALayoutHitTest, ALayoutRender: Pointer);

implementation

type
  TLclFontMeasure = function(AText: PChar; APixelSize: Single;
    ABold, AItalic: LongInt; out AWidth, AAscent, ADescent: Single): LongInt;
    cdecl;
  TLclFontRender = function(AText: PChar; APixelSize: Single;
    ABold, AItalic: LongInt; AColor: LongWord; out AWidth, AHeight,
    ARowBytes, AAscent: LongInt): Pointer; cdecl;
  TLclFontFree = procedure(ABuffer: Pointer); cdecl;
  TLclFontLayoutCreate = function(AText: PChar; APixelSize: Single;
    AWeight, AItalic: LongInt; AMaxWidth: Single; AFlags,
    AMaxLines: LongInt; AColor: LongWord): Pointer; cdecl;
  TLclFontLayoutDestroy = procedure(ALayout: Pointer); cdecl;
  TLclFontLayoutMetrics = function(ALayout: Pointer; out AWidth, AHeight,
    AAscent, ADescent: Single; out ALineCount: LongInt): LongInt; cdecl;
  TLclFontLayoutClusters = function(ALayout: Pointer;
    out ACount: LongInt): Pointer; cdecl;
  TLclFontLayoutLines = function(ALayout: Pointer;
    out ACount: LongInt): Pointer; cdecl;
  TLclFontLayoutHitTest = function(ALayout: Pointer; AX, AY: Single;
    out ACp, AAffinity, ALine: LongInt): LongInt; cdecl;
  TLclFontLayoutRender = function(ALayout: Pointer; out AWidth, AHeight,
    ARowBytes, APad: LongInt; out AWidthPx, AHeightPx: Single): Pointer; cdecl;

var
  GFontMgr: POhosFontMgr = nil;
  GLclMeasure: TLclFontMeasure = nil;
  GLclRender: TLclFontRender = nil;
  GLclFree: TLclFontFree = nil;
  GLclLayoutCreate: TLclFontLayoutCreate = nil;
  GLclLayoutDestroy: TLclFontLayoutDestroy = nil;
  GLclLayoutMetrics: TLclFontLayoutMetrics = nil;
  GLclLayoutClusters: TLclFontLayoutClusters = nil;
  GLclLayoutLines: TLclFontLayoutLines = nil;
  GLclLayoutHitTest: TLclFontLayoutHitTest = nil;
  GLclLayoutRender: TLclFontLayoutRender = nil;

function LoadShim: Boolean;
begin
  Result := (GLclMeasure <> nil) and (GLclRender <> nil) and (GLclFree <> nil);
end;

procedure WLInstallLclFontShim(AMeasure, ARender, AFree: Pointer;
  ALayoutCreate, ALayoutDestroy, ALayoutMetrics, ALayoutClusters,
  ALayoutLines, ALayoutHitTest, ALayoutRender: Pointer);
begin
  GLclMeasure := TLclFontMeasure(AMeasure);
  GLclRender := TLclFontRender(ARender);
  GLclFree := TLclFontFree(AFree);
  GLclLayoutCreate := TLclFontLayoutCreate(ALayoutCreate);
  GLclLayoutDestroy := TLclFontLayoutDestroy(ALayoutDestroy);
  GLclLayoutMetrics := TLclFontLayoutMetrics(ALayoutMetrics);
  GLclLayoutClusters := TLclFontLayoutClusters(ALayoutClusters);
  GLclLayoutLines := TLclFontLayoutLines(ALayoutLines);
  GLclLayoutHitTest := TLclFontLayoutHitTest(ALayoutHitTest);
  GLclLayoutRender := TLclFontLayoutRender(ALayoutRender);
end;

function WlOhosLayoutSupported: Boolean;
begin
  Result := (GLclLayoutCreate <> nil) and (GLclLayoutDestroy <> nil) and
    (GLclLayoutMetrics <> nil) and (GLclLayoutClusters <> nil) and
    (GLclLayoutLines <> nil) and (GLclLayoutHitTest <> nil) and
    (GLclLayoutRender <> nil) and (GLclFree <> nil);
end;

function WlOhosLayoutCreate(const AText: string; APixelSize: Single;
  AWeight: Integer; AItalic: Boolean; AMaxWidth: Single;
  AFlags: TLclFontLayoutFlags; AMaxLines: Integer;
  AColor: LongWord = $FF000000): Pointer;
begin
  Result := nil;
  if (GLclLayoutCreate = nil) or (AText = '') or (APixelSize <= 0) then Exit;
  Result := GLclLayoutCreate(PChar(AText), APixelSize, AWeight,
    Ord(AItalic), AMaxWidth, AFlags, AMaxLines, AColor);
end;

procedure WlOhosLayoutDestroy(ALayout: Pointer);
begin
  if (ALayout <> nil) and (GLclLayoutDestroy <> nil) then
    GLclLayoutDestroy(ALayout);
end;

function WlOhosLayoutGetMetrics(ALayout: Pointer; out AWidth, AHeight,
  AAscent, ADescent: Single; out ALineCount: Integer): Boolean;
var
  LC: LongInt;
begin
  AWidth := 0; AHeight := 0; AAscent := 0; ADescent := 0; ALineCount := 0;
  Result := False;
  if (ALayout = nil) or (GLclLayoutMetrics = nil) then Exit;
  LC := 0;
  if GLclLayoutMetrics(ALayout, AWidth, AHeight, AAscent, ADescent, LC) <> 0 then
  begin
    ALineCount := LC;
    Result := True;
  end;
end;

function WlOhosLayoutGetClusters(ALayout: Pointer;
  out AClusters: PLclFontCharBox; out ACount: Integer): Boolean;
var
  N: LongInt;
begin
  AClusters := nil;
  ACount := 0;
  Result := False;
  if (ALayout = nil) or (GLclLayoutClusters = nil) then Exit;
  N := 0;
  AClusters := PLclFontCharBox(GLclLayoutClusters(ALayout, N));
  ACount := N;
  Result := (AClusters <> nil) and (ACount > 0);
end;

function WlOhosLayoutGetLines(ALayout: Pointer;
  out ALines: PLclFontLineRange; out ACount: Integer): Boolean;
var
  N: LongInt;
begin
  ALines := nil;
  ACount := 0;
  Result := False;
  if (ALayout = nil) or (GLclLayoutLines = nil) then Exit;
  N := 0;
  ALines := PLclFontLineRange(GLclLayoutLines(ALayout, N));
  ACount := N;
  Result := (ALines <> nil) and (ACount > 0);
end;

function WlOhosLayoutHitTest(ALayout: Pointer; AX, AY: Single;
  out ACp, AAffinity, ALine: Integer): Boolean;
var
  Cp, Aff, Line: LongInt;
begin
  ACp := 0; AAffinity := 0; ALine := 0;
  Result := False;
  if (ALayout = nil) or (GLclLayoutHitTest = nil) then Exit;
  Cp := 0; Aff := 0; Line := 0;
  if GLclLayoutHitTest(ALayout, AX, AY, Cp, Aff, Line) <> 0 then
  begin
    ACp := Cp;
    AAffinity := Aff;
    ALine := Line;
    Result := True;
  end;
end;

function WlOhosLayoutRender(ALayout: Pointer; out AWidth, AHeight,
  ARowBytes, APad: Integer; out AWidthPx, AHeightPx: Single): Pointer;
var
  W, H, RB, Pad: LongInt;
begin
  Result := nil;
  AWidth := 0; AHeight := 0; ARowBytes := 0; APad := 0;
  AWidthPx := 0; AHeightPx := 0;
  if (ALayout = nil) or (GLclLayoutRender = nil) then Exit;
  W := 0; H := 0; RB := 0; Pad := 0;
  Result := GLclLayoutRender(ALayout, W, H, RB, Pad, AWidthPx, AHeightPx);
  if Result <> nil then
  begin
    AWidth := W;
    AHeight := H;
    ARowBytes := RB;
    APad := Pad;
  end;
end;

procedure WlOhosFreeBuffer(ABuffer: Pointer);
begin
  if (ABuffer <> nil) and (GLclFree <> nil) then
    GLclFree(ABuffer);
end;

function OhosFontMgr: POhosFontMgr;
begin
  if GFontMgr = nil then
    GFontMgr := OH_Drawing_FontMgrCreate;
  Result := GFontMgr;
end;


function WlOhosMatchTypeface(AChar: LongWord; ABold, AItalic: Boolean): POhosTypeface;
var
  Style: TOhosFontStyleStruct;
  Mgr: POhosFontMgr;
begin
  Result := nil;
  Mgr := OhosFontMgr;
  if Mgr = nil then Exit;
  Style.weight := OHOS_WEIGHT_400;
  if ABold then Style.weight := OHOS_WEIGHT_700;
  Style.width := OHOS_WIDTH_NORMAL;
  Style.slant := OHOS_FONT_NORMAL;
  if AItalic then Style.slant := OHOS_FONT_ITALIC;
  Result := OH_Drawing_FontMgrMatchFamilyStyleCharacter(Mgr, nil, Style,
    nil, 0, Int32(AChar));
end;

procedure WlOhosDestroyTypeface(ATypeface: POhosTypeface);
begin
  if ATypeface <> nil then
    OH_Drawing_TypefaceDestroy(ATypeface);
end;

function OhosCreateFont(ATypeface: POhosTypeface; APointSize, ADPI: Integer): POhosFont;
var
  PixelSize: Single;
begin
  Result := nil;
  if ATypeface = nil then Exit;
  if APointSize <= 0 then APointSize := 10;
  if ADPI <= 0 then ADPI := 96;
  PixelSize := APointSize * ADPI / 72;
  Result := OH_Drawing_FontCreate;
  if Result = nil then Exit;
  OH_Drawing_FontSetTypeface(Result, ATypeface);
  OH_Drawing_FontSetTextSize(Result, PixelSize);
end;

function WlOhosMeasureText(ATypeface: POhosTypeface; const S: string;
  APointSize, ADPI: Integer): Single;
var
  Font: POhosFont;
  Width: Single;
begin
  Result := 0;
  if (ATypeface = nil) or (S = '') then Exit;
  Font := OhosCreateFont(ATypeface, APointSize, ADPI);
  if Font = nil then Exit;
  try
    Width := 0;
    if OH_Drawing_FontMeasureText(Font, PChar(S), QWord(Length(S)),
      OHOS_TEXT_UTF8, nil, @Width) = 0 then
      Result := Width;
  finally
    OH_Drawing_FontDestroy(Font);
  end;
end;

function OhosMetrics(ATypeface: POhosTypeface; APointSize, ADPI: Integer;
  out AAscent, ADescent: Single): Boolean;
var
  Font: POhosFont;
  Metrics: TOhosFontMetrics;
  PixelSize: Single;
begin
  Result := False;
  AAscent := 0;
  ADescent := 0;
  if ATypeface = nil then Exit;
  if ADPI <= 0 then ADPI := 96;
  if APointSize <= 0 then APointSize := 10;
  PixelSize := APointSize * ADPI / 72;
  Font := OhosCreateFont(ATypeface, APointSize, ADPI);
  if Font = nil then Exit;
  try
    FillChar(Metrics, SizeOf(Metrics), 0);
    OH_Drawing_FontGetMetrics(Font, @Metrics);
    AAscent := -Metrics.fAscent;
    ADescent := Metrics.fDescent;
  finally
    OH_Drawing_FontDestroy(Font);
  end;
  if AAscent <= 0 then AAscent := PixelSize * 0.8;
  if ADescent <= 0 then ADescent := PixelSize * 0.2;
  { FontGetMetrics may return zeros on older builds; the fallback values
    above still give a usable bitmap. }
  Result := (AAscent > 0) or (ADescent > 0);
end;

function WlOhosFontAscent(ATypeface: POhosTypeface;
  APointSize, ADPI: Integer): Single;
var
  D: Single;
begin
  if not OhosMetrics(ATypeface, APointSize, ADPI, Result, D) then
    Result := APointSize * ADPI / 72 * 0.8;
end;

function WlOhosFontDescent(ATypeface: POhosTypeface;
  APointSize, ADPI: Integer): Single;
var
  A: Single;
begin
  if not OhosMetrics(ATypeface, APointSize, ADPI, A, Result) then
    Result := APointSize * ADPI / 72 * 0.2;
end;

function WlOhosComplexMetrics(const S: string; APointSize, ADPI: Integer;
  ABold, AItalic: Boolean; out AAscent, ADescent, AWidth: Single): Boolean;
var
  PixelSize: Single;
begin
  AAscent := 0;
  ADescent := 0;
  AWidth := 0;
  if not LoadShim then Exit(False);
  if ADPI <= 0 then ADPI := 96;
  if APointSize <= 0 then APointSize := 10;
  PixelSize := APointSize * ADPI / 72;
  Result := GLclMeasure(PChar(S), PixelSize, Ord(ABold), Ord(AItalic),
    AWidth, AAscent, ADescent) <> 0;
end;

function WlOhosMeasureComplexText(const S: string; APointSize, ADPI: Integer;
  ABold, AItalic: Boolean): Single;
var
  Ascent, Descent, Width: Single;
begin
  if WlOhosComplexMetrics(S, APointSize, ADPI, ABold, AItalic,
    Ascent, Descent, Width) then
    Result := Width
  else
    Result := 0;
end;

function WlOhosDrawComplexText(AImage: TLazIntfImage; X, BaselineY: Single;
  const S: string; APointSize, ADPI: Integer; ABold, AItalic: Boolean;
  AColor: TFPColor): Boolean;
var
  Buffer: Pointer;
  BmpW, BmpH, RowBytes, Ascent: LongInt;
  PixelSize: Single;
  DestX, DestY, PX, PY, SX, SY: Integer;
  Src: PByte;
  Dst: TFPColor;
  SA: Integer;
  AF: Single;
  BrushColor: LongWord;
begin
  Result := False;
  if (AImage = nil) or (S = '') or (not LoadShim) then Exit;
  if ADPI <= 0 then ADPI := 96;
  if APointSize <= 0 then APointSize := 10;
  PixelSize := APointSize * ADPI / 72;
  BrushColor := $FF000000 or
    (LongWord(AColor.Red shr 8) shl 16) or
    (LongWord(AColor.Green shr 8) shl 8) or
    LongWord(AColor.Blue shr 8);
  Buffer := GLclRender(PChar(S), PixelSize, Ord(ABold), Ord(AItalic),
    BrushColor, BmpW, BmpH, RowBytes, Ascent);
  if Buffer = nil then Exit;
  try
    if (BmpW <= 0) or (BmpH <= 0) or (RowBytes <= 0) then Exit;
    DestX := Round(X) - 2;
    DestY := Round(BaselineY - Ascent) - 2;
    for PY := 0 to BmpH - 1 do
    begin
      SY := DestY + PY;
      if (SY < 0) or (SY >= AImage.Height) then Continue;
      Src := PByte(Buffer) + PtrUInt(PY) * PtrUInt(RowBytes);
      for PX := 0 to BmpW - 1 do
      begin
        SA := Src[PX * 4 + 3];
        if SA = 0 then Continue;
        SX := DestX + PX;
        if (SX < 0) or (SX >= AImage.Width) then Continue;
        { OH_Drawing returns premultiplied RGBA. }
        AF := SA / 255;
        Dst := AImage.Colors[SX, SY];
        Dst.Red := Word(Round(Src[PX * 4] * 257 + Dst.Red * (1 - AF)));
        Dst.Green := Word(Round(Src[PX * 4 + 1] * 257 + Dst.Green * (1 - AF)));
        Dst.Blue := Word(Round(Src[PX * 4 + 2] * 257 + Dst.Blue * (1 - AF)));
        Dst.Alpha := $FFFF;
        AImage.Colors[SX, SY] := Dst;
      end;
    end;
    Result := True;
  finally
    GLclFree(Buffer);
  end;
end;

function WlOhosDrawText(AImage: TLazIntfImage; X, BaselineY: Single;
  const S: string; ATypeface: POhosTypeface; APointSize, ADPI: Integer;
  AColor: TFPColor): Boolean;
var
  Font: POhosFont;
  Bitmap: POhosBitmap;
  Canvas: POhosCanvas;
  Brush: POhosBrush;
  Blob: POhosTextBlob;
  Format: TOhosBitmapFormat;
  Width, Ascent, Descent: Single;
  BitmapW, BitmapH, RowBytes: UInt32;
  Pixels: PByte;
  DestX, DestY, PX, PY, SX, SY: Integer;
  Src: PByte;
  Dst: TFPColor;
  SA: Integer;
  AF: Single;
  BrushColor: LongWord;
begin
  Result := False;
  if (AImage = nil) or (S = '') or (ATypeface = nil) then Exit;
  Font := OhosCreateFont(ATypeface, APointSize, ADPI);
  if Font = nil then Exit;
  Bitmap := nil;
  Canvas := nil;
  Brush := nil;
  Blob := nil;
  try
    Width := 0;
    if OH_Drawing_FontMeasureText(Font, PChar(S), QWord(Length(S)),
      OHOS_TEXT_UTF8, nil, @Width) <> 0 then Exit;
    if Width <= 0 then Exit;

    if not OhosMetrics(ATypeface, APointSize, ADPI, Ascent, Descent) then Exit;
    BitmapW := UInt32(Ceil(Width)) + 4;
    BitmapH := UInt32(Ceil(Ascent + Descent)) + 4;
    if (BitmapW > 16384) or (BitmapH > 16384) then Exit;

    Bitmap := OH_Drawing_BitmapCreate;
    if Bitmap = nil then Exit;
    Format.colorFormat := OHOS_COLOR_RGBA_8888;
    Format.alphaFormat := OHOS_ALPHA_PREMUL;
    OH_Drawing_BitmapBuild(Bitmap, BitmapW, BitmapH, @Format);
    RowBytes := BitmapW * 4;
    Pixels := PByte(OH_Drawing_BitmapGetPixels(Bitmap));
    if Pixels = nil then Exit;

    Canvas := OH_Drawing_CanvasCreate;
    if Canvas = nil then Exit;
    OH_Drawing_CanvasBind(Canvas, Bitmap);
    OH_Drawing_CanvasClear(Canvas, 0);

    Brush := OH_Drawing_BrushCreate;
    if Brush = nil then Exit;
    { UI text is opaque; do not inherit a zero alpha from a TColor->TFPColor
      conversion. }
    BrushColor := $FF000000 or
      (LongWord(AColor.Red shr 8) shl 16) or
      (LongWord(AColor.Green shr 8) shl 8) or
      LongWord(AColor.Blue shr 8);
    OH_Drawing_BrushSetColor(Brush, BrushColor);
    OH_Drawing_CanvasAttachBrush(Canvas, Brush);
    Blob := OH_Drawing_TextBlobCreateFromText(PChar(S), QWord(Length(S)),
      Font, OHOS_TEXT_UTF8);
    if Blob <> nil then
      OH_Drawing_CanvasDrawTextBlob(Canvas, Blob, 2, 2 + Ascent);
    OH_Drawing_CanvasDetachBrush(Canvas);

    DestX := Round(X) - 2;
    DestY := Round(BaselineY - Ascent) - 2;
    for PY := 0 to Integer(BitmapH) - 1 do
    begin
      SY := DestY + PY;
      if (SY < 0) or (SY >= AImage.Height) then Continue;
      Src := PByte(Pixels + PtrUInt(PY) * RowBytes);
      for PX := 0 to Integer(BitmapW) - 1 do
      begin
        SA := Src[PX * 4 + 3];
        if SA = 0 then Continue;
        SX := DestX + PX;
        if (SX < 0) or (SX >= AImage.Width) then Continue;
        { Bitmap pixels are premultiplied (OHOS_ALPHA_PREMUL), and the
          widgetset image is opaque: source + destination*(1-alpha). }
        AF := SA / 255;
        Dst := AImage.Colors[SX, SY];
        Dst.Red := Word(Round(Src[PX * 4] * 257 + Dst.Red * (1 - AF)));
        Dst.Green := Word(Round(Src[PX * 4 + 1] * 257 + Dst.Green * (1 - AF)));
        Dst.Blue := Word(Round(Src[PX * 4 + 2] * 257 + Dst.Blue * (1 - AF)));
        Dst.Alpha := $FFFF;
        AImage.Colors[SX, SY] := Dst;
      end;
    end;
    Result := True;
  finally
    if Blob <> nil then OH_Drawing_TextBlobDestroy(Blob);
    if Brush <> nil then OH_Drawing_BrushDestroy(Brush);
    if Canvas <> nil then OH_Drawing_CanvasDestroy(Canvas);
    if Bitmap <> nil then OH_Drawing_BitmapDestroy(Bitmap);
    OH_Drawing_FontDestroy(Font);
  end;
end;

initialization

finalization
  if GFontMgr <> nil then
    OH_Drawing_FontMgrDestroy(GFontMgr);
  GFontMgr := nil;

end.
