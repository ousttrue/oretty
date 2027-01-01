//! 設定とコマンドの説明、実装ノート（HTML）と、エディタ用の JSON Schema を作る。`zig build config-doc` で動かす。
//!
//! 項目、型、既定値、キー、Action は実装から取る。ここに書くのは説明の文だけ。見た目は doc.css。
//! 実装ノートの中身は notes_doc.zig。
//! 引数: 版、出力先（設定の説明、JSON Schema、コマンドの説明、実装ノート）

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const schemes = @import("app/schemes.zig");
const rules = @import("app/rules.zig");
const config_mod = @import("app/config.zig");
const Config = config_mod.Config;
const Setting = config_mod.Setting;
const Value = config_mod.Value;
const Problems = @import("app/problems.zig").Problems;
const Context = @import("app/action.zig").Context;
const Action = @import("app/action.zig").Action;
const Named = @import("app/keymap.zig").Named;
const settings = @import("app/settings.zig");
const notes = @import("notes_doc.zig");
const max_romaji = @import("skk/romaji.zig").max_input;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6) return error.Usage;
    var out: Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try write(init.gpa, args[1], .settings, &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = out.written() });
    out.clearRetainingCapacity();
    try writeSchema(init.arena.allocator(), &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = out.written() });
    out.clearRetainingCapacity();
    try write(init.gpa, args[1], .commands, &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[4], .data = out.written() });
    out.clearRetainingCapacity();
    try write(init.gpa, args[1], .notes, &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[5], .data = out.written() });
}

/// 説明。`<code>` だけを使った HTML で書く
fn help(setting: Setting) []const u8 {
    return switch (setting) {
        .@"font.family" => "文字に使う等幅フォントの名前。セルの大きさもこのフォントで決まる。空なら環境の既定の等幅フォントを使う。Windows では英語の家族名で書く（例: <code>HackGen Console NF</code>）。",
        .@"font.fallback" => "<code>font.family</code> にない文字を探すフォント。前にあるものを優先する。ここにもなければ、環境の日本語フォント、内蔵のアイコン、絵文字用フォントの順に探す。",
        .@"font.size" => "文字の大きさ（ポイント）。キーで一時的に変えた大きさは保存しない。",
        .@"font.line_height" => "行の高さ。フォントの本来の高さに掛ける。1.2 なら行の間が2割広がり、文字は行の中央に来る。罫線は広げてもつながる。",
        .@"font.icon_scale" => "Nerd Font のアイコンの大きさ。右隣が空白のときだけ、1文字分の幅に収めた大きさに掛ける。<code>1</code> なら広げない。<code>2</code> で2文字分の幅いっぱいになる。行の高さは超えない。",
        .@"padding.left" => "ペインの左端と文字の間。画面の拡大率が 100% のときの画素数で、拡大率に合わせて広がる。",
        .@"padding.top" => "ペインの上端と文字の間。",
        .@"padding.right" => "ペインの右端と文字の間。1文字に満たない端数も右に空く。",
        .@"padding.bottom" => "ペインの下端と文字の間。1行に満たない端数も下に空く。",
        .@"font.color_emoji" => "全角の絵文字を色付きで出す。<code>false</code> なら白黒で出す。白黒の字形がない絵文字は色付きになる。",
        .@"colors.scheme" => "配色の名前。下の色を書くと、その色だけが変わる。色が空なら、配色の色を使う。",
        .@"colors.foreground" => "指定のない文字の色。カーソルにも使う（SKK を使っている間は、モードごとの色になる）。",
        .@"colors.background" => "指定のない背景の色。",
        .@"colors.selection" => "キーを受けているペインの、題名の行の背景。コピーモードで選んだ所の色は変えられない。",
        .@"colors.search" => "検索で見つけた所の背景。",
        .@"colors.black" => "ANSI の 0 番（黒）。文字では <code>ESC[30m</code>、背景では <code>ESC[40m</code>。",
        .@"colors.red" => "ANSI の 1 番（赤）。文字では <code>ESC[31m</code>、背景では <code>ESC[41m</code>。",
        .@"colors.green" => "ANSI の 2 番（緑）。文字では <code>ESC[32m</code>、背景では <code>ESC[42m</code>。",
        .@"colors.yellow" => "ANSI の 3 番（黄）。文字では <code>ESC[33m</code>、背景では <code>ESC[43m</code>。",
        .@"colors.blue" => "ANSI の 4 番（青）。文字では <code>ESC[34m</code>、背景では <code>ESC[44m</code>。",
        .@"colors.magenta" => "ANSI の 5 番（紫）。文字では <code>ESC[35m</code>、背景では <code>ESC[45m</code>。",
        .@"colors.cyan" => "ANSI の 6 番（水色）。文字では <code>ESC[36m</code>、背景では <code>ESC[46m</code>。",
        .@"colors.white" => "ANSI の 7 番（白）。文字では <code>ESC[37m</code>、背景では <code>ESC[47m</code>。",
        .@"colors.bright_black" => "ANSI の 8 番（明るい黒）。文字では <code>ESC[90m</code>、背景では <code>ESC[100m</code>。",
        .@"colors.bright_red" => "ANSI の 9 番（明るい赤）。文字では <code>ESC[91m</code>、背景では <code>ESC[101m</code>。",
        .@"colors.bright_green" => "ANSI の 10 番（明るい緑）。文字では <code>ESC[92m</code>、背景では <code>ESC[102m</code>。",
        .@"colors.bright_yellow" => "ANSI の 11 番（明るい黄）。文字では <code>ESC[93m</code>、背景では <code>ESC[103m</code>。",
        .@"colors.bright_blue" => "ANSI の 12 番（明るい青）。文字では <code>ESC[94m</code>、背景では <code>ESC[104m</code>。",
        .@"colors.bright_magenta" => "ANSI の 13 番（明るい紫）。文字では <code>ESC[95m</code>、背景では <code>ESC[105m</code>。",
        .@"colors.bright_cyan" => "ANSI の 14 番（明るい水色）。文字では <code>ESC[96m</code>、背景では <code>ESC[106m</code>。",
        .@"colors.bright_white" => "ANSI の 15 番（明るい白）。文字では <code>ESC[97m</code>、背景では <code>ESC[107m</code>。",
        .@"terminal.shell" => "起動するコマンド。空なら Windows は PowerShell、Linux は <code>$SHELL</code>。絶対パスか、PATH から探せる名前で書く。作業フォルダからは探さない。次に開くタブから効く。",
        .@"terminal.scrollback" => "さかのぼれる履歴の行数。0 なら残さない。次に開くタブから効く。",
        .@"terminal.ambiguous_width" => "<code>…</code> や <code>○</code> のような、幅が決まっていない文字を何セルで出すか。2 にすると Nerd Font のアイコンも2セルになる。Windows では同梱の ConPTY が要る。次に開くタブから効く。",
        .@"terminal.clipboard_write" => "アプリがクリップボードに書き込むのを許す（OSC 52）。SSH の先や tmux の中の Neovim でコピーしたものが、手元に届く。<code>false</code> なら入れず、止めたことを画面に出す。読み出しには、いつも応えない。",
        .@"skk.dictionaries" => "SKK のシステム辞書。前にあるものを優先する。UTF-8 と EUC-JP を読める。先頭の <code>~</code> はホームフォルダになる。Windows でも区切りは <code>/</code> で書ける。",
        .@"skk.egg_like_newline" => "<code>true</code> なら、変換中の Enter は確定だけをして、改行を送らない。",
        .@"skk.delete_implies_kakutei" => "<code>true</code> なら、▼での Backspace は、末尾の1字を消して確定する。",
        .@"skk.auto_start_henkan" => "<code>true</code> なら、▽で「を」「、」「。」「」」などを打つと、自動で変換を始める。",
        .@"skk.show_candidates_nth" => "何番目の候補から一覧で出すか。それまでは1つずつ出す。",
        .@"skk.candidate_keys" => "一覧で候補を選ぶキー。並べた文字数が1ページの候補の数になる。空白を除く半角の文字を、重ならないように並べる。大文字と小文字は区別しない。",
        .@"skk.henkan_point_keys" => "▽や送り仮名を始める大文字。A から Z を、重ならないように並べる。",
        .@"skk.kutouten" => "<code>.</code> と <code>,</code> で入る句読点。",
        .@"skk.jisx0201" => "<code>true</code> なら、<a href=\"commands.html#skk.toggle_halfwidth_kana\"><code>skk.toggle_halfwidth_kana</code></a> で半角カナを使える。<code>false</code> なら、そのキーはシェルへ届く。",
    };
}

