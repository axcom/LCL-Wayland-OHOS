{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }
unit CustomDrawn_Common;

{$mode objfpc}{$H+}

{ Derive CD_Wayland here too: lazbuild/IDE compile the LCL package without
  -dCD_Wayland, and this unit uses it to pick the 96-DPI baseline below. }
{$I customdrawndefines.inc}

interface

uses
  // RTL / FCL
  Classes, SysUtils, Types, Math, fpcanvas, fpimage,
  // LazUtils
  lazutf8,
  // LCL -> Use only TForm, TWinControl, TCanvas and TLazIntfImage
  Graphics, Controls, LCLType, LCLProc,
  // Others only for types
  StdCtrls, ComCtrls, Forms,
  //
  customdrawndrawers, ExtCtrls;

type

  { TCDDrawerCommon }

  TCDDrawerCommon = class(TCDDrawer)
  public
    function  PalDefaultUsesNativePalette: Boolean; override;
    procedure LoadFallbackPaletteColors; override;
    // General
    function GetMeasures(AMeasureID: Integer): Integer; override;
    function GetMeasuresEx(ADest: TCanvas; AMeasureID: Integer;
      AState: TCDControlState; AStateEx: TCDControlStateEx): Integer; override;
    procedure CalculatePreferredSize(ADest: TCanvas; AControlId: TCDControlID;
      AState: TCDControlState; AStateEx: TCDControlStateEx;
      var PreferredWidth, PreferredHeight: integer; WithThemeSpace, AAllowUseOfMeasuresEx: Boolean); override;
    function GetColor(AColorID: Integer): TColor; override;
    function GetClientArea(ADest: TCanvas; ASize: TSize; AControlId: TCDControlID;
      AState: TCDControlState; AStateEx: TCDControlStateEx): TRect; override;
    function DPIAdjustment(const AValue: Integer): Integer;
    // General drawing routines
    procedure DrawFocusRect(ADest: TFPCustomCanvas; ADestPos: TPoint; ASize: TSize); override;
    procedure DrawRaisedFrame(ADest: TCanvas; ADestPos: TPoint; ASize: TSize); override;
    procedure DrawFrame3D(ADest: TFPCustomCanvas; ADestPos: TPoint; ASize: TSize;
      const FrameWidth : integer; const Style : TBevelCut); override;
    procedure DrawSunkenFrame(ADest: TCanvas; ADestPos: TPoint; ASize: TSize); override;
    procedure DrawShallowSunkenFrame(ADest: TCanvas; ADestPos: TPoint; ASize: TSize); override;
    procedure DrawTickmark(ADest: TFPCustomCanvas; ADestPos: TPoint; AState: TCDControlState); override;
    procedure DrawSlider(ADest: TCanvas; ADestPos: TPoint; ASize: TSize; AState: TCDControlState); override;
    procedure DrawArrow(ADest: TCanvas; ADestPos: TPoint; ADirection: TCDControlState; ASize: Integer = 7); override;
    // Extra buttons drawing routines
    procedure DrawSmallCloseButton(ADest: TCanvas; ADestPos: TPoint); override;
    procedure DrawButtonWithArrow(ADest: TCanvas; ADestPos: TPoint; ASize: TSize; AState: TCDControlState); override;
    // TCDControl
    procedure DrawControl(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    // ===================================
    // Standard Tab
    // ===================================
    // TCDButton
    procedure DrawButton(ADest: TFPCustomCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDButtonStateEx); override;
    // TCDEdit
    procedure DrawEditBackground(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDEditStateEx); override;
    procedure DrawEditFrame(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDEditStateEx); override;
    procedure DrawCaret(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDEditStateEx); override;
    procedure DrawEdit(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDEditStateEx); override;
    // TCDCheckBox
    procedure DrawCheckBoxSquare(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    procedure DrawCheckBox(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    // TCDRadioButton
    procedure DrawRadioButtonCircle(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    procedure DrawRadioButton(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    // TCDComboBox
    procedure DrawComboBox(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDEditStateEx); override;
    // TCDListBox
    procedure DrawListBox(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDListBoxStateEx); override;
    // TCDCheckListBox
    procedure DrawCheckListBox(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDCheckListBoxStateEx); override;
    // TCDScrollBar
    procedure DrawScrollBar(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDPositionedCStateEx); override;
    // TCDGroupBox
    procedure DrawGroupBox(ADest: TFPCustomCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    // TCDPanel
    procedure DrawPanel(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDPanelStateEx); override;
    // ===================================
    // Additional Tab
    // ===================================
    procedure DrawStaticText(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDControlStateEx); override;
    // ===================================
    // Common Controls Tab
    // ===================================
    // TCDTrackBar
    procedure DrawTrackBar(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDPositionedCStateEx); override;
    // TCDProgressBar
    procedure DrawProgressBar(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDProgressBarStateEx); override;
    // TCDListView
    procedure DrawListView(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDListViewStateEx); override;
    procedure DrawReportListView(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDListViewStateEx); override;
    procedure DrawReportListViewItem(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      ACurItem: TCDListItems; AState: TCDControlState; AStateEx: TCDListViewStateEx); override;
    // TCDToolBar
    procedure DrawToolBar(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDToolBarStateEx); override;
    procedure DrawToolBarItem(ADest: TCanvas; ASize: TSize;
      ACurItem: TCDToolBarItem; AX, AY: Integer;
      AState: TCDControlState; AStateEx: TCDToolBarStateEx); override;
    // TCDCustomTabControl
    procedure DrawCTabControl(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDCTabControlStateEx); override;
    procedure DrawCTabControlFrame(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDCTabControlStateEx); override;
    procedure DrawTabSheet(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDCTabControlStateEx); override;
    procedure DrawTabs(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDCTabControlStateEx); override;
    procedure DrawTab(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDCTabControlStateEx); override;
    // TCDStatusBar
    procedure DrawStatusBar(ADest: TCanvas; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDStatusBarStateEx); override;
    // ===================================
    // Misc Tab
    // ===================================
    procedure DrawSpinEdit(ADest: TCanvas; ADestPos: TPoint; ASize: TSize;
      AState: TCDControlState; AStateEx: TCDSpinStateEx); override;
  end;

implementation

{ Route drawer TextOut calls through the Wayland dual-font callback when it
  is installed. Non-Wayland widgetsets keep TFPCustomCanvas.TextOut. }
procedure CDTextOutSafe(ADest: TFPCustomCanvas; X, Y: Integer; const S: string);
begin
  if Assigned(CDWLTextOutProc) then
    CDWLTextOutProc(ADest, X, Y, S)
  else
    ADest.TextOut(X, Y, S);
end;

const
  { customdrawn paints every control itself and, on a pure Wayland client,
    there is no portable API which exposes the compositor's theme colours
    (the desktop theme is GTK CSS, not a window-manager setting). The
    palette is therefore spelled out here, and it mirrors the light theme
    the desktop actually uses -- GNOME/Adwaita, the Ubuntu default -- so
    the result looks native instead of the historical Windows 2000 beige.
    NB: TColor is $00BBGGRR, hence the byte order of the #RRGGBB comments. }

  // #FFFFFF
  WIN2000_FRAME_WHITE = clWhite;
  // #D4D4D4
  WIN2000_FRAME_LIGHT_GRAY = $00D4D4D4;
  // #BDBDBD
  WIN2000_FRAME_GRAY = $00BDBDBD;
  // #7A7A7A
  WIN2000_FRAME_DARK_GRAY = $007A7A7A;

  WIN2000_DISABLED_TEXT = WIN2000_FRAME_GRAY;

  // #3584E4 -- Adwaita selected_bg_color
  WIN2000_SELECTION_BACKGROUND = $00E48435;

  // #F2F2F2
  WIN2000_SCROLLBAR_BACKGROUND = $00F2F2F2;
  WIN2000_LIGHTGRAY_BACKGROUND = $00F2F2F2;

  // #3584E4
  WIN2000_PROGRESSBAR_BLUE = $00E48435;

  // #EBEBEB -- Adwaita button face
  WIN2000_BTNFACE = $00EBEBEB;

  // #F6F5F4 -- Adwaita window background, used for TForm
  WIN2000_FORM    = $00F6F5F4;

{ TCDDrawerCommon }

function TCDDrawerCommon.PalDefaultUsesNativePalette: Boolean;
begin
  {$ifdef MSWindows}
  Result := True;
  {$else}
  Result := False;
  {$endif}
end;

procedure TCDDrawerCommon.LoadFallbackPaletteColors;
begin
  { These are the colours the LCL resolves for clXxx, so every place which
    paints with a system colour follows them automatically. }
  Palette.ScrollBar := $00F2F2F2;              // #F2F2F2
  Palette.Background := $002E3436;             // #36342E, desktop backdrop
  Palette.ActiveCaption := $00EBEBEB;          // #EBEBEB
  Palette.InactiveCaption := $00F6F5F4;        // #F5F4F6
  Palette.Menu := $00FFFFFF;
  Palette.Window := clWhite;                   // inside of an edit, list, ...
  Palette.WindowFrame := $00BDBDBD;            // #BDBDBD
  Palette.MenuText := $0036342E;               // #2E3436, Adwaita text
  Palette.WindowText := $0036342E;
  Palette.CaptionText := $0036342E;
  Palette.ActiveBorder := $00BDBDBD;
  Palette.InactiveBorder := $00BDBDBD;
  Palette.AppWorkspace := $00DEDDDA;           // #DADDDE
  Palette.Highlight := $00E48435;              // #3584E4
  Palette.HighlightText := $00FFFFFF;
  Palette.BtnFace := WIN2000_BTNFACE;
  Palette.BtnShadow := $00BDBDBD;
  Palette.GrayText := $00929292;               // #929292, insensitive text
  Palette.BtnText := $0036342E;
  Palette.InactiveCaptionText := $00929292;
  Palette.BtnHighlight := $00FFFFFF;
  Palette.color3DDkShadow := $007A7A7A;
  Palette.color3DLight := $00FFFFFF;
  Palette.InfoText := $0036342E;
  Palette.InfoBk := $00F5F5F5;
    //
  Palette.HotLight := $00E48435;
  Palette.GradientActiveCaption := $00EBEBEB;
  Palette.GradientInactiveCaption := $00F6F5F4;
  Palette.MenuHighlight := $00E48435;
  Palette.MenuBar := $00F6F5F4;
  Palette.Form := WIN2000_FORM;
end;

function TCDDrawerCommon.GetMeasures(AMeasureID: Integer): Integer;
begin
  case AMeasureID of
  TCDEDIT_LEFT_TEXT_SPACING: Result := 6;
  TCDEDIT_RIGHT_TEXT_SPACING: Result := 3;
  TCDEDIT_TOP_TEXT_SPACING: Result := 3;
  TCDEDIT_BOTTOM_TEXT_SPACING: Result := 3;
  //
  TCDCHECKBOX_SQUARE_HALF_HEIGHT: Result := Floor(GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT)/2);
  TCDCHECKBOX_SQUARE_HEIGHT: Result := DPIAdjustment(13);
  //
  TCDCOMBOBOX_DEFAULT_HEIGHT: Result := 21;
  //
  TCDRADIOBUTTON_CIRCLE_HEIGHT: Result := DPIAdjustment(13);
  //
  TCDSCROLLBAR_BUTTON_WIDTH: Result := 17;
  TCDSCROLLBAR_LEFT_SPACING: Result := 17;
  TCDSCROLLBAR_RIGHT_SPACING: Result := 17;
  TCDSCROLLBAR_LEFT_BUTTON_POS: Result := 0;
  TCDSCROLLBAR_RIGHT_BUTTON_POS: Result := -17;
  //
  TCDTRACKBAR_LEFT_SPACING: Result := 9;
  TCDTRACKBAR_RIGHT_SPACING: Result := 9;
  TCDTRACKBAR_TOP_SPACING: Result := 5;
  TCDTRACKBAR_FRAME_HEIGHT: Result := DPIAdjustment(17);
  //
  TCDLISTVIEW_COLUMN_LEFT_SPACING:  Result := 10;
  TCDLISTVIEW_COLUMN_RIGHT_SPACING: Result := 10;
  TCDLISTVIEW_COLUMN_TEXT_LEFT_SPACING:  Result := 5;
  TCDLISTVIEW_LINE_TOP_SPACING: Result := 3;
  TCDLISTVIEW_LINE_BOTTOM_SPACING: Result := 3;
  //
  TCDTOOLBAR_ITEM_SPACING: Result := 2;
  TCDTOOLBAR_ITEM_ARROW_WIDTH: Result := 7;
  TCDTOOLBAR_ITEM_BUTTON_DEFAULT_WIDTH: Result := 23;
  TCDTOOLBAR_ITEM_ARROW_RESERVED_WIDTH: Result := 35 - 23;
  TCDTOOLBAR_ITEM_SEPARATOR_DEFAULT_WIDTH: Result := 8;
  TCDTOOLBAR_DEFAULT_HEIGHT: Result := 26;
  //
  TCDCTABCONTROL_CLOSE_TAB_BUTTON_WIDTH: Result := 10;
  TCDCTABCONTROL_CLOSE_TAB_BUTTON_EXTRA_SPACING: Result := 10;
  else
    Result := 0;
  end;
end;

function TCDDrawerCommon.GetMeasuresEx(ADest: TCanvas; AMeasureID: Integer;
  AState: TCDControlState; AStateEx: TCDControlStateEx): Integer;
const
  TCDTabControl_Common_TabCaptionExtraWidth = 20;
var
  ATabsStateEx: TCDCTabControlStateEx absolute AStateEx;
  lCaption: String;
  lTabWidth, i, t: Integer;
  IsPainting: Boolean = False;
begin
  ADest.Font.Assign(AStateEx.Font);

  case AMeasureID of
  TCDCONTROL_CAPTION_WIDTH:  Result := ADest.TextWidth(AStateEx.Caption);
  TCDCONTROL_CAPTION_HEIGHT: Result := ADest.TextHeight(cddTestStr);
  TCDCTABCONTROL_TAB_HEIGHT: Result := ADest.TextHeight(cddTestStr)+10;
  TCDCTABCONTROL_TAB_WIDTH:
  begin
    if ATabsStateEx.CurTabIndex < ATabsStateEx.TabCount then
    begin
      lCaption := ATabsStateEx.Tabs.Strings[ATabsStateEx.CurTabIndex];
      Result := ADest.TextWidth(lCaption) + TCDTabControl_Common_TabCaptionExtraWidth;
      if (nboShowCloseButtons in ATabsStateEx.Options) then
        Result := Result + GetMeasures(TCDCTABCONTROL_CLOSE_TAB_BUTTON_WIDTH)
          + GetMeasures(TCDCTABCONTROL_CLOSE_TAB_BUTTON_EXTRA_SPACING);
    end
    // in any other case we are referring to the aditional + button for adding a new tab
    else
      Result := ADest.TextWidth('+') + TCDTabControl_Common_TabCaptionExtraWidth;
  end;
  TCDCTABCONTROL_TAB_LEFT_POS:
  begin
    Result := 0;
    for i := 0 to ATabsStateEx.CurTabIndex-1 do
    begin
      if i = ATabsStateEx.LeftmostTabVisibleIndex then IsPainting := True;

      if IsPainting then
      begin
        t := ATabsStateEx.CurTabIndex;
        ATabsStateEx.CurTabIndex := i;
        Result := Result + GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_WIDTH, AState, AStateEx);
        ATabsStateEx.CurTabIndex := t;
      end;
    end;
  end;
  TCDCTABCONTROL_CLOSE_BUTTON_POS_X:
  begin
    lTabWidth := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_WIDTH, AState, AStateEx);
    Result := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_LEFT_POS, AState, AStateEx)
      +lTabWidth
      -GetMeasures(TCDCTABCONTROL_CLOSE_TAB_BUTTON_WIDTH)
      -GetMeasures(TCDCTABCONTROL_CLOSE_TAB_BUTTON_EXTRA_SPACING);
  end;
  TCDCTABCONTROL_CLOSE_BUTTON_POS_Y:
  begin
    if ATabsStateEx.TabIndex = ATabsStateEx.CurTabIndex then Result := 8
    else Result := 10;
  end;
  else
    Result := 0;
  end;
end;

procedure TCDDrawerCommon.CalculatePreferredSize(ADest: TCanvas;
  AControlId: TCDControlID; AState: TCDControlState;
  AStateEx: TCDControlStateEx; var PreferredWidth, PreferredHeight: integer;
  WithThemeSpace, AAllowUseOfMeasuresEx: Boolean);
begin
  PreferredWidth := 0;
  PreferredHeight := 0;

  case AControlId of
  // In the LCL TEdit AutoSizes only its Height, so follow this here
  cidEdit: PreferredHeight := GetMeasuresEx(ADest, TCDCONTROL_CAPTION_HEIGHT, AState, AStateEx)+8;
  cidCheckBox, cidRadioButton:
  begin
    if AStateEx.AutoSize and AAllowUseOfMeasuresEx then
    begin
      PreferredWidth := GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT);
      PreferredWidth := PreferredWidth
        + GetMeasuresEx(ADest, TCDCONTROL_CAPTION_WIDTH, AState, AStateEx) + 6;
    end;

    PreferredHeight := GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT);
    if AAllowUseOfMeasuresEx then
      PreferredHeight := Max(PreferredHeight,
        GetMeasuresEx(ADest, TCDCONTROL_CAPTION_HEIGHT, AState, AStateEx));
  end;
  // In the LCL TComboBox AutoSizes only its Height, so follow this here
  cidComboBox:
  begin
    PreferredHeight := GetMeasures(TCDCOMBOBOX_DEFAULT_HEIGHT);
    if AAllowUseOfMeasuresEx then
    begin
      { DrawEdit paints the caption at TCDEDIT_TOP_TEXT_SPACING and keeps
        TCDEDIT_BOTTOM_TEXT_SPACING free below it, with a 1px frame at both
        ends. The fixed 21px default only leaves room for a 14px line, i.e.
        a compact western face at 9pt. A CJK-capable face reports a taller
        line (DroidSansFallbackFull: asc 1.043em + desc 0.266em = 1.309em),
        so the glyph bottoms ended up glued to the lower frame. Derive the
        height from the face actually in use instead of hardcoding it. }
      PreferredHeight := Max(PreferredHeight,
        GetMeasuresEx(ADest, TCDCONTROL_CAPTION_HEIGHT, AState, AStateEx)
        + GetMeasures(TCDEDIT_TOP_TEXT_SPACING)
        + GetMeasures(TCDEDIT_BOTTOM_TEXT_SPACING)
        + 2);
    end;
  end;
  end;
end;

function TCDDrawerCommon.GetColor(AColorID: Integer): TColor;
begin
  case AColorId of
  TCDEDIT_BACKGROUND_COLOR:    Result := clWhite;
  TCDEDIT_TEXT_COLOR:          Result := clBlack;
  TCDEDIT_SELECTED_BACKGROUND_COLOR: Result := clBlue;
  TCDEDIT_SELECTED_TEXT_COLOR: Result := clWhite;
  TCDBUTTON_DEFAULT_COLOR:     Result := $00F1F5F5;
  else
    Result := clBlack;
  end;
end;

function TCDDrawerCommon.GetClientArea(ADest: TCanvas; ASize: TSize;
  AControlId: TCDControlID; AState: TCDControlState; AStateEx: TCDControlStateEx
  ): TRect;
var
  lWidth: Integer = 0;
  lRows: Integer = 1;
  lTabCtrlState : TCDCTabControlStateEx;
  lLastIndex, i, lIndex: Integer;
begin
  Result := Bounds(0, 0, ASize.cx, ASize.cy);

  case AControlId of
  cidCTabControl:
  begin
    lTabCtrlState := TCDCTabControlStateEx(AStateEx);
    lLastIndex := lTabCtrlState.TabCount - Ord(not(nboShowAddTabButton in lTabCtrlState.Options));
    if nboMultiLine in lTabCtrlState.Options then
    begin
      lIndex := lTabCtrlState.CurTabIndex;
      for i := 0 to lLastIndex do
      begin
        lTabCtrlState.TabIndex:=i;
        lWidth := lWidth + GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_WIDTH, AState, AStateEx);
        if lWidth > ASize.Width then
        begin
          lWidth:=0;
          Inc(lRows);
        end;
      end;
      lTabCtrlState.TabIndex:=lIndex;
    end;

    Result.Top := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_HEIGHT, AState, AStateEx)*lRows + 2;
    Result.Left := 2;
    Result.Right := Result.Right - 2;
    Result.Bottom := Result.Bottom - 2;
  end;
  end;
