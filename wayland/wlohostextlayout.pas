unit wlOhosTextLayout;

{ OHOS Phase 3: whole-paragraph Typography layout for TyControls.
  Wraps the lclfontshim paragraph API (host table v5) with:
    - UTF-8 codepoint / cluster caret positions (Lead/Trail boundaries)
    - cluster boundary stepping (NextBoundary/PrevBoundary)
    - Typography hit-testing
    - RGBA coverage blitting onto a TBGRACustomBitmap
    - wrapped line ranges and whole-paragraph draw/measure helpers.

  Only compiled into OHOS TyControls builds (callers guard with {$IFDEF OHOS});
  the unit itself stays usable on non-OHOS builds through stubs so it can be
  kept in the unit search path without breaking other targets. }

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  Classes, SysUtils, Types, Graphics, LCLType, Math, FPImage,
  BGRABitmap, BGRABitmapTypes, LazUTF8,
  customdrawnwaylandfont, lclfontshimtypes
  {$ifdef OHOS}, customdrawnwaylandfont_ohos{$endif};

const
  { Paragraph direction override for WlOhosDrawParagraph / WlOhosTextDirection. }
  WlOhosDirAuto = 0;
  WlOhosDirLtr  = 1;
  WlOhosDirRtl  = 2;

type
  TWlOhosLayoutFlag = (wlfEllipsis, wlfWrap, wlfRtl, wlfLtr);
  TWlOhosLayoutFlags = set of TWlOhosLayoutFlag;

  TWlOhosTextRun = record
    FirstCp: Integer;     { inclusive UTF-8 codepoint index }
    EndCp: Integer;       { exclusive UTF-8 codepoint index }
    RTL: Boolean;
    Left: Integer;        { visual pixel bounds, rounded }
    Right: Integer;
    Line: Integer;
  end;
  TWlOhosTextRunArray = array of TWlOhosTextRun;

  TWlOhosTextLayout = class
  private
    FHandle: Pointer;
    FText: string;
    FCpCount: Integer;
    FWidth, FHeight, FAscent, FDescent: Single;
    FLineCount: Integer;
    FValid: Boolean;
    FClusters: array of TLclFontCharBox;
    FLines: array of TLclFontLineRange;
    FLead: array of Integer;          { length CpCount+1, facing char after boundary }
    FTrail: array of Integer;         { length CpCount+1, facing char before boundary }
    FNextBoundary: array of Integer;  { length CpCount+1 }
    FPrevBoundary: array of Integer;  { length CpCount+1 }
    FIsBoundary: array of Boolean;    { length CpCount+1 }
    FCpCluster: array of Integer;     { cp -> cluster index }
    procedure BuildArrays;
    function GetLead(Index: Integer): Integer;
    function GetTrail(Index: Integer): Integer;
    function GetClusterCount: Integer;
  public
    constructor Create(const AText: string; APixelHeight: Integer;
      ABold, AItalic: Boolean; AMaxWidth: Single = 0;
      AFlags: TWlOhosLayoutFlags = []; AMaxLines: Integer = 0;
      AColor: Cardinal = $FF000000);
    destructor Destroy; override;
    function HitTest(AX, AY: Single; out AAfterPrev: Boolean): Integer;
    function CaretX(ACpIndex: Integer; AAfterPrev: Boolean): Integer;
    function NextBoundary(AIndex: Integer): Integer;
    function PrevBoundary(AIndex: Integer): Integer;
    function IsBoundary(AIndex: Integer): Boolean;
    function RtlAt(ACpIndex: Integer): Boolean;
    function ClusterBox(ACpIndex: Integer): TLclFontCharBox;
    function LineRange(AIndex: Integer): TLclFontLineRange;
    function BuildVisualRuns: TWlOhosTextRunArray;
    function Draw(ABmp: TBGRACustomBitmap; AX, AY: Integer): Boolean;
    property Handle: Pointer read FHandle;
    property Valid: Boolean read FValid;
    property Text: string read FText;
    property CpCount: Integer read FCpCount;
    property Width: Single read FWidth;
    property Height: Single read FHeight;
    property Ascent: Single read FAscent;
    property Descent: Single read FDescent;
    property LineCount: Integer read FLineCount;
    property ClusterCount: Integer read GetClusterCount;
    property Lead[Index: Integer]: Integer read GetLead;
    property Trail[Index: Integer]: Integer read GetTrail;
  end;

