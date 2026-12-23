// Small C ABI bridge used by the Pascal Wayland widgetset for complex-script
// text shaping.  OH_Drawing typography is used here, with C++ headers and
// calling convention, because the Pascal-side typography paint path was not
// safe to consume on the device build.
//
// The returned bitmap is RGBA8888, premultiplied alpha, and must be freed
// with LclFontFreeBuffer.

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <native_drawing/drawing_bitmap.h>
#include <native_drawing/drawing_canvas.h>
#include <native_drawing/drawing_font_collection.h>
#include <native_drawing/drawing_text_typography.h>

#include "lclfontshim.h"

namespace {

// A non-shared collection is documented to be usable by exactly one
// OH_Drawing_TypographyCreate object.  Reusing one across calls crashes on
// some system builds (notably the x86_64 emulator), so each call creates and
// destroys its own collection.
struct FontCollectionHolder {
    OH_Drawing_FontCollection* collection = OH_Drawing_CreateFontCollection();
    FontCollectionHolder() = default;
    ~FontCollectionHolder()
    {
        if (collection != nullptr) {
            OH_Drawing_DestroyFontCollection(collection);
        }
    }
    FontCollectionHolder(const FontCollectionHolder&) = delete;
    FontCollectionHolder& operator=(const FontCollectionHolder&) = delete;
};

struct TypographyParts {
    OH_Drawing_TypographyStyle* style = nullptr;
    OH_Drawing_TextStyle* textStyle = nullptr;
    OH_Drawing_TypographyCreate* handler = nullptr;
    OH_Drawing_Typography* typography = nullptr;
};

void DestroyParts(TypographyParts& p)
{
    if (p.typography != nullptr) {
        OH_Drawing_DestroyTypography(p.typography);
    }
    if (p.handler != nullptr) {
        OH_Drawing_DestroyTypographyHandler(p.handler);
    }
    if (p.textStyle != nullptr) {
        OH_Drawing_DestroyTextStyle(p.textStyle);
    }
    if (p.style != nullptr) {
        OH_Drawing_DestroyTypographyStyle(p.style);
    }
    p = TypographyParts{};
}

bool Build(const char* text, float pixelSize, int bold, int italic, uint32_t color,
           OH_Drawing_FontCollection* collection, TypographyParts& p,
           float* width, float* height, float* baseline)
{
    if (text == nullptr || text[0] == '\0' || pixelSize <= 0.0f ||
        collection == nullptr) {
        return false;
    }

    p.style = OH_Drawing_CreateTypographyStyle();
    p.textStyle = OH_Drawing_CreateTextStyle();
    if (p.style == nullptr || p.textStyle == nullptr) {
        return false;
    }
    OH_Drawing_SetTypographyTextDirection(p.style, TEXT_DIRECTION_LTR);
    OH_Drawing_SetTypographyTextAlign(p.style, TEXT_ALIGN_LEFT);
    OH_Drawing_SetTextStyleColor(p.textStyle, color);
    OH_Drawing_SetTextStyleFontSize(p.textStyle, pixelSize);
    OH_Drawing_SetTextStyleFontWeight(p.textStyle,
        bold ? FONT_WEIGHT_700 : FONT_WEIGHT_400);
    OH_Drawing_SetTextStyleFontStyle(p.textStyle,
        italic ? FONT_STYLE_ITALIC : FONT_STYLE_NORMAL);

    p.handler = OH_Drawing_CreateTypographyHandler(p.style, collection);
    if (p.handler == nullptr) {
        return false;
    }
    OH_Drawing_TypographyHandlerPushTextStyle(p.handler, p.textStyle);
    OH_Drawing_TypographyHandlerAddText(p.handler, text);
    p.typography = OH_Drawing_CreateTypography(p.handler);
    if (p.typography == nullptr) {
        return false;
    }
    OH_Drawing_TypographyLayout(p.typography, 1000000.0);
    *width = static_cast<float>(OH_Drawing_TypographyGetLongestLine(p.typography));
    *height = static_cast<float>(OH_Drawing_TypographyGetHeight(p.typography));
    *baseline = static_cast<float>(OH_Drawing_TypographyGetAlphabeticBaseline(p.typography));
    if (*baseline <= 0.0f) {
        *baseline = pixelSize * 0.8f;
    }
    if (*height < *baseline) {
        *height = *baseline + pixelSize * 0.2f;
    }
    return *width > 0.0f;
}

// ---- UTF-8 / UTF-16 helpers shared by the layout API ----------------------

void AppendUtf16(std::u16string& out, uint32_t cp)
{
    if (cp <= 0xFFFFu) {
        out.push_back(static_cast<char16_t>(cp));
    } else {
        uint32_t v = cp - 0x10000u;
        out.push_back(static_cast<char16_t>(0xD800u + (v >> 10)));
        out.push_back(static_cast<char16_t>(0xDC00u + (v & 0x3FFu)));
    }
}

void DecodeUtf8(const std::string& s, std::u16string& out,
                std::vector<int32_t>& cpU16Start,
                std::vector<int32_t>& cpU16End)
{
    out.clear();
    cpU16Start.clear();
    cpU16End.clear();
    size_t i = 0;
    while (i < s.size()) {
        uint8_t b = static_cast<uint8_t>(s[i]);
        uint32_t cp = 0xFFFDu;
        size_t len = 1;
        if (b < 0x80) {
            cp = b;
            len = 1;
        } else if ((b & 0xE0) == 0xC0 && i + 1 < s.size()) {
            cp = ((b & 0x1Fu) << 6) |
                 (static_cast<uint8_t>(s[i + 1]) & 0x3Fu);
            len = 2;
        } else if ((b & 0xF0) == 0xE0 && i + 2 < s.size()) {
            cp = ((b & 0x0Fu) << 12) |
                 ((static_cast<uint8_t>(s[i + 1]) & 0x3Fu) << 6) |
                 (static_cast<uint8_t>(s[i + 2]) & 0x3Fu);
            len = 3;
        } else if ((b & 0xF8) == 0xF0 && i + 3 < s.size()) {
            cp = ((b & 0x07u) << 18) |
                 ((static_cast<uint8_t>(s[i + 1]) & 0x3Fu) << 12) |
                 ((static_cast<uint8_t>(s[i + 2]) & 0x3Fu) << 6) |
                 (static_cast<uint8_t>(s[i + 3]) & 0x3Fu);
            len = 4;
        }
        int32_t start = static_cast<int32_t>(out.size());
        AppendUtf16(out, cp);
        cpU16Start.push_back(start);
        cpU16End.push_back(static_cast<int32_t>(out.size()));
        i += len;
    }
}

bool IsRtlStrong(uint32_t cp)
{
    if ((cp >= 0x0590u && cp <= 0x08FFu) ||
        (cp >= 0xFB1Du && cp <= 0xFDFFu) ||
        (cp >= 0xFE70u && cp <= 0xFEFFu) ||
        (cp >= 0x10800u && cp <= 0x10FFFu) ||
        (cp >= 0x1E800u && cp <= 0x1EFFFu)) {
        return true;
    }
    if (cp == 0x200Fu || (cp >= 0x202Bu && cp <= 0x202Eu) ||
        (cp >= 0x2066u && cp <= 0x2069u)) {
        return true;
    }
    return false;
}

bool IsLtrStrong(uint32_t cp)
{
    if (IsRtlStrong(cp)) {
        return false;
    }
    if ((cp >= 'A' && cp <= 'Z') || (cp >= 'a' && cp <= 'z')) {
        return true;
    }
    if ((cp >= 0x00C0u && cp <= 0x058Fu) ||
        (cp >= 0x0900u && cp <= 0x1FFFu) ||
        (cp >= 0x2C00u && cp <= 0x2FFFu) ||
        (cp >= 0x3040u && cp <= 0xA4CFu) ||
        (cp >= 0xAC00u && cp <= 0xD7A3u) ||
        (cp >= 0xF900u && cp <= 0xFAFFu) ||
        (cp >= 0xFF00u && cp <= 0xFFEFu) ||
        (cp >= 0x10000u && cp <= 0x3FFFFu)) {
        return true;
    }
    return false;
}

bool DetectRtl(const std::u16string& u16, const std::vector<int32_t>& starts)
{
    for (size_t i = 0; i < starts.size(); ++i) {
        uint32_t cp = static_cast<uint16_t>(u16[starts[i]]);
        if (cp >= 0xD800u && cp <= 0xDBFFu && starts[i] + 1 < static_cast<int32_t>(u16.size())) {
            uint32_t lo = static_cast<uint16_t>(u16[starts[i] + 1]);
            cp = 0x10000u + ((cp - 0xD800u) << 10) + (lo - 0xDC00u);
        }
        if (IsRtlStrong(cp)) {
            return true;
        }
        if (IsLtrStrong(cp)) {
            return false;
        }
    }
    return false;
}

int32_t U16PosToCp(const std::vector<int32_t>& u16ToCp, int32_t u16Pos, int32_t cpCount)
{
    if (u16Pos < 0) {
        return 0;
    }
    if (u16Pos >= static_cast<int32_t>(u16ToCp.size())) {
        return cpCount;
    }
    return u16ToCp[static_cast<size_t>(u16Pos)];
}

struct LclFontLayout {
    OH_Drawing_FontCollection* collection = nullptr;
    OH_Drawing_TypographyStyle* style = nullptr;
    OH_Drawing_TextStyle* textStyle = nullptr;
    OH_Drawing_TypographyCreate* handler = nullptr;
    OH_Drawing_Typography* typography = nullptr;

