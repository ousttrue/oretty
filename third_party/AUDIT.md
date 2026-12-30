# 外部依存の監査記録

監査日: 2026-12-28。実施: Claude Code。規則は `CLAUDE.md` の4章。
`third_party/glfw`（55件）と `third_party/imgui`（16件）は、監査したコミットのファイルをそのまま入れたもの。
全件の git blob ハッシュが一致することを確かめた。GLFW は Windows 用、Wayland 用、共通のファイルだけを入れた。
Wayland 用の22件は 2026-12-29 に、同じコミットから足した。`src/ui/wayland/` のヘッダーは、`deps/wayland/` の XML から wayland-scanner 1.22.0 で作った。

| 対象 | 判定 |
|---|---|
| GLFW 3.5.1 | **採用可**（条件あり） |
| Dear ImGui v1.93.1-docking | **採用可**（条件あり） |
| Symbols Nerd Font Mono 3.5.1 | **採用可**（ライセンス表記が条件） |
| libvterm（neovim fork） | **そのままでは採用不可**。端末の出力だけでメモリを壊せる |

4件とも、悪意のあるコード、難読化、外部通信、AI への指示文は見つからなかった。

## 調べ方と範囲

1. 出所: タグとコミットの一致、配布物のハッシュ、運用状況、公開された脆弱性情報
2. 機械検査（全ファイル）: 不可視文字、双方向制御文字、UTF-8 として不正なバイト、似た文字、長すぎる行、バイナリ、AI 向けの指示文
3. 危険な API の検索: 通信、プロセス起動、動的読み込み、ファイル、環境変数、フック
4. 通読: 下の表。libvterm は主担当が、GLFW と ImGui は7つの補助エージェントが分担した。
   条件に関わる指摘のうち「確認済み」と書いたものは、主担当が原文でも確かめた

| 対象 | 通読した | 通読していない |
|---|---|---|
| GLFW | `src/` の共通、Win32、WGL、EGL、OSMesa、Wayland、POSIX、Linux ジョイスティック、CMake | X11、Cocoa、`include/`、examples、tests、docs。`mappings.h`、`xkb_unicode.c` の表、`deps/wayland/*.xml` は機械検査と抜き取りだけ |
| ImGui | `imgui.cpp` `imgui_draw.cpp` `imgui_widgets.cpp` `imgui_tables.cpp`、ヘッダ、`imstb_*`、`imgui_impl_glfw` `imgui_impl_opengl3` とローダー | `imgui_demo.cpp`、ほかのバックエンド、examples、misc |
| libvterm | `src/` の C 全部 | `include/`、文字表、`bin/`、`t/`、Perl と Makefile |

**通読していないものは `third_party/` に入れない**。例外は GLFW の `include/` と `deps/wayland/`、上の表に挙げた文字表。
静的に読んだ結果であり、欠陥がないことの保証ではない。実行して試したのは libvterm だけ。

## GLFW 3.5.1

- コミット `d9d6f0f1f967807ffade6598ea9a631ebaf37a56`（署名なし）。2013年から続き、活動中。Zlib ライセンス。
- 公式 `glfw-3.5.1.zip` の SHA-256 は `ea79bc5f…a611a0` で、API の値と一致。共通する158ファイルは git と同一。
- `GLFW_PLATFORM_WAYLAND` を指定すれば X11 には落ちない。text-input プロトコルは使っていない（D7 の前提どおり）。

| 重さ | 場所 | 内容 | 対策 |
|---|---|---|---|
| 中〜高 | `win32_joystick.c:463` `linux_joystick.c` | ジョイスティック名が ASCII でないと、33バイトの配列からあふれる（Win32 側は確認済み） | ジョイスティックとゲームパッドの API を呼ばない。初めて呼ぶまで動かない |
| 中 | `init.c:202` | `file://host` のように `/` のない URI をドロップされると、文字列の外を読む。Wayland だけ（確認済み） | ドロップを受けない。ソースは変えず、`build.zig` で `wl_window.c` からの呼び出しを、何もしない関数に替えた |
| 中 | `win32_module.c:37` | DLL を名前だけで読む。作業フォルダの DLL を拾いうる（呼び出しは確認済み） | 起動直後に `SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)` |
| 低 | `init.c:214` | `%0A` などが制御文字に戻る | ドロップしたパスと貼り付けた文字は、送る前に検査する |
| 低 | `wl_window.c` | クリップボードの相手が応答しないと固まる。書き込み中に相手が閉じると SIGPIPE で落ちうる | SIGPIPE を無視する |

