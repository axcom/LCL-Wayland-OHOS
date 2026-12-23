{%MainUnit customdrawnint.pas}
{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }

{ Wayland-specific TCDWidgetSet winapi-shim methods.
  The generic customdrawnwinapi.inc covers most GDI-style operations
  (which target the abstract LazCanvas, not anything host-specific);
  this file fills in the host-specific operations and explicit
  fallbacks that the LCL expects per host. }

function CDWLPitchOf(AFont: TFPCustomFont): TFontPitch;
begin
  if AFont is TLazCDCustomFont then
    Result := TLazCDCustomFont(AFont).RequestedPitch
  else if AFont is TFont then
    Result := TFont(AFont).Pitch
  else
    Result := fpDefault;
end;

function CDWLStyleOf(AFont: TFPCustomFont): TWlFontStyle;
begin
  Result.Bold := (AFont <> nil) and AFont.Bold;
  Result.Italic := (AFont <> nil) and AFont.Italic;
  Result.Underline := (AFont <> nil) and AFont.Underline;
  Result.Strikeout := (AFont <> nil) and AFont.StrikeThrough;
  case CDWLPitchOf(AFont) of
    fpFixed: Result.Pitch := wfpFixed;
    fpVariable: Result.Pitch := wfpVariable;
    else Result.Pitch := wfpDefault;
  end;
end;

function CDWLDefaultStyle: TWlFontStyle;
begin
  Result.Bold := False;
  Result.Italic := False;
  Result.Underline := False;
  Result.Strikeout := False;
  Result.Pitch := wfpDefault;
end;

function TCDWidgetSet.ClientToScreen(Handle: HWND; var P: TPoint): Boolean;
var
  CDC: TCDBaseControl;
  WC: TWinControl;
  WI: TWaylandWindowInfo;
  M: TWlWindowMetrics;
  Origin: TPoint;
begin
  { Accumulate the control origin up to the form.  Use the same helper as
    mouse hit-testing so scrolled containers (TScrollBox/TScrollingWinControl)
    subtract their scroll offset; the old manual Left/Top loop ignored it.
    Since bridge v2 the host also reports the form's content origin on
    screen (windowRect plus the XComponent Area.globalPosition that carries
    the status-bar inset), so the final value is real screen pixels.
    Without host metrics the old form-local fallback stays in effect. }
  Result := True;
  if Handle = 0 then Exit;
  { Resolve both control handles (TCDWinControl) and form handles
    (TCDForm/TWaylandWindowInfo): TCDForm.GetWinControl returns its
    LCLForm.  Testing only "is TCDWinControl" left form handles with
    WC = nil, so GetWindowRect(Form.Handle) returned Left/Top = 0 and
    LCL's poMainFormCenter / poOwnerFormCenter dialogs were placed with
    form-relative instead of screen coordinates. }
  CDC := TCDBaseControl(Handle);
  if CDC <> nil then WC := CDC.GetWinControl
  else                WC := nil;
  if WC <> nil then
  begin
    Origin := FindControlPositionRelativeToTheForm(WC, True);
    Inc(P.X, Origin.X);
    Inc(P.Y, Origin.Y);
    WI := WLFindFormWindowInfo(WC);
    if (WI <> nil) and (WI.Surface <> nil) and
       WLGetWindowMetrics(WI.Surface.Id, M) then
    begin
      Inc(P.X, M.content_left);
      Inc(P.Y, M.content_top);
    end;
  end;
end;

{ Read everything from Fd into Stream; close Fd. The compositor writes
  the offered bytes and closes its end of the pipe; we read until EOF.
  Used by ClipboardGetData and reusable for any "read until EOF then
  close" pattern. }
procedure WLDrainFdIntoStream(Fd: cint; Stream: TStream);
var
  Buf: array[0..4095] of Byte;
  N:   ssize_t;
begin
  try
    repeat
      N := FpRead(Fd, Buf, SizeOf(Buf));
      if N > 0 then
        Stream.Write(Buf, N);
    until N <= 0;
  finally
    FpClose(Fd);
  end;
end;

{ Mime synonyms LCL's pcfText ('text/plain') maps to on Wayland/X.
  When other apps offer the clipboard they typically advertise some
  combination of these, NOT plain 'text/plain' on its own. Same idea
  as gtk2winapi.inc:360-381 (CheckAtomFormat list). }
const
  WlTextMimes: array[0..4] of string = (
    'text/plain;charset=utf-8',
    'UTF8_STRING',
    'text/plain',
    'STRING',
    'TEXT'
  );

function WLIsTextMime(const M: AnsiString): Boolean;
var
  i: Integer;
begin
  for i := 0 to High(WlTextMimes) do
    if M = WlTextMimes[i] then Exit(True);
  Result := False;
end;

function WLClipFormatForMime(const MimeType: AnsiString;
  const Formats: array of TClipboardFormat): TClipboardFormat;
var
  i: Integer;
begin
  Result := 0;
  if WLIsTextMime(MimeType) then
  begin
    for i := 0 to High(Formats) do
      if ClipboardFormatToMimeType(Formats[i]) = 'text/plain' then
        Exit(Formats[i]);
  end
  else
    for i := 0 to High(Formats) do
      if ClipboardFormatToMimeType(Formats[i]) = MimeType then
        Exit(Formats[i]);
end;

{ wl_data_source.send fired -- a clipboard receiver picked our Mime
  type and is waiting for bytes on Fd. Resolve Mime back to a
  TClipboardFormat, hand it to the user's request callback (which
  fills a TStream), shovel the stream into the pipe, then close it.
  The source object survives the send: the same data may be requested
  multiple times for the same selection (different paste targets). }
procedure TCDWidgetSet.WLClipSourceSend(Source: TWlDataSource;
  const MimeType: AnsiString; Fd: cint);
var
  Stream: TMemoryStream;
  FormatID: TClipboardFormat;
  Buf: PByte;
  Remaining, Sent: ssize_t;
begin
  if not Assigned(FWlClipCallback) then
  begin
    FpClose(Fd);
    Exit;
  end;
  { Translate Mime back to a registered TClipboardFormat. We may have
    offered 'text/plain' to LCL but advertised several text aliases on
    the wire (UTF8_STRING etc.); any of those should map back to the
    single registered text format. Non-text formats must match exactly. }
  FormatID := WLClipFormatForMime(MimeType, FWlClipFormats);
  Stream := TMemoryStream.Create;
  try
    if FormatID <> 0 then
      FWlClipCallback(FormatID, Stream);
    Stream.Position := 0;
    Buf := PByte(Stream.Memory);
    Remaining := Stream.Size;
    while Remaining > 0 do
    begin
      Sent := FpWrite(Fd, Buf^, Remaining);
      if Sent <= 0 then Break;       { receiver closed early or pipe error }
      Inc(Buf, Sent);
      Dec(Remaining, Sent);
    end;
  finally
    Stream.Free;
    FpClose(Fd);
  end;
end;

procedure TCDWidgetSet.WLClipSourceCancelled(Source: TWlDataSource);
var
  Callback: TClipboardRequestEvent;
begin
  { Server replaced our selection (another app called set_selection,
    or we did). Drop our reference and destroy. If Source is already
    stale (we set a new selection and destroyed it ourselves), do
    nothing -- destroying twice triggers wl_display "invalid object". }
  if FWlClipSource = Source then
  begin
    Callback := FWlClipCallback;
    FWlClipSource := nil;
    FWlClipCallback := nil;
    SetLength(FWlClipFormats, 0);
    if Assigned(Callback) then
      Callback(0, nil);
    Source.DestroyRequest;
  end;
end;

function WLClipboardGetPasteboardText(Stream: TStream): Boolean;
var
  S: string;
begin
  Result := False;
  S := WLClipboardGetText;
  if S = '' then Exit;
  Stream.WriteBuffer(S[1], Length(S));
  Result := True;
end;

function TCDWidgetSet.ClipboardGetData(ClipboardType: TClipboardType;
  FormatID: TClipboardFormat; Stream: TStream): Boolean;
var
  Mime: string;
  Pipe: array[0..1] of cint;
  i: Integer;
  OwnFormatID: TClipboardFormat;
  IsText: Boolean;
  SizeBefore: Int64;
