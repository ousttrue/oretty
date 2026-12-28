//! 端末の出力から、Kitty Graphics の列（ESC _ G … ESC \）を抜き出す。残りはそのまま VtCore へ渡す。
//!
//! どこで分割して渡しても、結果は同じになる。

const std = @import("std");
const Allocator = std.mem.Allocator;

/// スライスは次の `next` まで有効
pub const Piece = union(enum) {
    /// VtCore に渡すバイト列
    text: []const u8,
    /// `G` と終端を除いた中身
    graphics: []const u8,
};

pub const Splitter = struct {
    gpa: Allocator,
    /// 1つの列の上限。超えたら丸ごと捨てる。規格では、1回に送るデータは 4096 バイトまで
    max_len: usize = 1024 * 1024,
    state: enum {
        ground,
        /// ESC を受け取り、まだ渡していない
        esc,
        /// ESC _ を受け取り、まだ渡していない
        apc,
        graphics,
        /// 中身の途中の ESC
        graphics_esc,
    } = .ground,
    data: std.ArrayList(u8) = .empty,
    overflow: bool = false,

    pub fn deinit(self: *Splitter) void {
        self.data.deinit(self.gpa);
    }

    /// `input` を読み進め、次の1切れを返す。なければ null（`input` は空になる）
    pub fn next(self: *Splitter, input: *[]const u8) ?Piece {
        while (input.len > 0) {
            const byte = input.*[0];
            switch (self.state) {
                .ground => {
                    const n = std.mem.indexOfScalar(u8, input.*, 0x1B) orelse input.len;
                    if (n > 0) {
                        defer input.* = input.*[n..];
                        return .{ .text = input.*[0..n] };
                    }
                    self.state = .esc;
                    input.* = input.*[1..];
                },
                .esc => {
                    if (byte == '_') {
                        self.state = .apc;
                        input.* = input.*[1..];
                        continue;
                    }
                    // このバイトは読み進めない。ESC なら、また始まりになりうる
                    self.state = .ground;
                    return .{ .text = "\x1b" };
                },
                .apc => {
                    if (byte != 'G') {
                        self.state = .ground;
                        return .{ .text = "\x1b_" };
                    }
                    self.state = .graphics;
                    input.* = input.*[1..];
                    self.overflow = false;
                    // 大きな列が来た後に、そのメモリを持ち続けない
                    if (self.data.capacity > 64 * 1024) self.data.clearAndFree(self.gpa) else self.data.clearRetainingCapacity();
                    // VtCore が文字列の途中なら、ESC が来たときと同じように打ち切らせる
                    return .{ .text = "\x18" };
                },
                .graphics => {
                    const n = std.mem.indexOfAny(u8, input.*, "\x1b\x18\x1a") orelse input.len;
                    self.append(input.*[0..n]);
                    input.* = input.*[n..];
                    if (input.len == 0) return null;
                    self.state = if (input.*[0] == 0x1B) .graphics_esc else .ground; // CAN と SUB は取り消し
                    input.* = input.*[1..];
                },
                .graphics_esc => {
                    if (byte != '\\') {
                        // 終わっていない列は捨て、ESC から読み直す
                        self.state = .esc;
                        continue;
                    }
                    self.state = .ground;
                    input.* = input.*[1..];
                    if (!self.overflow) return .{ .graphics = self.data.items };
                },
            }
        }
        return null;
    }

    fn append(self: *Splitter, bytes: []const u8) void {
        if (self.overflow) return;
        if (self.data.items.len + bytes.len <= self.max_len) {
            if (self.data.appendSlice(self.gpa, bytes)) |_| return else |_| {}
        }
        self.overflow = true;
    }
};

const testing = std.testing;

/// 切れの区切り方によらない形に書き出す
fn record(input: []const u8, cut: usize, max_len: usize) ![]u8 {
    var s: Splitter = .{ .gpa = testing.allocator, .max_len = max_len };
    defer s.deinit();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    for ([_][]const u8{ input[0..cut], input[cut..] }) |part| {
        var rest = part;
        while (s.next(&rest)) |piece| switch (piece) {
            .text => |t| try out.appendSlice(testing.allocator, t),
            .graphics => |g| try out.print(testing.allocator, "<{s}>", .{g}),
        };
    }
    return out.toOwnedSlice(testing.allocator);
}

fn expect(expected: []const u8, input: []const u8) !void {
    for (0..input.len + 1) |cut| {
        const got = try record(input, cut, 20);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
}

test "どこで分割しても、画像の列だけを抜き出す" {
    try expect("ab\x18<a=T;QUJD>cd", "ab\x1b_Ga=T;QUJD\x1b\\cd");
    try expect("\x18<1>\x18<2>\x1b[m", "\x1b_G1\x1b\\\x1b_G2\x1b\\\x1b[m");
    // ほかの APC と制御列は、そのまま渡す
    try expect("\x1b_Xq\x1b\\\x1b[1mあ\x1b\x1b[m", "\x1b_Xq\x1b\\\x1b[1mあ\x1b\x1b[m");
    // 終わらずに別の制御列が来たら、そこから普段どおりに戻る
    try expect("\x18\x1b[1mx", "\x1b_Gabc\x1b[1mx");
    try expect("\x18x", "\x1b_Gabc\x18x");
    try expect("\x18\x18<b>", "\x1b_Ga\x1b_Gb\x1b\\");
    // 長すぎるものは捨てる
    try expect("\x18y", "\x1b_G012345678901234567890\x1b\\y");
}