/// 例に出す値。既定と違うもの
fn example(setting: Setting) Value {
    return switch (setting) {
        .@"font.family" => .{ .text = "HackGen Console NF" },
        .@"font.fallback" => .{ .list = &.{ "BIZ UDGothic", "MS Gothic" } },
        .@"font.size" => .{ .number = 14 },
        .@"font.line_height" => .{ .number = 1.2 },
        .@"font.icon_scale" => .{ .number = 1.5 },
        .@"padding.left", .@"padding.top", .@"padding.right", .@"padding.bottom" => .{ .integer = 8 },
        .@"colors.scheme" => .{ .choice = "nord" },
        .@"colors.black" => .{ .color = .{ 0x00, 0x00, 0x00 } },
        .@"colors.red" => .{ .color = .{ 0xCD, 0x00, 0x00 } },
        .@"colors.green" => .{ .color = .{ 0x00, 0xCD, 0x00 } },
        .@"colors.yellow" => .{ .color = .{ 0xCD, 0xCD, 0x00 } },
        .@"colors.blue" => .{ .color = .{ 0x00, 0x00, 0xEE } },
        .@"colors.magenta" => .{ .color = .{ 0xCD, 0x00, 0xCD } },
        .@"colors.cyan" => .{ .color = .{ 0x00, 0xCD, 0xCD } },
        .@"colors.white" => .{ .color = .{ 0xE5, 0xE5, 0xE5 } },
        .@"colors.bright_black" => .{ .color = .{ 0x7F, 0x7F, 0x7F } },
        .@"colors.bright_red" => .{ .color = .{ 0xFF, 0x00, 0x00 } },
        .@"colors.bright_green" => .{ .color = .{ 0x00, 0xFF, 0x00 } },
        .@"colors.bright_yellow" => .{ .color = .{ 0xFF, 0xFF, 0x00 } },
        .@"colors.bright_blue" => .{ .color = .{ 0x5C, 0x5C, 0xFF } },
        .@"colors.bright_magenta" => .{ .color = .{ 0xFF, 0x00, 0xFF } },
        .@"colors.bright_cyan" => .{ .color = .{ 0x00, 0xFF, 0xFF } },
        .@"colors.bright_white" => .{ .color = .{ 0xFD, 0xF6, 0xE3 } },
        .@"colors.foreground" => .{ .color = .{ 0x83, 0x94, 0x96 } },
        .@"colors.background" => .{ .color = .{ 0x00, 0x2B, 0x36 } },
        .@"colors.selection" => .{ .color = .{ 0x07, 0x36, 0x42 } },
        .@"colors.search" => .{ .color = .{ 0x6C, 0x5A, 0x00 } },
        .@"terminal.shell" => .{ .text = "pwsh -NoLogo" },
        .@"terminal.scrollback" => .{ .integer = 50000 },
        .@"terminal.ambiguous_width" => .{ .integer = 2 },
        .@"skk.dictionaries" => .{ .list = &.{ "~/.skk/SKK-JISYO.L", "~/.skk/SKK-JISYO.geo" } },
        .@"skk.show_candidates_nth" => .{ .integer = 3 },
        .@"skk.candidate_keys" => .{ .text = "asdfghjkl" },
        .@"skk.henkan_point_keys" => .{ .text = "ABCDEFGHIJKMNOPRSTUVWY" },
        .@"skk.kutouten" => .{ .choice = "en" },
        else => .{ .boolean = !config_mod.defaultOf(setting).boolean },
    };
}

const Limits = struct { min: f64, max: ?f64 };

/// 数の項目に書ける範囲。`Config` の検査と同じことを、テストで確かめている
fn limits(setting: Setting) ?Limits {
    return switch (setting) {
        .@"font.size" => .{ .min = 4, .max = 200 },
        .@"font.line_height" => .{ .min = 0.5, .max = 3 },
        .@"font.icon_scale" => .{ .min = 1, .max = 2 },
        .@"padding.left", .@"padding.top", .@"padding.right", .@"padding.bottom" => .{ .min = 0, .max = config_mod.Padding.max },
        .@"terminal.scrollback" => .{ .min = 0, .max = 1_000_000 },
        .@"terminal.ambiguous_width" => .{ .min = 1, .max = 2 },
        .@"skk.show_candidates_nth" => .{ .min = 1, .max = null },
        else => null,
    };
}

fn contextHelp(context: Context) []const u8 {
    return switch (context) {
        .confirm => "はい / いいえの確認",
        .@"skk.ascii" => "SKK の ascii モード",
        .@"skk.zenkaku" => "SKK の全角英数モード",
        .@"skk.abbrev" => "SKK の abbrev",
        .@"skk.kana" => "SKK のかなモード（■）",
        .@"skk.midashi" => "SKK の見出しの入力中（▽）",
        .@"skk.henkan" => "SKK の変換中（▼）",
        .@"skk.list" => "SKK の候補一覧",
        .line_edit => "タブ名、辞書登録、設定画面などの1行入力",
        .settings => "設定画面",
        .palette => "コマンドパレットと、絵文字や漢字の一覧。文字の編集と決定は <code>line_edit</code>",
        .key_capture => "コマンドパレットで、割り当てるキーを待っている間",
        .copy_mode => "コピーモード。検索の欄を開いている間は <code>line_edit</code>",
        .scrollback => "履歴を見ている間",
        .global => "いつでも。修飾キー付きか機能キーに限る",
    };
}

fn typeName(value: Value) []const u8 {
    return switch (value) {
        .boolean => "true か false",
        .integer => "整数",
        .number => "数",
        .text => "文字列",
        .color => "色。<code>\"#rrggbb\"</code> の形で、赤、緑、青を16進2桁ずつ書く。空なら配色の色",
        .list => "文字列の配列",
        .choice => "文字列（決まった中から選ぶ）",
    };
}