    std::string utf8;
    std::u16string u16;
    std::vector<int32_t> cpU16Start;
    std::vector<int32_t> cpU16End;
    std::vector<int32_t> u16ToCp;
    std::vector<LclFontLineRange> lines;

    float width = 0.0f;
    float height = 0.0f;
    float ascent = 0.0f;
    float descent = 0.0f;
    int32_t lineCount = 0;
    bool valid = false;
    bool rtlParagraph = false;
};

int32_t FindLineForBox(const LclFontLayout* lay, float top, float bottom)
{
    if (lay->lines.empty()) {
        return 0;
    }
    float mid = (top + bottom) * 0.5f;
    for (size_t i = 0; i < lay->lines.size(); ++i) {
        float ly = lay->lines[i].y;
        float lh = lay->lines[i].height;
        if (lh <= 0.0f) {
            lh = lay->height;
        }
        if (mid >= ly - 1.0f && mid < ly + lh + 1.0f) {
            return static_cast<int32_t>(i);
        }
    }
    return 0;
}

bool IsCombiningMark(uint32_t cp)
{
    // Scripts that reach the Phase 3 complex layout path: Hebrew/Arabic
    // points, Indic vowel signs/viramas/nukta, Thai/Lao marks and Tibetan/
    // Myanmar/Khmer signs.  Latin combining diacritics too.
    if ((cp >= 0x0300u && cp <= 0x036Fu) ||
        (cp >= 0x0483u && cp <= 0x0489u) ||
        (cp >= 0x0591u && cp <= 0x05BDu) || cp == 0x05BFu ||
        (cp >= 0x05C1u && cp <= 0x05C2u) ||
        (cp >= 0x05C4u && cp <= 0x05C5u) || cp == 0x05C7u ||
        (cp >= 0x0610u && cp <= 0x061Au) ||
        (cp >= 0x064Bu && cp <= 0x065Fu) || cp == 0x0670u ||
        (cp >= 0x06D6u && cp <= 0x06DCu) ||
        (cp >= 0x06DFu && cp <= 0x06E4u) ||
        (cp >= 0x06E7u && cp <= 0x06E8u) ||
        (cp >= 0x06EAu && cp <= 0x06EDu) ||
        cp == 0x0711u || (cp >= 0x0730u && cp <= 0x074Au) ||
        (cp >= 0x07A6u && cp <= 0x07B0u) ||
        (cp >= 0x07EBu && cp <= 0x07F3u) ||
        (cp >= 0x0816u && cp <= 0x0819u) ||
        (cp >= 0x081Bu && cp <= 0x0823u) ||
        (cp >= 0x0825u && cp <= 0x0827u) ||
        (cp >= 0x0829u && cp <= 0x082Du) ||
        (cp >= 0x0859u && cp <= 0x085Bu) ||
        (cp >= 0x08D3u && cp <= 0x08E1u) ||
        (cp >= 0x08E3u && cp <= 0x0903u) ||
        (cp >= 0x093Au && cp <= 0x094Fu) ||
        (cp >= 0x0951u && cp <= 0x0957u) ||
        (cp >= 0x0962u && cp <= 0x0963u) ||
        (cp >= 0x0981u && cp <= 0x0983u) || cp == 0x09BCu ||
        (cp >= 0x09BEu && cp <= 0x09CDu) || cp == 0x09D7u ||
        (cp >= 0x09E2u && cp <= 0x09E3u) ||
        (cp >= 0x0A01u && cp <= 0x0A03u) || cp == 0x0A3Cu ||
        (cp >= 0x0A3Eu && cp <= 0x0A4Du) ||
        (cp >= 0x0A70u && cp <= 0x0A71u) || cp == 0x0A75u ||
        (cp >= 0x0A81u && cp <= 0x0A83u) || cp == 0x0ABCu ||
        (cp >= 0x0ABEu && cp <= 0x0ACDu) ||
        (cp >= 0x0AE2u && cp <= 0x0AE3u) ||
        (cp >= 0x0B01u && cp <= 0x0B03u) || cp == 0x0B3Cu ||
        (cp >= 0x0B3Eu && cp <= 0x0B4Du) || cp == 0x0B56u ||
        (cp >= 0x0B57u && cp <= 0x0B61u) ||
        (cp >= 0x0B82u && cp <= 0x0B83u) ||
        (cp >= 0x0BBEu && cp <= 0x0BCDu) || cp == 0x0BD7u ||
        (cp >= 0x0C00u && cp <= 0x0C04u) ||
        (cp >= 0x0C3Eu && cp <= 0x0C56u) ||
        (cp >= 0x0C62u && cp <= 0x0C63u) ||
        (cp >= 0x0C81u && cp <= 0x0C83u) || cp == 0x0CBCu ||
        (cp >= 0x0CBEu && cp <= 0x0CD6u) ||
        (cp >= 0x0CE2u && cp <= 0x0CE3u) ||
        (cp >= 0x0D00u && cp <= 0x0D03u) ||
        (cp >= 0x0D3Eu && cp <= 0x0D4Du) || cp == 0x0D57u ||
        (cp >= 0x0D62u && cp <= 0x0D63u) ||
        (cp >= 0x0D82u && cp <= 0x0D83u) || cp == 0x0DCAu ||
        (cp >= 0x0DCFu && cp <= 0x0DDFu) ||
        (cp >= 0x0DF2u && cp <= 0x0DF3u) ||
        (cp >= 0x0E31u && cp <= 0x0E3Au) ||
        (cp >= 0x0E47u && cp <= 0x0E4Eu) ||
        (cp >= 0x0EB1u && cp <= 0x0EBCu) ||
        (cp >= 0x0EC8u && cp <= 0x0ECDu) ||
        (cp >= 0x0F18u && cp <= 0x0F19u) || cp == 0x0F35u ||
        cp == 0x0F37u || cp == 0x0F39u ||
        (cp >= 0x0F3Eu && cp <= 0x0F3Fu) ||
        (cp >= 0x0F71u && cp <= 0x0F84u) ||
        (cp >= 0x0F86u && cp <= 0x0F87u) ||
        (cp >= 0x0F8Du && cp <= 0x0FBCu) || cp == 0x0FC6u ||
        (cp >= 0x102Bu && cp <= 0x103Eu) ||
        (cp >= 0x1056u && cp <= 0x1059u) ||
        (cp >= 0x105Eu && cp <= 0x1060u) ||
        (cp >= 0x1062u && cp <= 0x1064u) ||
        (cp >= 0x1067u && cp <= 0x106Du) ||
        (cp >= 0x1071u && cp <= 0x1074u) ||
        (cp >= 0x1082u && cp <= 0x108Du) || cp == 0x108Fu ||
        (cp >= 0x109Au && cp <= 0x109Du) ||
        (cp >= 0x17B4u && cp <= 0x17D3u) || cp == 0x17DDu ||
        (cp >= 0x1A17u && cp <= 0x1A1Bu) ||
        (cp >= 0x1A55u && cp <= 0x1A5Eu) ||
        (cp >= 0x1A61u && cp <= 0x1A64u) ||
        (cp >= 0x1A6Du && cp <= 0x1A72u) || cp == 0x1A7Fu ||
        (cp >= 0x1AB0u && cp <= 0x1AFFu) ||
        (cp >= 0x1B00u && cp <= 0x1B04u) ||
        (cp >= 0x1B34u && cp <= 0x1B44u) ||
        (cp >= 0x1B6Bu && cp <= 0x1B73u) ||
        (cp >= 0x1B80u && cp <= 0x1B82u) ||
        (cp >= 0x1BA1u && cp <= 0x1BADu) ||
        (cp >= 0x1BE6u && cp <= 0x1BF3u) ||
        (cp >= 0x1C24u && cp <= 0x1C37u) ||
        (cp >= 0x1CD0u && cp <= 0x1CD2u) ||
        (cp >= 0x1CD4u && cp <= 0x1CE8u) ||
        (cp >= 0x1CEDu && cp <= 0x1CF4u) ||
        (cp >= 0x1DC0u && cp <= 0x1DFFu) ||
        (cp >= 0x20D0u && cp <= 0x20FFu) ||
        (cp >= 0xFE00u && cp <= 0xFE0Fu) ||
        (cp >= 0xFE20u && cp <= 0xFE2Fu) ||
        (cp >= 0xE0100u && cp <= 0xE01EFu)) {
        return true;
    }
    return false;
}

bool IsVirama(uint32_t cp)
{
    switch (cp) {
        case 0x094Du: case 0x09CDu: case 0x0A4Du: case 0x0ACDu:
        case 0x0B4Du: case 0x0BCDu: case 0x0C4Du: case 0x0CCDu:
        case 0x0D4Du: case 0x0DCAu: case 0x0E3Au: case 0x0F84u:
        case 0x1039u: case 0x103Au: case 0x1714u: case 0x1734u:
        case 0x17D2u: case 0x1A60u: case 0x1B44u: case 0x1BAAu:
        case 0x1BF2u: case 0x1BF3u: case 0xA806u: case 0xA8C4u:
        case 0xA953u: case 0xA9C0u: case 0x11046u: case 0x11070u:
        case 0x11133u: case 0x111C0u: case 0x11235u: case 0x112EAu:
        case 0x1134Du: case 0x11442u: case 0x114C2u: case 0x115BFu:
        case 0x1163Fu: case 0x116B6u: case 0x11839u: case 0x119E0u:
            return true;
        default:
            return false;
    }
}

bool IsJoiner(uint32_t cp)
{
    return cp == 0x200Cu || cp == 0x200Du;
}

uint32_t CpValueAt(const std::u16string& u16, const std::vector<int32_t>& starts,
                   const std::vector<int32_t>& ends, int32_t i)
{
    uint32_t cp = static_cast<uint16_t>(u16[static_cast<size_t>(starts[i])]);
    if (cp >= 0xD800u && cp <= 0xDBFFu &&
        ends[i] - starts[i] >= 2 &&
        starts[i] + 1 < static_cast<int32_t>(u16.size())) {
        uint32_t lo = static_cast<uint16_t>(u16[static_cast<size_t>(starts[i] + 1)]);
        cp = 0x10000u + ((cp - 0xD800u) << 10) + (lo - 0xDC00u);
    }
    return cp;
}

}  // namespace

