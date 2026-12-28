//! 文字コードを書いた文字列から、文字を1つ得る。

const std = @import("std");
const encoding = @import("encoding.zig");

/// `U+4E9C`、区点 `16-1`、面区点 `1-16-1`、JIS か EUC-JP の16進4桁 `3021` を読む。
/// JIS X 0208 にない文字と制御文字は null
pub fn parse(text: []const u8) ?u21 {
    if (text.len > 2 and (text[0] == 'U' or text[0] == 'u') and text[1] == '+') {
        if (!allHex(text[2..])) return null;
        const c = std.fmt.parseInt(u21, text[2..], 16) catch return null;
        if (!std.unicode.utf8ValidCodepoint(c)) return null;
        return switch (c) {
            0...0x1F, 0x7F...0x9F => null, // 確定するとシェルへ送られる
            else => c,
        };
    }
    if (std.mem.indexOfScalar(u8, text, '-') != null) {
        var parts: [3]u8 = undefined;
        var count: usize = 0;
        var it = std.mem.splitScalar(u8, text, '-');
        while (it.next()) |part| {
            if (count == parts.len or part.len == 0) return null;
            for (part) |c| if (!std.ascii.isDigit(c)) return null;
            parts[count] = std.fmt.parseInt(u8, part, 10) catch return null;
            count += 1;
        }
        if (count == 3 and parts[0] != 1) return null;
        return encoding.jisx0208(parts[count - 2], parts[count - 1]);
    }
    if (text.len != 4 or !allHex(text)) return null;
    const code = std.fmt.parseInt(u16, text, 16) catch return null;
    // EUC-JP は、JIS の両方のバイトの最上位ビットを立てたもの
    if (code & 0x8080 != 0 and code & 0x8080 != 0x8080) return null;
    const row: u8 = @intCast(code >> 8 & 0x7F);
    const cell: u8 = @intCast(code & 0x7F);
    return encoding.jisx0208(row -| 0x20, cell -| 0x20);
}

fn allHex(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

test parse {
    const testing = std.testing;
    for ([_]struct { []const u8, ?u21 }{
        .{ "16-1", '亜' },
        .{ "16-01", '亜' },
        .{ "1-16-1", '亜' },
        .{ "3021", '亜' },
        .{ "B0A1", '亜' },
        .{ "b0a1", '亜' },
        .{ "U+4e9c", '亜' },
        .{ "u+1F600", 0x1F600 },
        .{ "4-2", 'あ' },
        .{ "2422", 'あ' },
        .{ "", null },
        .{ "U+", null },
        .{ "U+0A", null },
        .{ "U+9B", null },
        .{ "U+D800", null },
        .{ "U+110000", null },
        .{ "U+-1", null },
        .{ "U+FFFFFFFF", null },
        .{ "0-1", null },
        .{ "95-1", null },
        .{ "16-95", null },
        .{ "999-1", null },
        .{ "2-16-1", null },
        .{ "1-1-1-1", null },
        .{ "16-", null },
        .{ "302", null },
        .{ "30a1", null },
        .{ "0021", null },
        .{ "7f7f", null },
        .{ "zzzz", null },
        .{ "+123", null },
    }) |case| {
        errdefer std.debug.print("入力: {s}\n", .{case[0]});
        try testing.expectEqual(case[1], parse(case[0]));
    }
}
