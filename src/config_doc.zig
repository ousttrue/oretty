//! 設定ファイルの説明（HTML）と、エディタ用の JSON Schema を作る。`zig build config-doc` で動かす。
//!
//! 項目、型、既定値、キー、Action は実装から取る。ここに書くのは説明の文だけ。
//! 引数: 版 HTML の出力先 JSON Schema の出力先

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const config_mod = @import("app/config.zig");
const Config = config_mod.Config;
const Setting = config_mod.Setting;
const Value = config_mod.Value;
const Problems = @import("app/problems.zig").Problems;
const Context = @import("app/action.zig").Context;
const Action = @import("app/action.zig").Action;
const Named = @import("app/keymap.zig").Named;
const settings = @import("app/settings.zig");
const max_romaji = @import("skk/romaji.zig").max_input;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.Usage;
    var out: Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try write(init.gpa, args[1], &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = out.written() });
    out.clearRetainingCapacity();
    try writeSchema(init.arena.allocator(), &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = out.written() });
}

/// 説明。`<code>` だけを使った HTML で書く
fn help(setting: Setting) []const u8 {
    return switch (setting) {
        .@"font.family" => "文字に使う等幅フォントの名前。セルの大きさもこのフォントで決まる。空なら環境の既定の等幅フォントを使う。Windows では英語の家族名で書く（例: <code>HackGen Console NF</code>）。",
        .@"font.fallback" => "<code>font.family</code> にない文字を探すフォント。前にあるものを優先する。ここにもなければ、環境の日本語フォント、内蔵のアイコン、絵文字用フォントの順に探す。",
        .@"font.size" => "文字の大きさ（ポイント）。キーで一時的に変えた大きさは保存しない。",
        .@"font.color_emoji" => "全角の絵文字を色付きで出す。<code>false</code> なら白黒で出す。白黒の字形がない絵文字は色付きになる。",
        .@"terminal.shell" => "起動するコマンド。空なら Windows は PowerShell、Linux は <code>$SHELL</code>。絶対パスか、PATH から探せる名前で書く。作業フォルダからは探さない。次に開くタブから効く。",
        .@"terminal.scrollback" => "さかのぼれる履歴の行数。0 なら残さない。次に開くタブから効く。",
        .@"terminal.ambiguous_width" => "<code>…</code> や <code>○</code> のような、幅が決まっていない文字を何セルで出すか。2 にすると Nerd Font のアイコンも2セルになる。Windows では同梱の ConPTY が要る。次に開くタブから効く。",
        .@"skk.dictionaries" => "SKK のシステム辞書。前にあるものを優先する。UTF-8 と EUC-JP を読める。先頭の <code>~</code> はホームフォルダになる。Windows でも区切りは <code>/</code> で書ける。",
        .@"skk.egg_like_newline" => "<code>true</code> なら、変換中の Enter は確定だけをして、改行を送らない。",
        .@"skk.delete_implies_kakutei" => "<code>true</code> なら、▼での Backspace は、末尾の1字を消して確定する。",
        .@"skk.auto_start_henkan" => "<code>true</code> なら、▽で「を」「、」「。」「」」などを打つと、自動で変換を始める。",
        .@"skk.show_candidates_nth" => "何番目の候補から一覧で出すか。それまでは1つずつ出す。",
        .@"skk.candidate_keys" => "一覧で候補を選ぶキー。並べた文字数が1ページの候補の数になる。空白を除く半角の文字を、重ならないように並べる。大文字と小文字は区別しない。",
        .@"skk.henkan_point_keys" => "▽や送り仮名を始める大文字。A から Z を、重ならないように並べる。",
        .@"skk.kutouten" => "<code>.</code> と <code>,</code> で入る句読点。",
        .@"skk.jisx0201" => "半角カナへの切り替え。まだ使えない。",
    };
}

