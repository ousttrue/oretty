// 色付きの絵文字を、ImGui の文字の置き場（アトラス）に載せる。
// 図形を重ねるフォントは、color_glyphs.zig が形と色を読み、stb_truetype で塗る。
// 絵を持つフォントは、bitmap_glyphs.zig が縮めた絵を作る。
#include "color_font.h"
#include "imgui_internal.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>
// imgui_internal.h が同じ名前を先に宣言している。この中でしか使わないので、名前を変える
#define stbrp_node color_font_stbrp_node
#define STBTT_STATIC
#define STB_TRUETYPE_IMPLEMENTATION
#pragma clang diagnostic ignored "-Wunused-function"
#include "imstb_truetype.h"

struct Layer {
    uint32_t glyph, color;
};
extern "C" uint32_t oretty_color_layers(const void *data, size_t size, uint32_t index, uint32_t glyph, Layer *out, uint32_t capacity);

struct Bitmap {
    unsigned char *pixels;
    uint32_t width, height;
    int32_t x, y;
};
extern "C" uint32_t oretty_bitmap_glyph(const void *data, size_t size, uint32_t index, uint32_t c);
extern "C" float oretty_bitmap_advance(const void *data, size_t size, uint32_t index, uint32_t glyph);
extern "C" bool oretty_bitmap_metrics(const void *data, size_t size, uint32_t index, float *ascent, float *descent);
extern "C" bool oretty_bitmap_load(const void *data, size_t size, uint32_t index, uint32_t glyph, float em, Bitmap *out);
extern "C" void oretty_bitmap_free(const Bitmap *bitmap);

static const int max_layers = 256;
// 文字の大きさの上限より十分大きい。壊れたフォントで、巨大な絵を作らない
static const int max_side = 2048;

struct Source {
    stbtt_fontinfo info;
    // どれも、大きさ1のとき
    float scale, ascent, descent;
    bool bitmap;
    float em; // 絵を持つときの em
};

static uint32_t layers_of(const ImFontConfig *src, int glyph, Layer *out) {
    return oretty_color_layers(src->FontData, (size_t)src->FontDataSize, src->FontNo, (uint32_t)glyph, out, max_layers);
}

static bool source_init(ImFontAtlas *, ImFontConfig *src) {
    const unsigned char *data = (const unsigned char *)src->FontData;
    float up, down;
    if (oretty_bitmap_metrics(data, (size_t)src->FontDataSize, src->FontNo, &up, &down)) {
        Source *s = IM_NEW(Source);
        s->bitmap = true;
        s->em = 1 / (up - down);
        s->ascent = up * s->em;
        s->descent = down * s->em;
        src->FontLoaderData = s;
        return true;
    }
    int offset = stbtt_GetFontOffsetForIndex(data, src->FontNo);
    if (offset < 0) return false;
    Source *s = IM_NEW(Source);
    if (!stbtt_InitFont(&s->info, data, offset)) {
        IM_DELETE(s);
        return false;
    }
    s->bitmap = false;
    s->scale = stbtt_ScaleForPixelHeight(&s->info, 1.0f);
    int ascent, descent, gap;
    stbtt_GetFontVMetrics(&s->info, &ascent, &descent, &gap);
    s->ascent = ascent * s->scale;
    s->descent = descent * s->scale;
    src->FontLoaderData = s;
    return true;
}

static void source_destroy(ImFontAtlas *, ImFontConfig *src) {
    IM_DELETE((Source *)src->FontLoaderData);
    src->FontLoaderData = nullptr;
}

// 色のない字は、このフォントにはないものとする
static int find_glyph(ImFontAtlas *, ImFontConfig *src, ImWchar c) {
    Source *s = (Source *)src->FontLoaderData;
    if (s->bitmap) return (int)oretty_bitmap_glyph(src->FontData, (size_t)src->FontDataSize, src->FontNo, c);
    Layer layers[max_layers];
    int glyph = stbtt_FindGlyphIndex(&s->info, (int)c);
    return glyph != 0 && layers_of(src, glyph, layers) > 0 ? glyph : 0;
}

static bool baked_init(ImFontAtlas *, ImFontConfig *src, ImFontBaked *baked, void *) {
    Source *s = (Source *)src->FontLoaderData;
    baked->Ascent = ImCeil(s->ascent * baked->Size);
    baked->Descent = ImFloor(s->descent * baked->Size);
    return true;
}

// 下の色 d の上に、濃さ a の色 c を重ねる。どちらも、濃さを掛けていない値
static void blend(unsigned char *d, uint32_t c, unsigned a) {
    if (a == 0) return;
    unsigned under = d[3] * (255 - a) / 255;
    unsigned sum = a + under;
    for (int i = 0; i < 3; i++) d[i] = (unsigned char)(((c >> (8 * i) & 0xFF) * a + d[i] * under) / sum);
    d[3] = (unsigned char)sum;
}