end;

function TCDDrawerCommon.DPIAdjustment(const AValue: Integer): Integer;
begin
  {$ifdef CD_Wayland}
  { Wayland now lays out at the real screen PPI; the drawer's design units
    are 96-DPI pixels, not the old Android 125-DPI baseline. }
  Result := Round(AValue * Screen.PixelsPerInch / 96);
  {$else}
  if Screen.PixelsPerInch <= 125 then Result := AValue
  else Result := Round(AValue * Screen.PixelsPerInch / 125);
  {$endif}
end;

procedure TCDDrawerCommon.DrawFocusRect(ADest: TFPCustomCanvas; ADestPos: TPoint;
  ASize: TSize);
begin
  ADest.Pen.FPColor := colWhite;
  ADest.Pen.Style := psSolid;
  ADest.Brush.Style := bsClear;
  ADest.Rectangle(ADestPos.X, ADestPos.Y, ADestPos.X + ASize.CX, ADestPos.Y + ASize.CY);
  ADest.Pen.FPColor := colBlack;
  ADest.Pen.Style := psDot;
  ADest.Rectangle(ADestPos.X, ADestPos.Y, ADestPos.X + ASize.CX, ADestPos.Y + ASize.CY);
end;

procedure TCDDrawerCommon.DrawRaisedFrame(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize);
begin
  // white lines in the left and top
  ADest.Pen.Style := psSolid;
  ADest.Brush.Style := bsClear;
  ADest.Pen.Color := WIN2000_FRAME_WHITE;
  ADest.MoveTo(ADestPos.X, ADestPos.Y+ASize.cy-1);
  ADest.LineTo(ADestPos.X, ADestPos.Y);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y);
  // Grey line on the inside left and top
  ADest.Pen.Color := WIN2000_FRAME_LIGHT_GRAY;
  ADest.MoveTo(ADestPos.X+1, ADestPos.Y+ASize.cy-2);
  ADest.LineTo(ADestPos.X+1, ADestPos.Y+1);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y+1);
  // Dark grey line on the right and bottom
  ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
  ADest.MoveTo(ADestPos.X,            ADestPos.Y+ASize.cy-1);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y+ASize.cy-1);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y);
  // Grey line on the inside right and bottom
  ADest.Pen.Color := WIN2000_FRAME_GRAY;
  ADest.MoveTo(ADestPos.X+1,          ADestPos.Y+ASize.cy-2);
  ADest.LineTo(ADestPos.X+ASize.cx-2, ADestPos.Y+ASize.cy-2);
  ADest.LineTo(ADestPos.X+ASize.cx-2, ADestPos.Y-1);
end;

procedure TCDDrawerCommon.DrawFrame3D(ADest: TFPCustomCanvas; ADestPos: TPoint; ASize: TSize;
    const FrameWidth : integer; const Style : TBevelCut);
var
  i, R, B: Integer;
  ARect: TRect;
begin
  { ARect.Right / ARect.Bottom are exclusive per LCL TRect convention,
    so the rightmost / bottommost drawable pixels are Right-1 / Bottom-1.
    GTK2 (gtk2winapi.inc Frame3d) and MUI (muiwinapi.inc Frame3d) do the
    same -1 adjustment; the previous code here used the exclusive values
    directly and lost the right and bottom edges of the outer iteration
    to clipping. }
  ARect := Bounds(ADestPos.X, ADestPos.Y, ASize.cx, ASize.cy);
  for i := 0 to FrameWidth-1 do
  begin
    R := ARect.Right - 1;
    B := ARect.Bottom - 1;
    case Style of
      bvLowered:
      begin
        ADest.Pen.Style := psSolid;
        ADest.Brush.Style := bsClear;
        ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_GRAY);
        ADest.MoveTo(ARect.Left, B);
        ADest.LineTo(ARect.Left, ARect.Top);
        ADest.LineTo(R,          ARect.Top);
        ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_WHITE);
        ADest.MoveTo(ARect.Left, B);
        ADest.LineTo(R,          B);
        ADest.LineTo(R,          ARect.Top);
      end;
      bvRaised:
      begin
        ADest.Pen.Style := psSolid;
        ADest.Brush.Style := bsClear;
        ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_WHITE);
        ADest.MoveTo(ARect.Left, B);
        ADest.LineTo(ARect.Left, ARect.Top);
        ADest.LineTo(R,          ARect.Top);
        ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_GRAY);
        ADest.MoveTo(ARect.Left, B);
        ADest.LineTo(R,          B);
        ADest.LineTo(R,          ARect.Top);
      end;
      bvSpace:
      begin
      end;
    end;

    InflateRect(ARect, -1, -1);
  end;
end;

procedure TCDDrawerCommon.DrawSunkenFrame(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize);
begin
  // The Frame, except the lower-bottom which is white anyway
  // outter top-right
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := WIN2000_FRAME_GRAY;
  ADest.MoveTo(ADestPos.X,            ADestPos.Y+ASize.cy-1);
  ADest.LineTo(ADestPos.X,            ADestPos.Y);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y);
  // inner top-right
  ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
  ADest.MoveTo(ADestPos.X+1,          ADestPos.Y+ASize.cy-2);
  ADest.LineTo(ADestPos.X+1,          ADestPos.Y+1);
  ADest.LineTo(ADestPos.X+ASize.cx-2, ADestPos.Y+1);
  // inner bottom-right
  ADest.Pen.Color := WIN2000_FRAME_LIGHT_GRAY;
  ADest.MoveTo(ADestPos.X+1,          ADestPos.Y+ASize.cy-2);
  ADest.LineTo(ADestPos.X+ASize.cx-2, ADestPos.Y+ASize.cy-2);
  ADest.LineTo(ADestPos.X+ASize.cx-2, ADestPos.Y);
  // outter bottom-right
  ADest.Pen.Color := WIN2000_FRAME_WHITE;
  ADest.MoveTo(ADestPos.X+1,          ADestPos.Y+ASize.cy-1);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y+ASize.cy-1);
  ADest.LineTo(ADestPos.X+ASize.cx-1, ADestPos.Y);
end;

procedure TCDDrawerCommon.DrawShallowSunkenFrame(ADest: TCanvas;
  ADestPos: TPoint; ASize: TSize);
begin
  // Inside area, there is no background because the control occupies the entire area
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := WIN2000_FRAME_GRAY;
  ADest.MoveTo(ADestPos.X, ADestPos.Y + ASize.cy);
  ADest.LineTo(ADestPos.X, ADestPos.Y);
  ADest.LineTo(ADestPos.X + ASize.cx, ADestPos.Y);
  ADest.Pen.Color := WIN2000_FRAME_WHITE;
  ADest.MoveTo(ADestPos.X, ADestPos.Y + ASize.cy-1);
  ADest.LineTo(ADestPos.X + ASize.cx-1, ADestPos.Y + ASize.cy-1);
  ADest.LineTo(ADestPos.X + ASize.cx-1, ADestPos.Y-1);
end;

procedure TCDDrawerCommon.DrawTickmark(ADest: TFPCustomCanvas; ADestPos: TPoint; AState: TCDControlState);
var
  i: Integer;
  lSpacing5, lFirstLinesEnd, lSecondLinesEnd: Integer;
begin
  if csfPartiallyOn in AState then
    ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_GRAY)
  else
    ADest.Pen.FPColor := colBlack;
  ADest.Pen.Style := psSolid;

  if Screen.PixelsPerInch <= 125 then
  begin
    // 4 lines going down and to the right
    for i := 0 to 3 do
      ADest.Line(ADestPos.X+1+i, ADestPos.Y+2+i, ADestPos.X+1+i, ADestPos.Y+5+i);
    // Now 5 lines going up and to the right
    for i := 4 to 8 do
     ADest.Line(ADestPos.X+1+i, ADestPos.Y+2+6-i, ADestPos.X+1+i, ADestPos.Y+5+6-i);
    Exit;
  end;

  lSpacing5 := DPIAdjustment(5);
  lFirstLinesEnd := DPIAdjustment(4)-1;
  lSecondLinesEnd := DPIAdjustment(9)-1;

  // 4 lines going down and to the right
  for i := 0 to lFirstLinesEnd do
    ADest.Line(ADestPos.X+2+i, ADestPos.Y+2+i, ADestPos.X+2+i, ADestPos.Y+lSpacing5+i);
  // Now 5 lines going up and to the right
  for i := lFirstLinesEnd+1 to lSecondLinesEnd do
    ADest.Line(ADestPos.X+2+i, ADestPos.Y+2+lFirstLinesEnd*2-i, ADestPos.X+2+i, ADestPos.Y+2+lFirstLinesEnd*2+lSpacing5-i);
end;

procedure TCDDrawerCommon.DrawSlider(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState);
var
  lPoints: array[0..4] of TPoint;
  lSliderBottom: Integer;
  lSpacing5, lSpacing10: Integer;
