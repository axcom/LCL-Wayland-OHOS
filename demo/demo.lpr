{$ifdef OHOS}
library demo;
{$else}
program demo;
{$endif}

{$mode objfpc}{$H+}
uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, SysUtils, LCLTranslator,
  {$ifdef OHOS}customdrawn_waylandproc, lcl_ohos_system,{$endif}
  mainform;

{$R *.res}

// Search upward from the exe for a 'languages' folder holding the demo.<lang>.po catalogs (robust
// to running from the project dir, lib/<cpu>-<os>/, or a macOS .app bundle).
function LangDir: string;
var Dir: string; i: Integer;
begin
  Dir := ExtractFilePath(ExpandFileName({$ifdef OHOS}WLSystemArgv0{$else}ParamStr(0){$endif}));
  for i := 1 to 8 do
  begin
    if DirectoryExists(Dir + 'languages') then Exit(Dir + 'languages' + PathDelim);
    Dir := ExtractFilePath(ExcludeTrailingPathDelimiter(Dir));
    if Dir = '' then Break;
  end;
  Result := 'languages' + PathDelim;
end;

{$ifdef OHOS}
// Translate an OHOS locale tag (zh-Hans, zh-Hant-TW, en-US) into the LCL
// locale id used by the .po file names (zh_CN, zh_TW, en_US).
function LocaleToLangID(const ALocale: string): string;
var
  S: string;
  i: Integer;
begin
  S := Trim(ALocale);
  if S = '' then Exit('');
  for i := 1 to Length(S) do
    if S[i] = '-' then S[i] := '_';
  i := Pos('.', S);
  if i > 0 then S := Copy(S, 1, i - 1);
  i := Pos('@', S);
  if i > 0 then S := Copy(S, 1, i - 1);
  if (S = 'zh') or (S = 'zh_Hans') or (Pos('zh_Hans_', S) = 1) then
    Result := 'zh_CN'
  else if (S = 'zh_Hant') or (Pos('zh_Hant_', S) = 1) then
    Result := 'zh_TW'
  else
    Result := S;
end;

// The host delivers AppConfig.APP_ARGS to RunMain (e.g. --lang=zh_CN), but
// LCL's SetDefaultLang reads the FPC RTL ParamStr/ParamCount, which in an
// OHOS app is the host process command line (dlopen'ed library), not our
// argv.  Resolve the language from lcl_ohos_system / the OS state snapshot
// instead, and pass the catalog base name explicitly since ParamStr(0) is
// also the host process rather than libdemo.so.
function DemoLang: string;
var
  L: string;
begin
  Result := WLSystemArgValue('--lang');
  if Result = '' then
    Result := WLSystemArgValue('-l');
  if Result <> '' then Exit;
  L := WLSystemState.Config.Locale;
  if L = '' then L := WLSystemState.Config.Language;
  Result := LocaleToLangID(L);
  if Result = '' then
    Result := LocaleToLangID(GetEnvironmentVariable('LANG'));
end;
{$endif}

{$ifdef OHOS}
function RunMain(AArgc: Integer; AArgv: PPChar): Integer; cdecl; export;
var
  Lang, DemoRes, TyRes: string;
begin
  { Save argv built by the host from AppConfig.APP_ARGS (only argv[0] is
    fixed).  No Want parsing here; want events arrive through the channel.
    MainProc has no arguments, so it passes argc=0/nil. }
  WLSystemInitFromArgv(AArgc, AArgv);
  { Reverse bridge: pull the host window services from libentry.so.  The
    host resolves RunMain first, then falls back to MainProc. }
  if WLBridgeConnect then ;
{$else}
begin
{$endif}  
  DefaultSystemCodePage := CP_UTF8;
  RequireDerivedFormResource := True;
  Application.Scaled:=True;
  Application.Initialize;
  {$ifdef OHOS}
  // Apply the initial system state snapshot (cfg.language/cfg.locale) before
  // choosing the UI language, like the Wayland startup template.
  WLSystemMarkReady;
  WLSystemPump;
  Lang := DemoLang;
  // Apply the UI language BEFORE any form is created, so the LRSTranslator translates captions
  // during streaming (the reliable path — not runtime re-translation of an already-shown form).
  // The language and catalog name are explicit: on OHOS the host argv is not the RTL ParamStr,
  // and ParamStr(0) is the host process, not libdemo.so.
  DemoRes := SetDefaultLang(Lang, LangDir, 'demo');
  // SetDefaultLang only loads languages/demo.<lang>.po. The tyControls
  // package's own resourcestrings (dialog buttons/labels etc.) live in a separate catalog and need
  // their own load, or they stay at their English msgids no matter what UI language is active.
  TyRes := TranslateUnitResourceStringsEx(Lang, LangDir, 'tycontrols', 'tyControls.StrConsts');
  {$else}
  // Apply the OS UI language BEFORE any form is created, so the LRSTranslator translates captions
  // during streaming (the reliable path — not runtime re-translation of an already-shown form).
  // SetDefaultLang('') autodetects the OS locale (or a --lang= param) + loads languages/demo.<lang>.po.
  SetDefaultLang('', LangDir, 'demo');
  // SetDefaultLang only loads languages/demo.<lang>.po. The tyControls
  // package's own resourcestrings (dialog buttons/labels etc.) live in a separate catalog and need
  // their own load, or they stay at their English msgids no matter what UI language is active.
  TranslateUnitResourceStringsEx('', LangDir, 'tycontrols', 'tyControls.StrConsts');
  {$endif}
  Application.CreateForm(TDemoMainForm, DemoMainForm);
  Application.Run;
{$ifdef OHOS}
end;
exports RunMain;  
{$endif}  
end.
