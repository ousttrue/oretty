//! config.toml の読み書き。
//!
//! 項目は下の `Font` `Terminal` `Skk` に足すだけでよい。名前、型、既定値はフィールドから取り、
//! 読み取り、知らない項目の検出、`--dump-config` の出力はすべてそこから作る。
//! 型だけで表せない制限は `validate` に書く。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const toml = @import("toml.zig");
const Problems = @import("problems.zig").Problems;
const Context = @import("action.zig").Context;
const Keymap = @import("keymap.zig").Keymap;
const Chord = @import("keymap.zig").Chord;
const Binding = @import("keymap.zig").Binding;
const Action = @import("action.zig").Action;
const romaji = @import("../skk/romaji.zig");
const schemes = @import("schemes.zig");
const rules_mod = @import("rules.zig");

/// エディタの言語サーバーが読む JSON Schema。`config_doc.zig` が作る
pub const schema_url = "https://ousttrue.github.io/oretty/config.schema.json";

/// 間違えて巨大なファイルを置いても読み込まないための上限
const max_file_size = 1024 * 1024;

pub const Font = struct {
    /// 空なら環境の既定の等幅
    family: []const u8 = "",
    fallback: []const []const u8 = &.{},
    size: f64 = 12.0,
    /// 行の高さ。フォントの本来の高さに掛ける
    line_height: f64 = 1.0,
    /// 右隣が空白のときの、アイコンの大きさ。1セルに収めた大きさに掛ける
    icon_scale: f64 = 1.3,
    /// 絵文字を色付きで出す。フォントに色のデータがなければ白黒になる
    color_emoji: bool = true,
};

/// ペインの端と文字の間の余白。拡大率が1のときの画素数
pub const Padding = struct {
    left: u32 = 2,
    top: u32 = 2,
    right: u32 = 2,
    bottom: u32 = 2,

    pub const max = 500;
};

pub const Rgb = schemes.Rgb;

/// 色は TOML では `"#rrggbb"`。null は空文字列で、scheme の色を使う
pub const Colors = struct {
    scheme: schemes.Name = .oretty,
    foreground: ?Rgb = null,
    background: ?Rgb = null,
    selection: ?Rgb = null,
    search: ?Rgb = null,
    // ここから16個は ANSI の番号の順
    black: ?Rgb = null,
    red: ?Rgb = null,
    green: ?Rgb = null,
    yellow: ?Rgb = null,
    blue: ?Rgb = null,
    magenta: ?Rgb = null,
    cyan: ?Rgb = null,
    white: ?Rgb = null,
    bright_black: ?Rgb = null,
    bright_red: ?Rgb = null,
    bright_green: ?Rgb = null,
    bright_yellow: ?Rgb = null,
    bright_blue: ?Rgb = null,
    bright_magenta: ?Rgb = null,
    bright_cyan: ?Rgb = null,
    bright_white: ?Rgb = null,

    const ansi_names = blk: {
        const all = std.meta.fieldNames(Colors);
        break :blk all[all.len - 16 ..][0..16];
    };

    /// 実際に使う色
    pub fn resolve(self: *const Colors) schemes.Scheme {
        var out = schemes.get(self.scheme);
        inline for (.{ "foreground", "background", "selection", "search" }) |name| {
            if (@field(self, name)) |c| @field(out, name) = c;
        }
        inline for (ansi_names, &out.ansi) |name, *slot| if (@field(self, name)) |c| {
            slot.* = c;
        };
        return out;
    }
};

pub fn parseColor(text: []const u8) ?Rgb {
    if (text.len != 7 or text[0] != '#') return null;
    var out: Rgb = undefined;
    // parseInt は符号や `_` も読むので、1文字ずつ見る
    for (&out, 0..) |*c, i| {
        const high = std.fmt.charToDigit(text[1 + i * 2], 16) catch return null;
        const low = std.fmt.charToDigit(text[2 + i * 2], 16) catch return null;
        c.* = high * 16 + low;
    }
    return out;
}

pub fn colorText(color: Rgb) [7]u8 {
    return ("#" ++ std.fmt.bytesToHex(color, .lower)).*;
}

pub const Terminal = struct {
    /// 空なら $SHELL / PowerShell
    shell: []const u8 = "",
    /// 行数。0 なら履歴を残さない
    scrollback: u32 = 10000,
    ambiguous_width: u32 = 1,
    /// アプリがクリップボードに書き込むのを許す（OSC 52）
    clipboard_write: bool = true,
};

pub const Skk = struct {
    /// 先頭の `~` は展開せずに持つ。使う側で `expandHome` を通す
    dictionaries: []const []const u8 = &.{"~/.skk/SKK-JISYO.L"},
    egg_like_newline: bool = false,
    delete_implies_kakutei: bool = true,
    auto_start_henkan: bool = true,
    show_candidates_nth: u32 = 5,
    candidate_keys: []const u8 = "asdfjkl",
    henkan_point_keys: []const u8 = "ABCDEFGHIJKMNOPRSTUVWYZ",
    kutouten: Kutouten = .jp,
    jisx0201: bool = false,
    /// 既定の表に追加・上書きする分だけ。TOML では `[skk.romaji]` になるので最後に置く
    romaji: []const Romaji = &.{},
};

pub const Kutouten = romaji.Kutouten;
pub const Romaji = romaji.UserRule;

/// `[keys]` を除く、最上位のテーブル。`Config` のフィールド名と同じ。
const sections = [_][:0]const u8{ "font", "padding", "colors", "terminal", "skk" };

