//! 文字を目印にした画像の表示（Kitty Graphics Protocol の Unicode placeholders）。
//!
//! アプリは U+10EEEE を画面に書き、文字の色で画像を、結合文字で画像の中の行と列を示す。
//! ただの文字なので、tmux や Neovim が画面を動かせば、画像も付いていく。

const std = @import("std");
const core = @import("../vt/core.zig");
const Line = @import("../vt/line.zig").Line;

const char = core.image_placeholder;

/// 数を表す結合文字。並び順がそのまま 0 からの番号になる。
/// 仕様で決まっていて、Unicode 6.0.0 の結合クラス 230 のうち、分解されず、ほかの文字と合成もされないもの
const digits = [_][2]u21{
    // zig fmt: off
    .{ 0x0305, 0x0305 }, .{ 0x030D, 0x030E }, .{ 0x0310, 0x0310 }, .{ 0x0312, 0x0312 },
    .{ 0x033D, 0x033F }, .{ 0x0346, 0x0346 }, .{ 0x034A, 0x034C }, .{ 0x0350, 0x0352 },
    .{ 0x0357, 0x0357 }, .{ 0x035B, 0x035B }, .{ 0x0363, 0x036F }, .{ 0x0483, 0x0487 },
    .{ 0x0592, 0x0595 }, .{ 0x0597, 0x0599 }, .{ 0x059C, 0x05A1 }, .{ 0x05A8, 0x05A9 },
    .{ 0x05AB, 0x05AC }, .{ 0x05AF, 0x05AF }, .{ 0x05C4, 0x05C4 }, .{ 0x0610, 0x0617 },
    .{ 0x0657, 0x065B }, .{ 0x065D, 0x065E }, .{ 0x06D6, 0x06DC }, .{ 0x06DF, 0x06E2 },
    .{ 0x06E4, 0x06E4 }, .{ 0x06E7, 0x06E8 }, .{ 0x06EB, 0x06EC }, .{ 0x0730, 0x0730 },
    .{ 0x0732, 0x0733 }, .{ 0x0735, 0x0736 }, .{ 0x073A, 0x073A }, .{ 0x073D, 0x073D },
    .{ 0x073F, 0x0741 }, .{ 0x0743, 0x0743 }, .{ 0x0745, 0x0745 }, .{ 0x0747, 0x0747 },
    .{ 0x0749, 0x074A }, .{ 0x07EB, 0x07F1 }, .{ 0x07F3, 0x07F3 }, .{ 0x0816, 0x0819 },
    .{ 0x081B, 0x0823 }, .{ 0x0825, 0x0827 }, .{ 0x0829, 0x082D }, .{ 0x0951, 0x0951 },
    .{ 0x0953, 0x0954 }, .{ 0x0F82, 0x0F83 }, .{ 0x0F86, 0x0F87 }, .{ 0x135D, 0x135F },
    .{ 0x17DD, 0x17DD }, .{ 0x193A, 0x193A }, .{ 0x1A17, 0x1A17 }, .{ 0x1A75, 0x1A7C },
    .{ 0x1B6B, 0x1B6B }, .{ 0x1B6D, 0x1B73 }, .{ 0x1CD0, 0x1CD2 }, .{ 0x1CDA, 0x1CDB },
    .{ 0x1CE0, 0x1CE0 }, .{ 0x1DC0, 0x1DC1 }, .{ 0x1DC3, 0x1DC9 }, .{ 0x1DCB, 0x1DCC },
    .{ 0x1DD1, 0x1DE6 }, .{ 0x1DFE, 0x1DFE }, .{ 0x20D0, 0x20D1 }, .{ 0x20D4, 0x20D7 },
    .{ 0x20DB, 0x20DC }, .{ 0x20E1, 0x20E1 }, .{ 0x20E7, 0x20E7 }, .{ 0x20E9, 0x20E9 },
    .{ 0x20F0, 0x20F0 }, .{ 0x2CEF, 0x2CF1 }, .{ 0x2DE0, 0x2DFF }, .{ 0xA66F, 0xA66F },
    .{ 0xA67C, 0xA67D }, .{ 0xA6F0, 0xA6F1 }, .{ 0xA8E0, 0xA8F1 }, .{ 0xAAB0, 0xAAB0 },
    .{ 0xAAB2, 0xAAB3 }, .{ 0xAAB7, 0xAAB8 }, .{ 0xAABE, 0xAABF }, .{ 0xAAC1, 0xAAC1 },
    .{ 0xFE20, 0xFE26 }, .{ 0x10A0F, 0x10A0F }, .{ 0x10A38, 0x10A38 }, .{ 0x1D185, 0x1D189 },
    .{ 0x1D1AA, 0x1D1AD }, .{ 0x1D242, 0x1D244 },
    // zig fmt: on
};