## Dear ImGui v1.93.1-docking

- コミット `144727fad6ded3055d388dadc4072c9c25ee1891`（署名なし）。2014年から続き、活動中。MIT ライセンス。
- `imstb_truetype.h` は 1.27 と名乗るが、複合字形の処理を含め、違いは表記とコメントだけで本家 1.28 と同じ（突き合わせ済み）。
- 内蔵フォントのデータは2件とも通常の TrueType だった。
- examples にはビルド済みの `glfw3.lib` があるので入れない。

| 重さ | 場所 | 内容 | 対策 |
|---|---|---|---|
| 高 | `imstb_truetype.h` | フォントの範囲検査をしないと明記されている。壊れたフォントで範囲外を読む | OS に導入済みのフォントだけを読む。端末の出力で指定させない |
| 中 | `imgui.cpp:22240` `:22257` | リンクを開くとプロセスを起動する（確認済み） | `IMGUI_DISABLE_DEFAULT_SHELL_FUNCTIONS`。定義すれば完全に消える |
| 中 | `imgui.cpp:1763` | 作業フォルダの `imgui.ini` を読み書きする。壊れた ini で停止や不正アクセスがありうる | `io.IniFilename = NULL`。配置（P4）は設定フォルダの絶対パスで扱う |
| 中 | 全体 | 大きさの検査を assert に頼っている | 配布は **`ReleaseSafe`**。`ReleaseFast` と `ReleaseSmall` では assert が消える（Zig 0.17.1 で確認） |
| 中 | `imgui_widgets.cpp` | `Text()` などは書式文字列を取る。`##` 以降は表示されない | 外から来た文字は `TextUnformatted`。タブ名は制御文字と `##` を除き、`###tab<番号>` を付ける |
| 低 | `imgui.cpp:2798` | 終端を渡さないと、壊れた UTF-8 で NUL を越えて読みうる | 文字列は必ず終端を渡す |

ImGui の設定で定義するもの（`src/ui/imconfig_oretty.h`）:
`IMGUI_USE_WCHAR32` `IMGUI_DISABLE_DEFAULT_SHELL_FUNCTIONS` `IMGUI_DISABLE_WIN32_DEFAULT_IME_FUNCTIONS`
`IMGUI_DISABLE_OBSOLETE_FUNCTIONS` `IMGUI_DISABLE_DEMO_WINDOWS`。
実行時は `io.LogFilename = NULL` とし、`NavEnableGamepad` は立てない（立てなければ GLFW のジョイスティック処理を呼ばない。確認済み）。

## Symbols Nerd Font Mono 3.5.1

- `NerdFontsSymbolsOnly.zip` の SHA-256 は `fdca3682534f6f65e1ccb2345b0362ccf67d9b8eca7c8025330946e93e2473bc`。API と `SHA-256.txt` の両方に一致。
- `SymbolsNerdFontMono-Regular.ttf` は 2,610,012 バイト、SHA-256 は `fe471e538392f51910faab985fa8e192a39dd3426125edd15b71b3680df0e749`。
- 全表のチェックサムが一致。隠れたデータなし。字形 10,627 個に範囲の異常なし。`fpgm` と `prep` の表はない。
- 文字は 10,624 個で、私用領域以外は U+23FB–23FE、2630、2665、26A1、276C–2771、2B58。
- 同梱の `LICENSE` は Nerd Fonts 自体の MIT だけ。元のアイコン集は CC BY 4.0（Codicons、Font Awesome）、
  OFL 1.1（Pomicons、Weather Icons）、Apache 2.0（Material Design）、MIT、Unlicense。
  **配布するなら、出典の一覧と各ライセンス文を添える**。README の表が元になる。
- `third_party/nerd-fonts/` には Mono 版のフォントと、同じタグの `src/glyphs/` にあるライセンス文を入れた。
  ライセンス文は git blob ハッシュが一致し、不審な文字や指示文はない。そこにない6件は各出典から取り、全文を読んだ（2026-12-29）。
  分岐前の Devicons だけは、出典にライセンス文がない（`SOURCES.md`）。

## libvterm（neovim fork）