extern "C" int LclFontMeasureComplex(const char* text, float pixelSize,
    int bold, int italic, float* outWidth, float* outAscent, float* outDescent)
{
    if (outWidth == nullptr || outAscent == nullptr || outDescent == nullptr) {
        return 0;
    }
    TypographyParts parts;
    FontCollectionHolder collection;
    float width = 0.0f;
    float height = 0.0f;
    float baseline = 0.0f;
    if (!Build(text, pixelSize, bold, italic, 0xFFFFFFFFu, collection.collection,
               parts, &width, &height, &baseline)) {
        DestroyParts(parts);
        return 0;
    }
    *outWidth = width;
    *outAscent = baseline;
    *outDescent = height - baseline;
    DestroyParts(parts);
    return 1;
}

extern "C" void* LclFontRenderComplex(const char* text, float pixelSize,
    int bold, int italic, uint32_t color, int* outWidth, int* outHeight,
    int* outRowBytes, int* outAscent)
{
    if (outWidth == nullptr || outHeight == nullptr || outRowBytes == nullptr ||
        outAscent == nullptr) {
        return nullptr;
    }
    *outWidth = 0;
    *outHeight = 0;
    *outRowBytes = 0;
    *outAscent = 0;

    TypographyParts parts;
    FontCollectionHolder collection;
    float width = 0.0f;
    float height = 0.0f;
    float baseline = 0.0f;
    if (!Build(text, pixelSize, bold, italic, color, collection.collection, parts,
               &width, &height, &baseline)) {
        DestroyParts(parts);
        return nullptr;
    }

    const uint32_t bitmapW = static_cast<uint32_t>(width) + 4;
    const uint32_t bitmapH = static_cast<uint32_t>(height) + 4;
    if (bitmapW == 0 || bitmapH == 0 || bitmapW > 16384 || bitmapH > 16384) {
        DestroyParts(parts);
        return nullptr;
    }

    OH_Drawing_Bitmap* bitmap = OH_Drawing_BitmapCreate();
    if (bitmap == nullptr) {
        DestroyParts(parts);
        return nullptr;
    }
    OH_Drawing_BitmapFormat format { COLOR_FORMAT_RGBA_8888, ALPHA_FORMAT_PREMUL };
    OH_Drawing_BitmapBuild(bitmap, bitmapW, bitmapH, &format);

    OH_Drawing_Canvas* canvas = OH_Drawing_CanvasCreate();
    if (canvas == nullptr) {
        OH_Drawing_BitmapDestroy(bitmap);
        DestroyParts(parts);
        return nullptr;
    }
    OH_Drawing_CanvasBind(canvas, bitmap);
    OH_Drawing_CanvasClear(canvas, 0);
    OH_Drawing_TypographyPaint(parts.typography, canvas, 2.0, 2.0);

    const uint32_t rowBytes = bitmapW * 4;
    void* copy = std::malloc(static_cast<size_t>(rowBytes) * bitmapH);
    if (copy == nullptr) {
        OH_Drawing_CanvasDestroy(canvas);
        OH_Drawing_BitmapDestroy(bitmap);
        DestroyParts(parts);
        return nullptr;
    }
    OH_Drawing_Image_Info info {
        static_cast<int32_t>(bitmapW), static_cast<int32_t>(bitmapH),
        COLOR_FORMAT_RGBA_8888, ALPHA_FORMAT_PREMUL
    };
    if (!OH_Drawing_BitmapReadPixels(bitmap, &info, copy, rowBytes, 0, 0)) {
        std::free(copy);
        OH_Drawing_CanvasDestroy(canvas);
        OH_Drawing_BitmapDestroy(bitmap);
        DestroyParts(parts);
        return nullptr;
    }

    OH_Drawing_CanvasDestroy(canvas);
    OH_Drawing_BitmapDestroy(bitmap);
    DestroyParts(parts);

    *outWidth = static_cast<int>(bitmapW);
    *outHeight = static_cast<int>(bitmapH);
    *outRowBytes = static_cast<int>(rowBytes);
    *outAscent = static_cast<int>(baseline);
    return copy;
}

