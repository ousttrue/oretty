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
const romaji = @import("../skk/romaji.zig");

/// 間違えて巨大なファイルを置いても読み込まないための上限
const max_file_size = 1024 * 1024;

pub const Font = struct {
    /// 空なら環境の既定の等幅
    family: []const u8 = "",
    fallback: []const []const u8 = &.{},
    size: f64 = 12.0,
    /// 絵文字を色付きで出す。フォントに色のデータがなければ白黒になる
    color_emoji: bool = true,
};

pub const Terminal = struct {
    /// 空なら $SHELL / PowerShell
    shell: []const u8 = "",
    /// 行数。0 なら履歴を残さない
    scrollback: u32 = 10000,
    ambiguous_width: u32 = 1,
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
const sections = [_][:0]const u8{ "font", "terminal", "skk" };

pub const Config = struct {
    arena: std.heap.ArenaAllocator,
    font: Font = .{},
    terminal: Terminal = .{},
    skk: Skk = .{},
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
        try self.keymap.writeToml(writer);
    }

    fn validate(self: *const Config, root: *const toml.Table, problems: *Problems) Allocator.Error!void {
        // NaN も弾けるように、範囲内であることの否定で書く
        if (!(self.font.size >= 4 and self.font.size <= 200)) {
            try problems.add(.err, lineOf(root, &.{ "font", "size" }), "font.size は 4 から 200 までです", .{});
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

/// config.toml の場所。必要な環境変数がなければ null。
pub fn defaultPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_CONFIG_HOME", ".config", "config.toml");
}

/// SKK 個人辞書の場所。必要な環境変数がなければ null。
pub fn userDictPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_DATA_HOME", ".local/share", "skk-user.dict");
}

/// タブと分割の配置
pub fn layoutPath(arena: Allocator, os: std.Target.Os.Tag, env: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    return pathIn(arena, os, env, "XDG_DATA_HOME", ".local/share", "layout.ini");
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
        Kutouten => return if (value.data == .string) std.meta.stringToEnum(T, value.data.string) else null,
        else => @compileError("設定に使えない型です: " ++ @typeName(T)),
    }
}

fn expectedForm(comptime T: type) []const u8 {
    return switch (T) {
        bool => " true か false ",
        u32 => " 0 以上の整数",
        f64 => "数",
        []const u8 => "文字列",
        []const []const u8 => "文字列の配列",
        []const Romaji => "、値が文字列のテーブル",
        Kutouten => blk: {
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
    switch (@TypeOf(value)) {
        bool, u32 => try writer.print("{}", .{value}),
        f64 => {
            try writer.print("{d}", .{value});
            if (value == @trunc(value)) try writer.writeAll(".0");
        },
        []const u8 => try toml.writeString(writer, value),
        []const []const u8 => {
            try writer.writeByte('[');
            for (value, 0..) |item, i| {
                if (i > 0) try writer.writeAll(", ");
                try toml.writeString(writer, item);
            }
            try writer.writeByte(']');
        },
        Kutouten => try toml.writeString(writer, @tagName(value)),
        else => |T| @compileError("設定に使えない型です: " ++ @typeName(T)),
    }
    try writer.writeByte('\n');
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
    for ([_][]const u8{
        "[font]\nfallback = [\"a\", \"b\"]\n[skk.romaji]\na = \"b\"",
        "[font]\nsize = 1\nx = 2",
        "[font",
    }) |source| {
        try testing.checkAllAllocationFailures(testing.allocator, loadAndDiscard, .{source});
    }
}
