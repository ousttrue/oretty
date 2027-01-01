//! 実装ノート（notes.html）の中身。対応しているエスケープシーケンスと、端末としての決めごと。
//!
//! `vt/state.zig` や `gfx/kitty.zig` を変えたら、ここも直す。モードの一覧だけは、実装と合うことをテストで確かめる。

const std = @import("std");

/// 左は制御列、右は説明。どちらも HTML
pub const Row = struct { []const u8, []const u8 };
pub const Section = struct {
    id: []const u8,
    title: []const u8,
    /// 表の前に置く HTML
    text: []const u8 = "",
    head: Row = .{ "制御列", "働き" },
    rows: []const Row = &.{},
};

pub const Mode = struct { u16, []const u8 };

pub const intro =
    \\<p>対応しているエスケープシーケンスと、端末としての決めごと。アプリを作るときや、動きが違うときに見るためのもの。</p>
    \\<ul>
    \\<li><code>CSI</code> は <code>ESC [</code>、<code>OSC</code> は <code>ESC ]</code>、<code>DCS</code> は <code>ESC P</code>、<code>APC</code> は <code>ESC _</code>。見やすいように空白を入れてある。</li>
    \\<li>ここにないものは、読み飛ばして何もしない。</li>
    \\<li>端末の出力は信用しない。手元のファイルを読む、クリップボードを読み出すなど、表示しただけで害になりうることには応じない。</li>
    \\</ul>
    \\
;

