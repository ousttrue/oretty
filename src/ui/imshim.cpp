#include "imshim.h"
#include "imgui.h"
#include "backends/imgui_impl_glfw.h"
#include "backends/imgui_impl_opengl3.h"
// 実体は imgui_impl_opengl3.cpp にある。im_init の後なら使える
#include "backends/imgui_impl_opengl3_loader.h"

extern "C" void (*glfwGetProcAddress(const char *name))(void);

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

void im_font_remove(int font) {
    ImGui::GetIO().Fonts->RemoveFont(fonts[font]);
    fonts[font] = nullptr;
}

bool im_font_has(int font, uint32_t c) { return fonts[font]->IsGlyphInFont(c); }
float im_font_ascent(int font, float size) { return fonts[font]->GetFontBaked(size)->Ascent; }
float im_font_descent(int font, float size) { return fonts[font]->GetFontBaked(size)->Descent; }
float im_font_advance(int font, float size, uint32_t c) { return fonts[font]->GetFontBaked(size)->GetCharAdvance(c); }

void im_rect(float x0, float y0, float x1, float y1, uint32_t color) {
    ImGui::GetBackgroundDrawList()->AddRectFilled(ImVec2(x0, y0), ImVec2(x1, y1), color);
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
    ImGui::GetBackgroundDrawList()->AddImage((ImTextureID)texture, ImVec2(x0, y0), ImVec2(x1, y1), ImVec2(u0, v0), ImVec2(u1, v1));
}

void im_glyph(int font, float size, float x, float y, uint32_t color, uint32_t c) {
    fonts[font]->RenderChar(ImGui::GetBackgroundDrawList(), size, ImVec2(x, y), color, c);
}