pub const Config = struct {
    arena: std.heap.ArenaAllocator,
    font: Font = .{},
    padding: Padding = .{},
    colors: Colors = .{},
    terminal: Terminal = .{},
    skk: Skk = .{},
    /// タブの見た目を、いる場所で変える。設定画面では変えられない
    rules: []const rules_mod.Rule = &.{},
    keymap: Keymap,

    /// 誤りがあれば null を返す。呼び出し側は直前の設定を使い続ける。
    /// 警告だけなら設定を返す。どちらも内容は `problems` に入る。
    /// 空の `source` は必ず成功し、既定値になる。結果は `source` を参照しない。
    pub fn load(gpa: Allocator, source: []const u8, problems: *Problems) Allocator.Error!?Config {
        var diag: toml.Diagnostic = .{};
        var doc = toml.parse(gpa, source, &diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidToml => {
                try problems.add(.err, diag.line, "{d} 桁目: {s}", .{ diag.column, diag.message });
                return null;
            },
        };
        defer doc.deinit();

        var self: Config = .{ .arena = .init(gpa), .keymap = try .load(gpa, doc.root, problems) };
        errdefer self.deinit();

        var it = doc.root.entries.iterator();
        while (it.next()) |entry| {
            const name = entry.key_ptr.*;
            const value = entry.value_ptr.*;
            if (std.mem.eql(u8, name, "keys")) continue; // Keymap が読んだ
            if (std.mem.eql(u8, name, "rules")) {
                self.rules = try rules_mod.read(self.arena.allocator(), value, problems);
                continue;
            }
            inline for (sections) |section| {
                if (std.mem.eql(u8, name, section)) {
                    try readSection(self.arena.allocator(), section, value, &@field(self, section), problems);
                    break;
                }
            } else try problems.add(.err, value.line, "知らない項目です: {s}", .{name});
        }
        try self.validate(doc.root, problems);

        if (problems.hasErrors()) {
            self.deinit();
            return null;
        }
        return self;
    }

    /// ファイルがなければ既定値。読めないときは誤りとして扱う。
    pub fn loadFile(gpa: Allocator, io: std.Io, path: []const u8, problems: *Problems) Allocator.Error!?Config {
        const source = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_file_size)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => return load(gpa, "", problems),
            else => {
                try problems.add(.err, 0, "{s} を読めません: {s}", .{ path, @errorName(err) });
                return null;
            },
        };
        defer gpa.free(source);
        return load(gpa, source, problems);
    }

    pub fn deinit(self: *Config) void {
        self.keymap.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    /// 既定値を含む全項目を書く。読み直すと同じ設定になる。
    pub fn writeToml(self: *const Config, writer: *Writer) Writer.Error!void {
        inline for (sections) |section| {
            try writer.print("[{s}]\n", .{section});
            const values = @field(self, section);
            inline for (comptime std.meta.fieldNames(@TypeOf(values))) |name| {
                try writeField(writer, section, name, @field(values, name));
            }
            try writer.writeByte('\n');
        }
        try rules_mod.writeToml(self.rules, writer);
        try self.keymap.writeToml(writer);
    }

    /// `setting` の今の値。設定と同じ間だけ有効
    pub fn get(self: *const Config, setting: Setting) Value {
        @setEvalBranchQuota(10_000);
        switch (setting) {
            inline else => |s| return valueOf(@field(@field(self, sectionOf(s)), nameOf(s))),
        }
    }

    /// `value` は写さずに持つ。種類が合わなければ何もしない
    fn put(self: *Config, setting: Setting, value: Value) void {
        @setEvalBranchQuota(10_000);
        switch (setting) {
            inline else => |s| {
                const field = &@field(@field(self, sectionOf(s)), nameOf(s));
                const tag = @tagName(comptime std.meta.activeTag(valueOf(@as(@TypeOf(field.*), defaultField(s)))));
                if (!std.mem.eql(u8, @tagName(value), tag)) return;
                const new = @field(value, tag);
                field.* = if (@typeInfo(@TypeOf(field.*)) == .@"enum") std.meta.stringToEnum(@TypeOf(field.*), new) orelse return else new;
            },
        }
    }

    /// 設定ファイルの中身 `source` のうち、1つの項目だけを変えたものを返す。ほかの部分は、コメントも含めて残す。
    /// 既定値にするときは、できれば行ごと消す。値をそのまま書くと、後で既定値を変えても効かなくなるため。
    /// 変えた後に読み直して、狙いどおりでなければ null。理由は `problems` に入る
    pub fn edit(gpa: Allocator, source: []const u8, setting: Setting, value: Value, problems: *Problems) Allocator.Error!?[]u8 {
        var expected = try load(gpa, source, problems) orelse return null;
        defer expected.deinit();
        // 元からある警告は、この変更とは関係がない
        problems.clear();
        expected.put(setting, value);
        const wanted = try expected.toText(gpa);
        defer gpa.free(wanted);

        const text = try rewrite(gpa, source, setting, value);
        var done = false;
        defer if (!done) gpa.free(text);
        var result = try load(gpa, text, problems) orelse return null;
        defer result.deinit();
        const got = try result.toText(gpa);
        defer gpa.free(got);
        if (!std.mem.eql(u8, wanted, got)) {
            try problems.add(.err, 0, "この書き方の設定ファイルは、ここからは変えられません", .{});
            return null;
        }
        done = true;
        return text;
    }

    /// `[keys.global]` で、action のキーを chord だけにした `source` を返す。chord が null なら、すべて外す。
    /// 既定にないキーは行ごと消し、既定のキーは `"pass"` にしてシェルへ届くようにする。null の意味は `edit` と同じ
    pub fn editKey(gpa: Allocator, source: []const u8, action: Action, chord: ?Chord, problems: *Problems) Allocator.Error!?[]u8 {
        var expected = try load(gpa, source, problems) orelse return null;
        defer expected.deinit();
        problems.clear();
        var defaults: Keymap = try .load(gpa, null, problems);
        defer defaults.deinit();

        var changed: std.array_hash_map.Auto(Chord, void) = .empty;
        defer changed.deinit(gpa);
        var it = expected.keymap.iterator(.global);
        while (it.next()) |entry| {
            if (entry.value_ptr.* == .action and entry.value_ptr.action == action) try changed.put(gpa, entry.key_ptr.*, {});
        }
        if (chord) |c| try changed.put(gpa, c, {});

        var text = try gpa.dupe(u8, source);
        var done = false;
        defer if (!done) gpa.free(text);
        for (changed.keys()) |c| {
            const usual = defaults.get(.global, c);
            const its_default = if (usual) |b| b == .action and b.action == action else false;
            const wanted: Binding = if (chord != null and std.meta.eql(chord.?, c))
                .{ .action = action }
            else if (its_default) .pass else usual orelse .pass;
            const remove = if (usual) |u| u.eql(wanted) else wanted == .pass;
            const next = try rewriteKey(gpa, text, c, wanted, remove);
            gpa.free(text);
            text = next;
            try expected.keymap.put(.global, c, wanted);
        }
        var result = try load(gpa, text, problems) orelse return null;
        defer result.deinit();
        const right = expected.keymap.sameAs(&result.keymap);
        // キーのほかは、変わっていないこと
        var rest = result;
        rest.keymap = expected.keymap;
        const a = try expected.toText(gpa);
        defer gpa.free(a);
        const b = try rest.toText(gpa);
        defer gpa.free(b);
        if (!right or !std.mem.eql(u8, a, b)) {
            try problems.add(.err, 0, "この書き方の設定ファイルは、ここからは変えられません", .{});
            return null;
        }
        done = true;
        return text;
    }

    pub const Edit = union(enum) {
        setting: struct { Setting, Value },
        key: struct { Action, ?Chord },
    };

    /// `edit` か `editKey` の結果をファイルに書く。ファイルがなければ作る。false なら、理由が `problems` に入っている
    pub fn editFile(gpa: Allocator, io: std.Io, path: []const u8, wanted: Edit, problems: *Problems) !bool {
        const cwd = std.Io.Dir.cwd();
        // シンボリックリンクなら、リンクを残して先のファイルを置き換える
        const target = cwd.realPathFileAlloc(io, path, gpa) catch |err| switch (err) {
            error.FileNotFound => try gpa.dupeSentinel(u8, path, 0),
            else => |e| return e,
        };
        defer gpa.free(target);
        const source = cwd.readFileAlloc(io, target, gpa, .limited(max_file_size)) catch |err| switch (err) {
            error.FileNotFound => try gpa.dupe(u8, ""),
            else => |e| return e,
        };
        defer gpa.free(source);
        const text = switch (wanted) {
            .setting => |e| try edit(gpa, source, e[0], e[1], problems),
            .key => |e| try editKey(gpa, source, e[0], e[1], problems),
        } orelse return false;
        defer gpa.free(text);
        if (std.mem.eql(u8, source, text)) return true;

        // 利用者が絞った読み取り権限を、置き換えで緩めない
        const permissions: std.Io.File.Permissions = if (@import("builtin").os.tag == .windows)
            .default_file
        else if (cwd.statFile(io, target, .{})) |stat| stat.permissions else |err| switch (err) {
            error.FileNotFound => .default_file,
            else => |e| return e,
        };
        var atomic = try cwd.createFileAtomic(io, target, .{ .make_path = true, .replace = true, .permissions = permissions });
        defer atomic.deinit(io);
        try atomic.file.writeStreamingAll(io, text);
        try atomic.file.sync(io);
        try atomic.replace(io);
        return true;
    }

    fn toText(self: *const Config, gpa: Allocator) Allocator.Error![]u8 {
        var out: Writer.Allocating = .init(gpa);
        defer out.deinit();
        self.writeToml(&out.writer) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    fn validate(self: *const Config, root: *const toml.Table, problems: *Problems) Allocator.Error!void {
        // NaN も弾けるように、範囲内であることの否定で書く
        if (!(self.font.size >= 4 and self.font.size <= 200)) {
            try problems.add(.err, lineOf(root, &.{ "font", "size" }), "font.size は 4 から 200 までです", .{});
        }
        if (!(self.font.line_height >= 0.5 and self.font.line_height <= 3)) {
            try problems.add(.err, lineOf(root, &.{ "font", "line_height" }), "font.line_height は 0.5 から 3 までです", .{});
        }
        if (!(self.font.icon_scale >= 1 and self.font.icon_scale <= 2)) {
            try problems.add(.err, lineOf(root, &.{ "font", "icon_scale" }), "font.icon_scale は 1 から 2 までです", .{});
        }
        inline for (comptime std.meta.fieldNames(Padding)) |name| {
            if (@field(self.padding, name) > Padding.max) {
                try problems.add(.err, lineOf(root, &.{ "padding", name }), "padding.{s} は {d} までです", .{ name, Padding.max });
            }
        }
        if (self.terminal.scrollback > 1_000_000) {
            try problems.add(.err, lineOf(root, &.{ "terminal", "scrollback" }), "terminal.scrollback は 1000000 までです", .{});
        }
        if (self.terminal.ambiguous_width != 1 and self.terminal.ambiguous_width != 2) {
            try problems.add(.err, lineOf(root, &.{ "terminal", "ambiguous_width" }), "terminal.ambiguous_width は 1 か 2 です", .{});
        }
        if (self.skk.show_candidates_nth == 0) {
            try problems.add(.err, lineOf(root, &.{ "skk", "show_candidates_nth" }), "skk.show_candidates_nth は 1 以上です", .{});
        }
        for (self.skk.romaji) |rule| {
            const line = lineOf(root, &.{ "skk", "romaji", rule.input });
            if (rule.input.len == 0 or !isPrintableAscii(rule.input)) {
                try problems.add(.err, line, "skk.romaji のキーは空白を除く半角の文字で書きます", .{});
            }
            if (rule.input.len > romaji.max_input) {
                try problems.add(.err, line, "skk.romaji のキーは {d} 文字までです", .{romaji.max_input});
            }
            if (rule.output.len == 0) {
                try problems.add(.err, line, "skk.romaji の \"{s}\" に対応する文字がありません", .{rule.input});
            }
        }
        if (self.skk.candidate_keys.len == 0) {
            try problems.add(.err, lineOf(root, &.{ "skk", "candidate_keys" }), "skk.candidate_keys が空です", .{});
        }
        for (self.skk.henkan_point_keys) |c| if (!std.ascii.isUpper(c)) {
            try problems.add(.err, lineOf(root, &.{ "skk", "henkan_point_keys" }), "skk.henkan_point_keys は A から Z で書きます", .{});
            break;
        };
        // 候補の選択キーは大文字でも効くので、大文字と小文字を同じとみなす
        try self.validateKeySet(root, "candidate_keys", self.skk.candidate_keys, true, .@"skk.list", problems);
        try self.validateKeySet(root, "henkan_point_keys", self.skk.henkan_point_keys, false, .@"skk.kana", problems);
    }

    /// 1文字ずつが独立したキーになる項目を調べる。
    fn validateKeySet(
        self: *const Config,
        root: *const toml.Table,
        comptime name: []const u8,
        keys: []const u8,
        ignore_case: bool,
        context: Context,
        problems: *Problems,
    ) Allocator.Error!void {
        const line = lineOf(root, &.{ "skk", name });
        if (!isPrintableAscii(keys)) {
            return problems.add(.err, line, "skk." ++ name ++ " は空白を除く半角の文字で書きます", .{});
        }
        for (keys, 0..) |c, i| {
            for (keys[0..i]) |other| {
                if (c == other or (ignore_case and std.ascii.toLower(c) == std.ascii.toLower(other))) {
                    try problems.add(.err, line, "skk." ++ name ++ " に同じ文字が重なっています: {c}", .{c});
                }
            }
            if (self.keymap.get(context, .fromChar(c)) != null) {
                try problems.add(
                    .warning,
                    line,
                    "skk." ++ name ++ " の {c} は [keys.{s}] にもあり、そちらが優先されます",
                    .{ c, @tagName(context) },
                );
            }
        }
    }
};

/// 値を1つ持つ項目。名前は「font.size」の形。`[skk.romaji]` は表なので入らない
pub const Setting = blk: {
    var names: []const []const u8 = &.{};
    for (sections) |section| {
        const T = @FieldType(Config, section);
        for (std.meta.fieldNames(T)) |name| {
            if (@FieldType(T, name) != []const Romaji) names = names ++ .{section ++ "." ++ name};
        }
    }
    break :blk @Enum(u8, .exhaustive, names, &std.simd.iota(u8, names.len));
};

pub fn sectionOf(setting: Setting) []const u8 {
    const tag = @tagName(setting);
    return tag[0..std.mem.indexOfScalar(u8, tag, '.').?];
}

pub fn nameOf(setting: Setting) []const u8 {
    return @tagName(setting)[sectionOf(setting).len + 1 ..];
}

fn defaultField(comptime setting: Setting) @FieldType(@FieldType(Config, sectionOf(setting)), nameOf(setting)) {
    return @field(@FieldType(Config, sectionOf(setting)){}, nameOf(setting));
}

pub fn defaultOf(setting: Setting) Value {
    @setEvalBranchQuota(10_000);
    switch (setting) {
        inline else => |s| return valueOf(comptime defaultField(s)),
    }
}

/// 選択肢の項目で選べるもの。ほかの項目なら空
pub fn choicesOf(setting: Setting) []const []const u8 {
    return switch (setting) {
        .@"skk.kutouten" => std.meta.fieldNames(Kutouten),
        .@"colors.scheme" => std.meta.fieldNames(schemes.Name),
        else => &.{},
    };
}

/// 設定の値。文字列は持ち主の設定が持つ
pub const Value = union(enum) {
    boolean: bool,
    integer: u32,
    number: f64,
    text: []const u8,
    list: []const []const u8,
    /// null なら配色のまま
    color: ?Rgb,
    /// `choicesOf` のどれか
    choice: []const u8,

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != b) return false;
        return switch (a) {
            .text => |x| std.mem.eql(u8, x, b.text),
            .choice => |x| std.mem.eql(u8, x, b.choice),
            .list => |x| x.len == b.list.len and for (x, b.list) |i, j| {
                if (!std.mem.eql(u8, i, j)) break false;
            } else true,
            .color => |x| std.meta.eql(x, b.color),
            inline .boolean, .integer, .number => |x, tag| x == @field(b, @tagName(tag)),
        };
    }
};