pub const sections = [_]Section{
    .{ .id = "identity", .title = "端末の名乗り方", .head = .{ "項目", "値" }, .rows = &.{
        .{ "<code>TERM</code>", "<code>xterm-256color</code>。独自の terminfo は作らない" },
        .{ "<code>COLORTERM</code>", "<code>truecolor</code>" },
        .{ "<code>TERM_PROGRAM</code>", "<code>oretty</code>。版は <code>TERM_PROGRAM_VERSION</code>" },
        .{ "<code>CSI c</code>（DA1）", "<code>CSI ? 62 ; 22 c</code> と答える" },
        .{ "<code>CSI &gt; c</code>（DA2）", "<code>CSI &gt; 1 ; 400 ; 0 c</code> と答える" },
        .{ "<code>CSI &gt; q</code>（XTVERSION）", "<code>DCS &gt; | oretty ST</code> と答える" },
    } },
    .{ .id = "osc", .title = "OSC（題名、リンク、クリップボードなど）", .rows = &.{
        .{ "<code>OSC 0</code> <code>1</code> <code>2 ; 題名</code>", "タブ名を変える。3つを区別せず、最後に届いたものを使う。<a href=\"commands.html#tab.rename\"><code>tab.rename</code></a> で付けた名前が優先" },
        .{ "<code>OSC 7 ; file://ホスト名/パス</code>", "シェルの作業フォルダ。新しいタブと分割を、同じフォルダで開く。ホスト名が違うもの（SSH の先）は使わない。Windows では <code>C:/…</code> の形だけ" },
        .{ "<code>OSC 9 ; 9 ; パス</code>", "同じ。Windows でだけ使う。通知や進み具合（ほかの <code>OSC 9</code>）には対応しない" },
        .{ "<code>OSC 8 ; ; URL</code>", "文字にリンクを付ける。重ねると行き先が出て、クリックで開く。<code>http</code> と <code>https</code> だけ。<code>id=</code> は見ず、同じ URL を1つのリンクとみなす" },
        .{ "<code>OSC 4 ; 番号 ; 色</code>", "0 から 255 番の色を変える。並べて書ける。<code>OSC 104</code> で戻す" },
        .{ "<code>OSC 10</code> <code>11</code> <code>12 ; 色</code>", "文字、背景、カーソルの色を変える。<code>OSC 110</code> <code>111</code> <code>112</code> で戻す。どれも、そのタブだけに効く。色は <code>rgb:rr/gg/bb</code> か <code>#rrggbb</code> で書き、<code>?</code> なら今の色を答える" },
        .{ "<code>OSC 133 ; A</code> <code>B</code> <code>C</code>", "プロンプト、入力、出力の始まり。コピーモードで<a href=\"commands.html#copy_mode.previous_prompt\">プロンプトの間を飛ぶ</a>、<a href=\"commands.html#copy_mode.select_output\">出力を選ぶ</a>のに使う。<code>D</code>（終わり）は使わない" },
        .{ "<code>OSC 52 ; c ; Base64</code>", "クリップボードに書く。<a href=\"config.html#terminal.clipboard_write\"><code>terminal.clipboard_write</code></a> で切れる。<strong>読み出し（<code>?</code>）には答えない</strong>。<code>p</code>（選択範囲）だけへの書き込みは無視する。結果はタブの右上に出す。何も出なければ、oretty まで届いていない" },
    } },
    .{ .id = "graphics", .title = "画像（Kitty Graphics Protocol）", .text = "<p><code>APC G 項目=値,… ; データ ST</code> の形で届く。仕様は <a href=\"https://sw.kovidgoyal.net/kitty/graphics-protocol/\">kitty の文書</a>にある。Windows では、同梱の <code>conpty.dll</code> と <code>OpenConsole.exe</code> が要る（OS 標準のものは画像を捨てる）。</p>\n", .head = .{ "項目", "対応" }, .rows = &.{
        .{ "<code>a=</code>", "<code>t</code> 送る、<code>T</code> 送って出す、<code>p</code> 出す、<code>d</code> 消す、<code>q</code> 問い合わせ（<code>e=</code> で機能を尋ねられる）" },
        .{ "<code>f=</code>", "<code>24</code> RGB、<code>32</code> RGBA、<code>100</code> PNG。<code>o=z</code> の圧縮も使える" },
        .{ "<code>t=</code>", "<code>d</code>（データを直接送る）だけ。ファイルや共有メモリからは読まない。表示しただけで手元のファイルを読めてしまうため" },
        .{ "<code>m=</code>", "分けて送る" },
        .{ "<code>c r x y w h X Y z C</code>", "大きさ、切り出し、ずらし、重ね順、カーソルを動かさない指定" },
        .{ "<code>U=1</code>", "文字（U+10EEEE）を目印にして置く。tmux の中では <code>allow-passthrough on</code> が要る" },
        .{ "対応しない", "アニメーション（<code>a=f,a,c</code>）と相対配置（<code>P Q</code>）。<code>ENOTSUP</code> と答える" },
        .{ "上限", "一辺 10000 画素、1枚 4000 万画素、1回の受信 64 MiB、画面ごとに合計 256 MiB" },
    } },
    .{ .id = "keyboard", .title = "キーボードとマウスの報告", .rows = &.{
        .{ "<code>CSI &gt; 1 u</code>、<code>CSI &lt; u</code>、<code>CSI = 1 u</code>、<code>CSI ? u</code>", "Kitty キーボードのフラグ 1（あいまいさをなくす）。<kbd>Ctrl+I</kbd> と <kbd>Tab</kbd>、<kbd>Shift+Enter</kbd> と <kbd>Enter</kbd> などを区別できる。ほかのフラグは落とす。通常画面と代替画面で別々に、16段まで積める" },
        .{ "マウス", "押す、引く、動かすを、SGR 形式（<code>1006</code>）か古い形式で送る。古い形式では、223 桁か 223 行を超えた所のものは送らない。どのモードかは<a href=\"#modes\">下の表</a>" },
        .{ "対応しない", "xterm の <code>modifyOtherKeys</code>、マウスの <code>1005</code> <code>1015</code> <code>1016</code> 形式" },
    } },
    .{ .id = "sgr", .title = "文字の色と装飾（SGR）", .text = "<p><code>CSI … m</code> で指定する。</p>\n", .head = .{ "番号", "働き" }, .rows = &.{
        .{ "<code>0</code>", "すべて戻す（リンクは残る）" },
        .{ "<code>1</code> <code>2</code> <code>22</code>", "太字、薄い文字、戻す。太字は少しずらして2度描く" },
        .{ "<code>3</code> <code>23</code>", "イタリック、戻す。斜体のフォントは使わず、字形を傾けて描く。アイコン、罫線、色付きの絵文字は傾けない" },
        .{ "<code>4</code> <code>4:0</code>–<code>4:5</code> <code>21</code> <code>24</code>", "下線（一重、二重、波線、点線、破線）、戻す" },
        .{ "<code>58</code> <code>59</code>", "下線の色、戻す" },
        .{ "<code>7</code> <code>27</code>、<code>8</code> <code>28</code>", "文字と背景の色を入れ替える、文字を隠す" },
        .{ "<code>9</code> <code>29</code>、<code>53</code> <code>55</code>", "取り消し線、上線" },
        .{ "<code>30</code>–<code>37</code> <code>90</code>–<code>97</code>、<code>40</code>–<code>47</code> <code>100</code>–<code>107</code>", "ANSI の16色。<a href=\"config.html#colors.scheme\">配色</a>で変わる" },
        .{ "<code>38</code> <code>48</code> に <code>;5;n</code> か <code>;2;r;g;b</code>", "256色と RGB。<code>:</code> で区切る形（<code>38:2::r:g:b</code>）も使える" },
        .{ "まだ効かない", "<code>5</code> <code>6</code>（点滅）。受け取るが、見た目は変わらない" },
    } },
    .{ .id = "screen", .title = "カーソルと画面", .rows = &.{
        .{ "<code>CSI A B C D E F G H I Z a d e f j k `</code>", "カーソルの移動。タブ位置を含む" },
        .{ "<code>CSI s</code> <code>u</code>、<code>ESC 7</code> <code>8</code>", "カーソルを保存する、戻す" },
        .{ "<code>CSI 0</code>–<code>6 SP q</code>（DECSCUSR）", "カーソルの形（四角、下線、縦線）。点滅はしない" },
        .{ "<code>CSI J</code> <code>K</code> <code>X</code>", "消す。<code>CSI 3 J</code> は履歴を消す" },
        .{ "<code>CSI ? J</code> <code>? K</code>、<code>CSI 1 \" q</code>（DECSCA）", "保護した文字を残して消す" },
        .{ "<code>CSI @ P L M S T</code>", "文字や行を挿入する、削除する、画面を送る" },
        .{ "<code>CSI b</code>（REP）", "直前の文字を繰り返す" },
        .{ "<code>CSI 上 ; 下 r</code>（DECSTBM）", "スクロールする範囲。左右の余白（DECLRMM）には対応しない" },
        .{ "<code>CSI g</code>、<code>ESC H</code>", "タブ位置を消す、置く" },
        .{ "<code>ESC D E M</code>", "1行下へ、次の行の先頭へ、1行上へ" },
        .{ "<code>ESC ( ) * +</code> に <code>0</code> <code>A</code> <code>B</code>、SO、SI", "文字集合の切り替え。罫線（DEC Special Graphics）と英国" },
        .{ "<code>ESC # 8</code>", "画面を <code>E</code> で埋める。倍幅と倍高の行には対応しない" },
        .{ "<code>ESC c</code>、<code>CSI ! p</code>", "端末を初期化する、一部だけ初期化する" },
    } },
    .{ .id = "reports", .title = "問い合わせ", .rows = &.{
        .{ "<code>CSI 5 n</code> <code>6 n</code> <code>? 6 n</code>", "状態、カーソルの位置" },
        .{ "<code>CSI 14 t</code> <code>16 t</code> <code>18 t</code>", "画面の画素数、セルの画素数、行数と桁数" },
        .{ "<code>CSI 22 t</code> <code>23 t</code>", "題名を保存する、戻す。16個まで。ウィンドウを動かす、大きさを変えるなどのほかの <code>CSI t</code> には応じない" },
        .{ "<code>CSI ? n $ p</code>、<code>CSI n $ p</code>（DECRQM）", "モードの今の値。知らないモードには 0 と答える" },
        .{ "<code>DCS $ q … ST</code>（DECRQSS）", "スクロール範囲（<code>r</code>）とカーソルの形（<code>SP q</code>）だけ" },
        .{ "<code>DCS + q … ST</code>（XTGETTCAP）", "いつも「ない」と答える" },
    } },
};

