{ =============================================================================
  Wayland Widgetset -- locally authored source file
  Author : Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176)
  Date   : 2026-12-01
  See    : docs/04-Source-Provenance-and-Acknowledgment.md
  ============================================================================= }
unit xdgdecoration;

{ Minimal bindings for zxdg_decoration_manager_v1 and
  zxdg_toplevel_decoration_v1. These are the standard Wayland-protocol
  interfaces a client uses to ask the compositor for server-side window
  decorations (title bar plus minimize / maximize / close buttons). }

{$mode delphi}{$H+}{$modeswitch advancedrecords}

interface

uses
  Classes, SysUtils, ctypes, waylandwire, waylandcore;

const
  XDG_DECORATION_MODE_CLIENT_SIDE = 1;
  XDG_DECORATION_MODE_SERVER_SIDE = 2;

type
  TXdgDecorationManagerV1 = class;
  TXdgToplevelDecorationV1 = class;

  { zxdg_decoration_manager_v1 }
  TXdgDecorationManagerV1 = class(TWaylandObject)
  public
    function GetToplevelDecoration(AToplevel: TWaylandObject): TXdgToplevelDecorationV1;
    procedure DestroyRequest;
  end;

  { zxdg_toplevel_decoration_v1 }
  TXdgToplevelDecorationV1 = class(TWaylandObject)
  protected
    procedure Dispatch(Opcode: Word; var Reader: TWlReader); override;
  public
    { Last mode reported by the compositor via the configure event. }
    LastConfiguredMode: LongWord;
    procedure SetMode(AMode: LongWord);
    procedure UnsetMode;
    procedure DestroyRequest;
  end;

implementation

{ TXdgDecorationManagerV1 }

function TXdgDecorationManagerV1.GetToplevelDecoration(
  AToplevel: TWaylandObject): TXdgToplevelDecorationV1;
var
  W: TWlWriter;
  DecoId: TWlObjectId;
begin
  DecoId := FDisplay.NewId;
  Result := TXdgToplevelDecorationV1.Create(FDisplay, DecoId);
  FDisplay.Register(Result);
  W.Reset;
  W.WriteNewId(DecoId);
  W.WriteObject(AToplevel.Id);
  SendRequest(0, W);  { get_toplevel_decoration }
end;

procedure TXdgDecorationManagerV1.DestroyRequest;
begin
  SendRequest(0);
end;

{ TXdgToplevelDecorationV1 }

procedure TXdgToplevelDecorationV1.Dispatch(Opcode: Word; var Reader: TWlReader);
begin
  if Opcode = 0 then  { configure(mode) }
    LastConfiguredMode := Reader.ReadUInt;
end;

procedure TXdgToplevelDecorationV1.SetMode(AMode: LongWord);
var
  W: TWlWriter;
begin
  W.Reset;
  W.WriteUInt(AMode);
  SendRequest(1, W);  { set_mode }
end;

procedure TXdgToplevelDecorationV1.UnsetMode;
begin
  SendRequest(2);     { unset_mode }
end;

procedure TXdgToplevelDecorationV1.DestroyRequest;
begin
  SendRequest(0);     { destroy }
end;

end.