begin
  lSpacing5 := (ASize.cx-1)div 2;
  lSpacing10 := (ASize.cx-1);

  ADest.Brush.Color := Palette.BtnFace;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Color := WIN2000_FRAME_WHITE;

  if csfHorizontal in AState then
  begin
    lSliderBottom := ADestPos.Y+ASize.CY;
    // outter white frame
    lPoints[0] := Point(ADestPos.X+lSpacing5, lSliderBottom);
    lPoints[1] := Point(ADestPos.X, lSliderBottom-lSpacing5);
    lPoints[2] := Point(ADestPos.X, ADestPos.Y);
    lPoints[3] := Point(ADestPos.X+lSpacing10, ADestPos.Y);
    lPoints[4] := Point(ADestPos.X+lSpacing10, lSliderBottom-lSpacing5);
    ADest.Polygon(lPoints);
    // left-top inner frame
    ADest.Pen.Color := WIN2000_FRAME_LIGHT_GRAY;
    ADest.MoveTo(ADestPos.X+lSpacing5, lSliderBottom-1);
    ADest.LineTo(ADestPos.X+1, lSliderBottom-lSpacing5);
    ADest.LineTo(ADestPos.X+1, ADestPos.Y+1);
    ADest.LineTo(ADestPos.X+lSpacing10-1, ADestPos.Y+1);
    // right inner frame
    ADest.Pen.Color := WIN2000_FRAME_GRAY;
    ADest.MoveTo(ADestPos.X+lSpacing5, lSliderBottom-1);
    ADest.LineTo(ADestPos.X+lSpacing10-1, lSliderBottom-lSpacing5);
    ADest.LineTo(ADestPos.X+lSpacing10-1, ADestPos.Y);
    // right outter frame
    ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
    ADest.MoveTo(ADestPos.X+lSpacing5, lSliderBottom);
    ADest.LineTo(ADestPos.X+lSpacing10, lSliderBottom-lSpacing5);
    ADest.LineTo(ADestPos.X+lSpacing10, ADestPos.Y-1);
  end
  else
  begin
    lSliderBottom := ADestPos.Y+ASize.CY;
    // outter white frame
    lPoints[0] := Point(lSliderBottom, ADestPos.X+lSpacing5);
    lPoints[1] := Point(lSliderBottom-lSpacing5, ADestPos.X);
    lPoints[2] := Point(ADestPos.Y, ADestPos.X);
    lPoints[3] := Point(ADestPos.Y, ADestPos.X+lSpacing10);
    lPoints[4] := Point(lSliderBottom-lSpacing5, ADestPos.X+lSpacing10);
    ADest.Polygon(lPoints);
    // left-top inner frame
    ADest.Pen.Color := WIN2000_FRAME_LIGHT_GRAY;
    ADest.MoveTo(lSliderBottom-1, ADestPos.X+lSpacing5);
    ADest.LineTo(lSliderBottom-lSpacing5, ADestPos.X+1);
    ADest.LineTo(ADestPos.Y+1, ADestPos.X+1);
    ADest.LineTo(ADestPos.Y+1, ADestPos.X+lSpacing10-1);
    // right inner frame
    ADest.Pen.Color := WIN2000_FRAME_GRAY;
    ADest.MoveTo(lSliderBottom-1, ADestPos.X+lSpacing5);
    ADest.LineTo(lSliderBottom-lSpacing5, ADestPos.X+lSpacing10-1);
    ADest.LineTo(ADestPos.Y, ADestPos.X+lSpacing10-1);
    // right outter frame
    ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
    ADest.MoveTo(lSliderBottom, ADestPos.X+lSpacing5);
    ADest.LineTo(lSliderBottom-lSpacing5, ADestPos.X+lSpacing10);
    ADest.LineTo(ADestPos.Y-1, ADestPos.X+lSpacing10);
  end;
end;

procedure TCDDrawerCommon.DrawArrow(ADest: TCanvas; ADestPos: TPoint;
  ADirection: TCDControlState; ASize: Integer = 7);
var
  lPoints: array[0..2] of TPoint;
  lPos: TPoint;
  lSize, lSizeHalf: Integer;
begin
  lPos := ADestPos;
  lSize := ASize - 1;
  lSizeHalf := ASize div 2;
  // Move the arrow a little bit when a sunken state is passed
  if csfSunken in ADirection then lPos := Point(lPos.X+1, lPos.Y+1);

  if csfLeftArrow in ADirection then
  begin
    lPoints[0] := Point(lPos.X,           lPos.Y+lSizeHalf);// left point
    lPoints[1] := Point(lPos.X+lSizeHalf, lPos.Y+lSize);// lower point
    lPoints[2] := Point(lPos.X+lSizeHalf, lPos.Y);  // upper point
  end
  else if csfRightArrow in ADirection then
  begin
    lPoints[0] := Point(lPos.X+1,           lPos.Y);  // upper point
    lPoints[1] := Point(lPos.X+1,           lPos.Y+lSize);// lower point
    lPoints[2] := Point(lPos.X+1+lSizeHalf, lPos.Y+lSizeHalf);// right point
  end
  else if csfUpArrow in ADirection then
  begin
    lPoints[0] := Point(lPos.X+lSizeHalf, lPos.Y);  // upper point
    lPoints[1] := Point(lPos.X,           lPos.Y+lSizeHalf);// left point
    lPoints[2] := Point(lPos.X+lSize,     lPos.Y+lSizeHalf);// right point
  end
  else // downArrow
  begin
    lPoints[0] := Point(lPos.X,           lPos.Y+1);// left point
    lPoints[1] := Point(lPos.X+lSize,     lPos.Y+1);// right point
    lPoints[2] := Point(lPos.X+lSizeHalf, lPos.Y+1+lSizeHalf);// lower point
  end;
  ADest.Brush.Style := bsSolid;
  ADest.Brush.Color := clBlack;
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := clBlack;
  ADest.Polygon(lPoints);
end;

procedure TCDDrawerCommon.DrawSmallCloseButton(ADest: TCanvas; ADestPos: TPoint);
begin
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := clGray;
  ADest.Pen.Width := 4;
  ADest.Line(ADestPos.X, ADestPos.Y, ADestPos.X+10, ADestPos.Y+10);
  ADest.Line(ADestPos.X+9, ADestPos.Y, ADestPos.X-1, ADestPos.Y+10);
  ADest.Pen.Width := 1;
end;

procedure TCDDrawerCommon.DrawButtonWithArrow(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState);
begin
  // First the background color
  ADest.Brush.Color := WIN2000_BTNFACE;
  ADest.Brush.Style := bsSolid;
  ADest.FillRect(Bounds(ADestPos.X, ADestPos.Y, ASize.CX, ASize.CY));

  // Now the button frame
  if csfSunken in AState then DrawSunkenFrame(ADest, ADestPos, ASize)
  else DrawRaisedFrame(ADest, ADestPos, ASize);

  // Now the arrow
  DrawArrow(ADest, Point(ADestPos.X + ASize.CY div 4, ADestPos.Y + ASize.CY * 3 div 8), AState, ASize.CY div 2);
end;

procedure TCDDrawerCommon.DrawControl(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDControlStateEx);
var
  lColor: TColor;
begin
  // Background
  lColor := AStateEx.RGBColor;
  ADest.Brush.Color := lColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := lColor;
  ADest.FillRect(0, 0, ASize.cx, ASize.cy);
end;

{ Draw a button glyph without its background. TLazCanvas.StretchDraw
  ignores TransparentColor, so the LCL's 32x32 dialog icons used to be
  painted as opaque white squares on the button face. Scale and blit the
  glyph by hand instead, skipping every pixel that matches the icon's
  background colour (sampled at its bottom-left corner). Nearest-neighbour
  sampling is adequate for a 16..26px target. }
procedure DrawGlyphTransparent(ACanvas: TCanvas; const ADstRect: TRect;
  AGlyph: TGraphic);
var
  Src: TBitmap;
  SrcW, SrcH, DstW, DstH, X, Y, SX, SY: Integer;
  KeyColor, Pix: TColor;
begin
  if (AGlyph = nil) or AGlyph.Empty then Exit;
  DstW := ADstRect.Right - ADstRect.Left;
  DstH := ADstRect.Bottom - ADstRect.Top;
  if (DstW <= 0) or (DstH <= 0) then Exit;
  Src := TBitmap.Create;
  try
    Src.Assign(AGlyph);
    SrcW := Src.Width;
    SrcH := Src.Height;
    if (SrcW <= 0) or (SrcH <= 0) then Exit;
    KeyColor := Src.Canvas.Pixels[0, SrcH - 1];
    for Y := 0 to DstH - 1 do
    begin
      SY := Y * SrcH div DstH;
      if SY >= SrcH then SY := SrcH - 1;
      for X := 0 to DstW - 1 do
      begin
        SX := X * SrcW div DstW;
        if SX >= SrcW then SX := SrcW - 1;
        Pix := Src.Canvas.Pixels[SX, SY];
        if Pix <> KeyColor then
          ACanvas.Pixels[ADstRect.Left + X, ADstRect.Top + Y] := Pix;
      end;
    end;
  finally
    Src.Free;
  end;
end;

procedure TCDDrawerCommon.DrawButton(ADest: TFPCustomCanvas;
  ADestPos: TPoint; ASize: TSize; AState: TCDControlState; AStateEx: TCDButtonStateEx);
var
  Str: string;
  lGlyphLeftSpacing: Integer = 0;
  lGlyphExtra: Integer = 0;
  lTextOutPos: TPoint;
  lGlyphCaptionHeight: Integer;
  lGlyphW, lGlyphH: Integer;
  lTargetH: Integer;
  AccelPos, AccelXLeft, AccelXRight, AccelYTop: Integer;
begin
  // background
  ADest.Brush.Style := bsSolid;
  ADest.Brush.FPColor := AStateEx.FPRGBColor;
  ADest.Pen.FPColor := colWhite;
  ADest.Pen.Style := psSolid;
  ADest.Rectangle(0, 0, ASize.cx - 1, ASize.cy - 1);
  ADest.Pen.FPColor := colWhite;
  ADest.Line(0, 0, ASize.cx - 1, 0);
  ADest.Line(0, 0, 0, ASize.cy - 1);
  ADest.Pen.FPColor := colGray;
  ADest.Line(0, ASize.cy - 1, ASize.cx - 1, ASize.cy - 1);
  ADest.Line(ASize.cx - 1, ASize.cy - 1, ASize.cx - 1, -1);
  ADest.Pen.FPColor := TColorToFPColor($0099A8AC);
  ADest.Line(1, ASize.cy - 2, ASize.cx - 2, ASize.cy - 2);
  ADest.Line(ASize.cx - 2, ASize.cy - 2, ASize.cx - 2, 0);
  ADest.Pen.FPColor := TColorToFPColor($00E2EFF1);
  ADest.Line(1, 1, ASize.cx - 2, 1);
  ADest.Line(1, 1, 1, ASize.cy - 2);

  // Button image
  if csfSunken in AState then
  begin
    ADest.Brush.Style := bsSolid;
    ADest.Brush.FPColor := AStateEx.FPRGBColor;
    ADest.Pen.FPColor := colWhite;
    ADest.Pen.Style := psSolid;
    ADest.Rectangle(0, 0, ASize.cx - 1, ASize.cy - 1);
    ADest.Pen.FPColor := colGray;
    ADest.Line(0, 0, ASize.cx - 1, 0);
    ADest.Line(0, 0, 0, ASize.cy - 1);
    ADest.Pen.FPColor := colWhite;
    ADest.Line(0, ASize.cy - 1, ASize.cx - 1, ASize.cy - 1);
    ADest.Line(ASize.cx - 1, ASize.cy - 1, ASize.cx - 1, -1);
    ADest.Pen.FPColor := TColorToFPColor($00E2EFF1);
    ADest.Line(1, ASize.cy - 2, ASize.cx - 2, ASize.cy - 2);
    ADest.Line(ASize.cx - 2, ASize.cy - 2, ASize.cx - 2, 0);
    ADest.Pen.FPColor := TColorToFPColor($0099A8AC);
    ADest.Line(1, 1, ASize.cx - 2, 1);
    ADest.Line(1, 1, 1, ASize.cy - 2);
  end
  else if csfHasFocus in AState then
  begin
    if ADest is TCanvas then
      DrawFocusRect(TCanvas(ADest), Point(3, 3), Size(ASize.cx - 7, ASize.cy - 7));
  end;

  // Position calculations
  if ADest is TCanvas then
  begin
    ADest.Font.Assign(AStateEx.Font);
    Str := AStateEx.Caption;
    { LCL convention: '&X' marks X as the accelerator letter -- the &
      is removed for display, X gets an underline. The button caption
      arrives here straight from TCustomButton.Caption (e.g. '&Yes'
      from TBitBtn.Kind=bkYes). DeleteAmpersands strips the & and
      returns the position of the accelerator in the resulting Str so
      we can underline it after the TextOut. }
    AccelPos := DeleteAmpersands(Str);
    { Fit the glyph inside the button. LCL's built-in dialog icons are
      32x32 while the dialog buttons are only about 26px tall, so drawing
      them at natural size overflows the face and covers the caption.
      Shrink proportionally, keeping a 2px margin, then lay out caption
      and glyph side by side. }
    if AStateEx.Glyph.Empty then
    begin
      lGlyphW := 0;
      lGlyphH := 0;
    end
    else
    begin
      lGlyphW := AStateEx.Glyph.Width;
      lGlyphH := AStateEx.Glyph.Height;
      if (lGlyphH > 0) and (lGlyphH > ASize.cy - 4) then
      begin
        lGlyphW := Max(1, (lGlyphW * (ASize.cy - 4)) div lGlyphH);
        lGlyphH := ASize.cy - 4;
      end;

      { HiDPI: a 16x16 default glyph would remain physically small when
        the button and its caption have already been scaled by the screen
        PPI.  Grow it to the caption height, but never beyond the button
        face.  At 96 DPI a normal 16px glyph is taller than the caption,
        so this keeps the old appearance unchanged. }
      lTargetH := TCanvas(ADest).TextHeight(Str);
      if lTargetH > ASize.cy - 4 then lTargetH := ASize.cy - 4;
      if (lGlyphH > 0) and (lGlyphH < lTargetH) then
      begin
        lGlyphW := Max(1, (lGlyphW * lTargetH) div lGlyphH);
        lGlyphH := lTargetH;
      end;
    end;
    lGlyphCaptionHeight := Max(TCanvas(ADest).TextHeight(Str), lGlyphH);
    lTextOutPos.X := (ASize.cx - TCanvas(ADest).TextWidth(Str) - lGlyphW) div 2;
    lTextOutPos.Y := (ASize.cy - lGlyphCaptionHeight) div 2;
    lTextOutPos.X := Max(lTextOutPos.X, 5);
    lTextOutPos.Y := Max(lTextOutPos.Y, 5);

    // Button glyph
    if not AStateEx.Glyph.Empty then
    begin
      if csfSunken in AState then lGlyphExtra := 1;
      { Draw the icon with its background colour keyed out, so it blends
        with the button face instead of covering it with a white square. }
      DrawGlyphTransparent(TCanvas(ADest),
        Rect(lTextOutPos.X + lGlyphExtra, lTextOutPos.Y + lGlyphExtra,
             lTextOutPos.X + lGlyphExtra + lGlyphW,
             lTextOutPos.Y + lGlyphExtra + lGlyphH), AStateEx.Glyph);
      lGlyphLeftSpacing := lGlyphW + 5;
    end;

    // Button text
    lTextOutPos.X := lTextOutPos.X + lGlyphLeftSpacing;
    lTextOutPos.Y := (ASize.cy - TCanvas(ADest).TextHeight(Str)) div 2;
    ADest.Brush.Style := bsClear;
    ADest.Pen.Style := psSolid;
    if csfEnabled in AState then
    begin
      if csfSunken in AState then
      begin
        Inc(lTextOutPos.X);
        Inc(lTextOutPos.Y);
      end;
      CDTextOutSafe(ADest,lTextOutPos.X, lTextOutPos.Y, Str)
    end
    else
    begin
      // The disabled text is composed by a white shadow under it and a grey text
      TCanvas(ADest).Font.Color := clWhite;
      Inc(lTextOutPos.X);
      Inc(lTextOutPos.Y);
      TCanvas(ADest).TextOut(lTextOutPos.X, lTextOutPos.Y, Str);
      //
      TCanvas(ADest).Font.Color := WIN2000_DISABLED_TEXT;
      Dec(lTextOutPos.X);
      Dec(lTextOutPos.Y);
      CDTextOutSafe(ADest,lTextOutPos.X, lTextOutPos.Y, Str);
    end;
    { Underline the accelerator letter (the character that originally
      followed '&'). We don't have per-character TextOut coordinates,
      so use TextWidth on the prefix and the letter to find the slice
      of the baseline that needs a 1px line underneath. Pen colour is
      set explicitly because earlier draws (button bevel, focus rect)
      leave it at a near-white tint that disappears against the
      button's face on an unfocused button. }
    if AccelPos > 0 then
    begin
      AccelXLeft  := lTextOutPos.X
        + TCanvas(ADest).TextWidth(Copy(Str, 1, AccelPos - 1));
      AccelXRight := lTextOutPos.X
        + TCanvas(ADest).TextWidth(Copy(Str, 1, AccelPos));
      { TextHeight returns ascent+descent. The visible letter ends at
        the baseline (~ ascent), well above the bbox bottom. Drop the
        underline two pixels below the baseline -- close enough to the
        letter to read as an underline rather than a stray line near
        the focus rectangle. }
      AccelYTop   := lTextOutPos.Y + TCanvas(ADest).TextHeight(Str) - 3;
      ADest.Pen.Style := psSolid;
      if csfEnabled in AState then
        ADest.Pen.FPColor := TColorToFPColor(TCanvas(ADest).Font.Color)
      else
        ADest.Pen.FPColor := TColorToFPColor(WIN2000_DISABLED_TEXT);
      ADest.Line(AccelXLeft, AccelYTop, AccelXRight, AccelYTop);
    end;
  end;
end;

procedure TCDDrawerCommon.DrawEditBackground(ADest: TCanvas;
  ADestPos: TPoint; ASize: TSize; AState: TCDControlState;
  AStateEx: TCDEditStateEx);
begin
  // The background
  ADest.Brush.Color := clWhite;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Color := WIN2000_FRAME_WHITE;
  ADest.Pen.Style := psSolid;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);