{ True when the OHOS Typography shim is installed and complex layout is
  enabled in the font config. }
function WlOhosComplexSupported: Boolean;
{ True when S needs the Phase 3 whole-paragraph Typography path. }
function WlOhosComplexText(const S: string): Boolean;

{ First-strong paragraph direction: WlOhosDirRtl if the first strong
  codepoint is RTL, WlOhosDirLtr if LTR; WlOhosDirAuto if there is none. }
function WlOhosTextDirection(const AText: string): Integer;

{ Measure a paragraph/line with Typography (pixel height = TBGRABitmap.FontHeight
  semantics, weight is the CSS weight 100..900). }
function WlOhosMeasureText(const AText: string; APixelHeight: Integer;
  ABold, AItalic: Boolean; AMaxWidth: Single; AFlags: TWlOhosLayoutFlags;
  out AWidth, AHeight, AAscent, ADescent: Single; out ALineCount: Integer): Boolean;

{ Wrap AText with Typography line breaks.  Returns True when handled. }
function WlOhosWrapText(const AText: string; APixelHeight: Integer;
  ABold, AItalic: Boolean; AMaxWidth: Single; ALines: TStrings): Boolean;

{ Draw one paragraph/line onto ABmp inside ARect with physical alignment. }
function WlOhosDrawParagraph(ABmp: TBGRACustomBitmap; const ARect: TRect;
  const AText: string; APixelHeight: Integer; ABold, AItalic: Boolean;
  AColor: TBGRAPixel; AHAlign: TAlignment; AVAlign: TTextLayout;
  AEllipsis, AWrap: Boolean; AForceDirection: Integer = WlOhosDirAuto): Boolean;

{ Helpers for callers holding a TFont/TBGRABitmap font selection. }
function WlOhosBoldOfWeight(AWeight: Integer): Boolean;
function WlOhosItalicOfWeight(AWeight: Integer): Boolean;
function WlOhosFontHeightFromLogical(AFontSizeLogical, APPI: Integer): Integer;

implementation

function WlOhosComplexSupported: Boolean;
begin
  Result := False;
  {$ifdef OHOS}
  Result := WlOhosLayoutSupported and WlFonts.Enabled and
    WlFonts.NativeTextEnabled;
  {$endif}
end;

function WlOhosComplexText(const S: string): Boolean;
begin
  Result := False;
  if S = '' then Exit;
  {$ifdef OHOS}
  if WlOhosComplexSupported and WlTextNeedsComplexLayout(S) then
    Result := True;
  {$endif}
end;

function WlOhosTextDirection(const AText: string): Integer;
var
  P: PChar;
  Len: Integer;
  Cp: LongWord;
begin
  Result := WlOhosDirAuto;
  P := PChar(AText);
  while P^ <> #0 do
  begin
    Cp := UTF8CodepointToUnicode(P, Len);
    if Len <= 0 then Break;
    if ((Cp >= $0590) and (Cp <= $08FF)) or
       (Cp = $200F) or ((Cp >= $202B) and (Cp <= $202E)) or
       ((Cp >= $2066) and (Cp <= $2069)) or
       ((Cp >= $FB1D) and (Cp <= $FDFF)) or
       ((Cp >= $FE70) and (Cp <= $FEFF)) or
       ((Cp >= $10800) and (Cp <= $10FFF)) or
       ((Cp >= $1E800) and (Cp <= $1EFFF)) then
    begin
      Result := WlOhosDirRtl;
      Exit;
    end;
    if ((Cp >= Ord('A')) and (Cp <= Ord('Z'))) or
       ((Cp >= Ord('a')) and (Cp <= Ord('z'))) or
       ((Cp >= $00C0) and (Cp <= $058F)) or
       ((Cp >= $0900) and (Cp <= $1FFF)) or
       ((Cp >= $2C00) and (Cp <= $2FFF)) or
       ((Cp >= $3040) and (Cp <= $A4CF)) or
       ((Cp >= $AC00) and (Cp <= $D7A3)) or
       ((Cp >= $F900) and (Cp <= $FAFF)) or
       ((Cp >= $FF00) and (Cp <= $FFEF)) or
       ((Cp >= $10000) and (Cp <= $3FFFF)) then
    begin
      Result := WlOhosDirLtr;
      Exit;
    end;
    Inc(P, Len);
  end;
