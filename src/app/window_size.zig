//! ウィンドウの大きさの保存と復元。位置は扱わない（Wayland ではアプリから決められない）

const std = @import("std");
const Io = std.Io;

pub const WindowSize = struct {
    /// 拡大率が1のときの画素数。最大化しているなら、元に戻したときの大きさ
    width: u16 = 960,
    height: u16 = 600,
    maximized: bool = false,

    const magic = "oretty-window 1 ";
    const min = 200;
    const max = 16384;

    /// 読めなければ null
    pub fn parse(text: []const u8) ?WindowSize {
        if (!std.mem.startsWith(u8, text, magic)) return null;
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text[magic.len..], "\r\n"), ' ');
        const width = std.fmt.parseInt(u16, it.next() orelse return null, 10) catch return null;
        const height = std.fmt.parseInt(u16, it.next() orelse return null, 10) catch return null;
        const state = it.next() orelse return null;
        if (it.next() != null) return null;
        if (width < min or width > max or height < min or height > max) return null;
        const maximized = std.mem.eql(u8, state, "maximized");
        if (!maximized and !std.mem.eql(u8, state, "normal")) return null;
        return .{ .width = width, .height = height, .maximized = maximized };
    }

    pub fn format(self: WindowSize, buf: *[64]u8) []const u8 {
        return std.fmt.bufPrint(buf, magic ++ "{d} {d} {s}\n", .{ self.width, self.height, if (self.maximized) "maximized" else "normal" }) catch unreachable;
    }

    /// ウィンドウの今の大きさ（画素）を覚える。最大化しているときは呼ばない
    pub fn set(self: *WindowSize, width: c_int, height: c_int, scale: f32) void {
        if (width <= 0 or height <= 0 or !(scale > 0)) return;
        self.width = logical(width, scale);
        self.height = logical(height, scale);
    }

    /// GLFW は拡大率を掛けてから切り捨てる。切り上げておかないと、開くたびに1画素ずつ縮む
    fn logical(length: c_int, scale: f32) u16 {
        return @intFromFloat(std.math.clamp(@ceil(@as(f32, @floatFromInt(length)) / scale - 0.001), min, max));
    }

    /// 前の大きさがなければ既定
    pub fn load(io: Io, path: []const u8) WindowSize {
        var buf: [128]u8 = undefined;
        return parse(Io.Dir.cwd().readFile(io, path, &buf) catch return .{}) orelse .{};
    }

    pub fn save(self: WindowSize, io: Io, path: []const u8) !void {
        const cwd = Io.Dir.cwd();
        if (std.fs.path.dirname(path)) |parent| try cwd.createDirPath(io, parent);
        var atomic = try cwd.createFileAtomic(io, path, .{ .replace = true });
        defer atomic.deinit(io);
        var buf: [64]u8 = undefined;
        try atomic.file.writeStreamingAll(io, self.format(&buf));
        try atomic.replace(io);
    }
};

/// Win32 の RECT と同じ並び
pub const Rect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

/// area からはみ出さないように、寄せてから縮める
pub fn fit(window: Rect, area: Rect) Rect {
    const x = fitAxis(window.left, window.right, area.left, area.right);
    const y = fitAxis(window.top, window.bottom, area.top, area.bottom);
    return .{ .left = x[0], .top = y[0], .right = x[1], .bottom = y[1] };
}

fn fitAxis(from: i32, to: i32, low: i32, high: i32) [2]i32 {
    const length = @min(to - from, high - low);
    const start = std.math.clamp(from, low, high - length);
    return .{ start, start + length };
}

const testing = std.testing;

test "書いたものを読むと同じ" {
    for ([_]WindowSize{ .{}, .{ .width = 200, .height = 16384, .maximized = true } }) |size| {
        var buf: [64]u8 = undefined;
        try testing.expectEqual(size, WindowSize.parse(size.format(&buf)).?);
    }
}

test "壊れたものは使わない" {
    for ([_][]const u8{
        "",                             "oretty-window 1 ",                "oretty-window 2 960 600 normal",
        "oretty-window 1 960 600",      "oretty-window 1 960 600 x",       "oretty-window 1 960 600 normal 1",
        "oretty-window 1 0 600 normal", "oretty-window 1 -960 600 normal", "oretty-window 1 960 99999 normal",
    }) |text| try testing.expectEqual(null, WindowSize.parse(text));
}

test "拡大率を除いて持ち、何度開き直しても変わらない" {
    for ([_]f32{ 1, 1.25, 1.5, 1.75, 2 }) |scale| {
        for (300..1500) |pixels| {
            var size: WindowSize = .{};
            size.set(@intCast(pixels), 600, scale);
            const first = size.width;
            size.set(@intFromFloat(@as(f32, @floatFromInt(first)) * scale), 600, scale);
            try testing.expectEqual(first, size.width);
        }
    }
    var size: WindowSize = .{};
    size.set(0, 0, 1);
    try testing.expectEqual(WindowSize{}, size);
}

test fit {
    const area: Rect = .{ .left = 0, .top = 0, .right = 1920, .bottom = 1040 };
    const inside: Rect = .{ .left = 100, .top = 100, .right = 1000, .bottom = 700 };
    try testing.expectEqual(inside, fit(inside, area));
    try testing.expectEqual(Rect{ .left = 120, .top = 40, .right = 1920, .bottom = 1040 }, fit(.{ .left = 300, .top = 300, .right = 2100, .bottom = 1300 }, area));
    try testing.expectEqual(area, fit(.{ .left = 50, .top = 50, .right = 4000, .bottom = 3000 }, area));
    // 左にある画面
    try testing.expectEqual(Rect{ .left = -1920, .top = 0, .right = -920, .bottom = 500 }, fit(.{ .left = -2000, .top = -10, .right = -1000, .bottom = 490 }, .{ .left = -1920, .top = 0, .right = 0, .bottom = 1040 }));
}