- コミット `934bc2fbf21800ac3458a499df8820ca5fb45fd3`（署名は有効）。MIT ライセンス。
- **リポジトリは凍結済み**（最終更新 2026-06-19）。README に「Neovim では使っていない。本体に取り込んだ」とある。
- Neovim の開発版（2026-12-28 時点の master）は本体の libvterm もやめ、libghostty-vt 1.1.0 に移っている。
- 原作 0.3.3 とは、`parser.c` `encoding.c` `vterm.c` `pen.c` `unicode.c` が同一。欠陥は原作から引き継いだもの。

確保領域の前後に番兵を置いた試験プログラムで、次の8件を再現した（Windows、Zig 0.17.1）。
1〜7 は Vim が同梱の libvterm で直して公開しているが、この版には入っていない。

| | 種類 | Vim の修正 |
|---|---|---|
| 1 | 引数の多すぎる CSI で、配列の外に書く | 9.2.0279 |
| 2 | 文字を出す前の REP で、止まらなくなる | 9.2.0989 |
| 3 | C1 の文字で、幅が負になる | 番号は未確認（今のソースでは直っている） |
| 4 | 途中で切れた UTF-8 で、確保領域の外に書く | 8.0.1467 |
| 5 | スクロール範囲を残して縮めると、異常終了する | 9.2.0990 |
| 6 | 縮めた後にカーソルを復元すると、画面の外に出る | 9.2.1393 |
| 7 | 途中で切れた文字列の長さが、桁あふれする | 9.2.1541 |
| 8 | `resize` の通知先を登録せずに広げると、確保領域の外に書く | なし（使う側で避けられる） |

古くからある欠陥が、短時間の通読でこれだけ見つかった。ほかにも残っていると考えるべきである。

**決定（2026-12-28）**: 採用せず、VT コアは Zig で自作する。

## ConPTY パッケージ 1.25.261221001

`Microsoft.Windows.Console.ConPTY`。中身は `conpty.dll`、`OpenConsole.exe`（各 CPU 用）、ヘッダ、MSBuild 用の設定。MIT。
**判定（2026-12-28）: 監査では採用を妨げる問題なし。2026-12-28 に利用者が採用を承認した。**

- 入手元: GitHub の microsoft/terminal、`v1.25.3551.0`（2026-12-22 公開）。NuGet にはまだない。
  パッケージの SHA-256 `96fed34f…77dcff237` は、GitHub の公表値と一致。
  直前の 1.25.261218001 は、AVX 命令の不具合で Microsoft Store から取り下げられたので避ける。
- 署名: x64 と arm64 の DLL と EXE を `signtool verify /pa`、パッケージを `dotnet nuget verify` で確かめ、どれも Microsoft Corporation の有効な署名。
- 実績: NuGet の所有者は Microsoft.Terminal（確認済みの印あり）、累計約58万回。Windows Terminal と同じソース。公開されたセキュリティ勧告は0件。

| ファイル（x64） | SHA-256 |
|---|---|
| `runtimes/win-x64/native/conpty.dll` | `e8df1f6736d612ce87e98f297df525886cd2e084c63957fef9788c514e3b4eed` |
| `build/native/runtimes/x64/OpenConsole.exe` | `2e5cc8d417a065b55815b5ad8e9ade134a7fe6f964025f4ca7a81f32fd67d952` |

調べたこと（ソースは同じタグの `b0ed9a1e`）:

- `src/winconpty/winconpty.cpp`（`conpty.dll` の本体、632行）は通読した。パイプを作り、同じフォルダの `OpenConsole.exe` を絶対パスで起動するだけ。
  見つからなければ `<CPU 名>\OpenConsole.exe`、それもなければ OS の `conhost.exe` に黙って切り替わる。
- 両方の EXE と DLL の取り込み関数を一覧した。通信の API はない。`OpenConsole.exe` は窓、描画、レジストリ、クリップボードの API を使うが、コンソール本体として説明がつく。
- ソース全体（文字ファイル 2,567 件）を検索し、AI への指示文はない。見えない文字は絵文字をつなぐものだけ。

確かめられていないこと:

- **配布された実行ファイルが、公開ソースから作られたものか**。手元で同じものを作って比べることはしていない。Microsoft の署名を信用する。
- `OpenConsole.exe` のソース（`host` `server` `terminal` など）は、入出力の経路だけを読み、全部は通読していない。
- 起動などの記録を ETW（Windows の記録の仕組み）へ出す。診断用のものがあり、送信するかどうかは Windows の診断データの設定による。