end;

function WlOhosBoldOfWeight(AWeight: Integer): Boolean;
begin
  Result := (AWeight and $FFFF) >= 600;
end;

function WlOhosItalicOfWeight(AWeight: Integer): Boolean;
begin
  Result := (AWeight and $10000) <> 0;
end;

function WlOhosFontHeightFromLogical(AFontSizeLogical, APPI: Integer): Integer;
begin
  if AFontSizeLogical <= 0 then AFontSizeLogical := 13;
  if APPI <= 0 then APPI := 96;
  Result := MulDiv(Round(AFontSizeLogical * 96 / 72), APPI, 96);
  if Result < 1 then Result := 1;
end;

constructor TWlOhosTextLayout.Create(const AText: string; APixelHeight: Integer;
  ABold, AItalic: Boolean; AMaxWidth: Single; AFlags: TWlOhosLayoutFlags;
  AMaxLines: Integer; AColor: Cardinal);
var
  RawFlags: Integer;
  Weight: Integer;
begin
  inherited Create;
  FText := AText;
  FCpCount := UTF8Length(AText);
  FValid := False;
  if (AText = '') or (APixelHeight <= 0) then Exit;
  {$ifdef OHOS}
  if not WlOhosComplexSupported then Exit;
  Weight := 400;
  if ABold then Weight := 700;
  RawFlags := 0;
  if wlfEllipsis in AFlags then RawFlags := RawFlags or LCLFONT_LAYOUT_ELLIPSIS;
  if wlfWrap in AFlags then RawFlags := RawFlags or LCLFONT_LAYOUT_WRAP;
  if wlfRtl in AFlags then RawFlags := RawFlags or LCLFONT_LAYOUT_RTL;
  if wlfLtr in AFlags then RawFlags := RawFlags or LCLFONT_LAYOUT_LTR;
  FHandle := WlOhosLayoutCreate(AText, APixelHeight, Weight, AItalic,
    AMaxWidth, RawFlags, AMaxLines, AColor);
  if FHandle = nil then Exit;
  if not WlOhosLayoutGetMetrics(FHandle, FWidth, FHeight, FAscent, FDescent,
    FLineCount) then
  begin
    WlOhosLayoutDestroy(FHandle);
    FHandle := nil;
    Exit;
  end;
  BuildArrays;
  FValid := True;
  {$endif}
end;

procedure TWlOhosTextLayout.BuildArrays;
var
  ClustersPtr: PLclFontCharBox;
  LinesPtr: PLclFontLineRange;
  ClusterN, LineN, I, J, N, CpStart, CCnt, BoxIdx: Integer;
  BoundaryList: array of Integer;
  Bn: Integer;
  K: Integer;
  C: TLclFontCharBox;
  Stride, Idx: Integer;
  NextB, PrevB: Integer;
  procedure AddBoundary(AValue: Integer);
  var
    Q: Integer;
  begin
    if (AValue < 0) or (AValue > N) then Exit;
    for Q := 0 to Bn - 1 do
      if BoundaryList[Q] = AValue then Exit;
    SetLength(BoundaryList, Bn + 1);
    BoundaryList[Bn] := AValue;
    Inc(Bn);
  end;
