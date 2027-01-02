#include "imshim.h"
#include "color_font.h"
#include "imgui.h"
#include "imgui_internal.h" // DockBuilder は、まだここにしかない
#include <stdio.h>
#include "backends/imgui_impl_glfw.h"
#include "backends/imgui_impl_opengl3.h"
// 実体は imgui_impl_opengl3.cpp にある。im_init の後なら使える
#include "backends/imgui_impl_opengl3_loader.h"

extern "C" void (*glfwGetProcAddress(const char *name))(void);

static ImVector<ImFont *> fonts;
// 描く先。im_new_frame で一番奥に戻る
static ImDrawList *target;
static const ImGuiID dockspace = 1;

bool im_init(GLFWwindow *window) {
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGuiIO &io = ImGui::GetIO();
    // 既定では作業フォルダのファイルを読み書きする
    io.IniFilename = nullptr;
    io.LogFilename = nullptr;
    ImGui::GetPlatformIO().Platform_SetImeDataFn = nullptr;
    io.ConfigFlags |= ImGuiConfigFlags_DockingEnable;
    // 中身を引いて動かせると、文字を選べない
    io.ConfigWindowsMoveFromTitleBarOnly = true;
    ImGuiStyle &style = ImGui::GetStyle();
    style.WindowMenuButtonPosition = ImGuiDir_None;
    style.DockingNodeHasCloseButton = false;
    style.WindowBorderSize = 0;
    style.TabRounding = 0;
    style.TabBarOverlineSize = 2;
    // 選んでいないタブにも、閉じるボタンをいつも出す
    style.TabCloseButtonMinWidthSelected = style.TabCloseButtonMinWidthUnselected = -1;
    ImVec4 *c = style.Colors;
    c[ImGuiCol_WindowBg] = c[ImGuiCol_DockingEmptyBg] = ImVec4(0.094f, 0.094f, 0.094f, 1);
    c[ImGuiCol_TitleBg] = c[ImGuiCol_TitleBgActive] = ImVec4(0.14f, 0.14f, 0.14f, 1);
    c[ImGuiCol_FrameBg] = ImVec4(0.20f, 0.20f, 0.22f, 1);
    c[ImGuiCol_FrameBgHovered] = ImVec4(0.27f, 0.27f, 0.31f, 1);
    c[ImGuiCol_Separator] = ImVec4(0.33f, 0.33f, 0.33f, 1);
    // キーは oretty が受け取るので、コールバックは登録させない。マウスは im_mouse_ で渡す
    return ImGui_ImplGlfw_InitForOpenGL(window, false) && ImGui_ImplOpenGL3_Init("#version 330");
}

void im_shutdown(void) {
    ImGui_ImplOpenGL3_Shutdown();
    ImGui_ImplGlfw_Shutdown();
    ImGui::DestroyContext();
    fonts.clear();
}

void im_new_frame(void) {
    ImGui_ImplOpenGL3_NewFrame();
    ImGui_ImplGlfw_NewFrame();
    // Wayland では座標の単位が画素と違う。oretty はすべて画素で計算するので、そろえる
    ImGuiIO &io = ImGui::GetIO();
    io.DisplaySize.x *= io.DisplayFramebufferScale.x;
    io.DisplaySize.y *= io.DisplayFramebufferScale.y;
    io.DisplayFramebufferScale = ImVec2(1, 1);
    ImGui::NewFrame();
    target = ImGui::GetBackgroundDrawList();
}

void im_render(void) {
    ImGui::Render();
    ImGui_ImplOpenGL3_RenderDrawData(ImGui::GetDrawData());
}

void im_mouse_pos(GLFWwindow *window, double x, double y) { ImGui_ImplGlfw_CursorPosCallback(window, x, y); }
void im_mouse_enter(GLFWwindow *window, int entered) { ImGui_ImplGlfw_CursorEnterCallback(window, entered); }
void im_mouse_button(GLFWwindow *window, int button, int action, int mods) {
    ImGui_ImplGlfw_MouseButtonCallback(window, button, action, mods);
}
void im_mouse_wheel(GLFWwindow *window, double x, double y) { ImGui_ImplGlfw_ScrollCallback(window, x, y); }
void im_window_focus(GLFWwindow *window, int focused) { ImGui_ImplGlfw_WindowFocusCallback(window, focused); }
bool im_mouse_taken(void) { return GImGui->HoveredId != 0 || GImGui->MovingWindow != nullptr; }