/// config.toml の場所。必要な環境変数がなければ null。
pub fn defaultPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_CONFIG_HOME", ".config", "config.toml");
}

/// SKK 個人辞書の場所。必要な環境変数がなければ null。
pub fn userDictPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_DATA_HOME", ".local/share", "skk-user.dict");
}

/// ウィンドウの大きさ
pub fn windowPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_DATA_HOME", ".local/share", "window.ini");
}

/// タブと分割の配置
pub fn layoutPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_DATA_HOME", ".local/share", "layout.ini");
}

/// アプリの登録やアイコンを置く場所。Linux だけ
pub fn dataHome(arena: Allocator, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    const file = try layoutPath(arena, .linux, env) orelse return null;
    return file[0 .. file.len - "/oretty/layout.ini".len];
}

fn pathIn(
    arena: Allocator,
    os: std.Target.Os.Tag,
    env: *const std.process.Environ.Map,
    xdg_name: []const u8,
    xdg_default: []const u8,
    file: []const u8,
) Allocator.Error!?[]const u8 {
    if (os == .windows) {
        const base = nonEmpty(env.get("APPDATA")) orelse return null;
        return try std.fmt.allocPrint(arena, "{s}\\oretty\\{s}", .{ base, file });
    }
    if (nonEmpty(env.get(xdg_name))) |base| {
        // XDG の仕様で、相対パスは無視することになっている
        if (base[0] == '/') return try std.fmt.allocPrint(arena, "{s}/oretty/{s}", .{ base, file });
    }
    const home = nonEmpty(env.get("HOME")) orelse return null;
    return try std.fmt.allocPrint(arena, "{s}/{s}/oretty/{s}", .{ home, xdg_default, file });
}

