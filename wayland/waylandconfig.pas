unit waylandconfig;

{ User-tunable Wayland window chrome.

  Values are read from $HOME/lcl_wayland.ini once at unit initialization.
  A missing or malformed file leaves the values below untouched, so startup
  never depends on the file being present.

  [ui]
  window_border=1          ; 0 or 1 px solid border around normal windows
  popup_border=0           ; 0 or 1 px solid border around popup menus
  window_shadow=1          ; OHOS soft shadow around normal windows (ArkTS)
  popup_shadow=1           ; OHOS soft shadow around popups (ArkTS)
  window_border_color=#C0C0C0
  popup_border_color=#C0C0C0

  Borders are painted here, on the outermost content pixels of the Wayland
  surface. Shadows are supplied by OHOS (the native surface is opaque, so a
  client-side alpha ring would render as a black frame); ArkTS reads the
  same file for window_shadow / popup_shadow.
}

{$mode objfpc}{$H+}

interface

var
  { 0 or 1, clamped by the loader. }
  WLWindowBorderWidth: LongInt = 1;
  WLPopupBorderWidth: LongInt = 0;
  WLWindowShadowEnabled: Boolean = True;
  WLPopupShadowEnabled: Boolean = True;
  { $AARRGGBB, ready for the BGRA surface pixels. }
  WLWindowBorderColor: LongWord = $FFC0C0C0;
  WLPopupBorderColor: LongWord = $FFC0C0C0;

procedure LoadWaylandConfig;

implementation

uses
  SysUtils, Classes;

function ParseBool(const S: string; ADefault: Boolean): Boolean;
var
  V: string;
begin
  V := LowerCase(Trim(S));
  if (V = '1') or (V = 'true') or (V = 'yes') or (V = 'on') then
    Exit(True);
  if (V = '0') or (V = 'false') or (V = 'no') or (V = 'off') then
    Exit(False);
  Result := ADefault;
end;

function ParseColor(const S: string; ADefault: LongWord): LongWord;
var
  V: string;
  RGB: LongInt;
begin
  Result := ADefault;
  V := Trim(S);
  if (V <> '') and (V[1] = '#') then Delete(V, 1, 1);
  if Length(V) <> 6 then Exit;
  try
    RGB := StrToInt('$' + V);
  except
    Exit;
  end;
  { TColor-style input is RRGGBB; surface pixels are AARRGGBB. }
  Result := $FF000000 or LongWord(RGB and $00FFFFFF);
end;

function ClampBorder(Value: LongInt): LongInt;
begin
  if Value > 0 then Result := 1 else Result := 0;
end;

procedure LoadWaylandConfig;
var
  Home, FileName, Line, Key, Value, Section: string;
  Lines: TStringList;
  I, P: Integer;
begin
  Home := GetEnvironmentVariable('HOME');
  //if Home = '' then Exit;
  FileName := IncludeTrailingPathDelimiter(Home) + 'lcl_wayland.ini';
  if not FileExists(FileName) then 
  begin 
    FileName := 'lcl_wayland.ini';
    if not FileExists(FileName) then
      Exit;
  end;

  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(FileName);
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
      if Section <> 'ui' then Continue;
      P := Pos('=', Line);
      if P <= 0 then Continue;
      Key := LowerCase(Trim(Copy(Line, 1, P - 1)));
      Value := Trim(Copy(Line, P + 1, MaxInt));
      if Key = 'window_border' then
        WLWindowBorderWidth := ClampBorder(StrToIntDef(Value, WLWindowBorderWidth))
      else if Key = 'popup_border' then
        WLPopupBorderWidth := ClampBorder(StrToIntDef(Value, WLPopupBorderWidth))
      else if Key = 'window_shadow' then
        WLWindowShadowEnabled := ParseBool(Value, WLWindowShadowEnabled)
      else if Key = 'popup_shadow' then
        WLPopupShadowEnabled := ParseBool(Value, WLPopupShadowEnabled)
      else if Key = 'window_border_color' then
        WLWindowBorderColor := ParseColor(Value, WLWindowBorderColor)
      else if Key = 'popup_border_color' then
        WLPopupBorderColor := ParseColor(Value, WLPopupBorderColor);
    end;
  finally
    Lines.Free;
  end;
end;

initialization
  LoadWaylandConfig;

end.
