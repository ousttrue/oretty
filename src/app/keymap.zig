//! キーから操作を引く表。文脈ごとに1つ持つ。
//!
//! 既定値（default_keys.toml）を読んだ上に、利用者の `[keys]` を1キーずつ重ねる。
//! どの順に文脈を探すかは `action.Context` の並びが決め、探すのは input_router の仕事。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const toml = @import("toml.zig");
const Problems = @import("problems.zig").Problems;
const Action = @import("action.zig").Action;
const Context = @import("action.zig").Context;

const default_source = @embedFile("default_keys.toml");

pub const Mods = struct {
    ctrl: bool = false,
    alt: bool = false,
    shift: bool = false,
    super: bool = false,

    pub fn onlyShiftOrNone(self: Mods) bool {
        return !self.ctrl and !self.alt and !self.super;
    }
};

/// 文字を持たないキーと、文字では書きにくいキー。タグ名が設定での名前になる。
pub const Named = enum {
    // zig fmt: off
    space, enter, tab, backspace, escape, delete, insert,
    home, end, pageup, pagedown, left, right, up, down,
    menu, pause, printscreen,
    f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12,
    f13, f14, f15, f16, f17, f18, f19, f20, f21, f22, f23, f24,
    // zig fmt: on
};

pub const Key = union(enum) {
    /// 修飾なしなら入力された文字（`X` と `x` を区別する）。
    /// ctrl / alt / super 付きなら、Shift なしで打ったときの文字。
    char: u21,
    named: Named,
};

/// 1回のキー入力。`char` に shift だけが付くことはない。入力された文字がすでに shift を含むため。
pub const Chord = struct {
    mods: Mods = .{},
    key: Key,

    pub const ParseError = error{
        Empty,
        Sequence,
        UnknownModifier,
        DuplicateModifier,
        UnknownKey,
        ShiftWithChar,
        UppercaseWithModifier,
    };

    /// 入力された文字から作る。空白だけは `space` として扱う。
    pub fn fromChar(c: u21) Chord {
        return .{ .key = if (c == ' ') .{ .named = .space } else .{ .char = c } };
    }

    pub fn parse(text: []const u8) ParseError!Chord {
        if (text.len == 0) return error.Empty;
        if (std.mem.indexOfScalar(u8, text, ' ') != null) {
            return if (text.len == 1) error.UnknownKey else error.Sequence;
        }

        // 最後の要素がキー。`+` そのもの（"+" や "ctrl++"）もキーになれる
        const key_start = if (std.mem.lastIndexOfScalar(u8, text[0 .. text.len - 1], '+')) |i| i + 1 else 0;
        var mods: Mods = .{};
        if (key_start > 0) {
            var it = std.mem.splitScalar(u8, text[0 .. key_start - 1], '+');
            while (it.next()) |name| {
                const flag = if (std.mem.eql(u8, name, "ctrl"))
                    &mods.ctrl
                else if (std.mem.eql(u8, name, "alt"))
                    &mods.alt
                else if (std.mem.eql(u8, name, "shift"))
                    &mods.shift
                else if (std.mem.eql(u8, name, "super"))
                    &mods.super
                else
                    return error.UnknownModifier;
                if (flag.*) return error.DuplicateModifier;
                flag.* = true;
            }
        }

        const name = text[key_start..];
        if (std.meta.stringToEnum(Named, name)) |named| return .{ .mods = mods, .key = .{ .named = named } };

        const len = std.unicode.utf8ByteSequenceLength(name[0]) catch return error.UnknownKey;
        if (len != name.len) return error.UnknownKey;
        const c = std.unicode.utf8Decode(name) catch return error.UnknownKey;
        if (c < 0x20 or c == 0x7F) return error.UnknownKey;
        if (mods.onlyShiftOrNone()) {
            if (mods.shift) return error.ShiftWithChar;
        } else if (c >= 'A' and c <= 'Z') return error.UppercaseWithModifier;
        return .{ .mods = mods, .key = .{ .char = c } };
    }

    /// `parse` で読み直せる形で書く。
    pub fn format(self: Chord, writer: *Writer) Writer.Error!void {
        if (self.mods.ctrl) try writer.writeAll("ctrl+");
        if (self.mods.alt) try writer.writeAll("alt+");
        if (self.mods.shift) try writer.writeAll("shift+");
        if (self.mods.super) try writer.writeAll("super+");
        switch (self.key) {
            .char => |c| try writer.print("{u}", .{c}),
            .named => |named| try writer.writeAll(@tagName(named)),
        }
    }

    /// 設定のキー名として書く
    pub fn writeToml(self: Chord, writer: *Writer) Writer.Error!void {
        var buf: [64]u8 = undefined; // 修飾4つと最長のキー名でも足りる
        try toml.writeString(writer, std.fmt.bufPrint(&buf, "{f}", .{self}) catch unreachable);
    }

    /// 画面で global に割り当ててよいか。Enter や矢印だけを割り当てると、シェルで使えなくなる
    pub fn fitsGlobal(self: Chord) bool {
        if (!self.mods.onlyShiftOrNone()) return true;
        return switch (self.key) {
            .char => false,
            .named => |named| named != .space and (self.mods.shift or isFunction(named)),
        };
    }

    fn isFunction(named: Named) bool {
        const name = @tagName(named);
        return name.len > 1 and name[0] == 'f' and std.ascii.isDigit(name[1]);
    }

    /// 普通に文字を打つときのキーか。global に割り当てると、その文字が打てなくなる。
    fn typesText(self: Chord) bool {
        if (!self.mods.onlyShiftOrNone()) return false;
        return switch (self.key) {
            .char => true,
            .named => |named| named == .space,
        };
    }
};

