//! `oretty --init` と、操作 `app.init`。設定ファイルと、SKK の辞書を置くフォルダを用意し、残りの手順を示す。
//! Linux では、アプリの一覧にも登録する。
//!
//! 何度実行してもよい。すでにある設定と辞書は書き換えない。辞書は GPL なので、自動では取ってこない。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const Writer = std.Io.Writer;
const config_mod = @import("config.zig");
const Config = config_mod.Config;
const Problems = @import("problems.zig").Problems;
const Dict = @import("../skk/dict.zig").Dict;
const xdg_entry = @import("xdg_entry.zig");

const large_name = "SKK-JISYO.L";
const large_url = "https://raw.githubusercontent.com/skk-dev/dict/master/" ++ large_name;

// #:schema は先頭に置き、空行で区切る。tombi や taplo が、項目の補完と検査に使う
const header = "#:schema " ++ config_mod.schema_url ++ "\n\n" ++
    \\# oretty の設定。保存すると、動いている oretty にもすぐ反映される。
    \\# 「#size = 12.0」のように # の直後から始まる行が設定で、書いてある値は既定値。
    \\# 行頭の # を外して値を変えると、その項目だけが既定から変わる。
    \\# 今の設定は oretty --dump-config で確かめられる。
    \\
    \\
;

const footer =
    \\
    \\# タブのいる場所で、配色と印を変える例。使うときは、各行の「# 」を外す。
    \\# [[rules]]
    \\# host = "prod-*"          SSH の先。ほかに cwd（フォルダ）と title（題名）
    \\# scheme = "dracula"
    \\# mark = "🔥"
    \\
;

/// すべて行う。1つ失敗しても、残りは続ける。exe は今の実行ファイル
pub fn all(gpa: Allocator, io: Io, env: *const std.process.Environ.Map, exe: []const u8, out: *Writer) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const os = builtin.os.tag;
    const path = try config_mod.defaultPath(arena, os, env) orelse {
        try out.writeAll("設定ファイルの場所が決まりません。環境変数 " ++ (if (os == .windows) "APPDATA" else "HOME") ++ " がありません\n");
        return false;
    };
    var ok = try run(gpa, io, path, config_mod.homeDir(os, env), out);
    if (os == .linux) {
        try out.writeByte('\n');
        const data_home = try config_mod.dataHome(arena, env) orelse {
            try out.writeAll("アプリを登録する場所が決まりません。環境変数 HOME がありません\n");
            return false;
        };
        if (!try xdg_entry.run(arena, io, data_home, exe, out)) ok = false;
    }
    return ok;
}

/// 設定と辞書。したことと、残りの手順を `out` に書く。false なら、用意できなかったものがある。
fn run(gpa: Allocator, io: Io, config_path: []const u8, home: []const u8, out: *Writer) !bool {
    const created = createConfig(gpa, io, config_path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try out.print("設定ファイルを作れません: {s}: {s}\n", .{ config_path, @errorName(err) });
            return false;
        },
    };
    try out.print("設定ファイル: {s}（{s}）\n", .{ config_path, if (created) "作りました" else "すでにあるので、そのままにしました" });

    var problems: Problems = .init(gpa);
    defer problems.deinit();
    const loaded = try Config.loadFile(gpa, io, config_path, &problems);
    for (problems.list.items) |problem| try out.print("  {f}\n", .{problem});
    var config = loaded orelse {
        try out.writeAll("設定の誤りを直してから、もう一度実行してください。\n");
        return false;
    };
    defer config.deinit();

    if (config.skk.dictionaries.len == 0) {
        try out.writeAll("SKK の辞書: 設定の skk.dictionaries が空なので、使いません\n");
        return true;
    }
    var ok = true;
    for (config.skk.dictionaries) |written| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        if (!try prepareDictionary(gpa, arena.allocator(), io, written, home, out)) ok = false;
    }
    return ok;
}