extern "C" void LclFontFreeBuffer(void* buffer)
{
    std::free(buffer);
}

// ---- Phase 3 layout API ----------------------------------------------------

extern "C" void* LclFontLayoutCreate(const char* text, float pixelSize, int weight,
    int italic, float maxWidth, int flags, int maxLines, uint32_t color)
{
    if (text == nullptr || text[0] == '\0' || pixelSize <= 0.0f) {
        return nullptr;
    }

    LclFontLayout* lay = new LclFontLayout();
    lay->utf8 = text;
    DecodeUtf8(lay->utf8, lay->u16, lay->cpU16Start, lay->cpU16End);
    lay->u16ToCp.assign(lay->u16.size() + 1, static_cast<int32_t>(lay->cpU16Start.size()));
    for (size_t i = 0; i < lay->cpU16Start.size(); ++i) {
        for (int32_t p = lay->cpU16Start[i]; p < lay->cpU16End[i]; ++p) {
            lay->u16ToCp[static_cast<size_t>(p)] = static_cast<int32_t>(i);
        }
    }

    bool rtl = DetectRtl(lay->u16, lay->cpU16Start);
    if ((flags & LCLFONT_LAYOUT_RTL) != 0) {
        rtl = true;
    } else if ((flags & LCLFONT_LAYOUT_LTR) != 0) {
        rtl = false;
    }
    lay->rtlParagraph = rtl;

    lay->collection = OH_Drawing_CreateFontCollection();
    lay->style = OH_Drawing_CreateTypographyStyle();
    lay->textStyle = OH_Drawing_CreateTextStyle();
    if (lay->collection == nullptr || lay->style == nullptr || lay->textStyle == nullptr) {
        LclFontLayoutDestroy(lay);
        return nullptr;
    }

    OH_Drawing_SetTypographyTextDirection(lay->style,
        rtl ? TEXT_DIRECTION_RTL : TEXT_DIRECTION_LTR);
    OH_Drawing_SetTypographyTextAlign(lay->style, TEXT_ALIGN_LEFT);
    OH_Drawing_SetTypographyTextBreakStrategy(lay->style, BREAK_STRATEGY_GREEDY);
    OH_Drawing_SetTypographyTextWordBreakType(lay->style,
        (flags & LCLFONT_LAYOUT_WRAP) ? WORD_BREAK_TYPE_BREAK_WORD : WORD_BREAK_TYPE_NORMAL);
    if ((flags & LCLFONT_LAYOUT_ELLIPSIS) != 0) {
        OH_Drawing_SetTypographyTextEllipsis(lay->style, "...");
        OH_Drawing_SetTypographyTextEllipsisModal(lay->style, ELLIPSIS_MODAL_TAIL);
        if (maxLines <= 0) {
            maxLines = 1;
        }
    }
    if (maxLines > 0) {
        OH_Drawing_SetTypographyTextMaxLines(lay->style, maxLines);
    }

    int w = weight;
    if (w <= 0) {
        w = 400;
    }
    int wi = w / 100 - 1;
    if (wi < 0) wi = 0;
    if (wi > 8) wi = 8;
    if (color == 0u) {
        color = 0xFF000000u;
    }
    OH_Drawing_SetTextStyleColor(lay->textStyle, color);
    OH_Drawing_SetTextStyleFontSize(lay->textStyle, pixelSize);
    OH_Drawing_SetTextStyleFontWeight(lay->textStyle, static_cast<OH_Drawing_FontWeight>(wi));
    OH_Drawing_SetTextStyleFontStyle(lay->textStyle,
        italic ? FONT_STYLE_ITALIC : FONT_STYLE_NORMAL);

    lay->handler = OH_Drawing_CreateTypographyHandler(lay->style, lay->collection);
    if (lay->handler == nullptr) {
        LclFontLayoutDestroy(lay);
        return nullptr;
    }
    OH_Drawing_TypographyHandlerPushTextStyle(lay->handler, lay->textStyle);
    OH_Drawing_TypographyHandlerAddText(lay->handler, lay->utf8.c_str());
    lay->typography = OH_Drawing_CreateTypography(lay->handler);
    if (lay->typography == nullptr) {
        LclFontLayoutDestroy(lay);
        return nullptr;
    }

    const double layoutWidth = (maxWidth > 0.0f) ? static_cast<double>(maxWidth) : 1000000.0;
    OH_Drawing_TypographyLayout(lay->typography, layoutWidth);

    lay->width = static_cast<float>(OH_Drawing_TypographyGetLongestLine(lay->typography));
    lay->height = static_cast<float>(OH_Drawing_TypographyGetHeight(lay->typography));
    lay->ascent = static_cast<float>(OH_Drawing_TypographyGetAlphabeticBaseline(lay->typography));
    if (lay->ascent <= 0.0f) {
        lay->ascent = pixelSize * 0.8f;
    }
    if (lay->height < lay->ascent) {
        lay->height = lay->ascent + pixelSize * 0.2f;
    }
    lay->descent = lay->height - lay->ascent;
    lay->lineCount = static_cast<int32_t>(OH_Drawing_TypographyGetLineCount(lay->typography));
    if (lay->lineCount <= 0) {
        lay->lineCount = 1;
    }

    // Collect per-line ranges from LineMetrics (API 12): startIndex/endIndex
    // are UTF-16 code units.  Lines with trailing spaces share those spaces
    // with the next line's start; extend each line end up to the next start
    // (and the last line to the end) so the ranges cover every character.
    lay->lines.reserve(static_cast<size_t>(lay->lineCount));
    float fallbackY = 0.0f;
    for (int32_t li = 0; li < lay->lineCount; ++li) {
        OH_Drawing_LineMetrics m;
        std::memset(&m, 0, sizeof(m));
        bool haveMetric = OH_Drawing_TypographyGetLineMetricsAt(lay->typography, li, &m);
        LclFontLineRange r{};
        r.cpStart = 0;
        r.cpEnd = static_cast<int32_t>(lay->cpU16Start.size());
        r.width = haveMetric ? static_cast<float>(m.width)
                             : static_cast<float>(OH_Drawing_TypographyGetLineWidth(lay->typography, li));
        r.height = haveMetric ? static_cast<float>(m.height)
                              : static_cast<float>(OH_Drawing_TypographyGetLineHeight(lay->typography, li));
        if (r.height <= 0.0f) {
            r.height = lay->height / static_cast<float>(lay->lineCount);
        }
        r.x = haveMetric ? static_cast<float>(m.x) : 0.0f;
        r.y = haveMetric ? static_cast<float>(m.y) : fallbackY;
        fallbackY = r.y + r.height;
        int32_t us = haveMetric ? static_cast<int32_t>(m.startIndex) : 0;
        int32_t ue = haveMetric ? static_cast<int32_t>(m.endIndex) : 0;
        if (ue < us) {
            ue = us;
        }
        if (us < 0) us = 0;
        if (us > static_cast<int32_t>(lay->u16.size())) us = static_cast<int32_t>(lay->u16.size());
        if (ue > static_cast<int32_t>(lay->u16.size())) ue = static_cast<int32_t>(lay->u16.size());
        r.u16Start = us;
        r.u16End = ue;
        r.cpStart = U16PosToCp(lay->u16ToCp, us, static_cast<int32_t>(lay->cpU16Start.size()));
        r.cpEnd = U16PosToCp(lay->u16ToCp, ue, static_cast<int32_t>(lay->cpU16Start.size()));
        lay->lines.push_back(r);
    }
    for (size_t li = 0; li + 1 < lay->lines.size(); ++li) {
        if (lay->lines[li].u16End < lay->lines[li + 1].u16Start) {
            lay->lines[li].u16End = lay->lines[li + 1].u16Start;
            lay->lines[li].cpEnd = lay->lines[li + 1].cpStart;
        }
    }
    if (!lay->lines.empty()) {
        lay->lines.back().u16End = static_cast<int32_t>(lay->u16.size());
        lay->lines.back().cpEnd = static_cast<int32_t>(lay->cpU16Start.size());
    }

    lay->valid = true;
    return lay;
}