end;

procedure TCDDrawerCommon.DrawEditFrame(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDEditStateEx);
begin
  // The Frame, except the lower-bottom which is white anyway
  // outter top-right
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := WIN2000_FRAME_GRAY;
  ADest.MoveTo(0, ASize.cy-1);
  ADest.LineTo(0, 0);
  ADest.LineTo(ASize.cx-1, 0);
  // inner top-right
  ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
  ADest.MoveTo(1, ASize.cy-2);
  ADest.LineTo(1, 1);
  ADest.LineTo(ASize.cx-2, 1);
  // inner bottom-right
  ADest.Pen.Color := WIN2000_FRAME_LIGHT_GRAY;
  ADest.MoveTo(1, ASize.cy-2);
  ADest.LineTo(ASize.cx-2, ASize.cy-2);
  ADest.LineTo(ASize.cx-2, 0);
end;

procedure TCDDrawerCommon.DrawCaret(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDEditStateEx);
var
  lTextTopSpacing, lCaptionHeight, lLineHeight, lLineTop: Integer;
  lControlText, lTmpText: string;
  lTextBottomSpacing, lCaretPixelPos, lPreeditOffset: Integer;
begin
  if not AStateEx.CaretIsVisible then Exit;

  if AStateEx.Lines.Count = 0 then lControlText := ''
  else lControlText := AStateEx.Lines.Strings[AStateEx.CaretPos.Y];
  lCaptionHeight := GetMeasuresEx(ADest, TCDCONTROL_CAPTION_HEIGHT, AState, AStateEx);
  lTextBottomSpacing := GetMeasures(TCDEDIT_BOTTOM_TEXT_SPACING);
  lTextTopSpacing := GetMeasures(TCDEDIT_TOP_TEXT_SPACING);
  lLineHeight := ADest.TextHeight(cddTestStr)+2;
  lLineHeight := Min(ASize.cy-lTextBottomSpacing, lLineHeight);
  lLineTop := lTextTopSpacing + AStateEx.CaretPos.Y * lLineHeight;

  lTmpText := UTF8Copy(lControlText, AStateEx.VisibleTextStart.X, AStateEx.CaretPos.X-AStateEx.VisibleTextStart.X+1);
  lTmpText :=  VisibleText(lTmpText, AStateEx.PasswordChar);
  lCaretPixelPos := ADest.TextWidth(lTmpText) + GetMeasures(TCDEDIT_LEFT_TEXT_SPACING)
    + AStateEx.LeftTextMargin;
  { When an IME is composing pre-edit text inline at the caret, the
    visual caret sits inside the preedit at byte offset PreeditCursorBegin.
    PreeditCursorBegin / End are byte offsets per the zwp_text_input_v3
    spec; AnsiString Copy is byte-based in FPC, which lines up. }
  if (AStateEx.PreeditText <> '')
     and (AStateEx.PreeditCursorBegin >= 0) then
  begin
    lPreeditOffset := AStateEx.PreeditCursorBegin;
    if lPreeditOffset > Length(AStateEx.PreeditText) then
      lPreeditOffset := Length(AStateEx.PreeditText);
    lCaretPixelPos := lCaretPixelPos
      + ADest.TextWidth(Copy(AStateEx.PreeditText, 1, lPreeditOffset));
  end;
  ADest.Pen.Color := clBlack;
  ADest.Pen.Style := psSolid;
  ADest.Line(lCaretPixelPos, lLineTop, lCaretPixelPos, lLineTop+lCaptionHeight);
end;

procedure TCDDrawerCommon.DrawEdit(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDEditStateEx);
var
  lVisibleText, lControlText: TCaption;
  lSelLeftPos, lSelLeftPixelPos, lSelLength, lSelRightPos: Integer;
  lTextWidth, lLineHeight, lLineTop: Integer;
  lControlTextLen: PtrInt;
  lTextLeftSpacing, lTextTopSpacing, lTextBottomSpacing: Integer;
  lTextColor: TColor;
  i, lVisibleLinesCount: Integer;
  lMaxStart, lThumbTop, lThumbH, lTrackTop, lTrackH, lSbW: Integer;
begin
  // Background
  DrawEditBackground(ADest, Point(0, 0), ASize, AState, AStateEx);

  // General text configurations which apply to all lines
  // Configure the text color
  if csfEnabled in AState then
    lTextColor := AStateEx.Font.Color
  else
    lTextColor := WIN2000_DISABLED_TEXT;

  ADest.Brush.Style := bsClear;
  ADest.Font.Assign(AStateEx.Font);
  ADest.Font.Color := lTextColor;
  lTextLeftSpacing := GetMeasures(TCDEDIT_LEFT_TEXT_SPACING);
  //lTextRightSpacing := GetMeasures(TCDEDIT_RIGHT_TEXT_SPACING);
  lTextTopSpacing := GetMeasures(TCDEDIT_TOP_TEXT_SPACING);
  lTextBottomSpacing := GetMeasures(TCDEDIT_BOTTOM_TEXT_SPACING);

  lLineHeight := ADest.TextHeight(cddTestStr)+2;
  lLineHeight := Min(ASize.cy-lTextBottomSpacing, lLineHeight);

  // Fill this to be used in other parts
  AStateEx.LineHeight := lLineHeight;
  AStateEx.FullyVisibleLinesCount := ASize.cy - lTextTopSpacing - lTextBottomSpacing;
  AStateEx.FullyVisibleLinesCount := AStateEx.FullyVisibleLinesCount div lLineHeight;
  AStateEx.FullyVisibleLinesCount := Min(AStateEx.FullyVisibleLinesCount, AStateEx.Lines.Count);

  // Calculate how many lines to draw
  if AStateEx.Multiline then
    lVisibleLinesCount := AStateEx.FullyVisibleLinesCount + 1
  else
    lVisibleLinesCount := 1;
  lVisibleLinesCount := Min(lVisibleLinesCount, AStateEx.Lines.Count);

  // Now draw each line
  for i := 0 to lVisibleLinesCount - 1 do
  begin
    lControlText := AStateEx.Lines.Strings[AStateEx.VisibleTextStart.Y+i];
    lControlText :=  VisibleText(lControlText, AStateEx.PasswordChar);
    { Splice IME pre-edit text inline at the caret on the relevant
      line. The preedit becomes part of the visible string for layout
      and selection-rendering purposes, but is NOT in Lines so it
      doesn't affect Length / cursor logic. We re-draw an underline
      below the spliced range after the line text is painted. }
    if (AStateEx.PreeditText <> '')
       and (AStateEx.CaretPos.Y = AStateEx.VisibleTextStart.Y + i) then
      lControlText := UTF8Copy(lControlText, 1, AStateEx.CaretPos.X)
                      + AStateEx.PreeditText
                      + UTF8Copy(lControlText, AStateEx.CaretPos.X + 1, MaxInt);
    lControlTextLen := UTF8Length(lControlText);
    lLineTop := lTextTopSpacing + i * lLineHeight;

    // The text
    ADest.Pen.Style := psClear;
    ADest.Brush.Style := bsClear;
    // ToDo: Implement multi-line selection
    if (AStateEx.SelLength = 0) or (AStateEx.SelStart.Y <> AStateEx.VisibleTextStart.Y+i) then
    begin
      lVisibleText := UTF8Copy(lControlText, AStateEx.VisibleTextStart.X, lControlTextLen);
      CDTextOutSafe(ADest,lTextLeftSpacing, lLineTop, lVisibleText);
    end
    // Text and Selection
    else
    begin
      lSelLeftPos := AStateEx.SelStart.X;
      if AStateEx.SelLength < 0 then lSelLeftPos := lSelLeftPos + AStateEx.SelLength;

      lSelRightPos := AStateEx.SelStart.X;
      if AStateEx.SelLength > 0 then lSelRightPos := lSelRightPos + AStateEx.SelLength;

      lSelLength := AStateEx.SelLength;
      if lSelLength < 0 then lSelLength := lSelLength * -1;

      // Text left of the selection
      lVisibleText := UTF8Copy(lControlText, AStateEx.VisibleTextStart.X, lSelLeftPos-AStateEx.VisibleTextStart.X+1);
      CDTextOutSafe(ADest,lTextLeftSpacing, lLineTop, lVisibleText);
      lSelLeftPixelPos := ADest.TextWidth(lVisibleText)+lTextLeftSpacing;

      // The selection background
      lVisibleText := UTF8Copy(lControlText, lSelLeftPos+1, lSelLength);
      lTextWidth := ADest.TextWidth(lVisibleText);
      ADest.Brush.Color := WIN2000_SELECTION_BACKGROUND;
      ADest.Brush.Style := bsSolid;
      ADest.Rectangle(Bounds(lSelLeftPixelPos, lLineTop, lTextWidth, lLineHeight));
      ADest.Brush.Style := bsClear;

      // The selection text
      ADest.Font.Color := clWhite;
      CDTextOutSafe(ADest,lSelLeftPixelPos, lLineTop, lVisibleText);
      lSelLeftPixelPos := lSelLeftPixelPos + lTextWidth;

      // Text right of the selection
      ADest.Brush.Color := clWhite;
      ADest.Font.Color := lTextColor;
      lVisibleText := UTF8Copy(lControlText, lSelLeftPos+lSelLength+1, lControlTextLen);
      CDTextOutSafe(ADest,lSelLeftPixelPos, lLineTop, lVisibleText);
    end;
  end;

  { Pre-edit underline. Draw after the line text(s) so it sits below.
    Compute the left pixel of the preedit (= width of text from
    VisibleTextStart up to the original CaretPos) and the right edge
    (left + width(preedit)). Paint a 1px line at lLineTop + lLineHeight
    - 1. Done outside the per-line loop because the line index that
    contains the caret is CaretPos.Y - VisibleTextStart.Y. }
  if AStateEx.PreeditText <> '' then
  begin
    i := AStateEx.CaretPos.Y - AStateEx.VisibleTextStart.Y;
    if (i >= 0) and (i < lVisibleLinesCount) then
    begin
      lLineTop := lTextTopSpacing + i * lLineHeight;
      lControlText := AStateEx.Lines.Strings[AStateEx.CaretPos.Y];
      lVisibleText := UTF8Copy(lControlText, AStateEx.VisibleTextStart.X,
                               AStateEx.CaretPos.X - AStateEx.VisibleTextStart.X + 1);
      lVisibleText := VisibleText(lVisibleText, AStateEx.PasswordChar);
      lSelLeftPixelPos := ADest.TextWidth(lVisibleText) + lTextLeftSpacing
                          + AStateEx.LeftTextMargin;
      lTextWidth := ADest.TextWidth(AStateEx.PreeditText);
      ADest.Pen.Color := lTextColor;
      ADest.Pen.Style := psSolid;
      ADest.Line(lSelLeftPixelPos,
                 lLineTop + lLineHeight - DPIAdjustment(2),
                 lSelLeftPixelPos + lTextWidth,
                 lLineTop + lLineHeight - DPIAdjustment(2));
    end;
  end;

  // And the caret
  DrawCaret(ADest, Point(0, 0), ASize, AState, AStateEx);

  { Custom-drawn vertical scrollbar for multiline edits (TMemo). The
    LCDEdit state already tracks VisibleTextStart.Y / FullyVisibleLinesCount.
    Draw the track + thumb for every multiline edit, like a Win32 memo
    with ScrollBars <> ssNone does: the TCDEdit has no scrollbar of its
    own, so an empty-looking right edge is the only signal that scrolling
    is available. When everything fits, the thumb simply fills the track. }
  if AStateEx.Multiline and (AStateEx.FullyVisibleLinesCount > 0)
     and (AStateEx.Lines.Count > 0) then
  begin
    { FullyVisibleLinesCount is clamped to Lines.Count while drawing, so
      lMaxStart is 0 for short content -- use 1 to keep the division and
      the thumb position well defined. }
    lMaxStart := AStateEx.Lines.Count - AStateEx.FullyVisibleLinesCount;
    if lMaxStart < 1 then lMaxStart := 1;
    lSbW := 12;
    lTrackTop := 2;
    lTrackH := ASize.cy - 4;
    lThumbH := Max(16, lTrackH * AStateEx.FullyVisibleLinesCount
                       div AStateEx.Lines.Count);
    if lThumbH > lTrackH then lThumbH := lTrackH;
    lThumbTop := lTrackTop + (lTrackH - lThumbH) *
                 AStateEx.VisibleTextStart.Y div lMaxStart;

    ADest.Pen.Style := psClear;
    ADest.Brush.Style := bsSolid;
    ADest.Brush.Color := Palette.BtnFace;
    ADest.Rectangle(Bounds(ASize.cx - lSbW, lTrackTop, lSbW, lTrackH));
    ADest.Brush.Color := Palette.ScrollBar;
    ADest.Rectangle(Bounds(ASize.cx - lSbW + 2, lThumbTop,
                           lSbW - 4, lThumbH));
    ADest.Pen.Color := Palette.BtnShadow;
    ADest.Pen.Style := psSolid;
    ADest.Line(ASize.cx - lSbW, lTrackTop,
               ASize.cx - lSbW, lTrackTop + lTrackH);
  end;

  // In the end the frame, because it must be on top of everything
  DrawEditFrame(ADest, Point(0, 0), ASize, AState, AStateEx);