const Kind = enum { settings, commands, notes };

fn write(gpa: Allocator, version: []const u8, kind: Kind, w: *Writer) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    var config = (try Config.load(gpa, "", &problems)).?;
    defer config.deinit();

    // 目次は本文の前に出すので、本文を先に作る
    var body: Writer.Allocating = .init(arena);
    var page: Page = .{ .arena = arena, .w = &body.writer };
    switch (kind) {
        .settings => try writeSettings(&page, &config),
        .commands => try writeCommands(&page, &config),
        .notes => try writeNotes(&page),
    }
    const title = switch (kind) {
        .settings => "設定",
        .commands => "コマンド",
        .notes => "実装ノート",
    };
    try w.print(
        \\<!DOCTYPE html>
        \\<html lang="ja">
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width, initial-scale=1">
        \\<title>oretty の{s}</title>
        \\<link rel="icon" href="favicon.ico">
        \\<link rel="stylesheet" href="doc.css">
        \\<header>
        \\<a class="home" href="./"><img src="oretty.svg" alt="" width="28" height="28">oretty</a>
        \\<a href="config.html"{s}>設定</a>
        \\<a href="commands.html"{s}>コマンド</a>
        \\<a href="notes.html"{s}>実装ノート</a>
        \\<a class="github" href="https://github.com/ousttrue/oretty">GitHub</a>
        \\</header>
        \\<div class="with-toc">
        \\<nav class="toc" aria-label="目次">
        \\
    , .{
        title,
        if (kind == .settings) " aria-current=\"page\"" else "",
        if (kind == .commands) " aria-current=\"page\"" else "",
        if (kind == .notes) " aria-current=\"page\"" else "",
    });
    try page.writeToc(w);
    try w.print("</nav>\n<main>\n<h1>{s} <small>oretty ", .{title});
    try escape(w, version);
    try w.writeAll("</small></h1>\n");
    try w.writeAll(body.written());
    try w.writeAll("</main>\n</div>\n</html>\n");
}

/// 本文を書きながら、目次に載せる見出しを集める
const Page = struct {
    arena: Allocator,
    w: *Writer,
    toc: std.ArrayList(struct { nested: bool, id: []const u8, text: []const u8 }) = .empty,

    /// text は HTML
    fn section(self: *Page, id: []const u8, text: []const u8) !void {
        try self.w.print("<h2 id=\"{s}\">{s}</h2>\n", .{ id, text });
        try self.toc.append(self.arena, .{ .nested = false, .id = id, .text = text });
    }

    /// 大きな項目の下に載せる。見出しは自分で書く
    fn entry(self: *Page, id: []const u8, text: []const u8) !void {
        try self.toc.append(self.arena, .{ .nested = true, .id = id, .text = text });
    }

    fn code(self: *Page, text: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "<code>{s}</code>", .{text});
    }

    fn writeToc(self: *const Page, w: *Writer) !void {
        try w.writeAll("<ul>\n");
        for (self.toc.items, 0..) |item, i| {
            const before = i > 0 and self.toc.items[i - 1].nested;
            const after = i + 1 < self.toc.items.len and self.toc.items[i + 1].nested;
            if (item.nested and !before) try w.writeAll("<ul>\n");
            try w.print("<li><a href=\"#{s}\">{s}</a>", .{ item.id, item.text });
            if (item.nested or !after) try w.writeAll("</li>\n");
            if (item.nested and !after) try w.writeAll("</ul></li>\n");
        }
        try w.writeAll("</ul>\n");
    }
};

fn writeSettings(page: *Page, config: *const Config) !void {
    const arena = page.arena;
    const w = page.w;
    try w.writeAll("<p>設定ファイルの説明。ビルドのときに実装から作っている。キーに割り当てる操作は<a href=\"commands.html\">コマンド</a>にある。</p>\n");
    try page.section("place", "場所");
    try w.writeAll("<div class=\"scroll\"><table>\n<tr><th></th><th>Windows</th><th>Linux</th></tr>\n");
    var env: std.process.Environ.Map = .init(arena);
    try env.put("APPDATA", "%APPDATA%");
    try env.put("HOME", "~");
    for ([_]struct { []const u8, *const @TypeOf(config_mod.defaultPath) }{
        .{ "設定", &config_mod.defaultPath },
        .{ "SKK の個人辞書", &config_mod.userDictPath },
        .{ "タブと分割の配置", &config_mod.layoutPath },
    }) |file| try w.print("<tr><td>{s}</td><td><code>{s}</code></td><td><code>{s}</code></td></tr>\n", .{
        file[0], (try file[1](arena, .windows, &env)).?, (try file[1](arena, .linux, &env)).?,
    });
    try w.writeAll(
        \\</table></div>
        \\<p>Linux で <code>XDG_CONFIG_HOME</code> や <code>XDG_DATA_HOME</code> があれば、<code>~/.config</code> や <code>~/.local/share</code> の代わりに使う。</p>
        \\<ul>
        \\<li><code>oretty --init</code> で、全項目をコメントにした設定ファイルと、SKK の辞書を置くフォルダを作る。すでにあれば書き換えない。Linux ではアプリの一覧にも登録する。コマンドパレットの<a href="commands.html#app.init">初期設定</a>も同じ。</li>
        \\<li><code>oretty --dump-config</code> で、今の設定を既定値も含めてすべて書き出す。</li>
        \\
    );
    if (config.keymap.find(.global, .@"settings.open")) |chord| {
        const key = try std.fmt.allocPrint(arena, "{f}", .{chord});
        try w.writeAll("<li><kbd>");
        try escape(w, key);
        try w.writeAll("</kbd> で開く設定画面からも変えられる（<code>[skk.romaji]</code> と <code>[[rules]]</code> を除く）。いつでも使うキーは、<a href=\"commands.html#palette.assign_key\">コマンドパレット</a>で変えられる。</li>\n");
    }
    try w.writeAll(
        \\</ul>
        \\
    );
    try page.section("format", "書式");
    try w.writeAll(
        \\<p><a href="https://toml.io/ja/v1.0.0">TOML</a> で書く。文字コードは UTF-8。日付と時刻は使えない。</p>
        \\<pre><code>
    );
    try escape(w, sample);
    try w.writeAll(
        \\</code></pre>
        \\<ul>
        \\<li>ファイルがなくても、既定値で動く。書いた項目だけが既定から変わる。</li>
        \\<li>保存すると、動いている oretty にもすぐ反映される。SKK の変換中なら、終わってから反映する。</li>
        \\<li>知らない項目や誤った値があれば、行番号付きで画面に出し、直前の正しい設定で動き続ける。</li>
        \\<li>パスの <code>\</code> は、<code>"C:\\a"</code> のように重ねるか、<code>'C:\a'</code> と書く。</li>
        \\</ul>
        \\
    );
    try page.section("schema", "エディタの補完と検査");
    try w.writeAll(
        \\<p>ファイルの先頭に次の行を書き、その下を1行空けると、<a href="https://tombi-toml.github.io/tombi/">tombi</a> や <a href="https://taplo.tamasfe.dev/">taplo</a>（VS Code の Even Better TOML）で、項目の補完、説明、誤りの表示が使える。<code>oretty --init</code> で作ったファイルには入っている。</p>
        \\<pre><code>#:schema
    );
    try w.writeAll(" " ++ config_mod.schema_url ++ "</code></pre>\n");
    try w.writeAll(
        \\<p>スキーマは最新のビルドのもの。重なったキーなど、oretty でしか見つからない誤りもある。</p>
        \\
    );

    var section: []const u8 = "";
    for (std.enums.values(Setting)) |setting| {
        if (!std.mem.eql(u8, section, config_mod.sectionOf(setting))) {
            section = config_mod.sectionOf(setting);
            try page.section(section, try page.code(try std.fmt.allocPrint(arena, "[{s}]", .{section})));
        }
        try page.entry(@tagName(setting), try page.code(config_mod.nameOf(setting)));
        try writeSetting(w, config, setting);
    }
    try page.section("skk.romaji", "<code>[skk.romaji]</code>");
    try w.print(
        \\<p>ローマ字からかなへの規則を、既定の表に足すか、上書きする。「入力 = かな」の形で書く。入力は空白を除く半角の文字で {d} 文字まで。</p>
        \\<pre><code>[skk.romaji]
        \\"z." = "…"</code></pre>
        \\
    , .{max_romaji});
    try page.section("rules", "<code>[[rules]]</code> 場所でタブの見た目を変える");
    try w.writeAll(
        \\<p>タブのいる場所によって、配色を変えたり、タブ名の前に印を出したりする。上から順に見て、最初に合ったものを1つだけ使う。</p>
        \\<pre><code>
    );
    try escape(w, rules_sample);
    try w.writeAll(
        \\</code></pre>
        \\<table>
        \\
    );
    for (std.enums.values(RuleField)) |name| try w.print("<tr><th><code>{t}</code></th><td>{s}</td></tr>\n", .{ name, ruleHelp(name) });
    try w.writeAll(
        \\</table>
        \\<ul>
        \\<li><code>cwd</code>、<code>host</code>、<code>title</code> は条件で、1つは要る。2つ以上書くと、すべてに合うときだけ使う。<code>*</code> は何文字にでも合い、英字の大文字と小文字は区別しない（Linux の <code>cwd</code> だけは区別する）。</li>
        \\<li><code>cwd</code> と <code>host</code> には、シェルが場所を知らせる設定（OSC 7 か OSC 9;9）が要る。<code>host</code> は、SSH の先のシェルに要る。書き方は <a href="https://github.com/ousttrue/oretty#シェルの設定">README</a> にある。</li>
        \\<li>SSH の先にいる間も、<code>cwd</code> は手元で最後にいたフォルダのまま。<code>host</code> の規則を先に書く。</li>
        \\<li>接続先の名前と題名は、相手の自己申告。<strong>見た目だけで、本番の機械かどうかを判断しないこと</strong>。SSH を抜けた後も、手元のシェルが場所や題名を知らせ直すまで残る。</li>
        \\<li><a href="commands.html#colors.choose_tab"><code>colors.choose_tab</code></a> で選んだ配色は、規則より優先する。規則の配色には、<code>[colors]</code> で1色ずつ変えた分は重ならない。</li>
        \\</ul>
        \\
    );
    try writeKeys(page, config);
}