begin
  N := FCpCount;
  SetLength(FLead, N + 1);
  SetLength(FTrail, N + 1);
  SetLength(FNextBoundary, N + 1);
  SetLength(FPrevBoundary, N + 1);
  SetLength(FIsBoundary, N + 1);
  SetLength(FCpCluster, N);
  for I := 0 to N do
  begin
    FLead[I] := 0;
    FTrail[I] := 0;
    FNextBoundary[I] := N;
    FPrevBoundary[I] := 0;
    FIsBoundary[I] := False;
  end;
  if N = 0 then Exit;

  { Raw clusters from the shim are per codepoint until the merging pass below
    regroups combining marks. }
  ClustersPtr := nil;
  ClusterN := 0;
  {$ifdef OHOS}
  if WlOhosLayoutGetClusters(FHandle, ClustersPtr, ClusterN) then
  begin
    SetLength(FClusters, ClusterN);
    Move(ClustersPtr^, FClusters[0], ClusterN * SizeOf(TLclFontCharBox));
    WlOhosFreeBuffer(ClustersPtr);
  end;
  {$endif}
  if Length(FClusters) = 0 then Exit;

  { Build one box per codepoint: cluster entries may cover several codepoints
    (CP count from the shim); later merging can also copy boxes. }
  SetLength(FLead, N + 1);
  Stride := 0;
  for I := 0 to High(FClusters) do
  begin
    CpStart := FClusters[I].cpIndex;
    CCnt := FClusters[I].cpCount;
    if CCnt < 1 then CCnt := 1;
    for J := 0 to CCnt - 1 do
    begin
      if (CpStart + J >= 0) and (CpStart + J < N) then
        FCpCluster[CpStart + J] := I;
    end;
  end;

  { Cluster boundaries. }
  SetLength(BoundaryList, 0);
  Bn := 0;
  AddBoundary(0);
  for I := 0 to High(FClusters) do
  begin
    C := FClusters[I];
    CpStart := C.cpIndex;
    if CpStart < 0 then CpStart := 0;
    if CpStart > N then CpStart := N;
    CCnt := C.cpCount;
    if CCnt < 1 then CCnt := 1;
    if CpStart + CCnt > N then CCnt := N - CpStart;
    AddBoundary(CpStart);
    AddBoundary(CpStart + CCnt);
  end;
  AddBoundary(N);
  for I := 0 to Bn - 1 do
    FIsBoundary[BoundaryList[I]] := True;
  for I := 0 to N do
  begin
    NextB := N;
    PrevB := 0;
    for K := I + 1 to N do
      if FIsBoundary[K] then begin NextB := K; Break; end;
    for K := I - 1 downto 0 do
      if FIsBoundary[K] then begin PrevB := K; Break; end;
    FNextBoundary[I] := NextB;
    FPrevBoundary[I] := PrevB;
  end;

  { Lead/Trail per boundary from per-codepoint (cluster) boxes. }
  for I := 0 to N do
  begin
    if I < N then
    begin
      BoxIdx := FCpCluster[I];
      C := FClusters[BoxIdx];
      if I = N then ;
      if C.rtl <> 0 then
        FLead[I] := Round(C.right)
      else
        FLead[I] := Round(C.left);
    end;
    if I > 0 then
    begin
      BoxIdx := FCpCluster[I - 1];
      C := FClusters[BoxIdx];
      Stride := 0;
      if C.rtl <> 0 then
        FTrail[I] := Round(C.left)
      else
        FTrail[I] := Round(C.right);
    end;
  end;
  if N > 0 then
  begin
    BoxIdx := FCpCluster[N - 1];
    C := FClusters[BoxIdx];
    if C.rtl <> 0 then FLead[N] := Round(C.left)
    else FLead[N] := Round(C.right);
    BoxIdx := FCpCluster[0];
    C := FClusters[BoxIdx];
    if C.rtl <> 0 then FTrail[0] := Round(C.right)
    else FTrail[0] := Round(C.left);
  end;

  { Visual line ranges from the shim; fall back to one full-width line. }
  LinesPtr := nil;
  LineN := 0;
  {$ifdef OHOS}
  if WlOhosLayoutGetLines(FHandle, LinesPtr, LineN) then
  begin
    SetLength(FLines, LineN);
    Move(LinesPtr^, FLines[0], LineN * SizeOf(TLclFontLineRange));
    WlOhosFreeBuffer(LinesPtr);
  end;
  {$endif}
  if Length(FLines) = 0 then
  begin
    SetLength(FLines, 1);
    FLines[0].cpStart := 0;
    FLines[0].cpEnd := N;
    FLines[0].u16Start := 0;
    FLines[0].u16End := 0;
    FLines[0].width := FWidth;
    FLines[0].height := FHeight;
    FLines[0].x := 0;
    FLines[0].y := 0;
  end;
  Idx := 0;
  if Idx = 0 then ;