begin
  Result := False;
  { Only the system clipboard maps to wl_data_device.selection.
    Primary selection would need zwp_primary_selection_v1 (separate
    protocol); we return False for that. ctSecondarySelection has no
    Wayland equivalent. }
  if ClipboardType <> ctClipboard then Exit;

  Mime := ClipboardFormatToMimeType(FormatID);
  if Mime = '' then Exit;
  IsText := Mime = 'text/plain';

  { No Wayland selection: this is the cross-application case.  Pasteboard
    only guarantees plain text; other formats stay Wayland-only. }
  if (FWlDataDevice = nil) or (FWlDataDevice.CurrentSelection = nil) then
  begin
    if IsText then Result := WLClipboardGetPasteboardText(Stream);
    Exit;
  end;

  { Receiver-side mime negotiation. For text/plain, walk our synonym
    list in priority order (UTF-8 variants first) and use whichever
    the offer advertises -- other apps rarely advertise bare 'text/plain'.
    For non-text formats, require exact match. }
  if IsText then
  begin
    Mime := '';
    for i := 0 to High(WlTextMimes) do
      if FWlDataDevice.CurrentSelection.MimeTypes.IndexOf(WlTextMimes[i]) >= 0 then
      begin
        Mime := WlTextMimes[i];
        Break;
      end;
    if Mime = '' then
    begin
      Result := WLClipboardGetPasteboardText(Stream);
      Exit;
    end;
  end
  else
    if FWlDataDevice.CurrentSelection.MimeTypes.IndexOf(Mime) < 0 then Exit;

  { If the selection is ours, serve it directly. Asking the compositor
    for our own offer can deadlock: receive() queues a wl_data_source.send
    event on this same connection, but the synchronous pipe read below
    would block before the event can be dispatched. }
  if (FWlClipSource <> nil) and Assigned(FWlClipCallback) then
  begin
    OwnFormatID := WLClipFormatForMime(Mime, FWlClipFormats);
    if OwnFormatID <> 0 then
    begin
      FWlClipCallback(OwnFormatID, Stream);
      Result := True;
      Exit;
    end;
  end;

  { Open a pipe; write end goes to the compositor via SCM_RIGHTS, we
    read from the read end. The compositor writes the bytes and
    closes its end -- we get EOF when done. }
  if FpPipe(Pipe) <> 0 then
  begin
    if IsText then Result := WLClipboardGetPasteboardText(Stream);
    Exit;
  end;

  FWlDataDevice.CurrentSelection.Receive(Mime, Pipe[1]);
  FWlDisplay.Connection.Flush;
  FpClose(Pipe[1]);  { our copy of the write end -- we don't write }
  SizeBefore := Stream.Size;
  WLDrainFdIntoStream(Pipe[0], Stream);
  Result := Stream.Size > SizeBefore;
  { An empty Wayland transfer can happen when the selection owner went
    away between negotiation and receive; fall back to the system
    pasteboard for text. }
  if (not Result) and IsText then
    Result := WLClipboardGetPasteboardText(Stream);
end;

function WLPushClipboardText(OnRequestProc: TClipboardRequestEvent;
  FormatCount: Integer; Formats: PClipboardFormat): Boolean;
var
  i: Integer;
  Stream: TMemoryStream;
  Text: string;
  Found: Boolean;
begin
  Result := False;
  Found := False;
  if Assigned(OnRequestProc) then
    for i := 0 to FormatCount - 1 do
      if ClipboardFormatToMimeType(Formats[i]) = 'text/plain' then
      begin
        Found := True;
        Stream := TMemoryStream.Create;
        try
          OnRequestProc(Formats[i], Stream);
          if Stream.Size > 0 then
          begin
            SetLength(Text, Stream.Size);
            Stream.Position := 0;
            Stream.ReadBuffer(Text[1], Stream.Size);
            Result := WLClipboardSetText(Text);
          end
          else
            Result := WLClipboardSetText('');
        finally
          Stream.Free;
        end;
        Break;
      end;
  { A non-text copy still takes ownership; clear stale text so a
    cross-app paste cannot resurrect the previous clipboard. }
  if not Found then
    Result := WLClipboardSetText('');
end;

function TCDWidgetSet.ClipboardGetOwnerShip(ClipboardType: TClipboardType;
  OnRequestProc: TClipboardRequestEvent; FormatCount: Integer;
  Formats: PClipboardFormat): Boolean;
var
  i, j: Integer;
  Mime: string;
begin
  Result := False;
  if ClipboardType <> ctClipboard then Exit;

  { The Wayland data device may not be bound yet during early startup.
    The system pasteboard still works, so publish text and succeed
    instead of losing the copy. }
  if (FWlDataDeviceManager = nil) or (FWlDataDevice = nil) then
  begin
    if FormatCount = 0 then
      Result := WLClipboardSetText('')
    else
      Result := WLPushClipboardText(OnRequestProc, FormatCount, Formats);
    Exit;
  end;

  { Replace any previous source. Calling set_selection with a new
    source automatically cancels the old one; the cancelled event will
    arrive asynchronously and our handler will tidy up. }
  if FWlClipSource <> nil then
  begin
    FWlClipSource.DestroyRequest;
    FWlClipSource := nil;
  end;

  if FormatCount = 0 then
  begin
    { OnRequestProc=nil and FormatCount=0 is the LCL "release ownership"
      idiom. Honour it by clearing the selection. }
    FWlDataDevice.SetSelection(nil, FWlLastInputSerial);
    FWlDisplay.Connection.Flush;
    FWlClipCallback := nil;
    SetLength(FWlClipFormats, 0);
    { Keep the system pasteboard in sync: release-ownership is the LCL
      "clear clipboard" path. }
    WLClipboardSetText('');
    Result := True;
    Exit;
  end;

  FWlClipCallback := OnRequestProc;
  SetLength(FWlClipFormats, FormatCount);
  for i := 0 to FormatCount - 1 do
    FWlClipFormats[i] := Formats[i];

  FWlClipSource := FWlDataDeviceManager.CreateDataSource;
  FWlClipSource.OnSend      := @WLClipSourceSend;
  FWlClipSource.OnCancelled := @WLClipSourceCancelled;
  for i := 0 to FormatCount - 1 do
  begin
    Mime := ClipboardFormatToMimeType(Formats[i]);
    { For text, advertise every synonym so other apps (which usually
      ask for text/plain;charset=utf-8 or UTF8_STRING, not bare
      text/plain) can paste from us. WLClipSourceSend maps any of
      these back to our single registered text/plain format. }
    if Mime = 'text/plain' then
      for j := 0 to High(WlTextMimes) do
        FWlClipSource.Offer(WlTextMimes[j])
    else
      FWlClipSource.Offer(Mime);
  end;

  FWlDataDevice.SetSelection(FWlClipSource, FWlLastInputSerial);
  FWlDisplay.Connection.Flush;

  { LCL hands us a lazy OnRequestProc; the system pasteboard needs the
    bytes now.  Publish the plain-text format while keeping the Wayland
    source for in-process/rich formats. }
  WLPushClipboardText(OnRequestProc, FormatCount, Formats);

  Result := True;
end;

{ Run fc-match with a format that prints the matched font file and return
  its trimmed stdout. Use fontconfig here so pattern matching follows
  fontconfig configuration, aliases and substitutions. }

function CDWLFcMatch(const Pattern: string): string;
{$ifndef OHOS}
var
  P: TProcess;
  Buf: array[0..1023] of AnsiChar;
  N: LongInt;
  S: AnsiString;
{$endif}
begin
  Result := '';
  {$ifdef OHOS}
  { No fontconfig command-line tools on OHOS.  The font manager above uses
    /system/fonts + FontMgr instead. }
  Exit;
  {$else}
  P := TProcess.Create(nil);
  try
    try
      P.Executable := 'fc-match';
      P.Parameters.Add('-f');
      P.Parameters.Add('%{file}');
      P.Parameters.Add(Pattern);
      P.Options := [poWaitOnExit, poUsePipes, poStderrToOutPut];
      P.Execute;
      S := '';
      while True do
      begin
        N := P.Output.Read(Buf, SizeOf(Buf));
        if N <= 0 then Break;
        SetString(Result, PAnsiChar(@Buf[0]), N);
        S := S + Result;
      end;
      Result := Trim(S);
      if (P.ExitStatus <> 0) or (not FileExists(Result)) then
        Result := '';
    except
      Result := '';   { fc-match not on PATH or any other failure -- skip. }
    end;
  finally
    P.Free;
  end;
  {$endif}
end;

function CDWLFindAnyFont: string;

  function FirstTtfIn(const Dir: string): string;
  var
    SR: TSearchRec;
  begin
    Result := '';
    if not DirectoryExists(Dir) then Exit;
    if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*.ttf',
                 faAnyFile, SR) = 0 then
    begin
      try
        Result := IncludeTrailingPathDelimiter(Dir) + SR.Name;
      finally
        FindClose(SR);
      end;
    end;
  end;