const RuleField = std.meta.FieldEnum(rules.Rule);

/// 説明。`<code>` だけを使った HTML で書く
fn ruleHelp(name: RuleField) []const u8 {
    return switch (name) {
        .cwd => "作業フォルダ。その下のフォルダにも合う。先頭の <code>~</code> はホーム。",
        .host => "SSH の先などの、ほかの機械の名前。この機械のシェルには、<code>*</code> でも合わない。",
        .title => "タブに届いたタイトルか、自分で付けたタブ名の全体。一部だけなら <code>*</code> で挟む。",
        .scheme => "配色の名前。<code>colors.scheme</code> と同じものから選ぶ。",
        .mark => "タブ名の前に出す印。絵文字か全角なら1文字、半角なら2文字まで。",
    };
}

const rules_sample =
    \\[[rules]]                  # SSH の先
    \\host = "prod-*"
    \\scheme = "dracula"
    \\mark = "🔥"
    \\
    \\[[rules]]                  # プロジェクト
    \\cwd = "~/work/client-a"
    \\mark = "🍎"
    \\
    \\[[rules]]                  # 題名
    \\title = "*@db*"
    \\scheme = "solarized-dark"
;

const sample =
    \\# この行はコメント
    \\[font]
    \\size = 14
    \\fallback = ["BIZ UDGothic", "MS Gothic"]
    \\
    \\[skk]
    \\egg_like_newline = true
    \\
    \\[keys.global]
    \\"ctrl+shift+n" = "tab.new"
;

/// 名前と、文字、背景、ANSI の 1 から 6 番の見本
fn writeScheme(w: *Writer, name: []const u8) !void {
    const s = schemes.get(std.meta.stringToEnum(schemes.Name, name).?);
    try w.print("<div class=\"scheme\" style=\"color:{s};background:{s}\">\"{s}\"", .{ &config_mod.colorText(s.foreground), &config_mod.colorText(s.background), name });
    for (s.ansi[1..7]) |c| try w.print("<span style=\"background:{s}\"></span>", .{&config_mod.colorText(c)});
    try w.writeAll("</div>\n");
}

fn writeSetting(w: *Writer, config: *const Config, setting: Setting) !void {
    const value = config.get(setting);
    try w.print("<section class=\"setting\" id=\"{s}\">\n<h4><code>{s}</code> {s}</h4>\n<p>{s}</p>\n<table>\n", .{ @tagName(setting), config_mod.nameOf(setting), settings.label(setting), help(setting) });
    try w.print("<tr><th>型</th><td>{s}", .{typeName(value)});
    if (limits(setting)) |l| {
        try w.print("。{d} ", .{l.min});
        if (l.max) |max| try w.print("から {d} まで", .{max}) else try w.writeAll("以上");
    }
    try w.writeAll("</td></tr>\n");
    if (value == .choice) {
        try w.writeAll("<tr><th>選択肢</th><td>");
        for (config_mod.choicesOf(setting), 0..) |choice, i| {
            if (setting == .@"colors.scheme") {
                try writeScheme(w, choice);
                continue;
            }
            if (i > 0) try w.writeAll("、");
            try w.print("<code>\"{s}\"</code>（{s}）", .{ choice, settings.choiceLabel(choice) });
        }
        try w.writeAll("</td></tr>\n");
    }
    for ([_]struct { []const u8, Value }{ .{ "既定", value }, .{ "例", example(setting) } }) |row| {
        var buf: [1024]u8 = undefined;
        var text: Writer = .fixed(&buf);
        try config_mod.writeValue(&text, row[1]);
        try w.print("<tr><th>{s}</th><td><code>", .{row[0]});
        try escape(w, text.buffered());
        try w.writeAll("</code></td></tr>\n");
    }
    try w.writeAll("</table>\n</section>\n");
}