pub const Binding = union(enum) {
    /// `send_text` は入らない
    action: Action,
    send_text: []const u8,
    /// キーを無視する
    none,
    /// 以降の文脈を飛ばしてシェルへ送る
    pass,

    pub fn eql(a: Binding, b: Binding) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .action => |action| action == b.action,
            .send_text => |text| std.mem.eql(u8, text, b.send_text),
            .none, .pass => true,
        };
    }

    /// 設定の値として書く
    pub fn writeToml(self: Binding, writer: *Writer) Writer.Error!void {
        switch (self) {
            .action => |action| try toml.writeString(writer, @tagName(action)),
            .send_text => |text| {
                try writer.writeAll("{ action = \"send_text\", text = ");
                try toml.writeString(writer, text);
                try writer.writeAll(" }");
            },
            .none => try writer.writeAll("\"none\""),
            .pass => try writer.writeAll("\"pass\""),
        }
    }
};

pub const Keymap = struct {
    arena: std.heap.ArenaAllocator,
    tables: std.EnumArray(Context, Table),

    const Table = std.array_hash_map.Auto(Chord, Binding);

    /// `user` は設定ファイルの最上位のテーブル。null なら既定値だけ。
    /// 誤りは `problems` に入る。`problems.hasErrors()` なら結果は使わないこと。
    /// 結果は `user` を参照しない。
    pub fn load(gpa: Allocator, user: ?*const toml.Table, problems: *Problems) Allocator.Error!Keymap {
        var self: Keymap = .{ .arena = .init(gpa), .tables = .initFill(.empty) };
        errdefer self.deinit();

        var diag: toml.Diagnostic = .{};
        var defaults = toml.parse(gpa, default_source, &diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidToml => unreachable, // テスト「既定値に誤りも警告もない」で確認
        };
        defer defaults.deinit();
        try self.apply(gpa, defaults.root, problems);
        if (user) |root| try self.apply(gpa, root, problems);
        return self;
    }

    pub fn deinit(self: *Keymap) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// 割り当てがなければ null。次の文脈を探す。
    pub fn get(self: *const Keymap, context: Context, chord: Chord) ?Binding {
        return self.tables.getPtrConst(context).get(chord);
    }

    /// `binding` の文字列は、Keymap より長く残しておくこと
    pub fn put(self: *Keymap, context: Context, chord: Chord, binding: Binding) Allocator.Error!void {
        try self.tables.getPtr(context).put(self.arena.allocator(), chord, binding);
    }

    /// 並びと、global の `pass`（書かないのと同じ）は比べない
    pub fn sameAs(a: *const Keymap, b: *const Keymap) bool {
        return a.within(b) and b.within(a);
    }

    fn within(a: *const Keymap, b: *const Keymap) bool {
        for (std.enums.values(Context)) |context| {
            var it = a.iterator(context);
            while (it.next()) |entry| {
                if (context == .global and entry.value_ptr.* == .pass) {
                    const other = b.get(context, entry.key_ptr.*) orelse continue;
                    if (other != .pass) return false;
                    continue;
                }
                const other = b.get(context, entry.key_ptr.*) orelse return false;
                if (!other.eql(entry.value_ptr.*)) return false;
            }
        }
        return true;
    }

    /// 画面に出すために、操作に割り当てたキーを1つ探す
    pub fn find(self: *const Keymap, context: Context, action: Action) ?Chord {
        var it = self.tables.getPtrConst(context).iterator();
        while (it.next()) |entry| switch (entry.value_ptr.*) {
            .action => |a| if (a == action) return entry.key_ptr.*,
            else => {},
        };
        return null;
    }

    /// 設定に書かれた順
    pub fn iterator(self: *const Keymap, context: Context) Table.Iterator {
        return self.tables.getPtrConst(context).iterator();
    }

    /// 全文脈の割り当てを `[keys.*]` として書く。読み直すと同じ表になる。
    pub fn writeToml(self: *const Keymap, writer: *Writer) Writer.Error!void {
        try writer.writeAll("# 使える Action\n");
        for (std.enums.values(Action)) |action| {
            try writer.print("#   {s}: {s}\n", .{ @tagName(action), action.description() });
        }
        try writer.writeAll(
            \\#   none: キーを無視する
            \\#   pass: 以降の文脈を飛ばしてシェルへ送る
            \\
        );
        for (std.enums.values(Context)) |context| {
            try writer.print("\n[keys.{s}]\n", .{@tagName(context)});
            var it = self.tables.getPtrConst(context).iterator();
            while (it.next()) |entry| {
                try entry.key_ptr.writeToml(writer);
                try writer.writeAll(" = ");
                try entry.value_ptr.writeToml(writer);
                try writer.writeByte('\n');
            }
        }
    }

    fn apply(self: *Keymap, gpa: Allocator, root: *const toml.Table, problems: *Problems) Allocator.Error!void {
        const keys_value = root.get("keys") orelse return;
        const keys = try expectTable(keys_value, "keys", problems) orelse return;
        var it = keys.entries.iterator();
        while (it.next()) |entry| {
            const name = entry.key_ptr.*;
            const table = try expectTable(entry.value_ptr.*, name, problems) orelse continue;
            if (std.mem.eql(u8, name, "skk")) {
                var skk_it = table.entries.iterator();
                while (skk_it.next()) |skk_entry| {
                    const skk_name = skk_entry.key_ptr.*;
                    const skk_table = try expectTable(skk_entry.value_ptr.*, skk_name, problems) orelse continue;
                    const context = findSkkContext(skk_name) orelse {
                        try problems.add(.err, skk_entry.value_ptr.line, "知らない文脈です: skk.{s}", .{skk_name});
                        continue;
                    };
                    try self.applyContext(gpa, context, skk_table, problems);
                }
                continue;
            }
            const context = std.meta.stringToEnum(Context, name);
            // `[keys."skk.kana"]` は `[keys.skk.kana]` と別物なので受け付けない
            if (context == null or std.mem.indexOfScalar(u8, name, '.') != null) {
                try problems.add(.err, entry.value_ptr.line, "知らない文脈です: {s}", .{name});
                continue;
            }
            try self.applyContext(gpa, context.?, table, problems);
        }
    }

    fn applyContext(
        self: *Keymap,
        gpa: Allocator,
        context: Context,
        source: *const toml.Table,
        problems: *Problems,
    ) Allocator.Error!void {
        const a = self.arena.allocator();
        // "ctrl+shift+a" と "shift+ctrl+a" のように、書き方だけ違う重複を見つける
        var seen: std.array_hash_map.Auto(Chord, u32) = .empty;
        defer seen.deinit(gpa);

        var it = source.entries.iterator();
        while (it.next()) |entry| {
            const text = entry.key_ptr.*;
            const line = entry.value_ptr.line;
            const chord = Chord.parse(text) catch |err| {
                try problems.add(.err, line, "キー \"{s}\": {s}", .{ text, parseErrorMessage(err) });
                continue;
            };
            const previous = try seen.getOrPut(gpa, chord);
            if (previous.found_existing) {
                try problems.add(.err, line, "キー \"{s}\" は {d} 行目と同じキーです", .{ text, previous.value_ptr.* });
                continue;
            }
            previous.value_ptr.* = line;

            const binding = try readBinding(a, context, text, entry.value_ptr.*, problems) orelse continue;
            if (context == .global and chord.typesText()) {
                try problems.add(.warning, line, "キー \"{s}\" を global に割り当てると、この文字を入力できなくなります", .{text});
            }
            try self.tables.getPtr(context).put(a, chord, binding);
        }
    }
};

