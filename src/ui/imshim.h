// Dear ImGui のうち、使うものだけを C の形で並べる。対応する宣言は imshim.zig
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct GLFWwindow;

bool im_init(struct GLFWwindow *window);
void im_shutdown(void);
void im_new_frame(void);
void im_render(void);

// data は im_shutdown まで残すこと。失敗したら -1
int im_font_add(const void *data, int size, uint32_t index);
// im_new_frame から im_render の間に呼ばないこと。番号は使い回さない
void im_font_remove(int font);
bool im_font_has(int font, uint32_t c);
float im_font_ascent(int font, float size);
float im_font_descent(int font, float size);
float im_font_advance(int font, float size, uint32_t c);

// 色は 0xAABBGGRR
void im_rect(float x0, float y0, float x1, float y1, uint32_t color);
// RGBA。失敗したら 0
uint32_t im_texture_create(int width, int height, const void *pixels);
void im_texture_destroy(uint32_t texture);
void im_image(uint32_t texture, float x0, float y0, float x1, float y1, float u0, float v0, float u1, float v1);
void im_glyph(int font, float size, float x, float y, uint32_t color, uint32_t c);

#ifdef __cplusplus
}
#endif