/// `CSI ? n h` と `CSI ? n l`
pub const modes = [_]Mode{
    .{ 1, "矢印キーなどをアプリ用の形で送る（DECCKM）" },
    .{ 5, "画面全体の色を入れ替える" },
    .{ 6, "カーソルの番地を、スクロール範囲の中で数える" },
    .{ 7, "行末で折り返す。始めは有効" },
    .{ 12, "カーソルの点滅。覚えるだけで、点滅はしない" },
    .{ 25, "カーソルを見せる" },
    .{ 47, "代替画面" },
    .{ 66, "キーパッドをアプリ用にする。覚えるだけで、送るものは変わらない" },
    .{ 1000, "マウスのボタンを送る" },
    .{ 1002, "加えて、引いている間の動きも送る" },
    .{ 1003, "加えて、すべての動きを送る" },
    .{ 1004, "ウィンドウやタブを選んだ、外れたことを送る" },
    .{ 1006, "マウスを SGR 形式で送る" },
    .{ 1007, "代替画面で、ホイールを矢印キーとして送る。始めは有効" },
    .{ 1047, "代替画面" },
    .{ 1049, "カーソルを保存して代替画面へ。戻るとカーソルも戻る" },
    .{ 2004, "貼り付けを印で囲む（括弧付き貼り付け）" },
    .{ 2026, "描き直しの途中は、画面に出さない。終わりが来なくても、0.1 秒で出す" },
    .{ 9001, "Windows の ConPTY が使う。<kbd>Ctrl+H</kbd> だけを Win32 の形式で送り、<kbd>Ctrl+Backspace</kbd> と区別する" },
};