fn expectTable(value: toml.Value, name: []const u8, problems: *Problems) Allocator.Error!?*const toml.Table {
    switch (value.data) {
        .table => |table| return table,
        else => {
            try problems.add(.err, value.line, "{s} はテーブルで書きます", .{name});
            return null;
        },
    }
}

fn findSkkContext(name: []const u8) ?Context {
    for (std.enums.values(Context)) |context| {
        const full = @tagName(context);
        if (std.mem.startsWith(u8, full, "skk.") and std.mem.eql(u8, full["skk.".len..], name)) return context;
    }
    return null;
}

/// 誤りなら `problems` に足して null を返す。
fn readBinding(
    arena: Allocator,
    context: Context,
    key: []const u8,
    value: toml.Value,
    problems: *Problems,
) Allocator.Error!?Binding {
    var name: []const u8 = undefined;
    var send_text: ?[]const u8 = null;
    switch (value.data) {
        .string => |text| {
            if (std.mem.eql(u8, text, "none")) return .none;
            if (std.mem.eql(u8, text, "pass")) return .pass;
            name = text;
        },
        .table => |table| {
            var action_name: ?[]const u8 = null;
            var it = table.entries.iterator();
            while (it.next()) |entry| {
                const field = entry.key_ptr.*;
                const target = if (std.mem.eql(u8, field, "action"))
                    &action_name
                else if (std.mem.eql(u8, field, "text"))
                    &send_text
                else {
                    try problems.add(.err, entry.value_ptr.line, "キー \"{s}\": 知らない項目です: {s}", .{ key, field });
                    return null;
                };
                target.* = switch (entry.value_ptr.data) {
                    .string => |text| text,
                    else => {
                        try problems.add(.err, entry.value_ptr.line, "キー \"{s}\": {s} は文字列で書きます", .{ key, field });
                        return null;
                    },
                };
            }
            name = action_name orelse {
                try problems.add(.err, value.line, "キー \"{s}\": action がありません", .{key});
                return null;
            };
        },
        else => {
            try problems.add(.err, value.line, "キー \"{s}\": Action の名前を文字列で書きます", .{key});
            return null;
        },
    }

    const action = std.meta.stringToEnum(Action, name) orelse {
        try problems.add(.err, value.line, "キー \"{s}\": 知らない Action です: {s}", .{ key, name });
        return null;
    };
    if (!action.allowedIn(context)) {
        try problems.add(.err, value.line, "キー \"{s}\": {s} は {s} では使えません", .{ key, name, @tagName(context) });
        return null;
    }
    if (action == .send_text) {
        const text = send_text orelse "";
        if (text.len == 0) {
            try problems.add(.err, value.line, "キー \"{s}\": 送る文字列を {{ action = \"send_text\", text = \"...\" }} と書きます", .{key});
            return null;
        }
        return .{ .send_text = try arena.dupe(u8, text) };
    }
    if (send_text != null) {
        try problems.add(.err, value.line, "キー \"{s}\": text は send_text でだけ使えます", .{key});
        return null;
    }
    return .{ .action = action };
}

