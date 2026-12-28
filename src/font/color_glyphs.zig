//! 色付きの絵文字の表（OpenType の COLR と CPAL）を読む。公開されている仕様から書いた。
//!
//! 単色の図形を下から順に重ねる版 0 だけを扱う。グラデーションのある版 1 は、版 0 の表も持つフォントなら使える。

const std = @import("std");
const font_file = @import("font_file.zig");
const int = font_file.int;

pub const Layer = extern struct {
    /// 塗る形
    glyph: u32,
    /// 下位から R、G、B、A
    color: u32,
};

pub const Colors = struct {
    colr: []const u8,
    cpal: []const u8,

    /// 色付きの字形を持たないフォントなら null
    pub fn open(data: []const u8, index: u32) ?Colors {
        const colr = font_file.tableOf(data, index, "COLR") orelse return null;
        const cpal = font_file.tableOf(data, index, "CPAL") orelse return null;
        if ((int(u16, colr, 2) orelse return null) == 0) return null;
        return .{ .colr = colr, .cpal = cpal };
    }

    /// 重ねる順に返す。入りきらないか、壊れていれば空
    pub fn layers(self: Colors, glyph: u32, out: []Layer) []Layer {
        return self.read(glyph, out) orelse out[0..0];
    }

    fn read(self: Colors, glyph: u32, out: []Layer) ?[]Layer {
        const records: usize = int(u32, self.colr, 4) orelse return null;
        const all: usize = int(u32, self.colr, 8) orelse return null;
        const count = int(u16, self.colr, 12) orelse return null;
        // 字形の番号の順に並んでいる
        var low: usize = 0;
        var high: usize = int(u16, self.colr, 2) orelse return null;
        while (low < high) {
            const mid = (low + high) / 2;
            const at = records + 6 * mid;
            const found = int(u16, self.colr, at) orelse return null;
            if (found < glyph) {
                low = mid + 1;
            } else if (found > glyph) {
                high = mid;
            } else {
                const first = int(u16, self.colr, at + 2) orelse return null;
                const n = int(u16, self.colr, at + 4) orelse return null;
                if (n > out.len or @as(usize, first) + n > count) return null;
                for (out[0..n], first..) |*layer, i| layer.* = .{
                    .glyph = int(u16, self.colr, all + 4 * i) orelse return null,
                    .color = self.color(int(u16, self.colr, all + 4 * i + 2) orelse return null) orelse return null,
                };
                return out[0..n];
            }
        }
        return null;
    }

    fn color(self: Colors, entry: u16) ?u32 {
        // 文字の色を使う指定。端末の色は分からないので白にする
        if (entry == 0xFFFF) return 0xFFFFFFFF;
        if (entry >= (int(u16, self.cpal, 2) orelse return null)) return null;
        const start: usize = int(u32, self.cpal, 8) orelse return null;
        const first: usize = int(u16, self.cpal, 12) orelse return null; // 最初の配色を使う
        const bgra = int(u32, self.cpal, start + 4 * (first + entry)) orelse return null;
        return bgra >> 24 << 16 | (bgra >> 16 & 0xFF) << 8 | (bgra >> 8 & 0xFF) | bgra << 24;
    }
};

/// color_font.cpp から呼ばれる
pub fn colorLayers(data: [*]const u8, size: usize, index: u32, glyph: u32, out: [*]Layer, capacity: u32) callconv(.c) u32 {
    const colors = Colors.open(data[0..size], index) orelse return 0;
    return @intCast(colors.layers(glyph, out[0..capacity]).len);
}

const testing = std.testing;

const sample = blk: {
    const colr = [_]u8{ 0, 0, 0, 2, 0, 0, 0, 14, 0, 0, 0, 26, 0, 3 } ++
        [_]u8{ 0, 5, 0, 0, 0, 2 } ++ [_]u8{ 0, 9, 0, 2, 0, 1 } ++
        [_]u8{ 0, 20, 0, 1 } ++ [_]u8{ 0, 21, 0, 0 } ++ [_]u8{ 0, 22, 0xFF, 0xFF };
    const cpal = [_]u8{ 0, 0, 0, 2, 0, 1, 0, 2, 0, 0, 0, 14, 0, 0 } ++ [_]u8{ 1, 2, 3, 4 } ++ [_]u8{ 0x10, 0x20, 0x30, 0xFF };
    const start = 12 + 32;
    break :blk [_]u8{ 0, 1, 0, 0, 0, 2 } ++ [_]u8{ 0, 0, 0, 0, 0, 0 } ++
        "COLR".* ++ [_]u8{ 0, 0, 0, 0, 0, 0, 0, start, 0, 0, 0, colr.len } ++
        "CPAL".* ++ [_]u8{ 0, 0, 0, 0, 0, 0, 0, start + colr.len, 0, 0, 0, cpal.len } ++ colr ++ cpal;
};

test "重ねる形と色を読む" {
    const colors = Colors.open(&sample, 0).?;
    var buf: [4]Layer = undefined;
    try testing.expectEqualSlices(Layer, &.{
        .{ .glyph = 20, .color = 0xFF102030 },
        .{ .glyph = 21, .color = 0x04010203 },
    }, colors.layers(5, &buf));
    try testing.expectEqualSlices(Layer, &.{.{ .glyph = 22, .color = 0xFFFFFFFF }}, colors.layers(9, &buf));
    for ([_]u32{ 0, 6, 10, 70000 }) |glyph| try testing.expectEqual(0, colors.layers(glyph, &buf).len);
    try testing.expectEqual(0, colors.layers(5, buf[0..1]).len);
    try testing.expectEqual(null, Colors.open(&sample, 1));
}

test "壊れた表で落ちない" {
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    var buf: [4]Layer = undefined;
    for (0..20000) |_| {
        var data = sample;
        for (0..r.intRangeAtMost(usize, 1, 4)) |_| data[r.uintLessThan(usize, data.len)] = r.int(u8);
        const colors = Colors.open(data[0..r.uintAtMost(usize, data.len)], 0) orelse Colors.open(&data, 0) orelse continue;
        for ([_]u32{ 5, 9, r.int(u16) }) |glyph| _ = colors.layers(glyph, &buf);
    }
}