static int font_add(const void *data, int size, uint32_t index, int into, const ImFontLoader *loader) {
    ImFontConfig config;
    config.FontLoader = loader;
    config.FontDataOwnedByAtlas = false;
    config.FontNo = index;
    config.MergeMode = into >= 0;
    config.DstFont = into >= 0 ? fonts[into] : nullptr;
    ImFont *font = ImGui::GetIO().Fonts->AddFontFromMemoryTTF(const_cast<void *>(data), size, 16.0f, &config);
    if (!font) return -1;
    if (into >= 0) return into;
    fonts.push_back(font);
    return fonts.Size - 1;
}

int im_font_add(const void *data, int size, uint32_t index, int into) { return font_add(data, size, index, into, nullptr); }
int im_font_add_color(const void *data, int size, uint32_t index) { return font_add(data, size, index, -1, color_font_loader()); }

void im_font_remove(int font) {
    if (ImGui::GetIO().FontDefault == fonts[font]) ImGui::GetIO().FontDefault = nullptr;
    ImGui::GetIO().Fonts->RemoveFont(fonts[font]);
    fonts[font] = nullptr;
}

bool im_font_has(int font, uint32_t c) { return fonts[font]->IsGlyphInFont(c); }
void im_font_ui(int font, float size) {
    ImGui::GetIO().FontDefault = fonts[font];
    // 途中で変えると警告が出るので、次の回から使わせる
    ImGui::GetStyle().FontSizeBase = size;
    ImGui::GetStyle()._NextFrameFontSizeBase = size;
}
float im_font_ascent(int font, float size) { return fonts[font]->GetFontBaked(size)->Ascent; }
float im_font_descent(int font, float size) { return fonts[font]->GetFontBaked(size)->Descent; }
float im_font_advance(int font, float size, uint32_t c) { return fonts[font]->GetFontBaked(size)->GetCharAdvance(c); }

struct TabName {
    char text[32];
    // ImGui は ### から後ろだけで番号を決める
    explicit TabName(int tab) { snprintf(text, sizeof text, "###tab%d", tab); }
};

static ImGuiWindow *tab_window(int tab) { return ImGui::FindWindowByName(TabName(tab).text); }

// 中央の枠は、空になっても場所を取り続ける。空く前に、ほかの枠へ役目を移す
static void move_central(ImGuiDockNode *from) {
    ImGuiDockNode *root = ImGui::DockNodeGetRootNode(from);
    if (!from->IsCentralNode() || from == root) return;
    for (ImGuiWindow *window : GImGui->Windows) {
        ImGuiDockNode *node = window->DockNode;
        if (!node || node == from || !node->IsLeafNode() || ImGui::DockNodeGetRootNode(node) != root) continue;
        from->SetLocalFlags(from->LocalFlags & ~ImGuiDockNodeFlags_CentralNode);
        node->SetLocalFlags(node->LocalFlags | ImGuiDockNodeFlags_CentralNode);
        root->CentralNode = node;
        return;
    }
}

void im_dock_begin(void) {
    // 中央のタブをほかの枠へ引いていくと、空のまま残る
    if (ImGuiDockNode *central = ImGui::DockBuilderGetCentralNode(dockspace); central && central->Windows.Size == 0) {
        move_central(central);
        if (!central->IsCentralNode()) ImGui::DockBuilderRemoveNode(central->ID);
    }
    // タブ名の帯は、いつも出す。隠していた頃の配置には、隠す印が残っている
    for (const ImGuiStoragePair &pair : GImGui->DockContext.Nodes.Data) {
        ImGuiDockNode *node = static_cast<ImGuiDockNode *>(pair.val_p);
        if (node && node->IsHiddenTabBar()) node->SetLocalFlags(node->LocalFlags & ~ImGuiDockNodeFlags_HiddenTabBar);
    }
    ImGui::DockSpaceOverViewport(dockspace, nullptr, ImGuiDockNodeFlags_None);
}

static ImGuiID any_dock(void) {
    ImGuiDockNode *central = ImGui::DockBuilderGetCentralNode(dockspace);
    return central ? central->ID : dockspace;
}

void im_tab_place(int tab, int target_tab, int split) {
    ImGuiWindow *beside = target_tab ? tab_window(target_tab) : nullptr;
    ImGuiID node = beside && beside->DockNode ? beside->DockNode->ID : any_dock();
    if (split >= 0 && ImGui::DockBuilderGetNode(node)) {
        node = ImGui::DockBuilderSplitNode(node, (ImGuiDir)split, 0.5f, nullptr, nullptr);
    }
    ImGui::DockBuilderDockWindow(TabName(tab).text, node);
}

