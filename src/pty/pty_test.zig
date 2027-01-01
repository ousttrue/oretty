//! 本物のシェルを動かして確かめる。

const std = @import("std");
const builtin = @import("builtin");
const pty = @import("pty.zig");
const core = @import("../vt/core.zig");
const key_encoder = @import("../vt/key_encoder.zig");
const Grid = @import("../vt/grid.zig").Grid;
const Splitter = @import("../vt/splitter.zig").Splitter;
const testing = std.testing;
const io = testing.io;
const windows = builtin.os.tag == .windows;

/// 設定されていれば、そのフォルダの ConPTY で試す。build.zig が両方で動かす
const bundled_env = "ORETTY_TEST_CONPTY";

/// 擬似端末、VtCore、Grid をつないだもの
const Shell = struct {
    pty: *pty.Pty,
    vt: core.VtCore,
    grid: Grid,
    env: std.process.Environ.Map,
    woken: std.Io.Event = .unset,
    code: ?u32 = null,
    received: usize = 0,
    /// 届いた Kitty Graphics の列の数
    splitter: Splitter = .{ .gpa = testing.allocator },
    graphics: usize = 0,

    fn start(text: []const u8, cwd: ?[]const u8) !*Shell {
        const gpa = testing.allocator;
        const self = try gpa.create(Shell);
        errdefer gpa.destroy(self);
        var base = try testing.environ.createMap(gpa);
        defer base.deinit();
        if (base.get(bundled_env)) |relative| {
            const dir = try std.Io.Dir.cwd().realPathFileAlloc(io, relative, gpa);
            defer gpa.free(dir);
            try testing.expect(pty.useBundledConpty(gpa, io, dir));
        }
        const size: core.Size = .{ .cols = 60, .rows = 10 };
        self.* = .{ .pty = undefined, .vt = undefined, .grid = undefined, .env = try pty.environment(gpa, &base, "test") };
        errdefer self.env.deinit();
        var command = try pty.Command.init(gpa, io, &self.env, text);
        defer command.deinit();
        self.grid = try .init(gpa, size, 100);
        errdefer self.grid.deinit();
        self.vt = .init(gpa, .{ .size = size }, .{ .context = self, .send = receive });
        errdefer self.vt.deinit();
        self.pty = try .start(gpa, io, .{
            .command = &command,
            .env = &self.env,
            .cwd = cwd,
            .size = .{ .cols = size.cols, .rows = size.rows, .cell_width = 8, .cell_height = 16 },
        }, .{ .context = self, .func = wake });
        return self;
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Shell = @ptrCast(@alignCast(context));
        self.grid.apply(event);
        if (event == .reply) self.pty.write(event.reply) catch {};
    }

    fn wake(context: ?*anyopaque) void {
        const self: *Shell = @ptrCast(@alignCast(context.?));
        self.woken.set(io);
    }

    fn destroy(self: *Shell) void {
        self.pty.destroy();
        self.vt.deinit();
        self.splitter.deinit();
        self.grid.deinit();
        self.env.deinit();
        testing.allocator.destroy(self);
    }

    /// 届いた分を画面に反映する。何もなければ少し待つ
    fn step(self: *Shell) void {
        self.woken.reset();
        var buf: [4096]u8 = undefined;
        const n = self.pty.read(&buf);
        self.received += n;
        var rest: []const u8 = buf[0..n];
        while (self.splitter.next(&rest)) |piece| switch (piece) {
            .text => |text| self.vt.write(text),
            .graphics => self.graphics += 1,
        };
        self.code = self.pty.finished();
        if (n == 0 and self.code == null) self.woken.waitTimeout(io, .{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } }) catch {};
    }

    fn screen(self: *Shell) ![]u8 {
        return self.grid.textAlloc(testing.allocator, .{ .line = 0, .col = 0 }, .{ .line = self.grid.end(), .col = 0 });
    }

    fn waitFor(self: *Shell, needle: []const u8) !void {
        const begin = std.Io.Clock.awake.now(io);
        while (true) {
            self.step();
            const text = try self.screen();
            defer testing.allocator.free(text);
            if (std.mem.indexOf(u8, text, needle) != null) return;
            if (begin.untilNow(io, .awake).toMilliseconds() > 10_000) {
                std.debug.print("「{s}」が出ない。画面:\n{s}\n", .{ needle, text });
                return error.Timeout;
            }
        }
    }

    fn waitExit(self: *Shell) !u32 {
        const begin = std.Io.Clock.awake.now(io);
        while (begin.untilNow(io, .awake).toMilliseconds() < 10_000) {
            self.step();
            if (self.code) |code| return code;
        }
        return error.Timeout;
    }
};

fn choose(comptime on_windows: []const u8, comptime on_linux: []const u8) []const u8 {
    return if (windows) on_windows else on_linux;
}

test "出力と終了コード" {
    const s = try Shell.start(choose("cmd.exe /d /c \"echo hello&exit 7\"", "sh -c \"echo hello; exit 7\""), null);
    defer s.destroy();
    try testing.expectEqual(7, try s.waitExit());
    const text = try s.screen();
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "hello") != null); // 終わる直前の出力も届く
}

