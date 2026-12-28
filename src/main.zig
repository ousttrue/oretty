//! 起動。

const std = @import("std");
const builtin = @import("builtin");
const App = @import("app/app.zig").App;
const config_mod = @import("app/config.zig");
const Config = config_mod.Config;
const Problems = @import("app/problems.zig").Problems;

pub fn main(init: std.process.Init) !void {
    if (builtin.os.tag == .windows) {
        // 作業フォルダに置かれた DLL を読み込まない。GLFW は DLL を名前だけで読む
        if (SetDefaultDllDirectories(load_library_search_default_dirs) == 0) return error.UnsafeDllSearch;
    }
    const gpa = init.gpa;
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    const path = try config_mod.defaultPath(init.arena.allocator(), builtin.os.tag, init.environ_map);
    var config = blk: {
        if (path) |p| if (try Config.loadFile(gpa, init.io, p, &problems)) |loaded| break :blk loaded;
        var ignored: Problems = .init(gpa);
        defer ignored.deinit();
        break :blk (try Config.load(gpa, "", &ignored)).?;
    };
    defer config.deinit();

    var app: App = undefined;
    app.init(gpa, init.io, init.environ_map, &config) catch |err| {
        showFatal(err);
        return err;
    };
    defer app.deinit();
    for (problems.list.items) |p| {
        app.notice("config.toml {d} 行目: {s}{s}", .{ p.line, if (p.severity == .warning) "（警告）" else "", p.message });
    }
    app.run();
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