fn writeKeys(page: *Page, config: *const Config) !void {
    const w = page.w;
    try page.section("keys", "キーの割り当て");
    try w.writeAll(
        \\<p><code>[keys.場面]</code> の下に「キー = 操作」の形で書く。書いたキーだけが既定を上書きする。</p>
        \\<pre><code>[keys.global]
        \\"ctrl+shift+n" = "tab.new"
        \\"ctrl+shift+t" = "none"
        \\"f5" = { action = "send_text", text = "make\n" }</code></pre>
        \\<h3>キーの書き方</h3>
        \\<ul>
        \\<li>文字は、入力される文字そのものを書く（<code>"x"</code>、<code>"X"</code>、<code>"&gt;"</code>）。</li>
        \\<li>修飾キーは <code>ctrl</code> <code>alt</code> <code>shift</code> <code>super</code> を <code>+</code> でつなぐ。文字は小文字で書く（<code>"ctrl+shift+c"</code>）。</li>
        \\<li>複数のキーの連続（<code>ctrl+x ctrl+j</code> など）には対応していない。</li>
        \\<li>名前で書くキー:
    );
    for (std.enums.values(Named)) |named| try w.print(" <code>{s}</code>", .{@tagName(named)});
    try w.writeAll(
        \\</li>
        \\</ul>
        \\<h3>操作</h3>
        \\<p><a href="commands.html">コマンド</a>の名前を書く。次の2つも使える。</p>
        \\<table>
        \\<tr><td><code>none</code></td><td>キーを無視する</td></tr>
        \\<tr><td><code>pass</code></td><td>ほかの場面を探さず、シェルへ送る</td></tr>
        \\</table>
        \\
    );
    try page.section("scenes", "場面と既定のキー");
    try w.writeAll("<p>上にある場面から順に探す。</p>\n");
    for (std.enums.values(Context)) |context| {
        const id = try std.fmt.allocPrint(page.arena, "keys.{s}", .{@tagName(context)});
        try page.entry(id, try page.code(@tagName(context)));
        try w.print("<h3 id=\"{s}\"><code>[{s}]</code> {s}</h3>\n<table>\n", .{ id, id, contextHelp(context) });
        var it = config.keymap.iterator(context);
        while (it.next()) |entry| {
            try w.writeAll("<tr><td><kbd>");
            try escape(w, try std.fmt.allocPrint(page.arena, "{f}", .{entry.key_ptr.*}));
            try w.writeAll("</kbd></td><td>");
            const name, const text = switch (entry.value_ptr.*) {
                .action => |action| .{ @tagName(action), action.description() },
                .send_text => |sent| .{ "send_text", try std.fmt.allocPrint(page.arena, "「{f}」を送る", .{std.zig.fmtString(sent)}) },
                .none => .{ "none", "キーを無視する" },
                .pass => .{ "pass", "シェルへ送る" },
            };
            switch (entry.value_ptr.*) {
                .action, .send_text => try w.print("<a href=\"commands.html#{s}\"><code>{s}</code></a></td><td>", .{ name, name }),
                .none, .pass => try w.print("<code>{s}</code></td><td>", .{name}),
            }
            try escape(w, text);
            try w.writeAll("</td></tr>\n");
        }
        try w.writeAll("</table>\n");
    }
}

// ---- コマンド ----

/// 名前の `.` より前で分けた、操作の種類
const groups = [_]struct { id: []const u8, title: []const u8 }{
    .{ .id = "basic", .title = "基本" },
    .{ .id = "tab", .title = "タブ" },
    .{ .id = "pane", .title = "枠（画面分割）" },
    .{ .id = "font", .title = "文字の大きさ" },
    .{ .id = "scroll", .title = "履歴" },
    .{ .id = "copy_mode", .title = "コピーモードと検索" },
    .{ .id = "colors", .title = "配色" },
    .{ .id = "app", .title = "更新と初期設定" },
    .{ .id = "glyph", .title = "絵文字、アイコン、漢字" },
    .{ .id = "palette", .title = "コマンドパレット" },
    .{ .id = "key_capture", .title = "キーの割り当て待ち" },
    .{ .id = "settings", .title = "設定画面" },
    .{ .id = "confirm", .title = "はい / いいえの確認" },
    .{ .id = "line_edit", .title = "1行入力" },
    .{ .id = "skk", .title = "SKK" },
};

fn groupOf(action: Action) []const u8 {
    const name = @tagName(action);
    return if (std.mem.indexOfScalar(u8, name, '.')) |end| name[0..end] else "basic";
}