end;

procedure TCDDrawerCommon.DrawCheckBoxSquare(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDControlStateEx);
var
  lHalf, lSquareHalf, lSquareHeight: Integer;
begin
  lHalf := ASize.cy div 2;
  lSquareHalf := GetMeasures(TCDCHECKBOX_SQUARE_HALF_HEIGHT);
  lSquareHeight := GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT);

  // the square background
  ADest.Pen.Style := psClear;
  ADest.Brush.Style := bsSolid;
  if csfPartiallyOn in AState then ADest.Brush.Color := WIN2000_LIGHTGRAY_BACKGROUND
  else ADest.Brush.Color := Palette.Window;
  ADest.Rectangle(Bounds(1, lHalf - lSquareHalf, lSquareHeight, lSquareHeight));

  // the square frame
  DrawSunkenFrame(ADest, Point(1, lHalf - lSquareHalf),
    Size(lSquareHeight, lSquareHeight));

{  // The selection inside the square
  ADest.Brush.Style := bsClear;
  ADest.Pen.Color := RGBToColor($31, $C6, $D6);
  ADest.Pen.Style := psSolid;
  if csfHasFocus in AState then
  begin
    ADest.Rectangle(
      2,
      lHalf - lSquareHalf+1,
      lSquareHeight,
      lHalf + lSquareHalf-1);
  end;}
end;

procedure TCDDrawerCommon.DrawCheckBox(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDControlStateEx);
var
  lColor: TColor;
  lSquareHeight, lValue3: Integer;
  lTextHeight, lTextY: Integer;
begin
  lSquareHeight := GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT);
  lValue3 := DPIAdjustment(3);

  // Background
  lColor := AStateEx.ParentRGBColor;
  ADest.Brush.Color := lColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psClear;
  ADest.FillRect(0, 0, ASize.cx, ASize.cy);

  // The checkbox item itself
  DrawCheckBoxSquare(ADest, Point(0, 0), ASize, AState, AStateEx);

  // The Tickmark
  if (csfOn in AState) or (csfPartiallyOn in AState) then
    DrawTickmark(ADest, Point(lValue3, ASize.cy div 2 - GetMeasures(TCDCHECKBOX_SQUARE_HALF_HEIGHT)+lValue3), AState);

  // The text selection
  if csfHasFocus in AState then
    DrawFocusRect(ADest, Point(lSquareHeight+4, 0),
      Size(ASize.cx-lSquareHeight-4, ASize.cy));

  // Now the text
  ADest.Brush.Style := bsClear;
  ADest.Pen.Style := psClear;
  ADest.Font.Assign(AStateEx.Font);
  lTextHeight := ADest.TextHeight(cddTestStr);
  // put the text in the center
  if lSquareHeight > lTextHeight then lTextY := (lSquareHeight - ADest.TextHeight(cddTestStr)) div 2
  else lTextY := 0;
  lTextY := Max(0, lTextY - 1);

  CDTextOutSafe(ADest,lSquareHeight+5, lTextY, AStateEx.Caption);
end;

procedure TCDDrawerCommon.DrawRadioButtonCircle(ADest: TCanvas;
  ADestPos: TPoint; ASize: TSize; AState: TCDControlState;
  AStateEx: TCDControlStateEx);
var
  lCircleHeight, lPenWidth, lInset, i: Integer;
begin
  lCircleHeight := GetMeasures(TCDRADIOBUTTON_CIRCLE_HEIGHT);
  if lCircleHeight < 8 then lCircleHeight := 8;
  lPenWidth := Max(1, lCircleHeight div 12);

  // Clear the cell first; the parent background may not be uniform.
  ADest.Pen.Style := psClear;
  ADest.Brush.Style := bsSolid;
  ADest.Brush.Color := AStateEx.ParentRGBColor;
  ADest.FillRect(ADestPos.X, ADestPos.Y,
    ADestPos.X + lCircleHeight, ADestPos.Y + lCircleHeight);

  // Sunken outer ring: several concentric 1px ellipses form a DPI-scaled
  // 1..3px band instead of the old hard-coded 11x11 pixel art.
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
  ADest.Brush.Style := bsSolid;
  ADest.Brush.Color := Palette.Window;
  for i := 0 to lPenWidth - 1 do
    ADest.Ellipse(ADestPos.X + i, ADestPos.Y + i,
                  ADestPos.X + lCircleHeight - i,
                  ADestPos.Y + lCircleHeight - i);

  // Inner white rim, so the control remains readable on a grey button face.
  ADest.Brush.Style := bsClear;
  ADest.Pen.Color := WIN2000_FRAME_WHITE;
  ADest.Ellipse(ADestPos.X + lPenWidth, ADestPos.Y + lPenWidth,
                ADestPos.X + lCircleHeight - lPenWidth,
                ADestPos.Y + lCircleHeight - lPenWidth);

  // Filled centre when selected.
  if csfOn in AState then
  begin
    { Keep the filled dot noticeably smaller than the ring: about 45% of
      the circle diameter, matching the classic Win2000 radio glyph. }
    lInset := lPenWidth * 3 + 1;
    ADest.Pen.Style := psClear;
    ADest.Brush.Style := bsSolid;
    ADest.Brush.Color := clBlack;
    ADest.Ellipse(ADestPos.X + lInset, ADestPos.Y + lInset,
                  ADestPos.X + lCircleHeight - lInset,
                  ADestPos.Y + lCircleHeight - lInset);
  end;
end;

procedure TCDDrawerCommon.DrawRadioButton(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDControlStateEx);
var
  lColor: TColor;
  lCircleHeight, lCircleTop: Integer;
  lTextHeight, lTextY: Integer;
begin
  lCircleHeight := GetMeasures(TCDRADIOBUTTON_CIRCLE_HEIGHT);

  // Background
  lColor := AStateEx.ParentRGBColor;
  ADest.Brush.Color := lColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psClear;
  ADest.FillRect(0, 0, ASize.cx, ASize.cy);

  { Circle and caption share the control's vertical centre line.  The
    circle height is DPI-adjusted and the glyph is drawn as a vector
    ellipse, so its ink now fills the whole measure cell. }
  lCircleTop := ASize.cy div 2 - lCircleHeight div 2;
  DrawRadioButtonCircle(ADest, Point(0, lCircleTop), ASize, AState, AStateEx);

  // The text selection
  if csfHasFocus in AState then
    DrawFocusRect(ADest, Point(lCircleHeight+3, 0),
      Size(ASize.cx-lCircleHeight-3, ASize.cy));

  // Now the text
  ADest.Brush.Style := bsClear;
  ADest.Font.Assign(AStateEx.Font);
  lTextHeight := ADest.TextHeight(cddTestStr);
  { CDTextOutSafe hands this Y to ExtTextOut as the TOP of the text cell;
    the renderer turns it into a baseline by adding the face ascent, so the
    ink box spans [lTextY, lTextY+lTextHeight]. Centering that box on the
    control centre keeps it aligned with the circle above. Allow negative
    values when the face is taller than the control. }
  lTextY := (ASize.cy - lTextHeight) div 2;
  CDTextOutSafe(ADest,lCircleHeight+5, lTextY, AStateEx.Caption);
end;

procedure TCDDrawerCommon.DrawComboBox(ADest: TCanvas; ASize: TSize;
  AState: TCDControlState; AStateEx: TCDEditStateEx);
begin
  // First the edit, with a margin on the right for the button
  AStateEx.RightTextMargin := ASize.CY;
  DrawEdit(ADest, ASize, AState, AStateEx);

  // Now the button
  DrawButtonWithArrow(ADest, Point(ASize.CX - ASize.CY, 0), Size(ASize.CY, ASize.CY),
    AStateEx.ExtraButtonState);
end;

procedure TCDDrawerCommon.DrawScrollBar(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDPositionedCStateEx);
var
  lPos: TPoint;
  lSize: TSize;
  lArrowState: TCDControlState;
begin
  // Background
  ADest.Brush.Color := WIN2000_SCROLLBAR_BACKGROUND;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := WIN2000_SCROLLBAR_BACKGROUND;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // Left/Top button
  lPos := Point(0, 0);

  if csfHorizontal in AState then
    lSize := Size(GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH), ASize.CY)
  else lSize := Size(ASize.CX, GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH));

  ADest.Brush.Color := Palette.BtnFace;
  ADest.Brush.Style := bsSolid;
  ADest.Rectangle(Bounds(lPos.X, lPos.Y, lSize.cx, lSize.cy));
  if csfLeftArrow in AState then
  begin
    DrawSunkenFrame(ADest, lPos, lSize);
    lArrowState := [csfSunken];
  end
  else
  begin
    DrawRaisedFrame(ADest, lPos, lSize);
    lArrowState := [];
  end;

  if csfHorizontal in AState then
    DrawArrow(ADest, Point(lPos.X+5, lPos.Y+5), [csfLeftArrow]+lArrowState)
  else DrawArrow(ADest, Point(lPos.X+5, lPos.Y+5), [csfUpArrow]+lArrowState);

  // Right/Bottom button
  if csfHorizontal in AState then
    lPos.X := lPos.X+ASize.CX-GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH)
  else
    lPos.Y := lPos.Y+ASize.CY-GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH);
  ADest.Brush.Color := Palette.BtnFace;
  ADest.Brush.Style := bsSolid;
  ADest.Rectangle(Bounds(lPos.X, lPos.Y, lSize.cx, lSize.cy));
  if csfRightArrow in AState then
  begin
    DrawSunkenFrame(ADest, lPos, lSize);
    lArrowState := [csfSunken];
  end
  else
  begin
    DrawRaisedFrame(ADest, lPos, lSize);
    lArrowState := [];
  end;

  if csfHorizontal in AState then
    DrawArrow(ADest, Point(lPos.X+5, lPos.Y+5), [csfRightArrow] + lArrowState)
  else DrawArrow(ADest, Point(lPos.X+5, lPos.Y+5), [csfDownArrow] + lArrowState);

  // The slider
  lPos := Point(0, 0);
  if csfHorizontal in AState then
  begin
    if AStateEx.FloatPageSize > 0 then lSize.cx := Round(
      AStateEx.FloatPageSize * (ASize.cx - GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH) * 2));
    if lSize.cx < 5 then lSize.cx := 5;

    lPos.X := Round(GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH)
      + AStateEx.FloatPos * (ASize.cx - GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH) * 2 - lSize.cx));
  end
  else
  begin
    if AStateEx.FloatPageSize > 0 then lSize.cy := Round(
      AStateEx.FloatPageSize * (ASize.cy - GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH) * 2));
    if lSize.cy < 5 then lSize.cy := 5;

    lPos.Y := Round(GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH)
      + AStateEx.FloatPos * (ASize.cy - GetMeasures(TCDSCROLLBAR_BUTTON_WIDTH) * 2 - lSize.cy));
  end;
  ADest.Brush.Color := Palette.BtnFace;
  ADest.Brush.Style := bsSolid;
  ADest.Rectangle(Bounds(lPos.X, lPos.Y, lSize.cx, lSize.cy));
  DrawRaisedFrame(ADest, lPos, lSize);
end;

procedure TCDDrawerCommon.DrawGroupBox(ADest: TFPCustomCanvas;
  ADestPos: TPoint; ASize: TSize; AState: TCDControlState; AStateEx: TCDControlStateEx);
var
  FCaptionMiddle: integer = 0;
  lTextSize: TSize;
  lCaption: String;