void im_tab_focus(int tab) { ImGui::SetWindowFocus(TabName(tab).text); }

// 閉じるボタンの × を四角で囲む。ImGui は × しか描かないので、同じ所に重ねる。
// 位置は TabItemLabelAndCloseButton に、× の大きさは CloseButton に合わせる
static void draw_close_frame(const ImGuiWindow *window) {
    const ImGuiContext &g = *GImGui;
    const ImGuiDockNode *node = window->DockNode;
    if (!node || !node->HostWindow || !node->TabBar || !ImGui::TabBarFindTabByID(node->TabBar, window->TabId)) return;
    const ImRect &tab = window->DC.DockTabItemRect;
    if (tab.GetWidth() <= 1) return;
    const ImVec2 pad = node->TabBar->FramePadding;
    ImRect frame;
    frame.Min = ImVec2(ImMax(tab.Min.x, tab.Max.x - pad.x - g.FontSize), tab.Min.y + pad.y);
    frame.Max = ImVec2(frame.Min.x + g.FontSize, frame.Min.y + g.FontSize);
    // ボタンの範囲より小さくし、× のすぐ外を囲む
    const float cross = g.FontSize * 0.5f * 0.7071f - 1;
    frame.Expand(-ImFloor(ImMax(0.0f, g.FontSize * 0.5f - cross - 2)));
    ImRect shown = tab;
    shown.ClipWith(node->TabBar->BarRect);
    if (shown.GetWidth() <= 0 || shown.GetHeight() <= 0) return;
    ImDrawList *list = node->HostWindow->DrawList;
    list->PushClipRect(shown.Min, shown.Max, false);
    list->AddRect(frame.Min, frame.Max, window->DockStyle.Colors[ImGuiWindowDockStyleCol_Text]);
    list->PopClipRect();
}

void im_tab_begin(int tab, const char *name, const im_tab_look *look, im_tab *out) {
    // 引き出して枠の外で離したタブは、浮かせずに戻す
    ImGuiWindow *before = tab_window(tab);
    if (before && !before->DockNode && !ImGui::IsMouseDown(ImGuiMouseButton_Left)) {
        ImGui::DockBuilderDockWindow(TabName(tab).text, any_dock());
    }
    bool open = true;
    // Begin のときの色を ImGui が覚え、次の回にタブ名を描くときに使う
    int colors = 0;
    if (look) {
        const struct { ImGuiCol col; uint32_t color; } its[] = {
            {ImGuiCol_Text, look->text},
            {ImGuiCol_Tab, look->back}, {ImGuiCol_TabDimmed, look->back}, {ImGuiCol_TabHovered, look->front},
            {ImGuiCol_TabSelected, look->front}, {ImGuiCol_TabDimmedSelected, look->front},
            {ImGuiCol_TabSelectedOverline, look->line}, {ImGuiCol_TabDimmedSelectedOverline, look->back},
        };
        for (const auto &i : its) ImGui::PushStyleColor(i.col, i.color), colors++;
    }
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0, 0));
    bool visible = ImGui::Begin(name, &open, ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse | ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoNav);
    ImGui::PopStyleVar();
    ImGui::PopStyleColor(colors);
    ImGuiWindow *window = ImGui::GetCurrentWindow();
    const ImRect &rect = window->InnerRect;
    out->x = rect.Min.x;
    out->y = rect.Min.y;
    out->width = rect.GetWidth();
    out->height = rect.GetHeight();
    out->visible = visible && !window->Hidden;
    out->focused = ImGui::IsWindowFocused();
    out->close = !open;
    out->dock = window->DockId;
    out->order = window->DockOrder;
    draw_close_frame(window);
    target = window->DrawList;
}

void im_tab_end(void) {
    ImGui::End();
    target = ImGui::GetBackgroundDrawList();
}

bool im_label_begin(int tab, im_area *out) {
    const ImGuiWindow *window = tab_window(tab);
    const ImGuiDockNode *node = window ? window->DockNode : nullptr;
    if (!node || !node->HostWindow || !node->TabBar || !ImGui::TabBarFindTabByID(node->TabBar, window->TabId)) return false;
    const ImRect rect = window->DC.DockTabItemRect;
    // 多くて入りきらないタブは、帯の外へ送られている
    ImRect shown = rect;
    shown.ClipWith(node->TabBar->BarRect);
    if (shown.GetWidth() <= 0 || shown.GetHeight() <= 0) return false;
    target = node->HostWindow->DrawList;
    target->PushClipRect(shown.Min, shown.Max, false);
    const float pad = ImGui::GetStyle().FramePadding.x;
    *out = {rect.Min.x + pad, rect.Min.y, rect.GetWidth() - 2 * pad, rect.GetHeight()};
    return true;
}