/// 一言の説明に足すこと。HTML で書く
fn detail(action: Action) ?[]const u8 {
    return switch (action) {
        .copy => "<a href=\"#copy_mode.open\">コピーモード</a>で選んでいるときに使う。マウスのドラッグ（文字から文字まで）、ダブルクリック（単語）、トリプルクリック（行）でも、コピーモードに入って選べる。アプリがマウスを使っているときは、<kbd>Shift</kbd> を押しながら選ぶ。",
        .paste => "制御文字を除いて送る。1行入力の欄が開いていれば、そこに入る。マウスの中クリックでも貼り付ける。アプリがマウスを使っているときは、<kbd>Shift</kbd> を押しながらクリックする。",
        .send_text => "設定で <code>{ action = \"send_text\", text = \"make\\n\" }</code> のように書く。",
        .@"tab.new" => "今の枠に重ねて開く。",
        .@"tab.close" => "中のシェルも終わる。確認はしない。最後のタブを閉じると oretty も終わる。",
        .@"tab.rename" => "付けた名前は、シェルのタイトルより優先する。空にすると元に戻る。",
        .@"pane.close" => "確認はしない。",
        .@"font.increase", .@"font.decrease" => "一時的なもので、設定には保存しない。",
        .@"font.reset" => "設定の <a href=\"config.html#font.size\"><code>font.size</code></a> に戻す。",
        .@"copy_mode.open" => "キーボードで画面と履歴を動き、選んでコピーする。動きは tmux の vi 風の設定に合わせてある。入っている間は、出力が届いても見ている所は動かない。マウスでドラッグしても入り、右上の札で行、矩形、文字を切り替えられる。使えるキーは、画面の端に出る。",
        .@"copy_mode.toggle_hints" => "画面の端に出す一覧に隠れた行を見るときに使う。右上の「キー」を押しても同じ。すべてのタブに効き、oretty を終了するまで続く。",
        .@"copy_mode.select_line" => "折り返してつながった行は、まとめて選ぶ。",
        .@"copy_mode.search_backward" => "コピーモードの外で使うと、入ってから検索を始める。打つたびに探し、<kbd>Enter</kbd> でそこに残り、<kbd>Esc</kbd> で元の所に戻る。英字の大文字を含めたときだけ、大文字と小文字を区別する。",
        .@"copy_mode.previous_prompt", .@"copy_mode.next_prompt" => "シェルがプロンプトの位置を知らせている（OSC 133）ときに使える。設定は <a href=\"https://github.com/ousttrue/oretty#シェルの設定\">README</a> にある。",
        .@"copy_mode.select_output" => "カーソルのあるコマンドの出力を、行で選ぶ。まだ何も出していなければ、その前のもの。続けて <kbd>Enter</kbd> でコピーする。シェルの設定が要るのは <a href=\"#copy_mode.previous_prompt\"><code>copy_mode.previous_prompt</code></a> と同じ。",
        .@"colors.choose" => "右端に一覧を出す。選ぶとその場で反映し、決定すると設定ファイルに保存する。やめると元に戻る。",
        .@"colors.choose_tab" => "一時的なもので、設定には保存しない。タブを閉じるか、一覧の先頭の「自動」を選ぶと元に戻る。場所によって自動で変えるなら、設定の <a href=\"config.html#rules\"><code>[[rules]]</code></a> に書く。",
        .@"app.update" => "1回目は裏でダウンロードし、2回目で確認してから開き直す。シェルはすべて終わるが、タブの配置と作業フォルダは戻る。配布しているビルドだけで使える。",
        .@"app.init" => "<code>oretty --init</code> と同じ。設定ファイルと、SKK の辞書を置くフォルダを用意し、アプリの一覧に登録する。すでにある設定と辞書は書き換えない。終わると、oretty を開き直すか尋ねる。アプリの登録は Linux だけ。",
        .@"glyph.choose" => "絵文字は英語か日本語の読み（<code>cat</code>、<code>ねこ</code>）、内蔵の Nerd Font のアイコンは英語の名前（<code>md-rocket</code>）で探す。打った文字が順番どおりに含まれていれば合うので、<code>gthb</code> でも <code>github</code> が見つかる。決定すると1文字をシェルに送る。複数の文字をつないだ絵文字は出ない。",
        .@"glyph.four_corner" => "漢字の四隅の形を表す番号で探す。左上、右上、左下、右下の4桁と、<code>.</code> の後ろの附角を打つ（<code>4051.4</code> で難）。分からない桁は <code>*</code> にする（<code>*12*.4</code>）。後ろの桁は省ける。附角の記録がない漢字は、後ろに並べる。決定すると1文字をシェルに送る。辞書登録などの欄を開いていれば、欄に入る。",
        .@"palette.open" => "文字を打つと、説明と名前の両方から探す。空白で区切ると、すべてを含むものに絞る。最近使ったものが上に出る。",
        .@"palette.assign_key" => "割り当てたいキーを押すと、設定ファイルの <a href=\"config.html#keys.global\"><code>[keys.global]</code></a> に保存する。それまでのキーは外れる。",
        .@"key_capture.clear" => "既定のキーは <code>\"pass\"</code> にして、シェルへ届くようにする。",
        .@"settings.open" => "変えるとすぐ反映し、設定ファイルに保存する。",
        .@"skk.toggle" => "切っている間は、SKK のキーもシェルへ届く。既定のキーはない。",
        .@"skk.enter" => "<a href=\"config.html#skk.egg_like_newline\"><code>skk.egg_like_newline</code></a> が <code>true</code> なら、確定だけする。",
        .@"skk.backspace" => "▼では、末尾の1字を消して確定する。",
        .@"skk.toggle_kana" => "▽では、見出しのかなを入れ替えて確定する。",
        .@"skk.toggle_halfwidth_kana" => "▽では、見出しを半角カナにして確定する。ほかでは、ひらがなと半角カナを切り替える。半角カナの間は <a href=\"#skk.toggle_kana\"><code>skk.toggle_kana</code></a> も同じ働きになる。設定の <a href=\"config.html#skk.jisx0201\"><code>skk.jisx0201</code></a> が <code>true</code> のときだけ使え、そうでなければキーはシェルへ届く。",
        .@"skk.affix" => "▽では接頭辞として変換し、▼では確定して接尾辞の▽を始める。",
        .@"skk.complete" => "個人辞書の見出しから、新しい順に出す。",
        .@"skk.previous_candidate" => "最初の候補で使うと、▽に戻る。",
        .@"skk.delete_candidate" => "消す前に確認する。",
        .@"skk.next_page" => "最後のページで使うと、辞書登録に入る。",
        .@"skk.input_by_code" => "区点（<code>16-1</code>）、JIS か EUC-JP の16進4桁（<code>3021</code>）、<code>U+4E9C</code> の形で入れる。",
        else => null,
    };
}

/// キーの横に添える、短い場面の名前。種類だけで分かるなら null
fn sceneOf(context: Context) ?[]const u8 {
    return switch (context) {
        .global, .confirm, .line_edit, .settings, .palette, .key_capture, .copy_mode => null,
        .scrollback => "履歴を見ている間",
        .@"skk.ascii" => "ascii",
        .@"skk.zenkaku" => "全角英数",
        .@"skk.abbrev" => "abbrev",
        .@"skk.kana" => "■",
        .@"skk.midashi" => "▽",
        .@"skk.henkan" => "▼",
        .@"skk.list" => "候補一覧",
    };
}

fn writeCommands(page: *Page, config: *const Config) !void {
    const w = page.w;
    try w.writeAll(
        \\<p>oretty の操作の一覧。ビルドのときに実装から作っている。</p>
        \\<ul>
        \\<li><span class="tag">パレット</span> の付いたものは、コマンドパレットから探して実行できる
    );
    if (config.keymap.find(.global, .@"palette.open")) |chord| {
        try w.writeAll("（<kbd>");
        try escape(w, try std.fmt.allocPrint(page.arena, "{f}", .{chord}));
        try w.writeAll("</kbd>）");
    }
    try w.writeAll(
        \\。</li>
        \\<li>キーは既定のもの。<a href="config.html#keys">設定で変えられる</a>。</li>
        \\<li>「コマンドパレット」から下の操作は、その場面でだけ使える。<a href="#skk.toggle"><code>skk.toggle</code></a>、<a href="#settings.open"><code>settings.open</code></a>、<a href="#palette.open"><code>palette.open</code></a> は、どの場面にも割り当てられる。</li>
        \\</ul>
        \\
    );
    for (groups) |group| {
        try page.section(group.id, group.title);
        if (std.mem.eql(u8, group.id, "skk")) try w.writeAll("<p>■は変換していないとき、▽は見出しの入力中、▼は変換中。</p>\n");
        try w.writeAll("<div class=\"scroll\"><table class=\"commands\">\n<tr><th>名前</th><th>説明</th><th>既定のキー</th></tr>\n");
        for (std.enums.values(Action)) |action| {
            if (!std.mem.eql(u8, groupOf(action), group.id)) continue;
            const name = @tagName(action);
            try page.entry(name, try page.code(name));
            try w.print("<tr id=\"{s}\"><td><code>{s}</code></td><td>{s}", .{ name, name, action.description() });
            if (action.inPalette()) try w.writeAll(" <span class=\"tag\">パレット</span>");
            if (detail(action)) |text| try w.print("<p class=\"dim\">{s}</p>", .{text});
            try w.writeAll("</td><td>");
            try writeChords(page, config, action);
            try w.writeAll("</td></tr>\n");
        }
        try w.writeAll("</table></div>\n");
    }
}

