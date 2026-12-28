#include "imshim.h"
#include "imgui.h"
#include "backends/imgui_impl_glfw.h"
#include "backends/imgui_impl_opengl3.h"

static ImVector<ImFont *> fonts;

bool im_init(GLFWwindow *window) {
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGuiIO &io = ImGui::GetIO();
    // 既定では作業フォルダのファイルを読み書きする
    io.IniFilename = nullptr;
    io.LogFilename = nullptr;
    ImGui::GetPlatformIO().Platform_SetImeDataFn = nullptr;
    // キーは oretty が受け取るので、コールバックは登録させない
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
    ImGui::NewFrame();
}

void im_render(void) {
    ImGui::Render();
    ImGui_ImplOpenGL3_RenderDrawData(ImGui::GetDrawData());
}

int im_font_add(const void *data, int size, uint32_t index) {
    ImFontConfig config;
    config.FontDataOwnedByAtlas = false;
    config.FontNo = index;
    ImFont *font = ImGui::GetIO().Fonts->AddFontFromMemoryTTF(const_cast<void *>(data), size, 16.0f, &config);
    if (!font) return -1;
    fonts.push_back(font);
    return fonts.Size - 1;
}

bool im_font_has(int font, uint32_t c) { return fonts[font]->IsGlyphInFont(c); }
float im_font_ascent(int font, float size) { return fonts[font]->GetFontBaked(size)->Ascent; }
float im_font_descent(int font, float size) { return fonts[font]->GetFontBaked(size)->Descent; }
float im_font_advance(int font, float size, uint32_t c) { return fonts[font]->GetFontBaked(size)->GetCharAdvance(c); }

void im_rect(float x0, float y0, float x1, float y1, uint32_t color) {
    ImGui::GetBackgroundDrawList()->AddRectFilled(ImVec2(x0, y0), ImVec2(x1, y1), color);
}

void im_glyph(int font, float size, float x, float y, uint32_t color, uint32_t c) {
    fonts[font]->RenderChar(ImGui::GetBackgroundDrawList(), size, ImVec2(x, y), color, c);
}