画像の通り道（2026-12-29 に実機で確認）:

- アプリ → 端末: 受け取った列をそのまま転送する。画像データは通る。
- 端末 → アプリ: アプリが VT 入力を有効にしていて、応答が1回の読み取りに収まれば届く。それ以外では欠ける。
  監査の時点では「捨てられる」と読んだが誤り。APC の後の `ESC \` を処理するときに、列全体が転送される。
  制限をなくす #20953 は 2026-11-30 に main に入ったが、`v1.25.3551.0` にも `v1.26.3552.0`（preview）にも入っていない。
- 画像の後も、PowerShell のプロンプトはずれない。

`third_party/conpty/` に入れたもの: 上の表の2ファイルと、ソースの `LICENSE`、`NOTICE.md`。x64 だけ。

## Unicode の公開データ 16.0.0（文字幅）

監査日: 2026-12-29。判定: **採用**。

- 入手元: `https://www.unicode.org/Public/16.0.0/ucd/`。Unicode コンソーシアムが公開する、文字の性質の正式な一覧。
  同じ場所の `UCD.zip` に入っているものと、2ファイルとも同一。公式のハッシュは見当たらないので、照合は HTTPS と zip だけ。
- 最新は 18.0.0。同梱の ConPTY の表が 16.0.0 から作られているので、そろえた。
- ライセンスは Unicode License V3（`https://www.unicode.org/license.txt`）。使用、改変、再配布ができ、著作権と許諾の文を添える。
- 中身は文字データで、実行されるコードはない。データの行がすべて `範囲 ; 値 # 注釈` の形であること、見えない文字や双方向制御文字がないこと
  （タブはある）を機械で確かめ、見出しの説明文を読んだ。AI への指示文はない。

| ファイル | SHA-256 |
|---|---|
| `EastAsianWidth.txt` | `43adc76c0686a42cb370764eb8cfe2b2a45b10b855e5572a2db4a0eecce15d5b` |
| `DerivedGeneralCategory.txt` | `7676ab755a41ef82108460238569e60ad65c191ddafe61b36c6765ec1353f293` |
| `LICENSE` | `e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96` |

読むのは `tools/width_table.zig` だけで、`zig build width-table` のときに動く。形の違う行や知らない値があれば止まる。

作った表は、同梱の ConPTY と実機で比べた。214,919 文字（第0〜3面のほぼ全部と、ほかの面の抜き取り）の幅と、
文字を混ぜた 4,000 行のカーソル位置が、曖昧幅を1にしても2にしてもすべて一致した。

## 絵文字の一覧（Unicode の `emoji-test.txt`）

監査日: 2026-12-30。判定: **採用**。

- 入手元: `https://unicode.org/Public/emoji/latest/emoji-test.txt`（18.0、2026-04-30 作成）。`https://unicode.org/Public/18.0.0/emoji/emoji-test.txt` と同一。公式のハッシュは見当たらない。
- ライセンスは Unicode License V3。文は `unicode/LICENSE` と同じ。
- データの行がすべて `番号 ; 種類 # 絵文字 E版 名前` の形で、番号が絵文字と一致することを機械で確かめた。
  見えない文字は、絵文字をつなぐ U+200D、旗を表すタグ文字、タブだけ。見出しの説明文を読んだ。AI への指示文はない。
- 使うのは、`fully-qualified` のうち1文字の 1,400 個（後ろに U+FE0F が付くものを含む）。
- SHA-256: `8f3735cda1f92a779d78af67cf86066bb1f07143dc22f2ac29394d9bc57ab21a`

## 絵文字の読み（`SKK-JISYO.emoji`）

監査日: 2026-12-30。判定: **採用**。

- 入手元: `skk-dev/dict` の `8b35d07a7d2044d48b063d2774d9f9d00bb7cb48`（2020-03-24。このファイルの最後の変更）。SKK の辞書を集めた公式のリポジトリで、2017年から続き、スター約200。git blob ハッシュが一致した。
- Unicode の CLDR 36.1 の注釈（英語と日本語）から、同じリポジトリの `emoji.el` で作ったもの。`emoji.el` は通読した。実行も同梱もしていない。
- ライセンス: ファイルの先頭と `unicode-license.txt` に、Unicode のデータファイルの許諾文がある。使用、改変、再配布ができ、著作権と許諾の文を添える。
  - 漢字の語の読みは、`SKK-JISYO.L`（GPL）と突き合わせて付けたと `emoji.el` に書いてある。配布元は、読みを含むファイル全体を Unicode のライセンスで出しているので、それに従う。
