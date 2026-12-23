unit lclfontshimtypes;

{ Plain C-ABI paragraph-layout data types shared by the OHOS lclfont shim
  binding (customdrawnwaylandfont_ohos) and its Typography wrapper
  (wlOhosTextLayout).  They live in a neutral unit so non-OHOS builds can
  compile wlOhosTextLayout's stubs without pulling in the OHOS-only binding
  and its libnative_drawing.so link dependency.  See
  entry/src/main/cpp/lclfontshim.h for the C side. }

{$mode objfpc}{$H+}
{$packrecords c}

interface

type
  TLclFontCharBox = record
    cpIndex: Int32;
    cpCount: Int32;
    line: Int32;
    rtl: Int32;
    left: Single;
    top: Single;
    right: Single;
    bottom: Single;
  end;
  PLclFontCharBox = ^TLclFontCharBox;

  TLclFontLineRange = record
    cpStart: Int32;
    cpEnd: Int32;
    u16Start: Int32;
    u16End: Int32;
    width: Single;
    height: Single;
    x: Single;
    y: Single;
  end;
  PLclFontLineRange = ^TLclFontLineRange;

  TLclFontLayoutFlags = LongInt;

const
  LCLFONT_LAYOUT_ELLIPSIS = 1;
  LCLFONT_LAYOUT_WRAP     = 2;
  LCLFONT_LAYOUT_RTL      = 4;
  LCLFONT_LAYOUT_LTR      = 8;

implementation

end.