/// 先頭の `~` をホームに置き換える。`~user` の形は展開しない。
pub fn expandHome(arena: Allocator, path: []const u8, home: []const u8) Allocator.Error![]const u8 {
    if (path.len == 0 or path[0] != '~') return path;
    if (path.len > 1 and path[1] != '/' and path[1] != '\\') return path;
    return std.mem.concat(arena, u8, &.{ home, path[1..] });
}

/// `~` の指す場所。分からなければ空
pub fn homeDir(os: std.Target.Os.Tag, env: *const std.process.Environ.Map) []const u8 {
    return env.get(if (os == .windows) "USERPROFILE" else "HOME") orelse "";
}

fn nonEmpty(text: ?[]const u8) ?[]const u8 {
    const t = text orelse return null;
    return if (t.len == 0) null else t;
}

fn isPrintableAscii(text: []const u8) bool {
    for (text) |c| if (c <= ' ' or c >= 0x7F) return false;
    return true;
}

/// たどれる所までの行番号。何も書かれていなければ 0。
fn lineOf(root: *const toml.Table, path: []const []const u8) u32 {
    var table = root;
    var line: u32 = 0;
    for (path) |name| {
        const value = table.get(name) orelse return line;
        line = value.line;
        table = switch (value.data) {
            .table => |child| child,
            else => return line,
        };
    }
    return line;
}

// ---- 読み取り ----

fn readSection(
    arena: Allocator,
    comptime section: []const u8,
    value: toml.Value,
    out: anytype,
    problems: *Problems,
) Allocator.Error!void {
    const table = switch (value.data) {
        .table => |table| table,
        else => return problems.add(.err, value.line, section ++ " はテーブルで書きます", .{}),
    };
    const T = @TypeOf(out.*);
    var it = table.entries.iterator();
    while (it.next()) |entry| {
        inline for (comptime std.meta.fieldNames(T)) |name| {
            if (std.mem.eql(u8, entry.key_ptr.*, name)) {
                const read = try readValue(arena, @FieldType(T, name), entry.value_ptr.*);
                if (read) |ok| {
                    @field(out, name) = ok;
                } else {
                    const expected = comptime expectedForm(@FieldType(T, name));
                    try problems.add(.err, entry.value_ptr.line, section ++ "." ++ name ++ " は" ++ expected ++ "で書きます", .{});
                }
                break;
            }
        } else try problems.add(.err, entry.value_ptr.line, "知らない項目です: " ++ section ++ ".{s}", .{entry.key_ptr.*});
    }
}

/// 型が合わなければ null。
fn readValue(arena: Allocator, comptime T: type, value: toml.Value) Allocator.Error!?T {
    switch (T) {
        bool => return if (value.data == .boolean) value.data.boolean else null,
        u32 => return if (value.data == .integer) std.math.cast(u32, value.data.integer) else null,
        f64 => return switch (value.data) {
            .float => |f| f,
            .integer => |i| @floatFromInt(i),
            else => null,
        },
        []const u8 => return if (value.data == .string) try arena.dupe(u8, value.data.string) else null,
        ?Rgb => {
            if (value.data != .string) return null;
            if (value.data.string.len == 0) return @as(?Rgb, null);
            return parseColor(value.data.string) orelse return null;
        },
        []const []const u8 => {
            if (value.data != .array) return null;
            const items = value.data.array.items.items;
            const out = try arena.alloc([]const u8, items.len);
            for (items, out) |item, *slot| slot.* = try readValue(arena, []const u8, item) orelse return null;
            return out;
        },
        []const Romaji => {
            if (value.data != .table) return null;
            const entries = value.data.table.entries;
            const out = try arena.alloc(Romaji, entries.count());
            for (entries.keys(), entries.values(), out) |input, output, *slot| slot.* = .{
                .input = try arena.dupe(u8, input),
                .output = try readValue(arena, []const u8, output) orelse return null,
            };
            return out;
        },
        Kutouten, schemes.Name => return if (value.data == .string) std.meta.stringToEnum(T, value.data.string) else null,
        else => @compileError("設定に使えない型です: " ++ @typeName(T)),
    }
}

fn expectedForm(comptime T: type) []const u8 {
    return switch (T) {
        bool => " true か false ",
        u32 => " 0 以上の整数",
        f64 => "数",
        []const u8 => "文字列",
        ?Rgb => " \"#rrggbb\" の形",
        []const []const u8 => "文字列の配列",
        []const Romaji => "、値が文字列のテーブル",
        Kutouten, schemes.Name => blk: {
            var text: []const u8 = "";
            for (std.meta.fieldNames(T)) |name| text = text ++ " \"" ++ name ++ "\"";
            break :blk text ++ " のどれか";
        },
        else => @compileError("設定に使えない型です: " ++ @typeName(T)),
    };
}

// ---- 書き出し ----