const
  ScanDirs: array[0..8] of string = (
    '/system/fonts',
    '/usr/share/fonts/truetype/dejavu',
    '/usr/share/fonts/dejavu',
    '/usr/share/fonts/truetype/liberation',
    '/usr/share/fonts/liberation',
    '/usr/share/fonts/truetype',
    '/usr/share/fonts/TTF',
    '/usr/share/fonts',
    '/usr/share/fonts/opentype'
  );
  { The SC face carries the CJK glyphs; the plain face only covers Latin.
    The main face must be the CJK one, otherwise Chinese captions render
    blank and only the ASCII runs (drawn with the Latin fallback face)
    survive. }
  KnownFaces: array[0..1] of string = (
    '/system/fonts/HarmonyOS_Sans_SC.ttf',
    '/system/fonts/HarmonyOS_Sans.ttf'
  );
var
  C: string;
  i: Integer;
begin
  if WlFontFallbackActive then
  begin
    C := WlFonts.ResolveBasePath('', CDWLDefaultStyle);
    if C <> '' then Exit(C);
  end;
  { FPC's pure-Pascal FreeType reader only opens plain .ttf -- it
    fails on .ttc (collections) and .otf (CFF). On Loongnix/mips64el
    the "sans-serif" alias resolves to NotoSansCJK-Regular.ttc, so
    the old fallback fed a .ttc to LoadFace, which raised during
    widgetset init and left a nil global WidgetSet that later caused
    a SIGBUS/SIGSEGV loop in GetCapture. Prefer an fc-match result
    only when it is really a .ttf; otherwise scan the standard font
    directories for the first .ttf file, independent of fontconfig. }
  { Use generic fontconfig aliases only. No deployment-specific font
    family (such as a merged fallback face) and no distro-specific
    family name is hard-coded here: every machine resolves the same
    aliases through its own fontconfig, and the first plain .ttf wins. }
  C := CDWLFcMatch('sans-serif:lang=zh:fontformat=TrueType');
  if (C <> '') and (LowerCase(ExtractFileExt(C)) = '.ttf') then
    Exit(C);
  C := CDWLFcMatch('sans:spacing=proportional:charset=4e00:fontformat=TrueType');
  if (C <> '') and (LowerCase(ExtractFileExt(C)) = '.ttf') then
    Exit(C);
  C := CDWLFcMatch('sans-serif:fontformat=TrueType');
  if (C <> '') and (LowerCase(ExtractFileExt(C)) = '.ttf') then
    Exit(C);
  C := CDWLFcMatch('sans:fontformat=TrueType');
  if (C <> '') and (LowerCase(ExtractFileExt(C)) = '.ttf') then
    Exit(C);
  for i := Low(KnownFaces) to High(KnownFaces) do
    if FileExists(KnownFaces[i]) then
      Exit(KnownFaces[i]);
  for i := 0 to High(ScanDirs) do
  begin
    C := FirstTtfIn(ScanDirs[i]);
    if C <> '' then Exit(C);
  end;
  Result := '';
end;

var
  CDWLCachedFontPath: string = '';
  CDWLFontPathSearched: Boolean = False;
  CDWLFamilyCache: TStringList = nil;   { family name -> resolved .ttf path }
  CDWLCachedAsciiFontPath: string = '';
  CDWLAsciiFontSearched: Boolean = False;

{ Last-resort face lookup for systems without fontconfig (OpenHarmony has
  no fc-match binary).  Returns a plain UI face known to ship in
  /system/fonts, or '' when none of them exists. }
function CDWLKnownSystemFont: string;
{$ifdef OHOS}
const
  Known: array[0..1] of string = (
    '/system/fonts/HarmonyOS_Sans_SC.ttf',
    '/system/fonts/HarmonyOS_Sans.ttf'
  );
var
  i: Integer;
{$endif}
begin
  Result := '';
  {$ifdef OHOS}
  for i := Low(Known) to High(Known) do
    if FileExists(Known[i]) then
      Exit(Known[i]);
  {$endif}
end;

function CDWLTtfHasAscii(const APath: string): Boolean;
var
  TestFont: TFreeTypeFont;
begin
  Result := False;
  if (APath = '') or (LowerCase(ExtractFileExt(APath)) <> '.ttf') then Exit;
  TestFont := TFreeTypeFont.Create;
  try
    try
      TestFont.Name := APath;
      TestFont.SizeInPoints := 12;
      Result := TestFont.CharIndex[Ord('0')] <> 0;
    except
      Result := False;
    end;
  finally
    TestFont.Free;
  end;
end;

{ Many modern CJK TrueType faces store ASCII glyphs only in a format-12
  (UCS-4) cmap, which FPC's pure-Pascal TTF reader cannot use -- so digits
  and Latin letters render blank while Chinese is fine. Locate a western
  face that really maps ASCII in its BMP cmap. Generic fontconfig aliases
  are tried first; if none of them yields a usable face, scan the standard
  system font directories for any .ttf with a real ASCII glyph. No font
  family or file name is hard-coded. Result is cached for the process
  lifetime. }
function CDWLFindAsciiFontPath: string;

  { Rank a face by style suffixes encoded in its file name. Lower is better.
    Only the de-facto standard style markers used by font packages are
    interpreted (Oblique/Italic/Mono/Bold/Light/Regular/Book); no specific
    font family or file name is assumed, so this stays distro-independent.
    Without this ranking a plain "first .ttf with ASCII" scan can pick e.g.
    DejaVuSansMono-Oblique.ttf on machines whose directory order happens to
    list it first, making all Latin UI text italic. }
  function StylePenalty(const AName: string): Integer;
  var
    L: string;
  begin
    L := LowerCase(AName);
    if (Pos('oblique', L) > 0) or (Pos('italic', L) > 0) then
      Exit(1000);
    Result := 0;
    if Pos('mono', L) > 0 then Inc(Result, 100);
    if (Pos('bold', L) > 0) or (Pos('heavy', L) > 0) or (Pos('black', L) > 0) then
      Inc(Result, 20);
    if (Pos('light', L) > 0) or (Pos('thin', L) > 0) then
      Inc(Result, 30);
    if (Pos('regular', L) > 0) or (Pos('book', L) > 0) then
      Dec(Result, 10);
  end;

const
  Patterns: array[0..2] of string = (
    'sans-serif:lang=en:fontformat=TrueType:slant=0:weight=80',
    'sans:lang=en:fontformat=TrueType:slant=0:weight=80',
    'sans-serif:spacing=proportional:fontformat=TrueType:slant=0:weight=80'
  );
  ScanDirs: array[0..8] of string = (
    '/system/fonts',
    '/usr/share/fonts/truetype/dejavu',
    '/usr/share/fonts/dejavu',
    '/usr/share/fonts/truetype/liberation',
    '/usr/share/fonts/liberation',
    '/usr/share/fonts/truetype',
    '/usr/share/fonts/TTF',
    '/usr/share/fonts',
    '/usr/share/fonts/opentype'
  );
  { Plain OpenHarmony UI faces, checked before the directory scan so that
    emoji/symbol/condensed faces cannot win by directory order. }
  KnownFaces: array[0..1] of string = (
    '/system/fonts/HarmonyOS_Sans.ttf',
    '/system/fonts/HarmonyOS_Sans_SC.ttf'
  );
var
  Candidate: string;
  SR: TSearchRec;
  i, Penalty, BestPenalty: Integer;
begin
  if CDWLAsciiFontSearched then Exit(CDWLCachedAsciiFontPath);
  CDWLAsciiFontSearched := True;
  if WlFontFallbackActive then
  begin
    Candidate := WlFonts.ResolveAlias('latin', CDWLDefaultStyle);
    if Candidate <> '' then
    begin
      CDWLCachedAsciiFontPath := Candidate;
      Exit(Candidate);
    end;
  end;
  for i := Low(KnownFaces) to High(KnownFaces) do
  begin
    Candidate := KnownFaces[i];
    if (Candidate = CDWLCachedFontPath) or (not FileExists(Candidate)) then Continue;
    if CDWLTtfHasAscii(Candidate) then
    begin
      CDWLCachedAsciiFontPath := Candidate;
      Break;
    end;
  end;
  for i := Low(Patterns) to High(Patterns) do
  begin
    Candidate := CDWLFcMatch(Patterns[i]);
    if (Candidate = '') or (LowerCase(ExtractFileExt(Candidate)) <> '.ttf') then
      Continue;
    if Candidate = CDWLCachedFontPath then Continue;
    if StylePenalty(ExtractFileName(Candidate)) >= 1000 then Continue;
    if CDWLTtfHasAscii(Candidate) then
    begin
      CDWLCachedAsciiFontPath := Candidate;
      Break;
    end;
  end;

  { Generic aliases may resolve to a CJK-first .ttf whose ASCII only lives
    in a format-12 cmap. Fall back to a runtime-verified system-wide scan.
    Pick the best-ranked face rather than the first one, so directory order
    cannot turn the UI italic or monospaced. }
  if CDWLCachedAsciiFontPath = '' then
    for i := Low(ScanDirs) to High(ScanDirs) do
    begin
      if not DirectoryExists(ScanDirs[i]) then Continue;
      if FindFirst(IncludeTrailingPathDelimiter(ScanDirs[i]) + '*.ttf',
                   faAnyFile, SR) <> 0 then Continue;
      try
        BestPenalty := High(Integer);
        repeat
          Candidate := IncludeTrailingPathDelimiter(ScanDirs[i]) + SR.Name;
          if Candidate = CDWLCachedFontPath then Continue;
          Penalty := StylePenalty(SR.Name);
          if Penalty >= BestPenalty then Continue;
          if CDWLTtfHasAscii(Candidate) then
          begin
            CDWLCachedAsciiFontPath := Candidate;
            BestPenalty := Penalty;
          end;
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
      if CDWLCachedAsciiFontPath <> '' then Break;
    end;
  Result := CDWLCachedAsciiFontPath;
