//! 今日の日付の候補。

const std = @import("std");
const Allocator = std.mem.Allocator;
const number = @import("number.zig");

pub const Date = struct {
    year: u16,
    month: u8,
    day: u8,

    /// 0 が日曜
    fn weekday(self: Date) usize {
        // 1月と2月を前の年の終わりとみなすと、うるう日が年の最後に来る
        const shift: [12]u32 = .{ 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 };
        const y: u32 = if (self.month < 3) @as(u32, self.year) - 1 else self.year;
        return (y + y / 4 - y / 100 + y / 400 + shift[self.month - 1] + self.day) % 7;
    }

    fn valid(self: Date) bool {
        return self.year > 0 and self.month >= 1 and self.month <= 12 and self.day >= 1 and self.day <= 31;
    }
};

/// 元号、西暦の順。日付がおかしければ空
pub fn candidates(arena: Allocator, date: Date) Allocator.Error![]const []const u8 {
    if (!date.valid()) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    const names = [_][]const u8{ "日", "月", "火", "水", "木", "金", "土" };
    const name = names[date.weekday()];
    // 令和は 2019-05-01 から
    if (date.year > 2019 or (date.year == 2019 and date.month >= 5)) {
        const year = date.year - 2018;
        try out.append(arena, try std.fmt.allocPrint(arena, "令和{s}年{s}月{s}日({s})", .{
            if (year == 1) "元" else try wide(arena, year),
            try wide(arena, date.month),
            try wide(arena, date.day),
            name,
        }));
    }
    try out.append(arena, try std.fmt.allocPrint(arena, "{d}-{d:0>2}-{d:0>2}", .{ date.year, date.month, date.day }));
    try out.append(arena, try std.fmt.allocPrint(arena, "{d}/{d:0>2}/{d:0>2}", .{ date.year, date.month, date.day }));
    try out.append(arena, try std.fmt.allocPrint(arena, "{d}年{d}月{d}日({s})", .{ date.year, date.month, date.day, name }));
    return out.items;
}

fn wide(arena: Allocator, value: u16) Allocator.Error![]const u8 {
    var buf: [5]u8 = undefined;
    return (try number.convert(arena, std.fmt.bufPrint(&buf, "{d}", .{value}) catch unreachable, 1)).?;
}

test candidates {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_]struct { Date, []const u8 }{
        .{ .{ .year = 2026, .month = 12, .day = 29 }, "令和８年１２月２９日(火) 2026-12-29 2026/12/29 2026年12月29日(火)" },
        .{ .{ .year = 2019, .month = 5, .day = 1 }, "令和元年５月１日(水) 2019-05-01 2019/05/01 2019年5月1日(水)" },
        .{ .{ .year = 2019, .month = 4, .day = 30 }, "2019-04-30 2019/04/30 2019年4月30日(火)" },
        .{ .{ .year = 2028, .month = 2, .day = 29 }, "令和１０年２月２９日(火) 2028-02-29 2028/02/29 2028年2月29日(火)" },
        .{ .{ .year = 2026, .month = 13, .day = 1 }, "" },
    }) |case| {
        try testing.expectEqualStrings(case[1], try std.mem.join(arena.allocator(), " ", try candidates(arena.allocator(), case[0])));
    }
}
