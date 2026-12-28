//! 数値変換。見出しの数字を `#` に置き換えて探し、候補の `#1` などを数字に戻す。

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `だい3かい` なら、見出しは `だい#かい`、数は `3`
pub const Key = struct {
    midashi: []const u8,
    numbers: []const []const u8,
};

/// 数字がなければ null。全角の数字と、位取りのコンマも読む。
pub fn parse(arena: Allocator, text: []const u8) Allocator.Error!?Key {
    var midashi: std.ArrayList(u8) = .empty;
    var numbers: std.ArrayList([]const u8) = .empty;
    var number: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (digitAt(text, i)) |d| {
            try number.append(arena, d.value);
            i += d.len;
            continue;
        }
        if (number.items.len > 0) {
            if (text[i] == ',' and digitAt(text, i + 1) != null) {
                i += 1;
                continue;
            }
            try midashi.append(arena, '#');
            try numbers.append(arena, try number.toOwnedSlice(arena));
        }
        try midashi.append(arena, text[i]);
        i += 1;
    }
    if (number.items.len > 0) {
        try midashi.append(arena, '#');
        try numbers.append(arena, number.items);
    }
    if (numbers.items.len == 0) return null;
    return .{ .midashi = midashi.items, .numbers = numbers.items };
}

fn digitAt(text: []const u8, i: usize) ?struct { value: u8, len: usize } {
    if (i >= text.len) return null;
    if (std.ascii.isDigit(text[i])) return .{ .value = text[i], .len = 1 };
    // ０ から ９ は EF BC 90 から EF BC 99
    if (std.mem.startsWith(u8, text[i..], "\xEF\xBC") and i + 2 < text.len) {
        const last = text[i + 2];
        if (last >= 0x90 and last <= 0x99) return .{ .value = '0' + (last - 0x90), .len = 3 };
    }
    return null;
}

/// `#4` のために、数字そのものを辞書で引く
pub const Lookup = struct {
    context: *anyopaque,
    find: *const fn (context: *anyopaque, arena: Allocator, number: []const u8) Allocator.Error![]const []const u8,
};

/// `#4` の組み合わせで際限なく増えないようにする
const max_results = 100;

/// 候補の `#1` などを、前から順に数に置き換える。変換できない種類があれば空。
pub fn expand(arena: Allocator, word: []const u8, numbers: []const []const u8, lookup: Lookup) Allocator.Error![]const []const u8 {
    var results: std.ArrayList([]const u8) = .empty;
    try results.append(arena, "");
    var rest = word;
    for (numbers) |number| {
        const mark = findMark(rest) orelse break;
        const kind = std.fmt.parseInt(u8, rest[mark.start + 1 .. mark.end], 10) catch return &.{};
        const parts: []const []const u8 = if (kind == 4) blk: {
            const found = try lookup.find(lookup.context, arena, number);
            break :blk if (found.len > 0) found else try arena.dupe([]const u8, &.{number});
        } else try arena.dupe([]const u8, &.{try convert(arena, number, kind) orelse return &.{}});

        var next: std.ArrayList([]const u8) = .empty;
        for (results.items) |head| for (parts) |part| {
            if (next.items.len == max_results) break;
            try next.append(arena, try std.mem.concat(arena, u8, &.{ head, rest[0..mark.start], part }));
        };
        results = next;
        rest = rest[mark.end..];
    }
    for (results.items) |*text| text.* = try std.mem.concat(arena, u8, &.{ text.*, rest });
    return results.items;
}

fn findMark(text: []const u8) ?struct { start: usize, end: usize } {
    for (text, 0..) |c, start| {
        if (c != '#') continue;
        var end = start + 1;
        while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
        if (end > start + 1) return .{ .start = start, .end = end };
    }
    return null;
}

const plain_digits = [_][]const u8{ "〇", "一", "二", "三", "四", "五", "六", "七", "八", "九" };
const formal_digits = [_][]const u8{ "零", "壱", "弐", "参", "四", "伍", "六", "七", "八", "九" };

/// 知らない種類や、大きすぎる数は null
pub fn convert(arena: Allocator, number: []const u8, kind: u8) Allocator.Error!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    switch (kind) {
        0 => return number,
        1 => for (number) |c| try out.print(arena, "{u}", .{fullWidth(c)}),
        2 => for (number) |c| try out.appendSlice(arena, plain_digits[c - '0']),
        3 => return positional(arena, number, false),
        5 => return positional(arena, number, true),
        8 => {
            const digits = significant(number);
            for (digits, 0..) |c, i| {
                if (i > 0 and (digits.len - i) % 3 == 0) try out.append(arena, ',');
                try out.append(arena, c);
            }
        },
        // 将棋の升目。34 は ３四
        9 => {
            if (number.len != 2) return null;
            try out.print(arena, "{u}{s}", .{ fullWidth(number[0]), plain_digits[number[1] - '0'] });
        },
        else => return null,
    }
    return out.items;
}

