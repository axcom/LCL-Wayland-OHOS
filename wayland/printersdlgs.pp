unit PrintersDlgs;

{ OHOS drop-in replacement for the Printer4Lazarus PrintersDlgs unit.

  The OHOS print flow ends in the system print preview / print dialog
  (print.print), which already lets the user pick the printer, copies, paper
  and preview.  These LCL dialogs only collect the app-side options that the
  print backend forwards as PrintAttributes / printer properties:
    TPrintDialog          copies + page range
    TPrinterSetupDialog   printer, paper, orientation, copies, duplex, color
    TPageSetupDialog      paper + orientation

  The forms are created in code with plain LCL controls so no .lfm resource
  is needed. }

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  Classes, SysUtils, Types, Math, Forms, Controls, StdCtrls, Graphics, Dialogs,
  Printers;

type
  TPageMeasureUnits = (pmDefault, pmMillimeters, pmInches);

  TPageSetupDialogOption = (
    psoDefaultMinMargins,
    psoDisableMargins,
    psoDisableOrientation,
    psoDisablePagePainting,
    psoDisablePaper,
    psoDisablePrinter,
    psoMargins,
    psoMinMargins,
    psoShowHelp,
    psoWarning,
    psoNoNetworkButton
    );

  TPageSetupDialogOptions = set of TPageSetupDialogOption;

const
  cDefaultPageSetupDialogOptions = [psoDefaultMinMargins];
  cDefaultPageSetupMargin = 0;
  cDefaultPageSetupMinMargin = 400; //400: in mm it's 4mm, in inches it's ~10mm

type
  TPageSetupDialog = class(TCustomPrinterSetupDialog)
  private
    FPageWidth: Integer;
    FPageHeight: Integer;
    FMarginLeft: Integer;
    FMarginTop: Integer;
    FMarginRight: Integer;
    FMarginBottom: Integer;
    FMinMarginLeft: Integer;
    FMinMarginTop: Integer;
    FMinMarginRight: Integer;
    FMinMarginBottom: Integer;
    FUnits: TPageMeasureUnits;
    FOptions: TPageSetupDialogOptions;
  protected
    function DoExecute: Boolean; override;
  public
    constructor Create(TheOwner: TComponent); override;
    property OnDialogResult;
    property AttachTo;
  published
    property PageWidth: Integer read FPageWidth write FPageWidth default 0;
    property PageHeight: Integer read FPageHeight write FPageHeight default 0;
    property MarginLeft: Integer read FMarginLeft write FMarginLeft default 0;
    property MarginTop: Integer read FMarginTop write FMarginTop default 0;
    property MarginRight: Integer read FMarginRight write FMarginRight default 0;
    property MarginBottom: Integer read FMarginBottom write FMarginBottom default 0;
    property MinMarginLeft: Integer read FMinMarginLeft write FMinMarginLeft default cDefaultPageSetupMinMargin;
    property MinMarginTop: Integer read FMinMarginTop write FMinMarginTop default cDefaultPageSetupMinMargin;
    property MinMarginRight: Integer read FMinMarginRight write FMinMarginRight default cDefaultPageSetupMinMargin;
    property MinMarginBottom: Integer read FMinMarginBottom write FMinMarginBottom default cDefaultPageSetupMinMargin;
    property Options: TPageSetupDialogOptions read FOptions write FOptions default cDefaultPageSetupDialogOptions;
    property Units: TPageMeasureUnits read FUnits write FUnits default pmDefault;
  end;

  TPrinterSetupDialog = class(TCustomPrinterSetupDialog)
  protected
    function DoExecute: Boolean; override;
  public
    property OnDialogResult;
    property AttachTo;
  end;

  TPrintDialog = class(TCustomPrintDialog)
  protected
    function DoExecute: Boolean; override;
  public
    property OnDialogResult;
    property AttachTo;
  published
    property Collate;
    property Copies;
    property FromPage;
    property MinPage;
    property MaxPage;
    property Options;
    property PrintToFile;
    property PrintRange;
    property ToPage;
  end;

procedure Register;

implementation

uses
  StrUtils, OSPrinters;

type
  { Small helper that builds a modal dialog form in code. }
  TOHOSDialogForm = class(TForm)
  public
    constructor CreateDialog(AOwner: TComponent; const ACaption: string;
      AWidth, AHeight: Integer);
  end;

constructor TOHOSDialogForm.CreateDialog(AOwner: TComponent;
  const ACaption: string; AWidth, AHeight: Integer);
begin
  inherited CreateNew(AOwner);
  Caption := ACaption;
  BorderStyle := bsDialog;
  BorderIcons := [biSystemMenu];
  Position := poMainFormCenter;
  ClientWidth := AWidth;
  ClientHeight := AHeight;
  ShowHint := False;