fn parseErrorMessage(err: Chord.ParseError) []const u8 {
    return switch (err) {
        error.Empty => "キーが空です",
        error.Sequence => "複数キーの連続には対応していません",
        error.UnknownModifier => "知らない修飾キーです（ctrl、alt、shift、super を小文字で書きます）",
        error.DuplicateModifier => "同じ修飾キーが重なっています",
        error.UnknownKey => "知らないキーです（空白は space と書きます）",
        error.ShiftWithChar => "shift を付けず、入力される文字そのものを書きます（shift+x ではなく X）",
        error.UppercaseWithModifier => "修飾付きの文字は小文字で書きます（ctrl+C ではなく ctrl+shift+c）",
    };
}

// ---- テスト ----

const testing = std.testing;

const Loaded = struct {
    keymap: Keymap,
    problems: Problems,

    fn init(source: []const u8) !Loaded {
        var diag: toml.Diagnostic = .{};
        var doc = try toml.parse(testing.allocator, source, &diag);
        defer doc.deinit();
        var problems: Problems = .init(testing.allocator);
        errdefer problems.deinit();
        return .{ .keymap = try .load(testing.allocator, doc.root, &problems), .problems = problems };
    }

    fn deinit(self: *Loaded) void {
        self.keymap.deinit();
        self.problems.deinit();
    }

    fn expectAction(self: *const Loaded, context: Context, key: []const u8, action: Action) !void {
        const binding = self.keymap.get(context, try .parse(key)) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(action, binding.action);
    }
};

