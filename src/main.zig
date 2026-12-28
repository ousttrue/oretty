//! 起動。

const std = @import("std");
const builtin = @import("builtin");
const App = @import("app/app.zig").App;
const config_mod = @import("app/config.zig");
const Config = config_mod.Config;
const Problems = @import("app/problems.zig").Problems;
const Watcher = @import("app/watcher.zig").Watcher;
const console = @import("app/console.zig");

pub fn main(init: std.process.Init) !u8 {
    if (builtin.os.tag == .windows) {
        // 作業フォルダに置かれた DLL を読み込まない。GLFW は DLL を名前だけで読む
        if (SetDefaultDllDirectories(load_library_search_default_dirs) == 0) return error.UnsafeDllSearch;
    }
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1) return command(init, args[1..]);
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    const path = try config_mod.defaultPath(init.arena.allocator(), builtin.os.tag, init.environ_map);
    const watcher: Watcher = .init(init.io, path);
    var config = blk: {
        if (path) |p| if (try Config.loadFile(gpa, init.io, p, &problems)) |loaded| break :blk loaded;
        var ignored: Problems = .init(gpa);
        defer ignored.deinit();
        break :blk (try Config.load(gpa, "", &ignored)).?;
    };
    defer config.deinit();

    var app: App = undefined;
    app.init(gpa, init.io, init.environ_map, &config, watcher) catch |err| {
        showFatal(err);
        return err;
    };
    defer app.deinit();
    app.showProblems(&problems);
    app.run();
    return 0;
}

const usage =
    \\使い方:
    \\  oretty                 ターミナルを開く
    \\  oretty --dump-config   今の設定を、既定値も含めてすべて書き出す
    \\
;

/// 終了コードを返す
fn command(init: std.process.Init, args: []const [:0]const u8) !u8 {
    if (args.len != 1 or !std.mem.eql(u8, args[0], "--dump-config")) {
        try console.write(init.gpa, init.io, .err, usage);
        return 2;
    }
    var problems: Problems = .init(init.gpa);
    defer problems.deinit();
    const path = try config_mod.defaultPath(init.arena.allocator(), builtin.os.tag, init.environ_map);
    const loaded = if (path) |p| try Config.loadFile(init.gpa, init.io, p, &problems) else try Config.load(init.gpa, "", &problems);
    var text: std.Io.Writer.Allocating = .init(init.gpa);
    defer text.deinit();
    for (problems.list.items) |problem| try text.writer.print("{f}\n", .{problem});
    if (text.written().len > 0) try console.write(init.gpa, init.io, .err, text.written());
    var config = loaded orelse return 1;
    defer config.deinit();
    text.clearRetainingCapacity();
    if (path) |p| try text.writer.print("# 設定ファイル: {s}\n\n", .{p});
    try config.writeToml(&text.writer);
    try console.write(init.gpa, init.io, .out, text.written());
    return 0;
}

fn showFatal(err: anyerror) void {
    if (builtin.os.tag != .windows) return;
    const text = switch (err) {
        inline error.NoFont => std.unicode.utf8ToUtf16LeStringLiteral("使えるフォントが見つかりません"),
        inline error.WindowUnavailable => std.unicode.utf8ToUtf16LeStringLiteral("ウィンドウを作れません。OpenGL 3.3 が必要です"),
        else => std.unicode.utf8ToUtf16LeStringLiteral("起動に失敗しました"),
    };
    _ = MessageBoxW(null, text, std.unicode.utf8ToUtf16LeStringLiteral("oretty"), 0x10);
}

const load_library_search_default_dirs = 0x1000;
extern "kernel32" fn SetDefaultDllDirectories(flags: u32) callconv(.winapi) c_int;
extern "user32" fn MessageBoxW(window: ?*anyopaque, text: [*:0]const u16, title: [*:0]const u16, kind: u32) callconv(.winapi) c_int;
