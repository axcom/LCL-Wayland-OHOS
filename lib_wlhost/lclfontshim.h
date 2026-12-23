#pragma once

#include <cstdint>

#ifdef __cplusplus
extern "C" {
#endif

// Complex-script typography entry points backed by OH_Drawing.
// LclFontRenderComplex returns an RGBA8888, premultiplied-alpha buffer
// allocated with malloc; release it with LclFontFreeBuffer.

int LclFontMeasureComplex(const char* text, float pixelSize,
    int bold, int italic, float* outWidth, float* outAscent, float* outDescent);

void* LclFontRenderComplex(const char* text, float pixelSize,
    int bold, int italic, uint32_t color, int* outWidth, int* outHeight,
    int* outRowBytes, int* outAscent);

void LclFontFreeBuffer(void* buffer);

// ---- Phase 3: paragraph layout, clusters, caret and hit-test ----
//
// Layout flags.  Zero selects the paragraph direction from the first strong
// character (matching BGRA's fbmAuto / Unicode UAX #9 P2/P3).
#define LCLFONT_LAYOUT_ELLIPSIS 1
#define LCLFONT_LAYOUT_WRAP     2
#define LCLFONT_LAYOUT_RTL      4
#define LCLFONT_LAYOUT_LTR      8

// One cluster of UTF-8 codepoints with its visual box in layout pixels.
// cpIndex/cpCount are UTF-8 codepoint indices.  left/top/right/bottom are
// relative to the layout origin; rtl is 1 when the box belongs to an RTL run.
typedef struct LclFontCharBox {
    int32_t cpIndex;
    int32_t cpCount;
    int32_t line;
    int32_t rtl;
    float left;
    float top;
    float right;
    float bottom;
} LclFontCharBox;

// One visual line of a (possibly wrapped) layout.  cpStart/cpEnd are UTF-8
// codepoint indices, half-open [cpStart, cpEnd).
typedef struct LclFontLineRange {
    int32_t cpStart;
    int32_t cpEnd;
    int32_t u16Start;
    int32_t u16End;
    float width;
    float height;
    float x;
    float y;
} LclFontLineRange;

// pixelSize is in device pixels (the same value LCL uses for Font.Height).
// weight is a CSS weight (100..900) with italic 0/1.  maxWidth <= 0 means
// unlimited; maxLines <= 0 means unlimited; flags are LCLFONT_LAYOUT_*.
// color is 0xAARRGGBB; the rendered buffer is premultiplied RGBA8888 in that
// colour (or the glyph's own colours for colour emoji).
void* LclFontLayoutCreate(const char* text, float pixelSize, int weight,
    int italic, float maxWidth, int flags, int maxLines, uint32_t color);

void LclFontLayoutDestroy(void* layout);

// outWidth is the layout's longest line width, outHeight its total height.
// outAscent/outDescent are the alphabetic baseline offsets of the first line.
int LclFontLayoutGetMetrics(void* layout, float* outWidth, float* outHeight,
    float* outAscent, float* outDescent, int* outLineCount);

// Returns a malloc'ed LclFontCharBox array (logical cluster order); release
// it with LclFontFreeBuffer.  Returns null when layout is null or empty.
LclFontCharBox* LclFontLayoutGetClusters(void* layout, int32_t* outCount);

// Returns a malloc'ed LclFontLineRange array (top-to-bottom visual lines);
// release it with LclFontFreeBuffer.
LclFontLineRange* LclFontLayoutGetLines(void* layout, int32_t* outCount);

// Typography caret hit-test at layout-relative (x, y).  Returns the UTF-8
// codepoint index; outAffinity receives OH_Drawing_GetAffinityFromPositionAndAffinity
// (0 upstream / 1 downstream), outLine the visual line index.
int LclFontLayoutHitTest(void* layout, float x, float y, int32_t* outCp,
    int32_t* outAffinity, int32_t* outLine);

// Renders the laid-out paragraph as white (0xFFFFFFFF) glyph coverage into a
// newly malloc'ed RGBA8888 premultiplied buffer of *outWidth x *outHeight.
// The layout origin inside the buffer is (pad, pad).  Release with
// LclFontFreeBuffer.  outWidthPx/outHeightPx receive the layout's pixel size.
void* LclFontLayoutRender(void* layout, int32_t* outWidth, int32_t* outHeight,
    int32_t* outRowBytes, int32_t* outPad, float* outWidthPx,
    float* outHeightPx);

#ifdef __cplusplus
}
#endif