fn expectSameKeymap(a: *const Keymap, b: *const Keymap) !void {
    for (std.enums.values(Context)) |context| {
        const x = a.tables.getPtrConst(context);
        const y = b.tables.getPtrConst(context);
        try testing.expectEqual(x.count(), y.count());
        for (x.keys(), x.values()) |chord, binding| {
            try testing.expectEqualDeep(@as(?Binding, binding), y.get(chord));
        }
    }
}

fn expectProblem(line: u32, source: []const u8) !void {
    var loaded: Loaded = try .init(source);
    defer loaded.deinit();
    errdefer std.debug.print("入力: {s}\n", .{source});
    try testing.expectEqual(1, loaded.problems.list.items.len);
    try testing.expect(loaded.problems.hasErrors());
    try testing.expectEqual(line, loaded.problems.list.items[0].line);
}

test "既定値に誤りも警告もない" {
    var loaded: Loaded = try .init("");
    defer loaded.deinit();
    for (loaded.problems.list.items) |p| std.debug.print("{d}: {s}\n", .{ p.line, p.message });
    try testing.expectEqual(0, loaded.problems.list.items.len);
    for (std.enums.values(Context)) |context| {
        try testing.expect(loaded.keymap.tables.getPtrConst(context).count() > 0);
    }
}

