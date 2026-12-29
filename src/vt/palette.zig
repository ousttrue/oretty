//! 1つの端末の色。設定の配色に、アプリが変えた分（OSC 4、10、11、12）を重ねる。

const std = @import("std");

pub const Rgb = [3]u8;

pub const Palette = struct {
    default_fg: Rgb = @splat(0xFF),
    default_bg: Rgb = @splat(0),
    ansi: [16]Rgb = @splat(@splat(0)),
    /// アプリが変えた色。並びは Slot
    changed: [slots]?Rgb = @splat(null),

    /// 0 から 255 は色の番号
    pub const Slot = u16;
    pub const foreground = 256;
    pub const background = 257;
    pub const cursor = 258;
    const slots = 259;

    /// カーソルの色は、アプリが変えなければ文字の色
    pub fn get(self: *const Palette, slot: Slot) Rgb {
        return self.changed[slot] orelse switch (slot) {
            foreground => self.default_fg,
            background => self.default_bg,
            cursor => self.get(foreground),
            else => self.indexed(@intCast(slot)),
        };
    }

    /// xterm の256色
    fn indexed(self: *const Palette, n: u8) Rgb {
        if (n < 16) return self.ansi[n];
        if (n >= 232) return @splat(8 + (n - 232) * 10);
        const i = n - 16;
        var out: Rgb = undefined;
        for (&out, [_]u8{ i / 36, i / 6 % 6, i % 6 }) |*c, level| c.* = if (level == 0) 0 else 55 + level * 40;
        return out;
    }

    pub fn resetIndexed(self: *Palette) void {
        @memset(self.changed[0..256], null);
    }
};

/// X11 の書き方のうち、`rgb:r/g/b`（1桁から4桁ずつ）と `#rrggbb`（同じく1桁から4桁ずつ）。色の名前は読まない
pub fn parse(text: []const u8) ?Rgb {
    var out: Rgb = undefined;
    if (std.mem.startsWith(u8, text, "rgb:")) {
        var it = std.mem.splitScalar(u8, text[4..], '/');
        for (&out) |*c| {
            const part = it.next() orelse return null;
            const value = hex(part) orelse return null;
            // f も ffff も、一番明るい色
            const max = (@as(u32, 1) << @intCast(part.len * 4)) - 1;
            c.* = @intCast((@as(u32, value) * 255 + max / 2) / max);
        }
        return if (it.next() == null) out else null;
    }
    if (text.len < 4 or text.len > 13 or text[0] != '#' or (text.len - 1) % 3 != 0) return null;
    const digits = (text.len - 1) / 3;
    for (&out, 0..) |*c, i| {
        const value = hex(text[1 + i * digits ..][0..digits]) orelse return null;
        // こちらは上の桁だけを書く形。足りない下の桁は 0 とみなす
        c.* = @intCast((@as(u32, value) << @intCast(16 - digits * 4)) >> 8);
    }
    return out;
}

/// 1桁から4桁。parseInt は符号や `_` も読むので、1文字ずつ見る
fn hex(text: []const u8) ?u16 {
    if (text.len == 0 or text.len > 4) return null;
    var out: u16 = 0;
    for (text) |c| out = out << 4 | (std.fmt.charToDigit(c, 16) catch return null);
    return out;
}

const testing = std.testing;

test "色の書き方" {
    try testing.expectEqual(Rgb{ 0x12, 0xAB, 0xFF }, parse("rgb:12/ab/FF").?);
    try testing.expectEqual(Rgb{ 0xFF, 0x00, 0x88 }, parse("rgb:f/0/8").?);
    try testing.expectEqual(Rgb{ 0x12, 0xFF, 0x00 }, parse("rgb:1212/ffff/0000").?);
    try testing.expectEqual(Rgb{ 0x12, 0xAB, 0xFF }, parse("#12abff").?);
    try testing.expectEqual(Rgb{ 0xF0, 0x00, 0x80 }, parse("#f08").?);
    try testing.expectEqual(Rgb{ 0x12, 0xAB, 0xFF }, parse("#123abcfff").?);
    try testing.expectEqual(Rgb{ 0x12, 0xAB, 0xFF }, parse("#1234abcdffff").?);
    for ([_][]const u8{ "", "#", "rgb:", "rgb:1/2", "rgb:1/2/3/4", "rgb:1//3", "rgb:12345/0/0", "rgb:+1/0/0", "#1234567", "#12345g", "#1_2_3_", "red", "?" }) |bad| {
        try testing.expectEqual(null, parse(bad));
    }
}

test "256色の番号" {
    var p: Palette = .{};
    p.ansi[1] = .{ 1, 2, 3 };
    try testing.expectEqual(Rgb{ 1, 2, 3 }, p.get(1));
    try testing.expectEqual(Rgb{ 0, 0, 0 }, p.get(16));
    try testing.expectEqual(Rgb{ 255, 135, 0 }, p.get(208));
    try testing.expectEqual(Rgb{ 238, 238, 238 }, p.get(255));
}