begin
  { TCustomGroupBox straddles the caption with the top frame line: the line is
    drawn through the vertical middle of the glyph box. FCaptionMiddle is that
    middle, so it must come from the real text height of the active font. The
    previous code only asked a TCanvas for TextHeight and fell back to
    Font.Size div 2 elsewhere -- on the Wayland TLazCanvas that halved the
    point size instead of the pixel height (5 px for a 24 px caption), so the
    line cut through the bottom of the caption instead of its middle.
    TLazCanvas cannot measure it either: its font is a TFPEmptyFont, whose
    TextHeight raises. Ask the widgetset for the metric instead. }
  if Assigned(CDWLCaptionMiddleProc) then
    FCaptionMiddle := CDWLCaptionMiddleProc(Abs(AStateEx.Font.Height));
  if (FCaptionMiddle = 0) and (ADest is TCanvas) then
    FCaptionMiddle := (ADest as TCanvas).TextHeight(cddTestStr) div 2;
  if FCaptionMiddle = 0 then FCaptionMiddle := AStateEx.Font.Size div 2;
  if FCaptionMiddle = 0 then FCaptionMiddle := 5;

  // Background
  ADest.Brush.FPColor := AStateEx.FPParentRGBColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psSolid;
  ADest.Pen.FPColor := AStateEx.FPParentRGBColor;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // frame
  ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_WHITE);
  ADest.Pen.Style := psSolid;
  ADest.Brush.Style := bsClear;
  ADest.Rectangle(Bounds(1, 1+FCaptionMiddle, ASize.cx-1, ASize.cy-1-FCaptionMiddle));
  ADest.Pen.FPColor := TColorToFPColor(WIN2000_FRAME_GRAY);
  ADest.Rectangle(Bounds(0, FCaptionMiddle, ASize.cx-1, ASize.cy-1-FCaptionMiddle));
  if ADest is TCanvas then
  begin
    (ADest as TCanvas).Pixels[0, ASize.cy-1] := WIN2000_FRAME_WHITE;
    (ADest as TCanvas).Pixels[ASize.cx-1, FCaptionMiddle] := WIN2000_FRAME_WHITE;
  end;

  // ToDo: Make the caption smaller if it is too big
  lCaption := AStateEx.Caption;
  if ADest is TCanvas then lTextSize := (ADest as TCanvas).TextExtent(lCaption)
  else lTextSize := Size(50, AStateEx.Font.Size);

  // fill the text background
  ADest.Brush.Style := bsSolid;
  ADest.Brush.FPColor := AStateEx.FPParentRGBColor;
  ADest.Pen.Style := psClear;
  ADest.Rectangle(Bounds(FCaptionMiddle, 0, lTextSize.cx+5, lTextSize.cy));

  // paint text
  ADest.Pen.Style := psClear;
  ADest.Brush.Style := bsClear;
  if ADest is TCanvas then CDTextOutSafe(ADest,FCaptionMiddle+3, 0, lCaption);
end;

procedure TCDDrawerCommon.DrawPanel(ADest: TCanvas; ASize: TSize;
  AState: TCDControlState; AStateEx: TCDPanelStateEx);
var
  NextRectFactor: Integer = 0;
  //TS : TTextStyle;
begin
  // Background
  ADest.Brush.Color := Palette.BtnFace;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psClear;
  ADest.FillRect(0, 0, ASize.cx, ASize.cy);

  // The outter frame

  // if BevelOuter is set then draw a frame with BevelWidth
  if (AStateEx.BevelOuter <> bvNone) then
  begin
    NextRectFactor := AStateEx.BevelWidth;
    DrawFrame3d(ADest, Point(0, 0), ASize, AStateEx.BevelWidth, AStateEx.BevelOuter); // Note: Frame3D inflates ARect
  end;

  ASize.cx := ASize.cx - NextRectFactor*2;
  ASize.cy := ASize.cy - NextRectFactor*2;

  // if BevelInner is set then skip the BorderWidth and draw a frame with BevelWidth
  if (AStateEx.BevelInner <> bvNone) then
    DrawFrame3d(ADest, Point(NextRectFactor, NextRectFactor), ASize, AStateEx.BevelWidth, AStateEx.BevelInner); // Note: Frame3D inflates ARect

  {if Caption <> '' then
  begin
    TS := Canvas.TextStyle;
    TS.Alignment := BidiFlipAlignment(Self.Alignment, UseRightToLeftAlignment);
    if BiDiMode<>bdLeftToRight then
      TS.RightToLeft:= True;
    TS.Layout:= tlCenter;
    TS.Opaque:= false;
    TS.Clipping:= false;
    TS.SystemFont:=Canvas.Font.IsDefault;
    if not Enabled then
    begin
      Canvas.Font.Color := clBtnHighlight;
      OffsetRect(ARect, 1, 1);
      Canvas.TextRect(ARect, ARect.Left, ARect.Top, Caption, TS);
      Canvas.Font.Color := clBtnShadow;
      OffsetRect(ARect, -1, -1);
    end
    else
      Canvas.Font.Color := Font.Color;

    Canvas.TextRect(ARect,ARect.Left,ARect.Top, Caption, TS);
  end;}
end;

procedure TCDDrawerCommon.DrawStaticText(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDControlStateEx);
var
  lColor: TColor;
  lTextTop: Integer;
begin
  // Background
  lColor := AStateEx.ParentRGBColor;
  ADest.Brush.Color := lColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psClear;
  ADest.FillRect(0, 0, ASize.cx, ASize.cy);

  if AStateEx.Caption = '' then Exit;

  // Now the text
  ADest.Brush.Style := bsClear;
  ADest.Font.Assign(AStateEx.Font);
  { A TStaticText is not always a one-line label fitted to its caption: the
    popup-menu entries and the combobox drop-down are TStaticText controls
    stretched to the full row height. Win32 centres static text vertically
    inside its rectangle, and so does this drawer -- pinning the caption to
    y = 0 leaves the glyphs hanging under the top edge of a tall row. }
  lTextTop := (ASize.cy - ADest.TextHeight(AStateEx.Caption)) div 2;
  if lTextTop < 0 then
    lTextTop := 0;
  CDTextOutSafe(ADest,0, lTextTop, AStateEx.Caption);
end;

procedure TCDDrawerCommon.DrawTrackBar(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDPositionedCStateEx);
var
  StepsCount, i: Integer;
  lTickmarkLeft, lTickmarkTop: integer; // for drawing the decorative bars
  CDBarSpacing: Integer;
  pStepWidth, lTickmarkLeftFloat: Double;
  lPoint: TPoint;
  lSize, lMeasureSize: TSize;
  lValue5, lValue11: Integer;
begin
  lValue5 := DPIAdjustment(5);
  lValue11 := DPIAdjustment(11);
  // The orientation i
  if csfHorizontal in AState then lMeasureSize := ASize
  else lMeasureSize := Size(ASize.CY, ASize.CX);

  CDBarSpacing := GetMeasures(TCDTRACKBAR_LEFT_SPACING) + GetMeasures(TCDTRACKBAR_RIGHT_SPACING);

  // Preparations
  StepsCount := AStateEx.PosCount;
  if StepsCount > 0 then pStepWidth := (lMeasureSize.cx - CDBarSpacing) / (StepsCount-1)
  else pStepWidth := 0.0;

  // Background

  ADest.Brush.Color := AStateEx.ParentRGBColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := AStateEx.ParentRGBColor;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // Draws the frame and its inner white area
  if csfHorizontal in AState then
  begin
    lPoint := Point(GetMeasures(TCDTRACKBAR_LEFT_SPACING),
       GetMeasures(TCDTRACKBAR_TOP_SPACING));
    lSize := Size(ASize.CX - CDBarSpacing, GetMeasures(TCDTRACKBAR_FRAME_HEIGHT));
  end
  else
  begin
    lPoint := Point(GetMeasures(TCDTRACKBAR_TOP_SPACING),
       GetMeasures(TCDTRACKBAR_LEFT_SPACING));
    lSize := Size(GetMeasures(TCDTRACKBAR_FRAME_HEIGHT), ASize.CY - CDBarSpacing);
  end;
  ADest.Brush.Color := Palette.Window;
  ADest.Pen.Style := psClear;
  ADest.Rectangle(Bounds(lPoint.X, lPoint.Y, lSize.cx, lSize.cy));
  DrawSunkenFrame(ADest, lPoint, lSize);

  // Draws the tickmarks and also the slider button
  lTickmarkLeft := GetMeasures(TCDTRACKBAR_LEFT_SPACING);
  lTickmarkLeftFloat := lTickmarkLeft;
  lTickmarkTop := GetMeasures(TCDTRACKBAR_TOP_SPACING) + GetMeasures(TCDTRACKBAR_FRAME_HEIGHT)+5;
  ADest.Pen.Style := psSolid;
  for i := 0 to StepsCount - 1 do
  begin
    ADest.Pen.Color := clBlack;
    if csfHorizontal in AState then
      ADest.Line(lTickmarkLeft, lTickmarkTop, lTickmarkLeft, lTickmarkTop+3)
    else
      ADest.Line(lTickmarkTop, lTickmarkLeft, lTickmarkTop+3, lTickmarkLeft);

    // Draw the slider
    if i = AStateEx.Position then
      DrawSlider(ADest,
        Point(lTickmarkLeft-lValue5, GetMeasures(TCDTRACKBAR_TOP_SPACING)-2),
        Size(lValue11, GetMeasures(TCDTRACKBAR_FRAME_HEIGHT)+lValue5), AState);

    lTickmarkLeftFloat := lTickmarkLeftFloat + pStepWidth;
    lTickmarkLeft := Round(lTickmarkLeftFloat);
  end;

  // Draw the focus
  if csfHasFocus in AState then
    DrawFocusRect(ADest,
      Point(1, 1),
      Size(ASize.CX - 2, ASize.CY - 2));
end;

// Felipe: Smooth=False is not supported for now
procedure TCDDrawerCommon.DrawProgressBar(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDProgressBarStateEx);
var
  lProgPos, lProgMult: TPoint;
  lProgSize: TSize;
  lProgWidth: Integer;
begin
  // Inside area, there is no background because the control occupies the entire area
  ADest.Brush.Color := WIN2000_BTNFACE;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psClear;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // The Frame
  DrawShallowSunkenFrame(ADest, Point(0, 0), ASize);

  // Preparations to have 1 code for all orientations
  lProgSize := Size(ASize.cx-4, ASize.cy-4);
  if csfHorizontal in AState then
  begin
    lProgPos := Point(2, 2);
    lProgMult := Point(1, 0);
    lProgWidth := lProgSize.cx;
  end
  else if csfVertical in AState then
  begin
    lProgPos := Point(2, ASize.cy-2);
    lProgMult := Point(0, -1);
    lProgWidth := lProgSize.cy;
  end else if csfRightToLeft in AState then
  begin
    lProgPos := Point(ASize.cx-2, 2);
    lProgMult := Point(-1, 0);
    lProgWidth := lProgSize.cx;
  end
  else
  begin
    lProgPos := Point(2, 2);
    lProgMult := Point(0, 1);
    lProgWidth := lProgSize.cy;
  end;
  lProgWidth := Round(lProgWidth * AStateEx.PercentPosition);

  // Draws the filling
  ADest.Pen.Color := WIN2000_PROGRESSBAR_BLUE;
  ADest.Pen.Style := psSolid;
  ADest.Brush.Color := WIN2000_PROGRESSBAR_BLUE;
  ADest.Brush.Style := bsSolid;
  ADest.Rectangle(
    lProgPos.X,
    lProgPos.Y,
    lProgPos.X+lProgWidth*lProgMult.X+lProgSize.cx*Abs(lProgMult.Y),
    lProgPos.Y+lProgWidth*lProgMult.Y+lProgSize.cy*Abs(lProgMult.X));
end;

procedure TCDDrawerCommon.DrawListBox(ADest: TCanvas; ASize: TSize;
  AState: TCDControlState; AStateEx: TCDListBoxStateEx);
var
  LineHeight, ContentH, VisCount, i, ItemY, ItemIdx: Integer;
  HasFocus, Selected: Boolean;
  TextColor, BgColor, SelBg, SelFg: TColor;
