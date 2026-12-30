// Dear ImGui のうち、使うものだけを C の形で並べる。対応する宣言は imshim.zig
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct GLFWwindow;

bool im_init(struct GLFWwindow *window);
void im_shutdown(void);
void im_new_frame(void);
void im_render(void);

// マウスの操作を ImGui にも伝える。ImGui がタブや境目の操作に使う
void im_mouse_pos(struct GLFWwindow *window, double x, double y);
void im_mouse_enter(struct GLFWwindow *window, int entered);
void im_mouse_button(struct GLFWwindow *window, int button, int action, int mods);
void im_mouse_wheel(struct GLFWwindow *window, double x, double y);
void im_window_focus(struct GLFWwindow *window, int focused);
// タブや境目の上にあるか、それを動かしている最中
bool im_mouse_taken(void);

// data は im_font_remove まで残すこと。失敗したら -1
// into が 0 以上なら、そのフォントにない字形を補う
int im_font_add(const void *data, int size, uint32_t index, int into);
// 同じデータから、色付きの字形だけを使う
int im_font_add_color(const void *data, int size, uint32_t index);
// im_new_frame から im_render の間に呼ばないこと。番号は使い回さない
void im_font_remove(int font);
bool im_font_has(int font, uint32_t c);
// タブ名に使う
void im_font_ui(int font, float size);
float im_font_ascent(int font, float size);
float im_font_descent(int font, float size);
float im_font_advance(int font, float size, uint32_t c);

typedef struct {
    float x, y, width, height;
} im_area;

// ---- タブ ----
// タブは1以上の番号で指す。name は画面に出す名前に「###tab<番号>」を付けたもの

typedef struct {
    float x, y, width, height; // 中身を描く範囲
    bool visible;              // 枠の中で一番手前にある
    bool focused;
    bool close;                // 閉じるボタンが押された
    uint32_t dock;             // 枠の番号
    int order;                 // 枠の中での並び順
} im_tab;

// im_new_frame の直後に呼ぶ
void im_dock_begin(void);
// target と同じ枠（split が -1）か、その左右上下（0, 1, 2, 3）に置く。target が 0 なら、どこでもよい
void im_tab_place(int tab, int target, int split);
void im_tab_focus(int tab);
// タブ名の色。front は枠の中で手前にあるときの背景、line はその上の線
typedef struct {
    uint32_t text, back, front, line;
} im_tab_look;

// im_tab_end までの間、下の描画はこのタブの中に出る。look が NULL なら、いつもの色
void im_tab_begin(int tab, const char *name, const im_tab_look *look, im_tab *out);
void im_tab_end(void);
// im_label_end までの間、下の描画はタブ名の所に出る。out は文字を置ける範囲。見えていなければ false で、im_label_end は呼ばない
bool im_label_begin(int tab, im_area *out);
void im_label_end(void);
// im_canvas_end までの間、下の描画は、いま並べている部品の上に出る
void im_canvas_begin(void);
void im_canvas_end(void);
// タブを閉じるときに呼ぶ。空いた枠は隣が埋める。im_new_frame から im_render の間に呼ばないこと
void im_tab_remove(int tab);
// 配置。結果は次に呼ぶまで有効
const char *im_layout_save(size_t *size);
// 最初の im_new_frame より前に呼ぶ
void im_layout_load(const char *text, size_t size);

// ---- 設定画面 ----
// 文字の入力は oretty が受けるので、ImGui の入力欄は使わない


// 手前に浮くウィンドウ。閉じるボタンが押されたら false。どちらでも im_panel_end を呼ぶ
// y は出す高さ。0 なら一番上、0.5 なら中央
bool im_panel_begin(const char *title, float width, float height, float y, im_area *out);
// 右端に、タブの枠を縮めて置く。im_panel_end で終える
void im_side_begin(const char *title, float width, im_area *out);
void im_panel_end(void);
// 下に footer の高さを残して、中だけを送れるようにする
void im_scroll_begin(float footer);
void im_scroll_end(void);
void im_heading(const char *text);
// 1行の始まり。選んでいれば色を付け、reveal なら見える所まで送る
void im_row_begin(int id, bool selected, bool reveal);
void im_row_end(void);
// 同じ行の、左端から x の位置へ
void im_column(float x);
// 終端はいらない。ImGui の書式や ## としては読まない
void im_text(const char *text, size_t size, uint32_t color);
// 次の3つは、押されたら true
bool im_button(const char *name);
bool im_check(bool on);
bool im_choice(const char *name, bool on);
// 文字の欄。見えていなければ out の幅が 0
// plain なら、マウスを重ねるまで背景を塗らない
// 色の見本
void im_swatch(uint32_t color, float width);
bool im_field(const char *text, size_t size, uint32_t color, float width, bool plain, im_area *out);

// 次の回まで、マウスの形を手にする
void im_hand(void);
// 描く先を、すべてのタブより手前にする
void im_draw_front(void);
// 色は 0xAABBGGRR
void im_rect(float x0, float y0, float x1, float y1, uint32_t color);
// RGBA。失敗したら 0
uint32_t im_texture_create(int width, int height, const void *pixels);
void im_texture_destroy(uint32_t texture);
void im_image(uint32_t texture, float x0, float y0, float x1, float y1, float u0, float v0, float u1, float v1);
// 字形のある範囲。im_glyph に渡す (x, y) からの画素数
void im_glyph_box(int font, float size, uint32_t c, float *x0, float *y0, float *x1, float *y1);
void im_glyph(int font, float size, float x, float y, uint32_t color, uint32_t c);
// 斜めに傾ける。高さ pivot の所は動かさず、1画素上がるごとに slant 画素だけ右へずらす
void im_glyph_slanted(int font, float size, float x, float y, uint32_t color, uint32_t c, float slant, float pivot);

#ifdef __cplusplus
}
#endif