end;

destructor TWlOhosTextLayout.Destroy;
begin
  if FHandle <> nil then
  begin
    {$ifdef OHOS}
    WlOhosLayoutDestroy(FHandle);
    {$endif}
    FHandle := nil;
  end;
  inherited Destroy;
end;

function TWlOhosTextLayout.GetClusterCount: Integer;
begin
  Result := Length(FClusters);
end;

function TWlOhosTextLayout.GetLead(Index: Integer): Integer;
begin
  if (Index >= 0) and (Index < Length(FLead)) then Result := FLead[Index]
  else Result := 0;
end;

function TWlOhosTextLayout.GetTrail(Index: Integer): Integer;
begin
  if (Index >= 0) and (Index < Length(FTrail)) then Result := FTrail[Index]
  else Result := 0;
end;

function TWlOhosTextLayout.IsBoundary(AIndex: Integer): Boolean;
begin
  Result := (AIndex >= 0) and (AIndex < Length(FIsBoundary)) and
    FIsBoundary[AIndex];
end;

function TWlOhosTextLayout.NextBoundary(AIndex: Integer): Integer;
begin
  if AIndex < 0 then AIndex := 0;
  if AIndex > FCpCount then AIndex := FCpCount;
  Result := FNextBoundary[AIndex];
end;

function TWlOhosTextLayout.PrevBoundary(AIndex: Integer): Integer;
begin
  if AIndex < 0 then AIndex := 0;
  if AIndex > FCpCount then AIndex := FCpCount;
  Result := FPrevBoundary[AIndex];
end;

function TWlOhosTextLayout.RtlAt(ACpIndex: Integer): Boolean;
var
  K: Integer;
begin
  Result := False;
  if (ACpIndex < 0) or (ACpIndex >= FCpCount) then Exit;
  K := FCpCluster[ACpIndex];
  if (K >= 0) and (K < Length(FClusters)) then
    Result := FClusters[K].rtl <> 0;
end;

function TWlOhosTextLayout.CaretX(ACpIndex: Integer; AAfterPrev: Boolean): Integer;
begin
  if ACpIndex < 0 then ACpIndex := 0;
  if ACpIndex > FCpCount then ACpIndex := FCpCount;
  if AAfterPrev then Result := FTrail[ACpIndex]
  else Result := FLead[ACpIndex];
end;

function TWlOhosTextLayout.HitTest(AX, AY: Single;
  out AAfterPrev: Boolean): Integer;
var
  K, I, LineIdx, CpStart, CpEnd: Integer;
  C: TLclFontCharBox;
  LineDist, EdgeX, BestDist, D: Single;
  Found: Boolean;

  procedure Consider(ABoundary: Integer; AXEdge: Single; AAfter: Boolean);
  var
    DD: Single;
  begin
    DD := Abs(AX - AXEdge);
    if (not Found) or (DD < BestDist) then
    begin
      Found := True;
      BestDist := DD;
      Result := ABoundary;
      AAfterPrev := AAfter;
    end;
  end;