end;

function CDWLFontDPI: Integer;
begin
  Result := Screen.PixelsPerInch;
  if Result < 48 then Result := 96;
end;

var
  { One face per (path, point size, DPI). A single shared instance cannot be
    used: EasyLazFreeType keys its glyph cache by glyph index only, so when the
    same object is resized for the next control the previously rasterized
    outline is reused. Curved glyphs suffer most: "y" ends up as a solid
    triangle because its two contours are filled from stale coordinates. }
  CDWLAsciiFontCache: TStringList = nil;

{ Return a western font instance whose BMP cmap covers ASCII, sized exactly
  for APointSize. }
function CDWLGetAsciiFontFor(APointSize: Integer): TFreeTypeFont;
var
  Path, Key: string;
  Idx: Integer;
  F: TFreeTypeFont;
begin
  Result := nil;
  Path := CDWLFindAsciiFontPath;
  if Path = '' then Exit;
  if APointSize <= 0 then APointSize := 10;
  if CDWLAsciiFontCache = nil then
    CDWLAsciiFontCache := TStringList.Create;
  Key := Path + '|' + IntToStr(APointSize) + '|' + IntToStr(CDWLFontDPI);
  Idx := CDWLAsciiFontCache.IndexOf(Key);
  if Idx >= 0 then
  begin
    Result := TFreeTypeFont(CDWLAsciiFontCache.Objects[Idx]);
    Exit;
  end;
  F := TFreeTypeFont.Create;
  F.Name := Path;
  { See CDWLFontHinting.  ClearType stays off: OHOS gives no subpixel order,
    so grayscale AA is the safe choice. }
  F.DPI := CDWLFontDPI;
  F.Hinted := CDWLFontHinting;
  F.ClearType := False;
  F.Quality := grqHighQuality;
  F.SizeInPoints := APointSize;
  CDWLAsciiFontCache.AddObject(Key, F);
  Result := F;
end;

function CDWLGetAsciiFont: TFreeTypeFont;
begin
  Result := CDWLGetAsciiFontFor(10);
end;

{ A face that carries CJK glyphs is "CJK-first": its Latin glyphs are spaced
  for full-width layout, so English UI text drawn with it looks wrong next to
  real Latin text (mismatched advances, odd letter shapes). Droid Sans
  Fallback, Noto Sans CJK and Adobe Source Han all fall in this category and
  all of them DO cover ASCII, so testing CharIndex('0') is not enough to pick
  a face. Detect CJK coverage instead and route Latin runs to the western
  face, which is exactly what GTK/Pango achieve through fontconfig fallback. }
function CDWLFontIsCJKFirst(AFont: TFreeTypeFont): Boolean;
begin
  { Do not identify a font by a single ideograph: kana-only and Hangul-only
    faces are still CJK-shaped and must not receive full-width ASCII runs. }
  Result := (AFont <> nil) and
    ((AFont.CharIndex[$4E00] <> 0) or
     (AFont.CharIndex[$3042] <> 0) or
     (AFont.CharIndex[$AC00] <> 0) or
     (AFont.CharIndex[$FF21] <> 0));
end;

{ Draw S as maximal runs that share one face. Latin runs are handed to the
  western face as a whole so kerning and advance widths come from the font
  itself instead of being accumulated one character at a time. }
procedure CDWLDrawTextRuns(ADrawer: TIntfFreeTypeDrawer; X, Y: Single;
  const S: string; AMainFont, AAsciiFont: TFreeTypeFont;
  AColor: TFPColor; ASplitLatin: Boolean);
var
  P, RunStart: PChar;
  CharLen, Codepoint: Integer;
  PenX: Single;
  RunIsLatin, CurIsLatin: Boolean;
  Run: string;
begin
  if (S = '') or (AMainFont = nil) then Exit;
  if (not ASplitLatin) or (AAsciiFont = nil) then
  begin
    ADrawer.DrawText(S, AMainFont, X, Y, AColor);
    Exit;
  end;

  PenX := X;
  P := PChar(S);
  while P^ <> #0 do
  begin
    RunStart := P;
    Codepoint := UTF8CodepointToUnicode(P, CharLen);
    if CharLen <= 0 then Break;
    RunIsLatin := Codepoint < 128;
    Inc(P, CharLen);
    while P^ <> #0 do
    begin
      Codepoint := UTF8CodepointToUnicode(P, CharLen);
      if CharLen <= 0 then Break;
      CurIsLatin := Codepoint < 128;
      if CurIsLatin <> RunIsLatin then Break;
      Inc(P, CharLen);
    end;
    Run := '';
    SetString(Run, RunStart, Integer(P - RunStart));
    if Run = '' then Continue;
    if RunIsLatin then
    begin
      ADrawer.DrawText(Run, AAsciiFont, PenX, Y, AColor);
      PenX := PenX + AAsciiFont.TextWidth(Run);
    end
    else
    begin
      ADrawer.DrawText(Run, AMainFont, PenX, Y, AColor);
      PenX := PenX + AMainFont.TextWidth(Run);
    end;
  end;
end;

{ Text measurement must use the same font split as the drawing paths. Otherwise
  a CJK face with no ASCII cmap reports an almost-zero width for captions like
  "TabSheet2" and customdrawn lays tabs out too narrow; and a CJK-first face
  reports full-width advances for Latin, which over-measures English text. }
function CDWLTextWidth(AFont: TFreeTypeFont; const S: string): Single;
var
  AsciiFont: TFreeTypeFont;
  P, RunStart: PChar;
  CharLen, Codepoint: Integer;
  RunIsLatin, CurIsLatin: Boolean;
  Run: string;
begin
  if (AFont = nil) or (S = '') then Exit(0);
  if WlFontFallbackActive and (AFont.Name <> '') then
  begin
    Result := WlTextWidth(AFont.Name, Round(AFont.SizeInPoints), AFont.DPI,
      S, CDWLDefaultStyle);
    if Result > 0 then Exit;
  end;
  AsciiFont := nil;
  if CDWLFontIsCJKFirst(AFont) then
    AsciiFont := CDWLGetAsciiFontFor(Round(AFont.SizeInPoints));
  if AsciiFont = nil then Exit(AFont.TextWidth(S));

  Result := 0;
  P := PChar(S);
  while P^ <> #0 do
  begin
    RunStart := P;
    Codepoint := UTF8CodepointToUnicode(P, CharLen);
    if CharLen <= 0 then Break;
    RunIsLatin := Codepoint < 128;
    Inc(P, CharLen);
    while P^ <> #0 do
    begin
      Codepoint := UTF8CodepointToUnicode(P, CharLen);
      if CharLen <= 0 then Break;
      CurIsLatin := Codepoint < 128;
      if CurIsLatin <> RunIsLatin then Break;
      Inc(P, CharLen);
    end;
    Run := '';
    SetString(Run, RunStart, Integer(P - RunStart));
    if Run = '' then Continue;
    if RunIsLatin then
      Result := Result + AsciiFont.TextWidth(Run)
    else
      Result := Result + AFont.TextWidth(Run);
  end;
end;

procedure WLDualTextOut(ACanvas: TLazCanvas; X, Y: Integer;
  const S: string; const AMainFontPath: string; APointSize: Integer;
  AColor: TFPColor);
var
  Drawer: TIntfFreeTypeDrawer;
  MainFont, AsciiFont: TFreeTypeFont;
  SplitLatin: Boolean;
  Style: TWlFontStyle;