test "7章の表にあるキーを引ける" {
    var loaded: Loaded = try .init("");
    defer loaded.deinit();
    try loaded.expectAction(.@"skk.ascii", "ctrl+j", .@"skk.kakutei");
    try loaded.expectAction(.@"skk.kana", "L", .@"skk.zenkaku_mode");
    try loaded.expectAction(.@"skk.kana", "l", .@"skk.ascii_mode");
    try loaded.expectAction(.@"skk.midashi", "space", .@"skk.start_henkan");
    try loaded.expectAction(.@"skk.midashi", "\\", .@"skk.input_by_code");
    try loaded.expectAction(.@"skk.henkan", "x", .@"skk.previous_candidate");
    try loaded.expectAction(.@"skk.henkan", "X", .@"skk.delete_candidate");
    try loaded.expectAction(.@"skk.list", ".", .@"skk.register_word");

    // SKK が使わず、ローマ字やシェルへ回すキー
    try testing.expectEqual(null, loaded.keymap.get(.@"skk.kana", try .parse("x")));
    try testing.expectEqual(null, loaded.keymap.get(.@"skk.midashi", try .parse("x")));
    try testing.expectEqual(null, loaded.keymap.get(.@"skk.kana", try .parse("enter")));
    try testing.expectEqual(null, loaded.keymap.get(.@"skk.kana", try .parse("space")));
    try testing.expectEqual(null, loaded.keymap.get(.@"skk.henkan", try .parse("tab")));

    // 入力された文字から作っても同じキーになる
    const next = loaded.keymap.get(.@"skk.henkan", .fromChar(' ')).?;
    try testing.expectEqual(Action.@"skk.next_candidate", next.action);
}

test "Ctrl+[ は、どの文脈でも Esc と同じ" {
    var loaded: Loaded = try .init("");
    defer loaded.deinit();
    for (std.enums.values(Context)) |context| {
        try testing.expectEqualDeep(loaded.keymap.get(context, try .parse("escape")), loaded.keymap.get(context, try .parse("ctrl+[")));
    }
    try loaded.expectAction(.palette, "ctrl+c", .@"palette.close");
}

test "利用者の設定は書いたキーだけを上書きする" {
    var loaded: Loaded = try .init(
        \\[keys.global]
        \\"shift+ctrl+c" = "none"
        \\"f1" = { action = "tab.new" }
        \\"ctrl+shift+j" = { action = "send_text", text = "\e[A" }
        \\[keys.skk.kana]
        \\"q" = "pass"
        \\"ctrl+t" = "skk.toggle"
        \\"ctrl+v" = "paste"
    );
    defer loaded.deinit();
    try testing.expectEqual(0, loaded.problems.list.items.len);
    try testing.expectEqual(Binding.none, loaded.keymap.get(.global, try .parse("ctrl+shift+c")).?);
    try testing.expectEqual(Binding.pass, loaded.keymap.get(.@"skk.kana", try .parse("q")).?);
    try testing.expectEqualStrings("\x1b[A", loaded.keymap.get(.global, try .parse("ctrl+shift+j")).?.send_text);
    try loaded.expectAction(.global, "f1", .@"tab.new");
    try loaded.expectAction(.global, "ctrl+shift+v", .paste);
    try loaded.expectAction(.@"skk.kana", "ctrl+t", .@"skk.toggle");
}

test "global に文字だけのキーを割り当てると警告する" {
    for ([_][]const u8{ "a", "space", "shift+space", "あ" }) |key| {
        var buf: [64]u8 = undefined;
        var loaded: Loaded = try .init(try std.fmt.bufPrint(&buf, "[keys.global]\n\"{s}\" = \"copy\"", .{key}));
        defer loaded.deinit();
        try testing.expectEqual(1, loaded.problems.list.items.len);
        try testing.expect(!loaded.problems.hasErrors());
        try testing.expectEqual(2, loaded.problems.list.items[0].line);
        try loaded.expectAction(.global, key, .copy);
    }
}