extern "C" void LclFontLayoutDestroy(void* layout)
{
    if (layout == nullptr) {
        return;
    }
    LclFontLayout* lay = static_cast<LclFontLayout*>(layout);
    if (lay->typography != nullptr) {
        OH_Drawing_DestroyTypography(lay->typography);
    }
    if (lay->handler != nullptr) {
        OH_Drawing_DestroyTypographyHandler(lay->handler);
    }
    if (lay->textStyle != nullptr) {
        OH_Drawing_DestroyTextStyle(lay->textStyle);
    }
    if (lay->style != nullptr) {
        OH_Drawing_DestroyTypographyStyle(lay->style);
    }
    if (lay->collection != nullptr) {
        OH_Drawing_DestroyFontCollection(lay->collection);
    }
    delete lay;
}

extern "C" int LclFontLayoutGetMetrics(void* layout, float* outWidth, float* outHeight,
    float* outAscent, float* outDescent, int* outLineCount)
{
    if (layout == nullptr) {
        return 0;
    }
    LclFontLayout* lay = static_cast<LclFontLayout*>(layout);
    if (!lay->valid) {
        return 0;
    }
    if (outWidth != nullptr) *outWidth = lay->width;
    if (outHeight != nullptr) *outHeight = lay->height;
    if (outAscent != nullptr) *outAscent = lay->ascent;
    if (outDescent != nullptr) *outDescent = lay->descent;
    if (outLineCount != nullptr) *outLineCount = lay->lineCount;
    return 1;
}