const digit_count = blk: {
    var n: usize = 0;
    for (digits) |r| n += r[1] - r[0] + 1;
    break :blk n;
};

comptime {
    std.debug.assert(digit_count == 297);
}

fn digit(c: u21) ?u16 {
    var base: u16 = 0;
    for (digits) |r| {
        if (c < r[0]) return null;
        if (c <= r[1]) return base + @as(u16, @intCast(c - r[0]));
        base += @intCast(r[1] - r[0] + 1);
    }
    return null;
}

/// 1つのセルが示すもの
pub const Ref = struct {
    image: u32,
    /// 0 なら、その画像のどの置き場所でもよい
    placement: u32,
    row: u16,
    col: u16,
};

/// 行の左から順に読む。省いた結合文字は、左隣から決まる
pub const Reader = struct {
    left: ?struct { fg: core.Color, underline: core.Color, row: u16, col: u16, high: u16 } = null,

    /// 目印でなければ null。全角文字の右半分は渡さない
    pub fn next(self: *Reader, view: Line.View) ?Ref {
        if (view.char != char) {
            self.left = null;
            return null;
        }
        var given: [3]?u16 = @splat(null);
        for (&given, 0..) |*g, i| {
            if (i >= view.rest.len) break;
            g.* = digit(view.rest[i]) orelse break;
        }
        var row = given[0] orelse 0;
        var col = given[1] orelse 0;
        var high = given[2] orelse 0;
        if (self.left) |l| if (std.meta.eql(l.fg, view.pen.fg) and std.meta.eql(l.underline, view.pen.underline_color)) {
            const same_row = given[0] == null or given[0].? == l.row;
            const next_col = given[1] == null or given[1].? == l.col +| 1;
            if (same_row and next_col) {
                row = l.row;
                col = l.col +| 1;
                high = given[2] orelse l.high;
            }
        };
        self.left = .{ .fg = view.pen.fg, .underline = view.pen.underline_color, .row = row, .col = col, .high = high };
        return .{
            .image = @as(u32, high & 0xFF) << 24 | number(view.pen.fg),
            .placement = number(view.pen.underline_color),
            .row = row,
            .col = col,
        };
    }
};

fn number(color: core.Color) u32 {
    return switch (color) {
        .default => 0,
        .indexed => |n| n,
        .rgb => |c| @as(u32, c[0]) << 16 | @as(u32, c[1]) << 8 | c[2],
    };
}

const testing = std.testing;

test "結合文字の番号" {
    try testing.expectEqual(0, digit(0x0305));
    try testing.expectEqual(1, digit(0x030D));
    try testing.expectEqual(2, digit(0x030E));
    try testing.expectEqual(3, digit(0x0310));
    try testing.expectEqual(296, digit(0x1D244));
    for ([_]u21{ 0, 'a', 0x0300, 0x0306, 0x3099, 0x1D245, 0x10FFFF }) |c| try testing.expectEqual(null, digit(c));
}

test "省いた結合文字は左隣から決まる" {
    const a: core.Pen = .{ .fg = .{ .indexed = 42 } };
    const b: core.Pen = .{ .fg = .{ .rgb = .{ 1, 2, 3 } }, .underline_color = .{ .indexed = 7 } };
    const Case = struct { core.Pen, []const u21, ?Ref };
    var reader: Reader = .{};
    for ([_]Case{
        .{ a, &.{ 0x030D, 0x0305, 0x030E }, .{ .image = 42 + (2 << 24), .placement = 0, .row = 1, .col = 0 } },
        .{ a, &.{}, .{ .image = 42 + (2 << 24), .placement = 0, .row = 1, .col = 1 } },
        .{ a, &.{0x030D}, .{ .image = 42 + (2 << 24), .placement = 0, .row = 1, .col = 2 } },
        .{ a, &.{ 0x030D, 0x0310 }, .{ .image = 42 + (2 << 24), .placement = 0, .row = 1, .col = 3 } },
        // 列が続いていない
        .{ a, &.{ 0x030D, 0x0310 }, .{ .image = 42, .placement = 0, .row = 1, .col = 3 } },
        // 行が違う
        .{ a, &.{0x030E}, .{ .image = 42, .placement = 0, .row = 2, .col = 0 } },
        // 色が違う
        .{ b, &.{}, .{ .image = 0x010203, .placement = 7, .row = 0, .col = 0 } },
        .{ b, &.{}, .{ .image = 0x010203, .placement = 7, .row = 0, .col = 1 } },
    }) |c| {
        try testing.expectEqualDeep(c[2], reader.next(.{ .char = char, .rest = c[1], .pen = c[0] }));
    }
    // ほかの文字を挟むと切れる
    try testing.expectEqual(null, reader.next(.{ .char = 'x', .pen = b }));
    try testing.expectEqual(0, reader.next(.{ .char = char, .pen = b }).?.col);
}