fn writeNotes(page: *Page) !void {
    const w = page.w;
    try w.writeAll(notes.intro);
    for (notes.sections) |section| {
        try page.section(section.id, section.title);
        try w.writeAll(section.text);
        try w.print("<div class=\"scroll\"><table class=\"notes\">\n<tr><th>{s}</th><th>{s}</th></tr>\n", section.head);
        for (section.rows) |row| try w.print("<tr><td>{s}</td><td>{s}</td></tr>\n", row);
        try w.writeAll("</table></div>\n");
    }
    try page.section("modes", "モード（DECSET）");
    try w.writeAll(notes.modes_text);
    try w.writeAll("<div class=\"scroll\"><table class=\"notes\">\n<tr><th>番号</th><th>働き</th></tr>\n");
    for (notes.modes) |mode| try w.print("<tr><td><code>{d}</code></td><td>{s}</td></tr>\n", mode);
    try w.writeAll("</table></div>\n");
    try w.writeAll(notes.modes_after);
    try page.section("behavior", "端末としての決めごと");
    try w.writeAll(notes.behavior);
}

/// 割り当てられたキーを1行ずつ。同じキーが複数の場面にあれば、まとめる
fn writeChords(page: *Page, config: *const Config, action: Action) !void {
    const w = page.w;
    var found: std.array_hash_map.String(std.ArrayList(Context)) = .empty;
    for (std.enums.values(Context)) |context| {
        var it = config.keymap.iterator(context);
        while (it.next()) |entry| {
            const its = switch (entry.value_ptr.*) {
                .action => |a| a,
                .send_text => Action.send_text,
                .none, .pass => continue,
            };
            if (its != action) continue;
            const key = try std.fmt.allocPrint(page.arena, "{f}", .{entry.key_ptr.*});
            const slot = try found.getOrPut(page.arena, key);
            if (!slot.found_existing) slot.value_ptr.* = .empty;
            try slot.value_ptr.append(page.arena, context);
        }
    }
    for (found.keys(), found.values(), 0..) |key, contexts, i| {
        if (i > 0) try w.writeAll("<br>");
        try w.writeAll("<kbd>");
        try escape(w, key);
        try w.writeAll("</kbd>");
        for (contexts.items) |context| if (sceneOf(context)) |scene| {
            try w.print(" <a class=\"dim\" href=\"config.html#keys.{s}\">{s}</a>", .{ @tagName(context), scene });
        };
    }
}

// ---- JSON Schema ----

const Json = std.json.Stringify;

/// 広く使える draft-07 で書く。tombi と taplo の両方が読める機能だけを使う
fn writeSchema(arena: Allocator, w: *Writer) !void {
    var j: Json = .{ .writer = w, .options = .{ .whitespace = .indent_2 } };
    try j.beginObject();
    try field(&j, "$schema", "http://json-schema.org/draft-07/schema#");
    try field(&j, "$id", config_mod.schema_url);
    try field(&j, "title", "oretty の設定");
    try closedObject(&j);
    var section: []const u8 = "";
    for (std.enums.values(Setting)) |setting| {
        const its = config_mod.sectionOf(setting);
        if (!std.mem.eql(u8, section, its)) {
            if (section.len > 0) try endSection(&j, section);
            section = its;
            try j.objectField(its);
            try j.beginObject();
            try closedObject(&j);
        }
        try j.objectField(config_mod.nameOf(setting));
        try settingSchema(arena, &j, setting);
    }
    try endSection(&j, section);
    try rulesSchema(arena, &j);

    try j.objectField("keys");
    try j.beginObject();
    try field(&j, "description", "キーの割り当て。書いたキーだけが既定を上書きする");
    try closedObject(&j);
    const prefix = "skk.";
    for (std.enums.values(Context)) |context| {
        if (!std.mem.startsWith(u8, @tagName(context), prefix)) try contextSchema(&j, @tagName(context), context);
    }
    try j.objectField("skk");
    try j.beginObject();
    try closedObject(&j);
    for (std.enums.values(Context)) |context| {
        if (std.mem.startsWith(u8, @tagName(context), prefix)) try contextSchema(&j, @tagName(context)[prefix.len..], context);
    }
    for (0..3) |_| { // skk、keys、最上位
        try j.endObject();
        try j.endObject();
    }
    try w.writeByte('\n');
}

fn field(j: *Json, name: []const u8, value: anytype) !void {
    try j.objectField(name);
    try j.write(value);
}

/// 知らない項目を誤りにして、properties を始める
fn closedObject(j: *Json) !void {
    try field(j, "type", "object");
    try field(j, "additionalProperties", false);
    try j.objectField("properties");
    try j.beginObject();
}

fn endSection(j: *Json, section: []const u8) !void {
    if (std.mem.eql(u8, section, "skk")) {
        try j.objectField("romaji");
        try j.beginObject();
        try field(j, "description", "ローマ字からかなへの規則を、既定の表に足すか、上書きする。「入力 = かな」の形で書く");
        try field(j, "type", "object");
        try field(j, "additionalProperties", false);
        try j.objectField("patternProperties");
        try j.beginObject();
        try field(j, std.fmt.comptimePrint("^[!-~]{{1,{d}}}$", .{max_romaji}), .{ .type = "string", .minLength = 1 });
        try j.endObject();
        try j.endObject();
    }
    try j.endObject();
    try j.endObject();
}

fn rulesSchema(arena: Allocator, j: *Json) !void {
    try j.objectField("rules");
    try j.beginObject();
    try field(j, "description", "場所でタブの見た目を変える。上から順に見て、最初に合ったものを使う");
    try field(j, "type", "array");
    try j.objectField("items");
    try j.beginObject();
    try field(j, "anyOf", .{ .{ .required = .{"cwd"} }, .{ .required = .{"host"} }, .{ .required = .{"title"} } });
    try closedObject(j);
    for (std.enums.values(RuleField)) |name| {
        try j.objectField(@tagName(name));
        try j.beginObject();
        try field(j, "description", try markdown(arena, ruleHelp(name)));
        try field(j, "type", "string");
        if (name == .scheme) try field(j, "enum", std.meta.fieldNames(schemes.Name));
        try j.endObject();
    }
    for (0..3) |_| try j.endObject();
}

/// エディタは Markdown として見せる
fn markdown(arena: Allocator, html: []const u8) ![]const u8 {
    const open = try std.mem.replaceOwned(u8, arena, html, "<code>", "`");
    return std.mem.replaceOwned(u8, arena, open, "</code>", "`");
}

fn settingSchema(arena: Allocator, j: *Json, setting: Setting) !void {
    try j.beginObject();
    try field(j, "title", settings.label(setting));
    try field(j, "description", try markdown(arena, help(setting)));
    try field(j, "type", switch (config_mod.defaultOf(setting)) {
        .boolean => "boolean",
        .integer => "integer",
        .number => "number",
        .text, .choice, .color => "string",
        .list => "array",
    });
    switch (config_mod.defaultOf(setting)) {
        .list => try field(j, "items", .{ .type = "string" }),
        .choice => try field(j, "enum", config_mod.choicesOf(setting)),
        .color => try field(j, "pattern", "^(#[0-9A-Fa-f]{6})?$"),
        else => {},
    }
    if (limits(setting)) |l| {
        try field(j, "minimum", l.min);
        try field(j, "maximum", l.max orelse std.math.maxInt(u32));
    }
    switch (setting) {
        .@"skk.candidate_keys" => try field(j, "pattern", "^[!-~]+$"),
        .@"skk.henkan_point_keys" => try field(j, "pattern", "^[A-Z]*$"),
        else => {},
    }
    try j.objectField("default");
    try jsonValue(j, config_mod.defaultOf(setting));
    try j.objectField("examples");
    try j.beginArray();
    try jsonValue(j, example(setting));
    try j.endArray();
    try j.endObject();
}