extern "C" LclFontCharBox* LclFontLayoutGetClusters(void* layout, int32_t* outCount)
{
    if (outCount != nullptr) {
        *outCount = 0;
    }
    if (layout == nullptr) {
        return nullptr;
    }
    LclFontLayout* lay = static_cast<LclFontLayout*>(layout);
    if (!lay->valid) {
        return nullptr;
    }
    const int32_t cpCount = static_cast<int32_t>(lay->cpU16Start.size());
    if (cpCount <= 0) {
        return nullptr;
    }

    std::vector<LclFontCharBox> out;
    out.reserve(static_cast<size_t>(cpCount));

    // Group codepoints into shaping clusters (base + combining signs, virama
    // conjuncts, joiners), then ask Typography for each cluster's visual box.
    // Single-codepoint queries return empty boxes for non-base members of a
    // conjunct/combining cluster, while a whole-cluster range returns the
    // cluster box.
    int32_t clusterStart = 0;
    for (int32_t i = 1; i <= cpCount; ++i) {
        bool join = false;
        if (i < cpCount) {
            uint32_t cp = CpValueAt(lay->u16, lay->cpU16Start, lay->cpU16End, i);
            uint32_t prev = CpValueAt(lay->u16, lay->cpU16Start, lay->cpU16End, i - 1);
            join = IsCombiningMark(cp) || IsJoiner(cp);
            if (!join && IsVirama(prev)) {
                join = true;
            }
            if (!join && IsJoiner(prev) && i >= 2 &&
                IsVirama(CpValueAt(lay->u16, lay->cpU16Start, lay->cpU16End, i - 2))) {
                join = true;
            }
        }
        if (!join) {
            int32_t clusterEnd = i;  // exclusive
            int32_t s = lay->cpU16Start[static_cast<size_t>(clusterStart)];
            int32_t e = lay->cpU16End[static_cast<size_t>(clusterEnd - 1)];
            LclFontCharBox b{};
            b.cpIndex = clusterStart;
            b.cpCount = clusterEnd - clusterStart;
            b.line = 0;
            b.rtl = lay->rtlParagraph ? 1 : 0;
            b.left = b.right = b.top = b.bottom = 0.0f;
            OH_Drawing_TextBox* tb = OH_Drawing_TypographyGetRectsForRange(
                lay->typography, static_cast<size_t>(s), static_cast<size_t>(e),
                RECT_HEIGHT_STYLE_TIGHT, RECT_WIDTH_STYLE_TIGHT);
            size_t tbCount = 0;
            if (tb != nullptr) {
                tbCount = OH_Drawing_GetSizeOfTextBox(tb);
                if (tbCount > 0) {
                    b.left = OH_Drawing_GetLeftFromTextBox(tb, 0);
                    b.right = OH_Drawing_GetRightFromTextBox(tb, 0);
                    b.top = OH_Drawing_GetTopFromTextBox(tb, 0);
                    b.bottom = OH_Drawing_GetBottomFromTextBox(tb, 0);
                    for (size_t bi = 1; bi < tbCount; ++bi) {
                        b.left = std::min(b.left, OH_Drawing_GetLeftFromTextBox(tb, static_cast<int>(bi)));
                        b.right = std::max(b.right, OH_Drawing_GetRightFromTextBox(tb, static_cast<int>(bi)));
                        b.top = std::min(b.top, OH_Drawing_GetTopFromTextBox(tb, static_cast<int>(bi)));
                        b.bottom = std::max(b.bottom, OH_Drawing_GetBottomFromTextBox(tb, static_cast<int>(bi)));
                    }
                    int dir = OH_Drawing_GetTextDirectionFromTextBox(tb, 0);
                    b.rtl = (dir == TEXT_DIRECTION_RTL) ? 1 : 0;
                    b.line = FindLineForBox(lay, b.top, b.bottom);
                }
                OH_Drawing_TypographyDestroyTextBox(tb);
            }
            out.push_back(b);
            clusterStart = i;
        }
    }
    const int32_t count = static_cast<int32_t>(out.size());
    if (count <= 0) {
        return nullptr;
    }
    LclFontCharBox* boxes = static_cast<LclFontCharBox*>(
        std::malloc(sizeof(LclFontCharBox) * static_cast<size_t>(count)));
    if (boxes == nullptr) {
        return nullptr;
    }
    std::memcpy(boxes, out.data(), sizeof(LclFontCharBox) * static_cast<size_t>(count));
    if (outCount != nullptr) {
        *outCount = count;
    }
    return boxes;
}

