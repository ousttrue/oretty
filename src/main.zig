//! 起動。

const std = @import("std");
const builtin = @import("builtin");
const App = @import("app/app.zig").App;
const config_mod = @import("app/config.zig");
const Config = config_mod.Config;
const Problems = @import("app/problems.zig").Problems;
const Watcher = @import("app/watcher.zig").Watcher;
const console = @import("app/console.zig");
const setup = @import("app/setup.zig");
const xdg_entry = @import("app/xdg_entry.zig");

pub fn main(init: std.process.Init) !u8 {
    if (builtin.os.tag == .windows) {
        // 作業フォルダに置かれた DLL を読み込まない。GLFW は DLL を名前だけで読む
        if (SetDefaultDllDirectories(load_library_search_default_dirs) == 0) return error.UnsafeDllSearch;
    }
    if (builtin.os.tag == .linux) {
        // クリップボードを渡している途中で相手が閉じても、終わらない
        const linux = std.os.linux;
        const ignore: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
        _ = linux.sigaction(.PIPE, &ignore, null);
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

    // 更新すると今のファイルは名前が変わるので、先に調べておく
    const exe_path = std.process.executablePathAlloc(init.io, init.arena.allocator()) catch "";
    const relaunch = blk: {
        var app: App = undefined;
        app.init(gpa, init.io, init.environ_map, &config, watcher, exe_path) catch |err| {
            showFatal(init, err);
            return err;
        };
        defer app.deinit();
        app.showProblems(&problems);
        app.run();
        break :blk app.relaunch;
    };
    // 配置と個人辞書を保存し終えてから起動する
    if (relaunch) _ = std.process.spawn(init.io, .{
        .argv = &.{exe_path},
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| {
        showText(init, "更新しましたが、起動し直せません。もう一度開いてください");
        return err;
    };
    return 0;
}

const usage =
    \\使い方:
    \\  oretty                 ターミナルを開く
    \\  oretty --init          設定ファイルと、SKK の辞書を置くフォルダを用意する
    \\  oretty --xdg-entry     アプリの一覧とアイコンに登録する（Linux だけ）
    \\  oretty --dump-config   今の設定を、既定値も含めてすべて書き出す
    \\  oretty --version       版を書き出す
    \\
;

/// 終了コードを返す
fn command(init: std.process.Init, args: []const [:0]const u8) !u8 {
    if (args.len == 1) {
        if (std.mem.eql(u8, args[0], "--init")) return setUp(init);
        if (builtin.os.tag == .linux and std.mem.eql(u8, args[0], "--xdg-entry")) return addXdgEntry(init);
        if (std.mem.eql(u8, args[0], "--dump-config")) return dumpConfig(init);
        // 更新のときに、新しい実行ファイルが動くかを確かめるのにも使う
        if (std.mem.eql(u8, args[0], "--version")) {
            try console.write(init.gpa, init.io, .out, "oretty " ++ @import("build_options").version ++ "\n");
            return 0;
        }
    }
    try console.write(init.gpa, init.io, .err, usage);
    return 2;
}

fn setUp(init: std.process.Init) !u8 {
    const path = try config_mod.defaultPath(init.arena.allocator(), builtin.os.tag, init.environ_map) orelse {
        try console.write(init.gpa, init.io, .err, "設定ファイルの場所が決まりません。環境変数 " ++
            (if (builtin.os.tag == .windows) "APPDATA" else "HOME") ++ " がありません\n");
        return 1;
    };
    var text: std.Io.Writer.Allocating = .init(init.gpa);
    defer text.deinit();
    const ok = try setup.run(init.gpa, init.io, path, config_mod.homeDir(builtin.os.tag, init.environ_map), &text.writer);
    try console.write(init.gpa, init.io, if (ok) .out else .err, text.written());
    return if (ok) 0 else 1;
}

fn addXdgEntry(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const data_home = try config_mod.dataHome(arena, init.environ_map) orelse {
        try console.write(init.gpa, init.io, .err, "登録する場所が決まりません。環境変数 HOME がありません\n");
        return 1;
    };
    const exe = std.process.executablePathAlloc(init.io, arena) catch "";
    var text: std.Io.Writer.Allocating = .init(arena);
    const ok = try xdg_entry.run(arena, init.io, data_home, exe, &text.writer);
    try console.write(init.gpa, init.io, if (ok) .out else .err, text.written());
    return if (ok) 0 else 1;
}

fn dumpConfig(init: std.process.Init) !u8 {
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

fn showFatal(init: std.process.Init, err: anyerror) void {
    switch (err) {
        inline error.NoFont => showText(init, "使えるフォントが見つかりません"),
        inline error.WindowUnavailable => showText(init, "ウィンドウを作れません。OpenGL 3.3 が必要です" ++
            if (builtin.os.tag == .linux) "。Linux では Wayland の画面も必要です" else ""),
        else => showText(init, "起動に失敗しました"),
    }
}

fn showText(init: std.process.Init, comptime text: []const u8) void {
    if (builtin.os.tag != .windows) return console.write(init.gpa, init.io, .err, "oretty: " ++ text ++ "\n") catch {};
    const wide = std.unicode.utf8ToUtf16LeStringLiteral;
    _ = MessageBoxW(null, wide(text), wide("oretty"), 0x10);
}

const load_library_search_default_dirs = 0x1000;
extern "kernel32" fn SetDefaultDllDirectories(flags: u32) callconv(.winapi) c_int;
extern "user32" fn MessageBoxW(window: ?*anyopaque, text: [*:0]const u16, title: [*:0]const u16, kind: u32) callconv(.winapi) c_int;