end;

function AddLabel(AForm: TForm; ALeft, ATop: Integer;
  const ACaption: string): TLabel;
begin
  Result := TLabel.Create(AForm);
  Result.Parent := AForm;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Caption := ACaption;
end;

function AddEdit(AForm: TForm; ALeft, ATop, AWidth: Integer;
  const AText: string): TEdit;
begin
  Result := TEdit.Create(AForm);
  Result.Parent := AForm;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Width := AWidth;
  Result.Text := AText;
end;

function AddButton(AForm: TForm; ALeft, ATop: Integer;
  const ACaption: string; AModalResult: TModalResult;
  ADefault: Boolean = False): TButton;
begin
  Result := TButton.Create(AForm);
  Result.Parent := AForm;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Width := 84;
  Result.Height := 30;
  Result.Caption := ACaption;
  Result.ModalResult := AModalResult;
  Result.Default := ADefault;
end;

function AddRadio(AForm: TForm; ALeft, ATop, AWidth: Integer;
  const ACaption: string; AChecked: Boolean): TRadioButton;
begin
  Result := TRadioButton.Create(AForm);
  Result.Parent := AForm;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Width := AWidth;
  Result.Caption := ACaption;
  Result.Checked := AChecked;
end;

function AddCheck(AForm: TForm; ALeft, ATop, AWidth: Integer;
  const ACaption: string; AChecked: Boolean): TCheckBox;
begin
  Result := TCheckBox.Create(AForm);
  Result.Parent := AForm;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Width := AWidth;
  Result.Caption := ACaption;
  Result.Checked := AChecked;
end;

function AddCombo(AForm: TForm; ALeft, ATop, AWidth: Integer): TComboBox;
begin
  Result := TComboBox.Create(AForm);
  Result.Parent := AForm;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Width := AWidth;
  Result.Style := csDropDownList;
end;

procedure FillComboFromStrings(ACombo: TComboBox; AStrings: TStrings;
  ASelected: Integer);
var
  I: Integer;
begin
  ACombo.Items.BeginUpdate;
  try
    ACombo.Items.Clear;
    if AStrings <> nil then
      for I := 0 to AStrings.Count - 1 do
        ACombo.Items.Add(AStrings[I]);
  finally
    ACombo.Items.EndUpdate;
  end;
  if ACombo.Items.Count = 0 then
    ACombo.ItemIndex := -1
  else if (ASelected < 0) or (ASelected >= ACombo.Items.Count) then
    ACombo.ItemIndex := 0
  else
    ACombo.ItemIndex := ASelected;
end;

