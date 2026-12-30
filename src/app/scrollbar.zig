//! スクロールバーの位置の計算。押した所と、見えている行を対応させる。

const std = @import("std");
const Area = @import("tabs.zig").Area;
const Pane = @import("pane.zig").Pane;

pub const Bar = struct {
    track: Area,
    /// つまみの上端と高さ。track の中での位置
    top: f64,
    height: f64,
    /// 上に隠せる行数。1以上
    hidden: u64,

    /// over は、見えている範囲より上の行数。全部見えていれば null
    pub fn init(area: Area, cell_height: f64, total: u64, rows: u64, over: u64) ?Bar {
        if (total <= rows or area.height <= 0) return null;
        const width: f32 = @floatCast(widthOf(cell_height));
        const height = @min(area.height, @max(cell_height, area.height * float(rows) / float(total)));
        const hidden = total - rows;
        return .{
            .track = .{ .x = area.x + area.width - width, .y = area.y, .width = width, .height = area.height },
            .top = (area.height - height) * float(@min(over, hidden)) / float(hidden),
            .height = height,
            .hidden = hidden,
        };
    }

    pub fn of(pane: *const Pane, area: Area, cell_height: f64) ?Bar {
        const grid = &pane.grid;
        return init(area, cell_height, grid.end() - grid.oldest(), grid.size.rows, pane.visibleTop() - grid.oldest());
    }

    /// つまみの上端から、押した所まで。つまみの外なら、つまみの中央をそこへ持ってくる
    pub fn grab(self: Bar, y: f64) f64 {
        const at = y - self.track.y - self.top;
        return if (at >= 0 and at < self.height) at else self.height / 2;
    }

    /// つかんだ所を y に合わせたときの、上に隠れる行数
    pub fn above(self: Bar, y: f64, grabbed: f64) u64 {
        const room = self.track.height - self.height;
        if (room <= 0) return self.hidden;
        const ratio = std.math.clamp((y - self.track.y - grabbed) / room, 0, 1);
        return @min(self.hidden, @as(u64, @intFromFloat(@round(ratio * float(self.hidden)))));
    }

    fn float(n: u64) f64 {
        return @floatFromInt(n);
    }
};

/// 文字の大きさに合わせる
pub fn widthOf(cell_height: f64) f64 {
    return @max(10, @round(cell_height * 0.4));
}

const testing = std.testing;
const box: Area = .{ .x = 100, .y = 50, .width = 300, .height = 400 };

test "つまみの位置" {
    try testing.expectEqual(null, Bar.init(box, 20, 10, 10, 0));
    const newest = Bar.init(box, 20, 40, 10, 30).?;
    try testing.expectEqual(100, newest.height);
    try testing.expectEqual(300, newest.top);
    try testing.expectEqual(390, newest.track.x);
    try testing.expectEqual(0, Bar.init(box, 20, 40, 10, 0).?.top);
    // 履歴が長くても、つかめる大きさを残す
    const long = Bar.init(box, 20, 10_010, 10, 10_000).?;
    try testing.expectEqual(20, long.height);
    try testing.expectEqual(380, long.top);
    // つまみより低いペイン
    const low = Bar.init(.{ .width = 300, .height = 8 }, 20, 40, 10, 3).?;
    try testing.expectEqual(8, low.height);
    try testing.expectEqual(30, low.above(4, 0));
}

test "つまんで動かす" {
    for ([_]u64{ 0, 1, 77, 9_999, 10_000 }) |over| {
        const bar = Bar.init(box, 20, 10_010, 10, over).?;
        // 押しただけなら動かない
        const y = box.y + bar.top + 5;
        try testing.expectEqual(5, @round(bar.grab(y)));
        try testing.expectEqual(over, bar.above(y, bar.grab(y)));
        // 端より先まで引いても、端で止まる
        try testing.expectEqual(0, bar.above(-1e9, 5));
        try testing.expectEqual(10_000, bar.above(1e9, 5));
    }
}

test "つまみの外を押すと、そこへ飛ぶ" {
    const bar = Bar.init(box, 20, 40, 10, 30).?;
    // つまみは100の高さ、動ける幅は300
    const y = box.y + 200;
    try testing.expectEqual(50, bar.grab(y));
    try testing.expectEqual(15, bar.above(y, bar.grab(y)));
}