begin
  { Background. The control's own .Color (if set) takes precedence over
    the palette window colour, matching how Win2000 list boxes feel. }
  BgColor := AStateEx.RGBColor;
  if BgColor = clDefault then BgColor := Palette.Window;
  ADest.Brush.Color := BgColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style   := psClear;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  { Draw the same sunken frame used by TCDEdit. }
  DrawSunkenFrame(ADest, Point(0, 0), ASize);

  { Text + selection. AStateEx.Items / Selected are nil-safe -- the LCL
    can call us before TCDListBox.Create has finished if a paint
    arrives during construction. }
  if AStateEx.Items = nil then Exit;

  ADest.Font.Assign(AStateEx.Font);
  ADest.Brush.Style := bsClear;

  if AStateEx.ItemHeight > 0 then LineHeight := AStateEx.ItemHeight
  else
  begin
    LineHeight := ADest.TextHeight('Wg') + DPIAdjustment(2);
    if LineHeight < DPIAdjustment(14) then LineHeight := DPIAdjustment(14);
  end;

  ContentH := ASize.cy - DPIAdjustment(4);  { sunken frame top + bottom }
  VisCount := ContentH div LineHeight;
  if VisCount < 1 then VisCount := 1;
  AStateEx.FullyVisibleCount := VisCount;

  HasFocus := csfHasFocus in AState;
  TextColor := Palette.WindowText;
  if HasFocus then
  begin
    SelBg := Palette.Highlight;        { typically blue }
    SelFg := Palette.HighlightText;    { typically white }
  end
  else
  begin
    { Inactive selection: light-grey band, dark text. Has to stay
      different from BgColor so the user sees what's selected even
      when focus is on another control (matches Win32 / Qt behaviour). }
    SelBg := $C0C0C0;
    SelFg := Palette.WindowText;
  end;

  for i := 0 to VisCount do        { +1 to render the partial bottom row }
  begin
    ItemIdx := AStateEx.TopIndex + i;
    if (ItemIdx < 0) or (ItemIdx >= AStateEx.Items.Count) then Continue;
    ItemY := DPIAdjustment(2) + i * LineHeight;
    if ItemY >= ASize.cy - DPIAdjustment(2) then Break;

    Selected := False;
    if (AStateEx.Selected <> nil) and (ItemIdx < AStateEx.Selected.Size) then
      Selected := AStateEx.Selected[ItemIdx];

    if Selected then
    begin
      ADest.Brush.Color := SelBg;
      ADest.Brush.Style := bsSolid;
      ADest.Pen.Style   := psClear;
      ADest.FillRect(Bounds(DPIAdjustment(2), ItemY,
        ASize.cx - DPIAdjustment(4), LineHeight));
      ADest.Brush.Style := bsClear;
      ADest.Font.Color  := SelFg;
    end
    else
      ADest.Font.Color := TextColor;

    CDTextOutSafe(ADest,DPIAdjustment(4), ItemY + DPIAdjustment(1),
                  AStateEx.Items.Strings[ItemIdx]);

    { Focus rect on the current item (ItemIndex) when the listbox is
      focused. Subtle dotted-style border so users can see "this is
      where keyboard input is going". }
    if HasFocus and (ItemIdx = AStateEx.ItemIndex) then
    begin
      ADest.Pen.Color := Palette.WindowText;
      ADest.Pen.Style := psDot;
      ADest.Brush.Style := bsClear;
      ADest.Rectangle(DPIAdjustment(2), ItemY,
        ASize.cx - DPIAdjustment(4), ItemY + LineHeight);
      ADest.Pen.Style := psSolid;
    end;
  end;
end;

procedure TCDDrawerCommon.DrawCheckListBox(ADest: TCanvas; ASize: TSize;
  AState: TCDControlState; AStateEx: TCDCheckListBoxStateEx);
var
  LineHeight, ContentH, VisCount, i, ItemY, ItemIdx, TextX: Integer;
  CheckW, CheckSquareSize, CheckSquareX, CheckSquareY: Integer;
  HasFocus, Selected, IsHeader, IsEnabled: Boolean;
  TextColor, BgColor, SelBg, SelFg: TColor;
  ItemState: TCheckBoxState;
  Pad1, Pad2, Pad4: Integer;
begin
  Pad1 := DPIAdjustment(1);
  Pad2 := DPIAdjustment(2);
  Pad4 := DPIAdjustment(4);

  BgColor := AStateEx.RGBColor;
  if BgColor = clDefault then BgColor := Palette.Window;
  ADest.Brush.Color := BgColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style   := psClear;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  DrawSunkenFrame(ADest, Point(0, 0), ASize);

  if AStateEx.Items = nil then Exit;

  ADest.Font.Assign(AStateEx.Font);
  ADest.Brush.Style := bsClear;

  if AStateEx.ItemHeight > 0 then LineHeight := AStateEx.ItemHeight
  else
  begin
    LineHeight := ADest.TextHeight('Wg') + Pad2;
    if LineHeight < DPIAdjustment(14) then LineHeight := DPIAdjustment(14);
  end;

  ContentH := ASize.cy - 2 * Pad2;
  VisCount := ContentH div LineHeight;
  if VisCount < 1 then VisCount := 1;
  AStateEx.FullyVisibleCount := VisCount;

  CheckW := AStateEx.CheckWidth;
  if CheckW <= 0 then CheckW := GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT) + DPIAdjustment(6);
  CheckSquareSize := GetMeasures(TCDCHECKBOX_SQUARE_HEIGHT);

  HasFocus := csfHasFocus in AState;
  TextColor := Palette.WindowText;
  if HasFocus then
  begin
    SelBg := Palette.Highlight;
    SelFg := Palette.HighlightText;
  end
  else
  begin
    SelBg := $C0C0C0;
    SelFg := Palette.WindowText;
  end;

  for i := 0 to VisCount do
  begin
    ItemIdx := AStateEx.TopIndex + i;
    if (ItemIdx < 0) or (ItemIdx >= AStateEx.Items.Count) then Continue;
    ItemY := Pad2 + i * LineHeight;
    if ItemY >= ASize.cy - Pad2 then Break;

    Selected := False;
    if (AStateEx.Selected <> nil) and (ItemIdx < AStateEx.Selected.Size) then
      Selected := AStateEx.Selected[ItemIdx];

    IsHeader := (ItemIdx < Length(AStateEx.Header)) and AStateEx.Header[ItemIdx];
    IsEnabled := (ItemIdx >= Length(AStateEx.ItemEnabled)) or AStateEx.ItemEnabled[ItemIdx];
    if ItemIdx < Length(AStateEx.States) then ItemState := AStateEx.States[ItemIdx]
    else ItemState := cbUnchecked;

    if IsHeader then
    begin
      { Headers occupy the full row, no checkbox column. }
      ADest.Brush.Color := AStateEx.HeaderBackgroundColor;
      ADest.Brush.Style := bsSolid;
      ADest.Pen.Style   := psClear;
      ADest.FillRect(Bounds(Pad2, ItemY, ASize.cx - 2 * Pad2, LineHeight));
      ADest.Brush.Style := bsClear;
      ADest.Font.Color  := AStateEx.HeaderColor;
      CDTextOutSafe(ADest,Pad4, ItemY + Pad1, AStateEx.Items.Strings[ItemIdx]);
      Continue;
    end;

    if Selected then
    begin
      ADest.Brush.Color := SelBg;
      ADest.Brush.Style := bsSolid;
      ADest.Pen.Style   := psClear;
      ADest.FillRect(Bounds(Pad2 + CheckW, ItemY,
        ASize.cx - 2 * Pad2 - CheckW, LineHeight));
      ADest.Brush.Style := bsClear;
      ADest.Font.Color  := SelFg;
    end
    else
    begin
      if IsEnabled then ADest.Font.Color := TextColor
      else              ADest.Font.Color := Palette.GrayText;
    end;

    { Checkbox square at left of the row. Centred vertically within the
      row. Same look as TCDCheckBox: sunken frame + tickmark. }
    CheckSquareX := Pad4;
    CheckSquareY := ItemY + (LineHeight - CheckSquareSize) div 2;

    ADest.Brush.Style := bsSolid;
    ADest.Pen.Style   := psClear;
    if ItemState = cbGrayed then ADest.Brush.Color := WIN2000_LIGHTGRAY_BACKGROUND
    else if not IsEnabled    then ADest.Brush.Color := Palette.BtnFace
    else                          ADest.Brush.Color := Palette.Window;
    ADest.Rectangle(Bounds(CheckSquareX, CheckSquareY,
      CheckSquareSize, CheckSquareSize));
    DrawSunkenFrame(ADest, Point(CheckSquareX, CheckSquareY),
      Size(CheckSquareSize, CheckSquareSize));

    if ItemState in [cbChecked, cbGrayed] then
      DrawTickmark(ADest, Point(CheckSquareX + DPIAdjustment(3),
        CheckSquareY + DPIAdjustment(3)), AState);

    ADest.Brush.Style := bsClear;
    TextX := Pad4 + CheckW;
    CDTextOutSafe(ADest,TextX, ItemY + Pad1, AStateEx.Items.Strings[ItemIdx]);

    if HasFocus and (ItemIdx = AStateEx.ItemIndex) then
    begin
      ADest.Pen.Color := Palette.WindowText;
      ADest.Pen.Style := psDot;
      ADest.Brush.Style := bsClear;
      ADest.Rectangle(Pad2 + CheckW, ItemY, ASize.cx - 2 * Pad2,
        ItemY + LineHeight);
      ADest.Pen.Style := psSolid;
    end;
  end;
end;

procedure TCDDrawerCommon.DrawStatusBar(ADest: TCanvas; ASize: TSize;
  AState: TCDControlState; AStateEx: TCDStatusBarStateEx);
var
  Pad1, Pad2, Pad4, TopBorder: Integer;
  Panel: TStatusPanel;
  i, X, RemainingWidth, AutoCount, AutoSlice, PanelW: Integer;

  procedure DrawPanelBevel(BX, BY, BW, BH: Integer; Bevel: TStatusPanelBevel);
  begin
    case Bevel of
      pbLowered:
        begin
          ADest.Pen.Style := psSolid;
          ADest.Pen.Color := Palette.BtnShadow;
          ADest.Line(BX, BY, BX + BW - 1, BY);
          ADest.Line(BX, BY, BX, BY + BH - 1);
          ADest.Pen.Color := Palette.BtnHighlight;
          ADest.Line(BX + BW - 1, BY, BX + BW - 1, BY + BH);
          ADest.Line(BX, BY + BH - 1, BX + BW, BY + BH - 1);
        end;
      pbRaised:
        begin
          ADest.Pen.Style := psSolid;
          ADest.Pen.Color := Palette.BtnHighlight;
          ADest.Line(BX, BY, BX + BW - 1, BY);
          ADest.Line(BX, BY, BX, BY + BH - 1);
          ADest.Pen.Color := Palette.BtnShadow;
          ADest.Line(BX + BW - 1, BY, BX + BW - 1, BY + BH);
          ADest.Line(BX, BY + BH - 1, BX + BW, BY + BH - 1);
        end;
    end;
  end;

  procedure DrawPanelText(TX, TY, TW, TH: Integer;
    const AText: TCaption; AAlign: TAlignment);
  var
    TextX, TextW: Integer;
  begin
    if AText = '' then Exit;
    ADest.Brush.Style := bsClear;
    ADest.Font.Color := Palette.WindowText;
    TextW := ADest.TextWidth(AText);
    case AAlign of
      taCenter:       TextX := TX + (TW - TextW) div 2;
      taRightJustify: TextX := TX + TW - TextW - Pad4;
    else
      TextX := TX + Pad4;
    end;
    ADest.TextRect(Bounds(TX + Pad2, TY + Pad1, TW - 2 * Pad2, TH - 2 * Pad1),
                   TextX, TY + Pad2, AText);
  end;

begin
  { All padding measured in DPIAdjustment units so the bar scales with
    the DPI -- same pattern as DrawCheckBox / DrawTickmark. }
  Pad1 := DPIAdjustment(1);
  Pad2 := DPIAdjustment(2);
  Pad4 := DPIAdjustment(4);

  { Background. }
  ADest.Brush.Color := AStateEx.RGBColor;
  if ADest.Brush.Color = clDefault then ADest.Brush.Color := Palette.BtnFace;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style   := psClear;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  { Sunken top edge so the bar reads as separated from the form above
    it (matches Win32 / GTK look). One DPI-adjusted line per shadow /
    highlight side. }
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := Palette.BtnShadow;
  ADest.Line(0, 0, ASize.cx, 0);
  ADest.Pen.Color := Palette.BtnHighlight;
  ADest.Line(0, Pad1, ASize.cx, Pad1);

  ADest.Font.Assign(AStateEx.Font);

  TopBorder := Pad2;

  if AStateEx.SimplePanel or (AStateEx.Panels = nil)
     or (AStateEx.Panels.Count = 0) then
  begin
    DrawPanelText(0, TopBorder, ASize.cx, ASize.cy - TopBorder,
      AStateEx.SimpleText, taLeftJustify);
    Exit;
  end;

  { Distribute width: panels with Width > 0 keep their width, panels
    with Width = 0 (the LCL default for the last panel) split the
    remainder evenly. Matches Win32 TStatusBar layout. }
  RemainingWidth := ASize.cx;
  AutoCount := 0;
  for i := 0 to AStateEx.Panels.Count - 1 do
  begin
    Panel := TStatusPanel(AStateEx.Panels.Items[i]);
    if Panel.Width > 0 then Dec(RemainingWidth, Panel.Width)
    else Inc(AutoCount);
  end;
  if AutoCount > 0 then
  begin
    if RemainingWidth < AutoCount then RemainingWidth := AutoCount;
    AutoSlice := RemainingWidth div AutoCount;
  end
  else
    AutoSlice := 0;

  X := 0;
  for i := 0 to AStateEx.Panels.Count - 1 do
  begin
    Panel := TStatusPanel(AStateEx.Panels.Items[i]);
    if Panel.Width > 0 then PanelW := Panel.Width
    else                    PanelW := AutoSlice;
    if i = AStateEx.Panels.Count - 1 then
      PanelW := ASize.cx - X;       { last panel absorbs rounding }
    if PanelW < 1 then PanelW := 1;

    DrawPanelBevel(X, TopBorder, PanelW, ASize.cy - TopBorder, Panel.Bevel);
    DrawPanelText (X, TopBorder, PanelW, ASize.cy - TopBorder,
                   Panel.Text, Panel.Alignment);
    Inc(X, PanelW);
  end;
end;

procedure TCDDrawerCommon.DrawListView(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDListViewStateEx);
begin
  // Inside area, there is no background because the control occupies the entire area
  ADest.Brush.Color := Palette.Window;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psClear;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // The frame
  DrawSunkenFrame(ADest, Point(0, 0), ASize);

  // The contents depend on the view style
  case AStateEx.ViewStyle of
  vsReport: DrawReportListView(ADest, Point(0, 0), ASize, AState, AStateEx);
  end;
end;

procedure TCDDrawerCommon.DrawReportListView(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDListViewStateEx);
var
  lColumn: TListColumn;
  i, j: Integer;
  lCurPos: TPoint;
  lItemSize: TSize;
  lItemCount: Integer;
  lCurItem: TCDListItems;
begin
  lCurPos := Point(2, 2);
  lItemCount := AStateEx.Items.GetItemCount();

  // i is an column zero-based index
  for i := AStateEx.FirstVisibleColumn to AStateEx.Columns.Count-1 do
  begin
    lColumn := AStateEx.Columns[i];
    lCurPos.Y := 2;

    // get the column width
    if lColumn.AutoSize then
    begin
      lItemSize.cx := ADest.GetTextWidth(lColumn.Caption)
        + GetMeasures(TCDLISTVIEW_COLUMN_LEFT_SPACING)
        + GetMeasures(TCDLISTVIEW_COLUMN_RIGHT_SPACING);
      if (lColumn.MinWidth > 0) and (lItemSize.cx < lColumn.MinWidth) then lItemSize.cx := lColumn.MinWidth
      else if (lColumn.MaxWidth > 0) and (lItemSize.cx > lColumn.MaxWidth) then lItemSize.cx := lColumn.MaxWidth;
    end
    else lItemSize.cx := lColumn.Width;

    // line height measure
    lItemSize.cy := ADest.TextHeight(cddTestStr)
      + GetMeasures(TCDLISTVIEW_LINE_TOP_SPACING)
      + GetMeasures(TCDLISTVIEW_LINE_BOTTOM_SPACING);

    // Draw the column header
    if AStateEx.ShowColumnHeader then
    begin
      // Foreground
      ADest.Brush.Style := bsSolid;
      ADest.Brush.Color := Palette.BtnFace; // WIN2000_BTNFACE
      ADest.Pen.Style := psClear;
      ADest.FillRect(Bounds(lCurPos.X, lCurPos.Y, lItemSize.cx, lItemSize.cy));

      // Frame
      DrawRaisedFrame(ADest, lCurPos, lItemSize);

      // The caption
      ADest.Brush.Style := bsClear;
      ADest.Pen.Style := psClear;
      CDTextOutSafe(ADest,
        lCurPos.X+GetMeasures(TCDLISTVIEW_COLUMN_TEXT_LEFT_SPACING),
        lCurPos.Y+GetMeasures(TCDLISTVIEW_LINE_TOP_SPACING),
        lColumn.Caption);

      Inc(lCurPos.Y, lItemSize.cy);
    end;

    // j is a zero-based index for lines, ignoring the header
    // Draw all items until we get out of the visible area
    for j := 0 to lItemCount-1 do
    begin
      lCurItem := nil;
      if i = 0 then lCurItem := AStateEx.Items.GetItem(j)
      else if AStateEx.Items.GetItem(j).GetItemCount >= i then
        lCurItem := AStateEx.Items.GetItem(j).GetItem(i-1);

      if lCurItem = nil then Continue;

      // Draw the item
      DrawReportListViewItem(ADest, lCurPos, lItemSize, lCurItem, AState, AStateEx);

      Inc(lCurPos.Y, lItemSize.CY);
    end;

    Inc(lCurPos.X, lItemSize.CX);
  end;