begin
  AAfterPrev := True;
  Result := 0;
  if (not FValid) or (FCpCount <= 0) or (Length(FClusters) = 0) then Exit;

  { Pick the visual line nearest to AY (single-line layouts always yield 0). }
  LineIdx := 0;
  BestDist := 1e30;
  for I := 0 to High(FLines) do
  begin
    if AY < FLines[I].y then
      LineDist := FLines[I].y - AY
    else if AY > FLines[I].y + FLines[I].height then
      LineDist := AY - (FLines[I].y + FLines[I].height)
    else
      LineDist := 0;
    D := LineDist;
    if D < BestDist then
    begin
      BestDist := D;
      LineIdx := I;
    end;
  end;

  Found := False;
  BestDist := 1e30;
  for K := 0 to High(FClusters) do
  begin
    C := FClusters[K];
    if C.cpCount < 1 then Continue;
    if (Length(FLines) > 1) and (C.line <> LineIdx) then Continue;
    CpStart := C.cpIndex;
    CpEnd := C.cpIndex + C.cpCount;
    if CpStart < 0 then CpStart := 0;
    if CpEnd > FCpCount then CpEnd := FCpCount;
    if CpEnd <= CpStart then Continue;
    { Leading edge of the cluster: boundary CpStart, caret faces the char after. }
    EdgeX := FLead[CpStart];
    Consider(CpStart, EdgeX, False);
    { Trailing edge of the cluster: boundary CpEnd, caret faces the char before. }
    EdgeX := FTrail[CpEnd];
    Consider(CpEnd, EdgeX, True);
  end;
  if not Found then
  begin
    Result := 0;
    AAfterPrev := True;
  end;
end;

function TWlOhosTextLayout.ClusterBox(ACpIndex: Integer): TLclFontCharBox;
var
  K: Integer;
begin
  Result.cpIndex := 0;
  Result.cpCount := 0;
  Result.line := 0;
  Result.rtl := 0;
  Result.left := 0;
  Result.top := 0;
  Result.right := 0;
  Result.bottom := 0;
  if (ACpIndex < 0) or (ACpIndex >= FCpCount) then Exit;
  K := FCpCluster[ACpIndex];
  if (K >= 0) and (K < Length(FClusters)) then
    Result := FClusters[K];
end;

function TWlOhosTextLayout.LineRange(AIndex: Integer): TLclFontLineRange;
begin
  Result.cpStart := 0;
  Result.cpEnd := 0;
  Result.u16Start := 0;
  Result.u16End := 0;
  Result.width := 0;
  Result.height := 0;
  Result.x := 0;
  Result.y := 0;
  if (AIndex >= 0) and (AIndex < Length(FLines)) then
    Result := FLines[AIndex];
end;

function TWlOhosTextLayout.BuildVisualRuns: TWlOhosTextRunArray;
var
  K, N, Count: Integer;
  CS, CE, RunStart, RunEnd: Integer;
  Rtl: Boolean;
  LineNo, L, R: Integer;
  C: TLclFontCharBox;
  Active: Boolean;
  procedure FlushRun;
  begin
    if (not Active) or (RunStart >= RunEnd) then Exit;
    SetLength(Result, Count + 1);
    Result[Count].FirstCp := RunStart;
    Result[Count].EndCp := RunEnd;
    Result[Count].RTL := Rtl;
    Result[Count].Left := L;
    Result[Count].Right := R;
    Result[Count].Line := LineNo;
    Inc(Count);
  end;
begin
  Result := nil;
  N := FCpCount;
  if (N <= 0) or (Length(FClusters) = 0) then Exit;
  Count := 0;
  Active := False;
  RunStart := 0;
  RunEnd := 0;
  Rtl := False;
  LineNo := 0;
  L := 0;
  R := 0;
  for K := 0 to High(FClusters) do
  begin
    C := FClusters[K];
    CS := C.cpIndex;
    CE := C.cpIndex + C.cpCount;
    if CS < 0 then CS := 0;
    if CE > N then CE := N;
    if CE <= CS then Continue;
    if not Active then
    begin
      Active := True;
      RunStart := CS;
      RunEnd := CE;
      Rtl := C.rtl <> 0;
      LineNo := C.line;
      L := Round(C.left);
      R := Round(C.right);
    end
    else if (((C.rtl <> 0) <> Rtl) or (C.line <> LineNo)) then
    begin
      FlushRun;
      Active := True;
      RunStart := CS;
      RunEnd := CE;
      Rtl := C.rtl <> 0;
      LineNo := C.line;
      L := Round(C.left);
      R := Round(C.right);
    end
    else
    begin
      RunEnd := CE;
      if Round(C.left) < L then L := Round(C.left);
      if Round(C.right) > R then R := Round(C.right);
    end;
  end;
  FlushRun;