/// 例に出す値。既定と違うもの
fn example(setting: Setting) Value {
    return switch (setting) {
        .@"font.family" => .{ .text = "HackGen Console NF" },
        .@"font.fallback" => .{ .list = &.{ "BIZ UDGothic", "MS Gothic" } },
        .@"font.size" => .{ .number = 14 },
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

const Limits = struct { min: u32, max: ?u32 };

/// 数の項目に書ける範囲。`Config` の検査と同じことを、テストで確かめている
fn limits(setting: Setting) ?Limits {
    return switch (setting) {
        .@"font.size" => .{ .min = 4, .max = 200 },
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
        .palette => "コマンドパレット。文字の編集と決定は <code>line_edit</code>",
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
        .list => "文字列の配列",
        .choice => "文字列（決まった中から選ぶ）",
    };
}

fn write(gpa: Allocator, version: []const u8, w: *Writer) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    var config = (try Config.load(gpa, "", &problems)).?;
    defer config.deinit();

    try w.writeAll(
        \\<!DOCTYPE html>
        \\<html lang="ja">
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width, initial-scale=1">
        \\<title>oretty の設定</title>
        \\<link rel="icon" href="favicon.ico">
        \\<style>
        \\:root { color-scheme: light dark; }
        \\body { max-width: 52rem; margin: 3rem auto; padding: 0 1rem; font-family: system-ui, sans-serif; line-height: 1.7; }
        \\table { border-collapse: collapse; }
        \\th, td { padding: .2rem 1rem .2rem 0; text-align: left; vertical-align: top; }
        \\tr + tr { border-top: 1px solid #8884; }
        \\code, pre { font-family: ui-monospace, monospace; }
        \\code, pre { background: #8882; border-radius: .2rem; }
        \\code { padding: 0 .2rem; overflow-wrap: anywhere; }
        \\pre { padding: .6rem 1rem; overflow-x: auto; }
        \\pre code { background: none; padding: 0; }
        \\h3 { margin-top: 2rem; }
        \\</style>
        \\<p><a href="./">oretty</a></p>
        \\<h1>設定</h1>
        \\
    );
    try w.writeAll("<p>oretty ");
    try escape(w, version);
    try w.writeAll(
        \\ の設定ファイルの説明。ビルドのときに実装から作っている。</p>
        \\<ul>
        \\<li><a href="#place">場所</a></li>
        \\<li><a href="#format">書式</a></li>
        \\<li><a href="#items">項目</a></li>
        \\<li><a href="#keys">キーの割り当て</a></li>
        \\</ul>
        \\<h2 id="place">場所</h2>
        \\<table>
        \\<tr><th></th><th>Windows</th><th>Linux</th></tr>
        \\
    );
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
        \\</table>
        \\<p>Linux で <code>XDG_CONFIG_HOME</code> や <code>XDG_DATA_HOME</code> があれば、<code>~/.config</code> や <code>~/.local/share</code> の代わりに使う。</p>
        \\<ul>
        \\<li><code>oretty --init</code> で、全項目をコメントにした設定ファイルを作る。すでにあれば書き換えない。</li>
        \\<li><code>oretty --dump-config</code> で、今の設定を既定値も含めてすべて書き出す。</li>
        \\
    );
    if (config.keymap.find(.global, .@"settings.open")) |chord| {
        const key = try std.fmt.allocPrint(arena, "{f}", .{chord});
        try w.writeAll("<li><code>");
        try escape(w, key);
        try w.writeAll("</code> で開く設定画面からも変えられる（キーの割り当てと <code>[skk.romaji]</code> を除く）。</li>\n");
    }
    try w.writeAll(
        \\</ul>
        \\<h2 id="format">書式</h2>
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
        \\<h3 id="schema">エディタの補完と検査</h3>
        \\<p>ファイルの先頭に次の行を書き、その下を1行空けると、<a href="https://tombi-toml.github.io/tombi/">tombi</a> や <a href="https://taplo.tamasfe.dev/">taplo</a>（VS Code の Even Better TOML）で、項目の補完、説明、誤りの表示が使える。<code>oretty --init</code> で作ったファイルには入っている。</p>
        \\<pre><code>#:schema
    );
    try w.writeAll(" " ++ config_mod.schema_url ++ "</code></pre>\n");
    try w.writeAll(
        \\<p>スキーマは最新のビルドのもの。重なったキーなど、oretty でしか見つからない誤りもある。</p>
        \\<h2 id="items">項目</h2>
        \\
    );

    var section: []const u8 = "";
    for (std.enums.values(Setting)) |setting| {
        if (!std.mem.eql(u8, section, config_mod.sectionOf(setting))) {
            section = config_mod.sectionOf(setting);
            try w.print("<h3 id=\"{s}\"><code>[{s}]</code></h3>\n", .{ section, section });
        }
        try writeSetting(w, &config, setting);
    }
    try w.print(
        \\<h3 id="skk.romaji"><code>[skk.romaji]</code></h3>
        \\<p>ローマ字からかなへの規則を、既定の表に足すか、上書きする。「入力 = かな」の形で書く。入力は空白を除く半角の文字で {d} 文字まで。</p>
        \\<pre><code>[skk.romaji]
        \\"z." = "…"</code></pre>
        \\
    , .{max_romaji});
    try writeKeys(arena, w, &config);
    try w.writeAll("</html>\n");
}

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

fn writeSetting(w: *Writer, config: *const Config, setting: Setting) !void {
    const value = config.get(setting);
    try w.print("<h4 id=\"{s}\"><code>{s}</code> {s}</h4>\n<p>{s}</p>\n<table>\n", .{ @tagName(setting), config_mod.nameOf(setting), settings.label(setting), help(setting) });
    try w.print("<tr><td>型</td><td>{s}", .{typeName(value)});
    if (limits(setting)) |l| {
        try w.print("。{d} ", .{l.min});
        if (l.max) |max| try w.print("から {d} まで", .{max}) else try w.writeAll("以上");
    }
    try w.writeAll("</td></tr>\n");
    if (value == .choice) {
        try w.writeAll("<tr><td>選択肢</td><td>");
        for (Value.choices, 0..) |choice, i| {
            if (i > 0) try w.writeAll("、");
            try w.print("<code>\"{s}\"</code>（{s}）", .{ choice, settings.choiceLabel(choice) });
        }
        try w.writeAll("</td></tr>\n");
    }
    for ([_]struct { []const u8, Value }{ .{ "既定", value }, .{ "例", example(setting) } }) |row| {
        var buf: [1024]u8 = undefined;
        var text: Writer = .fixed(&buf);
        try config_mod.writeValue(&text, row[1]);
        try w.print("<tr><td>{s}</td><td><code>", .{row[0]});
        try escape(w, text.buffered());
        try w.writeAll("</code></td></tr>\n");
    }
    try w.writeAll("</table>\n");
}

fn writeKeys(arena: Allocator, w: *Writer, config: *const Config) !void {
    try w.writeAll(
        \\<h2 id="keys">キーの割り当て</h2>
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
        \\<table>
        \\<tr><td><code>none</code></td><td>キーを無視する</td></tr>
        \\<tr><td><code>pass</code></td><td>ほかの場面を探さず、シェルへ送る</td></tr>
        \\
    );
    for (std.enums.values(Action)) |action| try w.print("<tr><td><code>{s}</code></td><td>{s}</td></tr>\n", .{ @tagName(action), action.description() });
    try w.writeAll(
        \\</table>
        \\<p><code>skk.</code> <code>confirm.</code> <code>line_edit.</code> <code>settings.</code> <code>palette.</code> で始まる操作は、その場面でだけ使える。<code>skk.toggle</code>、<code>settings.open</code>、<code>palette.open</code> は、どこでも使える。</p>
        \\<h3>場面と既定のキー</h3>
        \\<p>上にある場面から順に探す。</p>
        \\
    );
    for (std.enums.values(Context)) |context| {
        try w.print("<h4 id=\"keys.{s}\"><code>[keys.{s}]</code> {s}</h4>\n<table>\n", .{ @tagName(context), @tagName(context), contextHelp(context) });
        var it = config.keymap.iterator(context);
        while (it.next()) |entry| {
            try w.writeAll("<tr><td><code>");
            try escape(w, try std.fmt.allocPrint(arena, "{f}", .{entry.key_ptr.*}));
            try w.writeAll("</code></td><td><code>");
            const name, const text = switch (entry.value_ptr.*) {
                .action => |action| .{ @tagName(action), action.description() },
                .send_text => |sent| .{ "send_text", try std.fmt.allocPrint(arena, "「{f}」を送る", .{std.zig.fmtString(sent)}) },
                .none => .{ "none", "キーを無視する" },
                .pass => .{ "pass", "シェルへ送る" },
            };
            try w.print("{s}</code></td><td>", .{name});
            try escape(w, text);
            try w.writeAll("</td></tr>\n");
        }
        try w.writeAll("</table>\n");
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

fn settingSchema(arena: Allocator, j: *Json, setting: Setting) !void {
    try j.beginObject();
    try field(j, "title", settings.label(setting));
    // エディタは Markdown として見せる
    const open = try std.mem.replaceOwned(u8, arena, help(setting), "<code>", "`");
    try field(j, "description", try std.mem.replaceOwned(u8, arena, open, "</code>", "`"));
    try field(j, "type", switch (config_mod.defaultOf(setting)) {
        .boolean => "boolean",
        .integer => "integer",
        .number => "number",
        .text, .choice => "string",
        .list => "array",
    });
    switch (config_mod.defaultOf(setting)) {
        .list => try field(j, "items", .{ .type = "string" }),
        .choice => try field(j, "enum", Value.choices),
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
            fn f(s: Setting, n: u32) Value {
                return if (config_mod.defaultOf(s) == .number) .{ .number = @floatFromInt(n) } else .{ .integer = n };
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
    var config = (try Config.load(testing.allocator, sample, &problems)).?;
    defer config.deinit();
    try testing.expectEqual(0, problems.list.items.len);
}

test "全項目と全操作が載る" {
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try write(testing.allocator, "0<1", &out.writer);
    const html = out.written();
    var buf: [128]u8 = undefined;
    for (std.enums.values(Setting)) |setting| {
        try testing.expect(std.mem.indexOf(u8, html, try std.fmt.bufPrint(&buf, "id=\"{s}\"", .{@tagName(setting)})) != null);
    }
    for (std.enums.values(Action)) |action| {
        try testing.expect(std.mem.indexOf(u8, html, try std.fmt.bufPrint(&buf, "<code>{s}</code>", .{@tagName(action)})) != null);
    }
    try testing.expect(std.mem.indexOf(u8, html, "0&lt;1") != null);
    try testing.expect(std.mem.indexOf(u8, html, "%APPDATA%\\oretty\\config.toml") != null);
    try testing.expect(std.mem.indexOf(u8, html, "~/.config/oretty/config.toml") != null);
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