end;

procedure TCDDrawerCommon.DrawReportListViewItem(ADest: TCanvas;
  ADestPos: TPoint; ASize: TSize; ACurItem: TCDListItems; AState: TCDControlState;
  AStateEx: TCDListViewStateEx);
begin
  ADest.Brush.Style := bsClear;
  ADest.Pen.Style := psClear;
  CDTextOutSafe(ADest,
    ADestPos.X+GetMeasures(TCDLISTVIEW_COLUMN_TEXT_LEFT_SPACING),
    ADestPos.Y+GetMeasures(TCDLISTVIEW_LINE_TOP_SPACING),
    ACurItem.Caption);
end;

procedure TCDDrawerCommon.DrawToolBar(ADest: TCanvas; ASize: TSize;
  AState: TCDControlState; AStateEx: TCDToolBarStateEx);
var
  lX, lY, lX2: Integer;
  lItemSize: TSize;
  i: Integer;
  lCurItem: TCDToolBarItem;
  lItemState: TCDControlState = [];
begin
  // Background
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := AStateEx.ParentRGBColor;
  ADest.Brush.Style := bsSolid;
  ADest.Brush.Color := AStateEx.ParentRGBColor;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // Items
  lX := GetMeasures(TCDTOOLBAR_ITEM_SPACING);
  lY := GetMeasures(TCDTOOLBAR_ITEM_SPACING);
  lItemSize.CY := AStateEx.ToolBarHeight - GetMeasures(TCDTOOLBAR_ITEM_SPACING) * 2;
  for i := 0 to AStateEx.Items.Count-1 do
  begin
    lCurItem := TCDToolBarItem(AStateEx.Items[i]);

    // make space for the arrow if necessary
    if lCurItem.Kind = tikDropDownButton then
      lItemSize.CX := lCurItem.Width - GetMeasures(TCDTOOLBAR_ITEM_ARROW_RESERVED_WIDTH)
    else
      lItemSize.CX := lCurItem.Width;

    lCurItem.SubpartKind := tiskMain;
    DrawToolBarItem(ADest, lItemSize, lCurItem, lX, lY, lCurItem.State, AStateEx);

    if lCurItem.Kind = tikDropDownButton then
    begin
      lCurItem.SubpartKind := tiskArrow;
      lX2 := lX + lCurItem.Width - GetMeasures(TCDTOOLBAR_ITEM_ARROW_RESERVED_WIDTH);
      lItemSize.CX := GetMeasures(TCDTOOLBAR_ITEM_ARROW_RESERVED_WIDTH);
      DrawToolBarItem(ADest, lItemSize, lCurItem, lX2, lY, lCurItem.State, AStateEx);
    end;

    lX := lX + lCurItem.Width;
  end;
end;

procedure TCDDrawerCommon.DrawToolBarItem(ADest: TCanvas; ASize: TSize;
  ACurItem: TCDToolBarItem; AX, AY: Integer; AState: TCDControlState; AStateEx: TCDToolBarStateEx);
var
  lX, lY1, lY2: Integer;

  procedure DrawToolBarItemBorder();
  begin
    ADest.Pen.Style := psSolid;
    ADest.Pen.Color := $AFAFAF;
    ADest.Brush.Style := bsClear;
    ADest.Rectangle(Bounds(AX, AY, ASize.cx, ASize.cy));
  end;

begin
  // tikDivider is centralized, tikSeparator is left-aligned
  case ACurItem.Kind of
  tikSeparator, tikDivider:
  begin
    lX := AX;
    if ACurItem.Kind = tikDivider then
      lX := AX + ASize.CX div 2 - 1;

    lY1 := AY;
    lY2 := AY+ASize.CY;

    ADest.Pen.Style := psSolid;
    ADest.Pen.Color := $DCDEE1;
    ADest.Line(lX+1, lY1, lX+1, lY2);
    ADest.Line(lX+3, lY1, lX+3, lY2);
    ADest.Pen.Style := psSolid;
    ADest.Pen.Color := $93979E;
    ADest.Line(lX+2, lY1, lX+2, lY2);
  end;
  tikButton, tikCheckButton, tikDropDownButton:
  begin
    if ACurItem.SubpartKind = tiskArrow then
    begin
      // Centralize the arrow in the available space
      lX := AX + ASize.CX div 2 - GetMeasures(TCDTOOLBAR_ITEM_ARROW_WIDTH) div 2;
      lY1 := AY + ASize.CY div 2 - GetMeasures(TCDTOOLBAR_ITEM_ARROW_WIDTH) div 2;
      DrawArrow(ADest, Point(lX, lY1), [csfDownArrow], GetMeasures(TCDTOOLBAR_ITEM_ARROW_WIDTH));
      Exit;
    end;

    if csfSunken in AState then
    begin
      ADest.GradientFill(Bounds(AX, AY, ASize.CX, ASize.CY),
        $C4C4C4, $DBDBDB, gdVertical);
      DrawToolBarItemBorder();
    end
    else if csfMouseOver in AState then
    begin
      ADest.GradientFill(Bounds(AX, AY, ASize.CX, ASize.CY),
        $E3E3E3, $F7F7F7, gdVertical);
      DrawToolBarItemBorder();
    end;
  end;
  end;
end;

procedure TCDDrawerCommon.DrawCTabControl(ADest: TCanvas;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDCTabControlStateEx);
begin
  // Background
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := AStateEx.ParentRGBColor;
  ADest.Brush.Style := bsSolid;
  ADest.Brush.Color := AStateEx.ParentRGBColor;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  { Classic Windows fills the tab strip with the display-area color so the
    white top frame line becomes part of one continuous surface with the
    page below. Keeping the parent color here makes that isolated white
    line nearly invisible on light form backgrounds (GNOME f4f5f6), which
    reads as a missing border along the top of the control. }
  ADest.Pen.Color := AStateEx.RGBColor;
  ADest.Brush.Color := AStateEx.RGBColor;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);

  // frame
  DrawCTabControlFrame(ADest, Point(0, 0), ASize, AState, AStateEx);

  // Tabs
  ADest.Font.Assign(AStateEx.Font);
  DrawTabs(ADest, Point(0, 0), ASize, AState, AStateEx);
end;

procedure TCDDrawerCommon.DrawCTabControlFrame(ADest: TCanvas;
  ADestPos: TPoint; ASize: TSize; AState: TCDControlState;
  AStateEx: TCDCTabControlStateEx);
var
  CaptionHeight, lIndex, i: Integer;
  lWidth: Integer = 0;
  lRows: Integer = 1;
begin
  if AStateEx.TabCount = 0 then CaptionHeight := 0
  else if not (nboMultiLine in AStateEx.Options) then
    CaptionHeight := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_HEIGHT, AState, AStateEx)
  else begin
    lIndex := AStateEx.TabIndex;
    for i := 0 to AStateEx.TabCount - ord(not(nboShowAddTabButton in AStateEx.Options)) do
    begin
      lWidth := lWidth + GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_WIDTH, AState, AStateEx);
      if lWidth > ASize.Width then
      begin
        lWidth := 0;
        Inc(lRows);
      end;
    end;
    AStateEx.TabIndex := lIndex;
    CaptionHeight := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_HEIGHT, AState, AStateEx) * lRows;
  end;


  DrawRaisedFrame(ADest, Point(0, CaptionHeight), Size(ASize.cx, ASize.cy-CaptionHeight));
end;

procedure TCDDrawerCommon.DrawTabSheet(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDCTabControlStateEx);
begin
  ADest.Brush.Color := AStateEx.RGBColor;
  ADest.Brush.Style := bsSolid;
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := AStateEx.RGBColor;
  ADest.Rectangle(0, 0, ASize.cx, ASize.cy);
end;

procedure TCDDrawerCommon.DrawTabs(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDCTabControlStateEx);
var
  IsPainting: Boolean = False;
  lLastTabIndex, i, lWidth: Integer;
begin
  AStateEx.CurStartLeftPos := 0;
  AStateEx.CurStartTopPos := 0;
  if nboShowAddTabButton in AStateEx.Options then lLastTabIndex := AStateEx.Tabs.Count
  else lLastTabIndex := AStateEx.Tabs.Count - 1;

  for i := 0 to lLastTabIndex do
  begin
    if (i = AStateEx.LeftmostTabVisibleIndex) or (nboMultiLine in AStateEx.Options) then
      IsPainting := True;

    if IsPainting then
    begin
      AStateEx.CurTabIndex := i;
      lWidth := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_WIDTH, AState, AStateEx);

      if (nboMultiLine in AStateEx.Options) and (AStateEx.CurStartLeftPos+lWidth > ADest.Width) then
      begin
        AStateEx.CurStartLeftPos := 0;
        AStateEx.CurStartTopPos:=AStateEx.CurStartTopPos+GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_HEIGHT, AState, AStateEx) ;
      end;

      DrawTab(ADest, ADestPos, ASize, AState, AStateEx);
      AStateEx.CurStartLeftPos := AStateEx.CurStartLeftPos + lWidth;
    end;
  end;
end;

procedure TCDDrawerCommon.DrawTab(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDCTabControlStateEx);
var
  IsSelected, IsAddButton: Boolean;
  lTabWidth, lTabHeight, lTabTopPos: Integer;
  Points: array of TPoint;
  lCaption: String;
  lTabHeightCorrection: Integer = 0;
  lTabRightBorderExtraHeight: Integer = 0;
  lCloseButtonPos: TPoint;
begin
  IsSelected := AStateEx.TabIndex = AStateEx.CurTabIndex;
  IsAddButton := AStateEx.CurTabIndex = AStateEx.Tabs.Count;

  if not IsSelected then lTabHeightCorrection := 3;
  if IsSelected then lTabRightBorderExtraHeight := 1;

  lTabTopPos := lTabHeightCorrection+AStateEx.CurStartTopPos;
  lTabHeight := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_HEIGHT, AState, AStateEx)-lTabHeightCorrection;
  lTabWidth := GetMeasuresEx(ADest, TCDCTABCONTROL_TAB_WIDTH, AState, AStateEx);

  // Fill the area inside the outer border
  // And at the same time fill the white border (part of it will be erased later)
  ADest.Pen.Style := psSolid;
  ADest.Pen.Color := WIN2000_FRAME_WHITE;
  ADest.Brush.Style := bsSolid;
  ADest.Brush.Color := AStateEx.RGBColor;
  SetLength(Points, 6);
  Points[0] := Point(AStateEx.CurStartLeftPos, lTabTopPos+lTabHeight);
  Points[1] := Point(AStateEx.CurStartLeftPos, lTabTopPos+2);
  Points[2] := Point(AStateEx.CurStartLeftPos+2, lTabTopPos);
  Points[3] := Point(AStateEx.CurStartLeftPos+lTabWidth-3, lTabTopPos);
  Points[4] := Point(AStateEx.CurStartLeftPos+lTabWidth-1, lTabTopPos+2);
  Points[5] := Point(AStateEx.CurStartLeftPos+lTabWidth-1, lTabTopPos+lTabHeight);
  ADest.Polygon(Points);

  // Draw the inner border of the top and right sides,
  ADest.Pen.Style := psSolid;
  ADest.Brush.Style := bsClear;
  ADest.Pen.Color := WIN2000_FRAME_LIGHT_GRAY;
  ADest.MoveTo(AStateEx.CurStartLeftPos+1, lTabTopPos+lTabHeight-1);
  ADest.LineTo(AStateEx.CurStartLeftPos+1, lTabTopPos+2);
  ADest.LineTo(AStateEx.CurStartLeftPos+2, lTabTopPos+1);
  ADest.LineTo(AStateEx.CurStartLeftPos+lTabWidth-3, lTabTopPos+1);

  // Draw the inner border of the right side
  ADest.Pen.Color := WIN2000_FRAME_GRAY;
  ADest.MoveTo(AStateEx.CurStartLeftPos+lTabWidth-2, lTabTopPos+2);
  ADest.LineTo(AStateEx.CurStartLeftPos+lTabWidth-2, lTabTopPos+lTabHeight+lTabRightBorderExtraHeight);
  // Draw the outter border of the right side
  ADest.Pen.Color := WIN2000_FRAME_DARK_GRAY;
  ADest.MoveTo(AStateEx.CurStartLeftPos+lTabWidth-1, lTabTopPos+2);
  ADest.LineTo(AStateEx.CurStartLeftPos+lTabWidth-1, lTabTopPos+lTabHeight+lTabRightBorderExtraHeight);
  ADest.Pixels[AStateEx.CurStartLeftPos+lTabWidth-2, lTabTopPos+1] := WIN2000_FRAME_DARK_GRAY;

  if IsSelected then
  begin
    // If it is selected, add a selection frame
    DrawFocusRect(ADest, Point(AStateEx.CurStartLeftPos+3, lTabTopPos+3),
      Size(lTabWidth-8, lTabHeight-6));

    // and Clear the bottom area if selected
    ADest.Pen.Style := psSolid;
    ADest.Pen.Color := AStateEx.RGBColor;
    ADest.Line(AStateEx.CurStartLeftPos+1,  lTabTopPos+lTabHeight,
      AStateEx.CurStartLeftPos+lTabWidth-2, lTabTopPos+lTabHeight);
    ADest.Line(AStateEx.CurStartLeftPos+1,  lTabTopPos+lTabHeight+1,
      AStateEx.CurStartLeftPos+lTabWidth-2, lTabTopPos+lTabHeight+1);
  end;

  // Now the text
  if IsAddButton then lCaption := '+'
  else lCaption := AStateEx.Tabs.Strings[AStateEx.CurTabIndex];
  CDTextOutSafe(ADest,AStateEx.CurStartLeftPos+5, lTabTopPos+5, lCaption);

  // Now the close button
  if (not IsAddButton) and (nboShowCloseButtons in AStateEx.Options) then
  begin
    lCloseButtonPos.X := GetMeasuresEx(ADest, TCDCTABCONTROL_CLOSE_BUTTON_POS_X, AState, AStateEx);
    lCloseButtonPos.Y := GetMeasuresEx(ADest, TCDCTABCONTROL_CLOSE_BUTTON_POS_Y, AState, AStateEx);
    DrawSmallCloseButton(ADest, lCloseButtonPos);
  end;
end;

procedure TCDDrawerCommon.DrawSpinEdit(ADest: TCanvas; ADestPos: TPoint;
  ASize: TSize; AState: TCDControlState; AStateEx: TCDSpinStateEx);
begin

end;

{ TCDListViewDrawerCommon }

initialization
  RegisterDrawer(TCDDrawerCommon.Create, dsCommon);
end.