end;

function TWlOhosTextLayout.Draw(ABmp: TBGRACustomBitmap; AX, AY: Integer): Boolean;
{$ifdef OHOS}
var
  Buffer: Pointer;
  W, H, RowBytes, Pad, X, Y, SX, SY: Integer;
  WPx, HPx: Single;
  Src: PByte;
  SA, R, G, B: Integer;
  Ink: TBGRAPixel;
begin
  Result := False;
  if (ABmp = nil) or (FHandle = nil) then Exit;
  Buffer := WlOhosLayoutRender(FHandle, W, H, RowBytes, Pad, WPx, HPx);
  if Buffer = nil then Exit;
  try
    if (W <= 0) or (H <= 0) or (RowBytes <= 0) then Exit;
    { The buffer is RGBA premultiplied in the layout's text colour.  Colour
      emoji keep their own RGB, so un-premultiply per pixel and hand BGRA a
      straight colour + coverage alpha. }
    for Y := 0 to H - 1 do
    begin
      SY := AY - Pad + Y;
      if (SY < 0) or (SY >= ABmp.Height) then Continue;
      Src := PByte(Buffer) + PtrUInt(Y) * PtrUInt(RowBytes);
      for X := 0 to W - 1 do
      begin
        SA := Src[X * 4 + 3];
        if SA = 0 then Continue;
        SX := AX - Pad + X;
        if (SX < 0) or (SX >= ABmp.Width) then Continue;
        if SA >= 255 then
        begin
          R := Src[X * 4];
          G := Src[X * 4 + 1];
          B := Src[X * 4 + 2];
        end
        else
        begin
          R := (Src[X * 4] * 255 + SA div 2) div SA;
          G := (Src[X * 4 + 1] * 255 + SA div 2) div SA;
          B := (Src[X * 4 + 2] * 255 + SA div 2) div SA;
          if R > 255 then R := 255;
          if G > 255 then G := 255;
          if B > 255 then B := 255;
        end;
        Ink := BGRA(R, G, B, SA);
        ABmp.FastBlendPixel(SX, SY, Ink);
      end;
    end;
    Result := True;
  finally
    WlOhosFreeBuffer(Buffer);
  end;
end;
{$else}
begin
  Result := False;
end;
{$endif}

function WlOhosMeasureText(const AText: string; APixelHeight: Integer;
  ABold, AItalic: Boolean; AMaxWidth: Single; AFlags: TWlOhosLayoutFlags;
  out AWidth, AHeight, AAscent, ADescent: Single;
  out ALineCount: Integer): Boolean;
var
  Lay: TWlOhosTextLayout;
begin
  AWidth := 0; AHeight := 0; AAscent := 0; ADescent := 0; ALineCount := 0;
  Result := False;
  if not WlOhosComplexSupported then Exit;
  Lay := TWlOhosTextLayout.Create(AText, APixelHeight, ABold, AItalic,
    AMaxWidth, AFlags, 0);
  try
    if Lay.Valid then
    begin
      AWidth := Lay.Width;
      AHeight := Lay.Height;
      AAscent := Lay.Ascent;
      ADescent := Lay.Descent;
      ALineCount := Lay.LineCount;
      Result := True;
    end;
  finally
    Lay.Free;
  end;
end;