/// なければ作って true。あれば触らず false。
fn createConfig(gpa: Allocator, io: Io, path: []const u8) !bool {
    var text: Writer.Allocating = .init(gpa);
    defer text.deinit();
    writeTemplate(gpa, &text.writer) catch return error.OutOfMemory;

    // 中身を書き終えてから名前を付ける。そのときにファイルがあれば失敗し、上書きしない
    var atomic = try Dir.cwd().createFileAtomic(io, path, .{ .make_path = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, text.written());
    atomic.link(io) catch |err| switch (err) {
        error.PathAlreadyExists => return false,
        else => |e| return e,
    };
    return true;
}

/// 既定の設定を、見出し以外はコメントにして書く。
/// 値をそのまま書くと、後で既定値を直しても、古い値のまま残ってしまう。
fn writeTemplate(gpa: Allocator, out: *Writer) !void {
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    var config = (try Config.load(gpa, "", &problems)).?;
    defer config.deinit();
    var full: Writer.Allocating = .init(gpa);
    defer full.deinit();
    try config.writeToml(&full.writer);

    try out.writeAll(header);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, full.written(), "\n"), '\n');
    while (lines.next()) |line| {
        if (line.len > 0 and line[0] != '[' and line[0] != '#') try out.writeByte('#'); // 説明の行は「# 」で始まるので見分けられる
        try out.print("{s}\n", .{line});
    }
    try out.writeAll(footer);
}

fn prepareDictionary(gpa: Allocator, arena: Allocator, io: Io, written: []const u8, home: []const u8, out: *Writer) !bool {
    const path = try arena.dupe(u8, try config_mod.expandHome(arena, written, home));
    if (builtin.os.tag == .windows) std.mem.replaceScalar(u8, path, '/', '\\');

    if (Dict.loadFile(gpa, io, path)) |loaded| {
        var dict = loaded;
        defer dict.deinit(gpa);
        try out.print("SKK の辞書: {s}（使えます。見出し {d} 件）\n", .{ path, dict.okuri_ari.len + dict.okuri_nasi.len });
        return true;
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => {},
        else => {
            try out.print("SKK の辞書を読めません: {s}: {s}\n", .{ path, @errorName(err) });
            return false;
        },
    }

    // 相対パスは起動した場所で変わるので、フォルダを作らない
    if (std.fs.path.isAbsolute(path)) if (std.fs.path.dirname(path)) |folder| {
        Dir.cwd().createDirPath(io, folder) catch |err| {
            try out.print("辞書のフォルダを作れません: {s}: {s}\n", .{ folder, @errorName(err) });
            return false;
        };
    };
    try out.print("SKK の辞書: {s}（まだありません）\n", .{path});
    if (std.mem.eql(u8, std.fs.path.basename(path), large_name)) {
        try out.print(
            \\
            \\  次のコマンドで辞書を置いてください（約 4.5 MB、GPL v2 以降）:
            \\
            \\    {s} -fL -o "{s}" {s}
            \\
            \\  置いたら oretty を開き直し、Ctrl+J でかな入力に切り替えます。
            \\
        , .{ if (builtin.os.tag == .windows) "curl.exe" else "curl", path, large_url });
    } else try out.writeAll("  この場所に辞書ファイルを置いてください。\n");
    return true;
}

// ---- テスト ----

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    /// 絶対パス
    home: []const u8,
    config: []const u8,
    out: Writer.Allocating,

    fn init(self: *Fixture) !void {
        self.tmp = testing.tmpDir(.{});
        self.arena = .init(testing.allocator);
        const a = self.arena.allocator();
        self.home = try self.tmp.dir.realPathFileAlloc(testing.io, ".", a);
        self.config = try std.fs.path.join(a, &.{ self.home, "new", "oretty", "config.toml" });
        self.out = .init(testing.allocator);
    }

    fn deinit(self: *Fixture) void {
        self.out.deinit();
        self.arena.deinit();
        self.tmp.cleanup();
    }

    fn call(self: *Fixture) !bool {
        self.out.clearRetainingCapacity();
        return run(testing.allocator, testing.io, self.config, self.home, &self.out.writer);
    }

    fn put(self: *Fixture, name: []const u8, data: []const u8) !void {
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
    }

    fn expectConfig(self: *Fixture, expected: []const u8) !void {
        const text = try self.tmp.dir.readFileAlloc(testing.io, "new/oretty/config.toml", self.arena.allocator(), .unlimited);
        try testing.expectEqualStrings(expected, text);
    }

    fn expectSaid(self: *Fixture, part: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{self.out.written()});
        try testing.expect(std.mem.indexOf(u8, self.out.written(), part) != null);
    }
};