fn writeField(writer: *Writer, comptime section: []const u8, comptime name: []const u8, value: anytype) Writer.Error!void {
    if (@TypeOf(value) == []const Romaji) {
        try writer.writeAll("\n[" ++ section ++ "." ++ name ++ "]\n");
        for (value) |rule| {
            try toml.writeString(writer, rule.input);
            try writer.writeAll(" = ");
            try toml.writeString(writer, rule.output);
            try writer.writeByte('\n');
        }
        return;
    }
    try writer.writeAll(name ++ " = ");
    try writeValue(writer, valueOf(value));
    try writer.writeByte('\n');
}

fn valueOf(value: anytype) Value {
    return switch (@TypeOf(value)) {
        bool => .{ .boolean = value },
        u32 => .{ .integer = value },
        f64 => .{ .number = value },
        []const u8 => .{ .text = value },
        ?Rgb => .{ .color = value },
        []const []const u8 => .{ .list = value },
        Kutouten, schemes.Name => .{ .choice = @tagName(value) },
        else => |T| @compileError("設定に使えない型です: " ++ @typeName(T)),
    };
}

/// TOML の値として書く
pub fn writeValue(writer: *Writer, value: Value) Writer.Error!void {
    switch (value) {
        .boolean => |b| try writer.print("{}", .{b}),
        .integer => |n| try writer.print("{d}", .{n}),
        .number => |n| {
            try writer.print("{d}", .{n});
            if (n == @trunc(n)) try writer.writeAll(".0");
        },
        .text, .choice => |text| try toml.writeString(writer, text),
        .color => |color| if (color) |c| try writer.print("\"{s}\"", .{&colorText(c)}) else try writer.writeAll("\"\""),
        .list => |items| {
            try writer.writeByte('[');
            for (items, 0..) |item, i| {
                if (i > 0) try writer.writeAll(", ");
                try toml.writeString(writer, item);
            }
            try writer.writeByte(']');
        },
    }
}

/// 位置だけを頼りに書き換える。正しくできたかは、呼び出し側が読み直して確かめる
fn rewrite(gpa: Allocator, source: []const u8, setting: Setting, value: Value) Allocator.Error![]u8 {
    var doc = try parseAgain(gpa, source);
    defer doc.deinit();
    const table = tableAt(doc.root, &.{sectionOf(setting)});
    var text: Writer.Allocating = .init(gpa);
    defer text.deinit();
    writeValue(&text.writer, value) catch return error.OutOfMemory;
    const old = if (table) |t| t.get(nameOf(setting)) else null;
    return rewriteItem(gpa, source, .{
        .header = sectionOf(setting),
        .table = table,
        .name = nameOf(setting),
        .old = if (old) |v| v.span else null,
        .text = text.written(),
        .remove = value.eql(defaultOf(setting)),
    });
}

/// `[keys.global]` の1つを書き換える
fn rewriteKey(gpa: Allocator, source: []const u8, chord: Chord, binding: Binding, remove: bool) Allocator.Error![]u8 {
    var doc = try parseAgain(gpa, source);
    defer doc.deinit();
    const table = tableAt(doc.root, &.{ "keys", "global" });
    var text: Writer.Allocating = .init(gpa);
    defer text.deinit();
    binding.writeToml(&text.writer) catch return error.OutOfMemory;
    var name: Writer.Allocating = .init(gpa);
    defer name.deinit();
    chord.writeToml(&name.writer) catch return error.OutOfMemory;
    var old: ?toml.Span = null;
    // 修飾キーの順番が違うなど、別の書き方のこともある
    if (table) |t| for (t.entries.keys(), t.entries.values()) |key, value| {
        const its = Chord.parse(key) catch continue;
        if (std.meta.eql(its, chord)) old = value.span;
    };
    return rewriteItem(gpa, source, .{ .header = "keys.global", .table = table, .name = name.written(), .old = old, .text = text.written(), .remove = remove });
}

fn parseAgain(gpa: Allocator, source: []const u8) Allocator.Error!toml.Document {
    var diag: toml.Diagnostic = .{};
    return toml.parse(gpa, source, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidToml => unreachable, // 呼び出し側が読めている
    };
}

fn tableAt(root: *const toml.Table, path: []const []const u8) ?*const toml.Table {
    var table = root;
    for (path) |name| {
        const value = table.get(name) orelse return null;
        if (value.data != .table) return null;
        table = value.data.table;
    }
    return table;
}

const Item = struct {
    /// 表がなければ、この見出しで作る
    header: []const u8,
    table: ?*const toml.Table,
    name: []const u8,
    /// すでに書かれていれば、その位置
    old: ?toml.Span,
    text: []const u8,
    /// 既定に戻すので、行ごと消す。同じ行にほかのものがあれば、消さずに text を書く
    remove: bool,
};

fn rewriteItem(gpa: Allocator, source: []const u8, item: Item) Allocator.Error![]u8 {
    var from: usize = source.len;
    var to: usize = source.len;
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    const newline = if (std.mem.indexOf(u8, source, "\r\n") != null) "\r\n" else "\n";
    write: {
        if (item.old) |span| {
            from = span.start;
            to = span.end;
            if (item.remove) if (wholeLines(source, span)) |lines| {
                from, to = lines;
                break :write;
            };
            w.writeAll(item.text) catch return error.OutOfMemory;
            break :write;
        }
        if (item.remove) break :write;
        const body = if (item.table) |t| t.body else null;
        if (body) |start| {
            from = lineEnd(source, start);
            // --init が書いた「#size = 12.0」があれば、その下に置く
            var at = from;
            while (at < source.len) {
                const end = lineEnd(source, at);
                const line = std.mem.trim(u8, source[at..end], " \t\r\n");
                if (line.len > 0 and line[0] == '[') break;
                // エディタの整形で「# size = 12.0」になっていることもある
                const comment = std.mem.trimStart(u8, if (line.len > 0 and line[0] == '#') line[1..] else "", " ");
                if (std.mem.startsWith(u8, comment, item.name) and
                    std.mem.startsWith(u8, std.mem.trimStart(u8, comment[item.name.len..], " "), "="))
                {
                    from = end;
                    break;
                }
                at = end;
            }
            to = from;
        }
        const starts_line = from == 0 or source[from - 1] == '\n';
        if (!starts_line) w.writeAll(newline) catch return error.OutOfMemory;
        if (body == null) w.print("{s}[{s}]{s}", .{ if (from == 0) "" else newline, item.header, newline }) catch return error.OutOfMemory;
        w.print("{s} = {s}{s}", .{ item.name, item.text, newline }) catch return error.OutOfMemory;
    }
    return std.mem.concat(gpa, u8, &.{ source[0..from], out.written(), source[to..] });
}

/// 次の行の始まり
fn lineEnd(source: []const u8, from: usize) usize {
    return if (std.mem.indexOfScalarPos(u8, source, from, '\n')) |i| i + 1 else source.len;
}

/// ほかに何も書かれていなければ、その項目が占める行の範囲
fn wholeLines(source: []const u8, span: toml.Span) ?struct { usize, usize } {
    const from = if (std.mem.lastIndexOfScalar(u8, source[0..span.key], '\n')) |i| i + 1 else 0;
    const to = lineEnd(source, span.end);
    if (std.mem.trim(u8, source[from..span.key], " \t").len > 0) return null;
    if (std.mem.trim(u8, source[span.end..to], " \t\r\n").len > 0) return null;
    return .{ from, to };
}