pub fn fullWidth(digit: u8) u21 {
    return '０' + @as(u21, digit - '0');
}

/// 先頭の 0 を除く。0 なら 1 字残す
fn significant(number: []const u8) []const u8 {
    const digits = std.mem.trimStart(u8, number, "0");
    return if (digits.len == 0) number[number.len - 1 ..] else digits;
}

/// 位を付けた漢数字。1024 は 千二十四、formal なら 壱阡弐拾四
fn positional(arena: Allocator, number: []const u8, formal: bool) Allocator.Error!?[]const u8 {
    const digits = significant(number);
    const names = if (formal) &formal_digits else &plain_digits;
    if (std.mem.eql(u8, digits, "0")) return names[0];
    const small: [4][]const u8 = if (formal) .{ "", "拾", "百", "阡" } else .{ "", "十", "百", "千" };
    const large: [5][]const u8 = .{ "", if (formal) "萬" else "万", "億", "兆", "京" };
    if (digits.len > 4 * large.len) return null;

    var out: std.ArrayList(u8) = .empty;
    var any = false; // この4桁に 0 でない数があるか
    for (digits, 0..) |c, i| {
        const place = digits.len - 1 - i;
        const unit = place % 4;
        if (c != '0') {
            any = true;
            // 一十、一百、一千とは書かない。ただし 千万 だけは 一千万 と書く
            const omit = !formal and c == '1' and unit > 0 and
                !(place == 7 and std.mem.eql(u8, digits[i + 1 ..][0..3], "000"));
            if (!omit) try out.appendSlice(arena, names[c - '0']);
            try out.appendSlice(arena, small[unit]);
        }
        if (unit == 0) {
            if (any) try out.appendSlice(arena, large[place / 4]);
            any = false;
        }
    }
    return out.items;
}

const testing = std.testing;

test parse {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(null, try parse(arena, "かんじ"));
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "だい3かい", "だい#かい", "3" },
        .{ "へいせい7ねん12がつ", "へいせい#ねん#がつ", "7 12" },
        .{ "１０にん", "#にん", "10" },
        .{ "1,234,えん", "#,えん", "1234" },
        .{ "007", "#", "007" },
    }) |case| {
        const key = (try parse(arena, case[0])).?;
        try testing.expectEqualStrings(case[1], key.midashi);
        try testing.expectEqualStrings(case[2], try std.mem.join(arena, " ", key.numbers));
    }
}

test convert {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { []const u8, u8, ?[]const u8 }{
        .{ "1024", 0, "1024" },
        .{ "1024", 1, "１０２４" },
        .{ "1024", 2, "一〇二四" },
        .{ "1024", 3, "千二十四" },
        .{ "1021", 5, "壱阡弐拾壱" },
        .{ "0", 3, "〇" },
        .{ "000", 5, "零" },
        .{ "007", 3, "七" },
        .{ "111", 3, "百十一" },
        .{ "10000", 3, "一万" },
        .{ "10000000", 3, "一千万" },
        .{ "11000000", 3, "千百万" },
        .{ "100000000", 3, "一億" },
        .{ "100000005", 3, "一億五" },
        .{ "100000000000", 3, "千億" },
        .{ "99999999999999999999", 3, "九千九百九十九京九千九百九十九兆九千九百九十九億九千九百九十九万九千九百九十九" },
        .{ "100000000000000000000", 3, null },
        .{ "1234567", 8, "1,234,567" },
        .{ "123", 8, "123" },
        .{ "34", 9, "３四" },
        .{ "3", 9, null },
        .{ "3", 6, null },
    }) |case| {
        const result = try convert(arena, case[0], case[1]);
        if (case[2]) |expected| try testing.expectEqualStrings(expected, result.?) else try testing.expectEqual(null, result);
    }
}

test expand {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const S = struct {
        fn find(_: *anyopaque, _: Allocator, number: []const u8) Allocator.Error![]const []const u8 {
            return if (std.mem.eql(u8, number, "1")) &.{ "壱", "ひとつ" } else &.{};
        }
    };
    const lookup: Lookup = .{ .context = undefined, .find = S.find };
    for ([_]struct { []const u8, []const []const u8, []const u8 }{
        .{ "第#1回", &.{"3"}, "第３回" },
        .{ "平成#0年#3月", &.{ "7", "12" }, "平成7年十二月" },
        .{ "#4と#4", &.{ "1", "2" }, "壱と2 ひとつと2" },
        .{ "第三回", &.{"3"}, "第三回" },
        .{ "C#と#1", &.{"3"}, "C#と３" },
        .{ "#1#1", &.{"3"}, "３#1" },
        .{ "#7", &.{"3"}, "" },
        .{ "#999", &.{"3"}, "" },
    }) |case| {
        const results = try expand(arena, case[0], case[1], lookup);
        try testing.expectEqualStrings(case[2], try std.mem.join(arena, " ", results));
    }
}