function WlOhosWrapText(const AText: string; APixelHeight: Integer;
  ABold, AItalic: Boolean; AMaxWidth: Single; ALines: TStrings): Boolean;
var
  Lay: TWlOhosTextLayout;
  I, S, E, N: Integer;
begin
  Result := False;
  if not WlOhosComplexSupported then Exit;
  if (AText = '') or (AMaxWidth <= 0) then
  begin
    if ALines <> nil then ALines.Add(AText);
    Exit(True);
  end;
  Lay := TWlOhosTextLayout.Create(AText, APixelHeight, ABold, AItalic,
    AMaxWidth, [wlfWrap], 0);
  try
    if not Lay.Valid then Exit;
    N := Lay.FCpCount;
    if Length(Lay.FLines) = 0 then
    begin
      ALines.Add(AText);
      Exit(True);
    end;
    for I := 0 to High(Lay.FLines) do
    begin
      S := Lay.FLines[I].cpStart;
      E := Lay.FLines[I].cpEnd;
      if S < 0 then S := 0;
      if E > N then E := N;
      if E < S then E := S;
      // Drop a trailing CP if it is a newline already represented by the split;
      // TyControls splits authored line breaks before calling this.
      if I = High(Lay.FLines) then E := N
      else if (E < N) and (Lay.FLines[I + 1].cpStart > E) then
        E := Lay.FLines[I + 1].cpStart;
      ALines.Add(UTF8Copy(AText, S + 1, E - S));
    end;
    Result := True;
  finally
    Lay.Free;
  end;
end;

function WlOhosDrawParagraph(ABmp: TBGRACustomBitmap; const ARect: TRect;
  const AText: string; APixelHeight: Integer; ABold, AItalic: Boolean;
  AColor: TBGRAPixel; AHAlign: TAlignment; AVAlign: TTextLayout;
  AEllipsis, AWrap: Boolean; AForceDirection: Integer): Boolean;
var
  Lay: TWlOhosTextLayout;
  Flags: TWlOhosLayoutFlags;
  MaxW: Single;
  MaxLines: Integer;
  R: TRect;
  X, Y, W, H: Integer;
  OldClip: TRect;
begin
  Result := False;
  if (ABmp = nil) or (AText = '') or not WlOhosComplexSupported then Exit;
  R := ARect;
  if (R.Right <= R.Left) or (R.Bottom <= R.Top) then Exit;
  Flags := [];
  MaxW := 0;
  MaxLines := 0;
  if AEllipsis or AWrap then
  begin
    Flags := [wlfWrap];
    MaxW := R.Right - R.Left;
  end;
  if AEllipsis and not AWrap then
  begin
    Flags := [wlfEllipsis];
    MaxLines := 1;
  end;
  if AForceDirection = WlOhosDirRtl then Include(Flags, wlfRtl)
  else if AForceDirection = WlOhosDirLtr then Include(Flags, wlfLtr);
  Lay := TWlOhosTextLayout.Create(AText, APixelHeight, ABold, AItalic,
    MaxW, Flags, MaxLines,
    (Cardinal(AColor.alpha) shl 24) or (Cardinal(AColor.red) shl 16) or
    (Cardinal(AColor.green) shl 8) or Cardinal(AColor.blue));
  try
    if not Lay.Valid then Exit;
    W := Ceil(Lay.Width);
    H := Ceil(Lay.Height);
    case AHAlign of
      taCenter: X := R.Left + ((R.Right - R.Left) - W) div 2;
      taRightJustify: X := R.Right - W;
    else
      X := R.Left;
    end;
    case AVAlign of
      tlCenter: Y := R.Top + ((R.Bottom - R.Top) - H) div 2;
      tlBottom: Y := R.Bottom - H;
    else
      Y := R.Top;
    end;
    OldClip := ABmp.ClipRect;
    ABmp.ClipRect := TRect.Intersect(OldClip, R);
    try
      Result := Lay.Draw(ABmp, X, Y);
    finally
      ABmp.ClipRect := OldClip;
    end;
  finally
    Lay.Free;
  end;
end;

end.