// ---- テスト ----

const testing = std.testing;

fn expectLoad(source: []const u8, warnings: usize) !Config {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    errdefer for (problems.list.items) |p| std.debug.print("{d}: {s}\n", .{ p.line, p.message });
    var config = try Config.load(testing.allocator, source, &problems) orelse return error.TestUnexpectedResult;
    errdefer config.deinit();
    try testing.expectEqual(warnings, problems.list.items.len);
    return config;
}

fn expectProblem(line: u32, source: []const u8) !void {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    errdefer {
        std.debug.print("入力: {s}\n", .{source});
        for (problems.list.items) |p| std.debug.print("{d}: {s}\n", .{ p.line, p.message });
    }
    if (try Config.load(testing.allocator, source, &problems)) |ok| {
        var config = ok;
        config.deinit();
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(1, problems.list.items.len);
    try testing.expectEqual(line, problems.list.items[0].line);
}

test "空の設定は既定値になる" {
    var config = try expectLoad("", 0);
    defer config.deinit();
    try testing.expectEqualDeep(Font{}, config.font);
    try testing.expectEqualDeep(Terminal{}, config.terminal);
    try testing.expectEqualDeep(Skk{}, config.skk);
}

test "書いた項目だけが変わる" {
    var config = try expectLoad(
        \\[font]
        \\size = 14
        \\fallback = ["BIZ UDゴシック", "MS ゴシック"]
        \\[terminal]
        \\ambiguous_width = 2
        \\[skk]
        \\dictionaries = []
        \\kutouten = "en-jp"
        \\jisx0201 = true
        \\[skk.romaji]
        \\"z." = "…"
        \\[keys.global]
        \\"f1" = "copy"
    , 0);
    defer config.deinit();
    try testing.expectEqual(14.0, config.font.size);
    try testing.expectEqualStrings("", config.font.family);
    try testing.expectEqualStrings("MS ゴシック", config.font.fallback[1]);
    try testing.expectEqual(2, config.terminal.ambiguous_width);
    try testing.expectEqual(10000, config.terminal.scrollback);
    try testing.expectEqual(0, config.skk.dictionaries.len);
    try testing.expectEqual(Kutouten.@"en-jp", config.skk.kutouten);
    try testing.expect(config.skk.jisx0201);
    try testing.expectEqualStrings("z.", config.skk.romaji[0].input);
    try testing.expectEqualStrings("…", config.skk.romaji[0].output);
    try testing.expect(config.keymap.get(.global, try .parse("f1")) != null);
}

test "誤りがあれば設定を返さず、行番号を示す" {
    try expectProblem(2, "\n[font");
    try expectProblem(1, "[fnt]");
    try expectProblem(1, "font = 1");
    try expectProblem(2, "[font]\nsiz = 1");
    try expectProblem(2, "[font]\nsize = \"12\"");
    try expectProblem(2, "[font]\nsize = 0");
    try expectProblem(2, "[font]\nsize = nan");
    try expectProblem(2, "[font]\nfallback = [\"a\", 1]");
    try expectProblem(2, "[font]\nline_height = 0.4");
    try expectProblem(2, "[font]\nline_height = nan");
    try expectProblem(2, "[font]\nicon_scale = 0.9");
    try expectProblem(2, "[font]\nicon_scale = 2.1");
    try expectProblem(2, "[font]\nicon_scale = nan");
    try expectProblem(3, "[padding]\nleft = 0\nbottom = 501");
    for ([_][]const u8{ "ff0000", "#ff000", "#ff00000", "#+f0000", "#ff_000", "red" }) |bad| {
        var buf: [64]u8 = undefined;
        try expectProblem(2, try std.fmt.bufPrint(&buf, "[colors]\nred = \"{s}\"", .{bad}));
    }
    try expectProblem(2, "[colors]\nred = 1");
    try expectProblem(2, "[terminal]\nscrollback = -1");
    try expectProblem(2, "[terminal]\nscrollback = 1.5");
    try expectProblem(2, "[terminal]\nscrollback = 2_000_000");
    try expectProblem(2, "[terminal]\nambiguous_width = 3");
    try expectProblem(2, "[skk]\negg_like_newline = 1");
    try expectProblem(2, "[skk]\nshow_candidates_nth = 0");
    try expectProblem(2, "[skk]\nkutouten = \"us\"");
    try expectProblem(2, "[skk]\ncandidate_keys = \"\"");
    try expectProblem(2, "[skk]\ncandidate_keys = \"asA\"");
    try expectProblem(2, "[skk]\ncandidate_keys = \"あ\"");
    try expectProblem(2, "[skk]\nhenkan_point_keys = \"AA\"");
    try expectProblem(2, "[skk]\nhenkan_point_keys = \"Aa\"");
    try expectProblem(2, "[skk]\nromaji = 1");
    try expectProblem(3, "[skk.romaji]\na = \"あ\"\n\"か\" = \"ka\"");
    try expectProblem(2, "[skk.romaji]\na = \"\"");
    try expectProblem(2, "[skk.romaji]\naaaaaaaaaaaaaaaaa = \"b\"");
    try expectProblem(2, "[keys.global]\n\"f1\" = \"x\"");
    try expectProblem(1, "rules = 1");
    try expectProblem(1, "[rules]\nhost = \"a\"");
    try expectProblem(1, "[[rules]]\nmark = \"a\"");
    try expectProblem(3, "[[rules]]\nhost = \"a\"\nscheme = \"x\"");
    try expectProblem(3, "[[rules]]\nhost = \"a\"\nmark = \"abc\"");
    try expectProblem(3, "[[rules]]\nhost = \"a\"\ncolor = \"abc\"");
    try expectProblem(2, "[[rules]]\nhost = [\"a\"]\ntitle = \"a\"");
}

test "SKK のキー集合と keymap の重なりは警告にとどめる" {
    var a = try expectLoad("[skk]\ncandidate_keys = \"asx\"", 1);
    a.deinit();
    var b = try expectLoad("[skk]\nhenkan_point_keys = \"ABL\"", 1);
    b.deinit();
    var c = try expectLoad("[keys.skk.list]\n\"a\" = \"skk.cancel\"", 1);
    c.deinit();
}

test "書き出した設定を読み直すと同じになる" {
    const sources = [_][]const u8{
        "",
        \\[font]
        \\family = "a\"\\b"
        \\fallback = ["x", "あ"]
        \\size = 13.25
        \\[skk]
        \\kutouten = "jp-en"
        \\auto_start_henkan = false
        \\[skk.romaji]
        \\"z." = "…"
        \\'"' = "”"
        \\[[rules]]
        \\host = "prod-*"
        \\scheme = "dracula"
        \\mark = "🔥"
        \\[[rules]]
        \\cwd = 'C:\a'
        \\title = "x"
        \\[keys.global]
        \\"ctrl+shift+c" = "none"
        ,
    };
    for (sources) |source| {
        var first = try expectLoad(source, 0);
        defer first.deinit();
        var out: Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try first.writeToml(&out.writer);

        var second = try expectLoad(out.written(), 0);
        defer second.deinit();
        inline for (sections) |section| {
            try testing.expectEqualDeep(@field(first, section), @field(second, section));
        }
        var again: Writer.Allocating = .init(testing.allocator);
        defer again.deinit();
        try second.writeToml(&again.writer);
        try testing.expectEqualStrings(out.written(), again.written());
    }
}

test "色は番号の順に並ぶ" {
    var config = try expectLoad("[colors]\nred = \"#FF0010\"\nbright_white = \"#fdf6e3\"", 0);
    defer config.deinit();
    var c = config.colors.resolve();
    try testing.expectEqual(Rgb{ 0xFF, 0x00, 0x10 }, c.ansi[1]);
    try testing.expectEqual(Rgb{ 0xFD, 0xF6, 0xE3 }, c.ansi[15]);
    try testing.expectEqual(schemes.get(.oretty).ansi[7], c.ansi[7]);

    var other = try expectLoad("[colors]\nscheme = \"nord\"\nbackground = \"#000001\"\nbright_black = \"#010203\"\nred = \"\"", 0);
    defer other.deinit();
    c = other.colors.resolve();
    const nord = schemes.get(.nord);
    try testing.expectEqual(Rgb{ 0, 0, 1 }, c.background);
    try testing.expectEqual(nord.foreground, c.foreground);
    try testing.expectEqual(nord.ansi[1], c.ansi[1]);
    try testing.expectEqual(Rgb{ 1, 2, 3 }, c.ansi[8]);
    try expectProblem(2, "[colors]\nscheme = \"Nord\"");
}

test "ファイルから読む" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "[font]\nsize = 20" });
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();

    var buf: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/config.toml", .{&tmp.sub_path});
    var config = (try Config.loadFile(testing.allocator, io, path, &problems)).?;
    defer config.deinit();
    try testing.expectEqual(20.0, config.font.size);

    const missing = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/none.toml", .{&tmp.sub_path});
    var defaults = (try Config.loadFile(testing.allocator, io, missing, &problems)).?;
    defer defaults.deinit();
    try testing.expectEqual(12.0, defaults.font.size);
    try testing.expectEqual(0, problems.list.items.len);

    // ディレクトリは読めない
    const dir = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    try testing.expectEqual(null, try Config.loadFile(testing.allocator, io, dir, &problems));
    try testing.expect(problems.hasErrors());
}

