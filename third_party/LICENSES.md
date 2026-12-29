# oretty と、使っているソフトウェアのライセンス

oretty 自身は MIT ライセンス（`oretty.txt`）。

`zig build` が、このファイルと各ライセンス文を `zig-out/licenses/` に置く。oretty を人に配るときは、実行ファイルと一緒に渡すこと。

| 対象 | ライセンス | 文 |
|---|---|---|
| GLFW | Zlib | `glfw.md` |
| Dear ImGui | MIT | `imgui.txt` |
| Symbols Nerd Font Mono | MIT ほか | `nerd-fonts/SOURCES.md`、`nerd-fonts/LICENSE`、`nerd-fonts/licenses/` |
| Unicode の文字データ | Unicode License V3 | `unicode.txt` |
| 配色 | MIT、Apache 2.0 | `color-schemes/SOURCES.md`、`color-schemes/licenses/` |
| Zig の標準ライブラリとランタイム | MIT | `zig.txt` |
| LLVM の libc++、libc++abi、libunwind | Apache 2.0（LLVM の例外付き）ほか | `libcxx.txt`、`libcxxabi.txt`、`libunwind.txt` |
| MinGW-w64 のランタイム（Windows 版だけ） | ZPL 2.1 ほか | `mingw-w64.txt` |
| `conpty.dll`、`OpenConsole.exe`（Windows x64 版だけ） | MIT ほか | `conpty.txt`、`conpty-NOTICE.md` |
| Wayland のプロトコル（Linux 版だけ） | MIT | `wayland/` の各ファイルの先頭 |

Dear ImGui のソースには次のものも含まれる。どれも MIT で、許諾の文は `imgui.txt` と同じ。

- ProggyClean: Copyright (c) 2004, 2005 Tristan Grimmer
- ProggyForever: Copyright (c) 2026 Disco Hello, Copyright (c) 2019,2023 Tristan Grimmer
- OpenGL のヘッダー: Copyright 2013-2020 The Khronos Group Inc.
- stb_rect_pack、stb_textedit、stb_truetype: Copyright (c) 2017 Sean Barrett（パブリックドメインとしても使える）
