{ Local modifications by Qiufeng, Wayland Widgetset Maintainer (QQ: 315795176),
  2026-12-01. Upstream original copyright stays with its respective authors.
  See docs/04-Source-Provenance-and-Acknowledgment.md. }
{ This unit was automatically created by update_allunits }

{ This directory is only on the unit/include path when LCL is being built for
  the Wayland widgetset, so the backend selector macro is implied by being
  here. Defining it locally means lazbuild / the IDE can build the LCL package
  without passing -dCD_Wayland on the command line: without the macro the
  customdrawn units fall back to their X11 branch, and the resulting binary is
  a working-but-invisible X11 client (no X server under a Wayland session). }
{$IFNDEF CD_Wayland}
  {$DEFINE CD_Wayland}
{$ENDIF}

unit AllLCLIntfUnits;
{$HINTS OFF}
interface
uses
  //win32wsdialogs,
  //win32extra,
  //win32wsextdlgs,
  //win32wschecklst,
  //win32wsstdctrls,
  //win32wscalendar,
  //win32def,
  //win32wstoolwin,
  interfaces,
  //win32proc,
  //win32wspairsplitter,
{  win32themes,
  win32wsmenus,
  win32debug,}
  customdrawnwscontrols,
  customdrawnwsfactory,
  {win32wsextctrls,
  win32wscomctrls,
  win32wsgrids,
  win32wsimglist,}
  customdrawnint,
  {win32wsspin,
  win32wsbuttons,}
  customdrawnwsforms
  {$IFDEF OHOS}, osprinters, printersdlgs{$ENDIF};
implementation
end.