pub const modes_text =
    \\<p><code>CSI ? n h</code> で有効、<code>CSI ? n l</code> で無効にする。</p>
    \\
;
pub const modes_after =
    \\<p>ほかに、<code>CSI ? 1048 h</code> と <code>l</code>（カーソルの保存と復元）、<code>CSI 4 h</code>（挿入）、<code>CSI 20 h</code>（改行で行頭にも戻る）が使える。</p>
    \\
;

pub const behavior =
    \\<h3>文字の幅</h3>
    \\<ul>
    \\<li>Unicode 16.0 の表で、1文字ずつ決める。前後の並びでは変えない。ZWJ でつないだ絵文字や国旗は、部品の幅の合計になる。</li>
    \\<li>曖昧幅（<code>…</code> <code>○</code> など）は1。<a href="config.html#terminal.ambiguous_width"><code>terminal.ambiguous_width</code></a> で2にできる。罫線とブロック要素はいつも1。</li>
    \\</ul>
    \\<h3>描き方</h3>
    \\<ul>
    \\<li>罫線とブロック要素（U+2500–259F）、プロンプトの区切り（U+E0B0–E0BF）は、フォントを使わずに描く。継ぎ目に隙間が出ない。</li>
    \\<li>幅が1の絵文字とアイコンは、右隣が空白なら2文字分に広げて描く。見た目だけで、幅は1のまま。</li>
    \\<li>Nerd Font のアイコンは内蔵している。フォントを入れなくても出る。</li>
    \\<li>リガチャには対応しない。</li>
    \\</ul>
    \\<h3>画面の幅を変えたとき</h3>
    \\<ul>
    \\<li>折り返した行をつなぎ、新しい幅で並べ直す。画像と選択範囲も付いていく。代替画面は並べ直さない。</li>
    \\</ul>
    \\<h3>日本語入力（SKK）</h3>
    \\<ul>
    \\<li>変換中の文字は画面に重ねて描くだけで、確定するまでシェルには届かない。</li>
    \\<li><kbd>Ctrl+J</kbd> は SKK が使う。シェルやアプリへ送るときは <kbd>Ctrl+Shift+J</kbd>。</li>
    \\<li>貼り付けは SKK を通さず、制御文字を除いて送る。</li>
    \\</ul>
    \\<h3>対応しないもの</h3>
    \\<ul>
    \\<li>Sixel、iTerm2 の画像（<code>OSC 1337</code>）</li>
    \\</ul>
    \\
;

test "モードの一覧が、実装と合っている" {
    const testing = std.testing;
    const core = @import("vt/core.zig");
    const Log = struct {
        known: bool = false,
        fn receive(context: *anyopaque, event: core.Event) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            // `CSI ? n ; 値 $ y`。0 は知らないモード
            if (event == .reply) self.known = std.mem.indexOf(u8, event.reply, ";0$y") == null;
        }
    };
    var log: Log = .{};
    var vt: core.VtCore = .init(testing.allocator, .{ .size = .{ .cols = 10, .rows = 5 } }, .{ .context = &log, .send = Log.receive });
    defer vt.deinit();
    for (0..3000) |n| {
        var buf: [32]u8 = undefined;
        vt.write(try std.fmt.bufPrint(&buf, "\x1b[?{d}$p", .{n}));
        const listed = for (modes) |mode| {
            if (mode[0] == n) break true;
        } else false;
        errdefer std.debug.print("モード {d}\n", .{n});
        try testing.expectEqual(listed, log.known);
    }
}