function FindTextIndex(AStrings: TStrings; const AText: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if AStrings = nil then Exit;
  for I := 0 to AStrings.Count - 1 do
    if SameText(AStrings[I], AText) then
      Exit(I);
end;

procedure ApplyCopiesToPrinter(ACopies: Integer);
begin
  if (Printer = nil) or (ACopies < 1) then Exit;
  if Printer.Printing then Exit;
  try
    // DoEnumPrinters always returns at least one placeholder entry, so this
    // does not raise 'No printers found'.
    Printer.Copies := ACopies;
  except
  end;
end;

{ ==================================================================== }
{ TPrintDialog                                                          }
{ ==================================================================== }

function TPrintDialog.DoExecute: Boolean;
var
  F: TForm;
  EdCopies, EdFrom, EdTo: TEdit;
  RbAll, RbPages: TRadioButton;
  ChkToFile: TCheckBox;
  CopiesVal, FromVal, ToVal: Integer;
  P: TOHOSPrinter;
begin
  Result := False;
  F := TOHOSDialogForm.CreateDialog(nil, IfThen(Title <> '', Title, '打印'),
    320, 200);
  try
    AddLabel(F, 16, 18, '份数:');
    EdCopies := AddEdit(F, 96, 14, 64, IntToStr(Max(1, Copies)));

    RbAll := AddRadio(F, 16, 56, 240, '全部页', PrintRange <> prPageNums);
    RbPages := AddRadio(F, 16, 84, 120, '页码范围:', PrintRange = prPageNums);
    AddLabel(F, 122, 88, '从');
    EdFrom := AddEdit(F, 148, 84, 52, IntToStr(Max(1, FromPage)));
    AddLabel(F, 206, 88, '到');
    EdTo := AddEdit(F, 228, 84, 52, IntToStr(Max(Max(1, FromPage), ToPage)));
    if (MinPage > 0) and (MaxPage >= MinPage) then
    begin
      EdFrom.Text := IntToStr(Max(MinPage, Max(1, FromPage)));
      EdTo.Text := IntToStr(Min(MaxPage, Max(Max(MinPage, FromPage), ToPage)));
    end;

    ChkToFile := AddCheck(F, 16, 116, 240, '打印到文件（由系统打印界面选择）',
      PrintToFile);

    AddButton(F, 116, 154, '确定', mrOk, True);
    AddButton(F, 212, 154, '取消', mrCancel, False);

    Result := F.ShowModal = mrOk;
    if not Result then Exit;

    CopiesVal := StrToIntDef(Trim(EdCopies.Text), Max(1, Copies));
    if CopiesVal < 1 then CopiesVal := 1;
    if CopiesVal > 9999 then CopiesVal := 9999;
    Copies := CopiesVal;
    PrintToFile := ChkToFile.Checked;
    ApplyCopiesToPrinter(CopiesVal);

    if RbPages.Checked then
    begin
      FromVal := StrToIntDef(Trim(EdFrom.Text), 1);
      ToVal := StrToIntDef(Trim(EdTo.Text), FromVal);
      if FromVal < 1 then FromVal := 1;
      if ToVal < FromVal then ToVal := FromVal;
      PrintRange := prPageNums;
      FromPage := FromVal;
      ToPage := ToVal;
    end
    else
    begin
      PrintRange := prAllPages;
      FromPage := 0;
      ToPage := 0;
    end;

    if Assigned(Printer) and (Printer is TOHOSPrinter) then
    begin
      P := TOHOSPrinter(Printer);
      if PrintRange = prPageNums then
      begin
        P.PageFrom := FromPage;
        P.PageTo := ToPage;
      end
      else
      begin
        P.PageFrom := 0;
        P.PageTo := 0;
      end;
      P.ColorMode := 1;
    end;
  finally
    F.Free;
  end;
end;

{ ==================================================================== }
{ TPrinterSetupDialog                                                   }
{ ==================================================================== }

function TPrinterSetupDialog.DoExecute: Boolean;
var
  F: TForm;
  CbPrinter, CbPaper, CbDuplex, CbColor: TComboBox;
  RbPortrait, RbLandscape: TRadioButton;
  EdCopies: TEdit;
  CopiesVal, Idx: Integer;
  P: TOHOSPrinter;
  PrinterNames, PaperNames: TStringList;
  CurPaper: string;
  IsOHOS: Boolean;
begin
  Result := False;
  if Printer = nil then Exit;
  PrinterNames := TStringList.Create;
  PaperNames := TStringList.Create;
  F := TOHOSDialogForm.CreateDialog(nil,
    IfThen(Title <> '', Title, '打印设置'), 380, 280);
  try
    try
      for Idx := 0 to Printer.Printers.Count - 1 do
        PrinterNames.Add(Printer.Printers[Idx]);
    except
      PrinterNames.Clear;
    end;
    try
      CurPaper := Printer.PaperSize.PaperName;
      for Idx := 0 to Printer.PaperSize.SupportedPapers.Count - 1 do
        PaperNames.Add(Printer.PaperSize.SupportedPapers[Idx]);
    except
      CurPaper := '';
      PaperNames.Clear;
    end;

    AddLabel(F, 16, 18, '打印机:');
    CbPrinter := AddCombo(F, 100, 14, 250);
    FillComboFromStrings(CbPrinter, PrinterNames, Printer.PrinterIndex);

    AddLabel(F, 16, 52, '纸张:');
    CbPaper := AddCombo(F, 100, 48, 250);
    FillComboFromStrings(CbPaper, PaperNames,
      FindTextIndex(PaperNames, CurPaper));

    AddLabel(F, 16, 86, '方向:');
    RbPortrait := AddRadio(F, 100, 84, 100, '纵向',
      not (Printer.Orientation in [poLandscape, poReverseLandscape]));
    RbLandscape := AddRadio(F, 206, 84, 100, '横向',
      Printer.Orientation in [poLandscape, poReverseLandscape]);

    AddLabel(F, 16, 120, '份数:');
    EdCopies := AddEdit(F, 100, 116, 64, IntToStr(Max(1, Printer.Copies)));

    IsOHOS := Printer is TOHOSPrinter;
    AddLabel(F, 16, 154, '双面:');
    CbDuplex := AddCombo(F, 100, 150, 160);
    CbDuplex.Items.Add('单面');
    CbDuplex.Items.Add('双面（长边翻转）');
    CbDuplex.Items.Add('双面（短边翻转）');
    CbDuplex.ItemIndex := 0;
    if IsOHOS then
    begin
      if (TOHOSPrinter(Printer).DuplexMode >= 0) and
         (TOHOSPrinter(Printer).DuplexMode <= 2) then
        CbDuplex.ItemIndex := TOHOSPrinter(Printer).DuplexMode;
    end;

    AddLabel(F, 16, 188, '颜色:');
    CbColor := AddCombo(F, 100, 184, 160);
    CbColor.Items.Add('彩色');
    CbColor.Items.Add('黑白');
    CbColor.ItemIndex := 0;
    if IsOHOS and (TOHOSPrinter(Printer).ColorMode = 0) then
      CbColor.ItemIndex := 1;

    AddButton(F, 172, 232, '确定', mrOk, True);
    AddButton(F, 268, 232, '取消', mrCancel, False);

    Result := F.ShowModal = mrOk;
    if not Result then Exit;

    try
      if (CbPrinter.ItemIndex >= 0) and
         (CbPrinter.ItemIndex < Printer.Printers.Count) then
        Printer.PrinterIndex := CbPrinter.ItemIndex;
    except
    end;
    try
      if CbPaper.ItemIndex >= 0 then
        Printer.PaperSize.PaperName := CbPaper.Items[CbPaper.ItemIndex];
    except
    end;
    if RbLandscape.Checked then
      Printer.Orientation := poLandscape
    else
      Printer.Orientation := poPortrait;
    CopiesVal := StrToIntDef(Trim(EdCopies.Text), Max(1, Printer.Copies));
    if CopiesVal < 1 then CopiesVal := 1;
    ApplyCopiesToPrinter(CopiesVal);
    if IsOHOS then
    begin
      P := TOHOSPrinter(Printer);
      P.DuplexMode := Max(0, CbDuplex.ItemIndex);
      if CbColor.ItemIndex = 1 then
        P.ColorMode := 0
      else
        P.ColorMode := 1;
    end;
  finally
    F.Free;
    PrinterNames.Free;
    PaperNames.Free;
  end;
end;

{ ==================================================================== }
{ TPageSetupDialog                                                      }
{ ==================================================================== }

constructor TPageSetupDialog.Create(TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  FPageWidth := 0;
  FPageHeight := 0;
  FMarginLeft := 0;
  FMarginTop := 0;
  FMarginRight := 0;
  FMarginBottom := 0;
  FMinMarginLeft := cDefaultPageSetupMinMargin;
  FMinMarginTop := cDefaultPageSetupMinMargin;
  FMinMarginRight := cDefaultPageSetupMinMargin;
  FMinMarginBottom := cDefaultPageSetupMinMargin;
  FOptions := cDefaultPageSetupDialogOptions;
  FUnits := pmDefault;
end;

function TPageSetupDialog.DoExecute: Boolean;
var
  F: TForm;
  CbPaper: TComboBox;
  RbPortrait, RbLandscape: TRadioButton;
  PaperNames: TStringList;
  CurPaper: string;
  Idx: Integer;
begin
  Result := False;
  if Printer = nil then Exit;
  PaperNames := TStringList.Create;
  F := TOHOSDialogForm.CreateDialog(nil,
    IfThen(Title <> '', Title, '页面设置'), 340, 190);
  try
    try
      CurPaper := Printer.PaperSize.PaperName;
      for Idx := 0 to Printer.PaperSize.SupportedPapers.Count - 1 do
        PaperNames.Add(Printer.PaperSize.SupportedPapers[Idx]);
    except
      CurPaper := '';
      PaperNames.Clear;
    end;

    AddLabel(F, 16, 20, '纸张:');
    CbPaper := AddCombo(F, 100, 16, 210);
    FillComboFromStrings(CbPaper, PaperNames,
      FindTextIndex(PaperNames, CurPaper));

    AddLabel(F, 16, 60, '方向:');
    RbPortrait := AddRadio(F, 100, 58, 100, '纵向',
      not (Printer.Orientation in [poLandscape, poReverseLandscape]));
    RbLandscape := AddRadio(F, 206, 58, 100, '横向',
      Printer.Orientation in [poLandscape, poReverseLandscape]);

    AddButton(F, 132, 122, '确定', mrOk, True);
    AddButton(F, 228, 122, '取消', mrCancel, False);

    Result := F.ShowModal = mrOk;
    if not Result then Exit;

    try
      if CbPaper.ItemIndex >= 0 then
        Printer.PaperSize.PaperName := CbPaper.Items[CbPaper.ItemIndex];
    except
    end;
    if RbLandscape.Checked then
      Printer.Orientation := poLandscape
    else
      Printer.Orientation := poPortrait;
    FPageWidth := Printer.PaperSize.Width;
    FPageHeight := Printer.PaperSize.Height;
  finally
    F.Free;
    PaperNames.Free;
  end;
end;

procedure Register;
begin
  // Components are registered by the IDE only; nothing to do at runtime.
end;

end.