begin
  if (S = '') or (AMainFontPath = '') or (ACanvas.Image = nil) then Exit;

  if WlFontFallbackActive then
  begin
    Drawer := TIntfFreeTypeDrawer.Create(TLazIntfImage(ACanvas.Image));
    try
      Style := CDWLStyleOf(ACanvas.AssignedFont);
      WlDrawText(Drawer, X, Y, S, AMainFontPath, APointSize, CDWLFontDPI,
        AColor, Style);
    finally
      Drawer.Free;
    end;
    Exit;
  end;

  MainFont := TFreeTypeFont.Create;
  try
    MainFont.Name := AMainFontPath;
    MainFont.DPI := CDWLFontDPI;
    MainFont.SizeInPoints := APointSize;
    MainFont.Hinted := CDWLFontHinting;
    { Grayscale antialiasing instead of ClearType: the subpixel rasterizer
      in EasyLazFreeType occasionally emits a doubled-height stem for glyphs
      with wide outlines (capital W, y) at small sizes, which shows up as a
      stray diagonal stroke in the title bar. Grayscale AA renders those
      glyphs correctly and is visually indistinguishable at UI sizes. }
    MainFont.ClearType := False;
    MainFont.Quality := grqHighQuality;
    Drawer := TIntfFreeTypeDrawer.Create(TLazIntfImage(ACanvas.Image));
    try
      SplitLatin := CDWLFontIsCJKFirst(MainFont);
      AsciiFont := nil;
      if SplitLatin then
      begin
        AsciiFont := CDWLGetAsciiFontFor(APointSize);
        SplitLatin := AsciiFont <> nil;
      end;
      CDWLDrawTextRuns(Drawer, X, Y, S, MainFont, AsciiFont, AColor, SplitLatin);
    finally
      Drawer.Free;
    end;
  finally
    MainFont.Free;
  end;
end;

{ Half the pixel height of a caption line rendered with a font of
  APixelHeight, i.e. where the TCustomGroupBox top frame line has to run so
  that the caption is divided by it. Returns 0 when the face cannot be
  resolved, letting the drawer keep its own fallback. }
function CDWLCaptionMiddle(APixelHeight: Integer): Integer;
var
  LF: TLogFont;
  FontPath: string;
  MetricsFont: TFreeTypeFont;
begin
  Result := 0;
  if APixelHeight <= 0 then Exit;
  FillChar(LF, SizeOf(LF), 0);
  LF.lfHeight := -APixelHeight;
  StrPCopy(LF.lfFaceName, 'default');
  FontPath := CDWidgetSet.BackendGetFontPath(LF, '');
  if FontPath = '' then Exit;
  MetricsFont := TFreeTypeFont.Create;
  try
    MetricsFont.Name := FontPath;
    MetricsFont.DPI := CDWLFontDPI;
    MetricsFont.SizeInPoints := MulDiv(APixelHeight, 72, CDWLFontDPI);
    MetricsFont.Hinted := CDWLFontHinting;
    MetricsFont.ClearType := False;
    MetricsFont.Quality := grqHighQuality;
    Result := Round(MetricsFont.TextHeight('Wg')) div 2;
  finally
    MetricsFont.Free;
  end;
end;

{ Ascent of a face at a given point size, in pixels, using the same
  rasterisation settings as WLDualTextOut. Used to convert the GDI-style
  top-of-text-box coordinates handed in by the customdrawn drawers into the
  baseline coordinates this canvas expects. }
function CDWLFontAscentOf(const AFontPath: string; APointSize: Integer): Integer;
var
  MetricsFont: TFreeTypeFont;
begin
  Result := 0;
  if (AFontPath = '') or (APointSize <= 0) then Exit;
  if WlFontFallbackActive then
  begin
    Result := Round(WlFontAscent(AFontPath, APointSize, CDWLFontDPI,
      CDWLDefaultStyle));
    if Result > 0 then Exit;
  end;
  MetricsFont := TFreeTypeFont.Create;
  try
    MetricsFont.Name := AFontPath;
    MetricsFont.DPI := CDWLFontDPI;
    MetricsFont.SizeInPoints := APointSize;
    MetricsFont.Hinted := CDWLFontHinting;
    MetricsFont.ClearType := False;
    MetricsFont.Quality := grqHighQuality;
    Result := Round(MetricsFont.Ascent);
  finally
    MetricsFont.Free;
  end;
end;

{ Generic TextOut replacement for customdrawn drawer methods. Those methods
  receive TFPCustomCanvas and some call TextOut directly; on Wayland that
  bypasses TCDWidgetSet.ExtTextOut, so the CJK main font's missing ASCII
  glyphs render as tofu. Derive the active font path/size from the canvas and
  use the same dual-font helper. TCanvas and other widgetsets keep the
  original TextOut path. }
procedure CDWLTextOut(ACanvas: TFPCustomCanvas; X, Y: Integer; const S: string);
var
  LazCanvas: TLazCanvas;
  FontPath: string;
  PointSize: Integer;
  LF: TLogFont;