fn expectEdit(source: []const u8, setting: Setting, value: Value, expected: ?[]const u8) !void {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    errdefer std.debug.print("入力: {s}\n", .{source});
    const got = try Config.edit(testing.allocator, source, setting, value, &problems);
    defer if (got) |text| testing.allocator.free(text);
    if (expected) |text| return testing.expectEqualStrings(text, got orelse return error.TestUnexpectedResult);
    try testing.expectEqual(null, got);
    try testing.expect(problems.hasErrors());
}

test "1つの項目だけを書き換え、ほかは残す" {
    const size: Setting = .@"font.size";
    const big: Value = .{ .number = 14 };
    const usual: Value = .{ .number = 12 };
    // 足す
    try expectEdit("", size, big, "[font]\nsize = 14.0\n");
    try expectEdit("# a", size, big, "# a\n\n[font]\nsize = 14.0\n");
    try expectEdit("[font]", size, big, "[font]\nsize = 14.0\n");
    try expectEdit("[font] # a\n\n[skk]\n", size, big, "[font] # a\nsize = 14.0\n\n[skk]\n");
    try expectEdit("[skk.romaji]\n\"z.\" = \"…\"\n", .@"skk.jisx0201", .{ .boolean = true }, "[skk.romaji]\n\"z.\" = \"…\"\n\n[skk]\njisx0201 = true\n");
    // --init のひな形では、同じ項目の行の下
    try expectEdit("[font]\n#family = \"\"\n#size = 12.0\n#x\n[skk]\n", size, big, "[font]\n#family = \"\"\n#size = 12.0\nsize = 14.0\n#x\n[skk]\n");
    try expectEdit("[font]\n# size = 12.0\n# x\n", size, big, "[font]\n# size = 12.0\nsize = 14.0\n# x\n");
    // 変える
    try expectEdit("[font]\r\n  size=13 # 見やすい\r\n", size, big, "[font]\r\n  size=14.0 # 見やすい\r\n");
    try expectEdit("font = { size = 13, color_emoji = false }", size, big, "font = { size = 14.0, color_emoji = false }");
    try expectEdit("font.size = 13", size, big, "font.size = 14.0");
    try expectEdit("[font]\nfallback = [\n  \"a\", # 1\n  \"b\",\n]\nsize = 13\n", .@"font.fallback", .{ .list = &.{"\"c"} }, "[font]\nfallback = [\"\\\"c\"]\nsize = 13\n");
    // 既定に戻す
    try expectEdit("[font]\nfamily = \"a\"\nsize = 13\n# b\n", size, usual, "[font]\nfamily = \"a\"\n# b\n");
    try expectEdit("[font]\nsize = 13 # 見やすい\n", size, usual, "[font]\nsize = 12.0 # 見やすい\n");
    try expectEdit("font = { size = 13 }", size, usual, "font = { size = 12.0 }");
    try expectEdit("[font]\n", size, usual, "[font]\n");
    // できないこと、受け付けない値
    try expectEdit("font.family = \"a\"", size, big, null);
    try expectEdit("[font", size, big, null);
    try expectEdit("", size, .{ .number = 1000 }, null);
    try expectEdit("", .@"skk.candidate_keys", .{ .text = "aa" }, null);
    try expectEdit("", size, .{ .text = "14" }, null);
}

fn expectKey(source: []const u8, action: Action, chord: ?[]const u8, expected: ?[]const u8) !void {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    errdefer std.debug.print("入力: {s}\n", .{source});
    const got = try Config.editKey(testing.allocator, source, action, if (chord) |c| try Chord.parse(c) else null, &problems);
    defer if (got) |text| testing.allocator.free(text);
    if (expected) |text| return testing.expectEqualStrings(text, got orelse return error.TestUnexpectedResult);
    try testing.expectEqual(null, got);
    try testing.expect(problems.hasErrors());
}