- 中身: 見出し 4,566 件、絵文字 1,492 種。全行が `見出し /絵文字;U+番号/…/` の形で、番号が絵文字と一致し、見出しの重複がないことを機械で確かめた。見えない文字は、絵文字をつなぐ U+200D と、ライセンス文の先頭の U+FEFF だけ。
- CLDR 36、36.1、37 と比べた。絵文字はすべて CLDR にある。見出しは、英字の7件（`crepe` など、つづりを ASCII にしたもの）と、読みの約1,300件だけが CLDR にない。英字の7件と、読みのすべてに目を通し、普通の単語だった。見出しは1語16文字までで、AI への指示文はない。

| ファイル | SHA-256 |
|---|---|
| `SKK-JISYO.emoji` | `5075de6beade66f02ab8c4ebd32511e5811c1c7f11557b22269a3d65cf335877` |
| `LICENSE`（元の名前は `unicode-license.txt`） | `80b381b2f157c31e7f3222bdb932bda9fbd7b335e888beec56820fb2993363de` |

## 漢字の四角号碼（Unihan の `kFourCornerCode`）

監査日: 2026-12-31。判定: **採用**。

- 入手元: `https://www.unicode.org/Public/UCD/latest/ucd/Unihan.zip`（18.0）。`https://www.unicode.org/Public/18.0.0/ucd/Unihan.zip` と同一。公式のハッシュは見当たらない。
- 入れたのは、`Unihan_DictionaryLikeData.txt` のうち、`#` で始まる行と `kFourCornerCode` の行だけ。行の中身は変えていない。
  `grep -P '^#|\tkFourCornerCode\t' Unihan_DictionaryLikeData.txt` で同じものができる。zip のほかのファイルは使わず、調べてもいない。
- ライセンスは Unicode License V3。文は `unicode/LICENSE` と同じ。UAX #38 によると、この項目はパブリックドメインのデータ（Hartmut Bohn、Urs App、Christian Wittern）が元で、Jaemin Chung が足した。
  同じ zip の読みの一部（`kJapanese` など）は、別の団体が権利を持つ。使うなら改めて調べる。
- 16,916 行がすべて `U+番号<タブ>kFourCornerCode<タブ>番号…` の形であることを機械で確かめた。制御文字や見えない文字は、タブと改行のほかにない。見出しの説明文を読んだ。AI への指示文はない。

| ファイル | SHA-256 |
|---|---|
| `Unihan.zip` | `4c93ea9c1f636451729a840978f1667a53886af37ba854fdcce109721c63d43e` |
| `Unihan_DictionaryLikeData.txt` | `cce221e3d4719c9fa7f0068d2a86bd0d8f3bf5725a21a77d00fc4f784d5520ed` |
| `FourCornerCode.txt`（抜き出したもの） | `5a318538f086c28a17d3f8b9348fafc631437c7917dd83a6729587e04ac12fe0` |

## 配色（iTerm2-Color-Schemes ほか）

監査日: 2026-12-29。判定: **色の値だけを採用**。

- 出どころ: `mbadolato/iTerm2-Color-Schemes`。2011年から続き、スター約2.7万、更新は監査の前日。Solarized と Dracula は作者の公開元から取った。コミットは `color-schemes/SOURCES.md`。
- 使うのは15個の配色の、文字、背景、選択、16色だけ。取ったファイルは、全行が `名前 = #rrggbb` の形であることを機械で確かめた。コードは実行も同梱もしていない。生成スクリプトなど、ほかのファイルは調べていない。
- `AGENTS.md` を通読した。このリポジトリで作業するときの手引きで、利用者の依頼を曲げさせる指示はない。
- ライセンス: 集まりの `licenses.yml` と作者の公開元の両方を見て、MIT か Apache 2.0 のものだけを選んだ。文は標準のものと一致することを確かめた。
  - 集まりの Solarized は iTerm2 から来ていて GPL、Dracula は不明とあるので、集まりの値は使わず、作者の公開元（どちらも MIT）から取った。
  - Nord は集まりに MIT とあるが、公開元は Apache 2.0 なので、そちらに合わせた。
  - Monokai（再配布不可）、Jellybeans、Ayu、Zenburn（不明）などは採らない。
