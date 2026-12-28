//! 文字の幅（セル数）。表は `width_table.zig` にあり、Unicode の公開データから作る。
//!
//! 1文字ずつ決め、並びでは変えない（ConPTY の wcswidth モードと同じ）。
//! 絵文字を ZWJ でつないだものや国旗は、部品ごとの幅の合計になる。

const std = @import("std");
const table = @import("width_table.zig");

/// 0 は前の文字に重なる文字
pub const Fn = *const fn (u21) u2;

/// 曖昧幅（`…` `○` など）を2にするか
pub fn of(ambiguous_wide: bool) Fn {
    return if (ambiguous_wide) wide else narrow;
}

/// 曖昧幅を1とする
pub fn narrow(c: u21) u2 {
    return switch (lookup(c)) {
        .zero => 0,
        .narrow, .ambiguous => 1,
        .wide => 2,
    };
}

/// 曖昧幅を2とする
pub fn wide(c: u21) u2 {
    return switch (lookup(c)) {
        .zero => 0,
        .narrow => 1,
        .ambiguous, .wide => 2,
    };
}

const block = 256;

/// 1ブロックが全部同じ幅ならその幅、混じっていれば null
const blocks = blk: {
    @setEvalBranchQuota(100_000);
    var out: [0x110000 / block]?table.Width = undefined;
    var r: usize = 0;
    for (&out, 0..) |*slot, i| {
        const first = i * block;
        while (r + 1 < table.ranges.len and table.ranges[r + 1][0] <= first) r += 1;
        const mixed = r + 1 < table.ranges.len and table.ranges[r + 1][0] < first + block;
        slot.* = if (mixed) null else table.ranges[r][1];
    }
    break :blk out;
};

fn lookup(c: u21) table.Width {
    if (c >= 0x20 and c < 0x7F) return .narrow;
    if (c >= 0x110000) return .narrow;
    if (blocks[c / block]) |width| return width;
    // 始まりが c 以下の、最後の範囲
    var low: usize = 0;
    var high: usize = table.ranges.len;
    while (high - low > 1) {
        const middle = low + (high - low) / 2;
        if (table.ranges[middle][0] <= c) low = middle else high = middle;
    }
    return table.ranges[low][1];
}

const testing = std.testing;

test "代表的な文字の幅" {
    for ([_]struct { u21, u2, u2 }{
        .{ 'a', 1, 1 },
        .{ '漢', 2, 2 },
        .{ 'ー', 2, 2 },
        .{ 'ｱ', 1, 1 },
        .{ 'Ａ', 2, 2 },
        .{ 0x3000, 2, 2 },
        .{ '…', 1, 2 },
        .{ '○', 1, 2 },
        .{ '※', 1, 2 },
        .{ 'α', 1, 2 },
        .{ '─', 1, 1 }, // 罫線はいつも1
        .{ '█', 1, 1 },
        .{ 0x4DC0, 2, 2 }, // 易の卦。Unicode 16 で2になった
        .{ 0xE0A0, 1, 2 }, // Nerd Font のアイコン
        .{ 0x3099, 0, 0 },
        .{ 0x0301, 0, 0 },
        .{ 0x200D, 0, 0 },
        .{ 0xFE0F, 0, 0 },
        .{ 0xE0100, 0, 0 },
        .{ 0x0E31, 0, 0 }, // タイ文字の母音記号
        .{ 0xAD, 1, 1 },
        .{ '✅', 2, 2 },
        .{ '⌚', 2, 2 },
        .{ '❤', 1, 1 },
        .{ 0x1F600, 2, 2 },
        .{ 0x1F680, 2, 2 },
        .{ 0x1F1EF, 1, 1 }, // 国旗の部品
        .{ 0x20BB7, 2, 2 }, // 𠮷
        .{ 0x2FFFD, 2, 2 },
        .{ 0x10FFFF, 1, 1 },
    }) |case| {
        errdefer std.debug.print("U+{X}\n", .{case[0]});
        try testing.expectEqual(case[1], narrow(case[0]));
        try testing.expectEqual(case[2], wide(case[0]));
    }
}

test "どの文字も、範囲の並びを前から見たのと同じになる" {
    for (table.ranges, 0..) |range, i| {
        const end: u32 = if (i + 1 < table.ranges.len) table.ranges[i + 1][0] else 0x110000;
        try testing.expect(end > range[0]);
        for (range[0]..end) |c| try testing.expectEqual(range[1], lookup(@intCast(c)));
    }
}
