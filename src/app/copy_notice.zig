//! コピーの結果を知らせる文。中身は出さない。パスワードをコピーすることもあるため。

const std = @import("std");

pub const Result = union(enum) {
    /// クリップボードに入れた文字
    done: []const u8,
    /// OS が受け取らなかった
    failed,
    /// `terminal.clipboard_write = false`
    forbidden,
    /// Base64 か文字として読めない
    unreadable,
    too_long,
};

pub const Notice = struct {
    buf: [128]u8 = undefined,
    len: usize = 0,
    good: bool,
    /// 消す時刻
    until: f64,

    /// by_app は、アプリが OSC 52 で頼んだもの
    pub fn init(result: Result, by_app: bool, now: f64) Notice {
        const good = result == .done;
        var self: Notice = .{ .good = good, .until = now + @as(f64, if (good) 2 else 5) };
        const who = if (by_app) "アプリが" else "";
        const out = switch (result) {
            .done => |copied| std.fmt.bufPrint(&self.buf, "{s}コピーしました（{d} 行、{d} 文字）", .{ who, lines(copied), chars(copied) }),
            .failed => std.fmt.bufPrint(&self.buf, "コピーできません。クリップボードを使えません", .{}),
            .forbidden => std.fmt.bufPrint(&self.buf, "アプリのコピーを止めました（terminal.clipboard_write）", .{}),
            .unreadable => std.fmt.bufPrint(&self.buf, "アプリのコピーを読めません", .{}),
            .too_long => std.fmt.bufPrint(&self.buf, "アプリのコピーが長すぎます", .{}),
        } catch unreachable; // 一番長い文でも入る
        self.len = out.len;
        return self;
    }

    pub fn text(self: *const Notice) []const u8 {
        return self.buf[0..self.len];
    }
};

/// 最後の改行の後ろは数えない
fn lines(text: []const u8) usize {
    return std.mem.countScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n') + 1;
}

/// 改行は数えない
fn chars(text: []const u8) usize {
    const all = std.unicode.utf8CountCodepoints(text) catch text.len;
    return all - std.mem.countScalar(u8, text, '\n');
}

test Notice {
    const testing = std.testing;
    for ([_]struct { []const u8, Result, bool }{
        .{ "コピーしました（1 行、2 文字）", .{ .done = "漢字" }, false },
        .{ "アプリがコピーしました（2 行、3 文字）", .{ .done = "ab\nc\n" }, true },
        .{ "アプリのコピーが長すぎます", .too_long, true },
    }) |case| try testing.expectEqualStrings(case[0], Notice.init(case[1], case[2], 0).text());
    const done: Notice = .init(.{ .done = "a" }, true, 10);
    try testing.expect(done.good and done.until == 12);
    inline for (.{ .failed, .forbidden, .unreadable, .too_long }) |result| {
        const n: Notice = .init(result, true, 10);
        try testing.expect(!n.good and n.until == 15 and n.len > 0);
    }
    try testing.expect(("アプリがコピーしました（ 行、 文字）".len + 2 * 20) <= @typeInfo(@FieldType(Notice, "buf")).array.len);
}