void im_label_end(void) {
    target->PopClipRect();
    target = ImGui::GetBackgroundDrawList();
}

void im_canvas_begin(void) { target = ImGui::GetWindowDrawList(); }
void im_canvas_end(void) { target = ImGui::GetBackgroundDrawList(); }

void im_tab_remove(int tab) {
    if (ImGuiWindow *window = tab_window(tab)) {
        if (window->DockNode && window->DockNode->Windows.Size == 1) move_central(window->DockNode);
    }
    ImGui::ClearWindowSettings(TabName(tab).text);
}

const char *im_layout_save(size_t *size) { return ImGui::SaveIniSettingsToMemory(size); }
void im_layout_load(const char *text, size_t size) { ImGui::LoadIniSettingsFromMemory(text, size); }

bool im_panel_begin(const char *title, float width, float height, float y, im_area *out) {
    const ImVec2 screen = ImGui::GetIO().DisplaySize;
    // 開いたときと、文字の大きさを変えたときに合わせる
    static ImGuiStorage widths;
    float &last = *widths.GetFloatRef(ImHashStr(title));
    ImGui::SetNextWindowSize(ImVec2(ImMin(width, screen.x), ImMin(height, screen.y)), width == last ? ImGuiCond_Appearing : ImGuiCond_Always);
    last = width;
    ImGui::SetNextWindowPos(ImVec2(screen.x * 0.5f, screen.y * y), ImGuiCond_Appearing, ImVec2(0.5f, y));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 1);
    bool open = true;
    // 配置の保存には含めない。タブの枠にも入れない
    ImGui::Begin(title, &open, ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_NoDocking | ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoNav | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    ImGui::PopStyleVar();
    const ImVec2 pos = ImGui::GetWindowPos(), size = ImGui::GetWindowSize();
    *out = {pos.x, pos.y, size.x, size.y};
    return open;
}

