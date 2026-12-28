//! 1行の入力欄の中身。キーの割り当ては知らず、Action だけを受ける。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("action.zig").Action;
const width_of = @import("../vt/width.zig").provisional;

pub const LineEdit = struct {
    text: std.ArrayList(u8) = .empty,
    /// 文字の境目（バイト）
    cursor: usize = 0,

    /// 貼り付けで際限なく伸びないようにする
    pub const max_len = 1024;

    pub fn deinit(self: *LineEdit, gpa: Allocator) void {
        self.text.deinit(gpa);
    }

    pub fn before(self: *const LineEdit) []const u8 {
        return self.text.items[0..self.cursor];
    }

    pub fn after(self: *const LineEdit) []const u8 {
        return self.text.items[self.cursor..];
    }

    /// カーソルの位置に入れる。改行などの制御文字は除き、入りきらない分は捨てる
    pub fn insert(self: *LineEdit, gpa: Allocator, text: []const u8) Allocator.Error!void {
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepointSlice()) |bytes| {
            switch (std.unicode.utf8Decode(bytes) catch unreachable) {
                0...0x1F, 0x7F...0x9F => continue,
                else => {},
            }
            if (self.text.items.len + bytes.len > max_len) return;
            try self.text.insertSlice(gpa, self.cursor, bytes);
            self.cursor += bytes.len;
        }
    }

    /// 編集の操作でなければ false
    pub fn perform(self: *LineEdit, action: Action) bool {
        const end = self.text.items.len;
        switch (action) {
            .@"line_edit.left" => self.cursor = self.previous(),
            .@"line_edit.right" => self.cursor = self.next(),
            .@"line_edit.home" => self.cursor = 0,
            .@"line_edit.end" => self.cursor = end,
            .@"line_edit.delete_left" => self.remove(self.previous(), self.cursor),
            .@"line_edit.delete_right" => self.remove(self.cursor, self.next()),
            .@"line_edit.kill_to_start" => self.remove(0, self.cursor),
            .@"line_edit.kill_to_end" => self.remove(self.cursor, end),
            else => return false,
        }
        return true;
    }

    fn remove(self: *LineEdit, from: usize, to: usize) void {
        self.text.replaceRangeAssumeCapacity(from, to - from, "");
        self.cursor = from;
    }

    /// 前の文字の始まり。結合文字は、付いている文字と一緒に数える
    fn previous(self: *const LineEdit) usize {
        var i = self.cursor;
        while (i > 0) {
            i -= 1;
            if (self.text.items[i] & 0xC0 == 0x80) continue;
            if (!self.combining(i)) break;
        }
        return i;
    }

    fn next(self: *const LineEdit) usize {
        const len = self.text.items.len;
        var i = self.cursor;
        while (i < len) {
            i += std.unicode.utf8ByteSequenceLength(self.text.items[i]) catch unreachable;
            if (i >= len or !self.combining(i)) break;
        }
        return i;
    }

    fn combining(self: *const LineEdit, at: usize) bool {
        const len = std.unicode.utf8ByteSequenceLength(self.text.items[at]) catch unreachable;
        return width_of(std.unicode.utf8Decode(self.text.items[at..][0..len]) catch unreachable) == 0;
    }
};

const testing = std.testing;

test LineEdit {
    const gpa = testing.allocator;
    var l: LineEdit = .{};
    defer l.deinit(gpa);
    const expect = struct {
        fn f(line: *const LineEdit, before: []const u8, after: []const u8) !void {
            try testing.expectEqualStrings(before, line.before());
            try testing.expectEqualStrings(after, line.after());
        }
    }.f;
    try l.insert(gpa, "漢\r\n字\x1b[A");
    try expect(&l, "漢字[A", "");
    try testing.expect(l.perform(.@"line_edit.delete_left"));
    try testing.expect(l.perform(.@"line_edit.left"));
    try testing.expect(l.perform(.@"line_edit.left"));
    try expect(&l, "漢", "字[");
    try l.insert(gpa, "か\u{3099}"); // 結合文字は、前の文字と一緒に動く
    try testing.expect(l.perform(.@"line_edit.left"));
    try expect(&l, "漢", "か\u{3099}字[");
    try testing.expect(l.perform(.@"line_edit.right"));
    try expect(&l, "漢か\u{3099}", "字[");
    try testing.expect(l.perform(.@"line_edit.delete_left"));
    try testing.expect(l.perform(.@"line_edit.delete_right"));
    try expect(&l, "漢", "[");
    try testing.expect(l.perform(.@"line_edit.kill_to_start"));
    try testing.expect(l.perform(.@"line_edit.delete_left"));
    try testing.expect(l.perform(.@"line_edit.left"));
    try expect(&l, "", "[");
    try testing.expect(l.perform(.@"line_edit.end"));
    try testing.expect(l.perform(.@"line_edit.delete_right"));
    try testing.expect(l.perform(.@"line_edit.home"));
    try testing.expect(l.perform(.@"line_edit.kill_to_end"));
    try expect(&l, "", "");
    try testing.expect(!l.perform(.copy));
    for (0..LineEdit.max_len) |_| try l.insert(gpa, "あ");
    try testing.expectEqual(LineEdit.max_len / 3 * 3, l.text.items.len);
}