test "設定と辞書のフォルダを作り、辞書の置き方を示す" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(try f.call());
    try f.expectSaid("作りました");
    try f.expectSaid("まだありません");
    try f.expectSaid(large_url);

    try f.put(".skk/" ++ large_name, "かんじ /漢字/\nあい /愛/\n"); // フォルダはできている
    try testing.expect(try f.call());
    try f.expectSaid("そのままにしました");
    try f.expectSaid("見出し 2 件");
}

test "すでにある設定は書き換えず、書かれた辞書の場所を使う" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.tmp.dir.createDirPath(testing.io, "new/oretty");
    const mine = "[skk]\ndictionaries = [\"~/a/my.dict\"]\n";
    try f.put("new/oretty/config.toml", mine);
    try testing.expect(try f.call());
    try f.expectConfig(mine);
    try f.expectSaid("この場所に");
    try testing.expect(std.mem.indexOf(u8, f.out.written(), "curl") == null);
    try f.tmp.dir.access(testing.io, "a", .{});
    try testing.expectError(error.FileNotFound, f.tmp.dir.access(testing.io, ".skk", .{}));

    const broken = "[skk]\nx = 1\n";
    try f.put("new/oretty/config.toml", broken);
    try testing.expect(!try f.call());
    try f.expectSaid("2 行目");
    try f.expectConfig(broken);

    try f.put("new/oretty/config.toml", "[skk]\ndictionaries = []\n");
    try testing.expect(try f.call());
    try f.expectSaid("使いません");
}

test "Linux では、アプリの登録もまとめて行う" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var env: std.process.Environ.Map = .init(f.arena.allocator());
    try testing.expect(!try all(testing.allocator, testing.io, &env, "/x/oretty", &f.out.writer));
    for ([_][]const u8{ "APPDATA", "HOME", "USERPROFILE" }) |name| try env.put(name, f.home);
    try testing.expect(try all(testing.allocator, testing.io, &env, "/x/oretty", &f.out.writer));
    try f.expectSaid("作りました");
    const linux = builtin.os.tag == .linux;
    try testing.expectEqual(linux, std.mem.indexOf(u8, f.out.written(), "アプリの一覧に登録しました: /x/oretty") != null);
    if (linux) try f.tmp.dir.access(testing.io, ".local/share/applications/oretty.desktop", .{});
}

test "書いた設定は既定と同じで、# を外しても同じになる" {
    var template: Writer.Allocating = .init(testing.allocator);
    defer template.deinit();
    try writeTemplate(testing.allocator, &template.writer);
    var active: Writer.Allocating = .init(testing.allocator);
    defer active.deinit();
    var lines = std.mem.splitScalar(u8, template.written()[header.len..], '\n');
    while (lines.next()) |line| {
        try testing.expect(line.len == 0 or line[0] == '[' or line[0] == '#');
        try active.writer.print("{s}\n", .{if (line.len > 1 and line[0] == '#' and line[1] != ' ') line[1..] else line});
    }

    var expected: ?[]const u8 = null;
    defer if (expected) |text| testing.allocator.free(text);
    for ([_][]const u8{ "", template.written(), active.written() }) |source| {
        var problems: Problems = .init(testing.allocator);
        defer problems.deinit();
        var config = (try Config.load(testing.allocator, source, &problems)).?;
        defer config.deinit();
        try testing.expectEqual(0, problems.list.items.len);
        var out: Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try config.writeToml(&out.writer);
        if (expected) |text| try testing.expectEqualStrings(text, out.written()) else expected = try testing.allocator.dupe(u8, out.written());
    }
}