// (x, y) は基準線の左端からの画素数
static bool register_glyph(ImFontAtlas *atlas, ImFontConfig *src, ImFontBaked *baked, ImFontGlyph *out, const unsigned char *pixels, int x, int y, int w, int h, float density) {
    ImFontAtlasRectId id = ImFontAtlasPackAddRect(atlas, w, h);
    if (id == ImFontAtlasRectId_Invalid) return false;
    ImTextureRect *r = ImFontAtlasPackGetRect(atlas, id);
    float top = (float)IM_ROUND(baked->Ascent);
    out->X0 = x / density;
    out->Y0 = y / density + top;
    out->X1 = (x + w) / density;
    out->Y1 = (y + h) / density + top;
    out->Visible = true;
    out->Colored = true;
    out->PackId = id;
    ImFontAtlasBakedSetFontGlyphBitmap(atlas, baked, src, out, r, pixels, ImTextureFormat_RGBA32, w * 4);
    return true;
}

static bool load_bitmap(ImFontAtlas *atlas, ImFontConfig *src, ImFontBaked *baked, int glyph, ImFontGlyph *out, float *out_advance) {
    float em = ((Source *)src->FontLoaderData)->em * baked->Size;
    float density = src->RasterizerDensity * baked->RasterizerDensity;
    size_t size = (size_t)src->FontDataSize;
    float advance = oretty_bitmap_advance(src->FontData, size, src->FontNo, (uint32_t)glyph) * em;
    if (out_advance) {
        *out_advance = advance;
        return true;
    }
    out->AdvanceX = advance;
    Bitmap b;
    if (!oretty_bitmap_load(src->FontData, size, src->FontNo, (uint32_t)glyph, em * density, &b)) return false;
    bool ok = register_glyph(atlas, src, baked, out, b.pixels, b.x, b.y, (int)b.width, (int)b.height, density);
    oretty_bitmap_free(&b);
    return ok;
}

static bool load_glyph(ImFontAtlas *atlas, ImFontConfig *src, ImFontBaked *baked, void *, int glyph, ImFontGlyph *out, float *out_advance) {
    Source *s = (Source *)src->FontLoaderData;
    if (s->bitmap) return load_bitmap(atlas, src, baked, glyph, out, out_advance);
    float layout = s->scale * baked->Size;
    float density = src->RasterizerDensity * baked->RasterizerDensity;
    float scale = layout * density;
    int advance, bearing;
    stbtt_GetGlyphHMetrics(&s->info, glyph, &advance, &bearing);
    if (out_advance) {
        *out_advance = advance * layout;
        return true;
    }
    out->AdvanceX = advance * layout;

    Layer layers[max_layers];
    int count = (int)layers_of(src, glyph, layers);
    int x0 = max_side, y0 = max_side, x1 = -max_side, y1 = -max_side;
    for (int i = 0; i < count; i++) {
        int a, b, c, d;
        stbtt_GetGlyphBitmapBox(&s->info, (int)layers[i].glyph, scale, scale, &a, &b, &c, &d);
        if (a >= c || b >= d) continue;
        x0 = ImMin(x0, a), y0 = ImMin(y0, b), x1 = ImMax(x1, c), y1 = ImMax(y1, d);
    }
    if (x0 >= x1 || y0 >= y1) return true;
    if (x0 < -max_side || y0 < -max_side || x1 > max_side || y1 > max_side) return false;

    int w = x1 - x0, h = y1 - y0;
    ImVector<unsigned char> pixels, shape;
    pixels.resize(w * h * 4);
    memset(pixels.Data, 0, (size_t)pixels.Size);
    shape.resize(w * h);
    for (int i = 0; i < count; i++) {
        int a, b, c, d;
        stbtt_GetGlyphBitmapBox(&s->info, (int)layers[i].glyph, scale, scale, &a, &b, &c, &d);
        if (a >= c || b >= d) continue;
        int lw = c - a, lh = d - b;
        memset(shape.Data, 0, (size_t)shape.Size);
        stbtt_MakeGlyphBitmap(&s->info, shape.Data, lw, lh, lw, scale, scale, (int)layers[i].glyph);
        unsigned alpha = layers[i].color >> 24;
        for (int y = 0; y < lh; y++)
            for (int x = 0; x < lw; x++)
                blend(&pixels[((b - y0 + y) * w + a - x0 + x) * 4], layers[i].color, shape[y * lw + x] * alpha / 255);
    }

    return register_glyph(atlas, src, baked, out, pixels.Data, x0, y0, w, h, density);
}

const ImFontLoader *color_font_loader(void) {
    static ImFontLoader loader;
    loader.Name = "oretty_color";
    loader.FontSrcInit = source_init;
    loader.FontSrcDestroy = source_destroy;
    loader.FontSrcGetGlyphIndexFromCodepoint = find_glyph;
    loader.FontBakedInit = baked_init;
    loader.FontBakedLoadGlyph = load_glyph;
    return &loader;
}