void im_side_begin(const char *title, float width, im_area *out) {
    const float screen = ImGui::GetIO().DisplaySize.x;
    // 次のフレームから、タブの枠がこの分だけ左に縮む
    ImGui::BeginViewportSideBar(title, nullptr, ImGuiDir_Right, ImMin(width, screen * 0.6f), ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoNav | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    const ImVec2 pos = ImGui::GetWindowPos(), size = ImGui::GetWindowSize();
    *out = {pos.x, pos.y, size.x, size.y};
}

void im_panel_end(void) { ImGui::End(); }

void im_scroll_begin(float footer) { ImGui::BeginChild("items", ImVec2(0, -footer), 0, ImGuiWindowFlags_NoNav); }
void im_scroll_end(void) { ImGui::EndChild(); }
void im_heading(const char *text) { ImGui::SeparatorText(text); }

void im_row_begin(int id, bool selected, bool reveal) {
    ImGui::PushID(id);
    ImGuiWindow *window = ImGui::GetCurrentWindow();
    const float y = window->DC.CursorPos.y;
    const ImRect rect(window->WorkRect.Min.x, y, window->WorkRect.Max.x, y + ImGui::GetFrameHeight());
    if (selected) window->DrawList->AddRectFilled(rect.Min, rect.Max, IM_COL32(0x2F, 0x4F, 0x7F, 0x90));
    if (reveal) ImGui::ScrollToRect(window, rect);
    ImGui::AlignTextToFramePadding();
}

void im_row_end(void) { ImGui::PopID(); }
void im_column(float x) { ImGui::SameLine(x); }

void im_text(const char *text, size_t size, uint32_t color) {
    ImGui::PushStyleColor(ImGuiCol_Text, color);
    ImGui::TextUnformatted(text, text + size);
    ImGui::PopStyleColor();
}

bool im_button(const char *name) {
    const float width = ImGui::CalcTextSize(name).x + ImGui::GetStyle().FramePadding.x * 2;
    return ImGui::Button(name, ImVec2(ImMax(width, ImGui::GetFrameHeight()), 0));
}
bool im_check(bool on) { return ImGui::Checkbox("##check", &on); }
bool im_choice(const char *name, bool on) { return ImGui::RadioButton(name, on); }

bool im_field(const char *text, size_t size, uint32_t color, float width, bool plain, im_area *out) {
    const ImVec2 pos = ImGui::GetCursorScreenPos();
    const ImVec2 end(pos.x + width, pos.y + ImGui::GetFrameHeight());
    const bool pressed = ImGui::InvisibleButton("##field", ImVec2(width, end.y - pos.y));
    const bool visible = ImGui::IsItemVisible();
    *out = {pos.x, pos.y, visible ? width : 0, end.y - pos.y};
    if (!visible) return pressed;
    ImDrawList *list = ImGui::GetWindowDrawList();
    if (!plain || ImGui::IsItemHovered()) list->AddRectFilled(pos, end, ImGui::GetColorU32(ImGui::IsItemHovered() ? ImGuiCol_FrameBgHovered : ImGuiCol_FrameBg));
    const ImVec2 pad = ImGui::GetStyle().FramePadding;
    list->PushClipRect(pos, ImVec2(end.x - pad.x, end.y), true);
    list->AddText(ImVec2(pos.x + pad.x, pos.y + pad.y), color, text, text + size);
    list->PopClipRect();
    return pressed;
}

void im_swatch(uint32_t color, float width) {
    const ImVec2 pos = ImGui::GetCursorScreenPos();
    const ImVec2 end(pos.x + width, pos.y + ImGui::GetFrameHeight());
    ImGui::Dummy(ImVec2(width, end.y - pos.y));
    ImDrawList *list = ImGui::GetWindowDrawList();
    list->AddRectFilled(pos, end, color);
    // 背景に近い色でも見えるように囲む
    list->AddRect(pos, end, ImGui::GetColorU32(ImGuiCol_Border));
}

void im_hand(void) { ImGui::SetMouseCursor(ImGuiMouseCursor_Hand); }
void im_draw_front(void) { target = ImGui::GetForegroundDrawList(); }

void im_rect(float x0, float y0, float x1, float y1, uint32_t color) {
    target->AddRectFilled(ImVec2(x0, y0), ImVec2(x1, y1), color);
}

uint32_t im_texture_create(int width, int height, const void *pixels) {
    const GLenum no_error = 0;
    // 前の処理が残した誤りを捨てる
    for (int i = 0; i < 16 && glGetError() != no_error; i++) {}
    GLint last = 0;
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &last);
    GLuint texture = 0;
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    bool ok = glGetError() == no_error;
    // 大きく縮めても粗くならないように、縮めた画像も用意する。OpenGL 3.0 からある
    typedef void(APIENTRY * GenerateMipmap)(GLenum);
    if (GenerateMipmap generate = (GenerateMipmap)glfwGetProcAddress("glGenerateMipmap"); ok && generate) {
        generate(GL_TEXTURE_2D);
        const GLint linear_mipmap_linear = 0x2703;
        if (glGetError() == no_error) glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, linear_mipmap_linear);
    }
    glBindTexture(GL_TEXTURE_2D, last);
    if (ok) return texture;
    glDeleteTextures(1, &texture);
    return 0;
}

void im_texture_destroy(uint32_t texture) { glDeleteTextures(1, &texture); }

void im_image(uint32_t texture, float x0, float y0, float x1, float y1, float u0, float v0, float u1, float v1) {
    target->AddImage((ImTextureID)texture, ImVec2(x0, y0), ImVec2(x1, y1), ImVec2(u0, v0), ImVec2(u1, v1));
}

void im_glyph_box(int font, float size, uint32_t c, float *x0, float *y0, float *x1, float *y1) {
    const ImFontGlyph *g = fonts[font]->GetFontBaked(size)->FindGlyph((ImWchar)c);
    *x0 = g->X0, *y0 = g->Y0, *x1 = g->X1, *y1 = g->Y1;
}

void im_glyph(int font, float size, float x, float y, uint32_t color, uint32_t c) {
    fonts[font]->RenderChar(target, size, ImVec2(x, y), color, c);
}

void im_glyph_slanted(int font, float size, float x, float y, uint32_t color, uint32_t c, float slant, float pivot) {
    const int before = target->VtxBuffer.Size;
    im_glyph(font, size, x, y, color, c);
    // 1文字は四角1つ。見えない文字なら、頂点は増えない
    for (int i = before; i < target->VtxBuffer.Size; i++) {
        ImVec2 &pos = target->VtxBuffer[i].pos;
        pos.x += (pivot - pos.y) * slant;
    }
}