test "設定の誤りを行番号付きで示す" {
    try expectProblem(1, "keys = 1");
    try expectProblem(2, "[keys]\nglobal = 1");
    try expectProblem(2, "[keys]\nskk = 1");
    try expectProblem(1, "[keys.globl]");
    try expectProblem(1, "[keys.skk.hiragana]");
    try expectProblem(1, "[keys.\"skk.kana\"]");
    try expectProblem(2, "[keys.skk]\n\"ctrl+j\" = \"skk.kakutei\"");
    try expectProblem(2, "[keys.global]\n\"f1\" = \"tab.nwe\"");
    try expectProblem(2, "[keys.global]\n\"f1\" = 1");
    try expectProblem(2, "[keys.global]\n\"f1\" = \"skk.kakutei\"");
    try expectProblem(2, "[keys.global]\n\"f1\" = \"confirm.yes\"");
    try expectProblem(2, "[keys.global]\n\"f1\" = \"send_text\"");
    try expectProblem(2, "[keys.global]\n\"f1\" = { text = \"a\" }");
    try expectProblem(2, "[keys.global]\n\"f1\" = { action = \"copy\", text = \"a\" }");
    try expectProblem(2, "[keys.global]\n\"f1\" = { action = \"copy\", txt = \"a\" }");
    try expectProblem(2, "[keys.global]\n\"ctrl+x ctrl+j\" = \"copy\"");
    try expectProblem(3, "[keys.global]\n\"ctrl+shift+a\" = \"copy\"\n\"shift+ctrl+a\" = \"paste\"");
}

test "誤りは最後まで集める" {
    var loaded: Loaded = try .init("[keys.global]\n\"f1\" = \"a\"\n\"f2\" = \"copy\"\n\"f99\" = \"copy\"");
    defer loaded.deinit();
    try testing.expectEqual(2, loaded.problems.list.items.len);
    try testing.expectEqual(4, loaded.problems.list.items[1].line);
}

test "キーの書き方" {
    for ([_][]const u8{
        "a",         "X",         "+",
        "あ",
        "ctrl+j",    "ctrl++",    "ctrl+-",
        "alt+space", "shift+tab", "ctrl+alt+shift+super+printscreen",
    }) |text| {
        var buf: [64]u8 = undefined;
        try testing.expectEqualStrings(text, try std.fmt.bufPrint(&buf, "{f}", .{try Chord.parse(text)}));
    }
    try testing.expectEqualDeep(try Chord.parse("ctrl+shift+a"), try Chord.parse("shift+ctrl+a"));

    try testing.expectError(error.Empty, Chord.parse(""));
    try testing.expectError(error.Sequence, Chord.parse("ctrl+x ctrl+j"));
    try testing.expectError(error.UnknownKey, Chord.parse(" "));
    try testing.expectError(error.UnknownKey, Chord.parse("ab"));
    try testing.expectError(error.UnknownKey, Chord.parse("\t"));
    try testing.expectError(error.UnknownModifier, Chord.parse("Ctrl+j"));
    try testing.expectError(error.UnknownModifier, Chord.parse("+a"));
    try testing.expectError(error.UnknownModifier, Chord.parse("ctrl++a"));
    try testing.expectError(error.DuplicateModifier, Chord.parse("ctrl+ctrl+a"));
    try testing.expectError(error.ShiftWithChar, Chord.parse("shift+x"));
    try testing.expectError(error.UppercaseWithModifier, Chord.parse("ctrl+C"));
}

test "書き出した設定を読み直すと同じになる" {
    var first: Loaded = try .init(
        \\[keys.global]
        \\"ctrl+shift+c" = "none"
        \\"ctrl++" = "pass"
        \\"f1" = { action = "send_text", text = "\"\\\e\x00\x7fあ\r\n\t" }
        \\[keys.skk.kana]
        \\'"' = "skk.toggle_kana"
    );
    defer first.deinit();
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try first.keymap.writeToml(&out.writer);

    var second: Loaded = try .init(out.written());
    defer second.deinit();
    try testing.expectEqual(0, second.problems.list.items.len);
    try expectSameKeymap(&first.keymap, &second.keymap);
}

fn loadAndDiscard(gpa: Allocator, root: *const toml.Table) !void {
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    var keymap: Keymap = try .load(gpa, root, &problems);
    keymap.deinit();
}

test "メモリ確保に失敗しても漏れない" {
    var diag: toml.Diagnostic = .{};
    var doc = try toml.parse(testing.allocator,
        \\[keys.global]
        \\"f1" = { action = "send_text", text = "a" }
        \\"f2" = "x"
    , &diag);
    defer doc.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, loadAndDiscard, .{doc.root});
}