fn jsonValue(j: *Json, value: Value) !void {
    switch (value) {
        .color => |color| try j.write(if (color) |c| &config_mod.colorText(c) else ""),
        inline else => |v| try j.write(v),
    }
}

/// `Chord.parse` が受け付ける書き方。同じ修飾キーの重なりだけは見逃す
const key_pattern = blk: {
    var names: []const u8 = "";
    for (std.enums.values(Named), 0..) |named, i| names = names ++ (if (i > 0) "|" else "") ++ @tagName(named);
    break :blk "^(?:(?:ctrl|alt|shift|super)\\+)*(?:" ++ names ++ ")$" ++
        "|^[^\\x00-\\x20\\x7f]$" ++
        "|^(?:shift\\+)?(?:ctrl|alt|super)\\+(?:(?:ctrl|alt|shift|super)\\+)*[^\\x00-\\x20\\x7fA-Z]$";
};

fn contextSchema(j: *Json, name: []const u8, context: Context) !void {
    try j.objectField(name);
    try j.beginObject();
    try field(j, "description", contextHelp(context));
    try field(j, "type", "object");
    try field(j, "additionalProperties", false);
    try j.objectField("patternProperties");
    try j.beginObject();
    try j.objectField(key_pattern);
    try j.beginObject();
    try j.objectField("anyOf");
    try j.beginArray();
    // 名前だけ
    try j.beginObject();
    try field(j, "type", "string");
    try actionEnum(j, context, true);
    try j.endObject();
    // { action = "send_text", text = "..." } と { action = "..." }
    try j.write(.{
        .type = "object",
        .additionalProperties = false,
        .required = .{ "action", "text" },
        .properties = .{
            .action = .{ .type = "string", .@"enum" = .{"send_text"} },
            .text = .{ .type = "string", .minLength = 1 },
        },
    });
    try j.beginObject();
    try field(j, "required", .{"action"});
    try closedObject(j);
    try j.objectField("action");
    try j.beginObject();
    try field(j, "type", "string");
    try actionEnum(j, context, false);
    for (0..3) |_| try j.endObject();
    try j.endArray();
    for (0..3) |_| try j.endObject();
}

fn actionEnum(j: *Json, context: Context, special: bool) !void {
    try j.objectField("enum");
    try j.beginArray();
    if (special) for ([_][]const u8{ "none", "pass" }) |name| try j.write(name);
    for (std.enums.values(Action)) |action| {
        if (action != .send_text and action.allowedIn(context)) try j.write(@tagName(action));
    }
    try j.endArray();
}

fn escape(w: *Writer, text: []const u8) !void {
    for (text) |c| switch (c) {
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '&' => try w.writeAll("&amp;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(c),
    };
}

const testing = std.testing;

fn accepts(setting: Setting, value: Value) !bool {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    const text = try Config.edit(testing.allocator, "", setting, value, &problems) orelse return false;
    testing.allocator.free(text);
    return problems.list.items.len == 0;
}

test "例と範囲は、設定が受け付けるものと同じ" {
    for (std.enums.values(Setting)) |setting| {
        errdefer std.debug.print("{s}\n", .{@tagName(setting)});
        try testing.expect(!example(setting).eql(config_mod.defaultOf(setting)));
        try testing.expect(try accepts(setting, example(setting)));
        const number = switch (config_mod.defaultOf(setting)) {
            .integer, .number => true,
            else => false,
        };
        const l = limits(setting) orelse {
            try testing.expect(!number);
            continue;
        };
        const of = struct {
            fn f(s: Setting, n: f64) Value {
                return if (config_mod.defaultOf(s) == .number) .{ .number = n } else .{ .integer = @intFromFloat(n) };
            }
        }.f;
        try testing.expect(try accepts(setting, of(setting, l.min)));
        if (l.min > 0) try testing.expect(!try accepts(setting, of(setting, l.min - 1)));
        try testing.expect(try accepts(setting, of(setting, l.max orelse std.math.maxInt(u32))));
        if (l.max) |max| try testing.expect(!try accepts(setting, of(setting, max + 1)));
    }
}

test "書式の例は警告なしで読める" {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    for ([_][]const u8{ sample, rules_sample }) |text| {
        var config = (try Config.load(testing.allocator, text, &problems)).?;
        defer config.deinit();
        try testing.expectEqual(0, problems.list.items.len);
    }
}

test "全項目と全操作が載り、リンク先がある" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var pages: [3][]const u8 = undefined;
    for (&pages, [_]Kind{ .settings, .commands, .notes }) |*html, kind| {
        var out: Writer.Allocating = .init(a);
        try write(testing.allocator, "0<1", kind, &out.writer);
        html.* = out.written();
        try testing.expect(std.mem.indexOf(u8, html.*, "0&lt;1") != null);
    }
    const has = struct {
        fn f(allocator: Allocator, html: []const u8, id: []const u8) !void {
            errdefer std.debug.print("{s}\n", .{id});
            const text = try std.fmt.allocPrint(allocator, " id=\"{s}\"", .{id});
            // 種類を groups に書き忘れると載らない
            try testing.expectEqual(1, std.mem.count(u8, html, text));
        }
    }.f;
    for (std.enums.values(Setting)) |setting| try has(a, pages[0], @tagName(setting));
    for (std.enums.values(Action)) |action| try has(a, pages[1], @tagName(action));
    try testing.expect(std.mem.indexOf(u8, pages[0], "%APPDATA%\\oretty\\config.toml") != null);
    try testing.expect(std.mem.indexOf(u8, pages[0], "~/.config/oretty/config.toml") != null);
    for (pages, 0..) |html, own| {
        var links = std.mem.splitSequence(u8, html, "href=\"");
        _ = links.next();
        while (links.next()) |rest| {
            const link = rest[0..std.mem.indexOfScalar(u8, rest, '"').?];
            const hash = std.mem.indexOfScalar(u8, link, '#') orelse continue;
            const names = [_][]const u8{ "config.html", "commands.html", "notes.html" };
            const target = if (hash == 0) own else for (names, 0..) |name, i| {
                if (std.mem.eql(u8, link[0..hash], name)) break i;
            } else continue;
            try has(a, pages[target], link[hash + 1 ..]);
        }
    }
}

test "JSON Schema に全項目と全場面が載る" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeSchema(arena.allocator(), &out.writer);
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), out.written(), .{});
    const sections = root.object.get("properties").?.object;
    for (std.enums.values(Setting)) |setting| {
        const section = sections.get(config_mod.sectionOf(setting)).?.object.get("properties").?.object;
        try testing.expect(section.get(config_mod.nameOf(setting)).?.object.get("default") != null);
    }
    try testing.expect(sections.get("skk").?.object.get("properties").?.object.get("romaji") != null);
    const keys = sections.get("keys").?.object.get("properties").?.object;
    const skk = keys.get("skk").?.object.get("properties").?.object;
    try testing.expectEqual(std.enums.values(Context).len, keys.count() - 1 + skk.count());
}