extern "C" LclFontLineRange* LclFontLayoutGetLines(void* layout, int32_t* outCount)
{
    if (outCount != nullptr) {
        *outCount = 0;
    }
    if (layout == nullptr) {
        return nullptr;
    }
    LclFontLayout* lay = static_cast<LclFontLayout*>(layout);
    if (!lay->valid) {
        return nullptr;
    }
    const int32_t n = static_cast<int32_t>(lay->lines.size());
    if (outCount != nullptr) {
        *outCount = n;
    }
    if (n <= 0) {
        return nullptr;
    }
    LclFontLineRange* out = static_cast<LclFontLineRange*>(
        std::malloc(sizeof(LclFontLineRange) * static_cast<size_t>(n)));
    if (out == nullptr) {
        if (outCount != nullptr) {
            *outCount = 0;
        }
        return nullptr;
    }
    std::memcpy(out, lay->lines.data(), sizeof(LclFontLineRange) * static_cast<size_t>(n));
    return out;
}

extern "C" int LclFontLayoutHitTest(void* layout, float x, float y, int32_t* outCp,
    int32_t* outAffinity, int32_t* outLine)
{
    if (outCp != nullptr) *outCp = 0;
    if (outAffinity != nullptr) *outAffinity = 0;
    if (outLine != nullptr) *outLine = 0;
    if (layout == nullptr) {
        return 0;
    }
    LclFontLayout* lay = static_cast<LclFontLayout*>(layout);
    if (!lay->valid) {
        return 0;
    }
    OH_Drawing_PositionAndAffinity* pa =
        OH_Drawing_TypographyGetGlyphPositionAtCoordinateWithCluster(
            lay->typography, static_cast<double>(x), static_cast<double>(y));
    if (pa == nullptr) {
        return 0;
    }
    size_t pos = OH_Drawing_GetPositionFromPositionAndAffinity(pa);
    int affinity = OH_Drawing_GetAffinityFromPositionAndAffinity(pa);
    OH_Drawing_DestroyPositionAndAffinity(pa);
    int32_t cp = U16PosToCp(lay->u16ToCp, static_cast<int32_t>(pos),
                            static_cast<int32_t>(lay->cpU16Start.size()));
    if (outCp != nullptr) *outCp = cp;
    if (outAffinity != nullptr) *outAffinity = affinity;
    if (outLine != nullptr) {
        // Resolve the visual line from y against the stored line boxes.
        int32_t line = 0;
        for (size_t i = 0; i < lay->lines.size(); ++i) {
            float ly = lay->lines[i].y;
            float lh = lay->lines[i].height;
            if (lh <= 0.0f) lh = lay->height;
            if (static_cast<float>(y) >= ly && static_cast<float>(y) < ly + lh) {
                line = static_cast<int32_t>(i);
                break;
            }
            if (static_cast<float>(y) >= ly) {
                line = static_cast<int32_t>(i);
            }
        }
        *outLine = line;
    }
    return 1;
}