test "環境変数と日本語" {
    const s = try Shell.start(choose(
        "powershell.exe -NoProfile -Command \"[Console]::OutputEncoding=[Text.Encoding]::UTF8; $env:TERM_PROGRAM + [char]0x6F22 + [char]0x5B57 + 'end'\"",
        "sh -c \"echo ${TERM_PROGRAM}漢字end; test -t 0 && echo tty\"",
    ), null);
    defer s.destroy();
    try s.waitFor("oretty漢字end");
    if (!windows) try s.waitFor("tty");
}

test "入力" {
    const s = try Shell.start(choose("cmd.exe /d /q", "sh"), null);
    defer s.destroy();
    try s.pty.write(choose("set /a 1200+34\r", "echo $((1200+34))\r"));
    try s.waitFor("1234");
    try s.pty.write("exit 3\r");
    try testing.expectEqual(3, try s.waitExit());
    // 終わった後に書いても落ちない
    s.pty.write("x") catch {};
    s.pty.resize(.{ .cols = 10, .rows = 5 });
}

test "Ctrl+H が、Ctrl+Backspace と区別されて届く" {
    if (!windows) return error.SkipZigTest;
    const s = try Shell.start("powershell.exe -NoProfile -Command \"[string][char]27 + 'cready'; 1..2 | % { $k = [Console]::ReadKey($true); 'got ' + $k.Modifiers + '+' + $k.Key }\"", null);
    defer s.destroy();
    // 端末を初期化しても、ConPTY が頼み直すので使える
    try s.waitFor("ready");
    var buf: [key_encoder.max_len]u8 = undefined;
    try s.pty.write(key_encoder.encode(try .parse("ctrl+h"), s.vt.modes(), &buf));
    try s.waitFor("got Control+H");
    try s.pty.write(key_encoder.encode(try .parse("ctrl+backspace"), s.vt.modes(), &buf));
    try s.waitFor("got Control+Backspace");
}

test "大きさ" {
    const s = try Shell.start(choose("cmd.exe /d /q", "sh"), null);
    defer s.destroy();
    s.vt.resize(.{ .cols = 50, .rows = 12 });
    s.pty.resize(.{ .cols = 50, .rows = 12, .cell_width = 8, .cell_height = 16 });
    try s.pty.write(choose("mode con\r", "stty size\r"));
    try s.waitFor(choose("50", "12 50"));
}

test "作業フォルダ" {
    const s = try Shell.start(choose("cmd.exe /d /c cd", "sh -c pwd"), choose("C:\\Windows", "/usr"));
    defer s.destroy();
    try s.waitFor(choose("C:\\Windows", "/usr"));
}

test "起動できないとき" {
    try testing.expectError(error.SpawnFailed, Shell.start(choose("C:\\no\\such.exe", "/no/such"), null));
    try testing.expectError(error.SpawnFailed, Shell.start(choose("cmd.exe", "sh"), choose("C:\\no\\such", "/no/such")));
}

const endless = choose("cmd.exe /d /c \"for /l %i in (0,0,1) do @echo yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy\"", "yes");

test "出力が止まらない間に閉じる" {
    for (0..3) |i| {
        const s = try Shell.start(endless, null);
        // 読まずに待ち行列をいっぱいにする場合と、読んでいる途中の場合
        if (i == 0) {
            std.Io.sleep(io, .fromMilliseconds(200), .awake) catch {};
        } else while (s.received < 100_000) s.step();
        const begin = std.Io.Clock.awake.now(io);
        s.destroy();
        try testing.expect(begin.untilNow(io, .awake).toMilliseconds() < 3000);
    }
}

test "Ctrl+C で止まる" {
    const s = try Shell.start(choose("cmd.exe /d /q", "sh"), null);
    defer s.destroy();
    try s.pty.write(choose("for /l %i in (0,0,1) do @echo yyyyyyyy\r", "yes\r"));
    while (s.received < 20_000) s.step();
    try s.pty.write("\x03");
    try s.pty.write(choose("set /a 1200+34\r", "echo $((1200+34))\r"));
    try s.waitFor("1234");
}

test "読まない相手に大量に送っても、待たされない" {
    const s = try Shell.start(choose("cmd.exe /d /c \"ping -n 60 127.0.0.1 >nul\"", "sleep 60"), null);
    const big = try testing.allocator.alloc(u8, 4 * 1024 * 1024);
    defer testing.allocator.free(big);
    @memset(big, 'a');
    const begin = std.Io.Clock.awake.now(io);
    try s.pty.write(big);
    s.destroy();
    try testing.expect(begin.untilNow(io, .awake).toMilliseconds() < 3000);
}

test "SIGHUP を無視する子も終わらせる" {
    if (windows) return error.SkipZigTest;
    const s = try Shell.start("sh -c \"trap '' HUP; echo ready; while :; do sleep 1; done\"", null);
    try s.waitFor("ready");
    const pid = s.pty.backend.pid;
    s.destroy();
    try testing.expectEqual(.SRCH, std.os.linux.errno(std.os.linux.kill(pid, @fromBackingInt(@intCast(0)))));
}

