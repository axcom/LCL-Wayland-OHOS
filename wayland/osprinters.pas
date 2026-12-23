unit OSPrinters;

{ OHOS print backend for the LCL Printers unit (drop-in replacement for the
  Printer4Lazarus OSPrinters unit on OHOS).

  Rendering
    Every page is rendered on an offscreen TLazIntfImage / TLazCanvas at
    ResolutionDPI (default 300 DPI).  The canvas sets TCanvas.Handle to the
    TLazCanvas: the CustomDrawn Wayland widgetset uses HDC = TLazCanvas, so
    lines, shapes, images and brushes go through the same drawing code as the
    screen controls.  TextOut / TextRect / TextExtent / GetTextMetrics are
    overridden so glyphs are rasterised at the printer resolution with the
    same WlDrawText font fallback chain as the screen (CJK, style, complex
    text).

  Output
    Every finished page is JPEG-encoded and appended to a multi-page PDF
    built with FCL-PDF (fpdf, already compiled for OHOS by FPC).  DoEndDoc
    saves the PDF under $HOME/print/wlprint_<id>.pdf and hands it to ArkTS
    through libwlhost.so's wlhost_print_submit export, which shows the OHOS
    system print UI (print.print).  Print job results come back asynchronously
    through the system state queue (kind "print", pushed by the host's
    printResult NAPI) and are reported through OnPrintJobResult.

  Registration
    initialization assigns the global Printer := TOHOSPrinter.Create. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, Printers, Graphics, LCLType, LCLProc,
  IntfGraphics, FPImage, GraphType, LazCanvas, customdrawnwaylandfont,
  fppdf, lcl_ohos_system;

type
  TPrintJobResultEvent = procedure(AJobId: Integer; const AState,
    AError: string) of object;

  TOHOSPrinter = class;

  { TCanvas for the printer: draws on a page bitmap at printer DPI. }
  TOHOSPrinterCanvas = class(TFilePrinterCanvas)
  private
    FPageImage: TLazIntfImage;
    FPageCanvas: TLazCanvas;
    FPageClosed: Boolean;
    function GetOHOSPrinter: TOHOSPrinter;
    procedure AllocPage;
    procedure FreePageBuffer;
    function DPI: Integer;
    procedure ResolveFont(out ABasePath: string; out APointSize: Integer;
      out AStyle: TWlFontStyle; out AColor: TFPColor);
    function LineHeightFor(ABasePath: string; APointSize: Integer;
      const AStyle: TWlFontStyle): Integer;
    function AscentFor(ABasePath: string; APointSize: Integer;
      const AStyle: TWlFontStyle): Integer;
    function MeasureWidth(ABasePath: string; APointSize: Integer;
      const AStyle: TWlFontStyle; const AText: string): Integer;
    procedure DrawTextBaseline(const AText: string; X, YBaseline: Integer;
      ABasePath: string; APointSize: Integer; const AStyle: TWlFontStyle;
      AColor: TFPColor);
    procedure FillRectWithBrush(const ARect: TRect);
    procedure WrapParagraph(const AParagraph: string; ABasePath: string;
      APointSize: Integer; const AStyle: TWlFontStyle; AMaxWidth: Integer;
      ALines: TStrings);
    function FitLineWithEllipsis(const ALine: string; ABasePath: string;
      APointSize: Integer; const AStyle: TWlFontStyle; AMaxWidth: Integer): string;
    procedure AppendTextLines(ALines: TStringList; const AParagraph,
      ABasePath: string; APointSize: Integer; const AStyle: TWlFontStyle;
      AMaxWidth: Integer; AWordBreak, AEndEllipsis: Boolean);
  protected
    procedure CreateHandle; override;
    procedure RealizeAntialiasing; override;
  public
    constructor Create(APrinter: TPrinter); override;
    destructor Destroy; override;
    procedure BeginPage; override;
    procedure EndPage; override;
    procedure TextOut(X, Y: Integer; const Text: string); override;
    procedure TextRect(ARect: TRect; X, Y: Integer; const Text: string;
      const Style: TTextStyle); override;
    function TextExtent(const Text: string): TSize; override;
    function GetTextMetrics(out TM: TLCLTextMetric): Boolean; override;
    property PageImage: TLazIntfImage read FPageImage;
  end;

  TOHOSPrintJob = record
    JobId: Integer;
    Path: string;
    Title: string;
    Pages: Integer;
    State: string;
    Error: string;
  end;

  { TPrinter implementation for OHOS. }
  TOHOSPrinter = class(TPrinter)
  private
    FPDF: TPDFDocument;
    FSection: TPDFSection;
    FDPI: Integer;
    FJPEGQuality: Integer;
    FPaperName: string;
    FCustomPaper: Boolean;
    FCustomPaperRect: TPaperRect;
    FCopies: Integer;
    FOrientation: TPrinterOrientation;
    FDuplexMode: Integer;       // 0 = none, 1 = long edge, 2 = short edge
    FColorMode: Integer;        // 0 = monochrome, 1 = color
    FPageFrom: Integer;         // 0 = first page
    FPageTo: Integer;           // 0 = last page
    FPageCount: Integer;
    FCurrentJobId: Integer;
    FCurrentJobPath: string;
    FLastPageError: string;
    FAborted: Boolean;
    FJobs: array of TOHOSPrintJob;
    FLastJobId: Integer;
    FOnPrintJobResult: TPrintJobResultEvent;
    function NewJobId: Integer;
    function FindJob(AJobId: Integer): Integer;
    procedure AddJob(AJobId: Integer; const APath, ATitle: string; APages: Integer);
    procedure UpdateJobState(AJobId: Integer; const AState, AError: string;
      ANotify: Boolean);
    procedure HandlePrintResult(const AResult: TWLPrintJobResult);
    function BuildSubmitJson(AJobId: Integer; const ATitle, APath: string): string;
  protected
    function DoGetDefaultCanvasClass: TPrinterCanvasRef; override;
    procedure DoBeginDoc; override;
    procedure DoEndDoc(aAborted: Boolean); override;
    procedure DoAbort; override;
    procedure DoResetPrintersList; override;
    procedure DoEnumPrinters(Lst: TStrings); override;
    procedure DoEnumPapers(Lst: TStrings); override;
    function DoSetPrinter(aName: string): Integer; override;
    function DoGetCopies: Integer; override;
    procedure DoSetCopies(aValue: Integer); override;
    function DoGetOrientation: TPrinterOrientation; override;
    procedure DoSetOrientation(aValue: TPrinterOrientation); override;
    function DoGetDefaultPaperName: string; override;
    function DoGetPaperName: string; override;
    procedure DoSetPaperName(aName: string); override;
    function DoGetPaperRect(aName: string; var aPaperRc: TPaperRect): Integer; override;
    function DoSetPaperRect(aPaperRc: TPaperRect): Boolean; override;
    function DoGetPrinterState: TPrinterState; override;
    function GetXDPI: Integer; override;
    function GetYDPI: Integer; override;
    function GetCanPrint: Boolean; override;
    function GetPrinterType: TPrinterType; override;
    procedure RawModeChanging; override;
    procedure DoDestroy; override;
  public
    constructor Create; override;
    function Write(const Buffer; Count: Integer; out Written: Integer): Boolean; override;
    procedure AppendPageImage(AImage: TLazIntfImage);
    property ResolutionDPI: Integer read FDPI write FDPI;
    property JPEGQuality: Integer read FJPEGQuality write FJPEGQuality;
    property DuplexMode: Integer read FDuplexMode write FDuplexMode;
    property ColorMode: Integer read FColorMode write FColorMode;
    property PageFrom: Integer read FPageFrom write FPageFrom;
    property PageTo: Integer read FPageTo write FPageTo;
    property LastJobId: Integer read FLastJobId;
    property OnPrintJobResult: TPrintJobResultEvent read FOnPrintJobResult
      write FOnPrintJobResult;
    function JobState(AJobId: Integer; out AState, AError: string): Boolean;
  end;

var
  { Default page resolution used for new jobs.  Set before Printer.BeginDoc
    (300 DPI A4 is about 2479x3508 px / 35 MB per page). }
  OHOSPrintDefaultDPI: Integer = 300;
  OHOSPrintDefaultJPEGQuality: Integer = 88;

implementation

uses
  StrUtils, FPWriteJPEG, LazFreeTypeIntfDrawer, customdrawnint,
  lcl_ohos_bridge;

const
  OHOSPrintDirName = 'print';
  OHOSPrintFilePrefix = 'wlprint_';
  OHOSPrintMaxPixels = 120 * 1000 * 1000;   // 120 MPix guard (about 480 MB RGBA)
  OHOSPrintMaxPages = 999;

type
  TPaperDef = record
    Name: string;
    Wpt: Integer;
    Hpt: Integer;
  end;

const
  OHOSPapers: array[0..2] of TPaperDef = (
    (Name: 'A4';     Wpt: 595; Hpt: 842),
    (Name: 'Letter'; Wpt: 612; Hpt: 792),
    (Name: 'Legal';  Wpt: 612; Hpt: 1008)
  );

var
  GJobSeq: Integer = 0;

function FindPaperIndex(const AName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(OHOSPapers) do
    if SameText(Trim(AName), OHOSPapers[I].Name) then
      Exit(I);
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
      #8:  Result := Result + '\b';
      #9:  Result := Result + '\t';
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

function GetPrintDir: string;
var
  Base: string;
begin
  Base := OHOSBridgeGetUserDir(0);
  if Base = '' then
    Base := GetEnvironmentVariable('HOME');
  if Base = '' then
    Base := GetEnvironmentVariable('TMPDIR');
  if Base = '' then
    Base := '/tmp';
  Result := IncludeTrailingPathDelimiter(Base) + OHOSPrintDirName;
  if not DirectoryExists(Result) then
    ForceDirectories(Result);
end;

{ Remove print PDFs left over by a previous process. }
procedure CleanupStalePrintFiles;
var
  Dir, Pattern, Full: string;
  SR: TSearchRec;
begin
  try
    Dir := GetPrintDir;
    Pattern := IncludeTrailingPathDelimiter(Dir) + OHOSPrintFilePrefix + '*.pdf';
    if FindFirst(Pattern, faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Attr and faDirectory) = 0 then
        begin
          Full := IncludeTrailingPathDelimiter(Dir) + SR.Name;
          DeleteFile(Full);
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  except
  end;
end;

procedure Diag(const S: string);
begin
  WLSystemDiag('print: ' + S);
end;

{ ==================================================================== }
{ TOHOSPrinterCanvas                                                    }
{ ==================================================================== }

constructor TOHOSPrinterCanvas.Create(APrinter: TPrinter);
begin
  inherited Create(APrinter);
  FPageImage := nil;
  FPageCanvas := nil;
  FPageClosed := True;
end;

destructor TOHOSPrinterCanvas.Destroy;
begin
  FreePageBuffer;
  inherited Destroy;
end;

function TOHOSPrinterCanvas.GetOHOSPrinter: TOHOSPrinter;
begin
  if Assigned(Printer) and (Printer is TOHOSPrinter) then
    Result := TOHOSPrinter(Printer)
  else
    Result := nil;
end;

function TOHOSPrinterCanvas.DPI: Integer;
var
  P: TOHOSPrinter;
begin
  P := GetOHOSPrinter;
  if (P <> nil) and (P.ResolutionDPI > 0) then
    Result := P.ResolutionDPI
  else
    Result := OHOSPrintDefaultDPI;
end;

procedure TOHOSPrinterCanvas.AllocPage;
var
  W, H: Integer;
  Raw: TRawImage;
  PS: TPaperSize;
  P: TOHOSPrinter;
begin
  if FPageCanvas <> nil then Exit;
  P := GetOHOSPrinter;
  if P = nil then
    raise EPrinter.Create('TOHOSPrinterCanvas requires TOHOSPrinter');
  if Assigned(Printer) then
  begin
    PS := Printer.PaperSize;
    W := PS.Width;
    H := PS.Height;
  end
  else
  begin
    W := 0;
    H := 0;
  end;
  if (W < 1) or (H < 1) then
  begin
    W := Round(210.0 / 25.4 * DPI);
    H := Round(297.0 / 25.4 * DPI);
  end;
  if (W > 20000) or (H > 20000) or (Int64(W) * H > OHOSPrintMaxPixels) then
    raise EPrinter.CreateFmt('Print page too large at %d DPI (%dx%d px)',
      [DPI, W, H]);

  Raw.Init;
  Raw.Description.Init_BPP32_A8R8G8B8_BIO_TTB(W, H);
  Raw.CreateData(True);
  if (Raw.Data <> nil) and (Raw.DataSize > 0) then
    FillChar(Raw.Data^, Raw.DataSize, $FF);   // opaque white page
  FPageImage := TLazIntfImage.Create(W, H);
  FPageImage.SetRawImage(Raw, True);
  FPageCanvas := TLazCanvas.Create(FPageImage);
  FPageCanvas.ImageFormat := clfARGB32;
  FPageCanvas.Clipping := False;
end;

procedure TOHOSPrinterCanvas.FreePageBuffer;
begin
  if HandleAllocated then
    Handle := 0;                 // DeselectHandles + clears csHandleValid
  FreeAndNil(FPageCanvas);
  FreeAndNil(FPageImage);
end;

procedure TOHOSPrinterCanvas.CreateHandle;
begin
  if FPageCanvas = nil then
    AllocPage;
  SetHandle(HDC(FPageCanvas));
end;

procedure TOHOSPrinterCanvas.RealizeAntialiasing;
begin
  // Deliberately empty: the page TLazCanvas keeps the widgetset defaults.
end;

procedure TOHOSPrinterCanvas.BeginPage;
begin
  inherited BeginPage;
  // Drop any buffer left over from an abandoned page, then start clean.
  if HandleAllocated then
    Handle := 0;
  FreePageBuffer;
  FPageClosed := False;
end;

procedure TOHOSPrinterCanvas.EndPage;
var
  P: TOHOSPrinter;
  Img: TLazIntfImage;
begin
  if FPageClosed then Exit;
  FPageClosed := True;
  P := GetOHOSPrinter;
  if P = nil then
  begin
    FreePageBuffer;
    Exit;
  end;
  // Always emit one page per BeginPage/EndPage pair, even a blank page.
  if FPageCanvas = nil then
  begin
    try
      AllocPage;
    except
      on E: Exception do
      begin
        Diag('AllocPage failed: ' + E.Message);
        if P.FLastPageError = '' then
          P.FLastPageError := E.Message;
        FreePageBuffer;
        Exit;
      end;
    end;
  end;
  if HandleAllocated then
    Handle := 0;
  Img := FPageImage;
  FPageImage := nil;
  FreeAndNil(FPageCanvas);
  try
    if not P.FAborted then
      P.AppendPageImage(Img);
  finally
    Img.Free;
  end;
end;

procedure TOHOSPrinterCanvas.ResolveFont(out ABasePath: string;
  out APointSize: Integer; out AStyle: TWlFontStyle; out AColor: TFPColor);
var
  F: TFont;
  LF: TLogFont;
  Pitch: TWlFontPitch;
begin
  F := Font;
  APointSize := Abs(F.Size);
  if APointSize <= 0 then
    APointSize := 10;

  FillChar(LF, SizeOf(LF), 0);
  if F.Name <> '' then
    StrLCopy(LF.lfFaceName, PChar(F.Name), LF_FACESIZE - 1);
  if fsBold in F.Style then
    LF.lfWeight := FW_BOLD
  else
    LF.lfWeight := FW_NORMAL;
  if fsItalic in F.Style then LF.lfItalic := 1;
  if fsUnderline in F.Style then LF.lfUnderline := 1;
  if fsStrikeOut in F.Style then LF.lfStrikeOut := 1;
  case F.Pitch of
    fpFixed:
      begin
        Pitch := wfpFixed;
        LF.lfPitchAndFamily := 1;
      end;
    fpVariable:
      begin
        Pitch := wfpVariable;
        LF.lfPitchAndFamily := 2;
      end;
  else
    Pitch := wfpDefault;
  end;

  AStyle := WlMakeStyle(fsBold in F.Style, fsItalic in F.Style, Pitch,
    fsUnderline in F.Style, fsStrikeOut in F.Style);
  ABasePath := CDWidgetSet.BackendGetFontPath(LF, F.Name);
  if ABasePath = '' then
    ABasePath := F.Name;
  AColor := TColorToFPColor(TColorRef(ColorToRGB(F.Color)));
end;

function TOHOSPrinterCanvas.LineHeightFor(ABasePath: string;
  APointSize: Integer; const AStyle: TWlFontStyle): Integer;
var
  A, D: Single;
begin
  A := WlFontAscent(ABasePath, APointSize, DPI, AStyle);
  D := WlFontDescent(ABasePath, APointSize, DPI, AStyle);
  Result := Round(A + D);
  if Result <= 0 then
    Result := Max(1, Round(APointSize * DPI / 72.0 * 1.2));
end;

function TOHOSPrinterCanvas.AscentFor(ABasePath: string;
  APointSize: Integer; const AStyle: TWlFontStyle): Integer;
begin
  Result := Round(WlFontAscent(ABasePath, APointSize, DPI, AStyle));
  if Result <= 0 then
    Result := Round(APointSize * DPI / 72.0 * 0.8);
end;

function TOHOSPrinterCanvas.MeasureWidth(ABasePath: string;
  APointSize: Integer; const AStyle: TWlFontStyle; const AText: string): Integer;
begin
  if AText = '' then
    Exit(0);
  Result := Round(WlTextWidth(ABasePath, APointSize, DPI, AText, AStyle));
  if Result < 0 then
    Result := 0;
end;

procedure TOHOSPrinterCanvas.DrawTextBaseline(const AText: string;
  X, YBaseline: Integer; ABasePath: string; APointSize: Integer;
  const AStyle: TWlFontStyle; AColor: TFPColor);
var
  Drawer: TIntfFreeTypeDrawer;
begin
  if (AText = '') or (FPageImage = nil) then Exit;
  Drawer := TIntfFreeTypeDrawer.Create(FPageImage);
  try
    WlDrawText(Drawer, X, YBaseline, AText, ABasePath, APointSize, DPI,
      AColor, AStyle);
  finally
    Drawer.Free;
  end;
end;

procedure TOHOSPrinterCanvas.FillRectWithBrush(const ARect: TRect);
begin
  if FPageCanvas = nil then Exit;
  FPageCanvas.SaveState;
  try
    FPageCanvas.Brush.Style := bsSolid;
    FPageCanvas.Brush.FPColor :=
      TColorToFPColor(TColorRef(ColorToRGB(Brush.Color)));
    FPageCanvas.Pen.Style := psClear;
    FPageCanvas.Rectangle(ARect);
  finally
    FPageCanvas.RestoreState(-1);
  end;
end;

{ Split a paragraph (no CR/LF inside) into lines fitting AMaxWidth. }
procedure TOHOSPrinterCanvas.WrapParagraph(const AParagraph: string;
  ABasePath: string; APointSize: Integer; const AStyle: TWlFontStyle;
  AMaxWidth: Integer; ALines: TStrings);
var
  S, Cur, Word, Chunk: string;
  I, J, N, W, Cut: Integer;

  procedure FlushCur;
  begin
    if Cur <> '' then
    begin
      ALines.Add(Cur);
      Cur := '';
    end;
  end;

  function Fits(const AText: string): Boolean;
  begin
    Result := MeasureWidth(ABasePath, APointSize, AStyle, AText) <= AMaxWidth;
  end;

begin
  if AParagraph = '' then
  begin
    ALines.Add('');
    Exit;
  end;
  if AMaxWidth <= 0 then
  begin
    ALines.Add(AParagraph);
    Exit;
  end;
  S := AParagraph;
  Cur := '';
  I := 1;
  N := Length(S);
  while I <= N do
  begin
    // Read one chunk: a run of non-space characters (word) or a single space.
    if S[I] = ' ' then
    begin
      Chunk := ' ';
      Inc(I);
      if Cur = '' then
        Continue;                      // no leading spaces on a wrapped line
    end
    else
    begin
      J := I;
      while (J <= N) and (S[J] <> ' ') do
        Inc(J);
      Chunk := Copy(S, I, J - I);
      I := J;
    end;

    if Fits(Cur + Chunk) then
    begin
      Cur := Cur + Chunk;
      Continue;
    end;

    // The chunk does not fit on the current line.
    if Cur <> '' then
    begin
      // Keep trailing spaces out of the wrapped line.
      while (Cur <> '') and (Cur[Length(Cur)] = ' ') do
        Delete(Cur, Length(Cur), 1);
      FlushCur;
      if Chunk = ' ' then
        Continue;
    end;

    // Chunk alone is still too wide: break it by characters.
    Word := Chunk;
    while Word <> '' do
    begin
      if Fits(Cur + Word) then
      begin
        Cur := Cur + Word;
        Break;
      end;
      // Binary search the longest prefix that fits with Cur.
      Cut := 0;
      for J := Length(Word) downto 1 do
      begin
        if Fits(Cur + Copy(Word, 1, J)) then
        begin
          Cut := J;
          Break;
        end;
      end;
      if Cut <= 0 then
      begin
        if Cur <> '' then
        begin
          FlushCur;
          Continue;                    // retry the whole word on the new line
        end;
        // A single glyph wider than the whole line: force progress.
        Cut := 1;
      end;
      Cur := Cur + Copy(Word, 1, Cut);
      FlushCur;
      Delete(Word, 1, Cut);
    end;
  end;
  FlushCur;
  if ALines.Count = 0 then
    ALines.Add('');
end;

function TOHOSPrinterCanvas.FitLineWithEllipsis(const ALine: string;
  ABasePath: string; APointSize: Integer; const AStyle: TWlFontStyle;
  AMaxWidth: Integer): string;
const
  Ellipsis = '...';
var
  J: Integer;
begin
  Result := ALine;
  if (ALine = '') or (AMaxWidth <= 0) then Exit;
  if MeasureWidth(ABasePath, APointSize, AStyle, ALine) <= AMaxWidth then
    Exit;
  for J := Length(ALine) downto 0 do
  begin
    Result := Copy(ALine, 1, J) + Ellipsis;
    if MeasureWidth(ABasePath, APointSize, AStyle, Result) <= AMaxWidth then
      Exit;
  end;
  Result := Ellipsis;
end;

procedure TOHOSPrinterCanvas.TextOut(X, Y: Integer; const Text: string);
var
  BasePath: string;
  PtSize, Asc, W: Integer;
  FStyle: TWlFontStyle;
  AColor: TFPColor;
  S: string;
  I: Integer;
begin
  if Text = '' then Exit;
  Changing;                        // raises when Printer is not printing
  RequiredState([csHandleValid, csFontValid]);
  if FPageImage = nil then Exit;
  ResolveFont(BasePath, PtSize, FStyle, AColor);
  S := Text;
  // TextOut draws a single line; Ctrl characters become spaces.
  for I := 1 to Length(S) do
    if S[I] in [#0..#31] then
      S[I] := ' ';
  Asc := AscentFor(BasePath, PtSize, FStyle);
  DrawTextBaseline(S,
    X + FPageCanvas.WindowOrg.X + FPageCanvas.BaseWindowOrg.X,
    Y + FPageCanvas.WindowOrg.Y + FPageCanvas.BaseWindowOrg.Y + Asc,
    BasePath, PtSize, FStyle, AColor);
  W := MeasureWidth(BasePath, PtSize, FStyle, S);
  MoveTo(X + W, Y);
  Changed;
end;

procedure TOHOSPrinterCanvas.AppendTextLines(ALines: TStringList;
  const AParagraph, ABasePath: string; APointSize: Integer;
  const AStyle: TWlFontStyle; AMaxWidth: Integer; AWordBreak,
  AEndEllipsis: Boolean);
var
  S, OneLine: string;
  K: Integer;
  Tmp: TStringList;
begin
  if AWordBreak then
  begin
    Tmp := TStringList.Create;
    try
      WrapParagraph(AParagraph, ABasePath, APointSize, AStyle, AMaxWidth, Tmp);
      for K := 0 to Tmp.Count - 1 do
        ALines.Add(Tmp[K]);
    finally
      Tmp.Free;
    end;
    Exit;
  end;

  OneLine := AParagraph;
  if MeasureWidth(ABasePath, APointSize, AStyle, OneLine) > AMaxWidth then
  begin
    if AEndEllipsis then
      OneLine := FitLineWithEllipsis(OneLine, ABasePath, APointSize, AStyle, AMaxWidth)
    else
    begin
      // Trim the tail so the line stays inside the rectangle.
      for K := Length(OneLine) downto 0 do
        if MeasureWidth(ABasePath, APointSize, AStyle, Copy(OneLine, 1, K)) <= AMaxWidth then
        begin
          OneLine := Copy(OneLine, 1, K);
          Break;
        end;
    end;
  end;
  ALines.Add(OneLine);
end;

procedure TOHOSPrinterCanvas.TextRect(ARect: TRect; X, Y: Integer;
  const Text: string; const Style: TTextStyle);
var
  BasePath, Para, OneLine, S: string;
  PtSize, LH, Asc, MaxW, MaxH, TotalH, Y0, LineTop, LineW, DrawX: Integer;
  FStyle: TWlFontStyle;
  AColor: TFPColor;
  Lines: TStringList;
  I, Start: Integer;
  WantWrap: Boolean;
begin
  Changing;
  RequiredState([csHandleValid, csFontValid, csBrushValid]);
  if (ARect.Right <= ARect.Left) or (ARect.Bottom <= ARect.Top) then Exit;

  if Style.Opaque then
    FillRectWithBrush(ARect);

  MaxW := ARect.Right - ARect.Left;
  MaxH := ARect.Bottom - ARect.Top;
  if Text = '' then
  begin
    Changed;
    Exit;
  end;

  ResolveFont(BasePath, PtSize, FStyle, AColor);
  LH := LineHeightFor(BasePath, PtSize, FStyle);
  Asc := AscentFor(BasePath, PtSize, FStyle);
  WantWrap := Style.WordBreak and (not Style.SingleLine);

  Lines := TStringList.Create;
  try
    S := Text;
    if Style.SingleLine then
    begin
      // Line breaks are not processed in single-line mode.
      for I := 1 to Length(S) do
        if S[I] in [#10, #13] then
          S[I] := ' ';
      AppendTextLines(Lines, S, BasePath, PtSize, FStyle, MaxW, WantWrap,
        Style.EndEllipsis);
    end
    else
    begin
      // Normalize CRLF / CR to LF and split into paragraphs.
      S := StringReplace(S, #13#10, #10, [rfReplaceAll]);
      S := StringReplace(S, #13, #10, [rfReplaceAll]);
      Start := 1;
      for I := 1 to Length(S) + 1 do
        if (I > Length(S)) or (S[I] = #10) then
        begin
          Para := Copy(S, Start, I - Start);
          if (I > Length(S)) and (Start > Length(S)) and (Lines.Count > 0) then
            Break;
          AppendTextLines(Lines, Para, BasePath, PtSize, FStyle, MaxW, WantWrap,
            Style.EndEllipsis);
          Start := I + 1;
        end;
    end;

    TotalH := Lines.Count * LH;
    case Style.Layout of
      tlCenter: Y0 := ARect.Top + (MaxH - TotalH) div 2;
      tlBottom: Y0 := ARect.Bottom - TotalH;
    else
      Y0 := ARect.Top;
    end;

    for I := 0 to Lines.Count - 1 do
    begin
      LineTop := Y0 + I * LH;
      if LineTop + LH <= ARect.Top then Continue;
      if LineTop >= ARect.Bottom then Break;
      OneLine := Lines[I];
      if OneLine = '' then Continue;
      LineW := MeasureWidth(BasePath, PtSize, FStyle, OneLine);
      case Style.Alignment of
        taCenter: DrawX := ARect.Left + (MaxW - LineW) div 2;
        taRightJustify: DrawX := ARect.Right - LineW;
      else
        DrawX := ARect.Left;
      end;
      if DrawX < ARect.Left then
        DrawX := ARect.Left;
      DrawTextBaseline(OneLine, DrawX, LineTop + Asc, BasePath, PtSize, FStyle,
        AColor);
    end;
  finally
    Lines.Free;
  end;
  Changed;
end;

function TOHOSPrinterCanvas.TextExtent(const Text: string): TSize;
var
  BasePath, S, Para: string;
  PtSize, LH, MaxW, W, I, Start: Integer;
  FStyle: TWlFontStyle;
  AColor: TFPColor;
  LineCount: Integer;
begin
  Result.cX := 0;
  Result.cY := 0;
  if Text = '' then Exit;
  ResolveFont(BasePath, PtSize, FStyle, AColor);
  LH := LineHeightFor(BasePath, PtSize, FStyle);
  S := StringReplace(Text, #13#10, #10, [rfReplaceAll]);
  S := StringReplace(S, #13, #10, [rfReplaceAll]);
  MaxW := 0;
  LineCount := 0;
  Start := 1;
  for I := 1 to Length(S) + 1 do
    if (I > Length(S)) or (S[I] = #10) then
    begin
      Para := Copy(S, Start, I - Start);
      if (I > Length(S)) and (Start > Length(S)) and (LineCount > 0) then
        Break;
      W := MeasureWidth(BasePath, PtSize, FStyle, Para);
      if W > MaxW then MaxW := W;
      Inc(LineCount);
      Start := I + 1;
    end;
  if LineCount < 1 then LineCount := 1;
  Result.cX := MaxW;
  Result.cY := LH * LineCount;
end;

function TOHOSPrinterCanvas.GetTextMetrics(out TM: TLCLTextMetric): Boolean;
var
  BasePath: string;
  PtSize, Asc, Desc: Integer;
  FStyle: TWlFontStyle;
  AColor: TFPColor;
begin
  FillChar(TM, SizeOf(TM), 0);
  ResolveFont(BasePath, PtSize, FStyle, AColor);
  Asc := AscentFor(BasePath, PtSize, FStyle);
  Desc := Round(WlFontDescent(BasePath, PtSize, DPI, FStyle));
  if Desc < 0 then Desc := 0;
  TM.Ascender := Asc;
  TM.Descender := Desc;
  TM.Height := Asc + Desc;
  if TM.Height <= 0 then
    TM.Height := Max(1, Round(PtSize * DPI / 72.0 * 1.2));
  Result := True;
end;

{ ==================================================================== }
{ TOHOSPrinter                                                          }
{ ==================================================================== }

constructor TOHOSPrinter.Create;
begin
  inherited Create;
  FDPI := OHOSPrintDefaultDPI;
  if FDPI < 72 then FDPI := 72;
  FJPEGQuality := OHOSPrintDefaultJPEGQuality;
  if (FJPEGQuality < 1) or (FJPEGQuality > 100) then FJPEGQuality := 85;
  FPaperName := 'A4';
  FCustomPaper := False;
  FCopies := 1;
  FOrientation := poPortrait;
  FDuplexMode := 0;
  FColorMode := 1;
  FPageFrom := 0;
  FPageTo := 0;
  FLastJobId := 0;
  Inc(GJobSeq, 0);
end;

procedure TOHOSPrinter.DoDestroy;
begin
  FreeAndNil(FPDF);
  FSection := nil;
  SetLength(FJobs, 0);
  inherited DoDestroy;
end;

function TOHOSPrinter.DoGetDefaultCanvasClass: TPrinterCanvasRef;
begin
  Result := TOHOSPrinterCanvas;
end;

function TOHOSPrinter.GetXDPI: Integer;
begin
  Result := FDPI;
end;

function TOHOSPrinter.GetYDPI: Integer;
begin
  Result := FDPI;
end;

function TOHOSPrinter.GetCanPrint: Boolean;
begin
  Result := True;
end;

function TOHOSPrinter.GetPrinterType: TPrinterType;
begin
  Result := ptLocal;
end;

function TOHOSPrinter.DoGetCopies: Integer;
begin
  Result := FCopies;
  if Result < 1 then Result := 1;
end;

procedure TOHOSPrinter.DoSetCopies(aValue: Integer);
begin
  if aValue < 1 then aValue := 1;
  if aValue > 9999 then aValue := 9999;
  FCopies := aValue;
end;

function TOHOSPrinter.DoGetOrientation: TPrinterOrientation;
begin
  Result := FOrientation;
end;

procedure TOHOSPrinter.DoSetOrientation(aValue: TPrinterOrientation);
begin
  FOrientation := aValue;
end;

function TOHOSPrinter.DoGetDefaultPaperName: string;
begin
  Result := 'A4';
end;

function TOHOSPrinter.DoGetPaperName: string;
begin
  Result := FPaperName;
end;

procedure TOHOSPrinter.DoSetPaperName(aName: string);
var
  Idx: Integer;
begin
  Idx := FindPaperIndex(aName);
  if Idx >= 0 then
  begin
    FPaperName := OHOSPapers[Idx].Name;
    FCustomPaper := False;
  end;
end;

function TOHOSPrinter.DoGetPaperRect(aName: string;
  var aPaperRc: TPaperRect): Integer;
var
  Idx, W, H, Tmp: Integer;
begin
  Result := -1;
  FillChar(aPaperRc, SizeOf(aPaperRc), 0);
  if FCustomPaper then
  begin
    aPaperRc := FCustomPaperRect;
    if (aPaperRc.PhysicalRect.Right <= aPaperRc.PhysicalRect.Left) or
       (aPaperRc.PhysicalRect.Bottom <= aPaperRc.PhysicalRect.Top) then
      aPaperRc.PhysicalRect := Rect(0, 0, Round(210.0 / 25.4 * FDPI),
        Round(297.0 / 25.4 * FDPI));
    if (aPaperRc.WorkRect.Right <= aPaperRc.WorkRect.Left) or
       (aPaperRc.WorkRect.Bottom <= aPaperRc.WorkRect.Top) then
      aPaperRc.WorkRect := aPaperRc.PhysicalRect;
    Exit(1);
  end;
  Idx := FindPaperIndex(aName);
  if Idx < 0 then
    Exit(-1);
  W := Round(OHOSPapers[Idx].Wpt * FDPI / 72.0);
  H := Round(OHOSPapers[Idx].Hpt * FDPI / 72.0);
  if FOrientation in [poLandscape, poReverseLandscape] then
  begin
    Tmp := W;
    W := H;
    H := Tmp;
  end;
  if W < 1 then W := 1;
  if H < 1 then H := 1;
  aPaperRc.PhysicalRect := Rect(0, 0, W, H);
  aPaperRc.WorkRect := aPaperRc.PhysicalRect;
  Result := 1;
end;

function TOHOSPrinter.DoSetPaperRect(aPaperRc: TPaperRect): Boolean;
begin
  FCustomPaper := True;
  FCustomPaperRect := aPaperRc;
  Result := True;
end;

procedure TOHOSPrinter.DoEnumPapers(Lst: TStrings);
var
  I: Integer;
begin
  Lst.Clear;
  for I := 0 to High(OHOSPapers) do
    Lst.Add(OHOSPapers[I].Name);
end;

procedure TOHOSPrinter.DoResetPrintersList;
begin
  // Clear pfPrintersValid in TPrinter so TPrinter.Refresh() re-enumerates
  // the list instead of leaving an empty Printers (which made PageWidth /
  // PageHeight return 0 and PrinterIndex -1 after Refresh).
  inherited DoResetPrintersList;
end;

procedure TOHOSPrinter.DoEnumPrinters(Lst: TStrings);
var
  I: Integer;
  E: TWLPrinterEntry;
  Name: string;
begin
  Lst.Clear;
  if WLSystemState.Printer.Count > 0 then
    for I := 0 to WLSystemState.Printer.Count - 1 do
      if WLSystemGetPrinter(I, E) then
      begin
        Name := Trim(E.Name);
        if Name = '' then Name := Trim(E.Id);
        if Name = '' then Name := 'Printer ' + IntToStr(I + 1);
        Lst.Add(Name);
      end;
  // The OHOS print flow always ends in the system print dialog; expose a
  // placeholder entry when the collector has no printers yet (or none are
  // configured) so TPrinter.Copies / PageWidth keep working.
  if Lst.Count = 0 then
    Lst.Add('OHOS Print (system dialog)');
end;

function TOHOSPrinter.DoSetPrinter(aName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (aName = '') or (aName = '*') then
  begin
    if Printers.Count > 0 then
      Result := 0;
    Exit;
  end;
  for I := 0 to Printers.Count - 1 do
    if SameText(Printers[I], aName) then
      Exit(I);
  // Unknown name: keep the first entry as the active selection.
  if Printers.Count > 0 then
    Result := 0;
end;

function TOHOSPrinter.DoGetPrinterState: TPrinterState;
var
  I, Sel: Integer;
  E: TWLPrinterEntry;
begin
  Result := psNoDefine;
  Sel := PrinterIndex;
  if Sel < 0 then Exit;
  if (Sel < WLSystemState.Printer.Count) and WLSystemGetPrinter(Sel, E) then
  begin
    if E.Status = 'idle' then
      Result := psReady
    else if E.Status = 'busy' then
      Result := psPrinting
    else if E.Status = 'unavailable' then
      Result := psStopped;
  end;
end;

procedure TOHOSPrinter.RawModeChanging;
begin
  inherited RawModeChanging;
  if not RawMode then
    raise EPrinter.Create('RawMode is not supported by the OHOS print backend');
end;

function TOHOSPrinter.Write(const Buffer; Count: Integer;
  out Written: Integer): Boolean;
begin
  Written := 0;
  Result := False;
  raise EPrinter.Create('RawMode is not supported by the OHOS print backend');
end;

procedure TOHOSPrinter.DoAbort;
begin
  FAborted := True;
end;

function TOHOSPrinter.NewJobId: Integer;
var
  V: Int64;
begin
  Inc(GJobSeq);
  if GJobSeq <= 0 then GJobSeq := 1;
  // Positive 31-bit id; mixes the tick count so ids differ across processes.
  V := ((Int64(GetTickCount64) and $FFFFF) * 1024 + (GJobSeq and $3FF)) and $7FFFFFFF;
  if V <= 0 then V := GJobSeq;
  Result := Integer(V);
end;

function TOHOSPrinter.FindJob(AJobId: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FJobs) do
    if FJobs[I].JobId = AJobId then
      Exit(I);
end;

procedure TOHOSPrinter.AddJob(AJobId: Integer; const APath, ATitle: string;
  APages: Integer);
const
  MaxJobs = 16;
var
  N, I: Integer;
begin
  I := FindJob(AJobId);
  if I < 0 then
  begin
    if Length(FJobs) >= MaxJobs then
    begin
      // Drop the oldest finished entry, or the oldest entry.
      I := 0;
      for N := 0 to High(FJobs) do
        if FJobs[N].State <> 'submitted' then
        begin
          I := N;
          Break;
        end;
      if I <> High(FJobs) then
        Move(FJobs[I + 1], FJobs[I], (High(FJobs) - I) * SizeOf(TOHOSPrintJob));
      SetLength(FJobs, Length(FJobs) - 1);
    end;
    N := Length(FJobs);
    SetLength(FJobs, N + 1);
    I := N;
  end;
  FJobs[I].JobId := AJobId;
  FJobs[I].Path := APath;
  FJobs[I].Title := ATitle;
  FJobs[I].Pages := APages;
  FJobs[I].State := '';
  FJobs[I].Error := '';
end;

procedure TOHOSPrinter.UpdateJobState(AJobId: Integer; const AState,
  AError: string; ANotify: Boolean);
var
  I: Integer;
begin
  I := FindJob(AJobId);
  if I >= 0 then
  begin
    FJobs[I].State := AState;
    FJobs[I].Error := AError;
  end;
  FLastJobId := AJobId;
  if ANotify and Assigned(FOnPrintJobResult) then
    try
      FOnPrintJobResult(AJobId, AState, AError);
    except
      on E: Exception do
        Diag('OnPrintJobResult exception: ' + E.Message);
    end;
end;

function TOHOSPrinter.JobState(AJobId: Integer; out AState,
  AError: string): Boolean;
var
  I: Integer;
begin
  AState := '';
  AError := '';
  I := FindJob(AJobId);
  Result := I >= 0;
  if Result then
  begin
    AState := FJobs[I].State;
    AError := FJobs[I].Error;
  end;
end;

procedure TOHOSPrinter.HandlePrintResult(const AResult: TWLPrintJobResult);
var
  I: Integer;
  State, Err: string;
  Final: Boolean;
begin
  I := FindJob(AResult.JobId);
  if I < 0 then
  begin
    AddJob(AResult.JobId, '', '', 0);
    I := FindJob(AResult.JobId);
  end;
  State := AResult.State;
  if State = '' then
    State := 'unknown';
  Err := AResult.Error;
  if I >= 0 then
  begin
    FJobs[I].State := State;
    FJobs[I].Error := Err;
    Final := (State = 'succeed') or (State = 'fail') or (State = 'cancel') or
      (State = 'closed') or (State = 'error');
    if Final and (FJobs[I].Path <> '') then
    begin
      // The system print preview / job no longer needs the temporary PDF.
      if FileExists(FJobs[I].Path) then
        DeleteFile(FJobs[I].Path);
      FJobs[I].Path := '';
    end;
  end;
  Diag(Format('job %d -> %s%s', [AResult.JobId, State,
    IfThen(Err <> '', ' (' + Err + ')', '')]));
  UpdateJobState(AResult.JobId, State, Err, True);
end;

function TOHOSPrinter.BuildSubmitJson(AJobId: Integer; const ATitle,
  APath: string): string;
var
  DirMode, D, T: Integer;
  Paper: string;
begin
  case FOrientation of
    poLandscape, poReverseLandscape: DirMode := 2;
  else
    DirMode := 1;
  end;
  D := FDuplexMode;
  if (D < 0) or (D > 2) then D := 0;
  T := FColorMode;
  if (T <> 0) and (T <> 1) then T := 1;
  if FCustomPaper then
    Paper := ''
  else
    Paper := FPaperName;
  Result := '{"type":"printSubmit"' +
    ',"id":' + IntToStr(AJobId) +
    ',"title":"' + JsonEscape(ATitle) + '"' +
    ',"files":["' + JsonEscape(APath) + '"]' +
    ',"copies":' + IntToStr(Max(1, FCopies)) +
    ',"directionMode":' + IntToStr(DirMode) +
    ',"colorMode":' + IntToStr(T) +
    ',"duplexMode":' + IntToStr(D) +
    ',"pageFrom":' + IntToStr(Max(0, FPageFrom)) +
    ',"pageTo":' + IntToStr(Max(0, FPageTo)) +
    ',"paper":"' + JsonEscape(Paper) + '"}';
end;

procedure TOHOSPrinter.DoBeginDoc;
begin
  if FPDF <> nil then
    raise EPrinter.Create('DoBeginDoc called twice (missing EndDoc)');
  FPageCount := 0;
  FLastPageError := '';
  FAborted := False;
  FCurrentJobId := NewJobId;
  FCurrentJobPath := IncludeTrailingPathDelimiter(GetPrintDir) +
    OHOSPrintFilePrefix + FormatDateTime('yyyymmdd-hhnnss', Now) + '_' +
    IntToStr(FCurrentJobId) + '.pdf';
  FPDF := TPDFDocument.Create(nil);
  FPDF.Options := FPDF.Options + [poUseRawJPEG, poUTF16info];
  if Title <> '' then
    FPDF.Infos.Title := Title;
  FPDF.StartDocument;
  FSection := FPDF.Sections.AddSection;
end;

procedure TOHOSPrinter.AppendPageImage(AImage: TLazIntfImage);
var
  MS: TMemoryStream;
  Writer: TFPWriterJPEG;
  Idx: Integer;
  P: TPDFPage;
  PP: TPDFPaper;
  Wmm, Hmm: Double;
begin
  if (FPDF = nil) or (AImage = nil) then Exit;
  if FPageCount >= OHOSPrintMaxPages then
  begin
    if FLastPageError = '' then
      FLastPageError := 'too many pages';
    Exit;
  end;
  MS := nil;
  Writer := nil;
  try
    try
      MS := TMemoryStream.Create;
      Writer := TFPWriterJPEG.Create;
      Writer.CompressionQuality := FJPEGQuality;
      AImage.SaveToStream(MS, Writer);
      MS.Position := 0;
      if MS.Size <= 0 then
        raise EPrinter.Create('JPEG encoder produced no data');
      Idx := FPDF.Images.AddJPEGStream(MS, AImage.Width, AImage.Height);
    finally
      Writer.Free;
      MS.Free;
    end;

    P := FPDF.Pages.AddPage;
    P.UnitOfMeasure := uomMillimeters;
    PP := Default(TPDFPaper);
    PP.W := AImage.Width * 72.0 / FDPI;
    PP.H := AImage.Height * 72.0 / FDPI;
    P.Paper := PP;                 // custom size matching the page bitmap
    FSection.AddPage(P);
    Wmm := PP.W * 25.4 / 72.0;
    Hmm := PP.H * 25.4 / 72.0;
    P.DrawImage(0, 0, Wmm, Hmm, Idx);
    Inc(FPageCount);
  except
    on E: Exception do
    begin
      if FLastPageError = '' then
        FLastPageError := E.Message
      else
        FLastPageError := FLastPageError + '; ' + E.Message;
      Diag('append page failed: ' + E.Message);
    end;
  end;
end;

procedure TOHOSPrinter.DoEndDoc(aAborted: Boolean);
var
  Json, ErrMsg, Path: string;
  RC, JobId: Integer;
begin
  FAborted := FAborted or aAborted;
  if FPDF = nil then Exit;
  JobId := FCurrentJobId;
  Path := FCurrentJobPath;
  ErrMsg := FLastPageError;
  try
    if (not FAborted) and (ErrMsg = '') and (FPageCount > 0) then
    begin
      try
        FPDF.SaveToFile(Path);
        Json := BuildSubmitJson(JobId, Title, Path);
        RC := OHOSBridgePrintSubmit(Json);
        if RC <> 0 then
          ErrMsg := Format('host print submit failed (%d)', [RC]) +
            IfThen(RC = -100, ': libwlhost.so has no wlhost_print_submit export',
            IfThen(RC = -2, ': ArkTS window event callback not registered yet', ''));
      except
        on E: Exception do
          ErrMsg := E.Message;
      end;

      if ErrMsg = '' then
      begin
        AddJob(JobId, Path, Title, FPageCount);
        UpdateJobState(JobId, 'submitted', '', True);
        Diag(Format('submitted job=%d pages=%d dpi=%d path=%s',
          [JobId, FPageCount, FDPI, Path]));
      end
      else
      begin
        if FileExists(Path) then
          DeleteFile(Path);
        AddJob(JobId, '', Title, FPageCount);
        UpdateJobState(JobId, 'error', ErrMsg, True);
        Diag('EndDoc error: ' + ErrMsg);
      end;
    end;
  finally
    FreeAndNil(FPDF);
    FSection := nil;
    FPageCount := 0;
    FCurrentJobId := 0;
    FCurrentJobPath := '';
    FLastPageError := '';
    FAborted := False;
  end;
end;

initialization
  if Assigned(Printer) then
    Printer.Free;
  Printer := TOHOSPrinter.Create;
  WLSystemSetOnPrintResult(@TOHOSPrinter(Printer).HandlePrintResult);
  OHOSBridgeGetUserDir(0);          // warm the bridge directory helper
  CleanupStalePrintFiles;
finalization
  WLSystemSetOnPrintResult(nil);
  FreeAndNil(Printer);
end.
