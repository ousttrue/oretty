//! 起動するシェルと環境変数を決める。
//!
//! 作業フォルダからは実行ファイルを探さない。置かれた偽物を起動しないため。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const windows = builtin.os.tag == .windows;

pub const Error = error{ OutOfMemory, EmptyCommand, CommandNotFound };

pub const Command = struct {
    arena: std.heap.ArenaAllocator,
    /// 実行ファイルの絶対パス
    path: [:0]const u8,
    /// POSIX で使う
    argv: [:null]const ?[*:0]const u8,
    /// Windows で使う。引数の区切り方は、起動されるプログラムが決める
    line: []const u8,

    /// text は設定の `terminal.shell`。空なら環境の既定のシェル
    pub fn init(gpa: Allocator, io: std.Io, env: *const Environ.Map, text: []const u8) Error!Command {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const trimmed = std.mem.trim(u8, text, " \t");
        if (trimmed.len == 0) {
            const shell = try defaultShell(a, env);
            const argv = try a.allocSentinel(?[*:0]const u8, 1, null);
            argv[0] = shell;
            const line = try std.fmt.allocPrint(a, "\"{s}\"", .{shell});
            return .{ .arena = arena, .path = shell, .argv = argv, .line = line };
        }
        const words = try split(a, trimmed);
        if (words.len == 0 or words[0].len == 0) return error.EmptyCommand;
        const argv = try a.allocSentinel(?[*:0]const u8, words.len, null);
        for (argv, words) |*out, word| out.* = word;
        const path = try find(a, io, env, words[0]);
        const line = try a.dupe(u8, trimmed);
        // arena を写すのは最後。写した後に確保した分は、返されない
        return .{ .arena = arena, .path = path, .argv = argv, .line = line };
    }

    pub fn deinit(self: *Command) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

fn defaultShell(a: Allocator, env: *const Environ.Map) Error![:0]const u8 {
    if (windows) {
        const root = env.get("SystemRoot") orelse "C:\\Windows";
        return std.fmt.allocPrintSentinel(a, "{s}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", .{root}, 0);
    }
    const shell = env.get("SHELL") orelse "";
    return a.dupeSentinel(u8, if (std.fs.path.isAbsolute(shell)) shell else "/bin/sh", 0);
}

/// 空白で区切る。`"` で囲めば空白を含められる
fn split(a: Allocator, text: []const u8) Error![]const [:0]const u8 {
    var words: std.ArrayList([:0]const u8) = .empty;
    var word: std.ArrayList(u8) = .empty;
    var quoted = false;
    var started = false;
    for (text) |c| {
        if (c == '"') {
            quoted = !quoted;
            started = true;
        } else if (!quoted and (c == ' ' or c == '\t')) {
            if (started) try words.append(a, try word.toOwnedSliceSentinel(a, 0));
            started = false;
        } else {
            try word.append(a, c);
            started = true;
        }
    }
    if (started) try words.append(a, try word.toOwnedSliceSentinel(a, 0));
    return words.items;
}

fn find(a: Allocator, io: std.Io, env: *const Environ.Map, name: []const u8) Error![:0]const u8 {
    if (std.fs.path.isAbsolute(name)) return a.dupeSentinel(u8, name, 0);
    // `./sh` のような相対パスも受け付けない
    if (std.mem.indexOfAny(u8, name, if (windows) "/\\:" else "/") != null) return error.CommandNotFound;
    const file = if (windows and std.fs.path.extension(name).len == 0) try std.fmt.allocPrint(a, "{s}.exe", .{name}) else name;
    var dirs = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", std.fs.path.delimiter);
    while (dirs.next()) |dir| {
        if (!std.fs.path.isAbsolute(dir)) continue;
        const path = try std.fs.path.joinZ(a, &.{ dir, file });
        std.Io.Dir.accessAbsolute(io, path, .{ .execute = !windows }) catch continue;
        return path;
    }
    return error.CommandNotFound;
}

/// 今の環境変数に、端末の種類を表すものを加える
pub fn environment(gpa: Allocator, base: *const Environ.Map, version: []const u8) Allocator.Error!Environ.Map {
    var env = try base.clone(gpa);
    errdefer env.deinit();
    // 別の端末から起動されたとき、その端末の中だと誤解させない
    for ([_][]const u8{ "WT_SESSION", "WT_PROFILE_ID", "KITTY_WINDOW_ID", "VTE_VERSION", "TERMINFO", "TMUX", "TMUX_PANE", "STY", "COLUMNS", "LINES" }) |key| {
        _ = env.orderedRemove(key);
    }
    try env.put("TERM", "xterm-256color");
    try env.put("COLORTERM", "truecolor");
    try env.put("TERM_PROGRAM", "oretty");
    try env.put("TERM_PROGRAM_VERSION", version);
    return env;
}

const testing = std.testing;

test split {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Case = struct { []const u8, []const []const u8 };
    for ([_]Case{
        .{ "sh", &.{"sh"} },
        .{ "  sh  -l ", &.{ "sh", "-l" } },
        .{ "\"C:\\Program Files\\a.exe\" -x \"\"", &.{ "C:\\Program Files\\a.exe", "-x", "" } },
        .{ "a\"b c\"d", &.{"ab cd"} },
    }) |c| {
        const words = try split(arena.allocator(), c[0]);
        try testing.expectEqual(c[1].len, words.len);
        for (c[1], words) |expected, word| try testing.expectEqualStrings(expected, word);
    }
}

test "実行ファイルは PATH の絶対パスからだけ探す" {
    var env: Environ.Map = .init(testing.allocator);
    defer env.deinit();
    const name = if (windows) "cmd" else "sh";
    try env.put("PATH", if (windows) ".;C:\\Windows\\System32" else ".:/bin");
    var found = try Command.init(testing.allocator, testing.io, &env, name ++ " -x");
    defer found.deinit();
    try testing.expectEqualStrings(if (windows) "C:\\Windows\\System32\\cmd.exe" else "/bin/sh", found.path);
    try testing.expectEqualStrings(name ++ " -x", found.line);
    try testing.expectEqual(2, found.argv.len);

    // 長くても、確保したものをすべて返す
    for ([_]usize{ 100, 1000, 10_000 }) |len| {
        const long = try std.mem.concat(testing.allocator, u8, &.{ name, " ", &@as([10_000]u8, @splat('x')) });
        defer testing.allocator.free(long);
        var command = try Command.init(testing.allocator, testing.io, &env, long[0 .. name.len + 1 + len]);
        defer command.deinit();
        try testing.expectEqual(name.len + 1 + len, command.line.len);
    }

    try testing.expectError(error.CommandNotFound, Command.init(testing.allocator, testing.io, &env, "./" ++ name));
    try testing.expectError(error.CommandNotFound, Command.init(testing.allocator, testing.io, &env, "no-such-command-xyz"));
    try testing.expectError(error.EmptyCommand, Command.init(testing.allocator, testing.io, &env, "\"\" x"));
    try env.put("PATH", ".");
    try testing.expectError(error.CommandNotFound, Command.init(testing.allocator, testing.io, &env, name));
}

test environment {
    var base: Environ.Map = .init(testing.allocator);
    defer base.deinit();
    try base.put("TERM", "dumb");
    try base.put("TMUX", "x");
    try base.put("HOME", "/h");
    var env = try environment(testing.allocator, &base, "1.2");
    defer env.deinit();
    try testing.expectEqualStrings("xterm-256color", env.get("TERM").?);
    try testing.expectEqualStrings("1.2", env.get("TERM_PROGRAM_VERSION").?);
    try testing.expectEqualStrings("/h", env.get("HOME").?);
    try testing.expectEqual(null, env.get("TMUX"));
}