extern "C" void* LclFontLayoutRender(void* layout, int32_t* outWidth, int32_t* outHeight,
    int32_t* outRowBytes, int32_t* outPad, float* outWidthPx, float* outHeightPx)
{
    if (outWidth != nullptr) *outWidth = 0;
    if (outHeight != nullptr) *outHeight = 0;
    if (outRowBytes != nullptr) *outRowBytes = 0;
    if (outPad != nullptr) *outPad = 0;
    if (outWidthPx != nullptr) *outWidthPx = 0.0f;
    if (outHeightPx != nullptr) *outHeightPx = 0.0f;
    if (layout == nullptr) {
        return nullptr;
    }
    LclFontLayout* lay = static_cast<LclFontLayout*>(layout);
    if (!lay->valid) {
        return nullptr;
    }
    const int32_t pad = 4;
    const uint32_t bitmapW = static_cast<uint32_t>(std::ceil(lay->width)) + pad * 2;
    const uint32_t bitmapH = static_cast<uint32_t>(std::ceil(lay->height)) + pad * 2;
    if (bitmapW == 0 || bitmapH == 0 || bitmapW > 16384 || bitmapH > 16384) {
        return nullptr;
    }
    OH_Drawing_Bitmap* bitmap = OH_Drawing_BitmapCreate();
    if (bitmap == nullptr) {
        return nullptr;
    }
    OH_Drawing_BitmapFormat format { COLOR_FORMAT_RGBA_8888, ALPHA_FORMAT_PREMUL };
    OH_Drawing_BitmapBuild(bitmap, bitmapW, bitmapH, &format);
    OH_Drawing_Canvas* canvas = OH_Drawing_CanvasCreate();
    if (canvas == nullptr) {
        OH_Drawing_BitmapDestroy(bitmap);
        return nullptr;
    }
    OH_Drawing_CanvasBind(canvas, bitmap);
    OH_Drawing_CanvasClear(canvas, 0);
    OH_Drawing_TypographyPaint(lay->typography, canvas, static_cast<double>(pad),
                               static_cast<double>(pad));

    const uint32_t rowBytes = bitmapW * 4;
    void* copy = std::malloc(static_cast<size_t>(rowBytes) * bitmapH);
    if (copy == nullptr) {
        OH_Drawing_CanvasDestroy(canvas);
        OH_Drawing_BitmapDestroy(bitmap);
        return nullptr;
    }
    OH_Drawing_Image_Info info {
        static_cast<int32_t>(bitmapW), static_cast<int32_t>(bitmapH),
        COLOR_FORMAT_RGBA_8888, ALPHA_FORMAT_PREMUL
    };
    if (!OH_Drawing_BitmapReadPixels(bitmap, &info, copy, rowBytes, 0, 0)) {
        std::free(copy);
        OH_Drawing_CanvasDestroy(canvas);
        OH_Drawing_BitmapDestroy(bitmap);
        return nullptr;
    }
    OH_Drawing_CanvasDestroy(canvas);
    OH_Drawing_BitmapDestroy(bitmap);

    if (outWidth != nullptr) *outWidth = static_cast<int32_t>(bitmapW);
    if (outHeight != nullptr) *outHeight = static_cast<int32_t>(bitmapH);
    if (outRowBytes != nullptr) *outRowBytes = static_cast<int32_t>(rowBytes);
    if (outPad != nullptr) *outPad = pad;
    if (outWidthPx != nullptr) *outWidthPx = lay->width;
    if (outHeightPx != nullptr) *outHeightPx = lay->height;
    return copy;
}
