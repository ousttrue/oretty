//! アプリの一覧とアイコンに、今の実行ファイルを登録する。Linux だけ。`oretty --init` の一部（setup.zig）。
//!
//! 何度実行してもよい。実行ファイルを移したら、もう一度実行する。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const Writer = std.Io.Writer;

const entry = @embedFile("../icon/oretty.desktop");
const icon = @embedFile("../icon/oretty.svg");
// 名前は app_id とそろえる。Wayland は、これでウィンドウとアイコンを結び付ける
const entry_path = "applications/oretty.desktop";
const theme_path = "icons/hicolor";
const icon_path = theme_path ++ "/scalable/apps/oretty.svg";

/// したことを `out` に書く。false なら、登録できなかった。data_home は $XDG_DATA_HOME か ~/.local/share
pub fn run(arena: Allocator, io: Io, data_home: []const u8, exe: []const u8, out: *Writer) !bool {
    if (!std.fs.path.isAbsolute(exe) or !std.unicode.utf8ValidateSlice(exe) or !canWrite(exe)) {
        try out.writeAll("実行ファイルの場所を登録できません。制御文字と % のない場所に移してください\n");
        return false;
    }
    const files = [_][2][]const u8{
        .{ icon_path, icon },
        .{ entry_path, try entryFor(arena, exe) },
    };
    for (files) |file| {
        const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ data_home, file[0] });
        put(io, path, file[1]) catch |err| {
            try out.print("登録できません: {s}: {s}\n", .{ path, @errorName(err) });
            return false;
        };
        try out.print("置きました: {s}\n", .{path});
    }
    try out.print(
        \\アプリの一覧に登録しました: {s}
        \\実行ファイルを移したら、もう一度実行してください。登録を外すには、上の2つのファイルを消します。
        \\
    , .{exe});
    const cache = try std.fmt.allocPrint(arena, "{s}/{s}/icon-theme.cache", .{ data_home, theme_path });
    if (Dir.cwd().access(io, cache, .{})) |_| {
        try out.print("アイコンが出なければ、次のコマンドを実行してください: gtk-update-icon-cache -f -t \"{s}/{s}\"\n", .{ data_home, theme_path });
    } else |_| {}
    return true;
}

/// % は %% と書く決まりだが、GLib は実行ファイルが見つからないとみなして、一覧に出さない
fn canWrite(text: []const u8) bool {
    for (text) |c| if (std.ascii.isControl(c) or c == '%') return false;
    return true;
}

fn put(io: Io, path: []const u8, data: []const u8) !void {
    var atomic = try Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, data);
    try atomic.replace(io);
}

/// PATH に頼らず起動できるように、Exec を絶対パスにする
fn entryFor(arena: Allocator, exe: []const u8) Allocator.Error![]const u8 {
    const line = "\nExec=oretty\n";
    const at = comptime std.mem.indexOf(u8, entry, line).?;
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, entry[0..at] ++ "\nExec=\"");
    for (exe) |c| try text.appendSlice(arena, switch (c) {
        // 引用符の中の決まりと、値の中の \ の決まりが重なる
        '\\' => "\\\\\\\\",
        '"' => "\\\\\"",
        '`' => "\\\\`",
        '$' => "\\\\$",
        else => &.{c},
    });
    try text.appendSlice(arena, "\"\n" ++ entry[at + line.len ..]);
    return text.items;
}

const testing = std.testing;

test "Exec だけを絶対パスに替え、特別な文字を守る" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = try entryFor(arena.allocator(), "/a b/$c\\\"/oretty");
    try testing.expect(std.mem.indexOf(u8, text, "\nExec=\"/a b/\\\\$c\\\\\\\\\\\\\"/oretty\"\nIcon=oretty\n") != null);
    try testing.expect(std.mem.startsWith(u8, text, "[Desktop Entry]\n"));
    try testing.expect(std.mem.endsWith(u8, text, "TerminalEmulator;\n"));
}

test "2つのファイルを置き、もう一度実行すると置き換える" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const home = try std.fmt.allocPrint(a, "{s}/new", .{try tmp.dir.realPathFileAlloc(testing.io, ".", a)});
    for ([_][]const u8{ "/one/oretty", "/two/oretty" }) |exe| {
        var out: Writer.Allocating = .init(a);
        try testing.expect(try run(a, testing.io, home, exe, &out.writer));
        const text = try tmp.dir.readFileAlloc(testing.io, "new/" ++ entry_path, a, .unlimited);
        try testing.expectEqualStrings(try entryFor(a, exe), text);
    }
    try testing.expectEqualStrings(icon, try tmp.dir.readFileAlloc(testing.io, "new/" ++ icon_path, a, .unlimited));
    for ([_][]const u8{ "oretty", "/a\nb/oretty", "/a%b/oretty", "" }) |exe| {
        var out: Writer.Allocating = .init(a);
        try testing.expect(!try run(a, testing.io, home, exe, &out.writer));
    }
}