test "キーを割り当て、外す" {
    const rename: Action = .@"tab.rename";
    const close: Action = .@"tab.close"; // 既定は ctrl+shift+w
    try expectKey("", rename, "f2", "[keys.global]\n\"f2\" = \"tab.rename\"\n");
    try expectKey("# a\n[keys.global]\n\"f2\" = \"tab.rename\" # b\n\"f3\" = \"copy\"\n", rename, "f4", "# a\n[keys.global]\n\"f4\" = \"tab.rename\"\n\"f2\" = \"pass\" # b\n\"f3\" = \"copy\"\n");
    // 自分で足したものは消し、既定のものは外す
    try expectKey("[keys.global]\n\"f2\" = \"tab.rename\"\n", rename, null, "[keys.global]\n");
    try expectKey("", close, null, "[keys.global]\n\"ctrl+shift+w\" = \"pass\"\n");
    try expectKey("", close, "f2", "[keys.global]\n\"f2\" = \"tab.close\"\n\"ctrl+shift+w\" = \"pass\"\n");
    // 既定に戻る
    try expectKey("[keys.global]\n\"shift+ctrl+w\" = \"pass\"\n\"f2\" = \"tab.close\"\n", close, "ctrl+shift+w", "[keys.global]\n");
    try expectKey("", close, "ctrl+shift+w", "");
    // ほかの操作のキーを取り、返す
    try expectKey("", rename, "ctrl+shift+w", "[keys.global]\n\"ctrl+shift+w\" = \"tab.rename\"\n");
    try expectKey("[keys.global]\n\"ctrl+shift+w\" = \"tab.rename\"\n", rename, null, "[keys.global]\n");
    // --init のひな形では、同じキーの行の下。ほかの場面には触らない
    try expectKey("[keys.global]\n#\"ctrl+shift+w\" = \"tab.close\"\n#x\n[keys.settings]\n\"f2\" = \"settings.up\"\n", close, null, "[keys.global]\n#\"ctrl+shift+w\" = \"tab.close\"\n\"ctrl+shift+w\" = \"pass\"\n#x\n[keys.settings]\n\"f2\" = \"settings.up\"\n");
    try expectKey("keys.global.f2 = \"copy\"\n", rename, "f3", null);
    try expectKey("[keys", rename, "f3", null);
}

test "どの操作も、キーを割り当てて外せる" {
    for (std.enums.values(Action)) |action| {
        if (!action.inPalette()) continue;
        errdefer std.debug.print("{s}\n", .{@tagName(action)});
        var problems: Problems = .init(testing.allocator);
        defer problems.deinit();
        const f9 = try Chord.parse("f9");
        const one = (try Config.editKey(testing.allocator, "[skk]\n", action, f9, &problems)).?;
        defer testing.allocator.free(one);
        var config = (try Config.load(testing.allocator, one, &problems)).?;
        defer config.deinit();
        try testing.expectEqual(f9, config.keymap.find(.global, action).?);
        const none = (try Config.editKey(testing.allocator, one, action, null, &problems)).?;
        defer testing.allocator.free(none);
        var after = (try Config.load(testing.allocator, none, &problems)).?;
        defer after.deinit();
        try testing.expectEqual(null, after.keymap.find(.global, action));
        try testing.expectEqual(0, problems.list.items.len);
    }
}

test "どの項目も、書き換えて元に戻せる" {
    for (std.enums.values(Setting)) |setting| {
        const changed: Value = switch (defaultOf(setting)) {
            .boolean => |b| .{ .boolean = !b },
            .integer => |n| .{ .integer = if (n == 1) 2 else n - 1 },
            .number => |n| .{ .number = n + 0.5 },
            .text => .{ .text = "QZ" },
            .color => .{ .color = .{ 0x01, 0xAB, 0xFF } },
            .list => .{ .list = &.{ "a", "b" } },
            .choice => .{ .choice = if (setting == .@"colors.scheme") "nord" else "en-jp" },
        };
        var problems: Problems = .init(testing.allocator);
        defer problems.deinit();
        const source = "# 1\n[terminal]\n[font]\n[padding]\n[colors]\n[skk]\n# 2\n";
        const text = (try Config.edit(testing.allocator, source, setting, changed, &problems)).?;
        defer testing.allocator.free(text);
        var config = (try Config.load(testing.allocator, text, &problems)).?;
        defer config.deinit();
        try testing.expect(config.get(setting).eql(changed));
        try expectEdit(text, setting, defaultOf(setting), source);
    }
}

test "設定ファイルを書き換える" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    var buf: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/new/config.toml", .{&tmp.sub_path});
    for ([_]Value{ .{ .number = 14 }, .{ .number = 15 } }) |value| {
        try testing.expect(try Config.editFile(testing.allocator, io, path, .{ .setting = .{ .@"font.size", value } }, &problems));
    }
    try testing.expect(!try Config.editFile(testing.allocator, io, path, .{ .setting = .{ .@"font.size", .{ .number = 0 } } }, &problems));
    const text = try tmp.dir.readFileAlloc(io, "new/config.toml", testing.allocator, .unlimited);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("[font]\nsize = 15.0\n", text);
}

fn editAndDiscard(gpa: Allocator) !void {
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    const text = try Config.edit(gpa, "[font]\nsize = 13\n", .@"font.fallback", .{ .list = &.{"a"} }, &problems);
    gpa.free(text.?);
    const key = try Config.editKey(gpa, "[font]\nsize = 13\n", .@"tab.close", try Chord.parse("f2"), &problems);
    gpa.free(key.?);
}

test "設定ファイルの場所と ~ の展開" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env: std.process.Environ.Map = .init(testing.allocator);
    defer env.deinit();

    try testing.expectEqual(null, try defaultPath(a, .linux, &env));
    try testing.expectEqual(null, try defaultPath(a, .windows, &env));
    try env.put("APPDATA", "C:\\R");
    try testing.expectEqualStrings("C:\\R\\oretty\\config.toml", (try defaultPath(a, .windows, &env)).?);
    try env.put("HOME", "/home/u");
    try env.put("XDG_CONFIG_HOME", "relative");
    try testing.expectEqualStrings("/home/u/.config/oretty/config.toml", (try defaultPath(a, .linux, &env)).?);
    try env.put("XDG_CONFIG_HOME", "/x");
    try testing.expectEqualStrings("/x/oretty/config.toml", (try defaultPath(a, .linux, &env)).?);

    try testing.expectEqualStrings("/home/u/.local/share/oretty/skk-user.dict", (try userDictPath(a, .linux, &env)).?);
    try testing.expectEqualStrings("C:\\R\\oretty\\skk-user.dict", (try userDictPath(a, .windows, &env)).?);

    try testing.expectEqualStrings("/home/u/.skk/L", try expandHome(a, "~/.skk/L", "/home/u"));
    try testing.expectEqualStrings("/home/u", try expandHome(a, "~", "/home/u"));
    try testing.expectEqualStrings("~bob/L", try expandHome(a, "~bob/L", "/home/u"));
    try testing.expectEqualStrings("/a/~", try expandHome(a, "/a/~", "/home/u"));
    try testing.expectEqualStrings("/home/u/.local/share", (try dataHome(a, &env)).?);
    try env.put("XDG_DATA_HOME", "/d");
    try testing.expectEqualStrings("/d", (try dataHome(a, &env)).?);
}

fn loadAndDiscard(gpa: Allocator, source: []const u8) !void {
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    if (try Config.load(gpa, source, &problems)) |ok| {
        var config = ok;
        config.deinit();
    }
}

test "メモリ確保に失敗しても漏れない" {
    try testing.checkAllAllocationFailures(testing.allocator, editAndDiscard, .{});
    for ([_][]const u8{
        "[font]\nfallback = [\"a\", \"b\"]\n[skk.romaji]\na = \"b\"",
        "[font]\nsize = 1\nx = 2",
        "[font",
    }) |source| {
        try testing.checkAllAllocationFailures(testing.allocator, loadAndDiscard, .{source});
    }
}