test "裏のプロセスが端末を持っていても、シェルが終われば終わる" {
    if (windows) return error.SkipZigTest;
    const s = try Shell.start("sh -c \"sleep 5 & echo done; exit 4\"", null);
    defer s.destroy();
    const begin = std.Io.Clock.awake.now(io);
    try testing.expectEqual(4, try s.waitExit());
    try testing.expect(begin.untilNow(io, .awake).toMilliseconds() < 3000);
}

test "大量の出力が、欠けず順番どおりに届く" {
    if (windows) return error.SkipZigTest; // ConPTY は画面を描き直すので、バイト列は一致しない
    const s = try Shell.start("sh -c \"seq 1 200000\"", null);
    defer s.destroy();
    var expected: u32 = 1;
    var value: u32 = 0;
    var buf: [777]u8 = undefined;
    while (s.pty.finished() == null) {
        const n = s.pty.read(&buf);
        for (buf[0..n]) |c| switch (c) {
            '0'...'9' => value = value * 10 + (c - '0'),
            '\r' => {},
            '\n' => {
                try testing.expectEqual(expected, value);
                expected += 1;
                value = 0;
            },
            else => return error.TestUnexpectedResult,
        };
        if (n == 0) std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
    }
    try testing.expectEqual(200_001, expected);
}

test "大量の入力が、欠けずに届く" {
    if (windows) return error.SkipZigTest;
    const s = try Shell.start("sh -c \"stty raw -echo; echo ready; head -c 1000000 | cksum\"", null);
    defer s.destroy();
    try s.waitFor("ready");
    const big = try testing.allocator.alloc(u8, 1_000_000);
    defer testing.allocator.free(big);
    for (big, 0..) |*c, i| c.* = @truncate(i *% 31 +% i / 256);
    var rest: []const u8 = big;
    while (rest.len > 0) {
        const n = @min(rest.len, 70_001);
        try s.pty.write(rest[0..n]);
        rest = rest[n..];
    }
    var crc: std.hash.crc.@"CRC-32/CKSUM" = .init();
    crc.update(big);
    var length: usize = big.len; // cksum は最後に長さも加える
    while (length > 0) : (length >>= 8) crc.update(&.{@as(u8, @truncate(length))});
    var expected: [32]u8 = undefined;
    try s.waitFor(try std.fmt.bufPrint(&expected, "{d} 1000000", .{crc.final()}));
}

test "開いているファイルを、シェルに渡さない" {
    if (windows) return error.SkipZigTest;
    const linux = std.os.linux;
    const leaked = linux.open("/dev/null", .{}, 0); // CLOEXEC なし
    try testing.expectEqual(.SUCCESS, linux.errno(leaked));
    defer _ = linux.close(@intCast(leaked));
    const s = try Shell.start("sh -c \"for f in /proc/$$/fd/*; do readlink $f; done; echo end\"", null);
    defer s.destroy();
    try s.waitFor("end");
    const text = try s.screen();
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "/dev/pts/") != null);
    try testing.expect(std.mem.indexOf(u8, text, "/dev/null") == null);
}

test "読むのが遅くても、終わる直前の出力が欠けない" {
    if (windows) return error.SkipZigTest;
    const s = try Shell.start("sh -c \"head -c 264000 /dev/zero | tr '\\0' x; echo end\"", null);
    defer s.destroy();
    // 待ち行列（256 KiB）を少しあふれさせ、残りを読み取りスレッドに持たせておく
    std.Io.sleep(io, .fromMilliseconds(800), .awake) catch {};
    const buf = try testing.allocator.alloc(u8, 1024 * 1024);
    defer testing.allocator.free(buf);
    var total: usize = 0;
    while (s.pty.finished() == null) total += s.pty.read(buf);
    try testing.expectEqual(264_000 + "end\r\n".len, total);
}

test "裏のプロセスが出力し続けても、シェルが終われば終わる" {
    if (windows) return error.SkipZigTest;
    const s = try Shell.start("sh -c \"yes & exit 4\"", null);
    defer s.destroy();
    try testing.expectEqual(4, try s.waitExit());
}

test "画像の列が、欠けずに順序どおり届く" {
    var env = try testing.environ.createMap(testing.allocator);
    defer env.deinit();
    // OS 標準の ConPTY は捨てる
    if (windows and env.get(bundled_env) == null) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = "begin\n" ++ "\x1b_Ga=T,m=1;" ++ @as([4096]u8, @splat('A')) ++ "\x1b\\";
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(testing.allocator);
    for (0..50) |_| try file.appendSlice(testing.allocator, data);
    try file.appendSlice(testing.allocator, "\nend\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "image", .data = file.items });
    var buf: [200]u8 = undefined;
    const s = try Shell.start(try std.fmt.bufPrint(&buf, choose("cmd.exe /d /c type .zig-cache\\tmp\\{s}\\image", "cat .zig-cache/tmp/{s}/image"), .{&tmp.sub_path}), null);
    defer s.destroy();
    try s.waitFor("end");
    try testing.expectEqual(50, s.graphics);
}
