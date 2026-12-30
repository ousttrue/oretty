//! 四角号碼（漢字の四隅の形を数字にしたもの）の読み取りと、一部を伏せた番号での照合。

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    char: u21,
    /// `4051.4`。附角のないものは `4051`
    code: []const u8,
};

/// Unihan の `kFourCornerCode` の行を読み、番号の順に並べる。番号が複数ある漢字は、番号ごとに出す。
/// 番号は data を指す。形のおかしい行は飛ばす
pub fn read(arena: Allocator, data: []const u8) Allocator.Error![]const Entry {
    var out: std.ArrayList(Entry) = .empty;
    var lines = std.mem.tokenizeAny(u8, data, "\r\n");
    while (lines.next()) |line| {
        // 例: `U+96E3<タブ>kFourCornerCode<タブ>4051.4`
        var fields = std.mem.splitScalar(u8, line, '\t');
        const char_text = fields.first();
        if (!std.mem.startsWith(u8, char_text, "U+")) continue;
        const char = std.fmt.parseInt(u21, char_text[2..], 16) catch continue;
        if (!std.unicode.utf8ValidCodepoint(char)) continue;
        if (!std.mem.eql(u8, fields.next() orelse continue, "kFourCornerCode")) continue;
        var codes = std.mem.tokenizeScalar(u8, fields.next() orelse continue, ' ');
        while (codes.next()) |code| if (valid(code)) try out.append(arena, .{ .char = char, .code = code });
    }
    std.mem.sort(Entry, out.items, {}, struct {
        fn lessThan(_: void, a: Entry, b: Entry) bool {
            return switch (std.mem.order(u8, a.code, b.code)) {
                .lt => true,
                .gt => false,
                .eq => a.char < b.char,
            };
        }
    }.lessThan);
    return out.items;
}

fn valid(code: []const u8) bool {
    if (code.len != 4 and code.len != 6) return false;
    for (code, 0..) |c, i| if (if (i == 4) c != '.' else !std.ascii.isDigit(c)) return false;
    return true;
}

/// 探す番号。左上、右上、左下、右下、附角の順
pub const Pattern = struct {
    /// 決めていない桁は null
    digits: [5]?u8 = @splat(null),

    /// `*` と `?` は、どの数字でもよい1桁。打っていない桁も、どの数字でもよい。
    /// `.` の後ろは附角になる。形がおかしければ null
    pub fn parse(text: []const u8) ?Pattern {
        var self: Pattern = .{};
        var at: usize = 0;
        var dotted = false;
        const view = std.unicode.Utf8View.init(text) catch return null;
        var it = view.iterator();
        while (it.nextCodepoint()) |typed| {
            // 日本語入力のまま打った全角の文字も受ける
            const c = switch (typed) {
                '！'...'～' => typed - '！' + '!',
                '。' => '.',
                else => typed,
            };
            switch (c) {
                ' ', '　' => continue,
                '.' => {
                    if (dotted or at > 4) return null;
                    dotted = true;
                    at = 4;
                    continue;
                },
                '0'...'9', '*', '?' => {},
                else => return null,
            }
            if (at == 5) return null;
            if (c >= '0' and c <= '9') self.digits[at] = @intCast(c);
            at += 1;
        }
        return self;
    }

    pub const Fit = enum { yes, maybe, no };

    /// 附角だけが分からないものは maybe
    pub fn match(self: *const Pattern, code: []const u8) Fit {
        for (self.digits[0..4], code[0..4]) |wanted, c| if (wanted != null and wanted.? != c) return .no;
        const extra = self.digits[4] orelse return .yes;
        if (code.len < 6) return .maybe;
        return if (code[5] == extra) .yes else .no;
    }
};

const testing = std.testing;

test read {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const entries = try read(arena.allocator(), "# 説明\n#\tkFourCornerCode\n" ++
        "U+96E3\tkFourCornerCode\t4051.4\nU+4E00\tkFourCornerCode\t1000.0\n" ++
        "U+4E01\tkFourCornerCode\t4051.4 1020\nU+4E02\tkCangjie\t1234\n" ++
        "U+4E03\tkFourCornerCode\t12345 123 12a4 1234. 1234x5\nU+D800\tkFourCornerCode\t1000\nU+4E04\nU+\tkFourCornerCode\t1000\n");
    try testing.expectEqual(4, entries.len);
    for (entries, [_]Entry{
        .{ .char = '一', .code = "1000.0" },
        .{ .char = 0x4E01, .code = "1020" },
        .{ .char = 0x4E01, .code = "4051.4" },
        .{ .char = '難', .code = "4051.4" },
    }) |entry, expected| {
        try testing.expectEqual(expected.char, entry.char);
        try testing.expectEqualStrings(expected.code, entry.code);
    }
}

test Pattern {
    const Case = struct { []const u8, []const u8, Pattern.Fit };
    for ([_]Case{
        .{ "4051.4", "4051.4", .yes },
        .{ "4051.4", "4051.3", .no },
        .{ "*12*.4", "0128.4", .yes },
        .{ "*12*.4", "1280.4", .no }, // * は1桁
        .{ "*12*.4", "0128", .maybe },
        .{ "?12?", "0128.4", .yes },
        .{ "40", "4051.4", .yes },
        .{ "40", "1405.4", .no },
        .{ "40.4", "4051.4", .yes },
        .{ ".4", "4051.4", .yes },
        .{ ".4", "4051.0", .no },
        .{ "4051.", "4051.4", .yes },
        .{ "40514", "4051.4", .yes },
        .{ "4051*", "4051", .yes },
        .{ "＊０５＊。４", "4051.4", .yes },
        .{ "", "4051", .yes },
    }) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], case[1] });
        try testing.expectEqual(case[2], Pattern.parse(case[0]).?.match(case[1]));
    }
    for ([_][]const u8{ "a", "405.4.1", "4051.42", "405142", "40514.", "難", "-1" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expectEqual(null, Pattern.parse(text));
    }
}