begin
  if not (ACanvas is TLazCanvas) then
  begin
    ACanvas.TextOut(X, Y, S);
    Exit;
  end;

  LazCanvas := TLazCanvas(ACanvas);
  if (S = '') or (LazCanvas.Image = nil) then Exit;

  FontPath := '';
  PointSize := 0;
  if LazCanvas.Font <> nil then
  begin
    FontPath := LazCanvas.Font.Name;
    PointSize := Abs(LazCanvas.Font.Size);
  end;
  if PointSize <= 0 then PointSize := 10;

  if (FontPath = '') or (LowerCase(ExtractFileExt(FontPath)) <> '.ttf') then
  begin
    FillChar(LF, SizeOf(LF), 0);
    LF.lfHeight := -PointSize;
    StrPCopy(LF.lfFaceName, 'default');
    FontPath := CDWidgetSet.BackendGetFontPath(LF, '');
  end;

  if FontPath = '' then
  begin
    LazCanvas.TextOut(X, Y, S);
    Exit;
  end;

  { The customdrawn drawers position text with GDI semantics: the Y they pass
    is the TOP of the text box (they compute it as (control height - text
    height) div 2). Both TFPCustomCanvas.TextOut and WLDualTextOut, however,
    take a BASELINE. Passing the top through unchanged sank every
    drawer-drawn caption by roughly one ascent -- most visible on radio and
    checkbox captions, whose vertical reference is the small circle drawn
    next to them. Shift by the real face ascent so the text lands exactly
    where the drawer measured it.

    (An earlier revision used 3/4 of the text height here, which is a guess
    that misses the face's real ascent and shifts with the font.) }
  Inc(Y, CDWLFontAscentOf(FontPath, PointSize));

  if LazCanvas.Font = nil then
    WLDualTextOut(LazCanvas, X, Y, S, FontPath, PointSize, colBlack)
  else
    WLDualTextOut(LazCanvas, X, Y, S, FontPath, PointSize,
      LazCanvas.Font.FPColor);
end;

procedure TCDWidgetSet.BackendListFontPaths(var AFontPaths: TStringList;
  var AFontList: THashedStringList);
const
  Candidates: array[0..8] of string = (
    '/system/fonts',
    '/run/current-system/profile/share/fonts',
    '/run/current-system/profile/share/fonts/truetype',
    '/usr/share/fonts',
    '/usr/share/fonts/truetype',
    '/usr/share/fonts/TTF',
    '/usr/share/fonts/dejavu',
    '/usr/share/fonts/liberation',
    '/usr/share/fonts/opentype'
  );
var
  i: Integer;
  ExtraDir: string;
begin
  { FIXME: A real implementation would parse fontconfig to get the
    full search path AND would map font family names -> file paths
    (so that requesting "Liberation Sans" returns the right TTF).
    For now we register the standard locations as paths to scan;
    BackendGetFontPath does the actual file pick. }
  ExtraDir := GetEnvironmentVariable('LCL_WAYLAND_FONT_DIR');
  if DirectoryExists(ExtraDir) then
    AFontPaths.Add(IncludeTrailingPathDelimiter(ExtraDir));
  ExtraDir := GetEnvironmentVariable('HOME');
  if (ExtraDir <> '') and
    DirectoryExists(IncludeTrailingPathDelimiter(ExtraDir) + 'fonts') then
    AFontPaths.Add(IncludeTrailingPathDelimiter(ExtraDir) + 'fonts' + PathDelim);
  for i := 0 to High(Candidates) do
    if DirectoryExists(Candidates[i]) then
      AFontPaths.Add(IncludeTrailingPathDelimiter(Candidates[i]));
end;

function TCDWidgetSet.BackendGetFontPath(const LogFont: TLogFont;
  const LongFontName: string): string;
var
  Family, CacheKey: string;
  Idx: Integer;
  Style: TWlFontStyle;
begin
  { Resolve the requested family name through fc-match so that e.g.
    "Noto Sans CJK JP" actually picks the CJK .otf rather than
    falling back to a system sans-serif that may render hiragana /
    kanji as tofu. Empty / unknown families fall
    back to whatever fontconfig's "sans-serif" alias resolves to.
    Results are cached per family to keep the per-redraw cost a
    string lookup, not a child process. }
  Family := LongFontName;
  if Family = '' then
    Family := LogFont.lfFaceName;
  if Family = 'default' then
    Family := '';

  CacheKey := Family + '|' + IntToStr(Ord(LogFont.lfWeight >= FW_BOLD)) +
    IntToStr(Ord(LogFont.lfItalic <> 0)) +
    IntToStr(Ord(LogFont.lfUnderline <> 0)) +
    IntToStr(Ord(LogFont.lfStrikeOut <> 0)) +
    IntToStr(LogFont.lfPitchAndFamily and $03);
  if CDWLFamilyCache = nil then
    CDWLFamilyCache := TStringList.Create;
  Idx := CDWLFamilyCache.IndexOfName(CacheKey);
  if Idx >= 0 then
  begin
    Result := CDWLFamilyCache.ValueFromIndex[Idx];
    Exit;
  end;

  if WlFontFallbackActive then
  begin
    Style.Bold := LogFont.lfWeight >= FW_BOLD;
    Style.Italic := LogFont.lfItalic <> 0;
    Style.Underline := LogFont.lfUnderline <> 0;
    Style.Strikeout := LogFont.lfStrikeOut <> 0;
    case (LogFont.lfPitchAndFamily and $03) of
      1: Style.Pitch := wfpFixed;
      2: Style.Pitch := wfpVariable;
      else Style.Pitch := wfpDefault;
    end;
    Result := WlFonts.ResolveBasePath(Family, Style);
    if Result <> '' then
    begin
      CDWLFamilyCache.Values[CacheKey] := Result;
      Exit;
    end;
  end;

  { FPC's pure-Pascal freetype reader only opens plain .ttf -- it fails
    on .otf (CFF outlines) and .ttc (font collections), even though
    fontconfig will happily return either as a "best match". Constrain
    the query to TrueType so we don't get back a file we can't load. }
  if Family <> '' then
  begin
    Result := CDWLFcMatch(Family + ':fontformat=TrueType');
    if (Result = '') or (LowerCase(ExtractFileExt(Result)) <> '.ttf') then
      Result := '';
  end
  else
    Result := '';

  { Prefer a proportional TrueType face with CJK coverage. Some
    distributions default to a CJK-first *monospace* face whose cmap
    subtable FPC's pure-Pascal TTF reader cannot use for Latin, so
    plain ASCII digits render blank while Chinese still works.
    Ask fontconfig for a proportional (non-mono) CJK face rather than
    naming any specific font file. If none is available, fall through
    to the ordinary fc-match / directory scan path. }
  if Result = '' then
  begin
    Result := CDWLFcMatch('sans:spacing=proportional:charset=4e00:fontformat=TrueType');
    if (Result = '') or (LowerCase(ExtractFileExt(Result)) <> '.ttf') then
      Result := '';
  end;

  if Result = '' then
  begin
    if not CDWLFontPathSearched then
    begin
      CDWLCachedFontPath := CDWLFindAnyFont;
      CDWLFontPathSearched := True;
      if CDWLCachedFontPath = '' then
        CDWLCachedFontPath := CDWLKnownSystemFont;
      if CDWLCachedFontPath = '' then
        DebugLn('[WL BackendGetFontPath] no .ttf font found in any standard location')
      else
        DebugLn('[WL BackendGetFontPath] fallback ' + CDWLCachedFontPath);
    end;
    Result := CDWLCachedFontPath;
  end;
  { EasyLazFreeType dereferences its (nil) font collection when Name has no
    path delimiter, so an empty result here crashes the widgetset during
    font creation.  Resolve the ASCII face as a final guard. }
  if (Result = '') or (Pos(PathDelim, Result) = 0) then
  begin
    Result := CDWLFindAsciiFontPath;
    if (Result <> '') and (Pos(PathDelim, Result) = 0) then Result := '';
  end;
  CDWLFamilyCache.Add(CacheKey + '=' + Result);
end;

function TCDWidgetSet.EnumFontFamiliesEx(DC: HDC; lpLogFont: PLogFont;
  Callback: FontEnumExProc; Lparam: LParam; Flags: dword): longint;
var
  Families: TStringList;
  EnumLogFont: TEnumLogFontEx;
  Metric: TNewTextMetricEx;
  FaceName, Family: string;
  I: Integer;
begin
  Result := 0;
  if (lpLogFont = nil) or (Callback = nil) then Exit;

  FaceName := lpLogFont^.lfFaceName;
  Families := TStringList.Create;
  try
    WlFonts.GetFamilies(Families);
    for I := 0 to Families.Count - 1 do
    begin
      Family := Families[I];
      if (FaceName <> '') and (not SameText(Family, FaceName)) then
        Continue;
      FillChar(EnumLogFont, SizeOf(EnumLogFont), 0);
      FillChar(Metric, SizeOf(Metric), 0);
      EnumLogFont.elfLogFont.lfCharSet := DEFAULT_CHARSET;
      EnumLogFont.elfLogFont.lfPitchAndFamily :=
        lpLogFont^.lfPitchAndFamily and $F0;
      EnumLogFont.elfLogFont.lfFaceName := Family;
      EnumLogFont.elfFullName := Family;
      EnumLogFont.elfStyle := 'Regular';
      Result := Callback(EnumLogFont, Metric, TRUETYPE_FONTTYPE, LParam);
      if Result = 0 then Break;
    end;
  finally
    Families.Free;
  end;
end;

function TCDWidgetSet.BackendGetClientBounds(handle: HWND; var ARect: TRect): Boolean;
var
  WI: TWaylandWindowInfo;
begin
  Result := False;
  if handle = 0 then Exit;
  WI := TWaylandWindowInfo(handle);
  if WI.LCLForm = nil then Exit;
  ARect := Bounds(0, 0, WI.LCLForm.Width, WI.LCLForm.Height);
  Result := True;
end;

function TCDWidgetSet.WLGetScreenCursorPoint(out P: TPoint): Boolean;
var
  WI: TWaylandWindowInfo;
  M: TWlWindowMetrics;
begin
  Result := False;
  P := Point(0, 0);
  WI := FWlPointerFocus;
  if WI = nil then Exit;
  P := Point(FWlPointerX, FWlPointerY);
  { v2 host metrics give the window's screen content origin, so the cursor
    can be reported in the same screen space as ClientToScreen (which adds
    that origin to form-client coordinates).  Without metrics the old
    form-local value is kept; a popup adds its form's screen origin. }
  if (WI.Surface <> nil) and WLGetWindowMetrics(WI.Surface.Id, M) then
  begin
    P.X := M.content_left + FWlPointerX;
    P.Y := M.content_top + FWlPointerY - WI.DecorHeight - WI.MenuHeight;
    Result := True;
    Exit;
  end;
  if (WI.Popup <> nil) and (WI.LCLForm <> nil) then
  begin
    Inc(P.X, WI.LCLForm.Left);
    Inc(P.Y, WI.LCLForm.Top);
  end;
  Result := True;
end;

function TCDWidgetSet.GetCursorPos(var lpPoint: TPoint): Boolean;
begin
  { Same screen space as ClientToScreen/ScreenToClient.  TyControls'
    editable combo checks PointInChevron(ScreenToClient(Mouse.CursorPos));
    returning window-relative coords here made that test fail in a floating
    window whose left is non-zero (the chevron X became negative). }
  Result := WLGetScreenCursorPoint(lpPoint);
end;

function TCDWidgetSet.WindowFromPoint(APoint: TPoint): HWND;
var
  P: TPoint;
begin
  { LCL hint/current-mouse lookup goes through FindLCLWindow ->
    WindowFromPoint.  Wayland does not expose absolute window positions or
    compositor hit-testing, so this backend cannot answer arbitrary screen
    points.  It can answer the current-pointer case: compare against the same
    screen cursor point GetCursorPos reports. }
  if FWlPointerFocus <> nil then
  begin
    if WLGetScreenCursorPoint(P) and (APoint.X = P.X) and (APoint.Y = P.Y) then
      Result := HWND(FWlPointerFocus)
    else
      Result := 0;
  end
  else
    Result := 0;
end;

{ Pick the "primary" output -- there's no Wayland concept of a primary
  monitor (compositor's job, not ours). First-advertised is the only
  deterministic proxy available to the client. Returns nil if no
  output is bound yet (very early startup, or a headless compositor). }
function TCDWidgetSet.WLPrimaryOutput: TWaylandOutput;
begin
  Result := nil;
  if (FWlOutputs = nil) or (FWlOutputs.Count = 0) then Exit;
  Result := TWaylandOutput(FWlOutputs[0]);
  { mode hasn't arrived yet -- treat as not-ready and let the caller fall
    back. Happens in the tiny window between bind and the first done event. }
  if (Result.CurrentWidthPx <= 0) or (Result.CurrentHeightPx <= 0) then
    Result := nil;
end;

function TCDWidgetSet.GetDeviceCaps(DC: HDC; Index: Integer): Integer;
var
  Out_: TWaylandOutput;
  M: TWlWindowMetrics;
begin
  Out_ := WLPrimaryOutput;
  case Index of
    HORZRES:
      begin
        if (DC = 0) and WLGetWindowMetrics(0, M) and (M.display_width > 0) then
          Result := M.display_width
        else if Out_ <> nil then Result := Out_.CurrentWidthPx
        else Result := 1024;
      end;
    VERTRES:
      begin
        if (DC = 0) and WLGetWindowMetrics(0, M) and (M.display_height > 0) then
          Result := M.display_height
        else if Out_ <> nil then Result := Out_.CurrentHeightPx
        else Result := 1024;
      end;
    HORZSIZE:
      if (Out_ <> nil) and (Out_.PhysicalWidthMm > 0)
        then Result := Out_.PhysicalWidthMm else Result := 0;
    VERTSIZE:
      if (Out_ <> nil) and (Out_.PhysicalHeightMm > 0)
        then Result := Out_.PhysicalHeightMm else Result := 0;
    LOGPIXELSX, LOGPIXELSY:
      { Match LCL's Screen.PixelsPerInch (AppInit sets it from the
        Wayland output density).  Returning a fixed 96 made TMenuItem
        glyph scaling and other GetDeviceCaps consumers use a different
        DPI than the rest of the layout. }
      if Screen.PixelsPerInch > 0 then Result := Screen.PixelsPerInch
      else Result := 96;
    BITSPIXEL:
      Result := 32;        { we always render to ARGB32 buffers }
    PLANES:
      Result := 1;
    NUMCOLORS:
      Result := -1;        { Win32 returns -1 for >256-color displays }
  else
    Result := 0;
  end;
end;

function TCDWidgetSet.GetCapture: HWND;
begin
  Result := FWlCapture;
end;

function TCDWidgetSet.SetCapture(AHandle: HWND): HWND;
begin
  Result := FWlCapture;
  FWlCapture := AHandle;
end;

function TCDWidgetSet.ReleaseCapture: Boolean;
begin
  Result := FWlCapture <> 0;
  FWlCapture := 0;
end;

function TCDWidgetSet.SystemParametersInfo(uiAction: DWord; uiParam: DWord;
  pvParam: Pointer; fWinIni: DWord): LongBool;
var
  W, H: Integer;
begin
  Result := False;
  case uiAction of
    SPI_GETWHEELSCROLLLINES:
      begin
        if pvParam <> nil then PDword(pvParam)^ := 3;
        Result := True;
      end;
    SPI_GETWORKAREA:
      begin
        if pvParam = nil then Exit;
        { Prefer the host work area (display minus system bars) so
          corner-anchored notifications stay inside the usable screen. }
        if WLGetWorkArea(PRect(pvParam)^) then
        begin
          Result := True;
          Exit;
        end;
        W := GetSystemMetrics(SM_CXSCREEN);
        H := GetSystemMetrics(SM_CYSCREEN);
        if W <= 0 then W := 1024;
        if H <= 0 then H := 1024;
        PRect(pvParam)^ := Rect(0, 0, W, H);
        Result := True;
      end;
  end;
end;

function TCDWidgetSet.GetKeyState(nVirtKey: Integer): Smallint;
begin
  { Win32 convention: high bit (0x8000) set if the key is currently
    physically down, low bit (0x0001) set when a toggle key is on.
    We populate these from wl_keyboard.modifiers (ModsDepressed for
    held, ModsLocked for toggled). Keys we don't track (most
    non-modifier keys, plus Scroll Lock, which doesn't have a
    universally-fixed XKB bit) return 0. }
  Result := 0;
  case nVirtKey of
    VK_LBUTTON:
      if ssLeft in FWlMouseButtons then Result := SmallInt($8000);
    VK_RBUTTON:
      if ssRight in FWlMouseButtons then Result := SmallInt($8000);
    VK_MBUTTON:
      if ssMiddle in FWlMouseButtons then Result := SmallInt($8000);
    VK_SHIFT, VK_LSHIFT, VK_RSHIFT:
      if FWlShiftHeld then Result := SmallInt($8000);
    VK_CONTROL, VK_LCONTROL, VK_RCONTROL:
      if FWlCtrlHeld  then Result := SmallInt($8000);
    VK_MENU, VK_LMENU, VK_RMENU:           { Alt }
      if FWlAltHeld   then Result := SmallInt($8000);
    VK_CAPITAL:
      if FWlCapsLocked then Result := 1;
    VK_NUMLOCK:
      if FWlNumLocked  then Result := 1;
  end;
end;

function TCDWidgetSet.GetSystemMetrics(nIndex: Integer): Integer;
var
  Out_: TWaylandOutput;
  M: TWlWindowMetrics;
  HasDisplay: Boolean;
  i: Integer;
  MaxR, MaxB, R, B: LongInt;
begin
  { Border / caption / menu metrics stay zero because Wayland clients
    draw their own decorations (CSD) and we don't draw any decoration
    yet -- when SetBorderIcons / decorations land here, plug in real
    values then. }
  Result := 0;
  { The Wayland output is the primary XComponent (window-sized), not the
    physical display.  Prefer the host's display size for screen-wide
    queries; the output path stays as the pre-host fallback. }
  HasDisplay := WLGetWindowMetrics(0, M) and
                (M.display_width > 0) and (M.display_height > 0);
  case nIndex of
    SM_CXSCREEN, SM_CXFULLSCREEN:
      begin
        if HasDisplay then Result := M.display_width
        else
        begin
          Out_ := WLPrimaryOutput;
          if Out_ <> nil then Result := Out_.CurrentWidthPx else Result := 1024;
        end;
      end;
    SM_CYSCREEN, SM_CYFULLSCREEN:
      begin
        if HasDisplay then Result := M.display_height
        else
        begin
          Out_ := WLPrimaryOutput;
          if Out_ <> nil then Result := Out_.CurrentHeightPx else Result := 1024;
        end;
      end;
    SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN:
      begin
        if HasDisplay then
        begin
          if nIndex = SM_CXVIRTUALSCREEN then Result := M.display_width
          else Result := M.display_height;
          Exit;
        end;
        { Bounding box across every output. Wayland places each output at
          a compositor-chosen origin (XPos, YPos); the right/bottom edge
          is XPos + Width / YPos + Height. The virtual screen is the union. }
        if (FWlOutputs = nil) or (FWlOutputs.Count = 0) then
        begin
          Result := 1024;
          Exit;
        end;
        MaxR := 0; MaxB := 0;
        for i := 0 to FWlOutputs.Count - 1 do
        begin
          Out_ := TWaylandOutput(FWlOutputs[i]);
          if (Out_.CurrentWidthPx <= 0) or (Out_.CurrentHeightPx <= 0) then Continue;
          R := Out_.XPos + Out_.CurrentWidthPx;
          B := Out_.YPos + Out_.CurrentHeightPx;
          if R > MaxR then MaxR := R;
          if B > MaxB then MaxB := B;
        end;
        if nIndex = SM_CXVIRTUALSCREEN then Result := MaxR else Result := MaxB;
      end;
    SM_CMONITORS:
      if FWlOutputs <> nil then Result := FWlOutputs.Count else Result := 1;
    { Scrollbar thickness -- referenced by TCustomScrollBar's preferred
      size (CalculatePreferredSize at scrollbar.inc:142) and by TCDScrollBars
      when sizing the per-control overlay bars. Native backends derive this
      from the OS theme; pick a Win2k-ish default that matches what
      TCDDrawerCommon.DrawScrollBar paints. }
    SM_CXVSCROLL, SM_CYVSCROLL,
    SM_CXHSCROLL, SM_CYHSCROLL:
      Result := Max(1, MulDiv(16, Screen.PixelsPerInch, 96));
    SM_CXICON, SM_CYICON:
      Result := Max(1, MulDiv(32, Screen.PixelsPerInch, 96));
    SM_CXSMICON, SM_CYSMICON:
      Result := Max(1, MulDiv(16, Screen.PixelsPerInch, 96));
  end;
end;

{ Screen-space rectangle of a form or control.  The host metrics supplied
  by bridge v2 give the content origin; ClientToScreen already converts
  form-client coordinates into that same space (and adds ancestor
  offsets for a child control), while GetWindowSize returns the realized
  client/control size.  Keep the result in that hybrid space: it is the
  space LCL's ControlOrigin/ControlToScreen and the popup code expect. }
function TCDWidgetSet.GetWindowRect(Handle: HWND; var ARect: TRect): Integer;
var
  P: TPoint;
  C: TCDBaseControl;
  WC: TWinControl;
begin
  Result := 0;
  if Handle = 0 then Exit;
  P := Point(0, 0);
  if not ClientToScreen(Handle, P) then Exit;
  { GetWindowSize uses TCDWinControl.Region for controls.  Some injected
    controls have no useful region before their first paint; using the LCL
    control's realized Width/Height is deterministic and matches what the
    paint pass lays out.  For a form GetWinControl returns its LCLForm. }
  if not (TObject(Handle) is TCDBaseControl) then Exit;
  C := TCDBaseControl(Handle);
  WC := C.GetWinControl;
  if WC = nil then Exit;
  ARect := Bounds(P.X, P.Y, WC.Width, WC.Height);
  Result := 1;
end;

function TCDWidgetSet.BackendGetWindowRelativePosition(Handle: hwnd;
  var Left, Top: Integer): boolean;
var
  WI: TWaylandWindowInfo;
  M: TWlWindowMetrics;
begin
  { Wayland clients have no global position of their own.  On OHOS the
    host reports the window's content origin through bridge v2, which is
    the same origin ClientToScreen uses.  Return it when available; keep
    the form-local (0,0) fallback for early startup or a missing host. }
  Left := 0;
  Top  := 0;
  Result := True;
  if Handle = 0 then Exit;
  WI := TWaylandWindowInfo(Handle);
  if (WI = nil) or (WI.Surface = nil) then Exit;
  if WLGetWindowMetrics(WI.Surface.Id, M) then
  begin
    Left := M.content_left;
    Top  := M.content_top;
  end;
end;

function TCDWidgetSet.BackendGetWindowSize(Handle: hwnd;
  var Width, Height: Integer): boolean;
var
  WI: TWaylandWindowInfo;
begin
  Result := False;
  if Handle = 0 then Exit;
  WI := TWaylandWindowInfo(Handle);
  if WI.LCLForm = nil then Exit;
  Width  := WI.LCLForm.Width;
  Height := WI.LCLForm.Height;
  Result := True;
end;

function TCDWidgetSet.BackendInvalidateRect(aHandle: HWND; Rect: pRect;
  bErase: Boolean): Boolean;
var
  WI: TWaylandWindowInfo;
  Ctrl: TWinControl;
begin
  { TODO: optimization. This invalidates the whole window regardless of
    Rect; accumulate per-region damage and pass it to
    wl_surface.damage_buffer. }
  Result := False;
  if aHandle = 0 then Exit;
  { aHandle is an LCL handle: for a form that is the width info itself, but
    for any other control it is the injected TCDWinControl. Casting that to
    TWaylandWindowInfo would type-pun unrelated fields (both descend from
    TCDBaseControl but diverge after it), so resolve the owning form
    instead. Without this, invalidating a control (a memo whose Lines
    changed, a pressed button, ...) never marks any window for repaint and
    the control only refreshes when some other event repaints the form. }
  Ctrl := TCDBaseControl(aHandle).GetWinControl;
  if Ctrl = nil then Exit;
  if Ctrl is TCustomForm then
    WI := TWaylandWindowInfo(TCustomForm(Ctrl).Handle)
  else
    WI := WLFindFormWindowInfo(Ctrl);
  if WI = nil then Exit;
  { A container's invalidation usually comes from one of its graphic
    children (a TTyProgressBar repainting during its animation, a label
    whose caption changed). The normal fast path skips containers and
    graphic controls, so ask for one full paint instead. Leaf windowed
    controls (buttons, trackbars, edits) are painted by the child-control
    pass and do not need this. }
  if (Ctrl is TCustomForm) or (Ctrl.ControlCount > 0) then
    WI.NeedsFullPaint := True;
  WI.PendingDraw := True;
  Result := True;
end;

function TCDWidgetSet.MessageBox(hWnd: HWND; lpText, lpCaption: PChar;
  uType: Cardinal): integer;
begin
  { Use the widgetset-independent LCL message box. It creates an LCL
    modal dialog instead of relying on a compositor/native toolkit API. }
  Result := DefaultMessageBox(lpText, lpCaption, uType);
end;

function TCDWidgetSet.BackendSetFocus(hWnd: HWND): HWND;
begin
  { TODO: wire xdg_activation_v1 if/when the LCL can provide an
    activation token from recent user input. Arbitrary focus stealing is
    intentionally not available on Wayland. }
  Result := 0;
end;

function TCDWidgetSet.ScreenToClient(Handle: HWND; var P: TPoint): Integer;
var
  CDC: TCDBaseControl;
  WC: TWinControl;
  WI: TWaylandWindowInfo;
  M: TWlWindowMetrics;
  Origin: TPoint;
begin
  { Strict inverse of ClientToScreen: remove the form's screen content
    origin (bridge v2), then the scroll-aware control origin.  Without
    host metrics this degrades to the old no-op. }
  Result := 0;
  if Handle = 0 then Exit;
  CDC := TCDBaseControl(Handle);
  { Same control/form handle resolution as ClientToScreen (TCDForm
    returns its LCLForm, so form handles subtract the host origin too). }
  if CDC <> nil then WC := CDC.GetWinControl
  else                WC := nil;
  if WC <> nil then
  begin
    WI := WLFindFormWindowInfo(WC);
    if (WI <> nil) and (WI.Surface <> nil) and
       WLGetWindowMetrics(WI.Surface.Id, M) then
    begin
      Dec(P.X, M.content_left);
      Dec(P.Y, M.content_top);
    end;
    Origin := FindControlPositionRelativeToTheForm(WC, True);
    Dec(P.X, Origin.X);
    Dec(P.Y, Origin.Y);
  end;
  Result := 1;
end;

{ ---------------------------------------------------------------------------
  Font registration hooks (Phase 2)
  --------------------------------------------------------------------------- }

function CDWLSanitizeFontToken(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if C in ['a'..'z', '0'..'9'] then
      Result := Result + C
    else if C in ['A'..'Z'] then
      Result := Result + LowerCase(C)
    else if (C = '_') or (C = '-') then
      Result := Result + C
    else if C = ' ' then
      Result := Result + '_';
  end;
  if Result = '' then Result := 'font';
end;

function WlRegisterFontFile(const APath: string): string;
begin
  Result := '';
  if not WlFontFallbackActive then Exit;
  Result := WlFonts.RegisterFontPath(APath);
  if Result <> '' then
  begin
    if CDWLFamilyCache <> nil then
      CDWLFamilyCache.Clear;
    CDWLCachedFontPath := '';
    CDWLFontPathSearched := False;
  end;
end;

function CDWLHash32(AData: Pointer; ASize: PtrUInt): LongWord;
var
  P: PByte;
  I: PtrUInt;
begin
  Result := 2166136261;
  P := PByte(AData);
  for I := 0 to ASize - 1 do
  begin
    Result := Result xor P[I];
    Result := Result * 16777619;
  end;
end;

function WlRegisterFontMemory(AData: Pointer; ASize: PtrUInt;
  const AFamily: string): string;
var
  Dir, FileName, Path, Home, OldPath, Pattern: string;
  Fs: TFileStream;
  FamilyToken, Token: string;
  ContentHash: LongWord;
  SR: TSearchRec;
begin
  Result := '';
  if (AData = nil) or (ASize = 0) then Exit;
  if not WlFontFallbackActive then Exit;

  Home := GetEnvironmentVariable('HOME');
  if Home <> '' then
    Dir := IncludeTrailingPathDelimiter(Home) + 'fonts'
  else
    Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'wlfonts';
  if not DirectoryExists(Dir) then
    if not ForceDirectories(Dir) then Exit;

  FamilyToken := LowerCase(Trim(AFamily));
  if FamilyToken = '' then FamilyToken := 'pack';
  Token := CDWLSanitizeFontToken(FamilyToken);
  ContentHash := CDWLHash32(AData, ASize);
  FileName := 'wlicon_' + Token + '_' +
    IntToStr(ASize) + '_' + IntToHex(ContentHash, 8) + '.ttf';
  Path := IncludeTrailingPathDelimiter(Dir) + FileName;

  { Remove older spills of the same icon family so an upgrade cannot keep
    resolving the previous font copy from $HOME/fonts. }
  Pattern := IncludeTrailingPathDelimiter(Dir) + 'wlicon_' + Token + '_*.ttf';
  if FindFirst(Pattern, faAnyFile, SR) = 0 then
  begin
    try
      repeat
        if (SR.Attr and faDirectory) = 0 then
        begin
          OldPath := IncludeTrailingPathDelimiter(Dir) + SR.Name;
          if not SameText(OldPath, Path) then
            DeleteFile(OldPath);
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

  if not FileExists(Path) then
  begin
    try
      Fs := TFileStream.Create(Path, fmCreate);
      try
        Fs.WriteBuffer(PByte(AData)^, LongInt(ASize));
      finally
        Fs.Free;
      end;
    except
      Exit('');
    end;
  end;

  Result := WlRegisterFontFile(Path);
end;
